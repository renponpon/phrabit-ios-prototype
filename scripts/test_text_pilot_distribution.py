import base64
import hashlib
import json
import re
import unittest
from pathlib import Path

import text_pilot_distribution as pilot
from account_distribution import PilotError


class TextPilotDistributionTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(GITHUB_REPOSITORY=pilot.REPO, GITHUB_WORKFLOW_REF=pilot.WORKFLOW,
                        RUNNER_ENVIRONMENT="github-hosted", RUNNER_ARCH="ARM64", GITHUB_REF="refs/heads/main",
                        GITHUB_EVENT_NAME="workflow_dispatch", OWNER_ONLY="true", REVIEWED_SHA="a"*40,
                        GITHUB_SHA="a"*40, GITHUB_RUN_NUMBER="1", GITHUB_RUN_ATTEMPT="1")
        self.host = "phrabit-text-pilot-synthetic-renponpons-projects.vercel.app"

    def test_approval_context(self):
        self.assertEqual(pilot.context(self.env, "sign"), "12.1")
        self.assertEqual(pilot.context(dict(self.env, GITHUB_RUN_ATTEMPT="2"), "upload"), "12.2")
        for key, value in (("GITHUB_SHA", "b"*40), ("GITHUB_REF", "refs/heads/other"), ("OWNER_ONLY", "false"),
                           ("GITHUB_EVENT_NAME", "push"), ("IOS_APP_PROFILE_BASE64", "example"),
                           ("IOS_ACCOUNTS_PROFILE_BASE64", "example"), ("RUNNER_ENVIRONMENT", "self-hosted")):
            with self.subTest(field=key), self.assertRaises(PilotError):
                pilot.context({**self.env, key: value}, "sign")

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
