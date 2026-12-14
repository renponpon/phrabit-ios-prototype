import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { checkBetaBinary, checkBuildToolchain, checkOfflineFlags, ownerTabsSettings } from './ios-testflight.mjs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { approvedPreviewProjectDigest, assertDistributionProfileAppAttestProduction, assertGuestConnectionBundle, assertGuestDeviceInAppBundle, assertGuestDeviceProbeBundle, assertTestFlightUploadAllowed, audioPilotMode, classifyCommandFailure, dependencyRevisions, distributionSpec, guestConnectionDistributionSpec, guestDeviceInAppDistributionSpec, guestDeviceInAppUnsignedReleaseSpec, guestDeviceProbeDistributionSpec, guestUnsignedSpec, inspectEncryptionEvidence, offlineInternalVariant, previewAuthPrivacyCategories, previewAuthSettings, targetSettingsArguments, validateExecution } from './ios-testflight.mjs';
import { assertGuestAudioProbeBundle, assertGuestAudioProbeEntitlements, guestAudioProbeDistributionSpec, guestAudioProbeUnsignedReleaseSpec } from './ios-testflight.mjs';
import { assertGuestFirstEnrollmentBundle, enrollmentExportExempt, guestFirstEnrollmentDistributionSpec, inspectEnrollmentExportEvidence } from './ios-testflight.mjs';

const approved = { GITHUB_ACTIONS: 'true', GITHUB_REPOSITORY: 'renponpon/phrabit-ios-prototype', GITHUB_REF: 'refs/heads/main', EXPECTED_COMMIT: 'a'.repeat(40), GITHUB_SHA: 'a'.repeat(40), RUNNER_TEMP: '/tmp/runner' };
const appUuid = '11111111-1111-1111-1111-111111111111';
const controlUuid = '22222222-2222-2222-2222-222222222222';
const archivePilot = { IOS_AUDIO_PILOT_ACTION: 'archive', IOS_AUDIO_PILOT_VARIANT: 'translation-home' };
const readyPilotUpload = { IOS_AUDIO_PILOT_ACTION: 'internal-upload', IOS_AUDIO_PILOT_VARIANT: 'translation-home', IOS_AUDIO_PILOT_NO_AUTO_DISTRIBUTION: 'true' };
const enrollmentOrigin = 'https://phrabit-ios-enrollment-preview-123456789-renponpons-projects.vercel.app';

test('enrollment signing pins a dedicated HTTPS origin and isolates the internal build', () => {
  const mode = { IOS_OFFLINE_INTERNAL_VARIANT: 'guest-first-enrollment', IOS_FIRST_ENROLLMENT_ORIGIN: enrollmentOrigin, IOS_GUEST_NO_AUTO_DISTRIBUTION: 'true' };
  assert.equal(offlineInternalVariant(mode), 'guest-first-enrollment');
  for (const origin of ['', 'https://phrabit.com', enrollmentOrigin + '.invalid', enrollmentOrigin + '/api', enrollmentOrigin + '?x=1',
    enrollmentOrigin + ':443', enrollmentOrigin + '\n', enrollmentOrigin.replace('enrollment', 'guest')]) {
    assert.throws(() => offlineInternalVariant({ ...mode, IOS_FIRST_ENROLLMENT_ORIGIN: origin }), /isolated enrollment Preview/);
  }
  assert.throws(() => offlineInternalVariant({ ...mode, IOS_OFFLINE_INTERNAL_VARIANT: 'guest-home' }), /Only the enrollment build/);
  assert.throws(() => offlineInternalVariant({ ...mode, IOS_GUEST_NO_AUTO_DISTRIBUTION: 'false' }), /automatic distribution/);
  for (const flag of ['IOS_PREVIEW_AUTH_ONLY', 'IOS_PREVIEW_CAPTURE_CHECK', 'IOS_PREVIEW_MOCK_RECORDING', 'IOS_PREVIEW_AUDIO_ACCESS_ONLY']) {
    assert.throws(() => offlineInternalVariant({ ...mode, [flag]: 'true' }), /exclude Preview modes/);
  }
  const spec = guestFirstEnrollmentDistributionSpec('TESTTEAM01', appUuid, '29.1', enrollmentOrigin);
  assert.deepEqual(spec.include, ['guest-enrollment-probe.yml']);
  assert.deepEqual(Object.keys(spec.targets), ['PhrabitGuestEnrollmentProbe']);
  const target = spec.targets.PhrabitGuestEnrollmentProbe;
  assert.equal(target.settings.configs.Release.PROVISIONING_PROFILE_SPECIFIER, appUuid);
  assert.equal(target.info.properties.PhrabitGuestEnrollmentOrigin, enrollmentOrigin);
  assert.equal(target.info.properties.PhrabitGuestFirstEnrollmentOnly, true);
  const state = { offlineInternalVariant: 'guest-first-enrollment', previewAuthOnly: false, audioPilotMode: null,
    audioPilotVariant: 'none', offlineInspectionPassed: true, deviceInAppInspectionPassed: true };
  assert.throws(() => assertTestFlightUploadAllowed(state, 'none', 'guest-first-enrollment'), /standalone signed app inspection/);
  assert.doesNotThrow(() => assertTestFlightUploadAllowed({ ...state, firstEnrollmentInspectionPassed: true }, 'none', 'guest-first-enrollment'));
});

test('enrollment bundle checks prevent recording, old key deletion, or unintended origins and entitlements', () => {
  const info = { CFBundleIdentifier: 'com.phrabit.app', CFBundleExecutable: 'PhrabitGuestEnrollmentProbe', CFBundleVersion: '29.1',
    CFBundleShortVersionString: '0.1.0', PhrabitGuestFirstEnrollmentOnly: true, PhrabitGuestEnrollmentOrigin: enrollmentOrigin };
  const executable = Buffer.from(['com.phrabit.app.guest-first-enrollment.v1', '/api/ios/guest/challenge', '/api/ios/guest/register',
    '/api/ios/guest/device-check', 'X-Phrabit-Enrollment-Ticket', 'DCAppAttestService', 'URLSession'].join(' '));
  const entitlements = { 'application-identifier': 'TESTTEAM01.com.phrabit.app', 'com.apple.developer.team-identifier': 'TESTTEAM01',
    'keychain-access-groups': ['TESTTEAM01.com.phrabit.app'], 'com.apple.developer.devicecheck.appattest-environment': 'production' };
  const check = (plist = info, bytes = executable, permissions = entitlements) =>
    assertGuestFirstEnrollmentBundle(plist, bytes, permissions, 'TESTTEAM01', '29.1', enrollmentOrigin);
  assert.doesNotThrow(() => check());
  assert.throws(() => check({ ...info, PhrabitGuestEnrollmentOrigin: 'https://phrabit.com' }));
  assert.throws(() => check({ ...info, NSMicrophoneUsageDescription: 'synthetic' }));
  assert.throws(() => check({ ...info, ITSAppUsesNonExemptEncryption: false }));
  assert.throws(() => check(info, executable, { ...entitlements, 'keychain-access-groups': ['TESTTEAM01.other'] }));
  for (const forbidden of ['AVAudioRecorder', '/api/ios/guest/capture', 'SecItemDelete', 'WKWebView', 'x-vercel-protection-bypass']) {
    assert.throws(() => check(info, Buffer.concat([executable, Buffer.from(forbidden)])));
  }
  const approvedCheck = plist => assertGuestFirstEnrollmentBundle(plist, executable, entitlements, 'TESTTEAM01', '29.1', enrollmentOrigin, true);
  assert.doesNotThrow(() => approvedCheck({ ...info, ITSAppUsesNonExemptEncryption: false }));
  assert.throws(() => approvedCheck(info));
  assert.throws(() => approvedCheck({ ...info, ITSAppUsesNonExemptEncryption: 'false' }));
  assert.throws(() => approvedCheck({ ...info, ITSAppUsesNonExemptEncryption: false, ITSEncryptionExportComplianceCode: 'fake' }));
});

test('export metadata is opt-in for the approved recheck bundle and must match the signed archive and IPA review', () => {
  assert.equal(enrollmentExportExempt({}), false);
  const mode = { IOS_OFFLINE_INTERNAL_VARIANT: 'guest-first-enrollment', IOS_ENROLLMENT_EXPORT_EXEMPT: 'true' };
  assert.equal(enrollmentExportExempt(mode), true);
  assert.throws(() => enrollmentExportExempt({ ...mode, IOS_OFFLINE_INTERNAL_VARIANT: 'guest-home' }), /limited/);
  const info = enabled => guestFirstEnrollmentDistributionSpec('TESTTEAM01', appUuid, '30.1', enrollmentOrigin, enabled)
    .targets.PhrabitGuestEnrollmentProbe.info.properties;
  assert.ok(!Object.hasOwn(info(false), 'ITSAppUsesNonExemptEncryption'));
  assert.equal(info(true).ITSAppUsesNonExemptEncryption, false);
  const state = { offlineInternalVariant: 'guest-first-enrollment', previewAuthOnly: false, audioPilotMode: null,
    audioPilotVariant: 'none', offlineInspectionPassed: true, firstEnrollmentInspectionPassed: true, enrollmentExportExempt: true };
  assert.throws(() => assertTestFlightUploadAllowed(state, 'none', 'guest-first-enrollment'), /archive and IPA/);
  assert.doesNotThrow(() => assertTestFlightUploadAllowed({ ...state, enrollmentExportInspectionPassed: true }, 'none', 'guest-first-enrollment'));
  const links = '\t/System/Library/Frameworks/Security.framework/Security (compatibility version 1.0.0, current version 1.0.0)';
  assert.doesNotThrow(() => inspectEnrollmentExportEvidence(links, '', []));
  assert.throws(() => inspectEnrollmentExportEvidence(links, '', ['Unexpected.framework']), /Embedded libraries/);
  assert.throws(() => inspectEnrollmentExportEvidence(links, '_EVP_EncryptInit_ex', []), /cryptography/);
});

