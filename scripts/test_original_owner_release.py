import hashlib
import os
import plistlib
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import original_owner_release as release
from original_owner_release import APP, CONTROL, ATTEST, FAKE_TEAM, FAKE_IDS, NAMES


def fake_profile(identifier, now):
    return {"TeamIdentifier": [FAKE_TEAM], "ExpirationDate": now + timedelta(hours=1), "Name": NAMES[identifier],
            "DeveloperCertificates": [b"dummy"], "UUID": FAKE_IDS[identifier],
            "Entitlements": {"application-identifier": FAKE_TEAM + "." + identifier,
                             "com.apple.developer.team-identifier": FAKE_TEAM,
                             "get-task-allow": False, "beta-reports-active": True}}


class ReleasePolicy(unittest.TestCase):
    def test_exact_internal_package_and_no_duplicate_submission(self):
        profiles = {identifier: hashlib.sha256(identifier.encode()).hexdigest() for identifier in NAMES}
        transport = Mock()
        with tempfile.TemporaryDirectory() as temp, patch.object(release, "PROFILES", profiles), \
                patch.dict(sys.modules, {"account_distribution": transport}), \
                patch.object(release.device, "protected_run") as audience:
            folder = Path(temp)
            package = folder / "owner-43.5.ipa"
            main = "Payload/PhrabitCapture.app/"

            def build(version="43.5", app=APP, profile=APP, extra=""):
                with ZipFile(package, "w") as archive:
                    for prefix, identifier, grant in [(main, app, profile),
                            (main + "PlugIns/PhrabitCaptureControl.appex/", CONTROL, CONTROL)]:
                        info = dict(CFBundleIdentifier=identifier, CFBundleVersion=version, CFBundleDisplayName="検証専用",
                                    CFBundleShortVersionString="1.0", PhrabitOriginalBuild="43.5")
                        archive.writestr(prefix + "Info.plist", plistlib.dumps(info))
                        archive.writestr(prefix + "embedded.mobileprovision", grant.encode())
                    if extra:
                        archive.writestr(extra, b"other")
                package.with_suffix(".sha256").write_text(hashlib.sha256(package.read_bytes()).hexdigest())

            for change in ({"version": "42.1"}, {"version": "43.1"}, {"version": "43.2"}, {"version": "43.3"}, {"version": "43.4"},
                           {"app": "com.phrabit.app"}, {"profile": CONTROL},
                           {"extra": "Payload/Other.app/Info.plist"}, {"extra": main + "sample.html"}):
                build(**change)
                self.assertRaises(ValueError, release.submit, folder)
            build()
            package.write_bytes(package.read_bytes() + b"changed")
            self.assertRaises(ValueError, release.submit, folder)
            audience.assert_not_called()
            build()
            audience.side_effect = ValueError("audience changed")
            self.assertRaises(ValueError, release.submit, folder)
            transport.upload.assert_not_called()
            audience.side_effect = None
            transport.upload.side_effect = TimeoutError()
            self.assertRaises(TimeoutError, release.submit, folder)
            self.assertRaises(FileExistsError, release.submit, folder)
            transport.upload.assert_called_once_with(package)

    def test_profiles_cannot_cross_roles(self):
        now = datetime.now(timezone.utc)
        for identifier in NAMES:
            profile = fake_profile(identifier, now)
            grants = profile["Entitlements"]
            if identifier == APP:
                for value in (None, "development", ["development"], ["production", "other"]):
                    grants[ATTEST] = value
                    self.assertRaises(ValueError, release.check_profile, profile, identifier, FAKE_TEAM, now)
                grants[ATTEST] = ["production", "development"]
            else:
                grants[ATTEST] = "production"
                self.assertRaises(ValueError, release.check_profile, profile, identifier, FAKE_TEAM, now)
                del grants[ATTEST]
            release.check_profile(profile, identifier, FAKE_TEAM, now)
            for changes in ({"Name": release.device.PROFILE_NAMES[APP]}, {"TeamIdentifier": ["wrong"]},
                            {"DeveloperCertificates": []}, {"ExpirationDate": now}, {"ProvisionedDevices": []},
                            {"ProvisionsAllDevices": False}, {"DeveloperCertificates": [b"one", b"two"]}):
                self.assertRaises(ValueError, release.check_profile, {**profile, **changes}, identifier, FAKE_TEAM, now)
            for changes in ({"application-identifier": FAKE_TEAM + ".com.phrabit.app"}, {"get-task-allow": True},
                            {"beta-reports-active": False}, {"com.apple.security.application-groups": ["unexpected"]}):
                self.assertRaises(ValueError, release.check_profile, {**profile, "Entitlements": {**grants, **changes}},
                                  identifier, FAKE_TEAM, now)

    def test_sample_still_rejects_attest(self):
        now = datetime.now(timezone.utc)
        profile = fake_profile(APP, now)
        profile["Name"] = release.device.PROFILE_NAMES[APP]
        release.device.verify_isolated_profile(profile, APP, FAKE_TEAM, now)
        profile["Entitlements"][ATTEST] = "production"
        self.assertRaises(ValueError, release.device.verify_isolated_profile, profile, APP, FAKE_TEAM, now)

    def test_signed_permissions(self):
        for identifier in NAMES:
            grants = fake_profile(identifier, datetime.now(timezone.utc))["Entitlements"]
            if identifier == APP:
                self.assertRaises(ValueError, release.check_grants, grants, identifier, FAKE_TEAM)
                grants[ATTEST] = "production"
            release.check_grants(grants, identifier, FAKE_TEAM)
            for changes in ({ATTEST: "development"}, {ATTEST: ["production"]}, {"get-task-allow": True},
                            {"keychain-access-groups": ["shared"]}, {"unexpected": True},
                            {"application-identifier": FAKE_TEAM + ".com.phrabit.accounts"}):
                self.assertRaises(ValueError, release.check_grants, {**grants, **changes}, identifier, FAKE_TEAM)
            if identifier == CONTROL:
                self.assertRaises(ValueError, release.check_grants, {**grants, ATTEST: "production"}, identifier, FAKE_TEAM)

    def test_unsigned_rehearsal_cannot_use_private_profiles(self):
        files = release.source.connected(release.source.sources(Path(__file__).resolve().parents[1]))
        manifest = files["guest-tabs.yml"].decode()
        result = release.manual_settings(manifest, FAKE_TEAM, FAKE_IDS, rehearsal=True)
        self.assertIn('CODE_SIGNING_ALLOWED: "NO"', result)
        self.assertIn('CODE_SIGNING_REQUIRED: "NO"', result)
        self.assertEqual(result.count("PROVISIONING_PROFILE_SPECIFIER:"), 2)
        self.assertEqual(result.count(".invalid"), 3)
        for change in (manifest.replace(APP, "com.phrabit.app"), manifest.replace("43.5", "42.1"),
                       manifest.replace("43.5", "43.1"), manifest.replace("43.5", "43.2"),
                       manifest.replace("43.5", "43.3"), manifest.replace("43.5", "43.4"),
                       manifest.replace("production", "development"), manifest.replace(ATTEST, "wrong"),
                       manifest + "\n    entitlements:\n", manifest.replace("NO", "YES")):
            self.assertRaises(ValueError, release.manual_settings, change, FAKE_TEAM, FAKE_IDS, rehearsal=True)
        self.assertRaises(ValueError, release.manual_settings, manifest, FAKE_TEAM, FAKE_IDS, rehearsal=False)
        self.assertRaises(ValueError, release.manual_settings, manifest, FAKE_TEAM, {APP: FAKE_IDS[APP]}, rehearsal=True)
        self.assertRaises(ValueError, release.manual_settings, manifest, FAKE_TEAM,
                          {APP: FAKE_IDS[CONTROL], CONTROL: FAKE_IDS[APP]}, rehearsal=True)
        for values in ("{}", '{"preview":"https://other.invalid"}', '["invalid"]'):
            self.assertRaises(ValueError, release.origins, values)

    def test_verify_job_cannot_sign_or_fetch(self):
        env = {"GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": release.REPO, "GITHUB_REF": "refs/heads/main",
               "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_JOB": "verify",
               "GITHUB_WORKFLOW_REF": release.REPO + "/.github/workflows/original-owner-unsigned.yml@refs/heads/main"}
        with patch.dict(os.environ, env, clear=True):
            for action in ("stage", "profiles", "sign", "upload", "submit"):
                with patch.object(sys, "argv", ["release", action]):
                    self.assertRaises(ValueError, release.main)

    def test_requires_recent_completed_checks_for_same_commit(self):
        now = datetime.now(timezone.utc)
        head = "a" * 40
        actor = {"login": "renponpon"}
        run = {"head_sha": head, "head_branch": "main", "id": 1, "run_attempt": 2,
               "head_repository": {"full_name": release.REPO, "private": False},
               "workflow_id": 465684822, "path": ".github/workflows/original-owner-unsigned.yml",
               "event": "workflow_dispatch", "actor": actor, "triggering_actor": actor,
               "status": "completed", "conclusion": "success"}
        job = {"name": "verify", "run_id": 1, "run_attempt": 2, "labels": ["xcode-27"], "head_sha": head,
               "conclusion": "success", "completed_at": now.isoformat(), "steps": [
                   {"name": "Test login routing without accounts or network", "conclusion": "success"},
                   {"name": "Check translation readiness and failures without calling a translator", "conclusion": "success"},
                   {"name": "Test core and device checks, build unsigned diagnostic candidate only", "conclusion": "success"},
                   {"name": release.CHECK_STEP, "conclusion": "success"}]}
        jobs = {"total_count": 1, "jobs": [job]}
        release.check_run(run, jobs, head, now)
        for changes in ({"conclusion": "failure"}, {"head_sha": "b" * 40}, {"head_branch": "test"},
                        {"run_attempt": 1}, {"event": "push"}, {"workflow_id": 1}):
            self.assertRaises(ValueError, release.check_run, {**run, **changes}, jobs, head, now)
        for index in range(len(job["steps"])):
            incomplete = job["steps"][:index] + job["steps"][index + 1:]
            self.assertRaises(ValueError, release.check_run, run, {**jobs, "jobs": [{**job, "steps": incomplete}]}, head, now)
        for changes in ({"steps": job["steps"] + [job["steps"][1]]}, {"steps": job["steps"][1:]},
                        {"labels": ["other"]}, {"run_id": 2}, {"conclusion": "skipped"}):
            self.assertRaises(ValueError, release.check_run, run, {**jobs, "jobs": [{**job, **changes}]}, head, now)
        self.assertRaises(ValueError, release.check_run, run, jobs, head, now + timedelta(hours=73))


if __name__ == "__main__":
    unittest.main()
