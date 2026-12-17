import Foundation
import SwiftUI
import Translation
#if os(iOS)
import AVFoundation
#endif

@MainActor
protocol TrialVoiceInput {
    var hasPermission: Bool { get }
    func prepare() async throws
    func begin() async throws
    func recognize() async throws -> String
    func discard()
}

#if os(iOS)
extension TrialSpeech: TrialVoiceInput {}
#endif

@MainActor
protocol TrialTranslation {
    func status(_ target: LabTarget) async throws -> LabAvailability
    func warmIfInstalled(_ target: LabTarget) async
    func translate(_ text: String, target: LabTarget) async throws -> String
    func reset()
}

struct TrialTextRequest: Encodable, Sendable {
    let requestId = UUID().uuidString.lowercased()
    let text: String
    let language: String
}

struct TrialTextResult: Decodable, Sendable {
    let requestId: String
    let text: String
    let reading: String?
}

struct TrialTextAccess: Equatable {
    let textConsent: Bool
    let deviceVerified: Bool
    let regionAllowed: Bool
    let ageAllowed: Bool
    let connected: Bool

    var permitted: Bool { textConsent && deviceVerified && regionAllowed && ageAllowed && connected }
}

@MainActor
protocol TrialTextService: AnyObject {
    var access: TrialTextAccess { get }
    func translate(_ request: TrialTextRequest) async throws -> TrialTextResult
}

@MainActor
enum TrialLaunch {
    static let optIn = "OfflineTrial.allowQuickCapture"
    static let notification = Notification.Name("OfflineTrial.openVoice")
    private static var pending: ContinuousClock.Instant?

    static func enqueue() {
        pending = ContinuousClock.now
        NotificationCenter.default.post(name: notification, object: nil)
    }

    static func clear() { pending = nil }

    static func take() -> ContinuousClock.Instant? {
        defer { clear() }
        guard let pending, pending.duration(to: ContinuousClock.now) <= .seconds(5) else { return nil }
        return pending
    }
}

enum TrialTab: String, CaseIterable {
    case home = "翻訳", practice = "ドリル", library = "保存"

    var symbol: String {
        switch self {
        case .home: return "translate"
        case .practice: return "book.closed"
        case .library: return "square.3.layers.3d"
        }
    }
}

@MainActor
final class TrialSession: ObservableObject {
    enum Phase: String {
        case idle = ""
        case preparing = "言語を準備中…"
        case starting = "マイクを準備中…"
        case recording = "録音中"
        case recognizing = "日本語を認識中…"
        case translating = "端末で翻訳中…"
    }

    @Published private(set) var tab = TrialTab.home
    @Published private(set) var target = LabTarget.zh
    @Published private(set) var input = ""
    @Published private(set) var phase = Phase.idle
    @Published private(set) var answer: TrialAnswer?
    @Published private(set) var deck: TrialDeck?
    @Published private(set) var readingDeck = false
    @Published private(set) var preparation: TranslationSession.Configuration?
    @Published private(set) var message = ""
    @Published private(set) var timing = ""
    @Published private(set) var recordingStart: Date?
    @Published private(set) var automaticStop = false
    @Published private(set) var example: TrialPhrase?
    @Published private(set) var retryText: String?
    @Published private(set) var needsSetup = false
    @Published var presented: Panel?
    enum Panel: Int, Identifiable {
        case setup, examples
        var id: Int { rawValue }
    }

    let checkOnly: Bool
    private var measurement: (prompt: TrialSample, reference: TrialObservation, offline: () -> Bool,
                              record: (TrialVoiceScore) -> Void)?
    private let directory: URL
    private let translator: any TrialTranslation
    private let textService: (any TrialTextService)?
    private let speech: any TrialVoiceInput
    private let settings: UserDefaults
    private let resources: URL?
    private lazy var rules = resources.flatMap { try? TrialRules(directory: $0) }
    private var active = false
    private var pendingLanguages: [LabTarget] = []
    private var includeSpeech = false
    private var startupMs: Int?
    private var work: Task<Void, Never>?
    private var warming: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var current = UUID()