test('requires the exact approved main commit in the dedicated repository', () => { validateExecution(approved); });
test('rejects another repository or branch', () => {
  assert.throws(() => validateExecution({ ...approved, GITHUB_REPOSITORY: 'example/other' }));
  assert.throws(() => validateExecution({ ...approved, GITHUB_REF: 'refs/heads/other' }));
});
test('rejects missing or mismatched full commit SHA', () => {
  assert.throws(() => validateExecution({ ...approved, EXPECTED_COMMIT: 'aaaaaaa' }));
  assert.throws(() => validateExecution({ ...approved, GITHUB_SHA: 'b'.repeat(40) }));
});
test('rejects execution outside GitHub hosted context', () => {
  assert.throws(() => validateExecution({ ...approved, GITHUB_ACTIONS: 'false' }));
  assert.throws(() => validateExecution({ ...approved, RUNNER_TEMP: '' }));
});
test('keeps per-target manual signing profiles separate', () => {
  const spec = distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1');
  assert.equal(spec.targets.PhrabitCapture.settings.base.PROVISIONING_PROFILE_SPECIFIER, appUuid);
  assert.equal(spec.targets.PhrabitCaptureControl.settings.base.PROVISIONING_PROFILE_SPECIFIER, controlUuid);
  assert.equal(spec.settings.base.CODE_SIGN_STYLE, 'Manual');
  for (const target of ['PhrabitCapture', 'PhrabitCaptureControl']) {
    assert.equal(spec.targets[target].settings.base.CODE_SIGN_STYLE, 'Manual');
    assert.equal(spec.targets[target].settings.base.CODE_SIGN_IDENTITY, 'Apple Distribution');
    assert.equal(spec.targets[target].settings.base['CODE_SIGN_IDENTITY[sdk=iphoneos*]'], 'Apple Distribution');
    assert.equal(spec.targets[target].settings.base.CURRENT_PROJECT_VERSION, '1.1');
    assert.equal(spec.targets[target].settings.base.MARKETING_VERSION, '0.1.0');
    assert.equal(spec.targets[target].info.properties.CFBundleVersion, '$(CURRENT_PROJECT_VERSION)');
    assert.equal(spec.targets[target].info.properties.CFBundleShortVersionString, '$(MARKETING_VERSION)');
  }
});
test('rejects invalid team, duplicate profiles, and invalid build versions', () => {
  assert.throws(() => distributionSpec('invalid', appUuid, controlUuid, '1.1'));
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, appUuid, '1.1'));
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '0.1'));
});
test('distribution workflow stays manually gated and separate from unsigned CI', () => {
  const workflow = readFileSync(new URL('../.github/workflows/ios-testflight.yml', import.meta.url), 'utf8');
  assert.match(workflow, /environment: ios-testflight/);
  assert.match(workflow, /expected_commit:/);
  assert.match(workflow, /default: false/);
  assert.match(workflow, /if: \$\{\{ always\(\) \}\}/);
  assert.match(workflow, /persist-credentials: false/);
  const sdk27 = "(inputs.sdk27_device_only || inputs.offline_internal_variant == 'guest-beta')";
  assert.ok(workflow.includes("runs-on: ${{ " + sdk27 + " && 'xcode-27' || 'macos-26-intel' }}"));
  assert.ok(workflow.includes("IOS_SDK27_DEVICE_ONLY: ${{ inputs.sdk27_device_only }}"));
  assert.ok(workflow.includes(sdk27 + " && '/Applications/Xcode_27.2.app/Contents/Developer'"));
  assert.match(workflow, /confirm_beta_upload:\s+description:[^\r\n]+\s+type: boolean\s+default: false/);
  assert.ok(workflow.includes("(!inputs.sdk27_device_only || inputs.offline_internal_variant == 'guest-owner-voice')"));
  assert.ok(workflow.includes("(!inputs.confirm_beta_upload || inputs.offline_internal_variant == 'guest-beta')"));
  assert.ok(workflow.includes("IOS_CONFIRM_BETA_UPLOAD: ${{ inputs.confirm_beta_upload }}"));
  assert.ok(workflow.includes('scripts/test-ios-guest-beta.swift'));
  assert.doesNotMatch(workflow, /^\s+(push|pull_request|schedule):/m);
  assert.doesNotMatch(workflow, /upload-artifact|actions\/cache|allowProvisioningUpdates/);
});

test('only device verification and the separate beta may sign with the pinned SDK 27 toolchain', () => {
  checkBuildToolchain(true, true, 'Xcode 27.2\nBuild version 27B52\n', '27.2\n');
  checkBuildToolchain(false, false, 'Xcode 26.2', '26.2');
  assert.throws(() => checkBuildToolchain(true, false, 'Xcode 26.2', '26.2'));
  assert.throws(() => checkBuildToolchain(false, true, 'Xcode 27.2', '27.2'));
  assert.throws(() => checkBuildToolchain(true, true, 'Xcode 26.2', '27.2'));
  assert.throws(() => checkBuildToolchain(true, true, 'Xcode 27.2', '26.2'));
  checkBuildToolchain(false, false, 'Xcode 27.2', '27.2', true);
  assert.throws(() => checkBuildToolchain(true, true, 'Xcode 27.2', '27.2', true));
  assert.throws(() => checkBuildToolchain(false, true, 'Xcode 27.2', '27.2', true));
  assert.throws(() => checkBuildToolchain(false, false, 'Xcode 26.2', '27.2', true));
  assert.throws(() => checkBuildToolchain(false, false, 'Xcode 27.2', '27.1', true));
  assert.throws(() => checkBuildToolchain(false, false, 'Xcode 27.2', '27.2'));
});

test('beta signing requires the fixed verification pair and isolated auth, never a pattern match or a fallback', context => {
  const web = 'https://phrabit-fixture-beta-web.vercel.app';
  const api = web.replace('-web.', '-voice.');
  const reference = 'abcdefghijklmnopqrst';
  const mode = { IOS_OFFLINE_INTERNAL_VARIANT: 'guest-beta', IOS_GUEST_NO_AUTO_DISTRIBUTION: 'true',
    IOS_OWNER_TABS_ORIGIN: web, IOS_GUEST_OWNER_VOICE_ORIGIN: api, IOS_OWNER_TABS_REF: reference };
  assert.throws(() => offlineInternalVariant(mode), /fixed verification/);
  assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: 'guest-beta' }), /fixed verification/);
  assert.throws(() => offlineInternalVariant({ IOS_CONFIRM_BETA_UPLOAD: 'true' }), /exclusive/);

  const hash = value => createHash('sha256').update(value).digest('hex');
  const fixturePins = new Map([
    [hash(web + '\n' + api), '3a0edb2adb32498b47a8f2a45f320a2fdf4a9e0cf793f74e1e712f1b3a0376da'],
    [hash(reference), approvedPreviewProjectDigest]
  ]);
  const prototype = Object.getPrototypeOf(createHash('sha256'));
  const digest = prototype.digest;
  context.mock.method(prototype, 'digest', function (format) {
    const actual = digest.call(this, format);
    return fixturePins.get(actual) ?? actual;
  });
  assert.equal(offlineInternalVariant(mode), 'guest-beta');
  assert.equal(offlineInternalVariant({ ...mode, IOS_CONFIRM_BETA_UPLOAD: 'true' }), 'guest-beta');
  for (const invalid of [
    { IOS_OWNER_TABS_ORIGIN: web + '/' }, { IOS_GUEST_OWNER_VOICE_ORIGIN: api + '?x=1' },
    { IOS_OWNER_TABS_REF: '' }, { IOS_OWNER_TABS_REF: reference.replace('a', 'b') },
    { IOS_GUEST_NO_AUTO_DISTRIBUTION: 'false' }, { IOS_SDK27_DEVICE_ONLY: 'true' },
    { IOS_PREVIEW_AUTH_ONLY: 'true' }, { IOS_PREVIEW_PUBLISHABLE_KEY: 'unexpected' },
    { IOS_ENROLLMENT_EXPORT_EXEMPT: 'true' }, archivePilot
  ]) assert.throws(() => offlineInternalVariant({ ...mode, ...invalid }));
  const device = ownerTabsSettings({ ...mode, IOS_OFFLINE_INTERNAL_VARIANT: 'guest-owner-voice' });
  assert.equal(device.deviceOnly, true);
  const signing = tabs => distributionSpec('TESTTEAM01', appUuid, controlUuid, '41.1', undefined, 'guest-beta', 'none', api, tabs);
  assert.throws(() => signing(device));
  assert.throws(() => signing({ web, auth: 'https://auth-fixture.invalid' }));
  const spec = signing(ownerTabsSettings(mode));
  assert.deepEqual(spec.include, ['guest-tabs.yml']);
  const { PhrabitCapture: app, PhrabitCaptureControl: control } = spec.targets;
  assert.deepEqual(app.sources, ['App/PrivacyInfo.xcprivacy']);
  assert.equal(app.info.properties.PhrabitTabsOrigin, web);
  assert.equal(app.info.properties.PhrabitGuestAPIOrigin, api);
  assert.equal(app.info.properties.PhrabitTabsAuthOrigin, 'https://' + reference + '.supabase.co');
  assert.doesNotMatch(JSON.stringify(control), /https:|PhrabitTabsOrigin|PhrabitGuestAPIOrigin/);
  assert.doesNotMatch(JSON.stringify(spec), /GuestOwnerVoice|PhrabitVerifyExistingKeyOnly|EXCLUDED_SOURCE|PHRABIT_|PhrabitPreviewAuthOnly/);
  for (const [target, uuid] of [[app, appUuid], [control, controlUuid]]) {
    assert.equal(target.info.properties.PhrabitGuestBeta, true);
    assert.equal(target.settings.base.CODE_SIGN_STYLE, 'Manual');
    assert.equal(target.settings.base.PROVISIONING_PROFILE_SPECIFIER, uuid);
  }
});

