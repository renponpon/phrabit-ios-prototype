import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { assertTestFlightUploadAllowed, guestOwnerVoiceUnsignedSpec, offlineInternalVariant } from "./ios-testflight.mjs";

const read = file => readFileSync(new URL("../native/ios/PhrabitCapture/" + file, import.meta.url), "utf8");
const origin = "https://phrabit-ios-enrollment-preview-123456789-renponpons-projects.vercel.app";
const deviceEnvironment = 'com.apple.developer.devicecheck.appattest-environment';

test("the owner-only build uses the existing identities and puts the proof and private Preview configuration only in the app", () => {
  const { targets } = guestOwnerVoiceUnsignedSpec();
  const app = targets.PhrabitCapture;
  const control = targets.PhrabitCaptureControl;
  assert.equal(app.info.properties.PhrabitGuestOwnerVoiceOrigin, origin);
  assert.equal(app.entitlements.properties[deviceEnvironment], "production");
  assert.deepEqual(app.info.properties["CFBundleURLTypes:REPLACE"], []);
  assert.equal(control.info.properties.PhrabitGuestOwnerVoiceOrigin, undefined);
  assert.equal(control.entitlements, undefined);
  assert.equal(app.info.properties.ITSAppUsesNonExemptEncryption, undefined);
  const configured = { IOS_OFFLINE_INTERNAL_VARIANT: "guest-owner-voice", IOS_GUEST_NO_AUTO_DISTRIBUTION: "true", IOS_GUEST_OWNER_VOICE_ORIGIN: origin };
  assert.equal(offlineInternalVariant(configured), "guest-owner-voice");
  assert.throws(() => offlineInternalVariant({ ...configured, IOS_GUEST_OWNER_VOICE_ORIGIN: "https://phrabit.com" }));
  assert.throws(() => offlineInternalVariant({ ...configured, IOS_ENROLLMENT_EXPORT_EXEMPT: "true" }));
  const inspected = { offlineInternalVariant: "guest-owner-voice", previewAuthOnly: false, audioPilotMode: null,
    audioPilotVariant: "none", offlineInspectionPassed: true };
  assert.throws(() => assertTestFlightUploadAllowed(inspected, "none", "guest-owner-voice"));
  assert.doesNotThrow(() => assertTestFlightUploadAllowed({ ...inspected, ownerVoiceInspectionPassed: true }, "none", "guest-owner-voice"));
});

test("no microphone data is sent at launch, on timer, or without a live one-shot window and explicit stop", () => {
  const app = read("App/PhrabitCaptureApp.swift");
  const scene = read("App/GuestCaptureHomeView.swift");
  const client = read("App/GuestOwnerVoiceClient.swift");
  const model = read("App/CaptureViewModel.swift");
  assert.match(app, /#elseif PHRABIT_GUEST_OWNER_VOICE/);
  assert.match(scene, /action: model\.stopAndTranslate/);
  assert.match(scene, /CaptureLaunchRequest\.consume\(\)[\s\S]*?requestRecording\(\)/);
  assert.match(scene, /arm|ownerAgreed/);
  assert.match(scene, /GuestCaptureFixture\.maximumRecordingDuration/);
  assert.match(model, /onTimeLimit = \{[\s\S]*?録音を破棄しました。音声は送信していません。/);
  assert.match(model, /recorder\.stop\(\)[\s\S]*?combined\.recognizeAndTranslate/);
  assert.match(client, /KeychainGuestAttestKeyStore\(scope: \.firstEnrollmentProbe\)/);
  assert.match(client, /expiresAt = try await checkWindow\(expectedMode: "live"\)/);
  assert.match(client, /guard status\.mode == expectedMode/);
  assert.match(client, /guard ready, let expiresAt else[\s\S]*?attempted = true[\s\S]*?request\("capture", body: audio/);
  assert.match(client, /request\("status", body: nil, mediaType: nil\)/);
  assert.doesNotMatch(client, /generateKey\(|attestKey\(|UserDefaults|SecItemDelete|\/api\/ios\/guest\/register|OPENAI_API_KEY|GEMINI_API_KEY/);
});

test("the no-recording check uses the same capture signature, existing key, and sends no request body", () => {
  const client = read("App/GuestOwnerVoiceClient.swift");
  const scene = read("App/GuestCaptureHomeView.swift");
  const probe = client.split("func verifySignatureWithoutRecording()")[1].split("private func checkWindow")[0];
  assert.match(probe, /checkWindow\(expectedMode: "mock"\)/);
  assert.match(probe, /Data\("phrabit-owner-voice-no-recording-v1"\.utf8\)/);
  assert.match(probe, /signatureHeaders\(for: sample/);
  assert.match(probe, /request\("signature", body: nil, mediaType: nil, headers: proof\)/);
  assert.match(probe, /reply\.status == "verified", reply\.requestId == requestId/);
  assert.doesNotMatch(probe, /request\("capture"|submit\(|recorder|useOwnerWindow/);
  assert.match(client, /signatureHeaders\(for: audio/);
  assert.match(client, /func signatureHeaders[\s\S]*?ios-guest-preview-v1[\s\S]*?generateAssertion\(key\.identifier/);
  const action = scene.split("private func checkOwnerSignature()")[1].split("private func clearOwnerWindow")[0];
  assert.match(scene, /Button\("端末の署名を確認（録音なし）", action: checkOwnerSignature\)/);
  assert.match(action, /client\.verifySignatureWithoutRecording\(\)/);
  assert.doesNotMatch(action, /useOwnerWindow|checkWithoutAudio|requestRecording|requestMicrophone/);
});
