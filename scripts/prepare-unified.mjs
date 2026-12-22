import assert from "node:assert/strict";
import { basename, dirname, join, resolve, sep } from "node:path";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";

const here = dirname(fileURLToPath(import.meta.url));
const ios = realpathSync(resolve(here, "../native/ios"));
const read = path => readFileSync(path, "utf8").replaceAll("\r\n", "\n");

function edit(path, change) {
  let contents = read(path);
  const replace = (before, after) => {
    if (contents.split(before).length !== 2) throw Error("Review changed original " + basename(path) + ": " + before.slice(0, 78));
    contents = contents.replace(before, () => after);
  };
  const between = (start, end, after) => {
    const startAt = contents.indexOf(start);
    const stopAt = contents.indexOf(end, startAt + start.length);
    if (startAt < 0 || stopAt < 0 || contents.indexOf(start, startAt + 1) >= 0) throw Error("Review boundaries: " + start);
    replace(contents.slice(startAt, stopAt), after);
  };
  change(replace, between);
  writeFileSync(path, contents);
}

const syncOnly = process.argv[2] === "--sync-only";
const candidate = process.argv[2] === "--candidate";
const pinned = syncOnly || candidate;
assert.equal(process.argv.length, pinned ? 3 : 2);
const version = candidate ? "27.1" : "26.1";
const screenDigest = candidate ? "dd041bd8f32c6b74f7e2e7356c24f5b8369b029abce5d6336efdeb307e01289d" :
  "b968ce40fb85e9feed9480c83d6d10d5837baddbc3c7a3e90eba8492df1c48df";
const projectDigest = "34f9aba9cefba7372e95560573ca702cb13e4ad0b3aed770d52e3096ec8334f5";
const stage = mkdtempSync(join(process.env.RUNNER_TEMP || tmpdir(), "phrabit-unified-"));
const pilot = join(stage, "TextPilot");
mkdirSync(pilot);
const spec = read(join(ios, "TextPilot/study.yml"));
const output = file => join(pilot, file);
const include = item => {
  const path = resolve(ios, "TextPilot", item);
  assert(realpathSync(path).startsWith(ios + sep));
  const files = item.endsWith(".xcassets") ? readdirSync(path, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile()).map(entry => join(entry.parentPath, entry.name)) : [path];
  for (const file of files) {
    assert(realpathSync(file).startsWith(ios + sep));
    const destination = resolve(pilot, item) + file.slice(path.length);
    mkdirSync(dirname(destination), { recursive: true });
    writeFileSync(destination, readFileSync(file), { flag: "wx" });
  }
};
for (const item of spec.matchAll(/^      - (?:path: )?(\S+)$/gm)) {
  assert.match(item[1], /\.(swift|js|xcassets|xcprivacy)$/);
  include(item[1]);
}
for (const item of ["study.yml", "TextPilot.xcconfig", "TextPilot.entitlements"]) include(item);
const guest = join(ios, "PhrabitCapture");
const core = join(guest, "Core/Sources/PhrabitCaptureCore");
const additions = ["OriginalAccountBridge", "GuestBetaTranslation", "GuestTabsConfiguration",
  "CaptureBrowserLogin", "CaptureAuthConfiguration", "CaptureAccessError"];