test('beta requires default tabs, capture and explanation with no legacy voice ticket', () => {
  checkOfflineFlags([], 'guest-beta', false);
  for (const flag of ['PHRABIT_TABS_DEVICE_ONLY', 'PHRABIT_GUEST_OWNER_VOICE', 'PHRABIT_LOCAL_LIVE_AUDIO', 'PHRABIT_OFFLINE_GUEST_TESTFLIGHT']) {
    assert.throws(() => checkOfflineFlags([flag], 'guest-beta', false));
  }
  assert.throws(() => checkOfflineFlags([], 'guest-beta', true));
  const explanation = 'phrabit-ios-guest-explanation-v1';
  const capture = '/api/ios/guest/capture';
  checkBetaBinary(Buffer.from(explanation + capture));
  for (const invalid of [explanation, capture, explanation + capture + 'X-Phrabit-Voice-Ticket']) {
    assert.throws(() => checkBetaBinary(Buffer.from(invalid)));
  }
});

test('beta upload needs separate approval and both completed inspections for this variant', () => {
  const ready = { offlineInternalVariant: 'guest-beta', audioPilotMode: null, audioPilotVariant: 'none',
    previewAuthOnly: false, offlineInspectionPassed: true, betaInspectionPassed: true, betaUploadApproved: true };
  assertTestFlightUploadAllowed(ready, 'none', 'guest-beta');
  for (const invalid of [{ betaUploadApproved: false }, { betaInspectionPassed: false, ownerVoiceInspectionPassed: true },
    { offlineInspectionPassed: false }, { offlineInternalVariant: 'guest-owner-voice' }, { previewAuthOnly: true }]) {
    assert.throws(() => assertTestFlightUploadAllowed({ ...ready, ...invalid }, 'none', 'guest-beta'));
  }
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'none', 'guest-owner-voice'));
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'none'));
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'legacy'));
});

test('SDK 27 unsigned device verification and beta builds are isolated and mutually exclusive', () => {
  const workflow = readFileSync(new URL('../.github/workflows/ios-guest-device-check.yml', import.meta.url), 'utf8');
  const [legacy, device] = workflow.split('  verify-sdk27:');
  assert.match(legacy, /inputs\.confirm_unsigned && !inputs\.sdk27_device_only && !inputs\.sdk27_beta/);
  assert.match(device, /inputs\.confirm_unsigned && !inputs\.compile_owner_voice && \(inputs\.sdk27_device_only != inputs\.sdk27_beta\)/);
  const [verification, beta] = device.split('      - name: Build and inspect unsigned beta tabs');
  assert.ok(verification.includes('if: ${{ inputs.sdk27_device_only }}'));
  assert.ok(verification.includes('checkVerificationBinary(process.argv[1])'));
  assert.ok(!verification.includes('xcodegen generate --spec guest-tabs.yml'));
  assert.ok(beta.includes('if: ${{ inputs.sdk27_beta }}'));
  assert.ok(beta.includes('xcodegen generate --spec guest-tabs.yml'));
  assert.ok(beta.includes('CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO'));
  assert.ok(beta.includes('phrabit-ios-guest-explanation-v1'));
  assert.ok(beta.includes('!binary.includes("X-Phrabit-Voice-Ticket")'));
  assert.match(device, /runs-on: xcode-27/);
  assert.match(device, /Xcode_27\.2\.app\/Contents\/Developer/);
  assert.match(device, /verificationUnsignedSpec\(\)/);
  assert.match(device, /CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO/);
  assert.match(device, /PhrabitCaptureControl\.appex[\s\S]*DTSDKName[\s\S]*iphoneos27\.2/);
  assert.match(device, /checkVerificationBinary\(process\.argv\[1\]\)/);
  assert.doesNotMatch(device, /secrets\.|environment:|upload-artifact|altool|exportArchive|guestOwnerVoiceUnsignedSpec/);
});

test('diagnostics disclose only fixed categories or Apple error codes', () => {
  assert.equal(classifyCommandFailure('User interaction is not allowed'), 'KEYCHAIN_ACCESS');
  assert.equal(classifyCommandFailure('unable to build chain to self-signed root'), 'CERTIFICATE_TRUST_CHAIN');
  assert.equal(classifyCommandFailure('upload rejected ITMS-90161'), 'ITMS-90161');
  assert.equal(classifyCommandFailure('synthetic private command details'), 'PRIVATE_DIAGNOSTICS_SUPPRESSED');
});

test('queries each explicit target rather than assuming scheme includes dependencies', () => {
  for (const target of ['PhrabitCapture', 'PhrabitCaptureControl']) {
    const argumentsList = targetSettingsArguments(target);
    assert.equal(argumentsList[argumentsList.indexOf('-target') + 1], target);
    assert.ok(argumentsList.includes('-showBuildSettings'));
    assert.ok(!argumentsList.includes('-scheme'));
  }
  assert.throws(() => targetSettingsArguments('UnexpectedTarget'));
});

test('pins the approved Preview project using a complete SHA-256 digest', () => {
  assert.match(approvedPreviewProjectDigest, /^[a-f0-9]{64}$/);
});

test('preview auth remains off by default and rejects incomplete or unrelated configuration', () => {
  assert.equal(previewAuthSettings({}), undefined);
  assert.equal(previewAuthSettings({ IOS_PREVIEW_AUTH_ONLY: 'false' }), undefined);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_AUTH_ONLY: 'yes' }), /Invalid preview mode/);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_AUTH_ONLY: 'true' }), /Approved isolated Preview project only/);
  assert.throws(() => previewAuthSettings({
    IOS_PREVIEW_AUTH_ONLY: 'true',
    IOS_PREVIEW_PROJECT_REF: 'abcdefghijklmnopqrst',
    IOS_PREVIEW_PUBLISHABLE_KEY: 'sb_publishable_synthetic_example_key'
  }), /Approved isolated Preview project only/);
});

test('capture check is opt-in and cannot be signed outside Preview auth-only mode', () => {
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_CAPTURE_CHECK: 'true' }), /requires Preview auth-only mode/);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_AUTH_ONLY: 'false', IOS_PREVIEW_CAPTURE_CHECK: 'true' }), /requires Preview auth-only mode/);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_CAPTURE_CHECK: 'yes' }), /Invalid capture check mode/);
});

test('local mock recording requires both Preview flags', () => {
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_MOCK_RECORDING: 'yes' }), /Invalid mock recording mode/);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_AUTH_ONLY: 'true', IOS_PREVIEW_MOCK_RECORDING: 'true' }), /requires Preview capture check/);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_CAPTURE_CHECK: 'true', IOS_PREVIEW_MOCK_RECORDING: 'true' }), /requires Preview auth-only mode/);
  const settings = { ProjectRef: 'abcdefghijklmnopqrst', PublishableKey: 'sb_publishable_synthetic_example_key', ConnectionCheck: 'capture-edge-v1', LocalMockRecording: 'true' };
  const targets = distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', settings).targets;
  assert.deepEqual(targets.PhrabitCapture.info.properties.PhrabitPreviewAuthOnly, settings);
  assert.match(targets.PhrabitCapture.info.properties.NSMicrophoneUsageDescription, /音声は送信せず/);
  assert.equal(targets.PhrabitCaptureControl.info.properties.PhrabitPreviewAuthOnly, undefined);
});

