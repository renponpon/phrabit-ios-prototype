import {readFileSync} from "node:fs";
import assert from "node:assert/strict";
import test from "node:test";

const swift = readFileSync(new URL("../native/ios/TextPilot/PilotBrowser.swift",import.meta.url),"utf8");
const source = swift.match(/private static let exchange = #"""\r?\n([\s\S]*?)"""#/)[1];
const AsyncFunction = (async()=>{}).constructor;
const run = new AsyncFunction("location","document","fetch","expected","path","body","headers","webkit",source);
const page = "https://phrabit-text-pilot-synthetic-renponpons-projects.vercel.app/pilot.html";
const challenge = "/api/ios/guest/challenge";
const translate = "/api/beta/translate";
const payload = {requestId:"id",text:"この授業は途中からでも参加できますか？",language:"zh"};
const headers = {"X-Device-Challenge":"e".repeat(64),"X-Device-Proof":"AQ=="};
const document = {getElementById:id=>id==="phrabit-fixed-zh-once-v1"};
const response = (url,data="{}",type="application/json")=>({
    url,redirected:false,status:200,headers:new Headers({"content-type":type}),body:new Response(data).body
});
const send = (fetch,path=translate,body=payload,href=page,doc=document,fields=headers,postMessage=()=>{})=>
    run({href},doc,fetch,page,path,JSON.stringify(body),fields,{messageHandlers:{translation:{postMessage}}});
const partial = {requestId:"id",text:"你好！"};
const final = {...partial,reading:"nǐ hǎo"};
const line = value=>JSON.stringify(value)+"\n";
const mime = "application/x-ndjson";

test("daily mode needs its own page, consented final Japanese text and no extra fields",async()=>{
    const exchange = new AsyncFunction("location","document","fetch","expected","path","body","headers","webkit","dailyBeta",source);
    const submitted = [];
    const marker = {getElementById:id=>id==="phrabit-daily-zh-v1"};
    const check = {keyHash:"a".repeat(64),purpose:"device-check"};
    const challengeReply = await exchange({href:page},marker,async(url,options)=>{
        assert.equal(url,new URL(challenge,page).href);
        assert.equal(options.headers["X-Phrabit-Build"],"19.1");
        assert.deepEqual(JSON.parse(options.body),check);
        return response(url);
    },page,challenge,JSON.stringify(check),{"X-Phrabit-Build":"18.1"},{},true);
    assert.equal(challengeReply.status,200);
    const sendDaily = (patch,doc=marker,path=translate)=>exchange({href:page},doc,async(url,options)=>{
        assert.equal(options.headers.Accept,"application/json");
        assert.equal(options.headers["X-Phrabit-Build"],undefined);
        submitted.push(JSON.parse(options.body));
        return response(url,JSON.stringify(final));
    },page,path,JSON.stringify({...payload,...patch}),headers,{},true);
    const text = "このバスは駅にも止まりますか？";
    assert.equal((await sendDaily({text})).status,200);
    await assert.rejects(sendDaily({text},document));
    await assert.rejects(sendDaily({text},marker,"/api/beta/challenge"));
    for (const invalid of [{audio:"recording"},{seconds:1},{language:"traditional"},{text:"番号１ ２３４５"},
        {text:"暗証番号"},{text:"a@b.example"},{text:"あ".repeat(49)},{text:"テスト\n"},{text:"テスト\u200b"}])
        await assert.rejects(sendDaily(invalid));
    assert.deepEqual(submitted,[{...payload,text}]);
    await assert.rejects(send(async()=>assert.fail("wrong build"),translate,{...payload,text},page,marker));
});

test("daily bundle keeps one translation screen, private study and no enrollment or direct cloud keys",()=>{
    const read = path=>readFileSync(new URL("../native/ios/TextPilot/"+path,import.meta.url),"utf8");
    const spec=read("daily.yml");
    for (const required of ["PHRABIT_DAILY_BETA","PHRABIT_SPEECH_STREAM","PHRABIT_FIXED_LAB","TrialShortcut.swift",
        "TrialStudyViews.swift","TrialScreen.swift","TrialDeck.swift","TrialDeviceConnection.swift","DailyBeta.swift",
        "Meaning.js","Quality.js","StudyNotes.js","PrivacyInfo.xcprivacy","確認した日本語だけ"]) assert.ok(spec.includes(required));
    assert.doesNotMatch(spec,/VoicePilotApp|PilotApp\.swift|LabApp\.swift|UIBackgroundModes|NSAppTransportSecurity|\.appex/);
    const daily=read("DailyBeta.swift");
    assert.match(daily,/WindowGroup \{ TrialScreen\(\)/);
    assert.match(daily,/confirmPreparedDevice\(\)/);
    assert.ok(daily.includes('as? String == "19.1"'));
    assert.doesNotMatch(daily,/URLSession|generateKey|api\.openai|UserDefaults|\.register\(/);
});

test("voice build accepts only the three finalized samples and no audio or metadata",async()=>{
    const voice = new AsyncFunction("location","document","fetch","expected","path","body","headers","webkit","voiceSamples",source);
    const samples = [payload.text,"お祭りは明日ですか？","予約は取り消さないでください。"];
    const submitted = [];
    const exchange = (path,body)=>voice({href:page},document,async(url,options)=>{
        submitted.push(JSON.parse(options.body));
        if (path===challenge) {
            assert.equal(options.headers["X-Device-Challenge"],headers["X-Device-Challenge"]);
            return response(url);
        }
        assert.equal(options.headers.Accept,"application/json");
        return response(url,JSON.stringify(final));
    },page,path,JSON.stringify(body),headers,{messageHandlers:{translation:{postMessage(){}}}},samples);
    await exchange(challenge,{keyHash:"hash",purpose:"device-check"});
    for (const text of samples) assert.equal((await exchange(translate,{...payload,text})).status,200);
    for (const change of [{audio:"data"},{duration:100},{text:"お祭りは"},{text:"予約は取り消してください。"},
        {text:"個人情報"},{language:"en"},{text:[payload.text]}]) {
        await assert.rejects(exchange(translate,{...payload,...change}));
    }
    assert.deepEqual(submitted.slice(1),samples.map(text=>({...payload,text})));
    await assert.rejects(send(async()=>assert.fail("old app must reject"),translate,{...payload,text:samples[1]}));
});

test("voice: third result survives every byte split without a preview, retry or second callback",async()=>{
    const voice = new AsyncFunction("location","document","fetch","expected","path","body","headers","webkit","voiceSamples",source);
    const text = "予約は取り消さないでください。";
    const result = {requestId:"id",text:"请不要取消预订。",reading:"Qǐng bù yào qǔ xiāo yù dìng."};
    const bytes = new TextEncoder().encode(JSON.stringify(result));
    const exchange = async reply=>{
        let count = 0;
        const answer = await voice({href:page},document,async(url,options)=>{
            count++;
            assert.equal(options.headers.Accept,"application/json");
            return reply(url);
        },page,translate,JSON.stringify({...payload,text}),headers,undefined,[text]);
        assert.equal(count,1);
        return answer;
    };
    for (let split=0;split<=bytes.length;split++) {
        const answer = await exchange(url=>response(url,new ReadableStream({start(controller){
            controller.enqueue(bytes.slice(0,split));
            controller.enqueue(bytes.slice(split));
            controller.close();
        }})));
        assert.equal(answer.status,200);
        assert.deepEqual(JSON.parse(answer.data),result);
    }
    for (const [reason,reply] of [
        ["network",()=>{throw new TypeError("offline");}],
        ["timeout",()=>{throw new DOMException("expired","TimeoutError");}],
        ["interrupted",url=>response(url,bytes.slice(0,-1))],
        ["interrupted",url=>response(url,new ReadableStream({start(controller){controller.error(Error());}}))],
        ["format",url=>response(url,line(partial)+line(result),mime)],
        ["format",url=>response(url,line({...result,extra:true}))],
        ["format",url=>response(url,line({...result,text:"日本語かな"}))],
        ["format",url=>response(url,line(result)+" ".repeat(2048))],
        ["format",url=>response(url+"?unexpected",line(result))],
        ["binding",url=>response(url,line({...result,requestId:"another"}))],
        ["reading",url=>response(url,line({...result,reading:null}))]
    ]) assert.deepEqual(await exchange(reply),{status:0,issue:reason});
    for (const status of [422,503]) {
        assert.deepEqual(await exchange(url=>({...response(url),status})),{status});
    }
});

test("voice is a separate build: no other apps, no direct model access and no silent sends",()=>{
    const read = file=>readFileSync(new URL("../native/ios/TextPilot/"+file,import.meta.url),"utf8");
    const spec = read("voice.yml");
    const app = read("VoicePilotApp.swift");
    assert.doesNotMatch(read("project.yml"),/PHRABIT_VOICE_PILOT|VoicePilotApp|TrialSpeech|UsageDescription/);
    assert.match(spec,/PHRABIT_TEXT_PILOT PHRABIT_VOICE_PILOT PHRABIT_SPEECH_STREAM/);
    assert.match(spec,/NSMicrophoneUsageDescription: .*14\.8秒.*端末内.*OpenAI/);
    assert.doesNotMatch(spec,/^\s+- PilotApp\.swift|UIBackgroundModes|CFBundleURLTypes|NSAppTransportSecurity|\.appex/m);
    assert.doesNotMatch(app,/URLSession|AVAudioRecorder|SFSpeechRecognizer|UserDefaults|print\(|api\.openai/);
    assert.equal(app.match(/service\.translate\(/g)?.length,1);
    assert.doesNotMatch(app,/browser\.onTranslation|trial\.translation = ""/);
    assert.match(app,/results\.allSatisfy\(\{ \$0\.completed != nil \}\)/);
    assert.match(app,/trial\.failure = status/);
    assert.match(app,/try await speech\.finishStream\(\)[\s\S]+PilotSentence\.match\(transcript, expected: prompt\)/);
    assert.match(app,/if timedOut \{\s+phase = \.confirming/);
    assert.match(app,/guard phase == \.confirming, current\?\.automatic == true, canUseTicket/);
    assert.match(app,/\.onAppear \{ session\.markVisible\(trial\.id\)/);
    assert.match(app,/voiceEnd\.duration\(to: displayed\) <= \.milliseconds\(1500\)/);
});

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
            if (path===translate) {
                assert.equal(options.headers.Accept,mime);
                return response(url,line(partial)+line(final),mime);
            }
            return response(url,'{"value":"你好！"}');
        },path,body,page,document,{...headers,extra:"omitted"});
        assert.deepEqual(result,{status:200,data:path===translate ? line(final) : '{"value":"你好！"}'});
    }
});

test("the first complete Chinese line is visible before reading, even with split UTF-8",async()=>{
    const opened = Promise.withResolvers();
    const encoder = new TextEncoder();
    let controller;
    const stream = new ReadableStream({start(value){controller=value;}});
    const pending = send(async url=>response(url,stream,mime),translate,payload,page,document,headers,opened.resolve);
    for (const byte of encoder.encode(line(partial))) controller.enqueue(Uint8Array.of(byte));
    assert.deepEqual(await opened.promise,partial);
    controller.enqueue(encoder.encode(line(final)));
    controller.close();
    assert.deepEqual(await pending,{status:200,data:line(final)});
});

test("reject incomplete, substituted, malformed and oversized streams",async()=>{
    for (const data of [line(partial),line(partial)+line({...final,text:"再见！"}),
        line({...partial,requestId:"other"})+line(final),line(partial)+line({...final,requestId:"other"}),
        line({...partial,text:"你好\u202e"})+line(final),line(partial)+line(final)+line(final),
        line(partial)+line({...final,reading:"a".repeat(4096)}),line(partial)+line({...final,extra:"x"})]) {
        await assert.rejects(send(async url=>response(url,data,mime)));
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
