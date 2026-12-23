import Foundation

enum TrialSpeechIssue: String, LocalizedError {
    case unavailable = "この端末では日本語の音声認識を利用できません。"
    case missing = "先に日本語の音声認識データを準備してください。"
    case preparation = "音声認識データを準備できませんでした。もう一度お試しください。"
    case denied = "マイクを使えません。設定でマイクの使用を許可してください。"
    case busy = "音声の処理中です。完了してからお試しください。"
    case capture = "録音を開始できませんでした。マイクを確認してください。"
    case empty = "認識する録音がありません。もう一度話してください。"
    case silent = "声を聞き取れませんでした。もう一度話してください。"
    case storage = "録音を安全に処理できませんでした。もう一度お試しください。"
    case recognition = "日本語を認識できませんでした。もう一度話してください。"

    var errorDescription: String? { rawValue }
}

@MainActor
final class TrialSpeechPolicy {
    enum Action { case prepare, begin, recognize }
    private enum Phase { case idle, preparing, starting, recording, recognizing }

    private static weak var owner: TrialSpeechPolicy?
    private var phase = Phase.idle
    private var current: UUID?
    private let reset: () -> Void

    static var isIdle: Bool { owner == nil }

    init(reset: @escaping () -> Void) {
        self.reset = reset
    }

    func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard current == ticket else { throw CancellationError() }
    }

    func discard() {
        guard Self.owner === self else { return }
        current = nil
        phase = .idle
        Self.owner = nil
        reset()
    }

    private func discard(ifCurrent ticket: UUID) {
        if current == ticket { discard() }
    }

    func run<Value: Sendable>(_ action: Action, _ work: @MainActor (UUID) async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard Self.isIdle || Self.owner === self else { throw TrialSpeechIssue.busy }
        let fallback: TrialSpeechIssue
        switch (phase, action) {
        case (.idle, .prepare):
            phase = .preparing
            fallback = .preparation
        case (.idle, .begin):
            phase = .starting
            fallback = .capture
        case (.recording, .recognize):
            phase = .recognizing
            fallback = .recognition
        case (.idle, .recognize):
            throw TrialSpeechIssue.empty
        default:
            throw TrialSpeechIssue.busy
        }

        let ticket = UUID()
        Self.owner = self
        current = ticket
        do {
            let value = try await withTaskCancellationHandler {
                try check(ticket)
                return try await work(ticket)
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.discard(ifCurrent: ticket)
                }
            }
            try check(ticket)
            if action == .begin {
                phase = .recording
            } else {
                discard()
            }
            return value
        } catch {
            let cancelled = current != ticket || Task.isCancelled
            discard(ifCurrent: ticket)
            if cancelled { throw CancellationError() }
            throw (error as? TrialSpeechIssue) ?? fallback
        }
    }
}

struct TrialTranscript: Sendable {
    let text: String
    let alternatives: [String]

    struct Builder {
        private static let candidateLimit = 12
        private var primary = ""
        private var candidates: [String] = []

        mutating func append(_ segment: String, alternatives: [String]) {
            guard !segment.isEmpty else { return }
            candidates = candidates.map { $0 + segment }
            defer { primary += segment }
            guard !alternatives.isEmpty, candidates.count < Self.candidateLimit else { return }
            let original = TrialRecognitionHints.key(segment)
            for other in alternatives where candidates.count < Self.candidateLimit {
                guard TrialRecognitionHints.valid(other),
                      TrialRecognitionHints.key(other) != original,
                      !candidates.contains(primary + other) else { continue }
                candidates.append(primary + other)
            }
        }

        func finish() throws -> TrialTranscript {
            let text = try TrialSpeechAudio.transcript(primary)
            var alternatives: [String] = []
            for candidate in candidates {
                guard let clean = try? TrialSpeechAudio.transcript(candidate),
                      clean.utf16.count <= 500, clean != text, !alternatives.contains(clean) else { continue }
                alternatives.append(clean)
            }
            return TrialTranscript(text: text, alternatives: alternatives)
        }
    }