test('new-path diagnostics requires auth and excludes all other recording and check modes', () => {
  const audioDiagnostics = { IOS_PREVIEW_AUDIO_ACCESS_ONLY: 'true' };
  assert.throws(() => previewAuthSettings(audioDiagnostics), /requires Preview auth-only mode/);
  assert.throws(() => previewAuthSettings({ IOS_PREVIEW_AUDIO_ACCESS_ONLY: 'yes' }), /Invalid audio diagnostics mode/);
  for (const flag of ['IOS_PREVIEW_CAPTURE_CHECK', 'IOS_PREVIEW_MOCK_RECORDING']) {
    assert.throws(() => previewAuthSettings({ ...audioDiagnostics, IOS_PREVIEW_AUTH_ONLY: 'true', [flag]: 'true' }), /cannot include legacy diagnostics or recording/);
  }
});

test('new-path diagnostics produces the no-recording marker in both targets while keeping auth app-only', () => {
  const settings = { ProjectRef: 'abcdefghijklmnopqrst', PublishableKey: 'sb_publishable_synthetic_example_key', ConnectionCheck: 'capture-audio-diagnostics-v1' };
  const build = distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', settings).targets;
  assert.equal(build.PhrabitCapture.info.properties.PhrabitDiagnosticsOnly, true);
  assert.equal(build.PhrabitCaptureControl.info.properties.PhrabitDiagnosticsOnly, true);
  assert.equal(build.PhrabitCaptureControl.info.properties.PhrabitPreviewAuthOnly, undefined);
  assert.equal(build.PhrabitCapture.info.properties.NSMicrophoneUsageDescription, 'この接続検証版はマイクを使用しません。');
  assert.deepEqual(build.PhrabitCapture.info.properties.PhrabitPreviewAuthOnly, settings);
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', { ...settings, LocalMockRecording: 'true' }), /cannot include recording/);
  assert.equal(distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1').targets.PhrabitCaptureControl.info.properties.PhrabitDiagnosticsOnly, undefined);
});

test('only the application gets auth configuration and a no-microphone description', () => {
  const settings = { ProjectRef: 'abcdefghijklmnopqrst', PublishableKey: 'sb_publishable_synthetic_example_key' };
  const spec = distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', settings);
  assert.deepEqual(spec.targets.PhrabitCapture.info.properties.PhrabitPreviewAuthOnly, settings);
  assert.match(spec.targets.PhrabitCapture.info.properties.NSMicrophoneUsageDescription, /使用しません/);
  assert.equal(spec.targets.PhrabitCaptureControl.info.properties.PhrabitPreviewAuthOnly, undefined);
  assert.equal(distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1').targets.PhrabitCapture.info.properties.PhrabitPreviewAuthOnly, undefined);
  const captureSettings = { ...settings, ConnectionCheck: 'capture-edge-v1' };
  const captureSpec = distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', captureSettings);
  assert.deepEqual(captureSpec.targets.PhrabitCapture.info.properties.PhrabitPreviewAuthOnly, captureSettings);
  assert.equal(captureSpec.targets.PhrabitCaptureControl.info.properties.PhrabitPreviewAuthOnly, undefined);
});

test('auth-only manifest declares linked account fields, not tracking or audio', () => {
  const categories = previewAuthPrivacyCategories();
  assert.deepEqual(categories.map(value => value.NSPrivacyCollectedDataType),
    ['NSPrivacyCollectedDataTypeName', 'NSPrivacyCollectedDataTypeEmailAddress', 'NSPrivacyCollectedDataTypeUserID']);
  assert.ok(categories.every(value => value.NSPrivacyCollectedDataTypeLinked && !value.NSPrivacyCollectedDataTypeTracking &&
    value.NSPrivacyCollectedDataTypePurposes.join() === 'NSPrivacyCollectedDataTypePurposeAppFunctionality'));
});

test('audio pilot archive is opt-in, requires isolated Preview auth and excludes older modes', () => {
  const flag = archivePilot;
  assert.throws(() => previewAuthSettings(flag), /requires Preview auth-only mode/);
  assert.throws(() => previewAuthSettings({ IOS_AUDIO_PILOT_ACTION: 'yes' }), /Invalid audio pilot action/);
  for (const other of ['IOS_PREVIEW_CAPTURE_CHECK', 'IOS_PREVIEW_MOCK_RECORDING', 'IOS_PREVIEW_AUDIO_ACCESS_ONLY']) {
    assert.throws(() => previewAuthSettings({ ...flag, IOS_PREVIEW_AUTH_ONLY: 'true', [other]: 'true' }), /excludes other capture modes/);
  }
  assert.throws(() => previewAuthSettings({ ...flag, IOS_PREVIEW_AUTH_ONLY: 'true', IOS_PREVIEW_PROJECT_REF: 'abcdefghijklmnopqrst' }), /Approved isolated Preview project only/);
});

test('signed audio pilot uses an app-target Release flag and describes when voice is shared', () => {
  const settings = { ProjectRef: 'abcdefghijklmnopqrst', PublishableKey: 'sb_publishable_synthetic_example_key', ConnectionCheck: 'capture-audio-pilot-v1' };
  const template = distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', settings, 'none', 'legacy');
  const app = template.targets.PhrabitCapture;
  const control = template.targets.PhrabitCaptureControl;
  assert.deepEqual(app.info.properties.PhrabitPreviewAuthOnly, settings);
  assert.match(app.info.properties.NSMicrophoneUsageDescription, /停止して翻訳.*録音をOpenAI.*認識した文章をGoogle Gemini/);
  assert.deepEqual(app.settings.configs, { Release: { SWIFT_ACTIVE_COMPILATION_CONDITIONS: '$(inherited) PHRABIT_LOCAL_LIVE_AUDIO' } });
  assert.equal(template.settings.configs, undefined);
  assert.equal(control.settings.configs, undefined);
  assert.equal(control.info.properties.PhrabitPreviewAuthOnly, undefined);
  assert.equal(app.info.properties.PhrabitPreviewTranslationHome, undefined);
  assert.equal(app.info.properties.ITSAppUsesNonExemptEncryption, undefined);
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '1.1', { ...settings, LocalMockRecording: 'true' }, 'none', 'legacy'), /excludes local mock/);
});

test('signed translation home pilot adds flags and marker only to the app and rejects other build types', () => {
  const settings = { ProjectRef: 'abcdefghijklmnopqrst', PublishableKey: 'sb_publishable_synthetic_example_key', ConnectionCheck: 'capture-audio-pilot-v1' };
  const template = distributionSpec('TESTTEAM01', appUuid, controlUuid, '16.1', settings, 'none', 'translation-home');
  const { PhrabitCapture: app, PhrabitCaptureControl: control } = template.targets;
  assert.equal(app.settings.configs.Release.SWIFT_ACTIVE_COMPILATION_CONDITIONS, '$(inherited) PHRABIT_LOCAL_LIVE_AUDIO PHRABIT_PREVIEW_TRANSLATION_HOME');
  assert.deepEqual(app.info.properties.PhrabitPreviewAuthOnly, settings);
  assert.equal(app.info.properties.PhrabitPreviewTranslationHome, true);
  assert.equal(app.info.properties.PhrabitOfflineTranslationHome, undefined);
  assert.equal(control.settings.configs, undefined);
  assert.equal(control.info.properties.PhrabitPreviewTranslationHome, undefined);
  assert.equal(control.info.properties.PhrabitPreviewAuthOnly, undefined);
  assert.equal(app.info.properties.ITSAppUsesNonExemptEncryption, undefined);
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '16.1', settings), /exactly one audio pilot variant/);
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '16.1', undefined, 'none', 'translation-home'), /exactly one audio pilot variant/);
  assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '16.1', settings, 'translation-home', 'translation-home'), /cannot embed a Preview configuration/);
});

test('audio pilot draft includes retained text and usage metadata for functionality, without tracking', () => {
  const settings = { ConnectionCheck: 'capture-audio-pilot-v1' };
  const categories = previewAuthPrivacyCategories(settings);
  assert.deepEqual(categories.slice(0, 3), previewAuthPrivacyCategories());
  assert.deepEqual(categories.slice(3).map(value => value.NSPrivacyCollectedDataType),
    ['NSPrivacyCollectedDataTypeOtherUserContent', 'NSPrivacyCollectedDataTypeProductInteraction']);
  assert.ok(categories.every(value => value.NSPrivacyCollectedDataTypeLinked && !value.NSPrivacyCollectedDataTypeTracking &&
    value.NSPrivacyCollectedDataTypePurposes.join() === 'NSPrivacyCollectedDataTypePurposeAppFunctionality'));
});

