import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { assertTestFlightUploadAllowed, checkOfflineFlags, guestOwnerVoiceUnsignedSpec, offlineInternalVariant, verificationUnsignedSpec } from "./ios-testflight.mjs";

const read = file => readFileSync(new URL("../native/ios/PhrabitCapture/" + file, import.meta.url), "utf8");
const origin = "https://phrabit-ios-enrollment-preview-123456789-renponpons-projects.vercel.app";
const deviceEnvironment = 'com.apple.developer.devicecheck.appattest-environment';

test("account chooser is a separate unsigned option, bound to the page and challenge", () => {
  const sheet = read("GuestBeta/AccountPrompt.swift");
  const source = read("GuestBeta/GuestTabsApp.swift") + "\n" + sheet;
  assert.match(sheet, /^#if PHRABIT_ACCOUNT_PILOT\s+import AuthenticationServices/);
  assert.match(source, /SignInWithAppleButton\(\.signIn\)/);
  assert.match(source, /requestedScopes = login \? \[\.email\] : \[\]/);
  assert.match(source, /request\.nonce = prompt\.nonce/);
  assert.match(source, /credential\.state == prompt\.id\.uuidString/);
  assert.match(source, /if !login, let code = credential\.authorizationCode/);
  assert.match(source, /guard accountPrompt\?\.id == id/);
  assert.match(source, /await waitForForeground\(prompt\.page\)[\s\S]*!Task\.isCancelled, active, prompt\.page == pageID/);
  assert.match(source, /prompt\.page == pageID, !failed, operation == nil, config\?\.permits\(web\?\.url\)/);
  assert.match(source, /message\.frameInfo\.isMainFrame,[\s\S]*config\.permits\(message\.frameInfo\.request\.url\)[\s\S]*if data\["action"\] == "account"/);
  assert.doesNotMatch(sheet, /UserDefaults|UIPasteboard|print\(|URLSession|\.fullName|\.email\?/);
  assert.throws(() => checkOfflineFlags(["PHRABIT_ACCOUNT_PILOT"], "guest-beta", false));
  assert.doesNotMatch(read("guest-tabs.yml"), /PHRABIT_ACCOUNT_PILOT|com\.apple\.developer\.applesignin/);
});

test("Apple test app cannot share the daily bundle, record, invoke Google, or answer another page", () => {
  const config = read("account-pilot.yml");
  assert.match(config, /PRODUCT_BUNDLE_IDENTIFIER: com\.phrabit\.accounts\n/);
  assert.match(config, /com\.apple\.developer\.applesignin:\s+- Default/);
  assert.deepEqual([...config.matchAll(/^      - (.+)$/gm)].map(match => match[1]),
    ["AccountPilot", "GuestBeta/AccountPrompt.swift", "App/Assets.xcassets"]);
  assert.doesNotMatch(config, /Microphone|devicecheck|app-extension|CFBundleURLTypes|keychain-access-groups/);
  const app = read("AccountPilot/AccountPilotApp.swift");
  assert.match(app, /message\.webView === web, message\.frameInfo\.isMainFrame/);
  assert.match(app, /permits\(message\.frameInfo\.request\.url\), permits\(web\.url\)/);
  assert.match(app, /"X-Phrabit-Pilot"\) == "accounts-v1"/);
  assert.match(app, /current\.page == page && !failed && permits\(web\.url\)/);
  assert.match(app, /data\["action"\] == "account"[\s\S]*\["login", "confirm"\]\.contains\(purpose\)/);
  assert.doesNotMatch(app, /AudioRecorder|AVFoundation|DeviceCheck|UserDefaults|UIPasteboard|print\(|URLSession/);
  const chooser = read("GuestBeta/AccountPrompt.swift").replace(/#if !PHRABIT_ISOLATED_ACCOUNT[\s\S]*?#endif/g, "");
  assert.doesNotMatch(chooser, /"google"|"revoke"/);
});

test("the unsigned pilot flag only affects the release app, not SwiftPM dependencies or the control", () => {
  const workflow = readFileSync(new URL("../.github/workflows/ios-guest-device-check.yml", import.meta.url), "utf8");
  const pilot = workflow.split("- name: Compile the isolated account UI")[1];
  assert.ok(pilot);
  assert.doesNotMatch(pilot, /SWIFT_ACTIVE_COMPILATION_CONDITIONS\s*=/);
  const overlay = pilot.match(/cat > account-tabs\.json <<'JSON'\s+([\s\S]*?)\s+JSON\s+xcodegen generate --spec account-tabs\.json/);
  assert.ok(overlay);
  const Release = { SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) PHRABIT_ACCOUNT_PILOT" };
  assert.deepEqual(JSON.parse(overlay[1]), {
    include: ["guest-tabs.yml"],
    targets: { PhrabitCapture: { settings: { configs: { Release } } } },
  });
  assert.match(pilot, /-derivedDataPath "\$derived" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build/);
});

test("invitation admission precedes enrollment and only compiles in the isolated pilot", () => {
  const source = read("GuestBeta/GuestInvitedDevice.swift");
  assert.match(source, /^#if PHRABIT_ACCOUNT_PILOT[\s\S]*#endif\s*$/);
  assert.match(source, /protocol GuestInvitationStore: GuestAttestKeyStore/);
  assert.match(source, /link\.absoluteString == configuration\.web\.appendingPathComponent\("join"\)\.absoluteString \+ "#" \+ invitation/);
  assert.match(source, /reply\.status == 200[\s\S]*"admitted"[\s\S]*consent\(\), try store\.read\(\) == previous[\s\S]*prepareWithoutAudio\(allowEnrollment: previous\?\.phase != \.registered\)/);
  assert.doesNotMatch(source, /URLSession|UIPasteboard|UserDefaults|firstEnrollmentProbe|\/capture|print\(/);
  const workflow = readFileSync(new URL("../.github/workflows/ios-guest-device-check.yml", import.meta.url), "utf8");
  assert.match(workflow, /swiftc -parse-as-library -D PHRABIT_ACCOUNT_PILOT[\s\S]*GuestInvitedDevice\.swift[\s\S]*"\$RUNNER_TEMP\/invited-device-tests"\s*\n\s*"\$RUNNER_TEMP\/invited-device-tests"/);
});

test("voice onboarding is opt-in, existing-key only, with a recovery action for denied microphones", () => {
  const source = read("GuestBeta/GuestTabsApp.swift");
  const consent = source.slice(source.indexOf('.alert("音声翻訳のデータ送信"'), source.indexOf('.alert("マイクがオフです"'));
  assert.match(consent, /role: \.cancel\) \{ tabs\.cancel\(\) \}/);
  assert.match(consent, /18歳以上.*同意して録音.*tabs\.accept\(\)/);
  assert.match(consent, /停止して翻訳.*音声をOpenAI.*日本語をGoogle Gemini.*14\.8秒.*送信しません/);
  assert.doesNotMatch(source, /allowEnrollment:\s*true|accept\(record:|同意して設定のみ/);
  assert.match(source, /prepareWithoutAudio\(\)[\s\S]+guard active, onTranslationTab[\s\S]+betaConsentMarker[\s\S]+start\(\)/);
  assert.match(source, /catch AudioRecorder\.RecordingError\.permissionDenied[\s\S]+cancel\(\)\s+microphoneDenied = true/);
  assert.match(source, /Button\("設定を開く"\)[\s\S]+UIApplication\.openSettingsURLString/);
  assert.doesNotMatch(read("Control/PhrabitCaptureControl.swift"), /固定サンプル/);
});

test("signed archive requires exactly the selected mode for both the app and control", () => {
  const variant = "guest-owner-voice";
  for (const deviceOnly of [true, false]) {
    const spec = deviceOnly ? verificationUnsignedSpec() : guestOwnerVoiceUnsignedSpec(true);
    for (const target of Object.values(spec.targets)) {
      const flags = target.settings.configs.Release.SWIFT_ACTIVE_COMPILATION_CONDITIONS.split(/\s+/);
      checkOfflineFlags(flags, variant, deviceOnly);
      assert.throws(() => checkOfflineFlags(flags, variant, !deviceOnly));
      assert.throws(() => checkOfflineFlags([], variant, deviceOnly));
      assert.throws(() => checkOfflineFlags(["PHRABIT_TABS_DEVICE_ONLY", "PHRABIT_GUEST_OWNER_VOICE"], variant, deviceOnly));
    }
  }
  assert.throws(() => checkOfflineFlags(["PHRABIT_TABS_DEVICE_ONLY"], "none", true));
  assert.throws(() => checkOfflineFlags(["PHRABIT_TABS_DEVICE_ONLY"], "none", false));
});

test("device-only tabs omit recording, reject unapproved hosts and use registered keys only", () => {
  const { targets } = verificationUnsignedSpec();
  const app = targets.PhrabitCapture;
  assert.equal(app.info.properties.PhrabitVerifyExistingKeyOnly, true);
  assert.deepEqual(app.sources, ["App/PrivacyInfo.xcprivacy"]);
  assert.equal(app.settings.configs.Release.EXCLUDED_SOURCE_FILE_NAMES, "AudioRecorder.swift CaptureM4AEncoder.swift");
  for (const target of Object.values(targets)) {
    assert.equal(target.settings.configs.Release.SWIFT_ACTIVE_COMPILATION_CONDITIONS, "$(inherited) PHRABIT_TABS_DEVICE_ONLY");
  }
  assert.throws(() => offlineInternalVariant({
    IOS_OFFLINE_INTERNAL_VARIANT: "guest-owner-voice", IOS_GUEST_NO_AUTO_DISTRIBUTION: "true",
    IOS_OWNER_TABS_ORIGIN: app.info.properties.PhrabitTabsOrigin,
    IOS_GUEST_OWNER_VOICE_ORIGIN: app.info.properties.PhrabitGuestAPIOrigin,
  }), /isolated enrollment/);
  assert.match(read("GuestBeta/GuestTabsConfiguration.swift"), /#if PHRABIT_TABS_DEVICE_ONLY\s+guard path == "\/api\/ios\/guest\/device-check"/);
  assert.match(read("GuestBeta/GuestTabsApp.swift"), /try await client\.verifyExistingKey\(\)/);
});

test("owner tabs keep the existing identity, separate voice route, sign-in callback and private trial", () => {
  const spec = guestOwnerVoiceUnsignedSpec(true);
  const app = spec.targets.PhrabitCapture;
  const properties = app.info.properties;
  assert.deepEqual(spec.include, ["guest-tabs.yml"]);
  assert.equal(properties.PhrabitGuestAPIOrigin, origin);
  assert.notEqual(properties.PhrabitTabsOrigin, origin);
  assert.equal(properties.PhrabitTabsAuthOrigin, "https://auth-fixture.invalid");
  assert.ok(!("CFBundleURLTypes:REPLACE" in properties));
  assert.ok(app.sources.includes("App/GuestOwnerVoiceClient.swift"));
  assert.ok(app.sources.includes("App/PrivacyInfo.xcprivacy"));
  assert.match(app.settings.configs.Release.SWIFT_ACTIVE_COMPILATION_CONDITIONS, /PHRABIT_GUEST_OWNER_VOICE/);
  assert.doesNotMatch(JSON.stringify(spec.targets.PhrabitCaptureControl), /https:|PhrabitTabsOrigin/);
  const source = read("GuestBeta/GuestTabsApp.swift");
  assert.match(source, /guard trialReady else[\s\S]+showTicket = true[\s\S]+return[\s\S]+emit\("preparing"\)/);
  assert.match(source, /try await candidate.checkWithoutAudio\(\)/);
  assert.match(source, /trial = nil\s+do \{\s+let result = try await client.submit\(audio:/);
  assert.doesNotMatch(source, /UserDefaults.*ticket|postMessage.*ticket|print\(/i);
});

test("owner tabs require independent Preview hosts and the approved auth project", () => {
  const values = { IOS_OFFLINE_INTERNAL_VARIANT: "guest-owner-voice", IOS_GUEST_NO_AUTO_DISTRIBUTION: "true",
    IOS_GUEST_OWNER_VOICE_ORIGIN: origin, IOS_OWNER_TABS_ORIGIN: origin.replace("123456789", "987654321") };
  assert.throws(() => offlineInternalVariant(values), /isolated auth project/);
  assert.throws(() => offlineInternalVariant({ ...values, IOS_OWNER_TABS_REF: "abcdefghijklmnopqrst" }), /isolated auth project/);
  assert.throws(() => offlineInternalVariant({ ...values, IOS_OWNER_TABS_ORIGIN: origin }));
  assert.throws(() => offlineInternalVariant({ ...values, IOS_OWNER_TABS_ORIGIN: "https://phrabit.com" }));
  assert.throws(() => offlineInternalVariant({ ...values, IOS_OFFLINE_INTERNAL_VARIANT: "guest-home" }));
});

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
