import {readFileSync} from "node:fs";
import assert from "node:assert/strict";
import test from "node:test";

const swift = readFileSync(new URL("../native/ios/TextPilot/PilotBrowser.swift",import.meta.url),"utf8");
const source = swift.match(/private static let exchange = #"""\r?\n([\s\S]*?)"""#/)[1];
const AsyncFunction = (async()=>{}).constructor;
const run = new AsyncFunction("location","document","fetch","expected","path","body","headers",source);
const page = "https://phrabit-text-pilot-synthetic-renponpons-projects.vercel.app/pilot.html";
const challenge = "/api/ios/guest/challenge";
const translate = "/api/beta/translate";
const payload = {requestId:"id",text:"この授業は途中からでも参加できますか？",language:"zh"};
const headers = {"X-Device-Challenge":"e".repeat(64),"X-Device-Proof":"AQ=="};
const document = {getElementById:id=>id==="phrabit-fixed-zh-once-v1"};
const response = (url,data="{}",type="application/json")=>({
    url,redirected:false,status:200,headers:new Headers({"content-type":type}),body:new Response(data).body
});
const send = (fetch,path=translate,body=payload,href=page,doc=document,fields=headers)=>
    run({href},doc,fetch,page,path,JSON.stringify(body),fields);

test("four same-origin endpoints preserve signed bytes, never forward unrelated headers",async()=>{
    for (const [path,body] of [[challenge,{keyHash:"key",purpose:"device-check"}],
        ["/api/ios/guest/device-check",{challengeId:"id",keyHash:"key",proof:"AQ=="}],
        ["/api/beta/challenge",{requestId:"id"}],[translate,payload]]) {
        const result = await send(async(url,options)=>{
            assert.equal(url,new URL(path,page).href);
            assert.equal(options.method,"POST");
            assert.equal(options.credentials,"same-origin");
            assert.equal(options.mode,"same-origin");
            assert.equal(options.redirect,"error");
            assert.equal(options.referrerPolicy,"no-referrer");
            assert.equal(options.cache,"no-store");
            assert.equal(options.body,JSON.stringify(body));
            assert.equal(options.headers.extra,undefined);
            assert.equal(options.headers["X-Device-Proof"],path===translate ? "AQ==" : undefined);
            return response(url,'{"value":"你好！"}');
        },path,body,page,document,{...headers,extra:"omitted"});
        assert.deepEqual(result,{status:200,data:'{"value":"你好！"}'});
    }
});

test("login, changed origin, missing marker, wrong route and free text never reach fetch",async()=>{
    let calls = 0;
    const fetch = async()=>{calls++;throw Error()};
    for (const args of [[translate,payload,"https://vercel.com/login"],[translate,payload,page+"?token=1"],
        [translate,payload,page,{getElementById:()=>false}],["//example.invalid",payload],
        [translate,payload,page,{getElementById:id=>id==="phrabit-device-mock-v1"}],
        [challenge,{keyHash:"key",purpose:"register"}],
        ["/api/ios/guest/register",{challengeId:"id",keyHash:"key",proof:"AQ=="}],
        [translate,{...payload,text:"こんにちは"}],[translate,{...payload,language:"en"}],
        [translate,{...payload,text:"別の文"}],[translate,{...payload,audio:"no"}],
        [translate,payload,page,document,{}],[challenge,payload]]) {
        await assert.rejects(send(fetch,...args));
    }
    assert.equal(calls,0);
});

test("reject login HTML, unexpected response URLs, redirects and oversized replies",async()=>{
    for (const fetch of [async url=>response(url,"login","text/html"),
        async url=>response(url+"?mutated"),async url=>({...response(url),redirected:true}),
        async url=>response(url,"a".repeat(2049))]) {
        await assert.rejects(send(fetch));
    }
});
