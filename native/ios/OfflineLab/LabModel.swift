import Foundation
import Network
import SwiftUI
import Translation

extension LabMode {
    var strategy: TranslationSession.Strategy { self == .quality ? .highFidelity : .lowLatency }
}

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

@MainActor
final class LabModel: ObservableObject {
    enum Phase { case idle, preparing, measuring, starting, recording, recognizing }

    let cases: [LabCase]
    private let japanese = Locale.Language(identifier: "ja")
    private let monitor = NWPathMonitor()
    private let speech = LabSpeech()
    private var work: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var run = UUID()
    private var translation: TranslationSession?
    @Published private(set) var preparation: TranslationSession.Configuration?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    @Published private(set) var offline: Bool?
    @Published private(set) var report: LabReport?
    @Published private(set) var voiceResult = ""
    @Published private(set) var ready: Set<String> = []
    @Published var language = LabTarget.zh
    @Published var mode = LabMode.fast

    init() {
        if let url = Bundle.main.url(forResource: "Cases", withExtension: "json") {
            cases = (try? LabCase.load(Data(contentsOf: url))) ?? []
        } else {
            cases = []
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status == .unsatisfied
            Task { @MainActor in
                guard let self else { return }
                self.offline = offline
                if !offline && self.needsIsolation { self.cancel(LabIssue.disconnected.rawValue) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "LabPath"))
    }

    private var needsIsolation: Bool { phase != .idle && phase != .preparing }

    private func checkIsolation() throws {
        try Task.checkCancellation()
        guard offline == true, monitor.currentPath.status == .unsatisfied else { throw LabIssue.disconnected }
    }

    private func watchForStalls() {
        watchdog?.cancel()
        let ticket = run
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard let self, self.run == ticket else { return }
            self.cancel("45秒間応答がないため中止しました。言語データと空き容量を確認してください。")
        }
    }

    private func start(_ next: Phase, _ task: @escaping @MainActor () async throws -> String) {
        let ticket = UUID()
        run = ticket
        phase = next
        if next == .measuring || next == .recognizing { watchForStalls() }
        work = Task {
            do {
                let result = try await task()
                guard self.run == ticket else { return }
                self.watchdog?.cancel()
                self.watchdog = nil
                self.work = nil
                self.message = result
                if self.phase != .recording { self.phase = .idle }
            } catch {
                guard self.run == ticket else { return }
                self.cancel((error as? LabIssue)?.rawValue ?? "端末で処理できませんでした。言語データと空き容量を確認してください。")
            }
        }
    }

    func cancel(_ reason: String) {
        run = UUID()
        watchdog?.cancel()
        watchdog = nil
        work?.cancel()
        work = nil
        translation?.cancel()
        translation = nil
        speech.discard()
        preparation = nil
        phase = .idle
        message = reason
        voiceResult = ""
    }

    func backgrounded() {
        voiceResult = ""
        if phase != .idle { cancel("画面を離れたため中止しました。") }
    }

    func prepare(_ target: LabTarget) {
        guard phase == .idle else { return }
        run = UUID()
        phase = .preparing
        message = target.title + "を準備しています…"
        preparation = .init(source: japanese, target: target.language, preferredStrategy: .lowLatency)
    }

    func download(_ session: TranslationSession) async {
        guard phase == .preparing, let configuration = preparation,
              configuration.target == session.targetLanguage, !Task.isCancelled else { return }
        let ticket = run
        let target = LabTarget.allCases.first { $0.language == session.targetLanguage }
        do {
            try await session.prepareTranslation()
            try Task.checkCancellation()
            guard run == ticket else { return }
            if let target { ready.insert(target.rawValue) }
            message = "翻訳の準備ができました。"
        } catch {
            guard run == ticket else { return }
            message = "この言語を準備できませんでした。端末の対応状況を確認してください。"
        }
        preparation = nil
        phase = .idle
    }

    func prepareSpeech() {
        guard phase == .idle else { return }
        message = "日本語の音声認識を準備しています…"
        start(.preparing) {
            try await self.speech.prepare()
            try Task.checkCancellation()
            self.ready.insert("speech")
            return "日本語の音声認識を準備できました。"
        }
    }

