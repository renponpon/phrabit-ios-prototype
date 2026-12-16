import os
import plistlib
import re
import sys
import tempfile
from pathlib import Path

import account_distribution as pilot
from account_distribution import PilotError, require, run, take


LAB = Path(__file__).resolve().parents[1] / "native/ios/OfflineLab"
APP = "PhrabitOfflineLab"
REPO = "renponpon/phrabit-ios-prototype"
WORKFLOW = REPO + "/.github/workflows/ios-offline-testflight.yml@refs/heads/main"
MIC_KEYS = {"NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"}
BLOCKED_KEYS = MIC_KEYS | {
    "AccountPreviewHost", "AccountPreviewExpires", "NSAppTransportSecurity", "CFBundleURLTypes",
    "UIBackgroundModes", "ITSAppUsesNonExemptEncryption", "NSExtension", "LSApplicationQueriesSchemes",
}


def build_number(number, attempt):
    require(re.fullmatch(r"[1-9][0-9]{0,3}", number) and int(number) <= 9996, "run number")
    require(re.fullmatch(r"[1-9][0-9]?", attempt), "attempt")
    return str(3 + int(number)) + "." + attempt


def validate_context(env, stage):
    require(stage in ("verify", "project", "sign", "upload", "clean"), "unknown stage")
    require(env.get("RUNNER_ENVIRONMENT") == "github-hosted" and env.get("RUNNER_ARCH") == "ARM64", "runner")
    require(env.get("GITHUB_REPOSITORY") == REPO and env.get("GITHUB_WORKFLOW_REF") == WORKFLOW, "workflow")
    require(env.get("GITHUB_REF") == "refs/heads/main" and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch", "trigger")
    require(pilot.BUNDLE == "com.phrabit.accounts" and "IOS_ACCOUNTS_HOST" not in env, "pilot isolation")
    require(not any(name in env for name in ("IOS_APP_PROFILE_BASE64", "IOS_CONTROL_PROFILE_BASE64")), "main profile")
    if stage != "clean":
        require(re.fullmatch("[a-f0-9]{40}", env.get("GITHUB_SHA", "")) and
                env.get("GITHUB_SHA") == env.get("REVIEWED_SHA"), "unreviewed commit")
    if stage not in ("verify", "clean"):
        require(env.get("OWNER_ONLY") == "true", "unsigned only")


def fixed_info(original):
    require(MIC_KEYS.issubset(original), "unexpected lab template")
    result = {name: value for name, value in original.items() if name not in MIC_KEYS}
    require(not BLOCKED_KEYS.intersection(result), "unsafe template")
    return result


def check_info(info, version):
    require(info["CFBundleIdentifier"] == pilot.BUNDLE and info["CFBundleExecutable"] == APP, "bundle")
    require(info["CFBundleVersion"] == version and info["CFBundleShortVersionString"] == "0.1.0", "version")
    require(info["CFBundleDisplayName"] == "Phrabit 比較" and info["UIDeviceFamily"] == [1], "iPhone app")
    require(not BLOCKED_KEYS.intersection(info), "unexpected capability")


def check_entitlements(values, team):
    identifier = team + "." + pilot.BUNDLE
    require(values.get("application-identifier") == identifier, "signed app")
    require(values.get("com.apple.developer.team-identifier") == team, "signed team")
    require(values.get("get-task-allow", False) is False, "debugging")
    require(values.get("keychain-access-groups", []) in ([], [identifier]), "shared keychain")
    require(set(values) <= {"application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
                            "keychain-access-groups", "beta-reports-active"}, "unexpected entitlement")


def inspect_app(app, version, team=None):
    check_info(plistlib.loads((app / "Info.plist").read_bytes()), version)
    for name in ("Cases.json", "QualityChecks.json", "Quality.js"):
        resource = app / name
        require(resource.is_file() and not resource.is_symlink()
                and resource.read_bytes() == (LAB / name).read_bytes(), "fixed resources")
    require(not (app / "PlugIns").exists() and not list(app.rglob("*.appex")), "extension")
    binary = (app / APP).read_bytes()
    forbidden = (b"AVAudioRecorder", b"AVAudioApplication", b"SpeechTranscriber", b"WKWebView", b"ASWebAuthentication",
                 b"ASAuthorizationAppleID", b"DCAppAttestService", b"AccountPreviewHost", b"X-Phrabit-", b"URLSession")
    require(b"Translation.framework" in binary and not any(value in binary for value in forbidden), "offline binary")
    if team is None:
        require(not (app / "_CodeSignature").exists() and not (app / "embedded.mobileprovision").exists(), "unsigned")
        return
    run("codesign", "--verify", "--strict", app, stage="signature")
    with tempfile.TemporaryDirectory() as directory:
        signed = Path(directory) / "signed.plist"
        run("codesign", "-d", "--xml", "--entitlements", signed, app, stage="entitlements")
        check_entitlements(plistlib.loads(signed.read_bytes()), team)


def prepare():
    require(run("xcodebuild", "-version").splitlines()[0] == b"Xcode 27.2", "Xcode version")
    require(run("xcrun", "--sdk", "iphoneos", "--show-sdk-version").strip() == b"27.2", "SDK version")
    require(run("git", "rev-parse", "HEAD").decode().strip() == os.environ["REVIEWED_SHA"], "checkout")
    run("xcodegen", "generate", "--spec", LAB / "project.yml", "--project", LAB, stage="project")
    original = plistlib.loads((LAB / "Generated/Lab-Info.plist").read_bytes())
    (LAB / "Generated/Fixed-Info.plist").write_bytes(plistlib.dumps(fixed_info(original)))


def build_args(temp, version):
    return ["xcodebuild", "-project", LAB / (APP + ".xcodeproj"), "-scheme", APP, "-configuration", "Release",
            "-destination", "generic/platform=iOS", "-derivedDataPath", temp / "derived",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS=PHRABIT_FIXED_LAB",
            "INFOPLIST_FILE=" + str(LAB / "Generated/Fixed-Info.plist"), "CODE_SIGN_ENTITLEMENTS=",
            "PRODUCT_BUNDLE_IDENTIFIER=" + pilot.BUNDLE, "CURRENT_PROJECT_VERSION=" + version]


def archive(temp, version, team, uuid):
    bundle = temp / "comparison.xcarchive"
    run(*build_args(temp, version), "-archivePath", bundle, "CODE_SIGN_STYLE=Manual",
        "CODE_SIGN_IDENTITY=Apple Distribution", "DEVELOPMENT_TEAM=" + team,
        "PROVISIONING_PROFILE_SPECIFIER=" + uuid, "archive", stage="archive")
    inspect_app(bundle / "Products/Applications" / (APP + ".app"), version, team)
    options = pilot.export_options(team, uuid)
    require(options["testFlightInternalTestingOnly"] is True and options["destination"] == "export" and
            options["provisioningProfiles"] == {pilot.BUNDLE: uuid}, "internal-only export")
    config = temp / "ExportOptions.plist"
    config.write_bytes(plistlib.dumps(options))
    exported = temp / "export"
    run("xcodebuild", "-exportArchive", "-archivePath", bundle, "-exportPath", exported,
        "-exportOptionsPlist", config, stage="internal export")
    packages = list(exported.glob("*.ipa"))
    require(len(packages) == 1, "one IPA")
    extracted = temp / "inspect"
    run("ditto", "-x", "-k", packages[0], extracted, stage="IPA extraction")
    apps = list((extracted / "Payload").glob("*.app"))
    require(len(apps) == 1 and apps[0].name == APP + ".app", "single app")
    inspect_app(apps[0], version, team)
    return packages[0]


def main(stage):
    os.umask(0o077)
    require(sys.platform == "darwin", "macOS required")
    validate_context(os.environ, stage)
    runner = Path(os.environ["RUNNER_TEMP"]).resolve(strict=True)
    package = runner / "offline-comparison.ipa"
    if stage == "clean":
        package.unlink(missing_ok=True)
        package.with_suffix(".sha256").unlink(missing_ok=True)
        return
    version = build_number(take("GITHUB_RUN_NUMBER"), take("GITHUB_RUN_ATTEMPT"))
    if stage in ("project", "verify"):
        prepare()
    if stage == "project":
        return
    if stage == "upload":
        require(os.environ.get("CHECKED_AUDIENCE") == os.environ["GITHUB_SHA"], "owner check")
        pilot.upload(package)
        return
    with tempfile.TemporaryDirectory(dir=runner) as directory:
        temp = Path(directory)
        if stage == "verify":
            run(*build_args(temp, version), "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
                "build", stage="unsigned fixed lab")
            inspect_app(temp / "derived/Build/Products/Release-iphoneos" / (APP + ".app"), version)
            print("Unsigned fixed-text comparison verified: " + version)
        elif stage == "sign":
            team = take("APPLE_TEAM_ID")
            pilot.sign_pilot_package(temp, package, team, lambda uuid: archive(temp, version, team, uuid))
            print("Verified internal-only fixed-text comparison: " + version)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except PilotError as error:
        sys.exit("Comparison stopped: " + str(error))
    except Exception as error:
        sys.exit("Comparison stopped: " + type(error).__name__)
