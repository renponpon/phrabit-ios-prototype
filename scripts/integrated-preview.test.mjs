import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = path => readFileSync(new URL("../native/ios/" + path, import.meta.url), "utf8");
const swift = read("TextPilot/IntegratedPreview.swift");
const script = swift.match(/static let handoff = #"""\r?\n([\s\S]*?)"""#/)[1];
const AsyncFunction = (async () => {}).constructor;
const invoke = new AsyncFunction("window", "document", "location", "expected", "routed", "sample", script);
const expected = "https://phrabit-integration-preview-synthetic-renponpons-projects.vercel.app";

function screen() {
    const sent = [];
    const location = { origin: expected, pathname: "/" };
    const input = { value: "" };
    const control = { disabled: false, isConnected: true, getClientRects: () => [1], closest: () => null };
    const port = { async postMessage(message) { sent.push(message); } };
    const original = port.postMessage;
    const context = { action: "ready", id: "00112233-4455-4677-8899-aabbccddeeff", language: "ja" };
    const window = {
        webkit: { messageHandlers: { phrabitIntegrated: port, phrabitApp: { postMessage() {} } } },
        opened: 0,
        dispatchEvent(event) {
            assert.equal(event.type, "phrabit:iphone-open");
            this.opened++;
            if (location.pathname === "/") void port.postMessage(context);
        }
    };
    const document = {
        visibilityState: "visible",
        getElementById: id => id === "translation-input" ? input : null,
        querySelector: selector => selector.includes("simulation.js") || selector.includes("phrabit-input") ? control : null
    };
    const run = async (sample = true, routed = false) => {
        const status = await invoke(window, document, location, expected, routed, sample);
        assert.equal(port.postMessage, original);
        assert.ok(sent.every(message => ["ready", "start"].includes(message.action)));
        return status;
    };
    return { window, document, context, input, control, sent, location, run };
}

test("integration is opt-in at build time and never attaches a live service", () => {
    const app = read("TextPilot/DailyBeta.swift");
    assert.match(app, /#if PHRABIT_INTEGRATION_PREVIEW\s+WindowGroup \{ IntegratedPreviewScreen\(\)/);
    assert.match(swift, /TrialLaunch\.notification/);
    assert.match(swift, /let request = TrialLaunch\.take\(\)/);
    assert.match(swift, /request\.duration\(to: \.now\) < \.seconds\(5\)/);
    assert.match(swift, /websiteDataStore = \.nonPersistent\(\)/);
    assert.match(swift, /decideMediaCapturePermissionsFor origin: WKSecurityOrigin,\s+initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType\) async -> WKPermissionDecision \{ \.deny \}/);
    assert.doesNotMatch(swift, /TrialSession\(|IntegratedSession\(|TrialSpeech\(|IntegratedBridge\(|DailyConnection\(|URLSession|UserDefaults|\.click\(|\.submit\(/);
});

test("one visible Japanese home context receives a mock start, never a submission", async () => {
    const state = screen();
    assert.equal(await state.run(), "sample");
    assert.deepEqual(state.sent, [state.context, { action:"start", id:state.context.id, language:"ja" }]);
    for (const change of ["disabled", "draft", "language", "hidden", "busy"]) {
        const next = screen();
        if (change === "disabled") next.control.disabled = true;
        if (change === "draft") next.input.value = "下書き";
        if (change === "language") next.context.language = "zh";
        if (change === "hidden") next.document.visibilityState = "hidden";
        if (change === "busy") next.document.querySelector = () => true;
        assert.notEqual(await next.run(), "sample");
        assert.ok(next.sent.every(record => record.action === "ready"));
    }
    const off = screen();
    assert.equal(await off.run(false), "opened");
    assert.equal(off.window.opened, 1);
    assert.deepEqual(off.sent, [off.context]);
});

test("an authenticated launch routes from another tab once, then waits for a ready home", async () => {
    for (const path of ["/drill", "/library", "/conversation", "/learning"]) {
        const state = screen();
        state.location.pathname = path;
        assert.equal(await state.run(), "routing");
        assert.equal(await state.run(true, true), "routing");
        assert.equal(state.window.opened, 1);
        assert.equal(state.sent.length, 0);
        state.location.pathname = "/";
        assert.equal(await state.run(true, true), "sample");
        assert.equal(state.sent.filter(message => message.action === "start").length, 1);
    }
});

test("login, other sites, changed document, missing readiness and interrupted handoff cannot trigger a start", async () => {
    for (const overrides of [{origin:"https://vercel.com"}, {origin:expected+".invalid"}, {pathname:"/login"}, {hash:"#test"}, {search:"?x=1"}]) {
        const state = screen();
        Object.assign(state.location, overrides);
        assert.equal(await state.run(), "blocked");
        assert.equal(state.window.opened, 0);
    }
    const missing = screen();
    missing.document.querySelector = () => null;
    assert.equal(await missing.run(), "blocked");
    const notReady = screen();
    notReady.window.dispatchEvent = () => {};
    assert.equal(await notReady.run(), "waiting");
    const interrupted = screen();
    const dispatch = interrupted.window.dispatchEvent.bind(interrupted.window);
    interrupted.window.dispatchEvent = event => {
        dispatch(event);
        interrupted.document.visibilityState = "hidden";
    };
    assert.equal(await interrupted.run(), "opened");
    assert.deepEqual(interrupted.sent, [interrupted.context]);
});
