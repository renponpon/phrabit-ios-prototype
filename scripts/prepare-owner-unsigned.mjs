import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { runInNewContext } from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const ios = resolve(here,"../native/ios");
const tag = "terra-lesson-v1";
const read = path => readFileSync(path,"utf8").replaceAll("\r\n","\n");
const swap = (code, before, after) => {
  assert.equal(code.split(before).length,2,before);
  return code.replace(before,()=>after);
};
const region = (code, first, next, replacement) => {
  const start = code.indexOf(first);
  const end = code.indexOf(next,start+first.length);
  assert(start>=0 && end>start && start===code.lastIndexOf(first));
  return code.slice(0,start)+replacement+code.slice(end);
};

function chooser() {
  let code = read(join(ios,"PhrabitCapture/GuestBeta/AccountPrompt.swift"));
  code = swap(code, "#if PHRABIT_ACCOUNT_PILOT", "#if PHRABIT_INTEGRATED_STUDY");
  code = swap(code, "ログインすると保存と学習記録を同期できます。", "検証専用です。ログインすると検証用の保存と学習記録を同期できます。");
  return region(code, "                #if !PHRABIT_ISOLATED_ACCOUNT\n                if login {",
    "            }\n            .disabled(authorizing)", "");
}

function bridge(code) {
  code = swap(code, "    private var login: UUID?", `    private var login: UUID?
    private var choiceController: UIViewController?
    private var choiceReply: ((Any?, String?) -> Void)?`);
  code = swap(code, "if navigation { login = nil }", "if navigation { cancelChoice(); login = nil }");
  code = swap(code, 'button.dataset.phrabitLogin === "google" ? "login" :',
    '["login", "confirm"].includes(button.dataset.phrabitAccount) ? button.dataset.phrabitAccount :');
  code = swap(code, '["login", "explanation"]', '["login", "confirm", "explanation"]');
  code = swap(code, 'approval.until > .now, data["action"] == approval.action', 'approval.until > .now');
  code = swap(code, '        if approval.action == "login" {', `        if data["action"] == "account" {
            guard data.count == 3, let purpose = data["purpose"], let nonce = data["nonce"],
                  (approval.action == "login" && purpose == "login") ||
                  (approval.action == "confirm" && ["confirm", "linked"].contains(purpose))
            else { replyHandler(nil, "invalid"); return }
            showAccountChoice(purpose: purpose, nonce: nonce, page: page, reply: replyHandler)
            return
        }
        if data["action"] == "login" && ["google", "confirm"].contains(approval.action) {`);
  code = swap(code, "        guard data.count == 3, let accountId", `        guard approval.action == "explanation", data["action"] == approval.action,
              data.count == 3, let accountId`);
  return 'import SwiftUI\n' + code + "\n" + chooser() + "\n" + read(join(here, "AccountSelection.swift"));
}

function nativeOverlay(pilot) {
  const files = {};
  const original = file => read(join(pilot,file));
  files["OriginalAccountBridge.swift"] = bridge(original("OriginalAccountBridge.swift"));
  files["GuestBetaTranslation.swift"] = swap(original("GuestBetaTranslation.swift"), '"gemini-v1"', JSON.stringify(tag));
  files["TextPilot.entitlements"] = swap(original("TextPilot.entitlements"), "<dict>",
    "<dict>\n    <key>com.apple.developer.applesignin</key>\n    <array><string>Default</string></array>");
  for (const file of ["StudyScreen.swift","study.yml"]) {
    files[file] = swap(original(file), "Google Gemini", "OpenAI（Terra）");
  }
  return files;
}

const stage = realpathSync(execFileSync(process.execPath,[join(here,"prepare-unified.mjs"),"--candidate"],
  {encoding:"utf8",windowsHide:true}).trim());
assert(stage.startsWith(realpathSync(process.env.RUNNER_TEMP || tmpdir())+sep+"phrabit-unified-"));
const pilot = join(stage,"TextPilot");
const files = nativeOverlay(pilot);
for (const name of ["CandidateLesson","DailyBeta","GuestTabsConfiguration","IntegratedBridge","PilotBrowser"]) {
  files[name+".swift"] = read(join(pilot,name+".swift"));
}
for (const [file,source] of Object.entries(files)) {
  let code = source.replaceAll('"27.1"','"28.1"');
  if (["StudyScreen.swift","GuestTabsConfiguration.swift"].includes(file)) {
    const pins = source.match(/"[a-f0-9]{64}"/g);
    assert.equal(pins.length, file === "StudyScreen.swift" ? 1 : 2);
    for (const pin of pins) code=swap(code,pin,'"unsigned.invalid"');
  }
  assert(!/27\.1|gemini-v1|Google Gemini|com\.phrabit\.app:\/\/|submitStoppedRecording|\/guest\/capture/.test(code),file);
  const path = join(pilot,file);
  assert.equal(realpathSync(path),path);
  writeFileSync(path,code);
}
const account = read(join(pilot,"OriginalAccountBridge.swift"));
const checks = ["credential.state == prompt.id.uuidString","request.nonce = prompt.nonce","nonce.utf8.count == 64",
  "if !login, let code","approval.page == page","approval.until > .now","cancelChoice(); login = nil",
  'approval.action == "explanation", data["action"] == approval.action','["confirm", "linked"].contains(purpose)',
  "message.frameInfo.isMainFrame","SignInWithAppleButton(.signIn)","Googleでログイン"];
for (const rule of checks) assert(account.includes(rule),rule);
const document = { visibilityState:"visible", documentElement:{dataset:{phrabitStudy:"28.1"}},
  addEventListener:(type,handler)=>{assert.equal(type,"click"); document.tap=handler;} };
const seen = [];
const window = {webkit:{messageHandlers:{phrabitAccountTap:{postMessage:async value=>seen.push(value)}}}};
runInNewContext(account.split('let gestures = """')[1].split('"""')[0],{document,window});
const tap = (dataset,trusted=true)=>document.tap({isTrusted:trusted,target:{closest:selector=>{
  assert.equal(selector,"button:enabled");
  return {dataset,closest:()=>false};
}}});
const login = {phrabitAccount:"login"};
tap(login,false);
tap({phrabitAccount:"delete"});
document.visibilityState="hidden";
tap(login);
document.visibilityState="visible";
document.documentElement.dataset.phrabitStudy="27.1";
tap(login);
document.documentElement.dataset.phrabitStudy="28.1";
tap(login);
tap({phrabitAccount:"confirm"});
tap({phrabitExplain:"add"});
tap({phrabitExplain:"retry"});
assert.deepEqual(seen,["login","confirm","explanation","explanation"]);
assert(files["TextPilot.entitlements"].includes("com.apple.developer.applesignin"));
assert(files["GuestBetaTranslation.swift"].includes(tag));
assert(files["study.yml"].includes("PHRABIT_INTEGRATED_STUDY"));
assert(read(join(pilot,"study.yml")).includes('CURRENT_PROJECT_VERSION: "28.1"'));
assert(read(join(pilot,"CandidateLesson.swift")).includes('"X-Phrabit-Build":"28.1"'));
assert(read(join(pilot,"CaptureAuthConfiguration.swift")).includes("com.phrabit.accounts://auth/callback"));
console.log(stage);
