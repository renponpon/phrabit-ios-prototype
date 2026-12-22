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
DAILY_BUILD = "22.1"
INTEGRATION_BUILD = "23.1"
STUDY_BUILD = "25.1"
SYNC_BUILD = "26.1"
CANDIDATE_BUILD = "27.1"
CANDIDATE_RUN = "20"
CANDIDATE_HOST_SHA256 = "dd041bd8f32c6b74f7e2e7356c24f5b8369b029abce5d6336efdeb307e01289d"
SYNC_HOST_SHA256 = "b968ce40fb85e9feed9480c83d6d10d5837baddbc3c7a3e90eba8492df1c48df"
SYNC_AUTH_SHA256 = "34f9aba9cefba7372e95560573ca702cb13e4ad0b3aed770d52e3096ec8334f5"
DISABLED_HOST = "invalid.example"
MOCK_AUTH = "https://invalid.example"
STUDY_HOST_SHA256 = "9c5c91bd0aa6e1f5a6de2033c67ba204f0442c373e8cc071ad4baf4a905ed2fc"
STUDY_API_SHA256 = "efc5186cdd454462ef30af1023d9351f18efce86cc6b13a9ddd2a1a90394dc52"
MOCK_API = "phrabit-text-pilot-synthetic-renponpons-projects.vercel.app"
INTEGRATION_HOST_SHA256 = "7456dc3c58108b80d8c3f1f42c9222201e1d6c9f86d790ab7272a7991d6021f0"
MOCK_HOST = "phrabit-integration-preview-synthetic-renponpons-projects.vercel.app"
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
    if int(number) >= 17 or env.get("INTEGRATION_PILOT") == CANDIDATE_BUILD or "IOS_CANDIDATE_TARGET_271" in env:
        require(number == CANDIDATE_RUN and attempt == "1" and env.get("INTEGRATION_PILOT") == CANDIDATE_BUILD
                and not env.get("VOICE_PILOT")
                and not any(key.startswith(("IOS_INTEGRATION_PREVIEW_HOST_", "IOS_SYNC_TARGET_")) for key in env)
                and (stage == "sign" or not {"IOS_CANDIDATE_TARGET_271", "IOS_TERRA_PILOT_CONFIG"}.intersection(env)),
                "candidate build not approved")
        return CANDIDATE_BUILD
    version = str(12 + int(number) - FIRST_UPLOAD_RUN) + "." + attempt
    if int(number) >= 16 or env.get("INTEGRATION_PILOT") == SYNC_BUILD:
        require(version == SYNC_BUILD == env.get("INTEGRATION_PILOT") and not env.get("VOICE_PILOT")
                and not any(key.startswith("IOS_INTEGRATION_PREVIEW_HOST_") for key in env)
                and (stage == "sign" or "IOS_SYNC_TARGET_261" not in env), "sync build not approved")
    elif int(number) >= 14:
        require(version == STUDY_BUILD == env.get("INTEGRATION_PILOT") and not env.get("VOICE_PILOT")
                and not {"IOS_INTEGRATION_PREVIEW_HOST_231", "IOS_INTEGRATION_PREVIEW_HOST_241"}.intersection(env), "study build not approved")
    elif env.get("INTEGRATION_PILOT") or int(number) >= 13:
        require(version == INTEGRATION_BUILD == env.get("INTEGRATION_PILOT") and not env.get("VOICE_PILOT"),
                "integration build not approved")
    elif env.get("VOICE_PILOT") or int(number) >= 5:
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


def require_integration_host(host):
    require(re.fullmatch(r"phrabit-integration-preview-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app", host)
            and hashlib.sha256(host.encode()).hexdigest() == INTEGRATION_HOST_SHA256, "integration host")


def study_digest(host, study_host, *, signed=False):
    require(isinstance(study_host, str) and isinstance(host, str), "missing study hosts")
    digest = hashlib.sha256(study_host.encode()).hexdigest()
    if signed or (host, study_host) != (MOCK_API, MOCK_HOST):
        require(re.fullmatch(HOST, host) and hashlib.sha256(host.encode()).hexdigest() == STUDY_API_SHA256
                and re.fullmatch(r"phrabit-integration-preview-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app", study_host)
                and digest == STUDY_HOST_SHA256, "study host mismatch")
    return digest


