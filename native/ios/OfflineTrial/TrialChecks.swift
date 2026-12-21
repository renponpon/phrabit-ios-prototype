import Foundation
import CryptoKit
import SwiftUI

@MainActor
private final class TrialFakeVoice: TrialVoiceInput {
    var hasPermission = true
    #if PHRABIT_DAILY_BETA
    private(set) var captureSetupStarted: ContinuousClock.Instant?
    var alternatives: [String] = []
    func recognizeTranscript() async throws -> TrialTranscript {
        let text = try await recognize()
        return TrialTranscript(text: text, alternatives: alternatives)
    }
    #endif
    var active = false
    var starts = 0
    var preparations = 0
    var transcript = "こんにちは"
    var late: CheckedContinuation<String, Never>?
    var delay = false

    func prepare() async throws { preparations += 1 }
    func begin() async throws {
        guard hasPermission else { throw TrialSpeechIssue.denied }
        precondition(!active)
        #if PHRABIT_DAILY_BETA
        captureSetupStarted = .now
        #endif
        starts += 1
        active = true
    }

    func discard() { active = false }

    func recognize() async throws -> String {
        precondition(active)
        active = false
        if delay { return await withCheckedContinuation { late = $0 } }
        return transcript
    }
}

@MainActor
private final class TrialFakeTranslator: TrialTranslation {
    var installed = true
    var inputs: [String] = []
    var checked: [LabTarget] = []
    var output = "Hello!"

    func status(_ target: LabTarget) async throws -> LabAvailability {
        checked.append(target)
        return installed ? .installed : .missing
    }
    func warmIfInstalled(_ target: LabTarget) async {}
    func reset() {}
    func translate(_ text: String, target: LabTarget) async throws -> String {
        guard installed else { throw TrialIssue.missing }
        inputs.append(text)
        return output
    }
}

@MainActor
private final class TrialFakeService: TrialTextService {
    enum Mode { case success, failure, unrelated, delayed }
    var mode: Mode = .success
    var access = TrialTextAccess(textConsent: true, deviceVerified: true, regionAllowed: true, ageAllowed: true, connected: true)
    var requests: [TrialTextRequest] = []
    var cancelled = false

    func translate(_ request: TrialTextRequest) async throws -> TrialTextResult {
        requests.append(request)
        if mode == .failure { throw TrialIssue.unavailable }
        if mode == .delayed {
            defer { cancelled = Task.isCancelled }
            try await Task.sleep(for: .seconds(30))
        }
        return TrialTextResult(requestId: mode == .unrelated ? "wrong" : request.requestId,
                               text: "你好！", reading: "nǐ hǎo")
    }
}

@main
@MainActor
struct TrialChecks {
    private static func eventually(_ ready: @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Trial simulation timeout")
    }

    private static func checkTravel(_ rules: TrialRules) throws {
        let source = "母が弟を学校まで迎えに行きました。"
        var answer = try rules.review(source, language: "zh", translation: "妈妈去接弟弟去学校了。")
        precondition(!answer.confirmed && !answer.originalAllowed)
        answer.choose(0)
        precondition(!answer.confirmed && (try? rules.phrase(answer)) == nil)
        answer.choose(1)
        let fixed = try rules.phrase(answer)
        precondition(fixed.text == "妈妈去学校接弟弟了。" && fixed.reading == "mā ma qù xué xiào jiē dì di le.")
        let initial = try rules.review(source, language: "zh", translation: fixed.text)
        precondition(initial.confirmed)
        var reversed = try rules.review("空港から駅まで歩きます。", language: "en", translation: "I walk from the station to the airport.")
        reversed.choose(0)
        reversed.choose(1)
        precondition(!reversed.confirmed && (try? rules.phrase(reversed)) == nil)
    }