test('the runner skips Apple upload and script denies it before reading credentials', () => {
  const workflow = readFileSync(new URL('../.github/workflows/ios-testflight.yml', import.meta.url), 'utf8');
  assert.match(workflow, /name: Upload to App Store Connect for internal testing\s+if: \$\{\{ inputs\.audio_pilot_action == 'none' && inputs\.audio_pilot_variant == 'none' && inputs\.offline_internal_variant == 'none' \}\}/);
  assert.match(workflow, /name: Submit audio pilot build to Apple for internal testing only\s+if: \$\{\{ inputs\.audio_pilot_action == 'internal-upload' && inputs\.confirm_audio_pilot_no_auto_distribution && inputs\.offline_internal_variant == 'none' \}\}/);
  assert.doesNotMatch(workflow, /upload-artifact|actions\/cache/);
  for (const unapproved of ['archive', 'internal-upload', undefined, false]) {
    assert.throws(() => assertTestFlightUploadAllowed({ audioPilotMode: unapproved, audioPilotVariant: 'none' }, 'none'), /Ordinary upload cannot submit/);
  }
  assert.doesNotThrow(() => assertTestFlightUploadAllowed({ audioPilotMode: null, audioPilotVariant: 'none' }, 'none'));
});

test('direct upload command rejects a pilot even without access to its package or Apple credentials', () => {
  const runner = mkdtempSync(path.join(tmpdir(), 'phrabit-pilot-upload-test-'));
  const privateDirectory = path.join(runner, 'phrabit-testflight');
  const statePath = path.join(privateDirectory, 'state.json');
  try {
    mkdirSync(privateDirectory);
    const script = fileURLToPath(new URL('./ios-testflight.mjs', import.meta.url));
    const inspected = { audioPilotMode: 'internal-upload', audioPilotVariant: 'translation-home', previewAuthOnly: true, audioPilotInspectionPassed: 'translation-home' };
    for (const [stage, env, state, message] of [
      ['upload', {}, inspected, /Ordinary upload cannot submit/],
      ['upload-audio-pilot', readyPilotUpload, { ...inspected, audioPilotMode: 'archive' }, /Explicit internal audio pilot upload mode required/],
      ['upload-audio-pilot', { ...readyPilotUpload, IOS_AUDIO_PILOT_VARIANT: 'legacy' }, inspected, /exact variant selected for signing/],
      ['upload-audio-pilot', archivePilot, inspected, /Explicit internal audio pilot upload action required/],
      ['upload-audio-pilot', { ...readyPilotUpload, IOS_AUDIO_PILOT_NO_AUTO_DISTRIBUTION: 'false' }, inspected, /automatic distribution check/]
    ]) {
      writeFileSync(statePath, JSON.stringify(state));
      const result = spawnSync(process.execPath, [script, stage], {
        env: { ...approved, ...env, RUNNER_TEMP: runner }, encoding: 'utf8', timeout: 5_000,
      });
      assert.equal(result.status, 1);
      assert.match(result.stderr, message);
    }
  } finally {
    unlinkSync(statePath);
    rmdirSync(privateDirectory);
    rmdirSync(runner);
  }
});

test('offline variants are opt-in and reject online modes and settings', () => {
  assert.equal(offlineInternalVariant({}), 'none');
  for (const invalid of ['yes', '', 'translation-home,startup-timing']) {
    assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: invalid }), /Invalid offline internal variant/);
  }
  for (const variant of ['startup-timing', 'translation-home', 'guest-home', 'guest-connection', 'guest-device-probe', 'guest-device-in-app', 'guest-audio-probe']) {
    const selected = { IOS_OFFLINE_INTERNAL_VARIANT: variant, IOS_GUEST_NO_AUTO_DISTRIBUTION: String(variant.startsWith('guest-')) };
    assert.equal(offlineInternalVariant(selected), variant);
    for (const conflict of ['IOS_PREVIEW_AUTH_ONLY', 'IOS_PREVIEW_CAPTURE_CHECK', 'IOS_PREVIEW_MOCK_RECORDING', 'IOS_PREVIEW_AUDIO_ACCESS_ONLY']) {
      assert.throws(() => offlineInternalVariant({ ...selected, [conflict]: 'true' }), /exclude Preview modes/);
    }
    assert.throws(() => offlineInternalVariant({ ...selected, ...archivePilot }), /exclude an audio pilot/);
    assert.throws(() => offlineInternalVariant({ ...selected, ...readyPilotUpload }), /exclude an audio pilot/);
    for (const setting of ['IOS_PREVIEW_PROJECT_REF', 'IOS_PREVIEW_PUBLISHABLE_KEY']) {
      assert.throws(() => offlineInternalVariant({ ...selected, [setting]: 'synthetic' }), /must not receive Preview settings/);
    }
  }
});

test('guest upload requires its own confirmation and uses the same Release settings as the unsigned build', () => {
  assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: 'guest-home' }), /own automatic distribution check/);
  assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: 'translation-home', IOS_GUEST_NO_AUTO_DISTRIBUTION: 'true' }), /own automatic distribution check/);
  const unsigned = guestUnsignedSpec();
  const signed = distributionSpec('TESTTEAM01', appUuid, controlUuid, '17.1', undefined, 'guest-home');
  assert.equal(Object.hasOwn(unsigned, 'settings'), false);
  for (const [name, target] of Object.entries(unsigned.targets)) {
    assert.deepEqual(target.settings, { configs: signed.targets[name].settings.configs });
    assert.deepEqual(target.info, signed.targets[name].info);
  }
  assert.deepEqual(signed.targets.PhrabitCapture.info.properties['CFBundleURLTypes:REPLACE'], []);
  assert.equal(distributionSpec('TESTTEAM01', appUuid, controlUuid, '17.1').targets.PhrabitCapture.info.properties['CFBundleURLTypes:REPLACE'], undefined);
});

test('each offline variant signs both targets without the other variant or a compliance answer', () => {
  const guestMarker = 'PhrabitOfflineGuestTestFlight';
  const variants = [
    ['startup-timing', 'PHRABIT_OFFLINE_STARTUP_TIMING', 'PhrabitOfflineStartupTiming'],
    ['translation-home', 'PHRABIT_OFFLINE_TRANSLATION_HOME', 'PhrabitOfflineTranslationHome'],
    ['guest-home', 'PHRABIT_OFFLINE_GUEST_TESTFLIGHT', guestMarker]
  ];
  for (const [variant, flag, marker] of variants) {
    const build = distributionSpec('TESTTEAM01', appUuid, controlUuid, '14.1', undefined, variant);
    for (const target of Object.values(build.targets)) {
      assert.equal(target.settings.configs.Release.SWIFT_ACTIVE_COMPILATION_CONDITIONS, `$(inherited) ${flag}`);
      assert.equal(target.info.properties[marker], true);
      for (const property of ['PhrabitOfflineTranslationHome', 'PhrabitOfflineStartupTiming', guestMarker, 'PhrabitPreviewAuthOnly', 'PhrabitDiagnosticsOnly', 'ITSAppUsesNonExemptEncryption', 'ITSEncryptionExportComplianceCode'].filter(property => property !== marker)) {
        assert.equal(Object.hasOwn(target.info.properties, property), false);
      }
    }
    assert.match(build.targets.PhrabitCapture.info.properties.NSMicrophoneUsageDescription, /音声は端末外へ送信せず/);
    assert.throws(() => distributionSpec('TESTTEAM01', appUuid, controlUuid, '14.1', {}, variant), /cannot embed a Preview configuration/);
  }
  const usual = distributionSpec('TESTTEAM01', appUuid, controlUuid, '14.1');
  assert.equal(usual.targets.PhrabitCapture.info.properties.PhrabitOfflineStartupTiming, undefined);
  assert.equal(usual.targets.PhrabitCapture.info.properties.PhrabitOfflineTranslationHome, undefined);
  assert.equal(usual.targets.PhrabitCapture.info.properties[guestMarker], undefined);
  assert.equal(usual.targets.PhrabitCaptureControl.settings.configs, undefined);
});

