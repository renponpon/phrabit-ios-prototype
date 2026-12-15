import datetime
import re
import unittest
from pathlib import Path
from uuid import uuid4
import account_distribution as pilot


class PilotTests(unittest.TestCase):
    def setUp(self):
        self.team = "T123456789"
        self.entitlements = {
            "application-identifier": self.team + "." + pilot.BUNDLE,
            pilot.SIGN_IN: ["Default"], "get-task-allow": False, "beta-reports-active": True,
        }
        self.profile = {
            "TeamIdentifier": [self.team], "UUID": str(uuid4()), "Name": "Phrabit Accounts Pilot TestFlight",
            "ExpirationDate": datetime.datetime.now() + datetime.timedelta(days=30), "Entitlements": self.entitlements,
        }

    def test_profile_scope(self):
        self.assertEqual(pilot.profile_uuid(self.profile, self.team), self.profile["UUID"])
        for values in ({"Name": "Other"}, {"TeamIdentifier": ["B123456789"]}, {"ProvisionedDevices": []},
                       {"ProvisionsAllDevices": True}, {"ExpirationDate": datetime.datetime.now()}):
            with self.assertRaises(pilot.PilotError):
                pilot.profile_uuid({**self.profile, **values}, self.team)
        for fields in ({"application-identifier": self.team + ".com.phrabit.app"}, {pilot.SIGN_IN: []},
                       {"get-task-allow": True}, {"beta-reports-active": False},
                       {"com.apple.developer.devicecheck.appattest-environment": "production"},
                       {"com.apple.security.application-groups": ["group.test"]}):
            with self.assertRaises(pilot.PilotError):
                pilot.profile_uuid({**self.profile, "Entitlements": {**self.entitlements, **fields}}, self.team)

    def test_internal_export_only(self):
        options = pilot.export_options(self.team, self.profile["UUID"])
        self.assertTrue(options["testFlightInternalTestingOnly"])
        self.assertEqual(options["destination"], "export")
        self.assertEqual(options["provisioningProfiles"], {"com.phrabit.accounts": self.profile["UUID"]})
        self.assertFalse(options["manageAppVersionAndBuildNumber"])

    def test_host_and_bundle_boundaries(self):
        host = "phrabit-accountstest-beta-web.vercel.app"
        self.assertTrue(re.fullmatch(pilot.HOST, host))
        for other in ("phrabit.com", "phrabit-test-beta-web.vercel.app", host + ".invalid", host + "/"):
            self.assertFalse(re.fullmatch(pilot.HOST, other))
        info = dict(CFBundleIdentifier=pilot.BUNDLE, CFBundleExecutable=pilot.APP, CFBundleVersion="2.1",
                    CFBundleShortVersionString="0.1.0", AccountPreviewHost=host, AccountPreviewExpires="1")
        pilot.check_info(info, host, "1", "2.1")
        for fields in (dict(CFBundleIdentifier="com.phrabit.app"), dict(NSMicrophoneUsageDescription="audio"),
                       dict(CFBundleURLTypes=[]), dict(AccountPreviewExpires="2"), dict(AccountPreviewHost="other"),
                       dict(ITSAppUsesNonExemptEncryption=False)):
            with self.assertRaises(pilot.PilotError):
                pilot.check_info({**info, **fields}, host, "1", "2.1")

    def test_workflow_guards(self):
        workflow = (Path(__file__).resolve().parents[1] / ".github/workflows/ios-account-pilot.yml").read_text()
        verify, internal = workflow.split("  internal:\n")
        self.assertNotIn("secrets.", verify)
        for required in ("needs: verify", "environment: ios-testflight", "github.sha == inputs.expected_commit",
                         "inputs.owner_only &&", "github.ref == 'refs/heads/main'", "if: ${{ always() }}"):
            self.assertIn(required, internal)
        self.assertNotRegex(workflow, r"upload-artifact|IOS_APP_PROFILE_BASE64|IOS_CONTROL_PROFILE_BASE64|PILOT_APPLE_SECRET")
        self.assertEqual(set(re.findall(r"secrets\.(\w+)", internal)), {
            "APPLE_TEAM_ID", "IOS_ACCOUNTS_PROFILE_BASE64", "IOS_ACCOUNTS_HOST",
            "IOS_SIGNING_CERTIFICATE_BASE64", "IOS_SIGNING_CERTIFICATE_PASSWORD",
            "ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY_BASE64",
        })


if __name__ == "__main__":
    unittest.main()
