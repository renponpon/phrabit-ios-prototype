import base64
import hashlib
import json
import os
import plistlib
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import text_pilot_distribution as pilot
from account_distribution import PilotError


class TextPilotDistributionTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(GITHUB_REPOSITORY=pilot.REPO, GITHUB_WORKFLOW_REF=pilot.WORKFLOW,
                        RUNNER_ENVIRONMENT="github-hosted", RUNNER_ARCH="ARM64", GITHUB_REF="refs/heads/main",
                        GITHUB_EVENT_NAME="workflow_dispatch", OWNER_ONLY="true", REVIEWED_SHA="a"*40,
                        GITHUB_SHA="a"*40, GITHUB_RUN_NUMBER="2", GITHUB_RUN_ATTEMPT="1")
        self.host = "phrabit-text-pilot-synthetic-renponpons-projects.vercel.app"

    def test_approval_context(self):
        self.assertEqual(pilot.context(self.env, "sign"), "12.1")
        self.assertEqual(pilot.context(dict(self.env, GITHUB_RUN_ATTEMPT="2"), "upload"), "12.2")
        self.assertEqual(pilot.context(dict(self.env, GITHUB_RUN_NUMBER="3"), "sign"), "13.1")
        with self.assertRaises(PilotError):
            pilot.context(dict(self.env, GITHUB_RUN_NUMBER="1"), "sign")
        for key, value in (("GITHUB_SHA", "b"*40), ("GITHUB_REF", "refs/heads/other"), ("OWNER_ONLY", "false"),
                           ("GITHUB_EVENT_NAME", "push"), ("IOS_APP_PROFILE_BASE64", "example"),
                           ("IOS_ACCOUNTS_PROFILE_BASE64", "example"), ("RUNNER_ENVIRONMENT", "self-hosted")):
            with self.subTest(field=key), self.assertRaises(PilotError):
                pilot.context({**self.env, key: value}, "sign")

    def test_signing_identity_checks_only_the_leaf_and_cleans_up(self):
        app = Path(__file__).resolve().parent
        def extract(command, *, cwd, capture_output, timeout):
            self.assertEqual(command, ["/usr/bin/codesign", "--display", "--extract-certificates", app])
            self.assertTrue(capture_output)
            self.assertNotEqual(Path(cwd), app)
            (Path(cwd) / "codesign0").write_bytes(b"leaf")
            (Path(cwd) / "codesign1").write_bytes(b"issuer")
            return pilot.subprocess.CompletedProcess(command, 0)
        with patch.object(pilot.subprocess, "run", side_effect=extract) as runner:
            self.assertEqual(pilot.signing_identity(app), hashlib.sha256(b"leaf").hexdigest())
            self.assertFalse(Path(runner.call_args.kwargs["cwd"]).exists())
        for status in (0, 1):
            with patch.object(pilot.subprocess, "run", return_value=pilot.subprocess.CompletedProcess([], status)):
                with self.assertRaises(PilotError):
                    pilot.signing_identity(app)

    @unittest.skipUnless(sys.platform == "darwin", "requires Apple codesign")
    def test_actual_codesign_on_installed_xcode(self):
        xcode = Path(os.environ["DEVELOPER_DIR"]).parents[1]
        self.assertEqual(xcode.suffix, ".app")
        self.assertRegex(pilot.signing_identity(xcode), r"^[a-f0-9]{64}$")

    def test_pin_and_preview(self):
        def config(host, change=False):
            raw = json.dumps(dict(profile=base64.b64encode(bytes(8000)).decode(), host=host, certificate="f"*64)).encode()
            return pilot.configuration(base64.b64encode(raw), hashlib.sha256(raw + (b"x" if change else b"")).hexdigest())
        self.assertEqual(config(self.host)["host"], self.host)
        with self.assertRaises(PilotError):
            config(self.host, True)
        for host in ("phrabit.com", "phrabit-text-pilot.vercel.app", self.host+".invalid", self.host+"/"):
            with self.assertRaises(PilotError):
                config(host)

    def test_no_recording_or_main_app(self):
        info = dict(CFBundleIdentifier="com.phrabit.accounts", CFBundleExecutable="PhrabitTextPilot",
                    CFBundleVersion="12.1", CFBundleShortVersionString="0.1.0", UIDeviceFamily=[1],
                    PhrabitTextPilotHost=self.host)
        pilot.check_info(info, "12.1", self.host)
        for key, value in (("CFBundleIdentifier", "com.phrabit.app"), ("CFBundleVersion", "42.1"),
                           ("PhrabitTextPilotHost", "another.example"), ("NSMicrophoneUsageDescription", "voice"),
                           ("NSCameraUsageDescription", "camera"), ("ITSAppUsesNonExemptEncryption", False)):
            with self.assertRaises(PilotError):
                pilot.check_info({**info, key: value}, "12.1", self.host)

    def test_voice_requires_explicit_version_and_local_processing(self):
        voice = dict(self.env, GITHUB_RUN_NUMBER="6", VOICE_PILOT="16.1")
        self.assertEqual(pilot.context(voice, "verify"), "16.1")
        for invalid in ({"GITHUB_RUN_ATTEMPT": "2"}, {"GITHUB_RUN_NUMBER": "5"}, {"VOICE_PILOT": "15.1"}, {"VOICE_PILOT": ""}):
            with self.assertRaises(PilotError):
                pilot.context({**voice, **invalid}, "sign")
        info = dict(CFBundleIdentifier="com.phrabit.accounts", CFBundleExecutable="PhrabitTextPilot",
                    CFBundleVersion="16.1", CFBundleShortVersionString="0.1.0", UIDeviceFamily=[1],
                    PhrabitTextPilotHost=self.host, MinimumOSVersion="27.0",
                    NSMicrophoneUsageDescription="端末内で14.8秒、例文だけOpenAIへ",
                    NSSpeechRecognitionUsageDescription="日本語を端末内で認識")
        pilot.check_info(info, "16.1", self.host)
        daily = dict(voice, GITHUB_RUN_NUMBER="12", VOICE_PILOT="22.1")
        self.assertEqual(pilot.context(daily, "verify"), "22.1")
        for override in ({"GITHUB_RUN_ATTEMPT": "2"}, {"GITHUB_RUN_NUMBER": "13"}, {"VOICE_PILOT": "16.1"},
                         {"GITHUB_RUN_NUMBER": "11", "VOICE_PILOT": "21.1"},
                         {"GITHUB_RUN_NUMBER": "10", "VOICE_PILOT": "20.1"},
                         {"GITHUB_RUN_NUMBER": "9", "VOICE_PILOT": "19.1"},
                         {"GITHUB_RUN_NUMBER": "8", "VOICE_PILOT": "18.1"},
                         {"GITHUB_RUN_NUMBER": "7", "VOICE_PILOT": "17.1"}):
            with self.assertRaises(PilotError):
                pilot.context({**daily, **override}, "sign")
        daily_info = dict(info, CFBundleVersion="22.1")
        with self.assertRaises(PilotError):
            pilot.check_info(daily_info, "22.1", self.host)
        daily_info["NSMicrophoneUsageDescription"] = "端末内で14.8秒、音声は保存・送信しません。確認した日本語だけOpenAIへ"
        pilot.check_info(daily_info, "22.1", self.host)
        for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "UIBackgroundModes",
                    "NSAppTransportSecurity", "CFBundleURLTypes", "MinimumOSVersion", "ITSAppUsesNonExemptEncryption"):
            with self.assertRaises(PilotError):
                pilot.check_info({**info, key: "unexpected"}, "16.1", self.host)

    def test_sample_only_context_and_host_pin(self):
        sample = dict(self.env, GITHUB_RUN_NUMBER="13", INTEGRATION_PILOT="23.1")
        for stage in ("verify", "project", "sign", "upload", "clean"):
            self.assertEqual(pilot.context(sample, stage), "23.1")
        for override in ({"GITHUB_RUN_NUMBER": "12"}, {"GITHUB_RUN_NUMBER": "14"}, {"GITHUB_RUN_ATTEMPT": "2"},
                         {"VOICE_PILOT": "22.1"}, {"INTEGRATION_PILOT": ""}, {"INTEGRATION_PILOT": "42.1"}):
            with self.assertRaises(PilotError):
                pilot.context({**sample, **override}, "sign")
        self.assertIn(pilot.INTEGRATION_HOST_SHA256, (pilot.PILOT / "IntegratedPreview.swift").read_text(encoding="utf-8"))
        candidate = pilot.MOCK_HOST.replace("synthetic", "another")
        for host in (self.host, pilot.MOCK_HOST, candidate, candidate + "/", "phrabit.com"):
            with self.assertRaises(PilotError):
                pilot.require_integration_host(host)
        with patch.object(pilot, "INTEGRATION_HOST_SHA256", hashlib.sha256(candidate.encode()).hexdigest()):
            settings = pilot.build_args(Path("fixture"), "23.1", candidate)
            self.assertIn("PILOT_PREVIEW_HOST=invalid.example", settings)
            self.assertIn("INTEGRATION_PREVIEW_HOST=" + candidate, settings)
            with self.assertRaises(PilotError):
                pilot.build_args(Path("fixture"), "23.1", self.host)

    def test_integration_package_has_no_recording_translation_or_saved_data_access(self):
        info = dict(CFBundleIdentifier="com.phrabit.accounts", CFBundleExecutable=pilot.APP,
                    CFBundleVersion="23.1", CFBundleShortVersionString="0.1.0", UIDeviceFamily=[1],
                    PhrabitTextPilotHost="invalid.example", PhrabitIntegrationHost=pilot.MOCK_HOST,
                    MinimumOSVersion="27.0", CFBundleDisplayName="Phrabit β")
        for key, value in (("PhrabitTextPilotHost", self.host), ("PhrabitIntegrationHost", self.host),
                           ("NSMicrophoneUsageDescription", "audio"), ("NSSpeechRecognitionUsageDescription", "speech"),
                           ("NSCameraUsageDescription", "camera"), ("UIBackgroundModes", ["audio"]),
                           ("CFBundleIdentifier", "com.phrabit.app"), ("CFBundleVersion", "42.1")):
            with self.assertRaises(PilotError):
                pilot.check_info({**info, key: value}, "23.1", pilot.MOCK_HOST)
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            (app / "PrivacyInfo.xcprivacy").touch()
            binary = b"WKWebView phrabit:iphone-open /simulation.js " + pilot.INTEGRATION_HOST_SHA256.encode()
            (app / pilot.APP).write_bytes(binary)
            pilot.inspect(app, "23.1", pilot.MOCK_HOST)
            with self.assertRaisesRegex(PilotError, "integration host"):
                pilot.inspect(app, "23.1", pilot.MOCK_HOST, "T123456789")
            for marker in (b"AVAudioEngine", b"SpeechAnalyzer", b"/api/beta/translate", b"cards-v1.json",
                           b"TranslationSession", b"api.openai.com", b"DCAppAttestService"):
                (app / pilot.APP).write_bytes(binary + marker)
                with self.assertRaises(PilotError):
                    pilot.inspect(app, "23.1", pilot.MOCK_HOST)

    def test_integrated_study_requires_first_attempt_and_two_pinned_hosts(self):
        study = dict(self.env, GITHUB_RUN_NUMBER="15", INTEGRATION_PILOT="25.1")
        for stage in ("verify", "project", "sign", "upload", "clean"):
            self.assertEqual(pilot.context(study, stage), "25.1")
        for override in ({"GITHUB_RUN_NUMBER": "14"}, {"GITHUB_RUN_NUMBER": "16"}, {"GITHUB_RUN_ATTEMPT": "2"},
                         {"INTEGRATION_PILOT": "23.1"}, {"INTEGRATION_PILOT": "42.1"}, {"VOICE_PILOT": "22.1"},
                         {"IOS_INTEGRATION_PREVIEW_HOST_231": "old"}, {"IOS_INTEGRATION_PREVIEW_HOST_241": "old"}, {"OWNER_ONLY": "false"}):
            with self.assertRaises(PilotError):
                pilot.context({**study, **override}, "sign")
        settings = pilot.build_args(Path("fixture"), "25.1", self.host, pilot.MOCK_HOST)
        self.assertIn("INTEGRATION_PREVIEW_HOST=" + pilot.MOCK_HOST, settings)
        self.assertIn("PILOT_PREVIEW_HOST=" + self.host, settings)
        self.assertIn("STUDY_HOST_DIGEST=" + hashlib.sha256(pilot.MOCK_HOST.encode()).hexdigest(), settings)
        with self.assertRaises(PilotError):
            pilot.study_digest(self.host, pilot.MOCK_HOST, signed=True)
        api = self.host.replace("synthetic", "testapi")
        page = pilot.MOCK_HOST.replace("synthetic", "testpage")
        with patch.object(pilot, "STUDY_HOST_SHA256", hashlib.sha256(page.encode()).hexdigest()), \
             patch.object(pilot, "STUDY_API_SHA256", hashlib.sha256(api.encode()).hexdigest()):
            self.assertEqual(pilot.study_digest(api, page, signed=True), pilot.STUDY_HOST_SHA256)
            for server, host in ((api, None), (self.host, page), (api, pilot.MOCK_HOST), (api, page + "/"),
                                 (api, "phrabit.com"), (page, api), (api, page.replace("testpage", "another"))):
                with self.assertRaises(PilotError):
                    pilot.study_digest(server, host, signed=True)

    def test_study_package_requires_disclosure_and_rejects_simulation(self):
        info = dict(CFBundleIdentifier="com.phrabit.accounts", CFBundleExecutable=pilot.APP, UIDeviceFamily=[1],
                    CFBundleVersion="25.1", CFBundleShortVersionString="0.1.0", MinimumOSVersion="27.0",
                    CFBundleDisplayName="Phrabit β", PhrabitIntegrationHost=pilot.MOCK_HOST,
                    PhrabitTextPilotHost=self.host, StudyHostDigest=hashlib.sha256(pilot.MOCK_HOST.encode()).hexdigest(),
                    NSMicrophoneUsageDescription="端末内14.8秒。音声は保存・送信しません。解説付きの追加操作で日本語と訳文をOpenAIへ",
                    NSSpeechRecognitionUsageDescription="端末内認識。途中の認識結果は送りません。")
        for key, value in (("PhrabitTextPilotHost", "invalid.example"), ("StudyHostDigest", "0"*64),
                           ("PhrabitIntegrationHost", "phrabit.com"), ("CFBundleVersion", "42.1"),
                           ("NSMicrophoneUsageDescription", "端末内14.8秒OpenAI"), ("UIBackgroundModes", ["audio"])):
            with self.assertRaises(PilotError):
                pilot.check_info({**info, key: value}, "25.1", self.host, pilot.MOCK_HOST)
        with tempfile.TemporaryDirectory() as folder, patch.object(pilot, "verify_voice_symbols") as symbols:
            app = Path(folder)
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            for name in ("Meaning.js", "Quality.js", "StudyNotes.js", "PrivacyInfo.xcprivacy"):
                (app / name).touch()
            binary = (b"WKWebView DCAppAttestService /api/beta/translate phrabit-daily-zh-v1 phrabit:iphone-open "
                      b"phrabitChosen phrabit:study-status studyTarget phrabit:study-interrupted")
            (app / pilot.APP).write_bytes(binary)
            pilot.inspect(app, "25.1", self.host, study_host=pilot.MOCK_HOST)
            symbols.assert_called_once_with(app / pilot.APP)
            with self.assertRaises(PilotError):
                pilot.inspect(app, "25.1", self.host, "T123456789", study_host=pilot.MOCK_HOST)
            for invalid in (binary + b"/simulation.js", binary + b"api.openai.com", binary.replace(b"studyTarget", b"")):
                (app / pilot.APP).write_bytes(invalid)
                with self.assertRaises(PilotError):
                    pilot.inspect(app, "25.1", self.host, study_host=pilot.MOCK_HOST)

    def test_voice_imports_require_engine_and_decoded_analyzer_and_transcriber(self):
        imports = b"_OBJC_CLASS_$_AVAudioEngine\n_$s6Speech0A8AnalyzerCMa\n_$s6Speech0A11TranscriberCMa"
        decoded = b"AVAudioEngine\nSpeech.SpeechAnalyzer\nSpeech.SpeechTranscriber"
        with patch.object(pilot, "run", return_value=imports), patch.object(pilot.subprocess, "run") as demangle:
            for symbols in [decoded, *[decoded.replace(item, b"") for item in decoded.splitlines()],
                            decoded+b" SFSpeechRecognizer", decoded+b" AVAudioRecorder", imports]:
                demangle.return_value = pilot.subprocess.CompletedProcess([], 0, stdout=symbols)
                if symbols == decoded:
                    pilot.verify_voice_symbols(Path(__file__))
                    self.assertEqual(demangle.call_args.kwargs["input"], imports)
                else:
                    with self.assertRaises(PilotError):
                        pilot.verify_voice_symbols(Path(__file__))

    def test_sync_only_first_attempt_with_protected_settings(self):
        current = dict(self.env, GITHUB_RUN_NUMBER="16", INTEGRATION_PILOT="26.1")
        for stage in ("verify", "project", "sign", "upload", "clean"):
            self.assertEqual(pilot.context(current, stage), "26.1")
            if stage != "sign":
                with self.assertRaises(PilotError):
                    pilot.context(dict(current, IOS_SYNC_TARGET_261="fixture"), stage)
        for invalid in ({"OWNER_ONLY": "false"}, {"GITHUB_RUN_NUMBER": "15"}, {"GITHUB_RUN_ATTEMPT": "2"},
                        {"GITHUB_RUN_NUMBER": "17"}, {"INTEGRATION_PILOT": "25.1"}, {"INTEGRATION_PILOT": "42.1"},
                        {"VOICE_PILOT": "22.1"}, {"IOS_INTEGRATION_PREVIEW_HOST_251": "old"}):
            with self.subTest(invalid=invalid), self.assertRaises(PilotError):
                pilot.context({**current, **invalid}, "sign")

    def test_sync_requires_both_pins_and_never_builds_the_old_project(self):
        args = pilot.build_args(Path("fixture/temp"), "26.1", pilot.DISABLED_HOST, pilot.MOCK_HOST, pilot.MOCK_AUTH)
        self.assertEqual(args[2], Path("fixture/sync-only-261/TextPilot/PhrabitTextPilot.xcodeproj"))
        self.assertIn("UNIFIED_TEST_AUTH_ORIGIN=https://invalid.example", args)
        self.assertIn("PILOT_PREVIEW_HOST=invalid.example", args)
        with self.assertRaises(PilotError):
            pilot.sync_digest(pilot.DISABLED_HOST, pilot.MOCK_HOST, pilot.MOCK_AUTH, signed=True)
        project = "a"*20
        auth = "https://" + project + ".supabase.co"
        digest = hashlib.sha256(pilot.MOCK_HOST.encode()).hexdigest()
        with patch.object(pilot, "SYNC_HOST_SHA256", digest), patch.object(
                pilot, "SYNC_AUTH_SHA256", hashlib.sha256(project.encode()).hexdigest()):
            self.assertEqual(pilot.sync_digest(pilot.DISABLED_HOST, pilot.MOCK_HOST, auth, signed=True), digest)
            for host, screen, origin in ((self.host, pilot.MOCK_HOST, auth), (pilot.DISABLED_HOST, "phrabit.com", auth),
                                         (pilot.DISABLED_HOST, pilot.MOCK_HOST, auth + "/"),
                                         (pilot.DISABLED_HOST, pilot.MOCK_HOST, auth.replace("a"*20, "b"*20)),
                                         (pilot.DISABLED_HOST, pilot.MOCK_HOST.replace("synthetic", "different"), auth)):
                with self.assertRaises(PilotError):
                    pilot.sync_digest(host, screen, origin, signed=True)

    def test_sync_package_accepts_only_isolated_callback_and_no_legacy_transport(self):
        origin = "https://" + pilot.MOCK_HOST
        info = dict(CFBundleIdentifier=pilot.BUNDLE, CFBundleExecutable=pilot.APP, UIDeviceFamily=[1],
                    CFBundleVersion="26.1", CFBundleShortVersionString="0.1.0", MinimumOSVersion="27.0",
                    CFBundleURLTypes=[{"CFBundleURLSchemes": ["com.phrabit.accounts"]}], CFBundleDisplayName="Phrabit β",
                    PhrabitIntegrationHost=pilot.MOCK_HOST, PhrabitTextPilotHost=pilot.DISABLED_HOST,
                    StudyHostDigest=hashlib.sha256(pilot.MOCK_HOST.encode()).hexdigest(),
                    PhrabitTabsOrigin=origin, PhrabitGuestAPIOrigin=origin, PhrabitTabsAuthOrigin=pilot.MOCK_AUTH,
                    NSMicrophoneUsageDescription="最長14.8秒の音声を端末内で文字にします。音声は保存・送信しません。同期検証中は翻訳・音声認識とも端末内です。AI翻訳と解説生成は停止しています。",
                    NSSpeechRecognitionUsageDescription="端末内だけで日本語の音声を認識します。途中の認識結果は送りません。")
        for key, value in (("CFBundleURLTypes", [{"CFBundleURLSchemes": [pilot.BUNDLE,"com.phrabit.app"]}]),
                           ("CFBundleIdentifier", "com.phrabit.app"), ("CFBundleVersion", "25.1"),
                           ("PhrabitGuestAPIOrigin", "https://phrabit.com"), ("PhrabitTextPilotHost", self.host),
                           ("PhrabitTabsAuthOrigin", origin), ("PhrabitTabsOrigin", "https://phrabit.com"),
                           ("NSMicrophoneUsageDescription", "OpenAI"), ("UIBackgroundModes", ["audio"]),
                           ("StudyHostDigest", "a"*64), ("NSAppTransportSecurity", {})):
            with self.subTest(key=key), self.assertRaises(PilotError):
                pilot.check_info({**info,key:value}, "26.1", pilot.DISABLED_HOST, pilot.MOCK_HOST, pilot.MOCK_AUTH)
        with tempfile.TemporaryDirectory() as directory, patch.object(pilot, "verify_voice_symbols") as symbols:
            app = Path(directory)
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            for name in ("PrivacyInfo.xcprivacy", "Meaning.js", "Quality.js", "StudyNotes.js"):
                (app / name).touch()
            binary = (b"WKWebView phrabit:iphone-open phrabitAccountTap com.phrabit.accounts://auth/callback "
                      b".supabase.co phrabit:study-status " + pilot.SYNC_HOST_SHA256.encode() + pilot.SYNC_AUTH_SHA256.encode())
            def inspect(team=None):
                pilot.inspect(app, "26.1", pilot.DISABLED_HOST, team, study_host=pilot.MOCK_HOST, sync_auth=pilot.MOCK_AUTH)
            (app / pilot.APP).write_bytes(binary)
            inspect()
            symbols.assert_called_once_with(app / pilot.APP)
            with self.assertRaises(PilotError):
                inspect("T123456789")
            for forbidden in (b"studyTarget", b"api.openai.com", b"generativelanguage.googleapis.com",
                              b"/guest/capture", b"com.phrabit.app://auth/callback", b"x-vercel-protection-bypass",
                              b"abcdefghijklmnopqrst.supabase.co", b"/simulation.js"):
                (app / pilot.APP).write_bytes(binary + forbidden)
                with self.subTest(forbidden=forbidden), self.assertRaises(PilotError):
                    inspect()

    def test_candidate_first_attempt_and_sign_only_configuration(self):
        current = dict(self.env, GITHUB_RUN_NUMBER="21", INTEGRATION_PILOT="27.1")
        for stage in ("verify", "project", "sign", "upload", "clean"):
            self.assertEqual(pilot.context(current, stage), "27.1")
            for key in ("IOS_CANDIDATE_TARGET_271", "IOS_TERRA_PILOT_CONFIG"):
                if stage == "sign":
                    self.assertEqual(pilot.context({**current, key:"fixture"}, stage), "27.1")
                else:
                    with self.assertRaises(PilotError):
                        pilot.context({**current, key:"fixture"}, stage)
        for invalid in ({"OWNER_ONLY":"false"}, {"GITHUB_RUN_NUMBER":"16"}, {"GITHUB_RUN_NUMBER":"17"},
                        {"GITHUB_RUN_NUMBER":"18"}, {"GITHUB_RUN_NUMBER":"19"}, {"GITHUB_RUN_NUMBER":"20"},
                        {"GITHUB_RUN_NUMBER":"22"}, {"INTEGRATION_PILOT":"28.1"},
                        {"GITHUB_RUN_ATTEMPT":"2"}, {"INTEGRATION_PILOT":"26.1"}, {"INTEGRATION_PILOT":"42.1"},
                        {"VOICE_PILOT":"22.1"}, {"IOS_SYNC_TARGET_261":"old"}, {"IOS_INTEGRATION_PREVIEW_HOST_251":"old"}):
            with self.subTest(invalid=invalid), self.assertRaises(PilotError):
                pilot.context({**current, **invalid}, "sign")

    def test_candidate_requires_all_three_pins(self):
        fixture = (pilot.MOCK_API, pilot.MOCK_HOST, pilot.MOCK_AUTH)
        args = pilot.build_args(Path("fixture/temp"), "27.1", *fixture)
        self.assertEqual(args[2], Path("fixture/candidate-271/TextPilot/PhrabitTextPilot.xcodeproj"))
        self.assertIn("PILOT_PREVIEW_HOST=" + pilot.MOCK_API, args)
        with self.assertRaises(PilotError):
            pilot.sync_digest(*fixture, signed=True, candidate=True)
        screen = pilot.MOCK_HOST.replace("synthetic", "synthetic271")
        api = pilot.MOCK_API.replace("synthetic", "synthetic271")
        project = "a"*20
        auth = "https://" + project + ".supabase.co"
        def digest(value):
            return hashlib.sha256(value.encode()).hexdigest()
        with patch.object(pilot, "CANDIDATE_HOST_SHA256", digest(screen)), \
                patch.object(pilot, "STUDY_API_SHA256", digest(api)), \
                patch.object(pilot, "SYNC_AUTH_SHA256", digest(project)):
            self.assertEqual(pilot.sync_digest(api, screen, auth, signed=True, candidate=True), digest(screen))
            for invalid in ((pilot.DISABLED_HOST, screen, auth), (pilot.MOCK_API, screen, auth),
                            (api, pilot.MOCK_HOST, auth), (api, screen, auth + "/"), (api, screen, pilot.MOCK_AUTH),
                            (api, screen, auth.replace(project, "b"*20))):
                with self.subTest(invalid=invalid), self.assertRaises(PilotError):
                    pilot.sync_digest(*invalid, signed=True, candidate=True)

    def test_candidate_binary_and_consent(self):
        origin = "https://" + pilot.MOCK_HOST
        info = dict(CFBundleIdentifier=pilot.BUNDLE, CFBundleExecutable=pilot.APP, UIDeviceFamily=[1],
                    CFBundleVersion="27.1", CFBundleShortVersionString="0.1.0", MinimumOSVersion="27.0",
                    CFBundleURLTypes=[{"CFBundleURLSchemes": [pilot.BUNDLE]}], CFBundleDisplayName="Phrabit β",
                    PhrabitIntegrationHost=pilot.MOCK_HOST, PhrabitTextPilotHost=pilot.MOCK_API,
                    StudyHostDigest=hashlib.sha256(pilot.MOCK_HOST.encode()).hexdigest(),
                    PhrabitTabsOrigin=origin, PhrabitGuestAPIOrigin=origin, PhrabitTabsAuthOrigin=pilot.MOCK_AUTH,
                    NSMicrophoneUsageDescription="最長14.8秒の音声を端末内で文字にします。音声は保存・送信しません。Terra翻訳時は確認した文章をOpenAIに、同意後の解説生成時は原文・訳文・読みをGoogle Geminiに送ります。",
                    NSSpeechRecognitionUsageDescription="端末内だけで日本語の音声を認識します。途中の認識結果は送りません。")
        for key, value in (("CFBundleIdentifier", "com.phrabit.app"), ("PhrabitTextPilotHost", pilot.DISABLED_HOST),
                           ("NSMicrophoneUsageDescription", "OpenAI"), ("PhrabitTabsAuthOrigin", origin),
                           ("StudyHostDigest", pilot.SYNC_HOST_SHA256), ("NSAppTransportSecurity", {})):
            with self.subTest(key=key), self.assertRaises(PilotError):
                pilot.check_info({**info,key:value}, "27.1", pilot.MOCK_API, pilot.MOCK_HOST, pilot.MOCK_AUTH)
        with tempfile.TemporaryDirectory() as directory, patch.object(pilot, "verify_voice_symbols") as symbols:
            app = Path(directory)
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            for name in ("PrivacyInfo.xcprivacy", "Meaning.js", "Quality.js", "StudyNotes.js"):
                (app / name).touch()
            binary = (b"WKWebView phrabit:iphone-open phrabitAccountTap com.phrabit.accounts://auth/callback "
                      b"DCAppAttestService /api/beta/translate X-Phrabit-Build phrabit-daily-zh-v1 "
                      + pilot.CANDIDATE_HOST_SHA256.encode() + pilot.SYNC_AUTH_SHA256.encode())
            def inspect(team=None):
                pilot.inspect(app, "27.1", pilot.MOCK_API, team, study_host=pilot.MOCK_HOST, sync_auth=pilot.MOCK_AUTH)
            (app / pilot.APP).write_bytes(binary)
            inspect()
            symbols.assert_called_once_with(app / pilot.APP)
            with self.assertRaises(PilotError):
                inspect("T123456789")
            for invalid in (binary.replace(b"DCAppAttestService", b""), binary.replace(b"X-Phrabit-Build", b""),
                            binary + b"studyTarget", binary + b"api.openai.com", binary + b"/guest/capture",
                            binary.replace(pilot.CANDIDATE_HOST_SHA256.encode(), pilot.SYNC_HOST_SHA256.encode())):
                (app / pilot.APP).write_bytes(invalid)
                with self.assertRaises(PilotError):
                    inspect()

    def test_no_other_secrets_or_distribution(self):
        root = Path(__file__).resolve().parents[1]
        flow = (root / ".github/workflows/ios-text-pilot-internal.yml").read_text(encoding="utf-8")
        before, internal = flow.split("  internal:\n")
        self.assertNotIn("secrets.", before)
        self.assertIn('INTEGRATION_PILOT: "27.1"', before)
        self.assertIn("integrated-study.test.mjs", before)
        self.assertNotIn("VOICE_PILOT:", before)
        self.assertNotIn("IOS_INTEGRATION_PREVIEW_HOST_231", flow)
        self.assertNotIn("IOS_INTEGRATION_PREVIEW_HOST_251", flow)
        self.assertNotIn("IOS_SYNC_TARGET_261", flow)
        self.assertNotIn("IOS_CANDIDATE_TARGET_271", before)
        self.assertEqual(internal.count("secrets.IOS_CANDIDATE_TARGET_271"), 1)
        self.assertIn("environment: ios-testflight", internal)
        self.assertIn("needs: verify", internal)
        self.assertEqual(internal.count("node scripts/offline-owner.mjs"), 2)
        self.assertEqual(set(re.findall(r"secrets\.(\w+)", internal)), {
            "IOS_TERRA_PILOT_CONFIG", "IOS_CANDIDATE_TARGET_271", "APPLE_TEAM_ID", "IOS_SIGNING_CERTIFICATE_BASE64",
            "IOS_SIGNING_CERTIFICATE_PASSWORD", "ASC_PRIVATE_KEY_BASE64", "ASC_KEY_ID", "ASC_ISSUER_ID",
        })
        self.assertNotIn("upload-artifact", flow)
        self.assertNotIn("pull_request", flow)
        self.assertNotIn("push:", flow)
        self.assertTrue(pilot.export_options("T123456789", "synthetic")["testFlightInternalTestingOnly"])