test('offline submissions require the inspected exact variant and are isolated from normal and pilot upload', () => {
  for (const [variant, otherVariant] of [['startup-timing', 'translation-home'], ['translation-home', 'guest-home'], ['guest-home', 'startup-timing']]) {
    const valid = { audioPilotMode: null, audioPilotVariant: 'none', offlineInternalVariant: variant, previewAuthOnly: false, offlineInspectionPassed: true };
    assert.doesNotThrow(() => assertTestFlightUploadAllowed(valid, 'none', variant));
    assert.throws(() => assertTestFlightUploadAllowed(valid, 'none'), /separate internal upload stage/);
    assert.throws(() => assertTestFlightUploadAllowed(valid, 'legacy'), /separate internal upload stage/);
    assert.throws(() => assertTestFlightUploadAllowed(valid, 'translation-home', variant), /modes are exclusive/);
    assert.throws(() => assertTestFlightUploadAllowed(valid, 'none', otherVariant), /exact variant match/);
    for (const override of [{ offlineInspectionPassed: false }, { offlineInternalVariant: 'none' }, { previewAuthOnly: true }, { audioPilotMode: 'internal-upload' }]) {
      assert.throws(() => assertTestFlightUploadAllowed({ ...valid, ...override }, 'none', variant), /completed offline binary check/);
    }
  }
  const workflow = readFileSync(new URL('../.github/workflows/ios-testflight.yml', import.meta.url), 'utf8');
  assert.match(workflow, /offline_internal_variant:\s+description:[^\r\n]+\s+type: choice\s+required: false\s+default: 'none'\s+options:\s+- 'none'\s+- startup-timing\s+- translation-home\s+- guest-home/);
  assert.match(workflow, /confirm_guest_no_auto_distribution:\s+description:[^\r\n]+\s+type: boolean\s+required: false\s+default: false/);
  assert.match(workflow, /github\.ref == 'refs\/heads\/main' && inputs\.confirm_internal_only && inputs\.confirm_guest_no_auto_distribution == contains\(fromJSON\('\["guest-home","guest-connection","guest-device-probe","guest-device-in-app","guest-audio-probe","guest-first-enrollment","guest-owner-voice","guest-beta"\]'\), inputs\.offline_internal_variant\)/);
  assert.match(workflow, /name: Submit the inspected offline build for internal testing only\s+if: \$\{\{ inputs\.offline_internal_variant == 'startup-timing' \|\| inputs\.offline_internal_variant == 'translation-home' \|\| \(contains\(fromJSON\('\["guest-home","guest-connection","guest-device-probe","guest-device-in-app","guest-audio-probe","guest-first-enrollment","guest-owner-voice"\]'\), inputs\.offline_internal_variant\) && inputs\.confirm_guest_no_auto_distribution\) \|\| \(inputs\.offline_internal_variant == 'guest-beta' && inputs\.confirm_guest_no_auto_distribution && inputs\.confirm_beta_upload\) \}\}\s+env:\s+IOS_OFFLINE_INTERNAL_VARIANT:[^\r\n]+\s+IOS_GUEST_NO_AUTO_DISTRIBUTION:[^\r\n]+[\s\S]*?run: node scripts\/ios-testflight\.mjs upload-offline/);
  for (const setting of ['IOS_PREVIEW_PROJECT_REF', 'IOS_PREVIEW_PUBLISHABLE_KEY']) {
    assert.ok(workflow.includes(`${setting}: \${{ inputs.offline_internal_variant == 'none' && secrets.${setting} || '' }}`));
  }
});

test('signed connection uses only the standalone Release app and its existing profile', () => {
  const spec = guestConnectionDistributionSpec('TESTTEAM01', appUuid, '18.1');
  assert.deepEqual(spec.include, ['guest-connection.yml']);
  assert.deepEqual(Object.keys(spec.targets), ['PhrabitGuestConnection']);
  const target = spec.targets.PhrabitGuestConnection;
  assert.deepEqual(Object.keys(target.settings.configs), ['Release']);
  assert.equal(target.settings.configs.Release.PROVISIONING_PROFILE_SPECIFIER, appUuid);
  assert.equal(target.settings.configs.Release.CODE_SIGNING_ALLOWED, 'YES');
  assert.equal(target.settings.configs.Release.CODE_SIGN_IDENTITY, 'Apple Distribution');
  assert.equal(target.info.properties.PhrabitGuestConnectionOnly, true);
  assert.equal(targetSettingsArguments('PhrabitGuestConnection')[1], 'PhrabitGuestConnection.xcodeproj');
  assert.throws(() => guestConnectionDistributionSpec('invalid', appUuid, '18.1'));
  const workflow = readFileSync(new URL('../.github/workflows/ios-testflight.yml', import.meta.url), 'utf8');
  assert.match(workflow, /- guest-home\s+- guest-connection/);
  assert.match(workflow, /IOS_CONTROL_PROFILE_BASE64: \$\{\{ !contains\(fromJSON\('\["guest-connection","guest-device-probe","guest-device-in-app","guest-audio-probe","guest-first-enrollment"\]'\), inputs\.offline_internal_variant\) && secrets\.IOS_CONTROL_PROFILE_BASE64 \|\| '' \}\}/);
});

test('connection inspection rejects recording, direct network code and export answers', () => {
  const info = {
    CFBundleIdentifier: 'com.phrabit.app', CFBundleVersion: '18.1', CFBundleShortVersionString: '0.1.0',
    CFBundleExecutable: 'PhrabitGuestConnection', PhrabitGuestConnectionOnly: true
  };
  const executable = 'phrabit-ios-guest-preview-/api/ios/guest/status';
  const inspect = (properties, content) => assertGuestConnectionBundle(properties, Buffer.from(content), '18.1');
  assert.doesNotThrow(() => inspect(info, executable));
  for (const key of ['NSMicrophoneUsageDescription', 'ITSAppUsesNonExemptEncryption', 'CFBundleURLTypes', 'PhrabitOfflineGuestTestFlight']) {
    assert.throws(() => inspect({ ...info, [key]: false }, executable), /Unexpected connection bundle key/);
  }
  assert.throws(() => inspect(info, 'https://phrabit.com/api/ios/guest/status'), /Missing isolated Preview status URL rule/);
  for (const marker of ['AVAudioRecorder', 'URLSession', 'x-phrabit-preview-pass']) {
    assert.throws(() => inspect(info, executable + marker), /Unexpected connection executable marker/);
  }
});

test('connection upload cannot use the older guest home inspection or bypass the no-auto-distribution gate', () => {
  const profile = { audioPilotMode: null, audioPilotVariant: 'none', offlineInternalVariant: 'guest-connection', previewAuthOnly: false, offlineInspectionPassed: true };
  assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: 'guest-connection' }), /own automatic distribution check/);
  assert.throws(() => assertTestFlightUploadAllowed(profile, 'none', 'guest-connection'), /standalone signed app inspection/);
  const ready = { ...profile, connectionInspectionPassed: true };
  assert.doesNotThrow(() => assertTestFlightUploadAllowed(ready, 'none', 'guest-connection'));
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'none', 'guest-home'), /exact variant match/);
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'none'), /separate internal upload stage/);
});

test('recording probe signs only the local app and requires its own internal upload inspection', () => {
  const variant = 'guest-audio-probe';
  const targetName = 'PhrabitGuestAudioProbe';
  const signed = guestAudioProbeDistributionSpec('TESTTEAM01', appUuid, '27.1');
  const unsigned = guestAudioProbeUnsignedReleaseSpec();
  const target = signed.targets[targetName];
  const checks = unsigned.targets[targetName];
  assert.deepEqual(signed.include, ['guest-audio-probe.yml']);
  assert.deepEqual(Object.keys(signed.targets), [targetName]);
  assert.deepEqual(Object.keys(target.settings.configs), ['Release']);
  assert.equal(target.settings.configs.Release.PRODUCT_BUNDLE_IDENTIFIER, 'com.phrabit.app');
  assert.equal(target.settings.configs.Release.PROVISIONING_PROFILE_SPECIFIER, appUuid);
  assert.equal(target.entitlements, undefined);
  assert.equal(target.info.properties.PhrabitGuestAudioProbeOnly, true);
  assert.deepEqual(checks.info, target.info);
  assert.equal(checks.settings.configs.Release.CODE_SIGNING_ALLOWED, 'NO');
  assert.equal(checks.settings.configs.Release.PRODUCT_BUNDLE_IDENTIFIER, 'com.phrabit.app');
  assert.doesNotMatch(JSON.stringify(unsigned), /CODE_SIGN_IDENTITY|PROVISIONING_PROFILE|DEVELOPMENT_TEAM/);

  const state = { audioPilotMode: null, audioPilotVariant: 'none', offlineInternalVariant: variant,
    previewAuthOnly: false, offlineInspectionPassed: true, deviceInAppInspectionPassed: true };
  assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: variant }), /own automatic distribution check/);
  assert.throws(() => assertTestFlightUploadAllowed(state, 'none', variant), /standalone signed app inspection/);
  const ready = { ...state, audioProbeInspectionPassed: true };
  assert.doesNotThrow(() => assertTestFlightUploadAllowed(ready, 'none', variant));
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'none'), /separate internal upload stage/);
  assert.throws(() => assertTestFlightUploadAllowed(ready, 'none', 'guest-device-in-app'), /exact variant match/);
});

