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

enum DeviceTranslationIssue: String, Error, CaseIterable {
    case mismatch = "T05-01"
    case request = "T05-02"
    case busy = "T05-03"
    case inactive = "T05-04"
    case languageMissing = "T05-11"
    case languageUnsupported = "T05-12"
    case notReady = "T05-21"
    case notInstalled = "T05-22"
    case unsupported = "T05-23"
    case noText = "T05-24"
    case unidentified = "T05-25"
    case engine = "T05-26"
    case service = "T05-27"
    case cancelled = "T05-28"
    case other = "T05-29"
    case empty = "T05-31"
    case output = "T05-32"

    @available(iOS 26.4, macOS 26.4, *)
    static func engineFailure(_ error: Error) -> Self {
        switch error {
        case is CancellationError, TranslationError.alreadyCancelled: return .cancelled
        case TranslationError.notInstalled: return .notInstalled
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
             TranslationError.unsupportedLanguagePairing: return .unsupported
        case TranslationError.nothingToTranslate: return .noText
        case TranslationError.unableToIdentifyLanguage: return .unidentified
        case TranslationError.internalError: return .engine
        case let cocoa as CocoaError where cocoa.code == .xpcConnectionInterrupted || cocoa.code == .xpcConnectionInvalid:
            return .service
        default: return .other
        }
    }

    static func rejection(_ error: Error, action: String, route: String?) -> String? {
        guard action == "translate", route == "device" else { return nil }
        if error is CancellationError { return Self.cancelled.rawValue }
        return (error as? Self)?.rawValue
    }
}

struct IntegratedTranslationRequest {
    let id: UUID
    let rawID: String
    let source: String
    let direction: String
    let route: String

    init(_ message: [String: String], confirmedText: String?) throws {
        guard message.count == 5, message["action"] == "translate",
              let rawID = message["id"], let id = UUID(uuidString: rawID),
              let source = message["source"], (1...500).contains(source.utf16.count),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let direction = message["direction"], ["ja-to-zh", "ja-to-en", "zh-to-ja", "en-to-ja"].contains(direction),
              let route = message["route"], route == "device" || route == "preferTerra" && direction == "ja-to-zh"
        else { throw DeviceTranslationIssue.request }
        guard let confirmedText, source == confirmedText else { throw DeviceTranslationIssue.mismatch }
        self.id = id
        self.rawID = rawID
        self.source = source
        self.direction = direction
        self.route = route
    }
}

enum LabAvailability {
    case installed, missing, unsupported

    @MainActor
    static func resolve(wait: (Int) async throws -> Void, probe: () async throws -> Self) async throws -> Self {
        var latest = Self.unsupported
        for checkpoint in [0, 200, 700] {
            try Task.checkCancellation()
            if checkpoint > 0 { try await wait(checkpoint) }
            try Task.checkCancellation()
            latest = try await probe()
            try Task.checkCancellation()
            if latest == .installed { break }
        }
        return latest
    }

    func requireInstalled() throws {
        switch self {
        case .installed: return
        case .missing: throw DeviceTranslationIssue.languageMissing
        case .unsupported: throw DeviceTranslationIssue.languageUnsupported
        }
    }
}

enum LabReadiness {
    @MainActor
    static func translateOnce(wait: (Int) async throws -> Void, ready: () async throws -> Bool,
                              validate: @MainActor () throws -> Void, translate: () async throws -> String) async throws -> String {
        for checkpoint in [0, 80, 200, 400, 700, 1100, 1550, 2000, 2500, 3000] {
            try Task.checkCancellation()
            if checkpoint > 0 { try await wait(checkpoint) }
            try Task.checkCancellation()
            try validate()
            guard try await ready() else { continue }
            try Task.checkCancellation()
            try validate()
            let response = try await translate()
            try Task.checkCancellation()
            try validate()
            let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw DeviceTranslationIssue.empty }
            return text
        }
        try Task.checkCancellation()
        try validate()
        throw DeviceTranslationIssue.notReady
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