    func choices(excluding suggestion: String? = nil) -> [String] {
        guard !alternatives.isEmpty else { return [] }
        let original = TrialRecognitionHints.key(text)
        var seen: Set<String> = [original]
        if let suggestion { seen.insert(TrialRecognitionHints.key(suggestion)) }
        var choices: [String] = []
        for candidate in alternatives {
            guard TrialRecognitionHints.valid(candidate) else { continue }
            let key = TrialRecognitionHints.key(candidate)
            guard seen.insert(key).inserted,
                  !TrialRecognitionHints.isBrokenVariant(key, of: original),
                  TrialRecognitionHints.suggestion(for: candidate, alternatives: [text]) == nil else { continue }
            choices.append(candidate)
            if choices.count == 2 { break }
        }
        return choices
    }
}

enum TrialRecognitionHints {
    static func valid(_ candidate: String) -> Bool {
        guard candidate.utf16.count <= 500, candidate.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        return candidate.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
    }

    static func key(_ text: String) -> String {
        text.folding(options: .widthInsensitive, locale: nil)
            .replacingOccurrences(of: #"(?<![0-9])[、。,\p{Zs}]|[、。,\p{Zs}](?![0-9])|[.!！]+$"#, with: "", options: .regularExpression)
    }

    static func isBrokenVariant(_ candidate: String, of original: String) -> Bool {
        if original.contains("よろしくお願い"),
           candidate.range(of: #"(?:よしく|よろく|よろし)お願い"#, options: .regularExpression) != nil {
            return true
        }
        return min(candidate.count, original.count) * 2 + 4 < max(candidate.count, original.count)
    }

    static func suggestion(for text: String, alternatives: [String] = []) -> String? {
        guard !text.contains(where: { character in "「」『』“”\"".contains(character) }) else { return nil }
        let suspect = text.contains("高傘") ? "高傘" : "高さ"
        guard let occurrence = text.range(of: suspect),
              !text[occurrence.upperBound...].contains(suspect),
              !(text.contains("高傘") && text.contains("高さ")) else { return nil }

        let borrowed = #"(?:借りた|借りていた|借りている|お借りした)[ 　]*(?:高傘|高さ)[ 　]*を[、，,]?[ 　]*"#
        let destination = #"(?:(?:受付け?|フロント|窓口|カウンター)[ 　]*[にへ][、，,]?[ 　]*)"#
        let returning = #"(?:返す|返そう|返さな|返し(?:て|た|ま|に)|(?:返却|お返し)(?:する|し))"#
        let corrected = text.replacingCharacters(in: occurrence, with: "傘")
        let correctedKey = key(corrected)
        let supported = alternatives.contains { valid($0) && key($0) == correctedKey }
        let objectBeforePlace = borrowed + destination + returning
        let objectBeforeVerb = (suspect == "高傘" || supported ? "" : destination) + borrowed + returning
        guard text.range(of: objectBeforePlace, options: .regularExpression) != nil ||
                text.range(of: objectBeforeVerb, options: .regularExpression) != nil else { return nil }
        return corrected
    }
}

enum TrialSpeechAudio {
    static let limitMilliseconds = 14_800

    struct FrameLimit {
        let sampleRate: Double
        private(set) var frames = 0

        init(sampleRate: Double) throws {
            guard sampleRate.isFinite, sampleRate > 0, sampleRate <= 384_000 else {
                throw TrialSpeechIssue.capture
            }
            self.sampleRate = sampleRate
        }

        mutating func accept(_ count: Int, at rate: Double) throws -> Int {
            guard rate == sampleRate, count >= 0 else { throw TrialSpeechIssue.capture }
            let limit = Int(sampleRate * Double(limitMilliseconds) / 1000)
            let accepted = min(count, limit - frames)
            frames += accepted
            return accepted
        }
    }

    static func hasSignal(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        var count = 0
        for sample in samples where sample.isFinite && abs(sample) > 0.0005 {
            count += 1
            if count >= 16 { return true }
        }
        return false
    }

    static func transcript(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }) else { throw TrialSpeechIssue.silent }
        return trimmed
    }

    static func removeOrphans(in directory: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return }
        let root = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink == false else { throw TrialSpeechIssue.storage }
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "caf" {
            guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else { continue }
            let flags = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink == false else { continue }
            try manager.removeItem(at: file)
        }
    }
}