def sync_digest(host, screen, auth, *, signed=False, candidate=False):
    require(all(isinstance(value, str) for value in (host, screen, auth)), "sync endpoints")
    digest = hashlib.sha256(screen.encode()).hexdigest()
    if not signed:
        require((host, screen, auth) == (MOCK_API if candidate else DISABLED_HOST, MOCK_HOST, MOCK_AUTH),
                "unsigned endpoints")
        return digest
    if candidate:
        require(re.fullmatch(HOST, host) and hashlib.sha256(host.encode()).hexdigest() == STUDY_API_SHA256,
                "unexpected translation target")
    else:
        require(host == DISABLED_HOST, "disabled translation")
    project = re.fullmatch(r"https://([a-z]{20})\.supabase\.co", auth)
    require(project and hashlib.sha256(project[1].encode()).hexdigest() == SYNC_AUTH_SHA256
            and re.fullmatch(r"phrabit-integration-preview-[a-z0-9]{9,16}-renponpons-projects\.vercel\.app", screen)
            and digest == (CANDIDATE_HOST_SHA256 if candidate else SYNC_HOST_SHA256), "unexpected sync target")
    return digest


def prepare_candidate(runner):
    script = PILOT.parents[2] / "scripts/prepare-unified.mjs"
    stage = Path(run("node", script, "--candidate", stage="isolated candidate sources").decode().strip())
    require(not stage.is_symlink() and stage.resolve(strict=True).parent == runner and
            re.fullmatch(r"phrabit-unified-[a-zA-Z0-9]{6}", stage.name), "sync staging directory")
    destination = runner / "candidate-271"
    require(not destination.exists() and not destination.is_symlink(), "duplicate sync project")
    stage.rename(destination)
    folder = destination / "TextPilot"
    for name in ("TextPilot.xcconfig", "TextPilot.entitlements"):
        require((folder / name).read_bytes() == (PILOT / name).read_bytes(), "sync signing settings")
    settings = (folder / "GuestTabsConfiguration.swift").read_text(encoding="utf-8")
    screen = (folder / "StudyScreen.swift").read_text(encoding="utf-8")
    bridge = (folder / "OriginalAccountBridge.swift").read_text(encoding="utf-8")
    lesson = (folder / "CandidateLesson.swift").read_text(encoding="utf-8")
    require(CANDIDATE_HOST_SHA256 in screen and CANDIDATE_HOST_SHA256 in settings and SYNC_AUTH_SHA256 in settings
            and "connecting = true" in screen and "URLRequest(" not in settings
            and 'action == "login"' in bridge and "CandidateLesson.issue(" in bridge
            and 'credentials:"same-origin"' in lesson and '"X-Phrabit-Build":"27.1"' in lesson,
            "unexpected candidate configuration")
    return folder


def check_info(info, version, host, study_host=None, sync_auth=None):
    require(info["CFBundleIdentifier"] == BUNDLE == "com.phrabit.accounts" and
            info["CFBundleExecutable"] == APP and info["UIDeviceFamily"] == [1], "pilot app")
    require(info["CFBundleVersion"] == version and info["CFBundleShortVersionString"] == "0.1.0", "version")
    if version in (SYNC_BUILD, CANDIDATE_BUILD):
        digest = sync_digest(host, study_host, sync_auth, signed=study_host != MOCK_HOST, candidate=version == CANDIDATE_BUILD)
        origin = "https://" + study_host
        require(info.get("PhrabitTextPilotHost") == host and info.get("PhrabitIntegrationHost") == study_host
                and info.get("StudyHostDigest") == digest and info.get("PhrabitTabsOrigin") == origin
                and info.get("PhrabitGuestAPIOrigin") == origin and info.get("PhrabitTabsAuthOrigin") == sync_auth
                and info.get("CFBundleURLTypes") == [{"CFBundleURLSchemes": [BUNDLE]}]
                and info.get("CFBundleDisplayName") == "Phrabit β", "isolated app")
    elif version == STUDY_BUILD:
        digest = study_digest(host, study_host)
        require(info.get("PhrabitIntegrationHost") == study_host and info.get("PhrabitTextPilotHost") == host
                and info.get("StudyHostDigest") == digest and info.get("CFBundleDisplayName") == "Phrabit β",
                "study preview only")
    elif version == INTEGRATION_BUILD:
        require(info.get("PhrabitIntegrationHost") == host and info.get("PhrabitTextPilotHost") == "invalid.example"
                and info.get("MinimumOSVersion") == "27.0" and info.get("CFBundleDisplayName") == "Phrabit β",
                "sample preview only")
        if host != MOCK_HOST:
            require_integration_host(host)
    else:
        require(info["PhrabitTextPilotHost"] == host and re.fullmatch(HOST, host)
                and not info.get("PhrabitIntegrationHost"), "preview host")
    blocked = BLOCKED_KEYS
    if version in (SYNC_BUILD, CANDIDATE_BUILD):
        disclosure = ("最長14.8秒の音声を端末内で文字にします。音声は保存・送信しません。Terra翻訳時は確認した文章をOpenAIに、同意後の解説生成時は原文・訳文・読みをGoogle Geminiに送ります。"
                      if version == CANDIDATE_BUILD else
                      "最長14.8秒の音声を端末内で文字にします。音声は保存・送信しません。同期検証中は翻訳・音声認識とも端末内です。AI翻訳と解説生成は停止しています。")
        require(info.get("MinimumOSVersion") == "27.0" and info.get("NSMicrophoneUsageDescription") == disclosure
                and info.get("NSSpeechRecognitionUsageDescription") ==
                "端末内だけで日本語の音声を認識します。途中の認識結果は送りません。", "sync disclosure")
        blocked = BLOCKED_KEYS - MIC_KEYS - {"CFBundleURLTypes"}
    if version in (VOICE_BUILD, DAILY_BUILD, STUDY_BUILD):
        require(info.get("MinimumOSVersion") == "27.0" and
                all(isinstance(info.get(key), str) and "端末内" in info[key] for key in MIC_KEYS) and
                "14.8秒" in info["NSMicrophoneUsageDescription"] and
                "OpenAI" in info["NSMicrophoneUsageDescription"], "voice disclosure")
        blocked = BLOCKED_KEYS - MIC_KEYS
    if version == STUDY_BUILD:
        require("音声は保存・送信しません" in info["NSMicrophoneUsageDescription"] and
                "解説付きの追加操作で日本語と訳文" in info["NSMicrophoneUsageDescription"] and
                "途中の認識結果は送りません" in info["NSSpeechRecognitionUsageDescription"], "study disclosure")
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