test('recording probe allows the explicit microphone notice but rejects transmission, sharing and extra capabilities', () => {
  const spec = readFileSync(new URL('../native/ios/PhrabitCapture/guest-audio-probe.yml', import.meta.url), 'utf8');
  const info = { CFBundleIdentifier: 'com.phrabit.app', CFBundleVersion: '27.1', CFBundleShortVersionString: '0.1.0',
    CFBundleExecutable: 'PhrabitGuestAudioProbe', PhrabitGuestAudioProbeOnly: true,
    NSMicrophoneUsageDescription: spec.match(/^\s+NSMicrophoneUsageDescription: ([^\r\n]+)$/m)?.[1] };
  const markers = 'AVAudioRecorder AudioFileOpenURL';
  const inspect = (properties, content) => assertGuestAudioProbeBundle(properties, Buffer.from(content), '27.1');
  assert.doesNotThrow(() => inspect(info, markers));
  assert.throws(() => inspect({ ...info, NSMicrophoneUsageDescription: '' }, markers), /probe microphone notice/);
  assert.throws(() => inspect(info, 'AVAudioRecorder'), /Missing local measurement implementation/);
  for (const key of ['ITSAppUsesNonExemptEncryption', 'CFBundleURLTypes', 'UIBackgroundModes', 'NSCameraUsageDescription']) {
    assert.throws(() => inspect({ ...info, [key]: false }, markers), /Unexpected connection bundle key/);
  }
  for (const forbidden of ['URLSession', 'WKWebView', 'NWConnection', '/api/ios/', 'UIActivityViewController', 'UIPasteboard', 'NSUserDefaults', 'DCAppAttestService', 'SecItemUpdate']) {
    assert.throws(() => inspect(info, `${markers} ${forbidden}`), /Unexpected.*executable marker/);
  }

  const identity = 'TESTTEAM01.com.phrabit.app';
  const checkEntitlements = (changes) => assertGuestAudioProbeEntitlements({ 'application-identifier': identity,
    'com.apple.developer.team-identifier': 'TESTTEAM01', 'keychain-access-groups': [identity], ...changes }, 'TESTTEAM01');
  assert.doesNotThrow(() => checkEntitlements({}));
  assert.throws(() => checkEntitlements({ 'application-identifier': 'other-app' }), /existing iPhone app identity/);
  assert.throws(() => checkEntitlements({ 'get-task-allow': true }), /permit debugging/);
  assert.throws(() => checkEntitlements({ 'keychain-access-groups': [identity, 'other-app'] }), /default Keychain group/);
  for (const forbidden of ['com.apple.developer.devicecheck.appattest-environment', 'com.apple.security.application-groups', 'com.apple.developer.associated-domains', 'aps-environment']) {
    assert.throws(() => checkEntitlements({ [forbidden]: true }), /Unexpected recording probe entitlement/);
  }
});

test('device proof uses an isolated signed target and requires the matching inspected variant', () => {
  const spec = guestDeviceProbeDistributionSpec('TESTTEAM01', appUuid, '19.1');
  assert.deepEqual(spec.include, ['guest-device-probe.yml']);
  assert.deepEqual(Object.keys(spec.targets), ['PhrabitGuestDeviceProbe']);
  const target = spec.targets.PhrabitGuestDeviceProbe;
  assert.equal(target.settings.configs.Release.PROVISIONING_PROFILE_SPECIFIER, appUuid);
  assert.equal(target.settings.configs.Release.CODE_SIGN_IDENTITY, 'Apple Distribution');
  assert.equal(target.info.properties.PhrabitGuestDeviceProofOnly, true);
  assert.equal(targetSettingsArguments('PhrabitGuestDeviceProbe')[1], 'PhrabitGuestDeviceProbe.xcodeproj');
  const state = { audioPilotMode: null, audioPilotVariant: 'none', offlineInternalVariant: 'guest-device-probe',
    previewAuthOnly: false, offlineInspectionPassed: true, connectionInspectionPassed: true };
  assert.throws(() => offlineInternalVariant({ IOS_OFFLINE_INTERNAL_VARIANT: 'guest-device-probe' }), /own automatic distribution check/);
  assert.throws(() => assertTestFlightUploadAllowed(state, 'none', 'guest-device-probe'), /standalone signed app inspection/);
  assert.throws(() => assertTestFlightUploadAllowed(state, 'none', 'guest-connection'), /exact variant match/);
  assert.doesNotThrow(() => assertTestFlightUploadAllowed({ ...state, deviceProbeInspectionPassed: true }, 'none', 'guest-device-probe'));
});