    private static func checkMeasurement(_ rules: TrialRules, resources: URL, directory: URL, settings: UserDefaults) async throws {
        let samples = try TrialSample.load(directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        let prompts = TrialSample.voiceIDs.compactMap { id in samples.first { $0.id == id } }
        precondition(prompts.map(\.language) == ["en", "zh", "traditional"])
        let prompt = prompts[0]
        let reference = try rules.review(prompt.source, language: prompt.language, translation: "Reference")
        let row = try TrialObservation(prompt, answer: reference, elapsedMs: 40)
        let rows = samples.enumerated().map { index, item in
            if item.id == prompt.id { return row }
            if index <= 1 || item.language != samples[index - 1].language {
                return TrialObservation(item, failure: "missing", elapsedMs: 12)
            }
            return TrialObservation(item, failure: "skipped")
        }
        precondition((try? TrialMeasurement(rows: Array(rows.dropLast()), voice: nil)) == nil)
        precondition((try? TrialObservation(prompts[1], answer: reference, elapsedMs: 1)) == nil)
        let unknown = TrialVoiceScore(failed: samples[24], at: .microphone)
        precondition((try? TrialMeasurement(rows: rows, voice: [unknown])) == nil)
        let noVoice = try JSONEncoder().encode(TrialMeasurement(rows: rows, voice: nil))
        precondition(!String(decoding: noVoice, as: UTF8.self).contains("\"voice\""))
        let mic = TrialFakeVoice()
        let translator = TrialFakeTranslator()
        let previousTarget = settings.string(forKey: "OfflineTrial.target")
        let model = TrialSession(directory: directory, resources: resources, translator: translator, speech: mic,
                                 settings: settings, checkOnly: true)
        var scores: [TrialVoiceScore] = []
        var connected = true
        @MainActor func attempt() {
            model.measure(prompt, reference: row, offline: { !connected }, record: { scores.append($0) })
        }
        model.scene(.active)
        TrialLaunch.enqueue()
        model.handleShortcut()
        TrialLaunch.clear()
        model.beginVoice()
        attempt()
        precondition(mic.starts == 0 && model.idle && model.deck == nil)
        connected = false
        attempt()
        try await eventually { model.phase == .recording }
        model.scene(.background)
        precondition(!mic.active && model.input.isEmpty && model.answer == nil && scores.isEmpty)
        model.scene(.active)
        attempt()
        try await eventually { model.phase == .recording }
        connected = true
        model.finishVoice()
        try await eventually { model.idle }
        precondition(!mic.active && translator.inputs.isEmpty && scores.isEmpty)
        connected = false
        mic.transcript = " " + prompt.source + "。"
        translator.output = "Reference"
        attempt()
        attempt()
        try await eventually { model.phase == .recording }
        model.finishVoice(automatic: true)
        try await eventually { model.idle }
        precondition(scores.count == 1 && scores[0].matchesPrompt == true && scores[0].matchesTranslation == true)
        precondition(scores[0].automaticStop == true && scores[0].times != nil && scores[0].matchesReading == nil)
        mic.transcript = "絶対に書き出さない認識文"
        translator.output = "PRIVATE AUDIO DERIVATIVE"
        attempt()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(scores.count == 2 && scores[1].matchesPrompt == false && scores[1].matchesTranslation == nil)
        model.save()
        model.clearMeasurement()
        precondition(model.answer == nil && model.input.isEmpty && model.deck == nil)
        mic.hasPermission = false
        attempt()
        try await eventually { model.idle }
        precondition(scores.count == 3 && scores[2].matchesPrompt == nil && scores[2].times == nil)
        precondition(scores[2].failure == .microphone)
        precondition((try? TrialMeasurement(rows: rows, voice: scores + scores)) == nil)
        let data = try JSONEncoder().encode(TrialMeasurement(rows: rows, voice: scores))
        let json = String(decoding: data, as: UTF8.self)
        precondition(json.contains("phrabit-recheck-1") && json.contains("matchesPrompt"))
        precondition(!json.contains(mic.transcript) && !json.contains(translator.output))
        let chinese = prompts[1]
        guard let failedRow = rows.first(where: { $0.id == chinese.id }) else { preconditionFailure("Missing sample") }
        mic.hasPermission = true
        mic.transcript = " "
        model.measure(chinese, reference: failedRow, offline: { true }, record: { scores.append($0) })
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(scores.last?.failure == .recognition && model.input.isEmpty)
        mic.transcript = chinese.source
        translator.installed = false
        model.measure(chinese, reference: failedRow, offline: { true }, record: { scores.append($0) })
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(scores.last?.failure == .translation && model.input.isEmpty)
        translator.installed = true
        for sample in prompts.dropFirst() {
            let output = sample.id == chinese.id ? "妈妈去接弟弟去学校了。" : "試譯。"
            let fixed = try rules.review(sample.source, language: sample.language, translation: output)
            let control = try TrialObservation(sample, answer: fixed, elapsedMs: 30)
            mic.transcript = sample.source
            translator.output = output
            model.measure(sample, reference: control, offline: { true }, record: { scores.append($0) })
            try await eventually { model.phase == .recording }
            model.finishVoice()
            try await eventually { model.idle }
            guard let score = scores.last else { preconditionFailure("No voice comparison") }
            precondition(score.id == sample.id && score.matchesPrompt == true && score.matchesTranslation == true)
            precondition(score.readingAvailable == (fixed.reading != nil))
            if fixed.reading != nil { precondition(score.matchesReading == true) }
            if sample.id == chinese.id {
                precondition(score.needsReview == true && model.answer?.originalAllowed == false)
                model.choose(1)
                precondition(model.answer?.text == "妈妈去学校接弟弟了。" && scores.last?.needsReview == true)
            }
            model.clearMeasurement()
            precondition(model.input.isEmpty && model.answer == nil && model.deck == nil)
        }
        precondition(settings.string(forKey: "OfflineTrial.target") == previousTarget)
    }

    #if PHRABIT_DAILY_BETA
    private static func checkDailyReadings(_ rules: TrialRules) throws {
        for (source, text, expected) in [
            ("この棚の5段目は空いています。", "这个架子第５层空着。", "dì wǔ céng kòng zhe"),
            ("借りた雨傘を受付まで返却してください。", "请把借的雨伞还给接待处。", "huán gěi jiē dài chù"),
            ("この席はまだ空いていますか。", "这个座位还空着吗？", "hái kòng zhe"),
            ("この本をフロントに返してください。", "请把书还到前台。", "huán dào qián tái")
        ] {
            let answer = try rules.review(source, language: "zh", translation: text)
            let saved = try rules.phrase(answer)
            precondition(saved.text == text && saved.reading?.contains(expected) == true)
        }
    }

    @MainActor
    private final class DailyMock: DailyTransport {
        var prepared = 0
        var closed = false
        var requests: [String] = []
        var delayAuthorization = false
        var authorizing = false
        var wait = false
        var reject = false
        var blocked = false
        var reply = (text: "请再给我一点水。", reading: "Qǐng zài gěi wǒ yī diǎn shuǐ.")
        func prepareDevice() { prepared += 1 }
        func invalidate() {}
        func close() { closed = true }

        func translate(_ text: String) async throws -> TrialTextResult {
            precondition(!closed)
            if blocked { throw DailyPreparationIssue.closed }
            if delayAuthorization {
                authorizing = true
                defer { authorizing = false }
                try await Task.sleep(for: .seconds(30))
            }
            requests.append(text)
            if wait { try await Task.sleep(for: .seconds(30)) }
            if reject { throw VoiceDeliveryIssue.quality }
            let nonce = String(repeating: "a", count: 64)
            let identifier = UUID().uuidString.lowercased()
            let response = reply
            let gateway = TrialTextGateway(challenge: { _ in throw TrialIssue.unavailable },
                sign: { digest in precondition(digest.count == 32); return Data([1]) },
                deliver: { body, challenge, signature in
                    let fields = try JSONDecoder().decode([String:String].self, from: body)
                    precondition(fields == ["text":text, "language":"zh", "requestId":identifier])
                    precondition(challenge == nonce && signature == "AQ==")
                    return try JSONEncoder().encode(["requestId":identifier, "text":response.text,
                                                     "reading":response.reading])
                })
            let service = TrialVerifiedTextService(gateway: gateway) {
                TrialTextAccess(textConsent: true, deviceVerified: true, regionAllowed: true, ageAllowed: true, connected: true)
            }
            let ticket = PilotTicket(status: "verified", requestId: identifier, nonce: nonce)
            let request = try service.prepare(ticket, started: ContinuousClock.now, text: text)
            let result = try await service.translate(request)
            let replay = try? await service.translate(request)
            precondition(replay == nil)
            return result
        }
    }

    private static func checkDailyStart(directory: URL, settings: UserDefaults) async throws {
        let origin = ContinuousClock.now
        let accepted = origin.advanced(by: .milliseconds(81))
        let checking = accepted.advanced(by: .milliseconds(3))
        let configuring = checking.advanced(by: .milliseconds(25))
        let recording = configuring.advanced(by: .milliseconds(42))
        let quick = TrialStartWait(shortcut: origin, accepted: accepted, checking: checking,
                                   configuring: configuring, recording: recording)
        precondition(quick?.handoffMs == 81 && quick?.dispatchMs == 3 && quick?.checksMs == 25)
        precondition(quick?.captureMs == 42 && quick?.totalMs == 151)
        let manual = TrialStartWait(shortcut: nil, accepted: accepted, checking: checking,
                                    configuring: configuring, recording: recording)
        precondition(manual?.handoffMs == nil && manual?.totalMs == 70)
        precondition(TrialStartWait(shortcut: origin, accepted: accepted, checking: checking,
                                     configuring: origin, recording: recording) == nil)

        let mic = TrialFakeVoice()
        let model = TrialSession(directory: directory, resources: nil, translator: TrialFakeTranslator(),
                                 speech: mic, settings: settings)
        settings.set(true, forKey: TrialLaunch.optIn)
        defer { settings.removeObject(forKey: TrialLaunch.optIn) }
        TrialLaunch.enqueue()
        model.handleShortcut()
        precondition(model.idle && mic.starts == 0)
        model.scene(.active)
        precondition(model.phase == .starting && !model.readingDeck && model.shortcutWait == nil)
        model.scene(.background)
        model.scene(.active)
        precondition(model.idle && model.shortcutWait == nil && !model.readingDeck)
        TrialLaunch.enqueue()
        model.handleShortcut()
        model.handleShortcut()
        try await eventually { model.phase == .recording }
        precondition(mic.starts == 1 && model.shortcutWait?.handoffMs != nil && model.manualWait == nil)
        precondition(model.deck == nil && !model.readingDeck)
        model.cancel()
        model.changeTab(.practice)
        precondition(model.readingDeck)
        try await eventually { model.deck != nil }
        precondition(!mic.active && !model.readingDeck)
    }

    private static func checkSpokenInvitation(resources: URL, directory: URL, settings: UserDefaults) async throws {
        let mic = TrialFakeVoice()
        let apple = TrialFakeTranslator()
        let remote = DailyMock()
        let model = TrialSession(directory: directory, resources: resources, translator: apple, speech: mic, settings: settings)
        model.scene(.active)
        model.changeLanguage(.zh)
        precondition(model.attachDaily(remote))
        let intended = "今日は遠慮しておくけど、また誘ってね。"
        mic.transcript = "今日は遠慮しておくけど、また誘ってね？"
        mic.alternatives = [intended, "今日は遠慮しておくけどまた誘ってね"]
        remote.reply = ("今天我先不去了，不过下次再叫我吧。", "jīn tiān wǒ xiān bú qù le, bú guò xià cì zài jiào wǒ ba.")
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.input == mic.transcript && model.recognitionAlternatives == [intended])
        model.chooseTranscript(intended)
        precondition(model.input == intended && remote.requests.isEmpty && apple.inputs.isEmpty)
        model.sendDaily()
        try await eventually { model.idle && model.deck != nil }
        precondition(model.answer?.confirmed == true && model.answer?.reading == remote.reply.reading)
        apple.output = "今天我先不去了，不过下次我再叫你吧。"
        model.submit()
        try await eventually { model.idle }
        precondition(model.answer?.confirmed == false && model.canRestoreTerra)
        model.save()
        precondition(model.deck?.cards.isEmpty == true)
        model.restoreTerra()
        model.sendDaily()
        precondition(model.answer?.confirmed == true && model.answer?.text == remote.reply.text)
        model.save()
        precondition(model.deck?.cards.first?.phrase.source == intended && remote.requests == [intended])
        precondition(model.deck?.cards.first?.phrase.reading == remote.reply.reading)
        model.disconnectDaily()
    }

