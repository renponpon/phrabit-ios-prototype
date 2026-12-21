import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const read = name => readFileSync(new URL("../native/ios/TextPilot/" + name,import.meta.url),"utf8");
const browser = read("PilotBrowser.swift");
const bridge = read("IntegratedBridge.swift");
const screen = read("StudyScreen.swift");
const AsyncFunction = (async()=>{}).constructor;
const invoke = new AsyncFunction("location","document","fetch","expected","path","body","headers","webkit","dailyBeta","studyBuild",
  browser.match(/private static let exchange = #"""\r?\n([\s\S]*?)"""#/)[1]);

test("25.1: same signed transport but distinct, bounded lesson shape and no extras", async () => {
  const page = "https://phrabit-text-pilot-synthetic-renponpons-projects.vercel.app/pilot.html";
  const message = {requestId:"trial",language:"zh",text:"駅はどこですか？",studyTarget:"车站在哪里？"};
  const result = {requestId:"trial",usage:"駅の場所を尋ねます。",reply:"就在前面。",meaning:"すぐ前です。"};
  const send = (body, answer, enabled=true) => invoke({href:page},{getElementById:id=>id==="phrabit-daily-zh-v1"},
    async (url,options) => {
      assert.equal(options.redirect,"error");
      assert.equal(options.headers["X-Device-Proof"],"AQ==");
      assert.deepEqual(JSON.parse(options.body),message);
      return {url,status:200,redirected:false,headers:new Headers({"Content-Type":"application/json"}),
        body:new Response(JSON.stringify(answer)).body};
    },page,"/api/beta/translate",JSON.stringify(body),{"X-Device-Proof":"AQ==","X-Device-Challenge":"a".repeat(64)},{},true,enabled);
  assert.deepEqual(JSON.parse((await send(message,result)).data),result);
  await assert.rejects(send(message,result,false),/fields/);
  for (const patch of [{studyTarget:""},{studyTarget:"字".repeat(81)},{audio:"x"},{studyTarget:"数字012345"}])
    await assert.rejects(send({...message,...patch},result));
  for (const patch of [{requestId:"other"},{reply:""},{reply:"<script>"},{extra:true}])
    assert.equal((await send(message,{...result,...patch})).status,0);
});

test("single trusted action is required; only the freshly translated pair can be submitted", () => {
  assert.match(bridge,/last\.id == id, consent\?\.source == raw/);
  assert.match(bridge,/last\.source == body\["source"\], last\.target == body\["target"\]/);
  assert.match(bridge,/self\.recent = nil\s+self\.explaining = true/);
  assert.match(bridge,/if \(!event\.isTrusted/);
  assert.match(bridge,/message\.frameInfo\.isMainFrame/);
  assert.match(bridge,/request\.duration\(to: \.now\) < \.seconds\(5\)/);
  assert.match(screen,/document\.documentElement\.dataset\.phrabitStudy !== "25\.1"/);
  assert.match(screen,/X-Phrabit-Study/);
  assert.match(screen,/WKWebsiteDataStore\(forIdentifier:/);
  assert.doesNotMatch(screen,/URLSession|generateKey|\.register\(|api\.openai|cards-v1\.json|\.submit\(/);
  const spec=read("study.yml");
  assert.match(spec,/PHRABIT_INTEGRATED_STUDY/);
  assert.match(spec,/CURRENT_PROJECT_VERSION: "25\.1"/);
  assert.doesNotMatch(spec,/UIBackgroundModes|NSAppTransportSecurity|IntegratedPreview|\.appex/);
});

test("a verified login replaces the web page with an explicit Terra choice, separate from dismissal", () => {
  const settings = screen.slice(screen.indexOf("private struct StudySettings:"),screen.indexOf("struct StudyScreen:"));
  const ready = settings.match(/if connecting && pilot\.ready \{([\s\S]*?)\} else if connecting \{/);
  assert.ok(ready, "the ready state must not share the login page layout");
  assert.doesNotMatch(ready[1], /StudyPage|pilot\.open\(/);
  assert.match(ready[1], /Button\("Terraを使う"\) \{\s*host\.connect\(pilot\)/);
  assert.equal(settings.match(/host\.connect\(pilot\)/g)?.length, 1);
  assert.match(settings, /else if connecting \{[\s\S]*StudyPage\(web: pilot\.web\)/);
  assert.doesNotMatch(settings, /\.safeAreaInset\(edge: \.bottom\)|\.overlay\b/);
  assert.match(settings, /\.onDisappear \{ if !retained \{ pilot\.close\(\) \} \}/);
  assert.match(screen, /guard browser\.ready, foreground, showSettings else \{ return \}/);
  assert.match(screen, /onDismiss: \{ host\.refresh\(\) \}/);
});
