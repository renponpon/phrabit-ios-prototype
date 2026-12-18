import hashlib
import plistlib
import re
from datetime import datetime, timedelta, timezone
from pathlib import Path

from account_distribution import require


PILOT = Path(__file__).resolve().parents[1] / "native/ios/TextPilot"
ATTEST = "com.apple.developer.devicecheck.appattest-environment"
BUNDLE = "com.phrabit.accounts"
PROFILE = "Phrabit Terra Pilot"


def check_config():
    settings = {}
    for line in (PILOT / "TextPilot.xcconfig").read_text(encoding="utf-8").splitlines():
        name, value = line.split("=", 1)
        require(name.strip() not in settings, "duplicate setting")
        settings[name.strip()] = value.strip()
    require(settings == {
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE,
        "CODE_SIGN_ENTITLEMENTS": "$(SRCROOT)/../TextPilot/TextPilot.entitlements",
        "CODE_SIGN_STYLE": "Manual",
        "PROVISIONING_PROFILE_SPECIFIER": PROFILE,
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) PHRABIT_TEXT_PILOT",
    }, "pilot only")
    entitlements = plistlib.loads((PILOT / "TextPilot.entitlements").read_bytes())
    require(entitlements == {ATTEST: "production"}, "App Attest only")


def validate_profile(profile, team, certificate_sha256):
    check_config()
    require(re.fullmatch("[A-Z0-9]{10}", team) and profile["TeamIdentifier"] == [team], "team")
    require(profile["Name"] == PROFILE and "iOS" in profile["Platform"], "profile")
    require(not {"ProvisionedDevices", "ProvisionsAllDevices"}.intersection(profile), "distribution")
    expires = profile["ExpirationDate"]
    if not expires.tzinfo:
        expires = expires.replace(tzinfo=timezone.utc)
    require(expires > datetime.now(timezone.utc) + timedelta(days=1), "expiry")
    require(re.fullmatch("[a-f0-9]{64}", certificate_sha256) and
            [hashlib.sha256(cert).hexdigest() for cert in profile["DeveloperCertificates"]] == [certificate_sha256],
            "distribution certificate")
    values = profile["Entitlements"]
    require(values.get("application-identifier") == team + "." + BUNDLE and
            values.get("com.apple.developer.team-identifier") == team, "pilot identifier")
    require(values.get("get-task-allow") is False and values.get("beta-reports-active") is True, "distribution flags")
    allowed = values.get(ATTEST)
    require(allowed == "production" or isinstance(allowed, list) and "production" in allowed, "App Attest")
    require(not values.get("com.apple.security.application-groups"), "shared containers")
    require(re.fullmatch(r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}", profile["UUID"], re.I), "UUID")
    return profile["UUID"]