cpSync(join(ios, "TextPilot/OriginalAccountBridge.swift"), output("OriginalAccountBridge.swift"));
if (candidate) {
  additions.push("CandidateLesson");
  include("CandidateLesson.swift");
  edit(output("OriginalAccountBridge.swift"), replace => {
    replace('dataset.phrabitStudy !== "26.1"', 'dataset.phrabitStudy !== "27.1"');
    replace("exchange: configuration.exchange)", [
      "exchange: { [weak self] path, headers, body in",
      "                    guard let self, self.signing == identifier, self.page == page, let web = self.web",
      "                    else { throw CancellationError() }",
      "                    return try await CandidateLesson.issue(web: web, page: page, path: path, headers: headers, body: body)",
      "                })",
    ].join("\n"));
  });
}
for (const file of ["GuestTabsConfiguration", "GuestBetaTranslation"]) {
  cpSync(join(guest, "GuestBeta", file + ".swift"), output(file + ".swift"));
}
cpSync(join(guest, "App/CaptureBrowserLogin.swift"), output("CaptureBrowserLogin.swift"));
cpSync(join(core, "CaptureAuthConfiguration.swift"), output("CaptureAuthConfiguration.swift"));
const error = read(join(core, "CaptureAccess.swift")).match(/^public enum CaptureAccessError: LocalizedError \{[\s\S]*?^\}/m);
assert(error);
writeFileSync(output("CaptureAccessError.swift"), "import Foundation\n\n" + error[0] + "\n");
edit(output("CaptureBrowserLogin.swift"), replace => replace("import PhrabitCaptureCore\n", ""));
const callback = replace => replace("com.phrabit.app://auth/callback", "com.phrabit.accounts://auth/callback");
edit(output("CaptureAuthConfiguration.swift"), callback);
edit(output("GuestTabsConfiguration.swift"), (replace, between) => {
  callback(replace);
  between("    #if PHRABIT_STORE_CANDIDATE\n    #if PHRABIT_TABS_DEVICE_ONLY", "    init?(settings: [String: Any] = Bundle.main.infoDictionary ?? [:]) {\n        func origin", "");
  between("    #endif\n\n    func betaConsentMarker", "    func permits(", "\n");
  if (pinned) {
    between("        #if !PHRABIT_GUEST_OWNER_VOICE", "        self.web = web", [
      '        guard settings["CFBundleIdentifier"] as? String == "com.phrabit.accounts",',
      '              settings["CFBundleVersion"] as? String == "' + version + '",',
      '              let webHost = web.host, let authHost = auth.host,',
      '              settings["PhrabitIntegrationHost"] as? String == webHost,',
      '              web.absoluteString == "https://" + webHost, api == web,',
      '              auth.absoluteString == "https://" + authHost,',
      '              authHost.range(of: #"\\A[a-z]{20}\\.supabase\\.co\\z"#, options: .regularExpression) != nil,',
      '              let digest = settings["StudyHostDigest"] as? String, digest == "' + screenDigest + '",',
      '              SHA256.hash(data: Data(webHost.utf8)).map({ String(format: "%02x", $0) }).joined() == digest,',
      '              SHA256.hash(data: Data(authHost.prefix(20).utf8)).map({ String(format: "%02x", $0) }).joined() == "' + projectDigest + '"',
      '        else { return nil }',
      '',
    ].join("\n"));
    between("        #if PHRABIT_TABS_DEVICE_ONLY\n", "    }\n}\n\nprivate final class GuestTabsConnection",
      "        throw GuestBetaTranslation.Failure.unavailable\n");
    return;
  }
  between("        #if PHRABIT_TABS_DEVICE_ONLY\n", "        guard path == ", "");
  between("        let capture = false", "        try Task.checkCancellation()", "        let capture = false\n");
});
const translation = read(output("GuestBetaTranslation.swift"));
edit(output("GuestBetaTranslation.swift"), (replace, between) => {
  between("    struct Result:", "    private struct Problem:", "");
  between("    private struct Challenge:", "    typealias Exchange", "");
  between("    private let enrollment:", "    private let exchange:", "");
  between("        let api = GuestCheckJSONAPI", "    private func registeredKey()", "    }\n\n");
  between("    func submitStoppedRecording(", "    private func requireConsent()", "");
});
assert(read(output("GuestBetaTranslation.swift")).includes(translation.slice(
  translation.indexOf("    func explanationProof("), translation.indexOf("    func submitStoppedRecording("))));
