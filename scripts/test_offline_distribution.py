import hashlib
import os
import plistlib
import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import offline_distribution as lab


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.team = "T123456789"
        self.env = {
            "RUNNER_ENVIRONMENT": "github-hosted", "RUNNER_ARCH": "ARM64",
            "GITHUB_WORKFLOW_REF": lab.WORKFLOW, "GITHUB_REPOSITORY": lab.REPO,
            "GITHUB_REF": "refs/heads/main", "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_SHA": "a" * 40, "REVIEWED_SHA": "a" * 40, "OWNER_ONLY": "true",
            "GITHUB_RUN_NUMBER": "1", "GITHUB_RUN_ATTEMPT": "1",
        }
        self.info = {
            "CFBundleIdentifier": "com.phrabit.accounts", "CFBundleExecutable": "PhrabitOfflineLab",
            "CFBundleDisplayName": "Phrabit 比較", "CFBundleVersion": "4.1",
            "CFBundleShortVersionString": "0.1.0", "UIDeviceFamily": [1],
        }

    def test_first_build_updates_the_pilot_only(self):
        self.assertEqual(lab.build_number("1", "1"), "4.1")
        self.assertEqual(lab.build_number("1", "2"), "4.2")
        self.assertEqual(lab.build_number("2", "1"), "5.1")
        for bad in (("0", "1"), ("1", "01"), ("9997", "1"), ("1", "100"), ("1.0", "2")):
            with self.assertRaises(lab.PilotError):
                lab.build_number(*bad)
        args = lab.build_args(Path("tmp"), "4.1")
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER=com.phrabit.accounts", args)
        self.assertIn("SWIFT_ACTIVE_COMPILATION_CONDITIONS=PHRABIT_FIXED_LAB", args)
        self.assertIn("CURRENT_PROJECT_VERSION=4.1", args)
        self.assertIn("CODE_SIGN_ENTITLEMENTS=", args)
        self.assertNotIn("-allowProvisioningUpdates", args)

    def test_approval_and_checkout_guards(self):
        unsigned = {**self.env, "OWNER_ONLY": "false"}
        lab.validate_context(unsigned, "verify")
        for stage in ("project", "sign", "upload"):
            lab.validate_context(self.env, stage)
            with self.assertRaises(lab.PilotError):
                lab.validate_context(unsigned, stage)
        for name in ("RUNNER_ENVIRONMENT", "RUNNER_ARCH", "GITHUB_REPOSITORY", "GITHUB_REF", "GITHUB_WORKFLOW_REF",
                     "GITHUB_EVENT_NAME", "GITHUB_SHA", "REVIEWED_SHA", "IOS_ACCOUNTS_HOST",
                     "IOS_APP_PROFILE_BASE64", "IOS_CONTROL_PROFILE_BASE64"):
            with self.assertRaises(lab.PilotError, msg=name):
                lab.validate_context({**self.env, name: "other"}, "sign")

    def test_fixed_plist_is_separate_from_the_optional_voice_target(self):
        template = {**self.info, **dict.fromkeys(lab.MIC_KEYS, "optional")}
        fixed = lab.fixed_info(template)
        self.assertEqual(fixed, self.info)
        self.assertTrue(lab.MIC_KEYS.issubset(template))
        lab.check_info(fixed, "4.1")
        for key in lab.BLOCKED_KEYS:
            with self.assertRaises(lab.PilotError, msg=key):
                lab.check_info({**fixed, key: False}, "4.1")
        for change in ({"CFBundleIdentifier": "com.phrabit.app"}, {"CFBundleIdentifier": "com.phrabit.offlinelab"},
                       {"CFBundleExecutable": "PhrabitAccounts"}, {"CFBundleVersion": "3.3"}, {"UIDeviceFamily": [2]}):
            with self.assertRaises(lab.PilotError):
                lab.check_info({**fixed, **change}, "4.1")

    def test_shared_signer_cleans_up_on_success_and_failure(self):
        profile_id = "12345678-abcd-4000-8000-0123456789ab"
        fake = {"IOS_SIGNING_CERTIFICATE_BASE64": "dGVzdA==", "IOS_SIGNING_CERTIFICATE_PASSWORD": "dummy",
                "IOS_ACCOUNTS_PROFILE_BASE64": "dGVzdA=="}

        def simulate(*args, **options):
            self.assertEqual(args[0], "security")
            if args[1] == "cms":
                return plistlib.dumps({})
            if args[1] == "list-keychains":
                return b'"original.keychain-db"'
            return b""

        for fail in (True, False):
            with tempfile.TemporaryDirectory() as directory, mock.patch.dict(os.environ, fake, clear=True), \
                    mock.patch.object(lab.pilot, "profile_uuid", return_value=profile_id), \
                    mock.patch.object(lab.pilot, "run", side_effect=simulate) as security:
                temp = Path(directory)
                home = temp / "user"
                package = temp / "comparison.ipa"

                def make_archive(uuid):
                    self.assertEqual(uuid, profile_id)
                    self.assertEqual(len(list(home.rglob("*.mobileprovision"))), 2)
                    self.assertFalse(set(fake).intersection(os.environ))
                    if fail:
                        raise lab.PilotError("simulated archive failure")
                    output = temp / "export.ipa"
                    output.write_bytes(b"test")
                    return output

                with mock.patch.object(Path, "home", return_value=home):
                    if fail:
                        with self.assertRaisesRegex(lab.PilotError, "simulated archive failure"):
                            lab.pilot.sign_pilot_package(temp, package, self.team, make_archive)
                    else:
                        lab.pilot.sign_pilot_package(temp, package, self.team, make_archive)
                self.assertEqual(list(home.rglob("*.mobileprovision")), [])
                security.assert_any_call("security", "list-keychains", "-d", "user", "-s", "original.keychain-db")
                security.assert_any_call("security", "delete-keychain", temp / "pilot.keychain-db")
                self.assertEqual(package.exists(), not fail)
                self.assertEqual(package.with_suffix(".sha256").exists(), not fail)
                if not fail:
                    self.assertEqual(package.with_suffix(".sha256").read_text(), hashlib.sha256(b"test").hexdigest())

    def test_old_pilot_still_uses_its_own_target_and_host(self):
        values = {"APPLE_TEAM_ID": self.team, "IOS_ACCOUNTS_HOST": "phrabit-accountstest-beta-web.vercel.app",
                  "GITHUB_RUN_NUMBER": "3", "GITHUB_RUN_ATTEMPT": "3"}
        with mock.patch.dict(os.environ, values, clear=True), mock.patch.object(lab.pilot, "build") as build, \
                mock.patch.object(lab.pilot, "sign_pilot_package", side_effect=lambda *args: args[-1]("mock-profile")), \
                mock.patch("builtins.print"):
            lab.pilot.sign(Path("work"), Path("old.ipa"))
            build.assert_called_once_with(Path("work"), values["IOS_ACCOUNTS_HOST"], mock.ANY, "3.3",
                                          self.team, "mock-profile")

    def test_profile_may_allow_sign_in_but_the_app_must_not_claim_it(self):
        identifier = self.team + ".com.phrabit.accounts"
        minimal = {"application-identifier": identifier, "com.apple.developer.team-identifier": self.team,
                   "beta-reports-active": True, "get-task-allow": False}
        lab.check_entitlements(minimal, self.team)
        lab.check_entitlements({**minimal, "keychain-access-groups": [identifier]}, self.team)
        for change in ({"application-identifier": self.team + ".com.phrabit.app"}, {"get-task-allow": True},
                       {"keychain-access-groups": [self.team + ".*"]}, {"com.apple.developer.applesignin": ["Default"]},
                       {"com.apple.developer.team-identifier": "other"}, {"com.apple.security.application-groups": ["group"]}):
            with self.assertRaises(lab.PilotError):
                lab.check_entitlements({**minimal, **change}, self.team)

    def test_wrong_binary_tampered_examples_and_embedded_extension_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "PhrabitOfflineLab.app"
            app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps(self.info))
            resources = ("Cases.json", "QualityChecks.json", "Quality.js")
            for name in resources:
                (app / name).write_bytes((lab.LAB / name).read_bytes())
            executable = app / lab.APP
            for extra in (b"AVAudioRecorder", b"SpeechTranscriber", b"WKWebView", b"ASAuthorizationAppleID", b"URLSession"):
                executable.write_bytes(b"Translation.framework" + extra)
                with self.assertRaises(lab.PilotError):
                    lab.inspect_app(app, "4.1")
            executable.write_bytes(b"Translation.framework")
            lab.inspect_app(app, "4.1")
            (app / "PlugIns").mkdir()
            with self.assertRaises(lab.PilotError):
                lab.inspect_app(app, "4.1")
            (app / "PlugIns").rmdir()
            for name in resources:
                with self.subTest(resource=name):
                    resource = app / name
                    resource.write_text("[]")
                    with self.assertRaises(lab.PilotError):
                        lab.inspect_app(app, "4.1")
                    resource.unlink()
                    with self.assertRaises(lab.PilotError):
                        lab.inspect_app(app, "4.1")
                    resource.write_bytes((lab.LAB / name).read_bytes())

    def test_upload_requires_the_check_for_this_commit_and_cleanup_is_scoped(self):
        with tempfile.TemporaryDirectory() as directory, mock.patch.object(lab.sys, "platform", "darwin"), \
                mock.patch.object(lab.pilot, "upload") as submit:
            temp = Path(directory).resolve()
            package = temp / "offline-comparison.ipa"
            unrelated = temp / "isolated-accounts.ipa"
            for path in (package, package.with_suffix(".sha256"), unrelated):
                path.write_text("dummy")
            for checked in ("", "b" * 40, self.env["GITHUB_SHA"]):
                values = {**self.env, "RUNNER_TEMP": directory, "CHECKED_AUDIENCE": checked}
                with mock.patch.dict(os.environ, values, clear=True), mock.patch.object(lab.os, "umask"):
                    if checked == self.env["GITHUB_SHA"]:
                        lab.main("upload")
                        submit.assert_called_once_with(package)
                        lab.main("clean")
                    else:
                        with self.assertRaises(lab.PilotError):
                            lab.main("upload")
                        submit.assert_not_called()
            self.assertTrue(unrelated.exists())
            self.assertFalse(package.exists() or package.with_suffix(".sha256").exists())

    def test_speech_requires_explicit_selection_and_the_same_reviewed_pilot_context(self):
        values = {**self.env, "OFFLINE_EDITION": "local-speech"}
        lab.validate_context(values, "verify")
        lab.validate_context(values, "sign")
        for key, invalid in (("OWNER_ONLY", "false"), ("OFFLINE_EDITION", "voice"),
                             ("REVIEWED_SHA", "c" * 40), ("GITHUB_REF", "refs/heads/feature"),
                             ("IOS_APP_PROFILE_BASE64", "wrong"), ("IOS_ACCOUNTS_HOST", "unexpected")):
            with self.assertRaises(lab.PilotError):
                lab.validate_context({**values, key: invalid}, "sign")
        args = lab.build_args(Path("work"), "8.1", trial=True)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER=com.phrabit.accounts", args)
        self.assertIn("SWIFT_ACTIVE_COMPILATION_CONDITIONS=PHRABIT_FIXED_LAB PHRABIT_OFFLINE_TRIAL", args)
        self.assertIn("PhrabitOfflineTrial", args)
        self.assertNotIn("-allowProvisioningUpdates", args)
        self.assertNotIn("PhrabitOfflineTrial", lab.build_args(Path("work"), "8.1"))

    def test_speech_requires_both_purpose_strings_and_no_additional_permissions(self):
        info = {**self.info, "CFBundleExecutable": lab.TRIAL_APP, "CFBundleDisplayName": "Phrabit β",
                "NSMicrophoneUsageDescription": "端末内で14.8秒以内", "NSSpeechRecognitionUsageDescription": "端末内でのみ認識"}
        lab.check_info(info, "4.1", trial=True)
        with self.assertRaises(lab.PilotError):
            lab.check_info(info, "4.1")
        for key in lab.MIC_KEYS:
            with self.assertRaises(lab.PilotError):
                lab.check_info({**info, key: ""}, "4.1", trial=True)
        for key in lab.BLOCKED_KEYS - lab.MIC_KEYS | {"UIFileSharingEnabled", "NSCameraUsageDescription"}:
            with self.assertRaises(lab.PilotError):
                lab.check_info({**info, key: True}, "4.1", trial=True)
        for key, other in (("CFBundleIdentifier", "com.phrabit.app"), ("CFBundleExecutable", lab.APP)):
            with self.assertRaises(lab.PilotError):
                lab.check_info({**info, key: other}, "4.1", trial=True)

    def test_missing_components_cloud_symbols_and_privacy_changes_stop_the_speech_build(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder)
            info = {**self.info, "CFBundleExecutable": lab.TRIAL_APP, "CFBundleDisplayName": "Phrabit β",
                    "NSMicrophoneUsageDescription": "端末内で14.8秒以内", "NSSpeechRecognitionUsageDescription": "端末内でのみ認識"}
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            for name in ("Cases.json", "QualityChecks.json", "Quality.js"):
                (app / name).write_bytes((lab.LAB / name).read_bytes())
            for name in lab.TRIAL_FILES:
                (app / name).write_bytes((lab.TRIAL / name).read_bytes())
            executable = app / lab.TRIAL_APP
            body = b"Translation.framework Speech.framework AVAudioRecorder AppIntents.framework"
            executable.write_bytes(body)
            with self.assertRaises(lab.PilotError):
                lab.inspect_app(app, "4.1", trial=True)
            manifest = plistlib.loads((lab.TRIAL / "PrivacyInfo.xcprivacy").read_bytes())
            for change in ({"NSPrivacyTracking": True}, {"NSPrivacyCollectedDataTypes": ["audio"]},
                           {"NSPrivacyAccessedAPITypes": []}, {"NSPrivacyTrackingDomains": ["example.invalid"]}):
                with self.assertRaises(lab.PilotError):
                    lab.check_privacy({**manifest, **change})
            (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(manifest))
            lab.inspect_app(app, "4.1", trial=True)
            for extra in (b"URLSession", b"NWConnection", b"WKWebView", b"SFSpeechRecognizer", b"X-Phrabit-"):
                executable.write_bytes(body + extra)
                with self.assertRaises(lab.PilotError):
                    lab.inspect_app(app, "4.1", trial=True)
            executable.write_bytes(b"Translation.framework")
            with self.assertRaises(lab.PilotError):
                lab.inspect_app(app, "4.1", trial=True)
            executable.write_bytes(body)
            for name in lab.TRIAL_FILES:
                (app / name).write_bytes(b"altered")
                with self.assertRaises(lab.PilotError):
                    lab.inspect_app(app, "4.1", trial=True)
                (app / name).write_bytes((lab.TRIAL / name).read_bytes())

    def test_speech_upload_uses_only_its_package_after_an_owner_recheck(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(lab.sys, "platform", "darwin"), \
                mock.patch.object(lab.pilot, "upload") as submit, mock.patch.object(lab.os, "umask"):
            values = {**self.env, "OFFLINE_EDITION": "local-speech", "RUNNER_TEMP": folder}
            runner = Path(folder).resolve()
            prior = runner / "offline-comparison.ipa"
            current = runner / "offline-voice-trial.ipa"
            prior.write_bytes(b"fixed")
            current.write_bytes(b"speech")
            with mock.patch.dict(os.environ, values, clear=True):
                with self.assertRaises(lab.PilotError):
                    lab.main("upload")
                submit.assert_not_called()
            with mock.patch.dict(os.environ, {**values, "CHECKED_AUDIENCE": values["GITHUB_SHA"]}, clear=True):
                lab.main("upload")
                submit.assert_called_once_with(current)
                lab.main("clean")
            self.assertEqual(prior.read_bytes(), b"fixed")
            self.assertFalse(current.exists())

    def test_new_workflow_is_separate_and_does_not_auto_assign(self):
        folder = Path(__file__).resolve().parents[1] / ".github/workflows"
        flow = (folder / "ios-offline-testflight.yml").read_text(encoding="utf-8")
        before, internal = flow.split("  internal:\n")
        self.assertNotIn("secrets.", before)
        self.assertIn("default: fixed", before)
        self.assertIn("inputs.edition == 'local-speech'", before)
        self.assertIn("TrialChecks.swift", before)
        self.assertIn("OFFLINE_EDITION: $" + "{{ inputs.edition }}", before)
        self.assertNotRegex(flow, r"upload-artifact|pull_request:|push:|schedule:|allowProvisioningUpdates")
        self.assertEqual(flow.count("runs-on: xcode-27"), 2)
        for required in ("needs: verify", "environment: ios-testflight", "inputs.owner_only &&",
                         "github.sha == inputs.expected_commit", "github.ref == 'refs/heads/main'",
                         "set -euo pipefail", "if: $" + "{{ always() }}"):
            self.assertIn(required, internal)
        self.assertEqual(set(re.findall(r"secrets\.(\w+)", internal)), {
            "APPLE_TEAM_ID", "IOS_ACCOUNTS_PROFILE_BASE64", "IOS_SIGNING_CERTIFICATE_BASE64",
            "IOS_SIGNING_CERTIFICATE_PASSWORD", "ASC_PRIVATE_KEY_BASE64", "ASC_KEY_ID", "ASC_ISSUER_ID",
        })
        self.assertLess(internal.index("node scripts/offline-owner.mjs"), internal.index("offline_distribution.py upload"))
        self.assertNotIn("secrets.", (folder / "ios-offline-lab.yml").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
