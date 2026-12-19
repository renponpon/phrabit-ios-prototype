import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = name => readFileSync(new URL("../native/ios/OfflineTrial/" + name + ".swift", import.meta.url), "utf8");
const session = read("TrialSession");
const speech = read("TrialSpeech");
const screen = read("TrialScreen");

function ordered(source, ...steps) {
    let offset = 0;
    for (const step of steps) {
        const position = source.indexOf(step, offset);
        assert.notEqual(position, -1, "Missing or out of order: " + step);
        offset = position + step.length;
    }
}

test("shortcut start requires authentication, a fresh single-use request and prior permission", () => {
    ordered(read("TrialShortcut"), ".requiresLocalDeviceAuthentication", "func perform()", "TrialLaunch.enqueue()");
    ordered(session, "enum TrialLaunch", "pending = ContinuousClock.now", "func take()", "defer { clear() }",
        "pending.duration(to: ContinuousClock.now) <= .seconds(5)", "return pending");
    ordered(session, "func handleShortcut()", "guard !checkOnly, active, let request = TrialLaunch.take(), idle, presented == nil",
        "guard settings.bool(forKey: TrialLaunch.optIn), speech.hasPermission", "return", "beginVoice(shortcut: request");
    assert.match(session, /func beginVoice\(\) \{\s+beginVoice\(shortcut: nil, accepted: \.now\)/);
});

test("daily deck reads require a result or study tab and never start during microphone setup", () => {
    ordered(session, "private func restoreDeck()", "#if PHRABIT_DAILY_BETA",
        "guard !checkOnly, active, idle, tab != .home || answer != nil else { return }", "#endif",
        "guard deck == nil, !readingDeck", "Task.detached(priority: .utility)", "TrialDeck.read(");
    assert.equal(session.match(/TrialDeck\.read\(/g)?.length, 1);
    ordered(session, "func changeTab(", "restoreDeck()", "func selectExample(", "restoreDeck()",
        "private func complete(", "phase = .idle", "restoreDeck()");
});

test("daily measurement brackets checks and capture, before device preparation or translation warmup", () => {
    ordered(speech, "func begin()", "TrialSpeechAnalysis.installedModule", "guard hasPermission",
        "guard UIApplication.shared.applicationState == .active", "#if PHRABIT_DAILY_BETA",
        "captureSetupStarted = .now", "#endif", "try capture.startStream(");
    const start = session.slice(session.indexOf("private func beginVoice("), session.indexOf("func finishVoice("));
    const beforeRecording = start.slice(0, start.indexOf("phase = .recording"));
    assert.doesNotMatch(beforeRecording, /prepareDevice|translator\.|restoreDeck/);
    ordered(start, "guard active, idle", "let checking = ContinuousClock.now", "try await speech.begin()",
        "try check(ticket)", "guard active", "let recording = ContinuousClock.now", "phase = .recording",
        "if !checkOnly", "TrialStartWait(", "daily?.prepareDevice()", "translator.warmIfInstalled");
    assert.doesNotMatch(start, /sendDaily|\.translate\(|\.set\(|print\(|UserDefaults|URLSession/);
    ordered(screen, "model.shortcutWait", "model.manualWait", "ショートカット（認証後）", "アプリ内の音声ボタン",
        "認証・受け取りまでの時間は含みません");
});

test("only the distinct Terra button can send, not speech, local actions or reconnect", () => {
    const primary = screen.slice(screen.indexOf("private var terraAction:"), screen.indexOf("private var deviceAction:"));
    const local = screen.slice(screen.indexOf("private var deviceAction:"), screen.indexOf("private func action("));
    assert.equal(screen.match(/model\.sendDaily\(\)/g)?.length, 1);
    ordered(primary, "Button {", "model.sendDaily()", "Terraで翻訳（OpenAIに送信）", ".disabled(!model.usesDaily");
    ordered(local, "model.restoreTerra()", "端末内翻訳", "model.submit()", "model.resolveRecognition(");
    assert.doesNotMatch(local, /model\.sendDaily/);
    assert.equal(session.match(/sendDaily\(/g)?.length, 1);
    ordered(session, "func setOffline(", "guard value else { return }", "if onlineInFlight", "cancel(",
        "func sendDaily()", "usesDaily", "dailyRestriction == nil", "guard usesDaily", "lastSent = source",
        "let reply = try await daily.translate(source)");
});

test("only final recognition segments supply local alternatives", () => {
    ordered(speech, "where result.isFinal", "#if PHRABIT_DAILY_BETA", "result.alternatives.dropFirst()",
        "transcript.append", "#if PHRABIT_DAILY_BETA", "preset: .transcriptionWithAlternatives");
    const voice = session.slice(session.indexOf("func finishVoice("), session.indexOf("func submit()"));
    ordered(voice, "recognizeTranscript()", "try check(ticket)", "TrialRecognitionHints.suggestion",
        "input = clean", "recognitionSuggestion = suggestion", "recognitionAlternatives =", "return");
    assert.doesNotMatch(voice, /sendDaily|daily\.translate|UserDefaults|\.set\(|print\(/);
});
