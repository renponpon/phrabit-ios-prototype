import Foundation
import Translation

struct LabCase: Codable, Identifiable {
    struct Reply: Codable {
        let en: String
        let zh: String
        let traditional: String
        let reading: String
        let meaning: String
    }

    struct Card: Codable {
        let usage: String
        let reply: Reply
        let en: String
        let zh: String
        let traditional: String
        let reading: String
    }

    let id: String
    let source: String
    let check: String
    let group: String
    let card: Card?

    static func load(_ data: Data) throws -> [Self] {
        let cases = try JSONDecoder().decode([Self].self, from: data)
        guard cases.count == 30, Set(cases.map(\.id)).count == cases.count,
              cases.filter({ $0.group == "macau" }).count == 4,
              cases.filter({ $0.group == "school" }).count == 4,
              Set(cases.map(\.source)).count == cases.count,
              cases.filter({ $0.group == "archive" }).count == 10,
              cases.filter({ $0.group == "holdout" }).count == 12,
              cases.allSatisfy({ ($0.card == nil) == ["archive", "holdout"].contains($0.group) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return cases
    }
}

enum LabMode: String, Codable, CaseIterable {
    case fast, quality

    var title: String { self == .fast ? "速度優先" : "品質優先" }
}

struct LabRound {
    let language: String
    let mode: LabMode
    let examples: [LabCase]

    static func schedule(_ cases: [LabCase]) -> [Self] {
        let trial = cases.filter { $0.card != nil }
        let macau = cases.filter { $0.group == "macau" }
        let archive = cases.filter { $0.group == "archive" }
        let ordered = trial + archive + cases.filter { $0.group == "holdout" }
        return [
            Self(language: "en", mode: .fast, examples: ordered),
            Self(language: "zh", mode: .quality, examples: ordered),
            Self(language: "en", mode: .quality, examples: ordered),
            Self(language: "zh", mode: .fast, examples: ordered),
            Self(language: "traditional", mode: .fast, examples: macau),
            Self(language: "traditional", mode: .quality, examples: macau)
        ]
    }
}

enum LabOutcome: String, Codable {
    case ok, notReady, notInstalled, unsupported, cancelled, noText, unidentified
    case empty, engine, interrupted, other

    @available(iOS 26.4, macOS 26.4, *)
    static func failure(_ error: Error) -> Self {
        switch error {
        case is CancellationError, TranslationError.alreadyCancelled: return .cancelled
        case TranslationError.notInstalled: return .notInstalled
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
             TranslationError.unsupportedLanguagePairing: return .unsupported
        case TranslationError.nothingToTranslate: return .noText
        case TranslationError.unableToIdentifyLanguage: return .unidentified
        case TranslationError.internalError: return .engine
        case let cocoa as CocoaError where cocoa.code == .xpcConnectionInterrupted || cocoa.code == .xpcConnectionInvalid:
            return .interrupted
        default: return .other
        }
    }

    var retryable: Bool {
        switch self {
        case .notReady, .empty, .engine, .interrupted: return true
        default: return false
        }
    }

    var title: String {
        switch self {
        case .ok: return "訳文を取得"
        case .notReady: return "翻訳の準備が未完了"
        case .notInstalled: return "言語データが利用不可"
        case .unsupported: return "非対応の言語・組み合わせ"
        case .cancelled: return "翻訳処理が中断"
        case .noText: return "翻訳対象なし"
        case .unidentified: return "入力言語を判別できません"
        case .empty: return "訳文が空"
        case .engine: return "翻訳エンジンの内部エラー"
        case .interrupted: return "端末内の翻訳サービスが中断"
        case .other: return "その他の翻訳エラー"
        }
    }
}

struct LabAttempt: Codable {
    let outcome: LabOutcome
    let startMs: Double
    let readyMs: Double?
    let callMs: Double?
    var readyChecks: Int? = nil

    var endMs: Double { startMs + (readyMs ?? 0) + (callMs ?? 0) }
}

struct LabReply {
    let attempt: LabAttempt
    let text: String?
}

struct LabRepeat: Codable {
    let language: String
    let id: String
    let attempt: LabAttempt
    let sameText: Bool?
}

enum LabAvailability: String, Codable {
    case installed, missing, unsupported

    @MainActor
    static func history(recheck: Bool, elapsedMs: () -> Double, sleep: (Double) async throws -> Void,
                        probe: () async throws -> Self) async throws -> [Self] {
        var states: [Self] = []
        let policy: LabReadiness = recheck ? .language : .once
        _ = try await policy.check(elapsedMs: elapsedMs, sleep: sleep) {
            let state = try await probe()
            states.append(state)
            return state != .unsupported
        }
        return states
    }
}

enum LabReadiness {
    case skip, once, recovery, language

    @MainActor
    func check(elapsedMs: () -> Double, sleep: (Double) async throws -> Void,
               probe: () async throws -> Bool) async throws -> (ready: Bool, checks: Int) {
        let checkpoints: [Int]
        switch self {
        case .skip: return (true, 0)
        case .once: checkpoints = [0]
        case .language: checkpoints = [0, 200, 700]
        case .recovery: checkpoints = [0, 80, 200, 400, 700, 1100, 1550, 2000, 2500, 3000]
        }
        var checks = 0
        for checkpoint in checkpoints {
            try Task.checkCancellation()
            if checkpoint > 0 {
                let remaining = Double(checkpoint) - elapsedMs()
                guard remaining > 0 else { continue }
                try await sleep(remaining)
                try Task.checkCancellation()
            }
            checks += 1
            let ready = try await probe()
            try Task.checkCancellation()
            if ready { return (true, checks) }
        }
        return (false, checks)
    }
}

@MainActor
final class LabRecovery {
    private var started = false
    private var retried = false
    private var previousInputError = false
    private(set) var stopped = false

    func translate(_ source: String, attempt: (String, LabReadiness) async throws -> LabReply,
                   restart: () async throws -> Void) async throws -> [LabReply] {
        try Task.checkCancellation()
        guard !stopped else { return [] }
        var reply = try await attempt(source, started ? .skip : .once)
        started = true
        var replies = [reply]
        try Task.checkCancellation()
        if !retried && reply.attempt.outcome.retryable {
            retried = true
            try await restart()
            try Task.checkCancellation()
            reply = try await attempt(source, .recovery)
            replies.append(reply)
            try Task.checkCancellation()
        }
        switch reply.attempt.outcome {
        case .ok:
            previousInputError = false
        case .noText, .unidentified:
            stopped = previousInputError || replies.count > 1
            previousInputError = true
        default:
            stopped = true
        }
        return replies
    }
}

struct LabReading: Codable {
    let id: String
    let language: String
    let mode: LabMode
    let first: Bool
    let status: String
    let setupMs: Double?
    let translationMs: Double?
    let pinyinMs: Double?
    let text: String?
    let reading: String?
    var decision: LabDecision? = nil
    var reviewMs: Double? = nil
    var attempts: [LabAttempt]? = nil
    var availability: [LabAvailability]? = nil

    var recovered: Bool { attempts?.count == 2 && status == "ok" }

    static func warmReviewTimes(_ rows: [LabReading]) -> [Double] {
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row.status == "ok", !seen.insert(row.language).inserted, !row.recovered else { return nil }
            return row.reviewMs
        }
    }

    static let probes = [
        ("我得等下一班车。", 1, "děi"), ("我只想换一张票。", 1, "zhǐ"),
        ("我还没还书。", 3, "huán"), ("我得先去排队。", 1, "děi"),
        ("我想请一天假。", 5, "jià"), ("这家银行几点关门？", 3, "háng"),
        ("今天不行。", 3, "xíng"), ("我要重新订票。", 2, "chóng"),
        ("我还没还书。", 1, "hái"), ("请把书还给我。", 3, "huán"),
        ("我只要两个。", 1, "zhǐ"), ("两只猫。", 1, "zhī")
    ]

    static func sampleReadings() -> [String?] {
        probes.map { mandarin($0.0) }
    }

    static func score(_ values: [String?]) -> Int {
        guard values.count == probes.count else { return 0 }
        var correct = 0
        for (probe, result) in zip(probes, values) {
            let latin = result?.lowercased().precomposedStringWithCanonicalMapping ?? ""
            let tokens = latin.split(whereSeparator: { !$0.isLetter })
            if tokens.indices.contains(probe.1) && String(tokens[probe.1]) == probe.2 { correct += 1 }
        }
        return correct
    }

    static func mandarin(_ text: String) -> String? {
        text.applyingTransform(.mandarinToLatin, reverse: false)
    }
}

struct LabReport: Codable {
    let schema: String
    let pathState: String
    let sources: [String]
    let diagnostic: [String?]
    let rows: [LabReading]
    let scores: [LabPronunciation]?
    let repeats: [LabRepeat]?

    init(cases: [LabCase], rows: [LabReading], scores: [LabPronunciation]? = nil, repeats: [LabRepeat]? = nil) {
        schema = scores == nil ? "phrabit-offline-2" : repeats == nil ? "phrabit-offline-quality-1" : "phrabit-offline-quality-4"
        pathState = "unsatisfied"
        sources = cases.map(\.source)
        diagnostic = scores?.prefix(LabReading.probes.count).map(\.raw) ?? LabReading.sampleReadings()
        self.rows = rows
        self.scores = scores
        self.repeats = repeats
    }

    func common(_ mode: LabMode, cases: [LabCase]) -> [Double] {
        let identifiers = Set(cases.filter { $0.group == "archive" }.map(\.id))
        return rows.filter { $0.mode == mode && $0.status == "ok" && !$0.first &&
            $0.language != "traditional" && identifiers.contains($0.id) }.compactMap(\.translationMs)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return (sorted[(values.count - 1) / 2] + sorted[values.count / 2]) / 2
    }

    static func p90(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[Int(ceil(Double(values.count) * 0.9)) - 1]
    }
}