def inspect(app, version, host, team=None, certificate=None, study_host=None, sync_auth=None):
    check_info(plistlib.loads((app / "Info.plist").read_bytes()), version, host, study_host, sync_auth)
    require(not (app / "PlugIns").exists() and not list(app.rglob("*.appex")), "extension")
    binary = (app / APP).read_bytes()
    if version in (SYNC_BUILD, CANDIDATE_BUILD):
        candidate = version == CANDIDATE_BUILD
        sync_digest(host, study_host, sync_auth, signed=team is not None, candidate=candidate)
        pin = CANDIDATE_HOST_SHA256 if candidate else SYNC_HOST_SHA256
        if candidate:
            require(all(marker in binary for marker in (b"DCAppAttestService", b"/api/beta/translate",
                    b"X-Phrabit-Build", b"phrabit-daily-zh-v1")), "candidate transport")
        require(all(marker in binary for marker in (b"WKWebView", b"phrabit:iphone-open", b"phrabitAccountTap",
                b"com.phrabit.accounts://auth/callback", pin.encode(), SYNC_AUTH_SHA256.encode()))
                and not any(marker in binary for marker in (b"/simulation.js", b"studyTarget",
                b"com.phrabit.app://auth/callback", b"/guest/capture")) and
                not re.search(rb"[a-z]{20}\.supabase\.co", binary), "isolated sync bridge")
    elif version == INTEGRATION_BUILD:
        if team is not None:
            require_integration_host(host)
        require(all(item in binary for item in (b"WKWebView", b"phrabit:iphone-open", b"/simulation.js",
                                                 INTEGRATION_HOST_SHA256.encode())), "integration components")
        require(not any(item in binary for item in (b"AVAudioEngine", b"SpeechAnalyzer", b"SpeechTranscriber",
                b"DCAppAttestService", b"/api/beta/", b"phrabit-daily-zh-v1", b"cards-v1.json",
                b"TranslationSession", b"TrialDeviceConnection")), "sample isolation")
        require((app / "PrivacyInfo.xcprivacy").is_file() and not any(app.rglob("*.js")), "sample resources")
    else:
        require(all(item in binary for item in (b"WKWebView", b"DCAppAttestService", b"/api/beta/translate")),
                "pilot components")
    require(not any(item in binary for item in (b"AVAudioRecorder", b"SFSpeechRecognizer", b"api.openai.com",
            b"generativelanguage.googleapis.com", b"x-vercel-protection-bypass"))
            and (version in (SYNC_BUILD, CANDIDATE_BUILD) or b"supabase.co" not in binary), "pilot isolation")
    if version == STUDY_BUILD:
        study_digest(host, study_host, signed=team is not None)
        require(all(marker in binary for marker in (b"phrabit:iphone-open", b"phrabitChosen",
                b"phrabit:study-status", b"studyTarget", b"phrabit:study-interrupted"))
                and b"/simulation.js" not in binary, "integrated study bridge")
    if version in (VOICE_BUILD, DAILY_BUILD, STUDY_BUILD, SYNC_BUILD, CANDIDATE_BUILD):
        verify_voice_symbols(app / APP)
    if version in (DAILY_BUILD, STUDY_BUILD, SYNC_BUILD, CANDIDATE_BUILD):
        require((version == SYNC_BUILD or b"phrabit-daily-zh-v1" in binary) and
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


def build_args(temp, version, host, study_host=None, sync_auth=None):
    folder = PILOT
    settings = ["PILOT_PREVIEW_HOST=" + host]
    if version in (SYNC_BUILD, CANDIDATE_BUILD):
        candidate = version == CANDIDATE_BUILD
        digest = sync_digest(host, study_host, sync_auth, signed=study_host != MOCK_HOST, candidate=candidate)
        folder = temp.parent / ("candidate-271" if candidate else "sync-only-261") / "TextPilot"
        settings.extend(["INTEGRATION_PREVIEW_HOST=" + study_host, "STUDY_HOST_DIGEST=" + digest,
                         "UNIFIED_TEST_AUTH_ORIGIN=" + sync_auth])
    elif version == STUDY_BUILD:
        digest = study_digest(host, study_host)
        settings.extend(["INTEGRATION_PREVIEW_HOST=" + study_host, "STUDY_HOST_DIGEST=" + digest])
    elif version == INTEGRATION_BUILD:
        if host != MOCK_HOST:
            require_integration_host(host)
        settings = ["PILOT_PREVIEW_HOST=invalid.example", "INTEGRATION_PREVIEW_HOST=" + host]
    return ["xcodebuild", "-project", folder / (APP + ".xcodeproj"), "-scheme", APP, "-configuration", "Release",
            "-destination", "generic/platform=iOS", "-derivedDataPath", temp / "derived",
            *settings, "CURRENT_PROJECT_VERSION=" + version]


def archive(temp, version, config, team, uuid):
    bundle = temp / "pilot.xcarchive"
    host = config["host"]
    study_host = config.get("study_host")
    sync_auth = config.get("sync_auth")
    if version in (SYNC_BUILD, CANDIDATE_BUILD):
        sync_digest(host, study_host, sync_auth, signed=True, candidate=version == CANDIDATE_BUILD)
    if version == STUDY_BUILD:
        study_digest(host, study_host, signed=True)
    if version == INTEGRATION_BUILD:
        require_integration_host(host)
    run(*build_args(temp, version, host, study_host, sync_auth), "-archivePath", bundle, "CODE_SIGN_STYLE=Manual",
        "CODE_SIGN_IDENTITY=Apple Distribution", "DEVELOPMENT_TEAM=" + team,
        "PROVISIONING_PROFILE_SPECIFIER=" + uuid, "archive", stage="pilot archive")
    inspect(bundle / "Products/Applications" / (APP + ".app"), version, host, team, config["certificate"], study_host, sync_auth)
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
    inspect(apps[0], version, host, team, config["certificate"], study_host, sync_auth)
    return packages[0]


def main(stage):
    os.umask(0o077)
    require(sys.platform == "darwin", "macOS")
    version = context(os.environ, stage)
    require(version == CANDIDATE_BUILD, "only 27.1 may run")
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
        folder = prepare_candidate(runner)
        run("xcodegen", "generate", "--spec", folder / "study.yml", "--project", folder, stage="candidate project")
    if stage == "project":
        return
    with tempfile.TemporaryDirectory(dir=runner) as folder:
        temp = Path(folder)
        if stage == "verify":
            run(*build_args(temp, version, MOCK_API, MOCK_HOST, MOCK_AUTH), "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
                "PROVISIONING_PROFILE_SPECIFIER=", "build", stage="unsigned pilot")
            inspect(temp / "derived/Build/Products/Release-iphoneos" / (APP + ".app"), version, MOCK_API,
                    study_host=MOCK_HOST, sync_auth=MOCK_AUTH)
        elif stage == "sign":
            team = take("APPLE_TEAM_ID")
            config = configuration(take("IOS_TERRA_PILOT_CONFIG"), take("CONFIG_DIGEST"))
            target = json.loads(take("IOS_CANDIDATE_TARGET_271"))
            require(isinstance(target, dict) and set(target) == {"screen", "auth"}, "sync configuration")
            config.update(study_host=target["screen"], sync_auth=target["auth"])
            sync_digest(config["host"], config["study_host"], config["sync_auth"], signed=True, candidate=True)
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
