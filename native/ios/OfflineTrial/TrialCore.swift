import Foundation
import JavaScriptCore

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

struct TrialNote: Codable, Equatable {
    enum Kind: String, Codable { case matched, hint, none }
    let usage: String
    let reply: String?
    let replyJapanese: String?
    let confidence: Kind

    static let empty = TrialNote(usage: "", reply: nil, replyJapanese: nil, confidence: .none)

    var isValid: Bool {
        guard usage.count <= 512 else { return false }
        switch confidence {
        case .matched:
            guard let reply, let replyJapanese else { return false }
            return !usage.isEmpty && (1...512).contains(reply.count) && (1...512).contains(replyJapanese.count)
        case .hint: return !usage.isEmpty && reply == nil && replyJapanese == nil
        case .none: return usage.isEmpty && reply == nil && replyJapanese == nil
        }
    }
}

struct TrialPhrase: Codable, Equatable {
    let source: String
    let language: String
    let text: String
    let reading: String?
    let note: TrialNote

    var isValid: Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        source.utf16.count <= 500 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.utf16.count <= 2048 && (reading?.utf16.count ?? 0) <= 4096 &&
        ["en", "zh", "traditional"].contains(language) && (language != "en" || reading == nil) && note.isValid
    }

    func matches(_ other: Self) -> Bool {
        source == other.source && language == other.language && text == other.text
    }
}

struct TrialAnswer {
    let source: String
    let language: String
    let original: String
    let decision: LabDecision
    let rawReading: String?
    private(set) var selected: Int?

    var requiresChoice: Bool { decision.topic != nil || decision.prompt != nil || !decision.options.isEmpty }
    var originalAllowed: Bool { !["transport", "route", "unsafe", "intent"].contains(decision.topic ?? "") }
    var confirmed: Bool { !requiresChoice || selected != nil }
    var text: String {
        if let selected, selected > 0 { return decision.options[selected - 1].text }
        return original
    }
    var reading: String? {
        guard language != "en" else { return nil }
        if let selected, selected > 0 { return decision.options[selected - 1].reading }
        guard decision.reading?.uncertain.isEmpty == true else { return nil }
        return decision.reading?.text
    }

    init(source: String, language: String, original: String, decision: LabDecision, rawReading: String? = nil) {
        self.source = source
        self.language = language
        self.original = original
        self.decision = decision
        self.rawReading = rawReading
    }

    mutating func choose(_ index: Int) {
        guard requiresChoice && (0...decision.options.count).contains(index), index != 0 || originalAllowed else { return }
        selected = index
    }

    mutating func reconsider() {
        selected = nil
    }
}

final class TrialRules {
    private let runtime: JSContext
    private let meaning: JSValue
    private let notes: JSValue

    func examples(language: String) throws -> [TrialPhrase] {
        let phrases: [TrialPhrase] = try invoke(notes, "examples", [language])
        guard !phrases.isEmpty, phrases.allSatisfy({ $0.isValid && $0.language == language }) else {
            throw TrialIssue.rules
        }
        return phrases
    }

    init(directory: URL) throws {
        guard let context = JSContext() else { throw TrialIssue.rules }
        func module(_ name: String) throws -> JSValue {
            let script = try String(contentsOf: directory.appendingPathComponent(name + ".js"), encoding: .utf8)
            guard let program = context.evaluateScript(script), context.exception == nil, program.isObject else {
                throw TrialIssue.rules
            }
            return program
        }
        let base = try module("Quality")
        let factory = try module("Meaning")
        guard let checker = factory.call(withArguments: [base]), context.exception == nil, checker.isObject else {
            throw TrialIssue.rules
        }
        runtime = context
        meaning = checker
        notes = try module("StudyNotes")
    }

    private func invoke<Value: Decodable>(_ engine: JSValue, _ name: String, _ arguments: [String]) throws -> Value {
        runtime.exception = nil
        guard let output = engine.invokeMethod(name, withArguments: arguments), runtime.exception == nil,
              output.isString, let json = output.toString(), json.utf8.count <= 65536,
              let result = try? JSONDecoder().decode(Value.self, from: Data(json.utf8)) else {
            throw TrialIssue.rules
        }
        return result
    }

    func localAnswer(_ source: String, language: String) throws -> TrialAnswer? {
        struct Resolution: Decodable {
            let direct: LabDecision.Choice?
            let intent: LabDecision?
        }
        guard (1...500).contains(source.utf16.count), ["en", "zh", "traditional"].contains(language) else {
            throw TrialIssue.input
        }
        let result: Resolution = try invoke(meaning, "resolve", [source, language])
        if let intent = result.intent {
            guard intent.topic == "intent", intent.options.count >= 2 else { throw TrialIssue.rules }
            return TrialAnswer(source: source, language: language, original: "", decision: intent)
        }
        guard let direct = result.direct else { return nil }
        guard !direct.text.isEmpty, language == "en" || direct.reading?.isEmpty == false else { throw TrialIssue.rules }
        let reading = direct.reading.map { LabDecision.Pinyin(text: $0, changes: 0, uncertain: []) }
        let decision = LabDecision(topic: nil, prompt: nil, options: [], reading: reading)
        return TrialAnswer(source: source, language: language, original: direct.text, decision: decision)
    }

    func review(_ source: String, language: String, translation: String, suppliedReading: String? = nil) throws -> TrialAnswer {
        let value = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, source.utf16.count <= 500, !value.isEmpty, value.utf16.count <= 2048,
              ["en", "zh", "traditional"].contains(language) else { throw TrialIssue.response }
        let reading = language == "en" ? "" : suppliedReading ?? LabReading.mandarin(value) ?? ""
        let decision: LabDecision = try invoke(meaning, "review", [source, language, value, reading])
        return TrialAnswer(source: source, language: language, original: value, decision: decision,
                           rawReading: reading.isEmpty ? nil : reading)
    }

    func phrase(_ answer: TrialAnswer) throws -> TrialPhrase {
        guard answer.confirmed else { throw TrialIssue.review }
        let result: TrialNote? = answer.selected == 0 ? nil :
            try? invoke(notes, "explain", [answer.source, answer.language, answer.text])
        let note = result.flatMap { $0.isValid ? $0 : nil } ?? .empty
        let phrase = TrialPhrase(source: answer.source, language: answer.language, text: answer.text,
                                 reading: answer.reading, note: note)
        guard phrase.isValid else { throw TrialIssue.response }
        return phrase
    }
}
