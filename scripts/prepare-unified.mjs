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

assert.equal(process.argv.length, 2);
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
  replace('CURRENT_PROJECT_VERSION: "25.1"', 'CURRENT_PROJECT_VERSION: "26.1"');
  replace("      - StudyScreen.swift", ["StudyScreen", ...additions].map(name => "      - " + name + ".swift").join("\n"));
  replace("        CFBundleDisplayName: Phrabit β", [
    "        CFBundleDisplayName: Phrabit β",
    "        CFBundleURLTypes:",
    "          - CFBundleURLSchemes: [com.phrabit.accounts]",
    "        PhrabitTabsOrigin: https://$(INTEGRATION_PREVIEW_HOST)",
    "        PhrabitGuestAPIOrigin: https://$(UNIFIED_API_HOST)",
    '        PhrabitTabsAuthOrigin: "$(UNIFIED_TEST_AUTH_ORIGIN)"',
  ].join("\n"));
  replace("Terra接続時は送信操作で日本語を、解説付きの追加操作で日本語と訳文をOpenAIに送ります。",
    "Terra翻訳時は確認した文章をOpenAIに、同意後の解説生成時は原文・訳文・読みをGoogle Geminiに送ります。");
});
for (const name of ["StudyScreen", "DailyBeta", "PilotBrowser", "IntegratedBridge"]) {
  const path = output(name + ".swift");
  const source = read(path);
  assert(source.includes('"25.1"'));
  writeFileSync(path, source.replaceAll('"25.1"', '"26.1"'));
}
edit(output("StudyScreen.swift"), (replace, between) => {
  between("              host.range(of:", "              let digest =", [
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
  between('                        Text("送信の案内がある', "                        if host.connection", [
    '                        Text("ログイン後に同意して解説を作る場合、原文・訳文・読みがGoogle Geminiに送られます。音声は送りません。個人情報や機密情報は入力しないでください。")',
    '                        Text("接続はアプリ終了まで。端末内翻訳は準備済みの言語に限ります。検証用の保存先は普段のPhrabitとは別です。")',
    "",
  ].join("\n"));
});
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