    #if os(iOS)
    private var speaker: AVSpeechSynthesizer?

    func play(_ text: String) {
        guard !checkOnly, active, idle, !text.isEmpty else { return }
        stopPlayback()
        let code = target == .en ? "en-US" : target == .traditional ? "zh-TW" : "zh-CN"
        guard let voice = AVSpeechSynthesisVoice(language: code) else {
            message = "この言語の読み上げ音声を利用できません。"
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        let playback = AVSpeechSynthesizer()
        playback.usesApplicationAudioSession = false
        speaker = playback
        playback.speak(utterance)
    }
    #endif

    private func stopPlayback() {
        #if os(iOS)
        speaker?.stopSpeaking(at: .immediate)
        speaker = nil
        #endif
    }

    #if os(iOS)
    convenience init(checkOnly: Bool = false) {
        self.init(directory: URL.applicationSupportDirectory.appendingPathComponent("OfflineTrial", isDirectory: true),
                  resources: Bundle.main.resourceURL, translator: TrialTranslator(), speech: TrialSpeech(), settings: .standard,
                  checkOnly: checkOnly)
    }
    #endif

    init(directory: URL, resources: URL?, translator: any TrialTranslation, speech: any TrialVoiceInput,
         settings: UserDefaults, checkOnly: Bool = false, textService: (any TrialTextService)? = nil) {
        self.checkOnly = checkOnly
        self.directory = directory
        self.translator = translator
        self.textService = checkOnly ? nil : textService
        self.speech = speech
        self.settings = settings
        self.resources = resources
        if !checkOnly { target = settings.string(forKey: "OfflineTrial.target").flatMap(LabTarget.init(rawValue:)) ?? .zh }
    }

    var idle: Bool { phase == .idle }

    var isSaved: Bool {
        guard let answer, answer.confirmed, let deck else { return false }
        return deck.cards.contains {
            $0.phrase.source == answer.source && $0.phrase.text == answer.text && $0.phrase.language == answer.language
        }
    }

    func scene(_ state: ScenePhase) {
        active = state == .active
        if !active && !checkOnly { stopPlayback() }
        if checkOnly {
            if state == .background || (!active && (phase == .recording || phase == .recognizing || phase == .translating)) {
                clearMeasurement("画面を離れたため音声と認識内容を破棄しました。")
            }
            return
        }
        if state == .background {
            if !idle { cancel("画面を離れたため処理を中止しました。") }
            translator.reset()
            TrialLaunch.clear()
        } else if !active && (phase == .recording || phase == .recognizing) {
            cancel("録音を破棄しました。")
        } else if active {
            handleShortcut()
            restoreDeck()
        }
    }

    private func restoreDeck() {
        guard deck == nil, !readingDeck else { return }
        readingDeck = true
        let folder = directory
        Task { [weak self] in
            let restored = await Task.detached(priority: .utility) { try? TrialDeck.read(directory: folder) }.value
            guard let self else { return }
            self.deck = restored
            self.readingDeck = false
            if restored == nil && self.idle { self.message = TrialIssue.persistence.rawValue }
        }
    }

    func handleShortcut() {
        guard !checkOnly, active, let request = TrialLaunch.take(), idle, presented == nil else { return }
        tab = .home
        guard settings.bool(forKey: TrialLaunch.optIn), speech.hasPermission else {
            message = TrialIssue.locked.rawValue
            needsSetup = true
            return
        }
        beginVoice(request: request)
    }

    func changeTab(_ next: TrialTab) {
        guard next != tab else { return }
        stopPlayback()
        if !idle { cancel("") }
        tab = next
        message = ""
        needsSetup = false
    }

    func changeLanguage(_ next: LabTarget) {
        guard next != target, idle else { return }
        stopPlayback()
        translator.reset()
        target = next
        if !checkOnly { settings.set(next.rawValue, forKey: "OfflineTrial.target") }
        clearResult()
    }

    func edit(_ source: String) {
        guard idle, source != input else { return }
        input = source
        clearResult()
    }

    private func clearResult() {
        stopPlayback()
        example = nil
        retryText = nil
        needsSetup = false
        answer = nil
        timing = ""
        message = ""
        automaticStop = false
    }

    func examples() -> [TrialPhrase] {
        guard !checkOnly, let rules else { return [] }
        return (try? rules.examples(language: target.rawValue)) ?? []
    }

    func selectExample(_ phrase: TrialPhrase) {
        guard idle, active, tab == .home, examples().contains(phrase) else { return }
        clearResult()
        input = phrase.source
        example = phrase
        let reading = phrase.reading.map { LabDecision.Pinyin(text: $0, changes: 0, uncertain: []) }
        let decision = LabDecision(topic: nil, prompt: nil, options: [], reading: reading)
        answer = TrialAnswer(source: phrase.source, language: phrase.language, original: phrase.text, decision: decision)
        presented = nil
    }

    func recoverText() {
        guard idle, let retryText else { return }
        clearResult()
        input = retryText
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard current == ticket else { throw CancellationError() }
        if let measurement, !measurement.offline() { throw CancellationError() }
    }

    private func complete(_ status: String) {
        if let pending = measurement {
            measurement = nil
            if pending.offline() {
                let stage: TrialVoiceScore.Failure
                switch phase {
                case .recognizing: stage = .recognition
                case .translating: stage = .translation
                default: stage = .microphone
                }
                pending.record(TrialVoiceScore(failed: pending.prompt, at: stage))
            }
        }
        current = UUID()
        work = nil
        warming?.cancel()
        warming = nil
        timeout?.cancel()
        timeout = nil
        recordingStart = nil
        startupMs = nil
        pendingLanguages.removeAll()
        includeSpeech = false
        preparation = nil
        phase = .idle
        message = status
        needsSetup = [TrialIssue.missing.rawValue, TrialSpeechIssue.missing.rawValue,
                      TrialIssue.unavailable.rawValue, TrialIssue.locked.rawValue].contains(status)
    }

    func cancel(_ status: String = "キャンセルしました。") {
        work?.cancel()
        speech.discard()
        translator.reset()
        if checkOnly {
            input = ""
            clearResult()
        }
        complete(status)
    }

    private func launch(_ next: Phase, _ body: @escaping @MainActor (UUID) async throws -> Void) {
        stopPlayback()
        retryText = nil
        needsSetup = false
        let ticket = UUID()
        current = ticket
        phase = next
        message = ""
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next == .preparing ? 180 : 25)) } catch { return }
            guard let self, self.current == ticket else { return }
            self.cancel(TrialIssue.timeout.rawValue)
        }
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try self.check(ticket)
                try await body(ticket)
            } catch {
                guard self.current == ticket else { return }
                let reason = (error as? TrialIssue)?.rawValue ?? (error as? TrialSpeechIssue)?.rawValue
                self.cancel(reason ?? (error is CancellationError ? "中止しました。" : TrialIssue.response.rawValue))
            }
        }
    }

    func prepareLanguage(all: Bool = false, withVoice: Bool = false) {
        guard active, idle else { return }
        pendingLanguages = all ? [.en, .zh, .traditional] : [target]
        includeSpeech = all || withVoice
        launch(.preparing) { [self] ticket in
            try await nextLanguage(ticket)
        }
    }

    private func nextLanguage(_ ticket: UUID) async throws {
        while let language = pendingLanguages.first {
            try check(ticket)
            message = "準備中：日本語 → " + language.title
            let state = try await translator.status(language)
            try check(ticket)
            switch state {
            case .installed: pendingLanguages.removeFirst()
            case .unsupported: throw TrialIssue.unavailable
            case .missing:
                preparation = .init(source: Locale.Language(identifier: "ja"),
                                    target: language.language, preferredStrategy: .lowLatency)
                return
            }
        }
        if includeSpeech {
            message = "翻訳データは準備済みです。日本語の音声認識を準備しています。"
            try await speech.prepare()
            try check(ticket)
            if !checkOnly { settings.set(true, forKey: "OfflineTrial.didSetUp") }
            complete("翻訳と日本語の音声認識を準備しました。録音はしていません。")
        } else {
            complete("翻訳データは準備済みです。")
        }
    }

    func download(_ session: TranslationSession) async {
        guard phase == .preparing, let language = pendingLanguages.first, let configuration = preparation,
              configuration.target == session.targetLanguage, language.language == session.targetLanguage else { return }
        let ticket = current
        do {
            try await session.prepareTranslation()
            try check(ticket)
            let state = try await translator.status(language)
            try check(ticket)
            guard state == .installed else { throw TrialIssue.missing }
            pendingLanguages.removeFirst()
            try await nextLanguage(ticket)
        } catch {
            let reason = (error as? TrialSpeechIssue)?.rawValue ?? (error as? TrialIssue)?.rawValue
            if current == ticket { cancel(reason ?? "準備できませんでした。通信や端末の空き容量を確認してください。") }
        }
    }

    func prepareSpeech() {
        guard active, idle else { return }
        launch(.preparing) { [self] ticket in
            try await speech.prepare()
            try check(ticket)
            complete("日本語の音声認識を準備しました。")
        }
    }

    private func elapsed(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Int {
        let interval = start.duration(to: end).components
        return Int(interval.seconds) * 1000 + Int(interval.attoseconds / 1_000_000_000_000_000)
    }

    func clearMeasurement(_ reason: String = "") {
        guard checkOnly else { return }
        measurement = nil
        cancel(reason)
    }

    func measure(_ prompt: TrialSample, reference: TrialObservation, offline: @escaping () -> Bool,
                 record: @escaping (TrialVoiceScore) -> Void) {
        guard checkOnly, active, idle, tab == .home, presented == nil, offline(),
              TrialSample.voiceIDs.contains(prompt.id), reference.id == prompt.id,
              let language = LabTarget(rawValue: prompt.language) else { return }
        changeLanguage(language)
        input = ""
        clearResult()
        measurement = (prompt, reference, offline, record)
        beginVoice()
    }

    func beginVoice(request: ContinuousClock.Instant = ContinuousClock.now) {
        guard active, idle, tab == .home, presented == nil, !checkOnly || measurement != nil else { return }
        launch(.starting) { [self] ticket in
            try await speech.begin()
            try check(ticket)
            guard active else { throw CancellationError() }
            startupMs = elapsed(request, ContinuousClock.now)
            recordingStart = Date()
            phase = .recording
            warming = Task { [translator, target] in await translator.warmIfInstalled(target) }
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(14800)) } catch { return }
                guard let self, self.current == ticket else { return }
                self.finishVoice(automatic: true)
            }
        }
    }

    func finishVoice(automatic: Bool = false) {
        guard active, phase == .recording else { return }
        recordingStart = nil
        let start = ContinuousClock.now
        launch(.recognizing) { [self] ticket in
            let text = try await speech.recognize()
            try check(ticket)
            let clean = try normalized(text)
            if input.isEmpty { input = clean }
            do {
                try await translate(clean, ticket: ticket, stopped: start, automatic: automatic)
            } catch {
                if current == ticket, !checkOnly, active, input != clean, !(error is CancellationError) {
                    retryText = clean
                }
                throw error
            }
        }
    }

    func submit() {
        guard !checkOnly, active, idle, tab == .home else { return }
        launch(.translating) { [self] ticket in
            let text = try normalized(input)
            input = text
            clearResult()
            try await translate(text, ticket: ticket, stopped: nil)
        }
    }

    private func normalized(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...500).contains(trimmed.utf16.count) else { throw TrialIssue.input }
        return trimmed
    }

    private func onlineAnswer(_ source: String, rules: TrialRules, ticket: UUID) async throws -> TrialAnswer? {
        guard let textService, textService.access.permitted else { return nil }
        let request = TrialTextRequest(text: source, language: target.rawValue)
        do {
            let result = try await withThrowingTaskGroup(of: TrialTextResult.self) { group in
                defer { group.cancelAll() }
                group.addTask { @MainActor in
                    try Task.checkCancellation()
                    guard textService.access.permitted else { throw TrialIssue.unavailable }
                    return try await textService.translate(request)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(6))
                    throw TrialIssue.timeout
                }
                guard let first = try await group.next() else { throw TrialIssue.response }
                return first
            }
            try check(ticket)
            guard textService.access.permitted, result.requestId == request.requestId,
                  result.text.utf16.count <= 512, !result.text.contains(where: \.isNewline),
                  (result.reading?.utf16.count ?? 0) <= 512 else { return nil }
            let answer = try rules.review(source, language: request.language, translation: result.text,
                                          suppliedReading: result.reading)
            return answer.confirmed ? answer : nil
        } catch {
            try check(ticket)
            return nil
        }
    }

    private func translate(_ source: String, ticket: UUID, stopped: ContinuousClock.Instant?, automatic: Bool = false) async throws {
        phase = .translating
        warming?.cancel()
        warming = nil
        let began = ContinuousClock.now
        guard let rules else { throw TrialIssue.rules }
        let reviewed: TrialAnswer
        if !checkOnly, let local = try rules.localAnswer(source, language: target.rawValue) {
            reviewed = local
        } else if let online = try await onlineAnswer(source, rules: rules, ticket: ticket) {
            reviewed = online
        } else {
            try check(ticket)
            let result = try await translator.translate(source, target: target)
            try check(ticket)
            reviewed = try rules.review(source, language: target.rawValue, translation: result)
        }
        try check(ticket)
        let end = ContinuousClock.now
        let translation = "翻訳・判定 \(elapsed(began, end)) ms"
        if let stopped, let startupMs {
            if let pending = measurement {
                let times = TrialVoiceTimes(startMs: startupMs, speechMs: elapsed(stopped, began),
                                            translationMs: elapsed(began, end), stopToResultMs: elapsed(stopped, end))
                measurement = nil
                pending.record(TrialVoiceScore(prompt: pending.prompt, reference: pending.reference,
                                              answer: reviewed, times: times, automaticStop: automatic))
            }
            timing = "録音要求→開始 \(startupMs) ms ・ 停止→訳 \(elapsed(stopped, end)) ms\n" +
                     "内訳：音声認識 \(elapsed(stopped, began)) ms ・ " + translation
        } else {
            timing = translation
        }
        automaticStop = automatic
        example = nil
        input = source
        answer = reviewed
        complete("")
    }

    func choose(_ index: Int) {
        guard idle else { return }
        answer?.choose(index)
        message = ""
    }

    func reconsider() {
        guard idle, answer?.requiresChoice == true else { return }
        stopPlayback()
        answer?.reconsider()
        message = ""
    }

    private func update(_ change: (inout TrialDeck) throws -> Void) {
        guard !checkOnly else { return }
        guard var copy = deck else { message = TrialIssue.persistence.rawValue; return }
        do {
            try copy.update(directory: directory, change)
            deck = copy
            message = ""
        } catch {
            message = (error as? TrialIssue)?.rawValue ?? TrialIssue.space.rawValue
        }
    }

    func save() {
        guard idle, retryText == nil, let answer, answer.source == input, answer.language == target.rawValue, let rules else { return }
        update { deck in
            let phrase = try example ?? rules.phrase(answer)
            try deck.add(phrase, now: Date())
        }
    }

    func remove(_ id: UUID) {
        guard tab == .library else { return }
        stopPlayback()
        update { $0.delete(id) }
    }

    func grade(_ id: UUID, _ grade: TrialCard.Grade) {
        guard tab == .practice, deck?.next(language: target.rawValue, now: Date())?.id == id else { return }
        stopPlayback()
        update { $0.grade(id, grade, now: Date()) }
    }
}
