import Foundation
#if !PHRABIT_INTEGRATION_PREVIEW
#if os(macOS) || PHRABIT_TEXT_PILOT
import CryptoKit
#endif
#if PHRABIT_TEXT_PILOT
#if !PHRABIT_DAILY_BETA
enum TrialIssue: Error {
    case unavailable, response, input
}
#endif

#if PHRABIT_VOICE_PILOT
enum VoiceDeliveryIssue: String, Error {
    case network, timeout, interrupted, format, binding, reading, server, quality, bridge

    var message: String {
        switch self {
        case .network: return "応答が届く前に通信が途切れました。"
        case .timeout: return "応答の待ち時間を超えました。"
        case .interrupted: return "結果の受信が途中で止まりました。"
        case .format: return "応答の形式または訳文を確認できませんでした。"
        case .binding: return "今回の依頼と結果が一致しませんでした。"
        case .reading: return "訳文とピンインの対応を確認できませんでした。"
        case .server: return "検証先で処理を完了できませんでした。"
        case .quality: return "訳文または読みが検証先の品質チェックを通りませんでした。"
        case .bridge: return "検証ページからアプリに結果を渡せませんでした。"
        }
    }
}
#endif

enum PilotSentence {
    static let text = "この授業は途中からでも参加できますか？"
    #if PHRABIT_VOICE_PILOT
    static let samples = [text, "お祭りは明日ですか？", "予約は取り消さないでください。"]

    static func match(_ transcript: String, expected: String) -> String? {
        guard samples.contains(expected), transcript.utf8.count <= 256 else { return nil }
        let spaces = CharacterSet(charactersIn: " 　")
        var compact = transcript.components(separatedBy: spaces).joined()
        if let last = compact.last, "。？?.！!".contains(last) { compact.removeLast() }
        return compact == String(expected.dropLast()) ? expected : nil
    }
    #endif
}

struct PilotTicket: Decodable {
    let status: String
    let requestId: String
    let nonce: String

    var valid: Bool {
        status == "verified" && UUID(uuidString: requestId)?.uuidString.lowercased() == requestId &&
            nonce.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }
}
#endif
#if !PHRABIT_TEXT_PILOT || PHRABIT_DAILY_BETA
import SwiftUI
import Translation
#if os(iOS)
import AVFoundation
#if PHRABIT_DAILY_BETA
import Network
#endif
#endif

@MainActor
protocol TrialVoiceInput {
    var hasPermission: Bool { get }
    #if PHRABIT_DAILY_BETA
    var captureSetupStarted: ContinuousClock.Instant? { get }
    func recognizeTranscript() async throws -> TrialTranscript
    #else
    func recognize() async throws -> String
    #endif
    func prepare() async throws
    func begin() async throws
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

#endif

struct TrialTextRequest: Encodable, Sendable {
    #if PHRABIT_TEXT_PILOT
    let requestId: String
    init(text: String, language: String, requestId: String = UUID().uuidString.lowercased()) {
        self.requestId = requestId
        self.text = text
        self.language = language
    }
    #else
    let requestId = UUID().uuidString.lowercased()
    #endif
    let text: String
    let language: String
}

struct TrialTextResult: Decodable, Sendable {
    let requestId: String
    let text: String
    let reading: String?

