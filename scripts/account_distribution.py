import base64
import hashlib
import os
import plistlib
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "native/ios/PhrabitCapture"
APP = "PhrabitAccounts"
BUNDLE = "com.phrabit.accounts"
SIGN_IN = "com.apple.developer.applesignin"
HOST = r"phrabit-accounts[a-z0-9]{4,16}-beta-web\.vercel\.app"


class PilotError(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise PilotError(reason)


def run(*command, stage=None):
    result = subprocess.run(command, cwd=ROOT, capture_output=True, timeout=540)
    require(result.returncode == 0, stage or str(command[0]))
    return result.stdout


def validate_entitlements(values, team):
    require(values.get("application-identifier") == team + "." + BUNDLE, "identifier")
    require(values.get(SIGN_IN) == ["Default"], "Apple sign-in")
    require(values.get("get-task-allow", False) is False, "debugging")
    require("com.apple.developer.devicecheck.appattest-environment" not in values, "device identity")
    require("com.apple.security.application-groups" not in values, "shared containers")


def profile_uuid(profile, team):
    require(re.fullmatch("[A-Z0-9]{10}", team) and profile["TeamIdentifier"] == [team], "team")
    require(profile["Name"] == "Phrabit Accounts Pilot TestFlight", "profile name")
    require(profile["ExpirationDate"].timestamp() > time.time() + 86400, "profile expiry")
    require(not {"ProvisionedDevices", "ProvisionsAllDevices"}.intersection(profile), "distribution")
    validate_entitlements(profile["Entitlements"], team)
    require(profile["Entitlements"].get("beta-reports-active") is True, "TestFlight")
    require(re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", profile["UUID"], re.I), "profile UUID")
    return profile["UUID"]


def export_options(team, uuid):
    return dict(method="app-store-connect", destination="export", teamID=team, signingStyle="manual",
                signingCertificate="Apple Distribution", testFlightInternalTestingOnly=True,
                manageAppVersionAndBuildNumber=False, provisioningProfiles={BUNDLE: uuid})


def check_info(info, host, expires, version):
    require(info["CFBundleIdentifier"] == BUNDLE and info["CFBundleExecutable"] == APP, "bundle")
    require(info["CFBundleVersion"] == version and info["CFBundleShortVersionString"] == "0.1.0", "version")
    require(info["AccountPreviewHost"] == host and info["AccountPreviewExpires"] == expires, "preview")
    require(not {"NSMicrophoneUsageDescription", "CFBundleURLTypes", "ITSAppUsesNonExemptEncryption",
                 "NSSpeechRecognitionUsageDescription"}.intersection(info), "unexpected capability")


def inspect_app(app, host, expires, version, team=None):
    check_info(plistlib.loads((app / "Info.plist").read_bytes()), host, expires, version)
    require(not (app / "PlugIns").exists(), "embedded extension")
    executable = (app / APP).read_bytes()
    require(b"authorizationCode" in executable and not any(item in executable for item in
            (b"AVAudioRecorder", b"CaptureBrowserLogin", b"DCAppAttestService", b"X-Phrabit-Voice-Ticket")), "binary")
    if team:
        run("codesign", "--verify", "--strict", app, stage="code signature")
        with tempfile.TemporaryDirectory() as directory:
            signed = Path(directory) / "signed.plist"
            run("codesign", "-d", "--xml", "--entitlements", signed, app, stage="signed entitlements")
            validate_entitlements(plistlib.loads(signed.read_bytes()), team)
    else:
        require(not (app / "_CodeSignature").exists() and not (app / "embedded.mobileprovision").exists(), "unsigned")


def take(name):
    value = os.environ.pop(name, "")
    require(value, "missing " + name)
    return value


def build(temp, host, expires, version, team=None, uuid=None):
    args = ["xcodebuild", "-project", APP + ".xcodeproj", "-scheme", APP, "-configuration", "Release",
            "-destination", "generic/platform=iOS", "-derivedDataPath", temp / "derived",
            "PHRABIT_ACCOUNTS_HOST=" + host, "PHRABIT_ACCOUNTS_EXPIRES=" + expires,
            "CURRENT_PROJECT_VERSION=" + version]
    if not team:
        run(*args, "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "build", stage="unsigned build")
        inspect_app(temp / "derived/Build/Products/Release-iphoneos/PhrabitAccounts.app", host, expires, version)
        return
    archive = temp / "pilot.xcarchive"
    run(*args, "-archivePath", archive, "CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=Apple Distribution",
        "DEVELOPMENT_TEAM=" + team, "PROVISIONING_PROFILE_SPECIFIER=" + uuid, "archive", stage="pilot archive")
    inspect_app(archive / "Products/Applications/PhrabitAccounts.app", host, expires, version, team)
    options = temp / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps(export_options(team, uuid)))
    exported = temp / "export"
    run("xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", exported,
        "-exportOptionsPlist", options, stage="internal export")
    packages = list(exported.glob("*.ipa"))
    require(len(packages) == 1, "one IPA")
    run("ditto", "-x", "-k", packages[0], temp / "inspect", stage="IPA extraction")
    inspect_app(temp / "inspect/Payload/PhrabitAccounts.app", host, expires, version, team)
    return packages[0]


def sign(temp, package):
    team = take("APPLE_TEAM_ID")
    host = take("IOS_ACCOUNTS_HOST")
    require(re.fullmatch(HOST, host), "test host")
    version = take("GITHUB_RUN_NUMBER") + "." + take("GITHUB_RUN_ATTEMPT")
    require(re.fullmatch(r"[1-9][0-9]{0,3}\.[1-9][0-9]?", version), "build number")
    expires = str(int(time.time()) + 7 * 86400)
    sign_pilot_package(temp, package, team, lambda uuid: build(temp, host, expires, version, team, uuid))
    print("Verified internal-only account build " + version)


def sign_pilot_package(temp, package, team, create_archive, *, verify_profile=None):
    certificate = temp / "distribution.p12"
    certificate.write_bytes(base64.b64decode(take("IOS_SIGNING_CERTIFICATE_BASE64"), validate=True))
    password = take("IOS_SIGNING_CERTIFICATE_PASSWORD")
    profile = temp / "accounts.mobileprovision"
    profile.write_bytes(base64.b64decode(take("IOS_ACCOUNTS_PROFILE_BASE64"), validate=True))
    verify = profile_uuid if verify_profile is None else verify_profile
    uuid = verify(plistlib.loads(run("security", "cms", "-D", "-i", profile, stage="profile decode")), team)
    previous = re.findall(r'"([^"]+)"', run("security", "list-keychains", "-d", "user").decode())
    require(previous, "no keychain")
    keychain = temp / "pilot.keychain-db"
    unlock = secrets.token_urlsafe(32)
    with ExitStack() as cleanup:
        for folder in ("Library/MobileDevice", "Library/Developer/Xcode/UserData"):
            destination = Path.home() / folder / "Provisioning Profiles" / (uuid + ".mobileprovision")
            destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with destination.open("xb") as output:
                cleanup.callback(destination.unlink, missing_ok=True)
                output.write(profile.read_bytes())
        run("security", "create-keychain", "-p", unlock, keychain, stage="keychain create")
        cleanup.callback(run, "security", "delete-keychain", keychain)
        cleanup.callback(run, "security", "list-keychains", "-d", "user", "-s", *previous)
        run("security", "unlock-keychain", "-p", unlock, keychain, stage="keychain unlock")
        run("security", "import", certificate, "-P", password, "-k", keychain,
            "-T", "/usr/bin/codesign", "-T", "/usr/bin/security", stage="certificate import")
        run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-k", unlock, keychain)
        run("security", "list-keychains", "-d", "user", "-s", keychain, *previous)
        ipa = create_archive(uuid)
        require(not package.exists(), "duplicate IPA")
        shutil.copyfile(ipa, package)
        package.with_suffix(".sha256").write_text(hashlib.sha256(package.read_bytes()).hexdigest())


def upload(package):
    identifier = take("ASC_KEY_ID")
    issuer = take("ASC_ISSUER_ID")
    require(re.fullmatch("[A-Z0-9]{10}", identifier) and re.fullmatch("[a-fA-F0-9-]{36}", issuer), "upload identity")
    require(hashlib.sha256(package.read_bytes()).hexdigest() == package.with_suffix(".sha256").read_text(), "package")
    private = base64.b64decode(take("ASC_PRIVATE_KEY_BASE64"), validate=True)
    path = Path.home() / ".appstoreconnect/private_keys" / ("AuthKey_" + identifier + ".p8")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with ExitStack() as cleanup:
        with path.open("xb") as output:
            cleanup.callback(path.unlink, missing_ok=True)
            output.write(private)
        run("xcrun", "altool", "--upload-app", "--type", "ios", "-f", package,
            "--apiKey", identifier, "--apiIssuer", issuer, stage="internal upload")
    print("Submitted to Apple for internal testing only")


def main(stage):
    os.umask(0o077)
    require(sys.platform == "darwin" and os.environ.get("GITHUB_REPOSITORY") == "renponpon/phrabit-ios-prototype"
            and os.environ.get("GITHUB_REF") == "refs/heads/main" and os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch",
            "wrong runner")
    runner = Path(os.environ["RUNNER_TEMP"]).resolve(strict=True)
    package = runner / "isolated-accounts.ipa"
    if stage == "clean":
        package.unlink(missing_ok=True)
        package.with_suffix(".sha256").unlink(missing_ok=True)
        return
    if stage == "upload":
        upload(package)
        return
    with tempfile.TemporaryDirectory(dir=runner) as directory:
        temp = Path(directory)
        if stage == "sign":
            sign(temp, package)
            return
        require(stage in ("project", "verify"), "unknown stage")
        require(run("xcodebuild", "-version").splitlines()[0] == b"Xcode 27.2", "Xcode version")
        require(run("xcrun", "--sdk", "iphoneos", "--show-sdk-version").strip() == b"27.2", "SDK version")
        run("xcodegen", "generate", "--spec", "account-pilot.yml")
        require(plistlib.loads((ROOT / "Generated/Accounts.entitlements").read_bytes()) == {SIGN_IN: ["Default"]}, "entitlements")
        if stage == "verify":
            build(temp, "phrabit-accounts1234-beta-web.vercel.app", "1", "1.1")


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except PilotError as error:
        sys.exit("Pilot stopped: " + str(error))
    except Exception as error:
        sys.exit("Pilot stopped: " + type(error).__name__)