    private func installed(_ target: LabTarget, _ mode: LabMode) async -> LanguageAvailability.Status {
        let availability = LanguageAvailability(preferredStrategy: mode.strategy)
        return await availability.status(from: japanese, to: target.language)
    }

    private func session(_ target: LabTarget, _ mode: LabMode) -> TranslationSession {
        TranslationSession(installedSource: japanese, target: target.language, preferredStrategy: mode.strategy)
    }

    private func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func reading(_ text: String, _ target: LabTarget) -> String? {
        guard target != .en else { return nil }
        return LabReading.mandarin(text)
    }

    func measure() {
        guard phase == .idle, offline == true, !cases.isEmpty else { return }
        report = nil
        voiceResult = ""
        message = "言語の準備状況を確認中…"
        start(.measuring) { [self] in
            var rows: [LabReading] = []
            let rounds = LabRound.schedule(cases)
            let count = rounds.reduce(0) { $0 + $1.examples.count }
            for round in rounds {
                try checkIsolation()
                guard let target = LabTarget(rawValue: round.language) else { throw LabIssue.translation }
                watchForStalls()
                let setupStart = DispatchTime.now().uptimeNanoseconds
                let availability = await installed(target, round.mode)
                try checkIsolation()
                let engine = availability == .installed ? session(target, round.mode) : nil
                translation = engine
                let setupMs = elapsed(setupStart)
                for (index, example) in round.examples.enumerated() {
                    try checkIsolation()
                    watchForStalls()
                    message = "\(rows.count + 1) / \(count)　\(target.title)・\(round.mode.title)"
                    var status = availability == .supported ? "missing" : "unsupported"
                    var text: String?
                    var pinyin: String?
                    var milliseconds: Double?
                    var readingMs: Double?
                    if let engine {
                        let start = DispatchTime.now().uptimeNanoseconds
                        do {
                            let response = try await engine.translate(example.source)
                            milliseconds = elapsed(start)
                            let value = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !value.isEmpty else { throw LabIssue.translation }
                            text = value
                            if target != .en {
                                let readingStart = DispatchTime.now().uptimeNanoseconds
                                pinyin = reading(value, target)
                                readingMs = elapsed(readingStart)
                            }
                            status = "ok"
                        } catch {
                            milliseconds = nil
                            status = "failed"
                        }
                    }
                    try checkIsolation()
                    rows.append(LabReading(id: example.id, language: round.language, mode: round.mode, first: index == 0,
                        status: status, setupMs: index == 0 ? setupMs : nil, translationMs: milliseconds,
                        pinyinMs: readingMs, text: text, reading: pinyin))
                    await Task.yield()
                }
                try checkIsolation()
                translation = nil
            }
            let summary = LabReport(cases: cases, rows: rows)
            try checkIsolation()
            report = summary
            let succeeded = rows.filter { $0.status == "ok" }.count
            return "翻訳成功 \(succeeded) / \(count)。未準備・非対応・失敗は集計から分けています。"
        }
    }

    func beginVoice() {
        guard phase == .idle, offline == true else { return }
        message = "録音の準備中…"
        voiceResult = ""
        start(.starting) { [self] in
            try checkIsolation()
            guard await installed(language, mode) == .installed else { throw LabIssue.translation }
            try checkIsolation()
            try await speech.begin()
            try checkIsolation()
            phase = .recording
            message = "録音中。14.8秒で破棄します。"
            try await Task.sleep(for: .milliseconds(14800))
            throw LabIssue.stopped
        }
    }

    func finishVoice() {
        guard phase == .recording else { return }
        work?.cancel()
        message = "端末内で認識しています…"
        let startTime = DispatchTime.now().uptimeNanoseconds
        start(.recognizing) { [self] in
            try checkIsolation()
            let source = try await speech.recognize()
            try checkIsolation()
            let recognition = elapsed(startTime)
            let engine = session(language, mode)
            translation = engine
            let output = try await engine.translate(source)
            try checkIsolation()
            translation = nil
            let value = output.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { throw LabIssue.translation }
            let pinyin = reading(value, language)
            voiceResult = [source, value, pinyin].compactMap { $0 }.joined(separator: "\n")
            return "停止から認識 \(Int(recognition)) ms ／ 翻訳・読みまで合計 \(Int(elapsed(startTime))) ms"
        }
    }
}
