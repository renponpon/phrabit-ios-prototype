import base64
import hashlib
import json
import os
import re
import sys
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

    def test_no_other_secrets_or_distribution(self):
        root = Path(__file__).resolve().parents[1]
        flow = (root / ".github/workflows/ios-text-pilot-internal.yml").read_text(encoding="utf-8")
        before, internal = flow.split("  internal:\n")
        self.assertNotIn("secrets.", before)
        self.assertIn("environment: ios-testflight", internal)
        self.assertIn("needs: verify", internal)
        self.assertEqual(internal.count("node scripts/offline-owner.mjs"), 2)
        self.assertEqual(set(re.findall(r"secrets\.(\w+)", internal)), {
            "IOS_TERRA_PILOT_CONFIG", "APPLE_TEAM_ID", "IOS_SIGNING_CERTIFICATE_BASE64",
            "IOS_SIGNING_CERTIFICATE_PASSWORD", "ASC_PRIVATE_KEY_BASE64", "ASC_KEY_ID", "ASC_ISSUER_ID",
        })
        self.assertNotIn("upload-artifact", flow)
        self.assertNotIn("pull_request", flow)
        self.assertNotIn("push:", flow)
        self.assertTrue(pilot.export_options("T123456789", "synthetic")["testFlightInternalTestingOnly"])