edit(output("study.yml"), replace => {
  if (syncOnly) replace('PhrabitTextPilotHost: "$(PILOT_PREVIEW_HOST)"', 'PhrabitTextPilotHost: "invalid.example"');
  replace('CURRENT_PROJECT_VERSION: "25.1"', 'CURRENT_PROJECT_VERSION: "' + version + '"');
  replace("      - StudyScreen.swift", ["StudyScreen", ...additions].map(name => "      - " + name + ".swift").join("\n"));
  replace("        CFBundleDisplayName: Phrabit β", [
    "        CFBundleDisplayName: Phrabit β",
    "        CFBundleURLTypes:",
    "          - CFBundleURLSchemes: [com.phrabit.accounts]",
    "        PhrabitTabsOrigin: https://$(INTEGRATION_PREVIEW_HOST)",
    pinned ? "        PhrabitGuestAPIOrigin: https://$(INTEGRATION_PREVIEW_HOST)" : "        PhrabitGuestAPIOrigin: https://$(UNIFIED_API_HOST)",
    '        PhrabitTabsAuthOrigin: "$(UNIFIED_TEST_AUTH_ORIGIN)"',
  ].join("\n"));
  replace("Terra接続時は送信操作で日本語を、解説付きの追加操作で日本語と訳文をOpenAIに送ります。",
    syncOnly ? "同期検証中は翻訳・音声認識とも端末内です。AI翻訳と解説生成は停止しています。" :
      "Terra翻訳時は確認した文章をOpenAIに、同意後の解説生成時は原文・訳文・読みをGoogle Geminiに送ります。");
});
for (const name of ["StudyScreen", "DailyBeta", "PilotBrowser", "IntegratedBridge"]) {
  const path = output(name + ".swift");
  const source = read(path);
  assert(source.includes('"25.1"'));
  writeFileSync(path, source.replaceAll('"25.1"', JSON.stringify(version)));
}
edit(output("StudyScreen.swift"), (replace, between) => {
  if (pinned) {
    replace('        guard bundle.bundleIdentifier == "com.phrabit.accounts",', [
      '        guard bundle.bundleIdentifier == "com.phrabit.accounts",',
      '              GuestTabsConfiguration(settings: bundle.infoDictionary ?? [:]) != nil,',
    ].join("\n"));
    replace("              SHA256.hash(data: Data(host.utf8))", '              digest == "' + screenDigest + '",\n              SHA256.hash(data: Data(host.utf8))');
  } else between("              host.range(of:", "              let digest =", [
    '              host.range(of: #"\\Aphrabit-[a-z0-9]{3,24}-beta-web\\.vercel\\.app\\z"#,',
    '                         options: .regularExpression) != nil,',
    '',
  ].join("\n"));
  replace('"/learning", "/conversation"', '"/learning", "/conversation", "/data-safety", "/feedback", "/feedback/form"');
  replace("42FA678E-183E-46A9-901F-CC3257FEB241", "629A8928-989B-4D5A-84A2-2A196A514C78");
  replace("    private var bridge: IntegratedBridge?", "    private var bridge: IntegratedBridge?\n    private var accounts: OriginalAccountBridge?");
  replace("        web.uiDelegate = self", [
    "        web.uiDelegate = self",
    "        accounts = OriginalAccountBridge(web: web) { [weak self] in self?.usable == true }",
  ].join("\n"));
  replace("    private func suspend() {", "    private func suspend() {\n        accounts?.interrupt()");
  replace("        current = navigation", "        accounts?.interrupt(navigation: true)\n        current = navigation");
  if (syncOnly) {
    between('                    Section("翻訳と学習用の解説") {', '                }\n            }\n            Divider()\n            Button(connecting', [
      '                    Section("同期の検証") {',
      '                        Text("Googleログイン後はβ専用の保存先と同期します。普段のPhrabitとは別です。")',
      '                        Text("準備済みの端末内翻訳のみ利用できます。AI翻訳・解説生成は停止しています。")',
      '                    }',
      '',
    ].join("\n"));
    return;
  }
  between('                        Text("送信の案内がある', "                        if host.connection", [
    '                        Text("ログイン後に同意して解説を作る場合、原文・訳文・読みがGoogle Geminiに送られます。音声は送りません。個人情報や機密情報は入力しないでください。")',
    '                        Text("接続はアプリ終了まで。端末内翻訳は準備済みの言語に限ります。検証用の保存先は普段のPhrabitとは別です。")',
    "",
  ].join("\n"));
});
if (syncOnly) {
  edit(output("OriginalAccountBridge.swift"), replace =>
    replace('["login", "explanation"].contains(action)', 'action == "login"'));
  assert.doesNotMatch(read(output("GuestTabsConfiguration.swift")), /URLRequest\(|-beta-voice/);
  assert.doesNotMatch(read(output("StudyScreen.swift")), /connecting = true|-beta-web/);
}
edit(output("IntegratedBridge.swift"), (replace, between) => {
  replace("        : button.dataset.phrabitStudy ? 'study'\n", "");
  replace(" : action === 'study' ? button.dataset.phrabitStudy", "");
  replace('"translate", "study", "settings"', '"translate", "settings"');
  between("    private var recent:", "    #endif", "");
  between("            #if PHRABIT_INTEGRATED_STUDY\n            recent = nil", "        }\n", "");
  between("                    #if PHRABIT_INTEGRATED_STUDY\n                    guard !self.explaining", "                    let allowed =", "");
  between("                    #if PHRABIT_INTEGRATED_STUDY\n                    if allowed,", "                default: throw", "                    replyHandler(result, nil)\n");
});
edit(output("DailyBeta.swift"), (replace, between) => {
  between("    #if PHRABIT_INTEGRATED_STUDY\n    func lesson(", "    private var submitting =", "");
});
edit(output("PilotBrowser.swift"), (replace, between) => {
  between("    const lesson = integrated", 'path === "/api/beta/translate" ? "language,requestId,text"', "    const allowed = ");
  between("            if (lesson) {", '            if (Object.keys(final).sort().join() !== "reading,requestId,text"', "");
});
edit(join(stage, "OfflineTrial/TrialSession.swift"), (replace, between) => {
  replace("deliver(request, studyTarget: nil)", "deliver(request)");
  between("    #if PHRABIT_INTEGRATED_STUDY\n    func lesson(", "    private func deliver(", "");
  replace("_ request: TrialTextRequest, studyTarget: String?", "_ request: TrialTextRequest");
  between("        let body: Data\n        if let studyTarget", "        guard body.count <= 2048", "        let body = try JSONEncoder().encode(request)\n");
});
for (const file of ["IntegratedBridge", "DailyBeta", "PilotBrowser", "GuestBetaTranslation", "GuestTabsConfiguration"]) {
  assert.doesNotMatch(read(output(file + ".swift")), /studyTarget|\.lesson\(|case "study"|submitStoppedRecording|\/guest\/capture/);
}
console.log(stage);
