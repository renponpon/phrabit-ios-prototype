import Foundation
import Translation

enum LabTarget: String, CaseIterable {
    case en, zh, traditional

    var title: String {
        switch self {
        case .en: return "英語"
        case .zh: return "中国語・簡体"
        case .traditional: return "中国語・繁体"
        }
    }

    var language: Locale.Language {
        Locale.Language(identifier: self == .en ? "en" : self == .zh ? "zh-Hans" : "zh-Hant")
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


enum LabReading {
    static func mandarin(_ text: String) -> String? {
        text.applyingTransform(.mandarinToLatin, reverse: false)
    }
}

enum TrialIssue: String, LocalizedError {
    case unavailable = "この言語を利用できません。言語の準備状況をご確認ください。"
    case missing = "翻訳データが未準備です。右上のメニューから言語を準備してください。"
    case input = "日本語を短く区切って入力してください。"
    case timeout = "処理に時間がかかっています。入力を残して中止しました。"
    case response = "端末内で翻訳できませんでした。入力を確認してもう一度お試しください。"
    case rules = "訳文の確認機能を読み込めません。ドリルには追加していません。"
    case review = "意味を確かめてから、使う表現を選んでください。"
    case persistence = "保存内容を開けないため、上書きせずに停止しました。"
    case space = "保存できませんでした。空き容量を確認してください。"
    case limit = "保存上限の500枚に達しました。不要なカードを削除してください。"
    case locked = "右上の「端末内」でショートカット録音をオンにして、翻訳画面の「音声」でマイクを許可してください。"

    var errorDescription: String? { rawValue }
}