    #if PHRABIT_VOICE_PILOT
    static func verifiedVoice(_ data: Data, requestID: String) throws -> TrialTextResult {
        guard (1...2048).contains(data.count),
              let fields = try? JSONDecoder().decode([String:String].self, from: data),
              fields.count == 3, let text = fields["text"], let identifier = fields["requestId"] else {
            throw VoiceDeliveryIssue.format
        }
        guard identifier == requestID else { throw VoiceDeliveryIssue.binding }
        let punctuation = CharacterSet.punctuationCharacters.union(CharacterSet(charactersIn: " "))
        let characters = text.unicodeScalars.filter { $0.properties.isIdeographic }.count
        guard (1...512).contains(text.utf16.count), characters > 0,
              text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic || punctuation.contains($0) }) else {
            throw VoiceDeliveryIssue.format
        }
        guard let rawReading = fields["reading"] else {
            throw VoiceDeliveryIssue.reading
        }
        var reading = ""
        for scalar in rawReading.precomposedStringWithCanonicalMapping.unicodeScalars {
            reading.unicodeScalars.append(scalar.properties.generalCategory == .spaceSeparator ? " " : scalar)
        }
        let alphabet = "abcdefghijklmnopqrstuvwxyzüāáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ"
        let allowed = punctuation.union(CharacterSet(charactersIn: alphabet + alphabet.uppercased()))
        let syllables = reading.split { !$0.isLetter }
        guard (1...512).contains(reading.utf16.count), reading.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              syllables.count == characters,
              syllables.allSatisfy({ $0.count <= 7 }) else { throw VoiceDeliveryIssue.reading }
        return TrialTextResult(requestId: identifier, text: text, reading: reading)
    }
    #endif

    func isValid(for language: String) -> Bool {
        guard (1...512).contains(text.utf16.count),
              text.range(of: #"[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) == nil
        else { return false }
        let hasHan = text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        if language == "en" {
            return !hasHan && reading == nil && text.range(of: "[A-Za-z]", options: .regularExpression) != nil
        }
        guard hasHan, language == "zh" || language == "traditional" else { return false }
        guard let reading else { return true }
        return (1...512).contains(reading.utf16.count) &&
            reading.range(of: #"[^a-züāáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ\p{P} ]"#, options: [.regularExpression, .caseInsensitive]) == nil
    }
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

#if os(macOS) || PHRABIT_TEXT_PILOT
@MainActor
struct TrialTextGateway {
    static let path = "/api/beta/translate"
    let challenge: (String) async throws -> String
    let sign: (Data) async throws -> Data
    let deliver: (Data, String, String) async throws -> Data

    typealias Exchange = @MainActor (URL, Data, [String:String]) async throws -> Data

    static func pilot(host: String, exchange: @escaping Exchange, sign: @escaping (Data) async throws -> Data) throws -> Self {
        guard host.range(of: #"\Aphrabit-text-pilot-[a-z0-9]{6,16}-[a-z0-9-]+\.vercel\.app\z"#,
                         options: .regularExpression) != nil, host.utf8.count <= 74,
              let origin = URL(string: "https://" + host), origin.host == host else { throw TrialIssue.unavailable }
        return Self(challenge: { requestID in
            struct Reply: Decodable { let requestId: String; let nonce: String }
            let body = try JSONEncoder().encode(["requestId": requestID])
            let result = try await exchange(origin.appending(path: "api/beta/challenge"), body, [:])
            let reply = try JSONDecoder().decode(Reply.self, from: result)
            guard reply.requestId == requestID else { throw TrialIssue.response }
            return reply.nonce
        }, sign: sign, deliver: { body, nonce, proof in
            try await exchange(origin.appending(path: String(path.dropFirst())), body,
                               ["X-Device-Challenge": nonce, "X-Device-Proof": proof])
        })
    }

    #if os(macOS) && !PHRABIT_TEXT_PILOT
    static func pilot(host: String, sign: @escaping (Data) async throws -> Data) throws -> Self {
        try pilot(host: host, exchange: { try await post($0, body: $1, headers: $2) }, sign: sign)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func post(_ url: URL, body: Data, headers: [String:String], expectedStatus: Int = 200) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 6
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == expectedStatus, http.url == url,
              http.mimeType == "application/json", http.expectedContentLength <= 8192 else { throw TrialIssue.response }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 8192 else { throw TrialIssue.response }
            data.append(byte)
        }
        return data
    }
    #endif
}

@MainActor
final class TrialVerifiedTextService: TrialTextService {
    private let gateway: TrialTextGateway
    #if PHRABIT_TEXT_PILOT
    private var prepared: (id: String, nonce: String, deadline: ContinuousClock.Instant, text: String)?
    func prepare(_ ticket: PilotTicket, started: ContinuousClock.Instant,
                 text: String = PilotSentence.text) throws -> TrialTextRequest {
        try checkAccess()
        guard prepared == nil, ticket.valid else { throw TrialIssue.response }
        let deadline = started.advanced(by: .seconds(24))
        #if PHRABIT_DAILY_BETA
        guard DailyInput.accepts(text), ContinuousClock.now < deadline else { throw TrialIssue.input }
        #elseif PHRABIT_VOICE_PILOT
        guard PilotSentence.samples.contains(text), ContinuousClock.now < deadline else { throw TrialIssue.input }
        #else
        guard text == PilotSentence.text else { throw TrialIssue.input }
        #endif
        prepared = (ticket.requestId, ticket.nonce, deadline, text)
        return TrialTextRequest(text: text, language: "zh", requestId: ticket.requestId)
    }
    #endif
    private let currentAccess: () -> TrialTextAccess
    var access: TrialTextAccess { currentAccess() }

    init(gateway: TrialTextGateway, currentAccess: @escaping () -> TrialTextAccess) {
        self.gateway = gateway
        self.currentAccess = currentAccess
    }

    private func checkAccess() throws {
        try Task.checkCancellation()
        guard access.permitted else { throw TrialIssue.unavailable }
    }

    func translate(_ request: TrialTextRequest) async throws -> TrialTextResult {
        let data = try await deliver(request, studyTarget: nil)
        #if PHRABIT_VOICE_PILOT
        return try TrialTextResult.verifiedVoice(data, requestID: request.requestId)
        #else
        guard (1...8192).contains(data.count) else { throw TrialIssue.response }
        let result = try JSONDecoder().decode(TrialTextResult.self, from: data)
        guard result.requestId == request.requestId, result.isValid(for: request.language) else {
            throw TrialIssue.response
        }
        return result
        #endif
    }

    #if PHRABIT_INTEGRATED_STUDY
    func lesson(_ request: TrialTextRequest, target: String) async throws -> [String:String] {
        guard (1...80).contains(target.utf16.count) else { throw TrialIssue.input }
        let data = try await deliver(request, studyTarget: target)
        guard (1...2048).contains(data.count),
              let result = try? JSONDecoder().decode([String:String].self, from: data),
              result.count == 4, result["requestId"] == request.requestId,
              let usage = result["usage"], (1...90).contains(usage.utf16.count),
              let reply = result["reply"], (1...40).contains(reply.utf16.count),
              let meaning = result["meaning"], (1...64).contains(meaning.utf16.count)
        else { throw TrialIssue.response }
        return ["usage": usage, "reply": reply, "meaning": meaning]
    }
    #endif

    private func deliver(_ request: TrialTextRequest, studyTarget: String?) async throws -> Data {
        try checkAccess()
        #if PHRABIT_DAILY_BETA
        guard DailyInput.accepts(request.text), request.language == "zh" else { throw TrialIssue.input }
        #elseif PHRABIT_VOICE_PILOT
        guard PilotSentence.samples.contains(request.text), request.language == "zh" else { throw TrialIssue.input }
        #elseif PHRABIT_TEXT_PILOT
        guard request.text == PilotSentence.text, request.language == "zh" else { throw TrialIssue.input }
        #endif
        guard ["zh", "traditional", "en"].contains(request.language),
              (1...500).contains(request.text.utf16.count),
              request.text == request.text.trimmingCharacters(in: .whitespacesAndNewlines),
              request.text.range(of: #"[\p{Cc}\p{Cf}]"#, options: .regularExpression) == nil
        else { throw TrialIssue.input }
        let body: Data
        if let studyTarget {
            #if PHRABIT_INTEGRATED_STUDY
            body = try JSONEncoder().encode(["requestId": request.requestId, "language": request.language,
                                             "text": request.text, "studyTarget": studyTarget])
            #else
            throw TrialIssue.input
            #endif
        } else {
            body = try JSONEncoder().encode(request)
        }
        guard body.count <= 2048 else { throw TrialIssue.input }
        #if PHRABIT_TEXT_PILOT
        guard let ticket = prepared, ticket.id == request.requestId, ticket.text == request.text else {
            throw TrialIssue.unavailable
        }
        prepared = nil
        #if PHRABIT_VOICE_PILOT
        guard ContinuousClock.now < ticket.deadline else { throw TrialIssue.unavailable }
        let nonce = ticket.nonce
        #else
        let nonce: String
        if ContinuousClock.now < ticket.deadline {
            nonce = ticket.nonce
        } else {
            nonce = try await gateway.challenge(request.requestId)
            guard nonce != ticket.nonce else { throw TrialIssue.response }
        }
        #endif
        #else
        let nonce = try await gateway.challenge(request.requestId)
        #endif
        try checkAccess()
        guard nonce.utf8.count == 64, nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw TrialIssue.response }
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let payload = ["phrabit-owner-text-v1", "POST", TrialTextGateway.path, request.requestId, nonce, digest]
            .joined(separator: "\n")
        let signature = try await gateway.sign(Data(SHA256.hash(data: Data(payload.utf8))))
        try checkAccess()
        #if PHRABIT_VOICE_PILOT
        guard ContinuousClock.now < ticket.deadline else { throw TrialIssue.unavailable }
        #endif
        guard (1...1024).contains(signature.count) else { throw TrialIssue.response }
        let data = try await gateway.deliver(body, nonce, signature.base64EncodedString())
        try checkAccess()
        return data
    }
}

#endif

#endif

#if !PHRABIT_TEXT_PILOT || PHRABIT_DAILY_BETA || PHRABIT_INTEGRATION_PREVIEW
@MainActor
enum TrialLaunch {
    #if PHRABIT_INTEGRATED_STUDY
    static let optIn = "IntegratedStudy.allowQuickCapture"
    #else
    static let optIn = "OfflineTrial.allowQuickCapture"
    #endif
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
#endif

#if (!PHRABIT_TEXT_PILOT || PHRABIT_DAILY_BETA) && !PHRABIT_INTEGRATION_PREVIEW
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

private func elapsed(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Int {
    let interval = start.duration(to: end).components
    return Int(interval.seconds) * 1000 + Int(interval.attoseconds / 1_000_000_000_000_000)
}

#if PHRABIT_DAILY_BETA
struct TrialStartWait: Equatable {
    let handoffMs: Int?
    let dispatchMs: Int
    let checksMs: Int
    let captureMs: Int
    let totalMs: Int

    init?(shortcut: ContinuousClock.Instant?, accepted: ContinuousClock.Instant, checking: ContinuousClock.Instant,
          configuring: ContinuousClock.Instant, recording: ContinuousClock.Instant) {
        let origin = shortcut ?? accepted
        guard origin <= accepted, accepted <= checking, checking <= configuring, configuring <= recording else { return nil }
        let beforeChecks = elapsed(origin, checking)
        let beforeCapture = elapsed(origin, configuring)
        handoffMs = shortcut.map { elapsed($0, accepted) }
        dispatchMs = beforeChecks - (handoffMs ?? 0)
        checksMs = beforeCapture - beforeChecks
        totalMs = elapsed(origin, recording)
        captureMs = totalMs - beforeCapture
    }
}
#endif

@MainActor
final class TrialSession: ObservableObject {
    enum Study {
        case queue
        case single(UUID, scheduled: Bool)
        case finished(UUID, Date)
    }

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
    @Published private(set) var onlineEnabled = false
    @Published private(set) var onlineInFlight = false
    @Published private(set) var resultRoute: String?
    @Published private(set) var localInputOnly = false
    @Published private(set) var phase = Phase.idle
    @Published private(set) var answer: TrialAnswer?
    @Published private(set) var deck: TrialDeck?
    @Published private(set) var readingDeck = false
    @Published private(set) var deckNeedsReload = false
    @Published private(set) var lastRemoval: TrialDeck.Removal?
    @Published private(set) var study = Study.queue
    private var hasDeckFile = false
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
    #if PHRABIT_DAILY_BETA
    private(set) var manualWait: TrialStartWait?
    private(set) var shortcutWait: TrialStartWait?
    #endif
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
        #if os(iOS) && PHRABIT_DAILY_BETA
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor in self?.setOffline(offline) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "Phrabit.DailyPath"))
        #endif
    }

    var idle: Bool { phase == .idle }

    #if PHRABIT_DAILY_BETA
    #if os(iOS)
    private let pathMonitor = NWPathMonitor()
    var dailyPathAvailable: Bool { !offline && pathMonitor.currentPath.status == .satisfied }
    deinit { pathMonitor.cancel() }
    #endif
    @Published private var daily: (any DailyTransport)?
    @Published private var lastSent: String?
    @Published private(set) var offline = false
    @Published private(set) var recognitionSuggestion: String?
    @Published private(set) var recognitionAlternatives: [String] = []
    @Published private var previousTerra: TrialAnswer?
    var connectedDaily: Bool { daily != nil }
    var usesDaily: Bool { connectedDaily && target == .zh && !offline }
    var canRestoreTerra: Bool { previousTerra != nil && previousTerra?.source == dailySource && target == .zh }
    var alreadySent: Bool { lastSent == dailySource }
    var dailySource: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
    var dailyRestriction: String? {
        if recognitionSuggestion != nil { return "聞き取った日本語を確認してください。" }
        if dailySource.isEmpty { return "話すか、日本語を入力してください。" }
        if alreadySent { return "この文は再送しません。" }
        if !DailyInput.accepts(dailySource) {
            return "送信は日本語48文字以内です。英字・特殊記号や個人情報を除いてください。"
        }
        return nil
    }

    func setOffline(_ value: Bool) {
        guard offline != value else { return }
        offline = value
        guard value else { return }
        if onlineInFlight {
            cancel("通信が切れたため中止しました。")
        } else {
            daily?.invalidate()
        }
    }

    func resolveRecognition(useSuggestion: Bool) {
        guard active, idle, tab == .home, presented == nil, let recognitionSuggestion else { return }
        if useSuggestion { input = recognitionSuggestion }
        self.recognitionSuggestion = nil
        recognitionAlternatives = []
        message = ""
    }

    func chooseTranscript(_ alternative: String) {
        guard active, idle, tab == .home, presented == nil, recognitionAlternatives.contains(alternative) else { return }
        edit(alternative)
    }

    func restoreTerra() {
        guard active, idle, tab == .home, presented == nil, canRestoreTerra, let previousTerra else { return }
        clearResult()
        answer = previousTerra
        resultRoute = "Terra"
    }

    func attachDaily(_ service: any DailyTransport) -> Bool {
        guard !checkOnly, active, idle, !connectedDaily else { return false }
        daily = service
        return true
    }

    func disconnectDaily() {
        if onlineInFlight { cancel("接続を解除しました。") }
        daily?.close()
        daily = nil
        previousTerra = nil
    }

    func sendDaily() {
        guard !checkOnly, active, idle, tab == .home, presented == nil, usesDaily,
              let daily, dailyRestriction == nil else { return }
        let source = dailySource
        input = source
        clearResult()
        onlineInFlight = true
        launch(.translating) { [self] ticket in
            guard usesDaily, self.daily === daily else {
                daily.invalidate()
                complete("未送信です。端末内翻訳を使えます。")
                return
            }
            guard let rules else { throw TrialIssue.rules }
            if let local = try rules.localAnswer(source, language: "zh") {
                daily.invalidate()
                answer = local
                resultRoute = "端末内・未送信"
                complete("")
                return
            }
            lastSent = source
            do {
                let reply = try await daily.translate(source)
                try check(ticket)
                guard active, self.daily === daily, target == .zh, input == source else { throw CancellationError() }
                answer = try rules.review(source, language: "zh", translation: reply.text, suppliedReading: reply.reading)
                resultRoute = "Terra"
                complete("")
            } catch let issue as DailyPreparationIssue {
                try check(ticket)
                daily.invalidate()
                lastSent = nil
                complete("日本語は未送信です。" + issue.rawValue + " 端末内翻訳も使えます。")
            } catch {
                try check(ticket)
                daily.invalidate()
                let reason = (error as? VoiceDeliveryIssue)?.message ?? "接続または端末の確認ができませんでした。"
                complete(reason + " 自動再送はしません。「端末内翻訳」を使えます。")
            }
        }
    }
    #endif

    var connectionTitle: String {
        #if PHRABIT_DAILY_BETA
        if offline { return "オフライン" }
        if usesDaily { return "Terra" }
        #endif
        return onlineEnabled ? "手入力オンライン" : "端末内"
    }

    var offersOnline: Bool { textService != nil && !checkOnly }
    var manualOnline: Bool { offersOnline && onlineEnabled && !localInputOnly }

    func enableOnline(_ enabled: Bool) {
        guard offersOnline else { return }
        if enabled {
            guard active, idle else { return }
            onlineEnabled = true
        } else {
            onlineEnabled = false
            if onlineInFlight { cancel() }
        }
    }

    var savedCard: TrialCard? {
        guard let answer, answer.confirmed, answer.source == input, answer.language == target.rawValue else { return nil }
        return deck?.cards.first {
            $0.phrase.source == answer.source && $0.phrase.text == answer.text && $0.phrase.language == answer.language
        }
    }

    var isSaved: Bool { savedCard != nil }

    func scene(_ state: ScenePhase) {
        active = state == .active
        #if PHRABIT_DAILY_BETA
        if !active { daily?.invalidate() }
        #endif
        if !active && !checkOnly { stopPlayback() }
        if checkOnly {
            if state == .background || (!active && (phase == .recording || phase == .recognizing || phase == .translating)) {
                clearMeasurement("画面を離れたため音声と認識内容を破棄しました。")
            }
            return
        }
        if state == .background {
            onlineEnabled = false
            lastRemoval = nil
            if !idle { cancel("画面を離れたため処理を中止しました。") }
            translator.reset()
            TrialLaunch.clear()
        } else if !active && onlineInFlight {
            cancel("画面を離れたためオンライン翻訳を中止しました。")
        } else if !active && (phase == .recording || phase == .recognizing) {
            cancel("録音を破棄しました。")
        } else if active {
            handleShortcut()
            restoreDeck()
        }
    }

    private func restoreDeck() {
        #if PHRABIT_DAILY_BETA
        guard !checkOnly, active, idle, tab != .home || answer != nil else { return }
        #endif
        guard deck == nil, !readingDeck else { return }
        readingDeck = true
        let folder = directory
        let allowMissing = !hasDeckFile
        Task { [weak self] in
            let restored = await Task.detached(priority: .utility) {
                try? TrialDeck.read(directory: folder, allowMissing: allowMissing)
            }.value
            guard let self else { return }
            self.deck = restored
            if let restored, !restored.cards.isEmpty || !restored.studyDays.isEmpty { self.hasDeckFile = true }
            self.deckNeedsReload = restored == nil
            self.readingDeck = false
            if restored == nil && self.idle && self.message.isEmpty { self.message = TrialIssue.persistence.rawValue }
        }
    }

    func reloadDeck() {
        guard active, idle, !checkOnly, !readingDeck, deckNeedsReload, tab != .home || answer != nil else { return }
        study = .queue
        lastRemoval = nil
        deck = nil
        message = ""
        restoreDeck()
    }

    func handleShortcut() {
        guard !checkOnly, active, let request = TrialLaunch.take(), idle, presented == nil else { return }
        let accepted = ContinuousClock.now
        if tab != .home {
            study = .queue
            lastRemoval = nil
            tab = .home
        }
        guard settings.bool(forKey: TrialLaunch.optIn), speech.hasPermission else {
            message = TrialIssue.locked.rawValue
            needsSetup = true
            return
        }
        beginVoice(shortcut: request, accepted: accepted)
    }

    func changeTab(_ next: TrialTab) {
        guard next != tab else { return }
        study = .queue
        lastRemoval = nil
        #if PHRABIT_DAILY_BETA
        daily?.invalidate()
        #endif
        stopPlayback()
        if !idle { cancel("") }
        tab = next
        message = ""
        needsSetup = false
        #if PHRABIT_DAILY_BETA
        restoreDeck()
        #endif
    }

    func changeLanguage(_ next: LabTarget) {
        guard next != target, idle else { return }
        study = .queue
        lastRemoval = nil
        #if PHRABIT_DAILY_BETA
        daily?.invalidate()
        #endif
        stopPlayback()
        translator.reset()
        target = next
        if !checkOnly { settings.set(next.rawValue, forKey: "OfflineTrial.target") }
        clearResult(keepRecognition: true)
    }

    func edit(_ source: String) {
        guard idle, source != input else { return }
        #if PHRABIT_DAILY_BETA
        if source.isEmpty, resultRoute == "Terra" { lastSent = nil }
        #endif
        if source.isEmpty { localInputOnly = false }
        input = source
        clearResult()
    }

    private func clearResult(keepRecognition: Bool = false) {
        #if PHRABIT_DAILY_BETA
        if !keepRecognition {
            recognitionSuggestion = nil
            recognitionAlternatives = []
        }
        previousTerra = nil
        #endif
        resultRoute = nil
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
        localInputOnly = true
        example = phrase
        let reading = phrase.reading.map { LabDecision.Pinyin(text: $0, changes: 0, uncertain: []) }
        let decision = LabDecision(topic: nil, prompt: nil, options: [], reading: reading)
        answer = TrialAnswer(source: phrase.source, language: phrase.language, original: phrase.text, decision: decision)
        presented = nil
        #if PHRABIT_DAILY_BETA
        restoreDeck()
        #endif
    }

    func recoverText() {
        guard idle, let retryText else { return }
        clearResult()
        input = retryText
        localInputOnly = true
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard current == ticket else { throw CancellationError() }
        if let measurement, !measurement.offline() { throw CancellationError() }
    }

    private func complete(_ status: String) {
        onlineInFlight = false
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
        #if PHRABIT_DAILY_BETA
        restoreDeck()
        #endif
    }

    func cancel(_ status: String = "キャンセルしました。") {
        #if PHRABIT_DAILY_BETA
        daily?.invalidate()
        let status = !onlineInFlight ? status : status + (alreadySent ?
            " 送信済みの可能性があります。自動再送はしません。" : " 日本語は未送信です。")
        #endif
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

    func beginVoice() {
        beginVoice(shortcut: nil, accepted: .now)
    }

    private func beginVoice(shortcut: ContinuousClock.Instant?, accepted: ContinuousClock.Instant) {
        guard active, idle, tab == .home, presented == nil, !checkOnly || measurement != nil else { return }
        launch(.starting) { [self] ticket in
            #if PHRABIT_DAILY_BETA
            let checking = ContinuousClock.now
            #endif
            try await speech.begin()
            try check(ticket)
            guard active else { throw CancellationError() }
            let recording = ContinuousClock.now
            startupMs = elapsed(shortcut ?? accepted, recording)
            recordingStart = Date()
            phase = .recording
            #if PHRABIT_DAILY_BETA
            if !checkOnly, let configuring = speech.captureSetupStarted,
               let wait = TrialStartWait(shortcut: shortcut, accepted: accepted, checking: checking,
                                         configuring: configuring, recording: recording) {
                if shortcut == nil { manualWait = wait } else { shortcutWait = wait }
            }
            if usesDaily {
                daily?.invalidate()
                daily?.prepareDevice()
            }
            #endif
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
            #if PHRABIT_DAILY_BETA
            let transcript = try await speech.recognizeTranscript()
            let text = transcript.text
            #else
            let text = try await speech.recognize()
            #endif
            try check(ticket)
            let clean = try normalized(text)
            #if PHRABIT_DAILY_BETA
            let suggestion = checkOnly ? nil : TrialRecognitionHints.suggestion(for: clean, alternatives: transcript.alternatives)
            let choices = checkOnly ? [] : transcript.choices(excluding: suggestion)
            if usesDaily || suggestion != nil {
                if resultRoute == "Terra" { lastSent = nil }
                clearResult()
                input = clean
                recognitionSuggestion = suggestion
                recognitionAlternatives = choices
                localInputOnly = true
                automaticStop = automatic
                complete(automatic ? "14.8秒で自動停止しました。未送信です。" : "")
                return
            }
            #endif
            if input.isEmpty {
                input = clean
                localInputOnly = true
            }
            do {
                try await translate(clean, ticket: ticket, stopped: start, automatic: automatic)
                #if PHRABIT_DAILY_BETA
                if !checkOnly { recognitionAlternatives = choices }
                #endif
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
        #if PHRABIT_DAILY_BETA
        guard recognitionSuggestion == nil, presented == nil else { return }
        daily?.invalidate()
        #endif
        launch(.translating) { [self] ticket in
            let text = try normalized(input)
            input = text
            #if PHRABIT_DAILY_BETA
            if resultRoute != "Terra" && !canRestoreTerra { clearResult() }
            #else
            clearResult()
            #endif
            try await translate(text, ticket: ticket, stopped: nil)
        }
    }

    private func normalized(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...500).contains(trimmed.utf16.count) else { throw TrialIssue.input }
        return trimmed
    }

    private func onlineAnswer(_ source: String, rules: TrialRules, ticket: UUID) async throws -> TrialAnswer? {
        guard active, manualOnline, let textService, textService.access.permitted else { return nil }
        onlineInFlight = true
        defer { if current == ticket { onlineInFlight = false } }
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
            guard active, manualOnline, textService.access.permitted, result.requestId == request.requestId,
                  result.isValid(for: request.language) else { return nil }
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
        let route: String
        if !checkOnly, let local = try rules.localAnswer(source, language: target.rawValue) {
            reviewed = local
            route = "端末内"
        } else if stopped == nil, let online = try await onlineAnswer(source, rules: rules, ticket: ticket) {
            reviewed = online
            route = "Terra"
        } else {
            try check(ticket)
            let result = try await translator.translate(source, target: target)
            try check(ticket)
            reviewed = try rules.review(source, language: target.rawValue, translation: result)
            route = stopped == nil && manualOnline ? "端末内に切り替え" : "端末内"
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
        if stopped != nil { localInputOnly = true }
        #if PHRABIT_DAILY_BETA
        if stopped != nil {
            recognitionSuggestion = nil
            previousTerra = nil
        } else if connectedDaily, resultRoute == "Terra", answer?.source == source, route == "端末内" {
            previousTerra = answer
        }
        resultRoute = checkOnly ? nil : route
        #else
        resultRoute = offersOnline ? route : nil
        #endif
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

    @discardableResult
    private func update(_ change: (inout TrialDeck) throws -> Void) -> Bool {
        guard !checkOnly, active, idle, !readingDeck, presented == nil else { return false }
        guard var copy = deck, !deckNeedsReload else { message = TrialIssue.persistence.rawValue; return false }
        do {
            try copy.update(directory: directory, change)
            deck = copy
            hasDeckFile = true
            message = ""
            return true
        } catch {
            let issue = (error as? TrialIssue) ?? .space
            deckNeedsReload = issue == .persistence
            message = issue.rawValue
            return false
        }
    }

    func save() {
        guard tab == .home, idle, retryText == nil, let answer, answer.confirmed, !isSaved,
              answer.source == input, answer.language == target.rawValue, let rules else { return }
        update { deck in
            let phrase = try example ?? rules.phrase(answer)
            try deck.add(phrase, now: Date())
        }
    }

    func remove(_ id: UUID) {
        guard tab == .library, deck?.cards.contains(where: { $0.id == id && $0.phrase.language == target.rawValue }) == true else { return }
        stopPlayback()
        var removal: TrialDeck.Removal?
        if update({ removal = $0.delete(id) }) { lastRemoval = removal }
    }

    func undoRemoval() {
        guard tab == .library, let lastRemoval, lastRemoval.card.phrase.language == target.rawValue else { return }
        if update({ try $0.restore(lastRemoval) }) { self.lastRemoval = nil }
    }

    func practiceOne(_ id: UUID) {
        guard active, idle, !checkOnly, presented == nil, !deckNeedsReload,
              let card = deck?.cards.first(where: { $0.id == id && $0.phrase.language == target.rawValue }) else { return }
        if tab == .home && savedCard?.id != id { return }
        stopPlayback()
        changeTab(.practice)
        study = .single(id, scheduled: card.due <= Date())
        message = ""
    }

    func continuePractice() {
        guard tab == .practice, idle else { return }
        stopPlayback()
        study = .queue
        message = ""
    }

    func practiceCard(at now: Date) -> TrialCard? {
        switch study {
        case .single(let id, _):
            return deck?.cards.first { $0.id == id && $0.phrase.language == target.rawValue }
        case .finished(_, let date) where TrialDeck.sameStudyDay(date, now):
            return nil
        default:
            return deck?.next(language: target.rawValue, now: now)
        }
    }

    var extraPractice: Bool {
        if case .single(_, false) = study { return true }
        return false
    }

    @discardableResult
    func finishExtra(_ id: UUID) -> Bool {
        let now = Date()
        guard tab == .practice, extraPractice, practiceCard(at: now)?.id == id else { return false }
        stopPlayback()
        guard update({ $0.practiceAgain(id, now: now) }) else { return false }
        study = .finished(id, now)
        return true
    }

    @discardableResult
    func grade(_ id: UUID, _ grade: TrialCard.Grade) -> Bool {
        let now = Date()
        guard tab == .practice, !extraPractice, let card = practiceCard(at: now),
              card.id == id, card.due <= now else { return false }
        stopPlayback()
        guard update({ $0.grade(id, grade, now: now) }) else { return false }
        if case .queue = study, deck?.next(language: target.rawValue, now: now) != nil { return true }
        study = .finished(id, now)
        return true
    }
}
#endif
