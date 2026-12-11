import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import test from "node:test";

const root = new URL("../native/ios/PhrabitCapture/", import.meta.url);
const read = file => readFileSync(new URL(file, root), "utf8");

test("the recheck build is isolated from recording, WebView, existing builds, and default network use", () => {
  const spec = read("guest-enrollment-probe.yml");
  const view = read("GuestEnrollmentProbe/PhrabitGuestEnrollmentProbeApp.swift");
  const transport = read("GuestEnrollmentProbe/GuestEnrollmentEndpoint.swift");
  assert.match(spec, /PhrabitGuestEnrollmentOrigin: ""/);
  assert.match(spec, /CODE_SIGNING_ALLOWED: "NO"/);
  assert.doesNotMatch(spec + view + transport, /AVFoundation|Speech|Microphone|AudioProbe|\/capture|WebKit|WKWebView|print\(/);
  const otherSpecs = readdirSync(root).filter(file => file.endsWith(".yml") && file !== "guest-enrollment-probe.yml");
  assert.doesNotMatch(otherSpecs.map(read).join(""), /GuestEnrollmentProbe|PhrabitGuestEnrollmentOrigin/);
  assert.match(view, /KeychainGuestAttestKeyStore\(scope: \.firstEnrollmentProbe\)/);
  assert.match(view, /try await flow\.confirm\(\)/);
  assert.match(view, /guard let key = try store\.read\(\), key\.phase == \.registered/);
  assert.match(view, /showSimulation\(_ failure:[^\r\n]+\n\s+result = "模擬表示/);
  assert.doesNotMatch(view, /flow\.(?:prepare|enroll)|prepareRegistrationRetry|generateKey\(|SecItemDelete|UserDefaults|UIPasteboard/);
  assert.match(transport, /guard route != \.register/);
  assert.match(transport, /completionHandler\(nil\)/);
  assert.match(transport, /configuration\.httpCookieStorage = nil/);
  assert.match(transport, /\.cancelAuthenticationChallenge/);
  assert.match(transport, /http\.url == request\.url/);
  assert.match(transport, /http\.expectedContentLength <= 2_048/);
  assert.doesNotMatch(spec, /^\s*(?:packages|dependencies):/m);
});