test('signed proof-only bundle requires App Attest production and excludes capture and compliance answers', () => {
  const script = readFileSync(new URL('./ios-testflight.mjs', import.meta.url), 'utf8');
  assert.match(script, /run\('codesign', \['-d', '--xml', '--entitlements', signedEntitlements, appPath\]/);
  const info = { CFBundleIdentifier: 'com.phrabit.app', CFBundleVersion: '19.1', CFBundleShortVersionString: '0.1.0',
    CFBundleExecutable: 'PhrabitGuestDeviceProbe', PhrabitGuestDeviceProofOnly: true };
  const markers = 'phrabit-ios-guest-preview-/api/ios/guest/device-test,/api/ios/guest/device-check,DCAppAttestService';
  const attestation = 'com.apple.developer.devicecheck.appattest-environment';
  const entitlements = { [attestation]: 'production', 'application-identifier': 'TESTTEAM01.com.phrabit.app' };
  const inspect = (properties, content, signing = entitlements) => assertGuestDeviceProbeBundle(properties, Buffer.from(content), signing, 'TESTTEAM01', '19.1');
  assert.doesNotThrow(() => inspect(info, markers));
  assert.throws(() => inspect(info, markers, { ...entitlements, [attestation]: 'development' }), /Missing signed App Attest/);
  assert.throws(() => inspect(info, markers, { ...entitlements, 'get-task-allow': true }), /must not permit debugging/);
  assert.throws(() => inspect({ ...info, ITSAppUsesNonExemptEncryption: false }, markers), /Unexpected connection bundle key/);
  assert.throws(() => inspect(info, markers + '/api/ios/guest/capture'), /Unexpected capture route/);
  assert.throws(() => inspect(info, markers + 'AVAudioRecorder'), /Unexpected connection executable marker/);
});

test('the protected in-app proof overlay signs only Release with the existing app identity', () => {
  const spec = guestDeviceInAppDistributionSpec('TESTTEAM01', appUuid, '23.1');
  assert.deepEqual(spec.include, ['guest-device-in-app.yml']);
  assert.deepEqual(Object.keys(spec.targets), ['PhrabitGuestDeviceInApp']);
  const target = spec.targets.PhrabitGuestDeviceInApp;
  assert.deepEqual(Object.keys(target.settings.configs), ['Release']);
  assert.deepEqual(target.entitlements.properties, { 'com.apple.developer.devicecheck.appattest-environment': 'production' });
  assert.equal(target.settings.configs.Release.PRODUCT_BUNDLE_IDENTIFIER, 'com.phrabit.app');
  assert.equal(target.settings.configs.Release.DEVELOPMENT_TEAM, 'TESTTEAM01');
  assert.equal(target.settings.configs.Release.PROVISIONING_PROFILE_SPECIFIER, appUuid);
  assert.equal(target.settings.configs.Release.ASSETCATALOG_COMPILER_APPICON_NAME, 'AppIcon');
  assert.equal(target.info.properties.PhrabitGuestDeviceInAppProofOnly, true);
  const unsigned = guestDeviceInAppUnsignedReleaseSpec();
  const unsignedTarget = unsigned.targets.PhrabitGuestDeviceInApp;
  assert.deepEqual(unsigned.include, spec.include);
  assert.deepEqual(unsignedTarget.info, target.info);
  assert.deepEqual(unsignedTarget.entitlements, target.entitlements);
  assert.deepEqual(unsignedTarget.sources, target.sources);
  const release = unsignedTarget.settings.configs.Release;
  assert.equal(release.PRODUCT_BUNDLE_IDENTIFIER, 'com.phrabit.app');
  assert.equal(release.CODE_SIGNING_ALLOWED, 'NO');
  assert.equal(release.CODE_SIGNING_REQUIRED, 'NO');
  assert.doesNotMatch(JSON.stringify(unsigned), /TESTTEAM01|PROVISIONING_PROFILE|CODE_SIGN_IDENTITY|DEVELOPMENT_TEAM/);
});

test('in-app proof upload requires its own inspection and does not accept the original device proof result', () => {
  const variant = 'guest-device-in-app';
  const selected = { IOS_OFFLINE_INTERNAL_VARIANT: variant, IOS_GUEST_NO_AUTO_DISTRIBUTION: 'true' };
  const state = { audioPilotMode: null, audioPilotVariant: 'none', offlineInternalVariant: variant,
    previewAuthOnly: false, offlineInspectionPassed: true, deviceProbeInspectionPassed: true };
  assert.equal(offlineInternalVariant(selected), variant);
  assert.throws(() => offlineInternalVariant({ ...selected, IOS_GUEST_NO_AUTO_DISTRIBUTION: 'false' }), /own automatic distribution check/);
  assert.throws(() => offlineInternalVariant({ ...selected, IOS_PREVIEW_AUTH_ONLY: 'true' }), /exclude Preview modes/);
  assert.throws(() => assertTestFlightUploadAllowed(state, 'none', variant), /standalone signed app inspection/);
  const inspected = { ...state, deviceInAppInspectionPassed: true };
  assert.doesNotThrow(() => assertTestFlightUploadAllowed(inspected, 'none', variant));
  assert.throws(() => assertTestFlightUploadAllowed(inspected, 'none', 'guest-device-probe'), /exact variant match/);
  assert.throws(() => assertTestFlightUploadAllowed(inspected, 'none'), /separate internal upload stage/);
});

test('distribution profile recognizes Apple’s production allow-list without accepting development-only profiles', () => {
  for (const approved of ['production', ['production'], ['development', 'production']]) {
    assert.doesNotThrow(() => assertDistributionProfileAppAttestProduction(approved));
  }
  for (const rejected of [undefined, 'development', [], ['development'], '*', ['production', '*'], { production: true }]) {
    assert.throws(() => assertDistributionProfileAppAttestProduction(rejected), /profile must allow App Attest production/);
  }
});

test('in-app device inspection rejects a new identity, shared Keychain, recorder and export answers', () => {
  const identity = 'TESTTEAM01.com.phrabit.app';
  const entitlements = { 'com.apple.developer.devicecheck.appattest-environment': 'production',
    'application-identifier': identity, 'com.apple.developer.team-identifier': 'TESTTEAM01' };
  const info = { CFBundleIdentifier: 'com.phrabit.app', CFBundleExecutable: 'PhrabitGuestDeviceInApp',
    CFBundleVersion: '23.1', CFBundleShortVersionString: '0.1.0', PhrabitGuestDeviceInAppProofOnly: true };
  const mediaSelector = 'requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:';
  const binary = 'phrabit-ios-guest-preview-/api/ios/guest/device-test,/api/ios/guest/device-check,DCAppAttestService,WKWebView,x-phrabit-preview-pass,' + mediaSelector;
  const inspect = (properties = info, contents = binary, signing = entitlements) =>
    assertGuestDeviceInAppBundle(properties, Buffer.from(contents), signing, 'TESTTEAM01', '23.1');
  assert.doesNotThrow(() => inspect());
  assert.doesNotThrow(() => inspect(info, binary, { ...entitlements, 'keychain-access-groups': [identity] }));
  for (const override of [
    { 'application-identifier': 'OTHERTEAM0.com.phrabit.app' },
    { 'com.apple.developer.team-identifier': 'OTHERTEAM0' },
    { 'keychain-access-groups': ['TESTTEAM01.*'] },
    { 'keychain-access-groups': [identity, 'TESTTEAM01.some-other-app'] },
    { 'com.apple.security.application-groups': ['group.com.phrabit'] },
    { 'get-task-allow': true },
    { 'com.apple.developer.devicecheck.appattest-environment': 'development' },
    { 'com.apple.developer.devicecheck.appattest-environment': ['production'] },
  ]) assert.throws(() => inspect(info, binary, { ...entitlements, ...override }));
  for (const key of ['NSMicrophoneUsageDescription', 'ITSAppUsesNonExemptEncryption', 'PhrabitGuestDeviceProofOnly', 'NSAppTransportSecurity']) {
    assert.throws(() => inspect({ ...info, [key]: false }), /Unexpected connection bundle key/);
  }
  for (const marker of ['AVAudioRecorder', '/api/ios/guest/capture', 'URLSession', 'x-vercel-protection-bypass']) {
    assert.throws(() => inspect(info, binary + marker));
  }
  assert.throws(() => inspect(info, binary.replace(mediaSelector, '')), /Missing protected in-app verification/);
});

test('direct offline upload rejects an omitted or mismatched variant before reading Apple credentials', () => {
  const runner = mkdtempSync(path.join(tmpdir(), 'phrabit-offline-upload-test-'));
  const privateDirectory = path.join(runner, 'phrabit-testflight');
  const statePath = path.join(privateDirectory, 'state.json');
  try {
    mkdirSync(privateDirectory);
    writeFileSync(statePath, JSON.stringify({
      audioPilotMode: null, audioPilotVariant: 'none', offlineInternalVariant: 'translation-home', previewAuthOnly: false, offlineInspectionPassed: true,
    }));
    const script = fileURLToPath(new URL('./ios-testflight.mjs', import.meta.url));
    for (const [settings, message] of [
      [{}, /Explicit offline variant required/],
      [{ IOS_OFFLINE_INTERNAL_VARIANT: 'startup-timing' }, /exact variant match/],
      [{ IOS_OFFLINE_INTERNAL_VARIANT: 'guest-home' }, /own automatic distribution check/],
    ]) {
      const result = spawnSync(process.execPath, [script, 'upload-offline'], {
        env: { ...approved, ...settings, RUNNER_TEMP: runner }, encoding: 'utf8', timeout: 5_000,
      });
      assert.equal(result.status, 1);
      assert.match(result.stderr, message);
    }
  } finally {
    unlinkSync(statePath);
    rmdirSync(privateDirectory);
    rmdirSync(runner);
  }
});

test('pilot upload is distinct from archive-only and requires an independent group check', () => {
  const groupCheck = { IOS_AUDIO_PILOT_NO_AUTO_DISTRIBUTION: 'true' };
  assert.equal(audioPilotMode({}), null);
  assert.equal(audioPilotMode(archivePilot), 'archive');
  assert.equal(audioPilotMode(readyPilotUpload), 'internal-upload');
  assert.throws(() => audioPilotMode({ ...readyPilotUpload, IOS_AUDIO_PILOT_NO_AUTO_DISTRIBUTION: 'false' }), /automatic distribution check/);
  assert.throws(() => audioPilotMode(groupCheck), /automatic distribution check/);
  assert.throws(() => audioPilotMode({ ...archivePilot, ...groupCheck }), /automatic distribution check/);
  assert.throws(() => audioPilotMode({ IOS_AUDIO_PILOT_ACTION: 'archive' }), /exactly one audio pilot variant/);
  assert.throws(() => audioPilotMode({ IOS_AUDIO_PILOT_VARIANT: 'translation-home' }), /exactly one audio pilot variant/);
  assert.throws(() => audioPilotMode({ ...archivePilot, IOS_AUDIO_PILOT_VARIANT: 'legacy,translation-home' }), /exactly one audio pilot variant/);
  assert.throws(() => previewAuthSettings(readyPilotUpload), /requires Preview auth-only mode/);
});

test('pilot submission requires a completed binary check on the exact pilot build mode', () => {
  for (const [variant, other] of [['legacy', 'translation-home'], ['translation-home', 'legacy']]) {
    const validated = { audioPilotMode: 'internal-upload', audioPilotVariant: variant, previewAuthOnly: true, audioPilotInspectionPassed: variant };
    assert.doesNotThrow(() => assertTestFlightUploadAllowed(validated, variant));
    assert.throws(() => assertTestFlightUploadAllowed(validated, other), /exact variant selected for signing/);
    assert.throws(() => assertTestFlightUploadAllowed({ ...validated, audioPilotMode: 'archive' }, variant), /Explicit internal/);
    assert.throws(() => assertTestFlightUploadAllowed({ ...validated, audioPilotInspectionPassed: other }, variant), /completed binary check/);
    assert.throws(() => assertTestFlightUploadAllowed({ ...validated, previewAuthOnly: false }, variant), /isolated Preview/);
  }
});

test('binary inspection accepts Apple platform links and identifies encryption evidence without asserting exemption', () => {
  const libraryList = (...names) => 'PhrabitCapture:\n' + names.map(name => `\t${name} (compatibility version 1.0.0, current version 1.0.0)`).join('\n');
  const crypto = '/System/Library/Frameworks/CryptoKit.framework/CryptoKit';
  const swift = '@rpath/libswift_Concurrency.dylib';
  assert.equal(inspectEncryptionEvidence(libraryList(crypto, swift, '/usr/lib/libSystem.B.dylib'), '                 (undefined) external _SecItemCopyMatching'), true);
  assert.equal(inspectEncryptionEvidence(libraryList(swift), ''), false);
  assert.throws(() => inspectEncryptionEvidence('Malformed output', ''), /Unable to identify linked libraries/);
  assert.throws(() => inspectEncryptionEvidence(libraryList(crypto, '@rpath/Unknown.framework/Unknown'), ''), /unreviewed embedded library/);
  for (const symbol of ['_CCryptoBoringSSL_EVP_PKEY_new', '                  (undefined) external _SSL_new', '00000001501 t _$s5CXKCPFunction']) {
    assert.throws(() => inspectEncryptionEvidence(libraryList(crypto), symbol), /Third-party cryptography indicators/);
  }
});

test('dependency evidence detects revision changes and rejects missing pins', () => {
  const pinned = { identity: 'synthetic-crypto', state: { revision: 'a'.repeat(40), version: '1.2.3' } };
  const serialize = (...pins) => JSON.stringify({ pins });
  assert.deepEqual(dependencyRevisions(serialize(pinned)), [['synthetic-crypto', 'a'.repeat(40), '1.2.3']]);
  assert.notDeepEqual(dependencyRevisions(serialize({ ...pinned, state: { ...pinned.state, revision: 'b'.repeat(40) } })),
    dependencyRevisions(serialize(pinned)));
  assert.throws(() => dependencyRevisions(serialize()), /Missing locked dependency revisions/);
});
