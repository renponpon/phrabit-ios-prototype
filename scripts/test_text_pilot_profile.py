import hashlib
import unittest
from datetime import datetime, timedelta, timezone

from account_distribution import PilotError
from text_pilot_profile import ATTEST, validate_profile


class TextPilotProfileTests(unittest.TestCase):
    def setUp(self):
        self.team = "DEMO123456"
        self.digest = hashlib.sha256(b"synthetic").hexdigest()
        self.profile = {
            "Name": "Phrabit Terra Pilot", "Platform": ["iOS"], "TeamIdentifier": [self.team],
            "DeveloperCertificates": [b"synthetic"], "UUID": "00000000-0000-4000-8000-000000000000",
            "ExpirationDate": datetime.now(timezone.utc) + timedelta(days=10),
            "Entitlements": {"application-identifier": self.team + ".com.phrabit.accounts",
                             "com.apple.developer.team-identifier": self.team, "get-task-allow": False,
                             "beta-reports-active": True, ATTEST: ["development", "production"]},
        }

    def test_matching_profile(self):
        self.assertEqual(validate_profile(self.profile, self.team, self.digest), self.profile["UUID"])

    def test_wrong_profile(self):
        for change in ({"Name": "Phrabit Accounts Pilot TestFlight"}, {"ProvisionedDevices": ["demo"]},
                       {"DeveloperCertificates": [b"wrong"]}, {"ExpirationDate": datetime.now(timezone.utc)}):
            with self.subTest(change=change), self.assertRaises(PilotError):
                validate_profile({**self.profile, **change}, self.team, self.digest)

    def test_wrong_capabilities(self):
        for change in ({"application-identifier": self.team + ".com.phrabit.app"}, {ATTEST: ["development"]},
                       {ATTEST: None}, {"get-task-allow": True}, {"beta-reports-active": False},
                       {"com.apple.security.application-groups": ["other"]}):
            with self.subTest(change=change), self.assertRaises(PilotError):
                values = {**self.profile["Entitlements"], **change}
                validate_profile({**self.profile, "Entitlements": values}, self.team, self.digest)
