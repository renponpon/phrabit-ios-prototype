import base64
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from account_distribution import PilotError, export_options, require, run, sign_pilot_package, take, upload
from offline_distribution import BLOCKED_KEYS, MIC_KEYS, check_entitlements
from text_pilot_profile import ATTEST, BUNDLE, PILOT, check_config, validate_profile


REPO = "renponpon/phrabit-ios-prototype"
WORKFLOW = REPO + "/.github/workflows/ios-text-pilot-internal.yml@refs/heads/main"
APP = "PhrabitTextPilot"
VOICE_BUILD = "16.1"
DAILY_BUILD = "21.1"
FIRST_UPLOAD_RUN = 2
HOST = r"phrabit-text-pilot-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app"


def context(env, stage):
    require(stage in ("verify", "project", "sign", "upload", "clean"), "stage")
    require(env.get("RUNNER_ENVIRONMENT") == "github-hosted" and env.get("RUNNER_ARCH") == "ARM64", "runner")
    require(env.get("GITHUB_REPOSITORY") == REPO and env.get("GITHUB_WORKFLOW_REF") == WORKFLOW, "workflow")
    require(env.get("GITHUB_REF") == "refs/heads/main" and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch", "trigger")
    require(env.get("OWNER_ONLY") == "true" and re.fullmatch("[0-9a-f]{40}", env.get("GITHUB_SHA", "")) and
            env["GITHUB_SHA"] == env.get("REVIEWED_SHA"), "owner only")
    require(not {"IOS_APP_PROFILE_BASE64", "IOS_CONTROL_PROFILE_BASE64", "IOS_ACCOUNTS_PROFILE_BASE64",
                 "IOS_ACCOUNTS_HOST"}.intersection(env), "other app")
    number, attempt = env["GITHUB_RUN_NUMBER"], env["GITHUB_RUN_ATTEMPT"]
    require(re.fullmatch("[1-9][0-9]{0,2}", number) and re.fullmatch("[1-9][0-9]?", attempt), "run number")
    require(int(number) >= FIRST_UPLOAD_RUN, "pre-upload run")
    version = str(12 + int(number) - FIRST_UPLOAD_RUN) + "." + attempt
    if env.get("VOICE_PILOT") or int(number) >= 5:
        require(version in (VOICE_BUILD, DAILY_BUILD) and version == env.get("VOICE_PILOT"), "voice build not approved")
    return version


def configuration(encoded, digest):
    raw = base64.b64decode(encoded, validate=True)
    require(hashlib.sha256(raw).hexdigest() == digest, "unexpected configuration")
    value = json.loads(raw)
    require(set(value) == {"host", "profile", "certificate"} and re.fullmatch(HOST, value["host"]), "preview host")
    require(re.fullmatch("[0-9a-f]{64}", value["certificate"]) and
            4096 <= len(base64.b64decode(value["profile"], validate=True)) <= 24576, "profile configuration")
    return value


def check_info(info, version, host):
    require(info["CFBundleIdentifier"] == BUNDLE == "com.phrabit.accounts" and
            info["CFBundleExecutable"] == APP and info["UIDeviceFamily"] == [1], "pilot app")
    require(info["CFBundleVersion"] == version and info["CFBundleShortVersionString"] == "0.1.0", "version")
    require(info["PhrabitTextPilotHost"] == host and re.fullmatch(HOST, host), "preview host")
    blocked = BLOCKED_KEYS
    if version in (VOICE_BUILD, DAILY_BUILD):
        require(info.get("MinimumOSVersion") == "27.0" and
                all(isinstance(info.get(key), str) and "端末内" in info[key] for key in MIC_KEYS) and
                "14.8秒" in info["NSMicrophoneUsageDescription"] and
                "OpenAI" in info["NSMicrophoneUsageDescription"], "voice disclosure")
        blocked = BLOCKED_KEYS - MIC_KEYS
    if version == DAILY_BUILD:
        require("音声は保存・送信しません" in info["NSMicrophoneUsageDescription"] and
                "確認した日本語だけ" in info["NSMicrophoneUsageDescription"], "daily disclosure")
    require(not (blocked | {"NSCameraUsageDescription", "NSLocalNetworkUsageDescription",
                            "UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace"}).intersection(info),
            "unexpected capability")


def signing_identity(app):
    with tempfile.TemporaryDirectory() as folder:
        result = subprocess.run(["/usr/bin/codesign", "--display", "--extract-certificates", app.resolve(strict=True)],
                                cwd=folder, capture_output=True, timeout=60)
        leaf = Path(folder) / "codesign0"
        require(result.returncode == 0 and leaf.is_file() and not leaf.is_symlink() and leaf.stat().st_size > 0,
                "signing identity")
        return hashlib.sha256(leaf.read_bytes()).hexdigest()


def verify_voice_symbols(executable):
    imports = run("xcrun", "nm", "-u", "-j", executable.resolve(strict=True), stage="voice imports")
    result = subprocess.run(["xcrun", "swift-demangle"], input=imports, capture_output=True, timeout=60)
    require(result.returncode == 0 and result.stdout, "voice symbol decoding")
    symbols = result.stdout
    require(b"AVAudioEngine" in symbols, "voice input engine")
    require(b"Speech.SpeechAnalyzer" in symbols, "on-device analyzer")
    require(b"Speech.SpeechTranscriber" in symbols, "on-device transcriber")
    require(b"SFSpeechRecognizer" not in symbols and b"AVAudioRecorder" not in symbols, "voice isolation")


def inspect(app, version, host, team=None, certificate=None):
    check_info(plistlib.loads((app / "Info.plist").read_bytes()), version, host)
    require(not (app / "PlugIns").exists() and not list(app.rglob("*.appex")), "extension")
    binary = (app / APP).read_bytes()
    require(all(item in binary for item in (b"WKWebView", b"DCAppAttestService", b"/api/beta/translate")),
            "pilot components")
    require(not any(item in binary for item in (b"AVAudioRecorder", b"SFSpeechRecognizer", b"api.openai.com",
            b"generativelanguage.googleapis.com", b"supabase.co", b"x-vercel-protection-bypass")), "pilot isolation")
    if version in (VOICE_BUILD, DAILY_BUILD):
        verify_voice_symbols(app / APP)
    if version == DAILY_BUILD:
        require(b"phrabit-daily-zh-v1" in binary and
                all((app / name).is_file() for name in ("Meaning.js", "Quality.js", "StudyNotes.js", "PrivacyInfo.xcprivacy")),
                "daily resources")
    if team is None:
        require(not (app / "_CodeSignature").exists() and not (app / "embedded.mobileprovision").exists(), "unsigned")
        return
    run("codesign", "--verify", "--strict", app, stage="signature")
    with tempfile.TemporaryDirectory() as folder:
        entitlements = Path(folder) / "signed.plist"
        run("codesign", "-d", "--xml", "--entitlements", entitlements, app, stage="signed entitlements")
        values = plistlib.loads(entitlements.read_bytes())
        require(values.pop(ATTEST, None) == "production", "TestFlight App Attest")
        check_entitlements(values, team)
    require(signing_identity(app) == certificate, "certificate")


def build_args(temp, version, host):
    return ["xcodebuild", "-project", PILOT / (APP + ".xcodeproj"), "-scheme", APP, "-configuration", "Release",
            "-destination", "generic/platform=iOS", "-derivedDataPath", temp / "derived",
            "PILOT_PREVIEW_HOST=" + host, "CURRENT_PROJECT_VERSION=" + version]


def archive(temp, version, config, team, uuid):
    bundle = temp / "pilot.xcarchive"
    host = config["host"]
    run(*build_args(temp, version, host), "-archivePath", bundle, "CODE_SIGN_STYLE=Manual",
        "CODE_SIGN_IDENTITY=Apple Distribution", "DEVELOPMENT_TEAM=" + team,
        "PROVISIONING_PROFILE_SPECIFIER=" + uuid, "archive", stage="pilot archive")
    inspect(bundle / "Products/Applications" / (APP + ".app"), version, host, team, config["certificate"])
    options = export_options(team, uuid)
    require(options["testFlightInternalTestingOnly"] is True and options["destination"] == "export" and
            options["provisioningProfiles"] == {BUNDLE: uuid}, "internal only")
    plist = temp / "ExportOptions.plist"
    plist.write_bytes(plistlib.dumps(options))
    exported = temp / "export"
    run("xcodebuild", "-exportArchive", "-archivePath", bundle, "-exportPath", exported,
        "-exportOptionsPlist", plist, stage="internal export")
    packages = list(exported.glob("*.ipa"))
    require(len(packages) == 1, "one package")
    extracted = temp / "extracted"
    run("ditto", "-x", "-k", packages[0], extracted, stage="inspection")
    apps = list((extracted / "Payload").glob("*.app"))
    require(len(apps) == 1 and apps[0].name == APP + ".app", "single pilot")
    inspect(apps[0], version, host, team, config["certificate"])
    return packages[0]


def main(stage):
    os.umask(0o077)
    require(sys.platform == "darwin", "macOS")
    version = context(os.environ, stage)
    runner = Path(os.environ["RUNNER_TEMP"]).resolve(strict=True)
    package = runner / "terra-pilot.ipa"
    if stage == "clean":
        package.unlink(missing_ok=True)
        package.with_suffix(".sha256").unlink(missing_ok=True)
        return
    check_config()
    require(run("git", "rev-parse", "HEAD").decode().strip() == os.environ["REVIEWED_SHA"], "checkout")
    require(run("xcrun", "--sdk", "iphoneos", "--show-sdk-version").strip() == b"27.2", "SDK")
    if stage == "upload":
        require(os.environ.get("CHECKED_AUDIENCE") == os.environ["GITHUB_SHA"], "audience")
        upload(package)
        return
    if stage in ("verify", "project"):
        spec = {VOICE_BUILD: "voice.yml", DAILY_BUILD: "daily.yml"}.get(version, "project.yml")
        run("xcodegen", "generate", "--spec", PILOT / spec, "--project", PILOT, stage="pilot project")
    if stage == "project":
        return
    with tempfile.TemporaryDirectory(dir=runner) as folder:
        temp = Path(folder)
        if stage == "verify":
            host = "phrabit-text-pilot-synthetic-renponpons-projects.vercel.app"
            run(*build_args(temp, version, host), "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
                "PROVISIONING_PROFILE_SPECIFIER=", "build", stage="unsigned pilot")
            inspect(temp / "derived/Build/Products/Release-iphoneos" / (APP + ".app"), version, host)
        elif stage == "sign":
            team = take("APPLE_TEAM_ID")
            config = configuration(take("IOS_TERRA_PILOT_CONFIG"), take("CONFIG_DIGEST"))
            os.environ["IOS_ACCOUNTS_PROFILE_BASE64"] = config["profile"]
            sign_pilot_package(temp, package, team, lambda uuid: archive(temp, version, config, team, uuid),
                               verify_profile=lambda profile, owner: validate_profile(profile, owner, config["certificate"]))
        print("Verified text pilot " + stage + ": " + version)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except PilotError as error:
        sys.exit("Pilot stopped: " + str(error))
    except Exception as error:
        sys.exit("Pilot stopped: " + type(error).__name__)
