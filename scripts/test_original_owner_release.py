import hashlib
import json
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
            package = folder / "owner-43.9.ipa"
            main = "Payload/PhrabitCapture.app/"

            def build(version="43.9", app=APP, profile=APP, extra="", exempt_flag=False):
                with ZipFile(package, "w") as archive:
                    for prefix, identifier, grant in [(main, app, profile),
                            (main + "PlugIns/PhrabitCaptureControl.appex/", CONTROL, CONTROL)]:
                        info = dict(CFBundleIdentifier=identifier, CFBundleVersion=version, CFBundleDisplayName="検証専用",
                                    CFBundleShortVersionString="1.0", PhrabitOriginalBuild="43.9")
                        if prefix == main and exempt_flag is not None:
                            info["ITSAppUsesNonExemptEncryption"] = exempt_flag
                        archive.writestr(prefix + "Info.plist", plistlib.dumps(info))
                        archive.writestr(prefix + "embedded.mobileprovision", grant.encode())
                    if extra:
                        archive.writestr(extra, b"other")
                package.with_suffix(".sha256").write_text(hashlib.sha256(package.read_bytes()).hexdigest())

            for change in ({"version": "42.1"}, {"version": "43.1"}, {"version": "43.2"}, {"version": "43.3"}, {"version": "43.4"}, {"version": "43.5"}, {"version": "43.6"}, {"version": "43.7"}, {"version": "43.8"},
                           {"app": "com.phrabit.app"}, {"profile": CONTROL}, {"exempt_flag": True},
                           {"exempt_flag": None}, {"exempt_flag": "false"}, {"exempt_flag": 0},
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

    def test_signing_stops_before_credentials_on_unreviewed_input(self):
        self.assertEqual(release.REVIEWED_INPUTS, release.REHEARSAL_INPUTS)
        for previous in ("d9265ce0dd909198ab6e95299255c7349a0e804b4e958a55ab8be67a6dc81197",
                         "887cbe38344d130d5f84fa106b4fb1947cc0e4f9e2b9438478a7651f11f94b55",
                         "581954be6471ef9b9f8917d603b00d667a1762c3f6d47942e205b0c01eb7aa73",
                         "41f83ffdca085eb3ac37ff9aa0838a555e43ccbf0a2a0db0075144910f2b0620"):
            with patch.object(release, "REVIEWED_INPUTS", previous), patch.object(release.os, "environ", {}):
                self.assertRaisesRegex(ValueError, "Signing requires reviewed", release.sign_owner, None)
        with patch.object(release, "REHEARSAL_INPUTS", "0" * 64), patch.object(release.os, "environ", {}):
            self.assertRaisesRegex(ValueError, "Signing requires reviewed", release.sign_owner, None)

    def test_candidate_includes_one_receipt_and_fresh_storage(self):
        files = release.source.integrated_sources(Path(__file__).resolve().parents[1])
        app = files["GuestBeta/GuestTabsApp.swift"]
        bridge = files["OriginalInput/IntegratedBridge.swift"]
        self.assertEqual(app.count(b"ownerLesson.consume("), 1)
        self.assertEqual(bridge.count(b"final class OwnerLessonGate"), 1)
        self.assertIn(b"phrabit.owner.439.text-consent-v1", app)
        self.assertIn(b"phrabit.owner.439.startAfterAuthentication", files["OriginalInput/OriginalInputOptions.swift"])
        self.assertIn(b"B32662E4-E441-4374-9D18-F9E2724386FD", files["OriginalInput/OwnerAccess.swift"])
        self.assertNotIn(b"10C88F59-7A1B-47DA-BC42-D5F5983340B6", files["OriginalInput/OwnerAccess.swift"])
        self.assertNotIn(b"C78F3108-0059-4A64-9AAB-CE8D7C9B4A08", files["OriginalInput/OwnerAccess.swift"])
        self.assertNotIn(b"AA7A1266-BDC1-4D58-BB6B-7E0DD1D20DD1", files["OriginalInput/OwnerAccess.swift"])
        self.assertIn(b"KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)", app)
        self.assertEqual(files["guest-tabs.yml"].count(b"43.9"), 2)

    def test_build_number_only_preserves_rehearsal_inputs(self):
        with tempfile.TemporaryDirectory() as folder:
            staging = Path(folder) / "staging"
            release.source.prepare(Path(__file__).resolve().parents[1], staging)
            root = staging / release.ROOT
            release.check_export_inputs(root)
            for name in ("guest-tabs.yml", "GuestBeta/GuestTabsConfiguration.swift",
                         "OriginalInput/OwnerAccess.swift", "OriginalInput/OwnerDeviceSetup.swift", "OriginalInput/OwnerTerra.swift"):
                path = root / name
                path.write_bytes(path.read_bytes().replace(release.source.BUILD.encode(), b"99.9"))
            with patch.object(release.source, "BUILD", "99.9"):
                release.check_export_inputs(root)

    def test_only_reviewed_owner_inputs_allow_the_declaration(self):
        with tempfile.TemporaryDirectory() as folder:
            staging = Path(folder) / "staging"
            release.source.prepare(Path(__file__).resolve().parents[1], staging)
            root = staging / release.ROOT
            release.check_export_inputs(root)
            for name in ("Core/Package.swift", "Core/Package.resolved", "OriginalInput/IntegratedSession.swift",
                         "OriginalInput/OwnerTerra.swift", "GuestAttest/Package.swift",
                         "guest-tabs.yml", "Control/PhrabitCaptureControl.swift"):
                path = root / name
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                self.assertRaises(ValueError, release.check_export_inputs, root)
                path.write_bytes(original)
            with patch.object(release, "APP", "com.phrabit.app"):
                self.assertRaises(ValueError, release.check_export_inputs, root)
            (root / "OriginalInput/Other.swift").write_text("import CryptoKit")
            self.assertRaises(ValueError, release.check_export_inputs, root)

    def test_unapproved_resolved_packages_stop_the_build(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            lock = release.project_lock(root)
            lock.parent.mkdir(parents=True)
            (root / "Core").mkdir()
            files = release.source.sources(Path(__file__).resolve().parents[1])
            data = files["Core/Package.resolved"]
            (root / "Core/Package.resolved").write_bytes(data)
            lock.write_bytes(data)
            release.check_dependencies(root)
            resolved = json.loads(data)
            resolved["pins"][0]["state"]["revision"] = "a" * 40
            lock.write_text(json.dumps(resolved))
            self.assertRaises(ValueError, release.check_dependencies, root)
            (root / "Core/Package.resolved").write_bytes(lock.read_bytes())
            self.assertRaises(ValueError, release.check_dependencies, root)

    def test_only_app_declares_exemption_as_boolean(self):
        flag = "ITSAppUsesNonExemptEncryption"
        release.check_export_info(APP, {flag: False})
        release.check_export_info(CONTROL, {})
        for identifier in [APP, CONTROL]:
            self.assertRaises(ValueError, release.check_export_info, identifier,
                              {"ITSEncryptionExportComplianceCode": "test", flag: False})
        self.assertRaises(ValueError, release.check_export_info, CONTROL, {flag: False})
        self.assertRaises(ValueError, release.check_export_info, "com.phrabit.app", {flag: False})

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
        self.assertEqual(result.count("ITSAppUsesNonExemptEncryption:"), 1)
        self.assertIn("        ITSAppUsesNonExemptEncryption: false\n", result.split("\n  PhrabitCaptureControl:\n")[0])
        for key in ("ITSAppUsesNonExemptEncryption", "ITSEncryptionExportComplianceCode"):
            self.assertRaises(ValueError, release.manual_settings, manifest + key + ": false\n",
                              FAKE_TEAM, FAKE_IDS, rehearsal=True)
        for change in (manifest.replace(APP, "com.phrabit.app"), manifest.replace("43.9", "42.1"),
                       manifest.replace("43.9", "43.1"), manifest.replace("43.9", "43.2"),
                       manifest.replace("43.9", "43.3"), manifest.replace("43.9", "43.4"), manifest.replace("43.9", "43.5"), manifest.replace("43.9", "43.6"), manifest.replace("43.9", "43.7"), manifest.replace("43.9", "43.8"),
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
                   {"name": "Test single-use voice preparation without a network or account", "conclusion": "success"},
                   {"name": "Test delayed one-use lesson handoff without signing", "conclusion": "success"},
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
                        {"name": "verify-owner-voice-unsigned"}, {"name": "verify-owner-438-unsigned"}, {"name": "verify-owner-437-unsigned"}, {"name": "verify-followup-only"},
                        {"labels": ["other"]}, {"run_id": 2}, {"conclusion": "skipped"}):
            self.assertRaises(ValueError, release.check_run, run, {**jobs, "jobs": [{**job, **changes}]}, head, now)
        self.assertRaises(ValueError, release.check_run, run, jobs, head, now + timedelta(hours=73))


if __name__ == "__main__":
    unittest.main()