    private static func checkDailyRoutes(resources: URL, directory: URL, settings: UserDefaults) async throws {
        let mic = TrialFakeVoice()
        let apple = TrialFakeTranslator()
        let remote = DailyMock()
        let model = TrialSession(directory: directory, resources: resources, translator: apple, speech: mic, settings: settings)
        model.scene(.active)
        model.changeLanguage(.zh)
        precondition(!model.usesDaily && model.connectionTitle == "端末内")
        mic.transcript = "帰る前に借りた高さを受付に返してね。"
        let umbrella = "帰る前に借りた傘を受付に返してね。"
        mic.alternatives = []
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice(automatic: true)
        try await eventually { model.idle }
        precondition(model.input == mic.transcript && model.recognitionSuggestion == umbrella)
        model.submit()
        precondition(model.idle && apple.inputs.isEmpty && model.answer == nil)
        precondition(model.attachDaily(remote) && model.usesDaily && model.connectionTitle == "Terra")
        model.sendDaily()
        precondition(model.idle && remote.requests.isEmpty && model.recognitionSuggestion == umbrella)
        model.resolveRecognition(useSuggestion: true)
        precondition(model.input == umbrella && remote.requests.isEmpty && apple.inputs.isEmpty)
        mic.transcript = "昨日借りた高傘をフロントに返します。"
        let corrected = "昨日借りた傘をフロントに返します。"
        let alternative = "昨日借りた日傘をフロントに返します。"
        mic.alternatives = [corrected, "昨日借りた傘を、フロントに返します", alternative]
        for accept in [false, true] {
            model.beginVoice()
            try await eventually { model.phase == .recording }
            model.finishVoice()
            try await eventually { model.idle }
            precondition(model.input == mic.transcript && model.recognitionSuggestion == corrected)
            precondition(model.recognitionAlternatives == [alternative])
            model.sendDaily()
            model.submit()
            precondition(model.idle && remote.requests.isEmpty && apple.inputs.isEmpty)
            model.changeLanguage(.traditional)
            precondition(!model.usesDaily && model.recognitionSuggestion == corrected)
            model.changeLanguage(.zh)
            model.resolveRecognition(useSuggestion: accept)
            precondition(model.recognitionSuggestion == nil && model.recognitionAlternatives.isEmpty)
            precondition(model.input == (accept ? corrected : mic.transcript) && remote.requests.isEmpty)
        }
        mic.transcript = "水をもう少し"
        let revised = "水をもう少しください。"
        mic.alternatives = ["水を、もう少し。", revised, "水をもう少しください"]
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        model.chooseTranscript("候補にない文")
        precondition(model.input == mic.transcript)
        model.chooseTranscript(revised)
        precondition(model.input == revised && remote.requests.isEmpty && model.recognitionAlternatives.isEmpty)
        model.sendDaily()
        try await eventually { model.idle }
        precondition(remote.requests == [revised] && model.alreadySent && model.resultRoute == "Terra")
        model.setOffline(true)
        precondition(!model.usesDaily && model.connectionTitle == "オフライン")
        apple.installed = false
        model.submit()
        try await eventually { model.idle }
        precondition(model.needsSetup && model.answer?.text == "请再给我一点水。")
        apple.installed = true
        apple.output = "请多给我一点水。"
        model.submit()
        try await eventually { model.idle }
        precondition(apple.inputs == [revised] && model.canRestoreTerra && model.resultRoute == "端末内")
        model.restoreTerra()
        precondition(model.answer?.text == "请再给我一点水。" && model.resultRoute == "Terra")
        model.submit()
        try await eventually { model.idle }
        precondition(model.canRestoreTerra)
        model.edit("海が見える部屋ですか？")
        model.restoreTerra()
        model.sendDaily()
        precondition(!model.canRestoreTerra && model.answer == nil && model.idle)
        let preparations = remote.prepared
        mic.transcript = "駅はどこですか？"
        mic.alternatives = []
        apple.output = "车站在哪里？"
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.answer?.source == mic.transcript && model.resultRoute == "端末内")
        model.setOffline(false)
        precondition(model.usesDaily && remote.prepared == preparations && remote.requests == [revised])
        model.changeLanguage(.en)
        model.sendDaily()
        precondition(model.idle && !model.usesDaily && model.connectionTitle == "端末内")
        model.changeLanguage(.zh)
        model.edit(mic.transcript)
        model.sendDaily()
        model.setOffline(true)
        try await eventually { model.idle }
        precondition(remote.requests == [revised] && model.message.contains("未送信"))
        model.setOffline(false)
        remote.delayAuthorization = true
        model.sendDaily()
        try await eventually { remote.authorizing }
        model.setOffline(true)
        model.setOffline(false)
        try await eventually { !remote.authorizing }
        model.sendDaily()
        precondition(model.idle && model.alreadySent && remote.requests == [revised])
        precondition(model.message.contains("自動再送はしません"))
        model.disconnectDaily()
    }

    private static func checkDaily(resources: URL, directory: URL, settings: UserDefaults) async throws {
        let mic = TrialFakeVoice()
        let apple = TrialFakeTranslator()
        let remote = DailyMock()
        let model = TrialSession(directory: directory, resources: resources, translator: apple, speech: mic, settings: settings)
        precondition(!model.attachDaily(remote))
        model.scene(.active)
        precondition(model.deck == nil && !model.readingDeck && mic.starts == 0)
        model.changeLanguage(.zh)
        model.edit("本人が書いた下書き")
        model.sendDaily()
        precondition(remote.requests.isEmpty && model.attachDaily(remote))
        model.beginVoice()
        precondition(remote.prepared == 0 && model.manualWait == nil && !model.readingDeck)
        try await eventually { model.phase == .recording }
        let manual = model.manualWait
        precondition(manual != nil && manual?.handoffMs == nil && model.shortcutWait == nil)
        model.cancel()
        precondition(model.input == "本人が書いた下書き" && remote.requests.isEmpty)
        settings.set(true, forKey: TrialLaunch.optIn)
        defer { settings.removeObject(forKey: TrialLaunch.optIn) }
        model.changeTab(.library)
        try await eventually { model.deck != nil }
        mic.transcript = "水をもう少し"
        TrialLaunch.enqueue()
        model.handleShortcut()
        try await eventually { model.phase == .recording }
        model.finishVoice(automatic: true)
        try await eventually { model.idle }
        precondition(model.tab == .home && model.input == mic.transcript && model.automaticStop)
        precondition(model.shortcutWait?.handoffMs != nil && model.manualWait == manual)
        precondition(remote.prepared == 2 && remote.requests.isEmpty && apple.inputs.isEmpty)
        let edited = "水をもう少しください。"
        model.edit(edited)
        model.sendDaily()
        model.sendDaily()
        try await eventually { model.idle }
        precondition(remote.requests == [edited] && model.answer?.text == "请再给我一点水。")
        precondition(model.resultRoute == "Terra" && model.answer?.reading?.isEmpty == false)
        model.sendDaily()
        model.save()
        model.changeTab(.library)
        guard let card = model.deck?.cards.first else { preconditionFailure("missing card") }
        precondition(card.phrase.source == edited)
        model.changeTab(.practice)
        model.grade(card.id, .good)
        let restored = try TrialDeck.read(directory: directory)
        precondition(restored.cards.count == 1 && restored.studyDays.count == 1)
        model.changeTab(.home)
        for invalid in ["暗証番号", "番号０９０ １２３４", "連絡先@example.org", String(repeating: "あ", count: 49)] {
            model.edit(invalid)
            model.sendDaily()
            precondition(model.idle && model.dailyRestriction != nil)
        }
        model.edit("お箸をもう１膳いただけますか？")
        model.sendDaily()
        try await eventually { model.idle }
        precondition(model.answer?.confirmed == true && remote.requests == [edited])
        model.edit("窓を開けないでください。")
        remote.blocked = true
        model.sendDaily()
        try await eventually { model.idle }
        precondition(remote.requests == [edited] && model.message.contains("未送信") && model.dailyRestriction == nil)
        remote.blocked = false
        remote.reject = true
        model.sendDaily()
        try await eventually { model.idle }
        precondition(remote.requests.count == 2 && model.answer == nil && model.message.contains("品質"))
        model.sendDaily()
        precondition(model.idle && remote.requests.count == 2)
        model.edit("海が見える部屋ですか？")
        remote.wait = true
        model.sendDaily()
        try await eventually { remote.requests.count == 3 }
        model.scene(.background)
        model.scene(.active)
        precondition(model.idle && model.answer == nil && !model.onlineInFlight)
        model.disconnectDaily()
        precondition(remote.closed && !model.connectedDaily && remote.requests.count == 3)
        apple.output = "可以看到海吗？"
        model.submit()
        try await eventually { model.idle }
        precondition(apple.inputs == ["海が見える部屋ですか？"] && remote.requests.count == 3)
    }
    #else
    private static func checkGateway() async throws {
        for invalidHost in ["localhost", "phrabit.com", "https://example.invalid",
                            "phrabit-text-pilot-abcdef-demo.vercel.app.example.invalid"] {
            let refused = try? TrialTextGateway.pilot(host: invalidHost, sign: { _ in throw TrialIssue.unavailable })
            precondition(refused == nil)
        }
        _ = try TrialTextGateway.pilot(host: "phrabit-text-pilot-abcdef-demo.vercel.app",
                                       sign: { _ in throw TrialIssue.unavailable })
        var approved = true
        var revokeOnSign = false
        var badNonce = false
        var challenges = 0
        var deliveries = 0
        var signed: Data?
        let request = TrialTextRequest(text: "こんにちは", language: "zh")
        let challenge = String(repeating: "ab", count: 32)
        let gateway = TrialTextGateway(challenge: { id in
            challenges += 1
            precondition(id == request.requestId)
            return badNonce ? "invalid" : challenge
        }, sign: { hash in
            signed = hash
            if revokeOnSign { approved = false }
            return Data([1, 2, 3])
        }, deliver: { body, nonce, proof in
            deliveries += 1
            precondition(nonce == challenge && proof == "AQID")
            let json = try JSONDecoder().decode([String:String].self, from: body)
            precondition(json == ["requestId": request.requestId, "text": "こんにちは", "language": "zh"])
            let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            let payload = "phrabit-owner-text-v1\nPOST\n/api/beta/translate\n\(request.requestId)\n\(nonce)\n\(digest)"
            precondition(signed == Data(SHA256.hash(data: Data(payload.utf8))))
            return try JSONEncoder().encode(["requestId": request.requestId, "text": "你好！", "reading": "nǐ hǎo"])
        })
        let service = TrialVerifiedTextService(gateway: gateway) {
            TrialTextAccess(textConsent: approved, deviceVerified: true, regionAllowed: true, ageAllowed: true, connected: true)
        }
        let answer = try await service.translate(request)
        precondition(answer.text == "你好！" && deliveries == 1)
        revokeOnSign = true
        let revoked = try? await service.translate(request)
        precondition(revoked == nil && deliveries == 1)
        let refused = try? await service.translate(request)
        precondition(refused == nil && challenges == 2)
        badNonce = true
        approved = true
        signed = nil
        let malformed = try? await service.translate(request)
        precondition(malformed == nil && deliveries == 1 && signed == nil)
        precondition(!TrialTextResult(requestId: "sample", text: "こんにちは", reading: nil).isValid(for: "zh"))
        precondition(!TrialTextResult(requestId: "sample", text: "你好", reading: "nǐ\nhǎo").isValid(for: "zh"))
        precondition(!TrialTextResult(requestId: "sample", text: "你好", reading: nil).isValid(for: "en"))
    }

    #endif
    private static func checkRouting(resources: URL, directory: URL, settings: UserDefaults) async throws {
        let service = TrialFakeService()
        let apple = TrialFakeTranslator()
        let mic = TrialFakeVoice()
        let session = TrialSession(directory: directory, resources: resources, translator: apple,
                                   speech: mic, settings: settings, textService: service)
        session.scene(.active)
        try await eventually { !session.readingDeck }
        session.changeLanguage(.zh)
        apple.installed = false
        session.edit("お箸をもう１膳いただけますか？")
        session.submit()
        try await eventually { session.idle && !session.readingDeck }
        precondition(session.answer?.confirmed == true && session.answer?.text == "可以再给我一双筷子吗？")
        precondition(session.answer?.reading == "kě yǐ zài gěi wǒ yì shuāng kuài zi ma")
        session.save()
        precondition(session.deck?.cards.first?.phrase.note.confidence == .matched)
        mic.transcript = "今日は遠慮しておきます。"
        session.beginVoice()
        try await eventually { session.phase == .recording }
        session.finishVoice()
        try await eventually { session.idle }
        precondition(session.answer?.text == "今天我就不了，谢谢。" && session.answer?.confirmed == true)
        session.save()
        let saved = try TrialDeck.read(directory: directory)
        precondition(saved.cards.count == 2 && saved.cards.first?.phrase.reading == "jīn tiān wǒ jiù bù le xiè xie")
        session.edit("結構です。")
        session.submit()
        try await eventually { session.idle }
        session.choose(0)
        session.save()
        precondition(session.answer?.confirmed == false && session.deck?.cards.count == 2)
        session.choose(1)
        precondition(session.answer?.text == "不用了，谢谢。")
        session.reconsider()
        precondition(session.answer?.confirmed == false)
        session.choose(2)
        precondition(session.answer?.text == "这样就可以了。")
        precondition(service.requests.isEmpty && apple.inputs.isEmpty)

        apple.installed = true
        apple.output = "您好！"
        let allowed = service.access
        precondition(!session.onlineEnabled && session.offersOnline)
        session.edit("こんにちは")
        session.submit()
        try await eventually { session.idle }
        precondition(session.answer?.text == apple.output && service.requests.isEmpty)
        session.enableOnline(true)
        mic.transcript = "音声の内容です"
        session.beginVoice()
        try await eventually { session.phase == .recording }
        session.finishVoice(automatic: true)
        try await eventually { session.idle }
        precondition(session.localInputOnly && session.resultRoute == "端末内")
        session.edit("音声の内容です。")
        session.submit()
        try await eventually { session.idle }
        precondition(service.requests.isEmpty && !session.manualOnline)
        session.edit("")
        session.edit("こんにちは")
        precondition(session.manualOnline && apple.inputs.count == 3)
        apple.inputs.removeAll()
        for missing in 0..<5 {
            service.access = TrialTextAccess(textConsent: missing != 0, deviceVerified: missing != 1,
                                           regionAllowed: missing != 2, ageAllowed: missing != 3, connected: missing != 4)
            session.submit()
            try await eventually { session.idle }
            precondition(session.answer?.text == apple.output && service.requests.isEmpty)
        }
        service.access = allowed
        session.submit()
        try await eventually { session.idle }
        precondition(session.answer?.text == "你好！" && session.answer?.reading == "nǐ hǎo")
        precondition(service.requests.count == 1 && apple.inputs.count == 5 && session.resultRoute == "Terra")
        for mode in [TrialFakeService.Mode.unrelated, .failure] {
            service.mode = mode
            session.submit()
            try await eventually { session.idle }
            precondition(session.answer?.text == apple.output && session.resultRoute == "端末内に切り替え")
        }
        service.mode = .delayed
        session.submit()
        try await eventually { service.requests.count == 4 }
        session.enableOnline(false)
        try await eventually { service.cancelled }
        precondition(session.answer == nil && apple.inputs.count == 7)
        session.enableOnline(true)
        session.scene(.background)
        precondition(!session.onlineEnabled && !session.manualOnline)
        precondition(Set(service.requests.map(\.requestId)).count == 4)
        precondition(service.requests.allSatisfy { $0.text == "こんにちは" && $0.language == "zh" })
        session.scene(.active)
        session.enableOnline(true)
        session.edit("今日は遠慮しておきます。")
        session.submit()
        try await eventually { session.idle }
        precondition(session.resultRoute == "端末内" && service.requests.count == 4)
        session.selectExample(session.examples()[0])
        precondition(!session.manualOnline && session.resultRoute == nil)
        session.submit()
        try await eventually { session.idle }
        precondition(service.requests.count == 4)
    }

    private static func checkStudyFlow(_ directory: URL, _ resources: URL, _ settings: UserDefaults) async throws {
        let voice = TrialFakeVoice()
        let translator = TrialFakeTranslator()
        let session = TrialSession(directory: directory, resources: resources, translator: translator,
                                   speech: voice, settings: settings)
        session.scene(.active)
        session.changeLanguage(.zh)
        let examples = session.examples()
        session.selectExample(examples[0])
        try await eventually { session.deck != nil }
        session.save()
        guard let older = session.savedCard else { preconditionFailure("First save failed") }
        session.selectExample(examples[1])
        session.save()
        session.save()
        guard let selected = session.savedCard else { preconditionFailure("Second save failed") }
        precondition(older.id != selected.id && session.deck?.cards.count == 2)
        session.practiceOne(older.id)
        precondition(session.tab == .home)
        session.practiceOne(selected.id)
        precondition(session.tab == .practice && session.practiceCard(at: Date())?.id == selected.id)
        precondition(!session.grade(older.id, .easy) && session.grade(selected.id, .good))
        precondition(!session.grade(selected.id, .retry) && session.practiceCard(at: Date()) == nil)
        let once = try TrialDeck.read(directory: directory)
        precondition(once.cards.first?.interval == 1 && once.studyDays.count == 1)
        precondition(once.next(language: "zh", now: Date())?.id == older.id)
        session.practiceOne(selected.id)
        precondition(session.extraPractice && !session.grade(selected.id, .easy))
        precondition(!session.finishExtra(older.id) && session.finishExtra(selected.id))
        precondition(!session.finishExtra(selected.id) && session.deck == once)
        session.continuePractice()
        precondition(session.practiceCard(at: Date())?.id == older.id)
        session.changeTab(.library)
        session.remove(selected.id)
        precondition(session.lastRemoval?.card.id == selected.id && session.deck?.cards.count == 1)
        session.undoRemoval()
        session.undoRemoval()
        let restored = try TrialDeck.read(directory: directory)
        precondition(restored == once && session.deck == once && session.lastRemoval == nil)
        session.practiceOne(selected.id)
        session.changeLanguage(.en)
        precondition(!session.extraPractice && !session.finishExtra(selected.id))
        session.changeLanguage(.zh)
        session.changeTab(.home)
        precondition(voice.starts == 0 && translator.inputs.isEmpty)
        let file = directory.appendingPathComponent("cards-v1.json")
        let valid = try Data(contentsOf: file)
        try Data("bad".utf8).write(to: file)
        session.selectExample(examples[2])
        session.save()
        precondition(session.deckNeedsReload && !session.isSaved && session.answer?.text == examples[2].text)
        let corrupt = try Data(contentsOf: file)
        precondition(corrupt == Data("bad".utf8))
        try valid.write(to: file)
        session.reloadDeck()
        try await eventually { !session.readingDeck }
        precondition(!session.deckNeedsReload && session.deck == once && !session.isSaved)
        session.save()
        precondition(session.isSaved && session.deck?.cards.count == 3)
        let missing = directory.appendingPathComponent("absent")
        precondition((try? TrialDeck.read(directory: missing, allowMissing: false)) == nil)
        precondition(voice.starts == 0 && translator.inputs.isEmpty)
    }

    private static func checkStudyCalendar(_ rules: TrialRules) throws {
        let phrase = TrialPhrase(source: "行かない。", language: "zh", text: "我不去。",
                                 reading: "wǒ bú qù.", note: .empty)
        let sunday = Date(timeIntervalSince1970: 1797778799)
        let monday = sunday.addingTimeInterval(1)
        var deck = TrialDeck()
        try deck.add(phrase, now: sunday)
        let card = deck.cards[0]
        precondition(card.matches("行か") && card.matches("我不") && card.matches("WO BU") && card.matches("buqu"))
        precondition(!card.matches("wo3") && !card.matches("hello"))
        deck.grade(card.id, .good, now: sunday)
        let schedule = deck.cards
        deck.practiceAgain(card.id, now: monday)
        deck.practiceAgain(card.id, now: monday)
        precondition(deck.studyDays.count == 2 && deck.consecutiveDays(at: monday) == 2 && deck.cards == schedule)
        precondition(deck.week(at: monday) == [true, false, false, false, false, false, false])
        precondition(deck.consecutiveDays(at: monday.addingTimeInterval(86400)) == 0)
        let spoken = try rules.review(phrase.source, language: "zh", translation: phrase.text, suppliedReading: "wǒ bù qù.")
        let saved = try rules.phrase(spoken)
        precondition(saved.reading == phrase.reading && saved.text == phrase.text)
    }

    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let resources = root.appendingPathComponent("Bundled", isDirectory: true)
        try manager.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for file in ["../OfflineLab/Quality.js", "Meaning.js", "StudyNotes.js"] {
            let path = URL(fileURLWithPath: file)
            try manager.copyItem(at: path, to: resources.appendingPathComponent(path.lastPathComponent))
        }
        let suite = "test.phrabit." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        let voice = TrialFakeVoice()
        let translation = TrialFakeTranslator()
        let directory = root.appendingPathComponent("App", isDirectory: true)
        let rules = try TrialRules(directory: resources)
        for target in LabTarget.allCases {
            let examples = try rules.examples(language: target.rawValue)
            precondition(examples.count == 9 && Set(examples.map(\.source)).count == examples.count)
            precondition(examples.allSatisfy { $0.note.confidence == .matched && ($0.reading == nil) == (target == .en) })
        }
        var unsafe = try rules.review("明日、何時に起こせばいい？", language: "zh", translation: "明天几点起床好呢？")
        unsafe.choose(0)
        precondition(!unsafe.confirmed && (try? rules.phrase(unsafe)) == nil)
        unsafe.choose(1)
        precondition(unsafe.confirmed && unsafe.text.contains("叫你") && unsafe.reading != nil)
        try checkTravel(rules)
        try checkStudyCalendar(rules)
        try await checkStudyFlow(root.appendingPathComponent("Study"), resources, settings)
        #if PHRABIT_DAILY_BETA
        try checkDailyReadings(rules)
        try await checkSpokenInvitation(resources: resources, directory: root.appendingPathComponent("Invitations"), settings: settings)
        try await checkDailyStart(directory: root.appendingPathComponent("DailyStart"), settings: settings)
        try await checkDaily(resources: resources, directory: root.appendingPathComponent("Daily"), settings: settings)
        try await checkDailyRoutes(resources: resources, directory: root.appendingPathComponent("DailyRoutes"), settings: settings)
        #else
        try await checkGateway()
        #endif
        try await checkRouting(resources: resources, directory: root.appendingPathComponent("Router"), settings: settings)
        try await checkMeasurement(rules, resources: resources, directory: directory, settings: settings)
        precondition(!manager.fileExists(atPath: directory.path))
        @MainActor func newSession() -> TrialSession {
            TrialSession(directory: directory, resources: resources, translator: translation, speech: voice, settings: settings)
        }
        let model = newSession()
        model.scene(.active)
        #if PHRABIT_DAILY_BETA
        precondition(model.deck == nil && !model.readingDeck && voice.starts == 0)
        #else
        try await eventually { !model.readingDeck }
        precondition(model.deck?.cards.isEmpty == true && voice.starts == 0)
        #endif
        guard let firstExample = model.examples().first else { preconditionFailure("Missing offline examples") }
        model.selectExample(firstExample)
        try await eventually { !model.readingDeck }
        precondition(model.answer?.text == firstExample.text && translation.inputs.isEmpty && voice.starts == 0)
        model.save()
        precondition(model.deck?.cards.first?.phrase == firstExample)
        model.changeTab(.library)
        if let exampleCard = model.deck?.cards.first { model.remove(exampleCard.id) }
        model.changeTab(.home)
        model.edit("")
        precondition(model.example == nil && model.answer == nil && model.deck?.cards.isEmpty == true)
        model.prepareLanguage(all: true)
        try await eventually { model.idle }
        precondition(translation.checked == [.en, .zh, .traditional] && voice.preparations == 1 && voice.starts == 0)
        model.prepareLanguage()
        try await eventually { model.idle }
        precondition(voice.preparations == 1 && voice.starts == 0)
        model.changeLanguage(.en)
        model.edit("書きかけ")
        TrialLaunch.enqueue()
        model.handleShortcut()
        precondition(model.idle && voice.starts == 0)
        settings.set(true, forKey: TrialLaunch.optIn)
        voice.hasPermission = false
        TrialLaunch.enqueue()
        model.handleShortcut()
        precondition(model.idle && voice.starts == 0)
        voice.hasPermission = true
        model.changeTab(.library)
        TrialLaunch.enqueue()
        model.handleShortcut()
        model.handleShortcut()
        try await eventually { model.phase == .recording }
        precondition(voice.starts == 1 && model.tab == .home && voice.active)
        model.cancel()
        precondition(!voice.active && model.input == "書きかけ")
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.scene(.background)
        model.scene(.active)
        precondition(model.idle && !voice.active && translation.inputs.isEmpty)
        voice.delay = true
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { voice.late != nil }
        model.changeTab(.library)
        voice.late?.resume(returning: "古い応答")
        voice.late = nil
        voice.delay = false
        await Task.yield()
        precondition(model.input == "書きかけ" && translation.inputs.isEmpty)
        model.changeTab(.home)
        translation.installed = false
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.input == "書きかけ" && model.answer == nil && model.message == TrialIssue.missing.rawValue)
        precondition(model.retryText == "こんにちは" && model.needsSetup)
        model.recoverText()
        precondition(model.input == "こんにちは" && model.retryText == nil)
        translation.installed = true
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice(automatic: true)
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.automaticStop && translation.inputs == ["こんにちは"])
        precondition(model.timing.contains("録音要求") && model.timing.contains("音声認識"))
        precondition(model.answer?.text == "Hello!" && model.answer?.reading == nil)
        translation.installed = false
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.automaticStop && model.answer?.text == "Hello!" && model.message == TrialIssue.missing.rawValue)
        translation.installed = true
        model.save()
        model.save()
        guard let first = model.deck?.cards.first else { preconditionFailure("Not saved") }
        precondition(model.deck?.cards.count == 1 && first.phrase.note.confidence == .matched)
        model.changeTab(.practice)
        model.grade(first.id, .good)
        model.grade(first.id, .easy)
        precondition(model.deck?.cards.first?.interval == 1 && model.deck?.studyDays.count == 1)
        precondition(model.deck?.week(at: Date()).filter({ $0 }).count == 1)
        let restored = newSession()
        restored.scene(.active)
        #if PHRABIT_DAILY_BETA
        restored.changeTab(.library)
        restored.changeTab(.home)
        #endif
        try await eventually { !restored.readingDeck }
        precondition(restored.deck == model.deck && restored.target == .en && restored.input.isEmpty)
        restored.edit("次の次で降ります。")
        translation.output = "I'll get off at the next stop."
        restored.submit()
        try await eventually { restored.idle }
        precondition(restored.answer?.confirmed == false)
        precondition(restored.timing.contains("翻訳・判定") && !restored.timing.contains("録音要求"))
        restored.save()
        restored.choose(99)
        restored.save()
        precondition(restored.deck?.cards.count == 1)
        restored.choose(1)
        restored.save()
        precondition(restored.deck?.cards.count == 2 && restored.deck?.cards.first?.phrase.text.contains("after next") == true)
        restored.changeLanguage(.zh)
        precondition(restored.answer == nil)
        translation.installed = false
        restored.submit()
        try await eventually { restored.idle }
        precondition(restored.message == TrialIssue.missing.rawValue && restored.answer == nil)
        restored.edit("こんにちは")
        translation.output = "你好！"
        translation.installed = true
        restored.submit()
        try await eventually { restored.idle }
        restored.save()
        guard let second = restored.deck?.cards.first else { preconditionFailure("No Chinese entry") }
        precondition(second.phrase.language == "zh" && second.phrase.note.confidence == .matched)
        restored.changeTab(.library)
        restored.remove(second.id)
        precondition(restored.deck?.cards.count == 2 && restored.deck?.studyDays.count == 1)
        model.changeTab(.library)
        model.remove(first.id)
        precondition(model.message == TrialIssue.persistence.rawValue)
        let intact = try TrialDeck.read(directory: directory)
        precondition(intact == restored.deck)
        let file = directory.appendingPathComponent("cards-v1.json")
        try Data("[]".utf8).write(to: file)
        let stopped = newSession()
        stopped.scene(.active)
        #if PHRABIT_DAILY_BETA
        stopped.changeTab(.practice)
        stopped.changeTab(.home)
        stopped.cancel(TrialSpeechIssue.denied.rawValue)
        try await eventually { !stopped.readingDeck }
        precondition(stopped.deck == nil && stopped.message == TrialSpeechIssue.denied.rawValue)
        stopped.changeTab(.library)
        #endif
        try await eventually { !stopped.readingDeck }
        precondition(stopped.deck == nil && stopped.message == TrialIssue.persistence.rawValue)
        restored.remove(first.id)
        let bytes = try Data(contentsOf: file)
        precondition(bytes == Data("[]".utf8))
        var review = first
        let now = Date(timeIntervalSince1970: 0)
        let schedule: [(TrialCard.Grade, Double)] = [
            (.retry, 10.0 / 1440), (.good, 1), (.good, 3), (.easy, 14), (.good, 45), (.good, 120), (.good, 180)
        ]
        for (grade, interval) in schedule {
            review.record(grade, now: now)
            precondition(review.interval == interval)
        }
        print("Trial: simulated voice, gating, both entry points, cancellation, saved explanations, scheduling, replay and corruption checks passed")
    }
}
