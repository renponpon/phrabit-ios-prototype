import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const prototypeRoot = path.join(root, "native/ios/PhrabitCapture");
const read = (relativePath) => readFileSync(path.join(prototypeRoot, relativePath), "utf8");

function listFiles(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    if (entry.name.startsWith(".") || entry.name === "build" || entry.name === "Generated") return [];
    const entryPath = path.join(directory, entry.name);
    return entry.isDirectory() ? listFiles(entryPath) : [entryPath];
  });
}

const checks = [
  ["iOS 18+ with application and embedded control targets", () => {
    const project = read("project.yml");
    assert.match(project, /iOS: "18\.0"/);
    assert.match(project, /type: application/);
    assert.match(project, /type: app-extension/);
    assert.match(project, /target: PhrabitCaptureControl\s+embed: true/);
    assert.match(project, /NSMicrophoneUsageDescription:/);
    assert.doesNotMatch(project, /UIBackgroundModes|NSSupportsLiveActivities|app-groups/);
  }],
  ["intent sources belong to both targets", () => {
    assert.equal((read("project.yml").match(/^      - Shared$/gm) ?? []).length, 2);
    assert.match(read("Shared/OpenRecorderIntent.swift"), /OpenIntent/);
    assert.match(read("Shared/OpenRecorderIntent.swift"), /requiresLocalDeviceAuthentication/);
    assert.match(read("Shared/OpenRecorderIntent.swift"), /CaptureLaunchRequest\.enqueue/);
    assert.match(read("App/PhrabitCaptureApp.swift"), /handlePendingLaunch/);
  }],
  ["registered application and control identifiers stay aligned", () => {
    const identifiers = [...read("project.yml").matchAll(/PRODUCT_BUNDLE_IDENTIFIER: ([^\s]+)/g)]
      .map((match) => match[1]);
    assert.deepEqual(identifiers, ["com.phrabit.app", "com.phrabit.app.control"]);
    assert.doesNotMatch(read("project.yml"), /com\.phrabit\.quickcapture\.prototype/);
  }],
  ["application supports rotation without a deprecated fullscreen requirement", () => {
    const project = read("project.yml");
    const orientations = [...project.matchAll(/^          - (UIInterfaceOrientation\w+)$/gm)]
      .map((match) => match[1]);
    assert.deepEqual(orientations, [
      "UIInterfaceOrientationPortrait",
      "UIInterfaceOrientationPortraitUpsideDown",
      "UIInterfaceOrientationLandscapeLeft",
      "UIInterfaceOrientationLandscapeRight"
    ]);
    assert.doesNotMatch(project, /UIRequiresFullScreen/);
  }],
  ["default application remains offline; dormant client has no embedded credentials or origin", () => {
    const swiftSources = listFiles(prototypeRoot)
      .filter((file) => file.endsWith(".swift") && path.basename(file) !== "Package.swift" && !file.includes(`${path.sep}Tests${path.sep}`))
      .filter((file) => !["GuestConnection", "GuestConnectionTests", "GuestAttest", "GuestDeviceProbe", "GuestDeviceInApp", "GuestEnrollmentProbe"].includes(path.relative(prototypeRoot, file).split(path.sep)[0]))
      .filter((file) => path.relative(prototypeRoot, file) !== path.join("App", "GuestOwnerVoiceClient.swift"))
      .map((file) => readFileSync(file, "utf8"))
      .join("\n");
    assert.doesNotMatch(swiftSources, /https?:\/\/|GEMINI_API_KEY|OPENAI_API_KEY|SUPABASE|import Speech|FoundationModels/);
    assert.match(read("App/CaptureViewModel.swift"), /processor \?\? MockCaptureProcessor\(\)/);
    assert.doesNotMatch(read("App/CaptureViewModel.swift") + read("App/PhrabitCaptureApp.swift"), /CaptureHTTPProcessor\(/);
    assert.match(read("App/CapturePreviewAuthView.swift"), /mode = \.offline\(CaptureViewModel\(\), \.mock\(\)\)/);
    assert.match(read("App/CaptureView.swift"), /模擬翻訳・音声は送信しません/);
    assert.match(read("App/CaptureView.swift"), /サンプル入力・録音内容ではありません/);
  }],
  ["guest device proof is isolated from all shipping targets and accepts only its three proof routes", () => {
    const signing = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.doesNotMatch(read("project.yml") + read("guest-connection.yml"), /GuestAttest|GuestDeviceProbe|DEVICE_CHECK/);
    assert.match(signing, /if: \$\{\{ contains\(fromJSON\('\["guest-device-probe","guest-device-in-app","guest-first-enrollment"\]'\), inputs\.offline_internal_variant\) \}\}\s+run: swift test --package-path native\/ios\/PhrabitCapture\/GuestAttest/);
    const source = "GuestAttest/Sources/PhrabitGuestAttest/";
    const api = read(source + "GuestCheckJSONAPI.swift");
    const transport = read(source + "GuestCheckPreviewTransport.swift");
    const sources = listFiles(path.join(prototypeRoot, source)).map(file => readFileSync(file, "utf8")).join("\n");
    assert.deepEqual([...api.matchAll(/case\s+\w+ = "([^"]+)"/g)].map(match => match[1]), [
      "/api/ios/guest/challenge", "/api/ios/guest/register", "/api/ios/guest/device-check",
    ]);
    assert.doesNotMatch(sources, /\/capture\b|AVAudio|Speech|SUPABASE|OPENAI|GEMINI|Bearer|bypass/i);
    assert.match(transport, /URLSessionConfiguration\.ephemeral/);
    assert.match(transport, /completionHandler\(nil\)/);
    assert.match(transport, /x-phrabit-preview-pass/);
    assert.match(transport, /renponpons-projects/);
  }],
  ["the standalone probe uses local pasteboard and leaves login in the protected browser", () => {
    const spec = read("guest-device-probe.yml");
    const view = read("GuestDeviceProbe/PhrabitGuestDeviceProbeApp.swift");
    const exchange = read("GuestDeviceProbe/GuestProbeBrowserExchange.swift");
    assert.match(spec, /CODE_SIGNING_ALLOWED: "NO"/);
    assert.match(spec, /com\.apple\.developer\.devicecheck\.appattest-environment: production/);
    assert.match(spec, /excludes:\s+- GuestCheckPreviewTransport.swift/);
    assert.doesNotMatch(spec, /app-extension|NSMicrophoneUsageDescription|NSCameraUsageDescription/);
    assert.match(view, /\/api\/ios\/guest\/device-test/);
    assert.match(view, /\.localOnly: true, \.expirationDate:/);
    assert.match(view, /PasteButton/);
    assert.doesNotMatch(view, /AppStorage|UserDefaults/);
    assert.match(exchange, /result.id == pending.id/);
    assert.match(view, /keyStore\.read\(\)\?\.phase == \.registered/);
    assert.doesNotMatch(view, /flow\.(?:prepare|prepareRegistrationRetry|enroll)\(/);
    assert.match(exchange, /case \.register:\s+throw/);
    assert.match(view, /\.task\(id: exchange\.step\)[\s\S]*?stopForTimeout\(step\)/);
    assert.match(exchange, /2\/2 · 準備中[\s\S]*?2\/2 · 操作待ち/);
    assert.doesNotMatch(view + exchange, /AVAudio|AudioRecorder|Speech\b|URLSession|Bearer|x-phrabit-preview-pass/);
  }],
  ["the recording format probe uses the same encoder and has isolated unsigned and internal-only builds", () => {
    const spec = read("guest-audio-probe.yml");
    const view = read("GuestAudioProbe/PhrabitGuestAudioProbeApp.swift");
    const metrics = read("GuestAudioProbe/GuestM4AMetrics.swift");
    const reader = read("GuestAudioProbe/GuestM4AFileReader.swift");
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-guest-audio-probe.yml"), "utf8");
    assert.doesNotMatch(read("project.yml") + read("guest-device-probe.yml") + read("guest-device-in-app.yml"), /GuestAudioProbe/);
    assert.match(spec, /PRODUCT_BUNDLE_IDENTIFIER: com\.phrabit\.app\.guestaudioprobe/);
    assert.match(spec, /CODE_SIGNING_ALLOWED: "NO"/);
    assert.doesNotMatch(spec, /dependencies:|entitlements:|app-extension|UIBackgroundModes|CFBundleURLTypes/);
    assert.match(spec, /- App\/CaptureM4AEncoder\.swift/);
    for (const source of [view, read("App/AudioRecorder.swift")]) assert.match(source, /CaptureM4AEncoder\.makeRecorder\(at:/);
    assert.match(view, /Button\([^\r\n]+\) \{ probe\.start\(sample\) \}/);
    assert.match(view, /record\(forDuration: sample\.seconds\)/);
    assert.match(view, /FileProtectionType\.complete/);
    assert.match(view, /guard discardFile\(\) else[\s\S]*?results\[sample\] = measured/);
    assert.match(metrics, /headroom = 14_800/);
    assert.match(reader, /kAudioFilePropertyAudioDataPacketCount/);
    assert.doesNotMatch(view + metrics + reader, /URLSession|\/api\/|Data\(contentsOf:|AVAudioPlayer|ShareLink|UIPasteboard|textSelection\(|UserDefaults|SecItem|DCAppAttest|GEMINI|OPENAI|SUPABASE/);
    assert.match(workflow, /inputs\.confirm_unsigned[\s\S]*?CODE_SIGNING_ALLOWED=NO/);
    assert.doesNotMatch(workflow, /secrets\.|upload-artifact|altool|exportArchive/);
    assert.match(workflow, /guestAudioProbeUnsignedReleaseSpec[\s\S]*?assertGuestAudioProbeBundle/);
  }],
  ["in-app device confirmation is unsigned by default and limited to its internal variant", () => {
    const spec = read("guest-device-in-app.yml");
    const otherSpecs = readdirSync(prototypeRoot).filter(file => file.endsWith(".yml") && file !== "guest-device-in-app.yml");
    const distribution = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.doesNotMatch(otherSpecs.map(read).join("\n"), /GuestDeviceInApp|guest-device-in-app/i);
    assert.match(distribution, /confirm_guest_no_auto_distribution == contains\(fromJSON\('\["guest-home","guest-connection","guest-device-probe","guest-device-in-app","guest-audio-probe","guest-first-enrollment","guest-owner-voice","guest-beta"\]'\), inputs\.offline_internal_variant\)/);
    assert.match(distribution, /if: \$\{\{ inputs\.offline_internal_variant == 'guest-device-in-app' \}\}\s+run: node --test scripts\/ios-guest-device-in-app.test.mjs/);
    const unsignedDevice = readFileSync(path.join(root, ".github/workflows/ios-guest-device-check.yml"), "utf8");
    assert.match(unsignedDevice, /guestDeviceInAppUnsignedReleaseSpec[\s\S]*?-configuration Release[\s\S]*?CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO/);
    assert.doesNotMatch(unsignedDevice, /secrets\.|upload-artifact|altool|exportArchive/);
    assert.match(spec, /CODE_SIGNING_ALLOWED: "NO"/);
    assert.match(spec, /PRODUCT_BUNDLE_IDENTIFIER: com\.phrabit\.app\.guestdeviceinapp/);
    assert.doesNotMatch(spec, /NS(?:Microphone|Camera)UsageDescription|entitlements:|app-extension|CFBundleURLTypes/);
    const script = read("GuestDeviceInApp/GuestInAppWebRequest.swift");
    assert.match(script, /credentials: "same-origin", mode: "same-origin", cache: "no-store", redirect: "error"/);
    assert.match(script, /payload\?\.purpose !== "device-check"/);
    assert.doesNotMatch(script, /guest\/(?:register|capture)|x-vercel-protection-bypass/);
  }],
  ["auth uses an exact stable SDK version and keeps configuration outside the default app", () => {
    assert.match(read("Core/Package.swift"), /exact: "2\.55\.7"/);
    const pins = JSON.parse(read("Core/Package.resolved")).pins;
    const sdk = pins.find((pin) => pin.identity === "supabase-swift");
    assert.equal(sdk.state.version, "2.55.7");
    assert.equal(sdk.state.revision, "ed28cff9d3d246f54ebe75e52a7334e0a2f366de");
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureSupabaseAuthentication.swift"), /flowType: \.pkce/);
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureSupabaseAuthentication.swift"), /autoRefreshToken: false/);
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureSupabaseAuthentication.swift"), /try scope\.takeRequest\(\)/);
    assert.doesNotMatch(read("App/PhrabitCaptureApp.swift"), /CaptureLiveConnection|CaptureAuthConfiguration\(/);
  }],
  ["consent, keyed storage and callback guards are explicit", () => {
    const access = read("Core/Sources/PhrabitCaptureCore/CaptureAccess.swift");
    assert.match(access, /guard consentAccepted/);
    assert.match(access, /generation == expectedGeneration/);
    assert.match(access, /CaptureEnvironmentStorage/);
    assert.match(read("App/CaptureAccessView.swift"), /OpenAI/);
    assert.match(read("App/CaptureAccessView.swift"), /Google/);
    assert.match(read("App/CaptureAccessView.swift"), /送信同意を取り消す/);
    assert.match(read("App/CaptureAccessView.swift"), /模擬ログイン/);
    assert.match(read("App/CaptureBrowserLogin.swift"), /ASWebAuthenticationSession/);
    assert.match(read("project.yml"), /CFBundleURLSchemes:\s+- com\.phrabit\.app/);
    assert.doesNotMatch(read("App/CaptureCredentialStore.swift"), /UserDefaults|print\(/);
  }],
  ["native networking requires consent and token and disables redirects and disk caches", () => {
    const client = read("Core/Sources/PhrabitCaptureCore/CaptureHTTPProcessor.swift");
    assert.match(client, /URLSessionConfiguration\.ephemeral/);
    assert.match(client, /configuration\.urlCache = nil/);
    assert.match(client, /completionHandler\(nil\)/);
    assert.match(client, /guard consentGranted\(\)/);
    assert.match(client, /Task\.checkCancellation/);
    assert.match(read("App/CaptureCredentialStore.swift"), /kSecAttrAccessibleWhenUnlockedThisDeviceOnly/);
    assert.doesNotMatch(read("App/CaptureCredentialStore.swift"), /UserDefaults|print\(/);
    assert.match(read("Core/Tests/PhrabitCaptureCoreTests/CaptureHTTPProcessorTests.swift"), /URLProtocol/);
  }],
  ["recording capped, permission requested, files protected and discarded", () => {
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureSession.swift"), /maximumRecordingDuration: TimeInterval = 20/);
    const recorder = read("App/AudioRecorder.swift");
    assert.match(recorder, /AVAudioApplication\.requestRecordPermission/);
    assert.match(recorder, /maximumDuration: TimeInterval = CaptureSession\.maximumRecordingDuration/);
    assert.match(recorder, /record\(forDuration: maximumDuration\)/);
    assert.match(recorder, /FileProtectionType\.complete/);
    assert.match(recorder, /removeItem\(at: url\)/);
    assert.match(read("App/CaptureViewModel.swift"), /defer \{ try\? FileManager\.default\.removeItem\(at: recordingURL\) \}/);
  }],
  ["connection checks are manual, consent-gated, non-saving and reject deployment protection without logging out", () => {
    const verifier = read("Core/Sources/PhrabitCaptureCore/CaptureConnectionVerifier.swift");
    assert.match(verifier, /api\/capture\/access/);
    assert.match(verifier, /request\.httpMethod = "GET"/);
    assert.match(verifier, /access\.canRecord/);
    assert.match(verifier, /access\.sessionRevision == revision/);
    assert.match(verifier, /capture-access-v1/);
    assert.doesNotMatch(verifier, /httpBody =|transcribe\(|translate\(|print\(|retry/);
    assert.match(read("App/CaptureAccessView.swift"), /接続を確認（音声を送らない）/);
    assert.doesNotMatch(read("App/CaptureViewModel.swift"), /diagnostics|CaptureConnectionVerifier|\.verify\(/);
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureHTTPProcessor.swift"), /isCaptureError/);
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureConnectionDiagnostics.swift"), /self\.access\.sessionRevision == revision/);
    assert.match(read("Core/Tests/PhrabitCaptureCoreTests/CaptureHTTPProcessorTests.swift"), /testProtectedDeploymentDoesNotLookLikeAnExpiredLogin/);
  }],
  ["language choice persists, with fixed English and Chinese fixtures", () => {
    assert.match(read("App/CaptureViewModel.swift"), /UserDefaults\.standard\.set\(language\.rawValue/);
    const fixtures = read("Core/Sources/PhrabitCaptureCore/MockTranslator.swift");
    assert.match(fixtures, /case \.english:/);
    assert.match(fixtures, /case \.chinese:/);
    assert.match(fixtures, /reading: nil/);
    assert.match(fixtures, /reading: "Kěyǐ/);
  }],
  ["signed preview auth variant can only check the account or the bounded diagnostic API", () => {
    const app = read("App/PhrabitCaptureApp.swift");
    const preview = read("App/CapturePreviewAuthView.swift");
    const verifier = read("Core/Sources/PhrabitCaptureCore/CaptureConnectionVerifier.swift");
    const distribution = readFileSync(path.join(root, "scripts/ios-testflight.mjs"), "utf8");
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.match(app, /case \.offline\(let model, let access\):\s+#if PHRABIT_OFFLINE_TRANSLATION_HOME[\s\S]*?#else\s+recordingView/);
    assert.match(preview, /mode = \.offline/);
    assert.match(preview, /CaptureConnectionVerifier\(previewAuth:/);
    assert.match(verifier, /auth\/v1\/user/);
    assert.match(verifier, /functions\/v1\/phrabit-capture-check/);
    assert.match(verifier, /capture-edge-v1/);
    assert.doesNotMatch(preview, /AudioRecorder|\/api\/capture/);
    assert.doesNotMatch(read("project.yml"), /PhrabitPreviewAuthOnly/);
    assert.match(distribution, /Approved isolated Preview project only/);
    assert.match(distribution, /testFlightInternalTestingOnly = true/);
    assert.match(workflow, /preview_auth_only:[\s\S]*?default: false/);
    assert.match(workflow, /preview_capture_check:[\s\S]*?default: false/);
  }],
  ["audio pilot requires an explicit compile flag, separate consent and a non-uploading archive mode", () => {
    const preview = read("App/CapturePreviewAuthView.swift");
    const processor = read("Core/Sources/PhrabitCaptureCore/CaptureHTTPProcessor.swift");
    const distribution = readFileSync(path.join(root, "scripts/ios-testflight.mjs"), "utf8");
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.match(preview, /let liveAudio = Self\.supportsLiveAudio\(settings\)/);
    assert.match(preview, /#if PHRABIT_LOCAL_LIVE_AUDIO\s+return settings\["ConnectionCheck"\] == "capture-audio-pilot-v1"\s+#else\s+return false/);
    assert.match(preview, /liveAudio \? "preview-audio-pilot-v1" : "preview-auth-only-v1"/);
    assert.match(preview, /else if liveAudio \{\s+guard let processor = try\? CaptureHTTPProcessor\(previewAudio:/);
    assert.match(processor, /project == configuration\.apiOrigin/);
    assert.match(processor, /response\.url == destination/);
    assert.doesNotMatch(processor, /x-vercel-protection-bypass/);
    for (const settings of [workflow, read("project.yml")]) {
      assert.doesNotMatch(settings, /PHRABIT_LOCAL_LIVE_AUDIO|capture-audio-(preview|pilot)-v1/);
    }
    assert.match(workflow, /audio_pilot_action:\s+description:[^\r\n]+\s+type: choice\s+required: false\s+default: 'none'\s+options:\s+- 'none'\s+- archive\s+- internal-upload/);
    assert.match(workflow, /audio_pilot_variant:\s+description:[^\r\n]+\s+type: choice\s+required: false\s+default: 'none'\s+options:\s+- 'none'\s+- legacy\s+- translation-home/);
    assert.match(workflow, /name: Upload to App Store Connect for internal testing\s+if: \$\{\{ inputs\.audio_pilot_action == 'none' && inputs\.audio_pilot_variant == 'none' && inputs\.offline_internal_variant == 'none' \}\}/);
    assert.match(workflow, /name: Submit audio pilot build to Apple for internal testing only\s+if: \$\{\{ inputs\.audio_pilot_action == 'internal-upload' && inputs\.confirm_audio_pilot_no_auto_distribution && inputs\.offline_internal_variant == 'none' \}\}\s+env:\s+IOS_AUDIO_PILOT_ACTION:[^\r\n]+\s+IOS_AUDIO_PILOT_VARIANT:[^\r\n]+\s+IOS_AUDIO_PILOT_NO_AUTO_DISTRIBUTION:/);
    assert.match(distribution, /if \(pilotMode \|\| offline\) options\.destination = 'export'/);
    assert.match(distribution, /stage === 'upload' \|\| stage === 'upload-audio-pilot' \|\| stage === 'upload-offline'\) \{\s+const state = readState\(\);[\s\S]*?assertTestFlightUploadAllowed\(state, requestedPilotVariant, requestedOfflineVariant\);[\s\S]*?requireSecret\('ASC_KEY_ID'\)/);
  }],
  ["new-path diagnostics only visits the authenticated GET and cannot queue a recording", () => {
    const app = read("App/PhrabitCaptureApp.swift");
    const preview = read("App/CapturePreviewAuthView.swift");
    const intent = read("Shared/OpenRecorderIntent.swift");
    const verifier = read("Core/Sources/PhrabitCaptureCore/CaptureConnectionVerifier.swift");
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.match(preview, /guard diagnosticsOnly == audioAccessOnly else \{ mode = \.invalid; return \}/);
    assert.match(preview, /liveAudio \? \.captureAudioPilot : audioAccessOnly \? \.captureAudio/);
    assert.match(preview, /allowsVerifiedLocalRecording: localRecordingOnly \|\| liveAudio/);
    assert.match(preview, /mode = \.preview\(access, diagnostics, usesCaptureEdge: usesCaptureEdge, audioAccessOnly: audioAccessOnly\)/);
    assert.match(app, /case \.preview\(let previewAccess, let diagnostics, let usesCaptureEdge, let audioAccessOnly\):\s+CapturePreviewAuthView/);
    assert.match(intent, /"PhrabitDiagnosticsOnly"\) as\? Bool != true \{\s+CaptureLaunchRequest\.enqueue\(\)/);
    assert.match(verifier, /functions\/v1\/phrabit-capture-audio\/access/);
    assert.match(verifier, /request\.httpMethod = "GET"/);
    assert.doesNotMatch(verifier, /request\.httpBody/);
    assert.match(workflow, /preview_audio_access_only:[\s\S]*?default: false/);
    assert.match(workflow, /environment: ios-testflight/);
  }],
  ["the unsigned pilot compile keeps connectivity and signing disabled", () => {
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-prototype.yml"), "utf8");
    const access = read("Core/Sources/PhrabitCaptureCore/CaptureAccess.swift");
    const preview = read("App/CapturePreviewAuthView.swift");
    assert.match(workflow, /compile_audio_pilot:[\s\S]*?default: false/);
    assert.match(workflow, /if: \$\{\{ inputs\.compile_audio_pilot \}\}[\s\S]*?targets:\s+PhrabitCapture:\s+settings:\s+configs:\s+Debug:\s+SWIFT_ACTIVE_COMPILATION_CONDITIONS: '\$\(inherited\) PHRABIT_LOCAL_LIVE_AUDIO PHRABIT_PREVIEW_TRANSLATION_HOME'[\s\S]*?CODE_SIGNING_ALLOWED=NO[\s\S]*?extract PhrabitPreviewAuthOnly/);
    assert.doesNotMatch(workflow, /SWIFT_ACTIVE_COMPILATION_CONDITIONS=/);
    assert.doesNotMatch(workflow, /\bsecrets\./);
    assert.match(preview, /try await verifier\.verifyAudioPilot\(\)\s+try access\.confirmLocalRecording\(afterCheckFor: revision, until: deadline\)/);
    assert.match(preview, /requiresPilotDeadline: liveAudio/);
    assert.match(access, /remaining > 0 && remaining <= 900/);
  }],
  ["opt-in Preview recording requires proof, retains no audio, and uses a fresh lock-screen request", () => {
    const preview = read("App/CapturePreviewAuthView.swift");
    const model = read("App/CaptureViewModel.swift");
    const access = read("Core/Sources/PhrabitCaptureCore/CaptureAccess.swift");
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.match(preview, /usesCaptureEdge && settings\["LocalMockRecording"\] == "true"/);
    assert.match(preview, /try await verifier\.verify\(\)[\s\S]*?confirmLocalRecording\(afterCheckFor: revision\)/);
    assert.match(preview, /CaptureViewModel\(processor: MockCaptureProcessor\(\), recordingAllowed: \{ access\.canRecordLocally \}\)/);
    assert.match(access, /canRecord && userID == localRecordingOwner/);
    assert.match(model, /let sendsAudio = processor\.sendsAudio[\s\S]*?if sendsAudio \{\s+audio = try Data\(contentsOf: recordingURL\)\s+try FileManager\.default\.removeItem\(at: recordingURL\)\s+\} else \{\s+self\.recorder\.discard\(recordingURL\)\s+audio = Data\(\)/);
    assert.match(read("App/AudioRecorder.swift"), /guard authorized\(\)/);
    assert.match(read("Shared/CaptureLaunchRequest.swift"), /\(0\.\.\.30\)\.contains\(age\)/);
    assert.match(workflow, /preview_mock_recording:[\s\S]*?default: false/);
  }],
  ["Phrabit custom symbol asset referenced by the control", () => {
    const asset = JSON.parse(read("Shared/Assets.xcassets/PhrabitControl.symbolset/Contents.json"));
    assert.equal(asset.symbols[0].filename, "PhrabitControl.svg");
    const symbol = read("Shared/Assets.xcassets/PhrabitControl.symbolset/PhrabitControl.svg");
    assert.match(symbol, /id="Regular-M"/);
    for (const size of ["S", "M", "L"]) {
      assert.ok(symbol.includes(`id="Baseline-${size}"`));
      assert.ok(symbol.includes(`id="Capline-${size}"`));
    }
    assert.match(read("Control/PhrabitCaptureControl.swift"), /Image\("PhrabitControl"\)/);
    const appIcon = JSON.parse(read("App/Assets.xcassets/AppIcon.appiconset/Contents.json"));
    assert.equal(appIcon.images[0].size, "1024x1024");
    assert.equal(appIcon.images[0].filename, "AppIcon.png");
  }],
  ["cloud build is manual, gated, unsigned, and non-distributing", () => {
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-prototype.yml"), "utf8");
    assert.match(workflow, /workflow_dispatch:/);
    assert.match(workflow, /default: false/);
    assert.match(workflow, /if: \$\{\{ inputs\.confirm_usage \}\}/);
    assert.match(workflow, /timeout-minutes: 20/);
    assert.match(workflow, /CODE_SIGNING_ALLOWED=NO/);
    assert.match(workflow, /runs-on: macos-26/);
    assert.match(workflow, /DEVELOPER_DIR: \/Applications\/Xcode_26\.2\.app\/Contents\/Developer/);
    assert.match(workflow, /Verify distribution-compatible toolchain/);
    assert.match(workflow, /Verify bundled privacy manifests/);
    assert.match(workflow, /node --test scripts\/ios-public-export-policy\.test\.mjs/);
    assert.match(workflow, /Build unsigned iPhone archive/);
    assert.match(workflow, /generic\/platform=iOS'/);
    assert.match(workflow, /Verify unsigned iPhone archive identifiers and privacy/);
    assert.match(workflow, /UISupportedInterfaceOrientations json/);
    assert.match(workflow, /All interface orientations must be supported/);
    const mockStep = workflow.split(/\r?\n      - name: Test and compile the guest device mock without signing\r?\n/)[1]
      ?.split(/\r?\n      - name: /)[0];
    assert.ok(mockStep, "unsigned guest device mock step must be present");
    assert.match(mockStep, /if: \$\{\{ inputs\.compile_guest_home \}\}/);
    assert.match(mockStep, /swift test --package-path GuestAttest/);
    assert.match(mockStep, /xcodegen generate --spec guest-preview\.yml[\s\S]*?-configuration Debug[\s\S]*?CODE_SIGNING_ALLOWED=NO[\s\S]*?CODE_SIGNING_REQUIRED=NO/);
    assert.match(mockStep, /Debug-iphoneos\/PhrabitCapture\.app/);
    assert.doesNotMatch(mockStep, /\b(?:upload|exportArchive|altool)\b/i);
    assert.equal((workflow.match(/CODE_SIGNING_ALLOWED=NO/g) ?? []).length, 7);
    assert.doesNotMatch(workflow, /^\s+(push|pull_request|schedule):/m);
    assert.doesNotMatch(workflow, /secrets\.|upload_to_testflight|app-store-connect|vercel|curl|\.env/);
    assert.doesNotMatch(workflow, /upload-artifact|actions\/cache/);
  }],
  ["startup timing is opt-in, unsigned, and cannot connect to a server", () => {
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-prototype.yml"), "utf8");
    assert.match(workflow, /compile_startup_timing:\s+description:[^\r\n]+\s+type: boolean\s+required: false\s+default: false/);
    assert.match(workflow, /if: \$\{\{ inputs\.compile_startup_timing \}\}[\s\S]*?PHRABIT_OFFLINE_STARTUP_TIMING[\s\S]*?CODE_SIGNING_ALLOWED=NO/);
    assert.doesNotMatch(read("project.yml"), /PHRABIT_OFFLINE_STARTUP_TIMING/);
    const offline = read("App/CapturePreviewAuthView.swift").match(/#elseif PHRABIT_OFFLINE_STARTUP_TIMING \|\| PHRABIT_OFFLINE_TRANSLATION_HOME([\s\S]*?)#else/)?.[1];
    assert.ok(offline);
    assert.match(offline, /PhrabitPreviewAuthOnly[\s\S]*?mode = \.invalid[\s\S]*?MockCaptureProcessor/);
    assert.doesNotMatch(offline, /CaptureHTTPProcessor|Supabase|fetch|URLSession/);
    assert.match(read("Shared/CaptureLaunchRequest.swift"), /removeObject\(forKey: timingKey\)/);
  }],
  ["translation home is opt-in and preserves explicit microphone and Stop actions", () => {
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-prototype.yml"), "utf8");
    assert.match(workflow, /compile_translation_home:\s+description:[^\r\n]+\s+type: boolean\s+required: false\s+default: false/);
    assert.match(workflow, /if: \$\{\{ inputs\.compile_translation_home \}\}[\s\S]*?PHRABIT_OFFLINE_TRANSLATION_HOME[\s\S]*?CODE_SIGNING_ALLOWED=NO/);
    assert.doesNotMatch(read("project.yml"), /PHRABIT_OFFLINE_TRANSLATION_HOME/);
    const launch = read("App/CapturePreviewAuthView.swift");
    assert.match(launch, /#if PHRABIT_OFFLINE_STARTUP_TIMING && PHRABIT_OFFLINE_TRANSLATION_HOME\s+mode = \.invalid/);
    const app = read("App/PhrabitCaptureApp.swift");
    assert.match(app, /if scenePhase == \.active \{\s+model\.handlePendingLaunch\(\)/);
    assert.match(app, /case \.background:\s+model\.stopForBackground\(\)/);
    const model = read("App/CaptureViewModel.swift");
    assert.match(model, /guard translationMicrophoneSetup == \.explainPermission, !session\.isBusy[\s\S]*?guard recordingAllowed\(\) else/);
    const settingsReturn = model.split("func refreshTranslationMicrophoneSetup()")[1]?.split("func submitTranslationDraft")[0];
    assert.ok(settingsReturn);
    assert.doesNotMatch(settingsReturn, /beginRecording|requestTranslationHomeRecording/);
    const timeout = model.match(/onTimeLimit = \{[\s\S]*?#if PHRABIT_OFFLINE_TRANSLATION_HOME \|\| PHRABIT_PREVIEW_TRANSLATION_HOME([\s\S]*?)#else/)?.[1];
    assert.ok(timeout);
    assert.match(timeout, /recordingFailed/);
    assert.doesNotMatch(timeout, /stopAndTranslate/);
    const view = read("App/TranslationHomeView.swift");
    assert.match(view, /Button\(action: model\.stopAndTranslate\)/);
    assert.match(view, /Button\("キャンセル", action: model\.cancel\)/);
    assert.doesNotMatch(view, /https?:|URLSession|CaptureHTTPProcessor/);
  }],
  ["preview translation home keeps the pilot gate and only sends on explicit Stop", () => {
    const flag = /PHRABIT_PREVIEW_TRANSLATION_HOME/;
    assert.doesNotMatch(read("project.yml"), flag);
    assert.doesNotMatch(readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8"), flag);
    const distribution = readFileSync(path.join(root, "scripts/ios-testflight.mjs"), "utf8");
    assert.match(distribution, flag);
    assert.match(distribution, /conditions\.includes\(translationHomePilotFlag\), translationHomePilot && target === 'PhrabitCapture'/);
    assert.match(distribution, /info\[translationHomePilotMarker\], translationHomePilot && identifier === 'com\.phrabit\.app'/);
    assert.match(distribution, /state\.audioPilotInspectionPassed === requestedPilotVariant/);
    const workflow = readFileSync(path.join(root, ".github/workflows/ios-prototype.yml"), "utf8");
    assert.match(workflow, /compile_audio_pilot:\s+description:[^\r\n]+\s+type: boolean\s+required: false\s+default: false/);
    assert.match(workflow, /if: \$\{\{ inputs\.compile_audio_pilot \}\}[\s\S]*?PHRABIT_LOCAL_LIVE_AUDIO PHRABIT_PREVIEW_TRANSLATION_HOME[\s\S]*?CODE_SIGNING_ALLOWED=NO[\s\S]*?plutil -extract PhrabitPreviewAuthOnly/);
    const launch = read("App/CapturePreviewAuthView.swift");
    assert.match(launch, /#if PHRABIT_PREVIEW_TRANSLATION_HOME\s+guard !diagnosticsOnly,[\s\S]*?Self\.supportsLiveAudio\(pilotSettings\) else \{\s+mode = \.invalid/);
    assert.match(launch, /#if PHRABIT_PREVIEW_TRANSLATION_HOME\s+let storageNamespace = "preview-translation-home-v1"/);
    assert.match(launch, /requiresPilotDeadline: liveAudio[\s\S]*?verifyAudioPilot\(\)[\s\S]*?CaptureHTTPProcessor\(previewAudio: configuration, consentGranted: \{ access\.canRecordLocally \},\s+accessToken: \{ try await access\.validAccessToken\(\) \}/);
    const app = read("App/PhrabitCaptureApp.swift");
    assert.match(app, /case \.liveAudio\([^\n]+\):\s+#if PHRABIT_PREVIEW_TRANSLATION_HOME\s+captureLifecycle\(TranslationHomeView\(model: model, access: access, diagnostics: diagnostics\)/);
    const model = read("App/CaptureViewModel.swift");
    const entry = model.split("func requestTranslationHomeRecording()")[1]?.split("func allowMicrophoneAndRecord()")[0];
    assert.match(entry, /recordingAllowed: recordingAllowed\(\)[\s\S]*?case \.setupRequired:[\s\S]*?accessSetupRequested = true/);
    const stop = model.split("func stopAndTranslate()")[1]?.split("func cancel()")[0];
    assert.match(stop, /guard recordingAllowed\(\)[\s\S]*?beginRecognition\(\)[\s\S]*?recorder\.stop\(\)[\s\S]*?removeItem\(at: recordingURL\)[\s\S]*?transcribe\(audio:[\s\S]*?guard self\.recordingAllowed\(\)[\s\S]*?translate\(text: text, to: targetLanguage, sessionID: identifier\)/);
    assert.equal((model.match(/\.transcribe\(audio:/g) ?? []).length, 1);
    assert.match(model, /func submitTranslationDraft\(_ draft: String\) \{\s+guard isMock,/);
    assert.match(model, /func retryTranslation\(\) \{\s+guard isMock,/);
    const view = read("App/TranslationHomeView.swift");
    assert.match(view, /if model\.isMock \{\s+Button \{\s+editingDraft = false\s+model\.submitTranslationDraft\(draft\)/);
    assert.match(view, /Text\(translation\.sourceText\)[\s\S]*?Text\(translation\.targetText\)[\s\S]*?if let reading = translation\.reading/);
    assert.match(view, /CaptureAccessView\(access: access, diagnostics: diagnostics, audioPilot: true\)/);
    assert.doesNotMatch(view, /\.onDismiss|beginRecording|transcribe\(audio:/);
  }],
  ["guest home is opt-in, offline and reuses the guarded recorder", () => {
    const app = read("App/PhrabitCaptureApp.swift");
    const guest = read("App/GuestCaptureHomeView.swift");
    const core = read("Core/Sources/PhrabitCaptureCore/GuestCaptureFlow.swift");
    const overlay = read("guest-preview.yml");
    const model = read("App/CaptureViewModel.swift");
    assert.match(app, /#if !\(PHRABIT_OFFLINE_GUEST_TESTFLIGHT \|\| PHRABIT_GUEST_OWNER_VOICE \|\| \(DEBUG && PHRABIT_OFFLINE_GUEST_HOME\)\)\s+@StateObject private var preview/);
    assert.match(app, /#if PHRABIT_OFFLINE_GUEST_TESTFLIGHT && \(PHRABIT_LOCAL_LIVE_AUDIO[^\n]+\)\s+#error/);
    assert.match(app, /#if PHRABIT_OFFLINE_GUEST_TESTFLIGHT\s+if[^\n]+PhrabitOfflineGuestTestFlight[^\n]+\n[^\n]+PhrabitPreviewAuthOnly[^\n]+\n\s+GuestCaptureHomeView\(\)[\s\S]*?#elseif DEBUG && PHRABIT_OFFLINE_GUEST_HOME\s+GuestCaptureHomeView\(\)[\s\S]*?#else\s+switch preview\.mode/);
    assert.match(guest, /^#if PHRABIT_OFFLINE_GUEST_TESTFLIGHT \|\| PHRABIT_GUEST_OWNER_VOICE \|\| \(DEBUG && \(PHRABIT_OFFLINE_GUEST_HOME \|\| PHRABIT_OFFLINE_TRANSLATION_HOME\)\)/);
    assert.match(guest, /var sendsAudio: Bool \{\s*#if PHRABIT_GUEST_OWNER_VOICE\s+return ownerClient != nil\s+#else\s+return false\s+#endif/);
    assert.doesNotMatch(guest, /URLSession|CaptureHTTPProcessor|CapturePreviewAuthLaunch|ASWebAuthenticationSession|https?:/);
    assert.match(guest, /recordingAllowed: \{ consent\.allowed && Self\.currentPermission == \.allowed \}/);
    assert.match(guest, /CaptureLaunchRequest\.consume\(\)[\s\S]*?requestRecording\(\)/);
    assert.match(guest, /recordingDuration: GuestCaptureFixture\.maximumRecordingDuration/);
    assert.match(guest, /AVAudioApplication\.requestRecordPermission/);
    assert.match(guest, /model\.stopAndTranslate/);
    assert.match(model, /maximumDuration: self\.recordingDuration \?\? CaptureSession\.maximumRecordingDuration/);
    assert.match(core, /maximumRecordingDuration: TimeInterval = 14\.8\b/);
    assert.match(read("Core/Sources/PhrabitCaptureCore/CaptureSession.swift"), /maximumRecordingDuration: TimeInterval = 20\b/);
    assert.match(model, /recordingDuration\.formatted\(\.number\.precision\(\.fractionLength\(0\.\.\.1\)\)\)/);
    assert.match(model, /let duration = sendsAudio \? recorder\.completedDurationMilliseconds : 0/);
    assert.match(guest, /guard audio\.isEmpty, durationMilliseconds == 0 else/);
    assert.match(core, /guard !submitted\.contains\(id\)/);
    assert.match(core, /!simulatedIssue\.consumesAttempt/);
    assert.match(overlay, /Debug:[\s\S]*?PHRABIT_OFFLINE_GUEST_HOME/);
    assert.match(overlay, /com\.phrabit\.app\.guestpreview\.control/);
    assert.doesNotMatch(overlay, /Release:|PhrabitPreview|PHRABIT_LOCAL_LIVE_AUDIO/);
    const signingWorkflow = readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8");
    assert.doesNotMatch(read("project.yml") + signingWorkflow, /PHRABIT_OFFLINE_GUEST_(?:HOME|TESTFLIGHT)/);
    assert.match(signingWorkflow, /\(contains\(fromJSON\('\["guest-home","guest-connection","guest-device-probe","guest-device-in-app","guest-audio-probe","guest-first-enrollment","guest-owner-voice"\]'\), inputs\.offline_internal_variant\) && inputs\.confirm_guest_no_auto_distribution\)/);
    const unsignedWorkflow = readFileSync(path.join(root, ".github/workflows/ios-prototype.yml"), "utf8");
    assert.match(unsignedWorkflow, /inputs\.compile_translation_home[\s\S]*?PHRABIT_OFFLINE_TRANSLATION_HOME[\s\S]*?CODE_SIGNING_ALLOWED=NO/);
    assert.match(unsignedWorkflow, /inputs\.compile_guest_home[\s\S]*?guestUnsignedSpec\(\)[\s\S]*?-configuration Release[\s\S]*?CODE_SIGNING_ALLOWED=NO[\s\S]*?PhrabitOfflineGuestTestFlight/);
  }],
  ["guest device checks on the translation home are local and opt-in after stop", () => {
    const overlay = read("guest-preview.yml");
    const guest = read("App/GuestCaptureHomeView.swift");
    const model = read("App/CaptureViewModel.swift");
    const device = read("GuestAttest/Sources/PhrabitGuestAttest/GuestMockDeviceCheck.swift");
    const app = read("App/PhrabitCaptureApp.swift");
    assert.deepEqual([...overlay.matchAll(/- GuestAttest\/Sources\/PhrabitGuestAttest\/(\w+\.swift)/g)].map(match => match[1]), [
      "GuestDeviceCheckFlow.swift", "GuestCheckJSONAPI.swift", "GuestMockDeviceCheck.swift",
    ]);
    assert.match(overlay, /Debug:[\s\S]*?PHRABIT_OFFLINE_GUEST_HOME PHRABIT_GUEST_DEVICE_MOCK/);
    assert.doesNotMatch(read("project.yml"), /PhrabitGuestAttest|PHRABIT_GUEST_DEVICE_MOCK/);
    assert.match(app, /PHRABIT_GUEST_DEVICE_MOCK && \(!DEBUG \|\| !PHRABIT_OFFLINE_GUEST_HOME[^\n]+\n#error/);
    assert.doesNotMatch(readFileSync(path.join(root, ".github/workflows/ios-testflight.yml"), "utf8"), /guest-preview\.yml|PHRABIT_GUEST_DEVICE_MOCK/);
    assert.match(guest, /#if DEBUG && PHRABIT_GUEST_DEVICE_MOCK\s+try fixture\.checkAvailable\(sessionID\)[\s\S]*?try await deviceCheck\.verifyBeforeMockTranslation\(\)[\s\S]*?try Task\.checkCancellation\(\)\s+#endif\s+try fixture\.attempt\(sessionID\)/);
    assert.equal((guest.match(/deviceCheck\.verifyBeforeMockTranslation\(/g) ?? []).length, 1);
    assert.match(model, /self\.recorder\.discard\(recordingURL\)\s+audio = Data\(\)[\s\S]*?processor\.transcribe/);
    assert.match(device, /^#if DEBUG[\s\S]*?GuestCheckJSONAPI\(exchange: device\.exchange\)/);
    assert.match(device, /isValidSignature\(signature, for: digest\)[\s\S]*?self\.pending = nil/);
    assert.doesNotMatch(device, /https?:|URLSession|URLRequest|DCAppAttestService|Keychain|[Pp]asteboard|CaptureHTTPProcessor/);
    const deviceWorkflow = readFileSync(path.join(root, ".github/workflows/ios-guest-device-check.yml"), "utf8");
    assert.match(deviceWorkflow, /working-directory: native\/ios\/PhrabitCapture\/GuestAttest[\s\S]*?swift test --scratch-path/);
  }],
  ["guest connection uses an isolated unsigned target and accepts only the status URL", () => {
    const spec = read("guest-connection.yml");
    assert.deepEqual(readdirSync(path.join(prototypeRoot, "GuestConnection")).sort(), [
      "GuestConnectionURL.swift", "PhrabitGuestConnectionApp.swift"
    ]);
    const app = read("GuestConnection/PhrabitGuestConnectionApp.swift");
    const url = read("GuestConnection/GuestConnectionURL.swift");
    assert.doesNotMatch(read("project.yml"), /GuestConnection/);
    assert.match(spec, /sources:\s+- GuestConnection\s+- path: App\/Assets\.xcassets\s+buildPhase: resources/);
    assert.match(spec, /CODE_SIGNING_ALLOWED: "NO"/);
    assert.doesNotMatch(spec, /include:|packages:|NSMicrophoneUsageDescription|CFBundleURLTypes|entitlements:/);
    assert.match(app, /openURL\(url\)/);
    assert.doesNotMatch(app, /AVAudio|URLSession|UserDefaults|Keychain|shortPass|https?:\/\//i);
    assert.match(url, /phrabit-ios-guest-preview-.*\/api\/ios\/guest\/status/);
    assert.equal((url.match(/https:\/\//g) ?? []).length, 1);
  }],
  ["offline prototype privacy declarations match the native APIs", () => {
    const applicationPrivacy = read("App/PrivacyInfo.xcprivacy");
    const controlPrivacy = read("Control/PrivacyInfo.xcprivacy");
    for (const manifest of [applicationPrivacy, controlPrivacy]) {
      assert.match(manifest, /<key>NSPrivacyTracking<\/key>\s*<false\/>/);
      assert.match(manifest, /<key>NSPrivacyCollectedDataTypes<\/key>\s*<array\/>/);
      assert.match(manifest, /NSPrivacyAccessedAPICategoryUserDefaults/);
      assert.match(manifest, /CA92\.1/);
    }
    assert.match(applicationPrivacy, /NSPrivacyAccessedAPICategorySystemBootTime/);
    assert.match(applicationPrivacy, /35F9\.1/);
    assert.match(applicationPrivacy, /NSPrivacyAccessedAPICategoryFileTimestamp/);
    assert.match(applicationPrivacy, /C617\.1/);
  }]
];

for (const [name, check] of checks) {
  check();
  process.stdout.write(`PASS ${name}\n`);
}
process.stdout.write(`${checks.length} static configuration checks passed. Swift compilation, XCTest, microphone, and lock-screen behavior are NOT verified by this script.\n`);

