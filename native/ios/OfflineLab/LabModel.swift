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
    let quality = try? LabQuality(directory: Bundle.main.bundleURL)
    private let japanese = Locale.Language(identifier: "ja")
    private let monitor = NWPathMonitor()
    #if !PHRABIT_FIXED_LAB
    private let speech = LabSpeech()
    #endif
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
        #if !PHRABIT_FIXED_LAB
        speech.discard()
        #endif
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
        let ticket = run
        phase = .preparing
        ready.remove(target.rawValue)
        message = target.title + "の準備状況を確認しています…"
        work = Task { await self.checkLanguages(target, ticket: ticket, canPrepare: true) }
    }

    private func checkLanguages(_ target: LabTarget, ticket: UUID, canPrepare: Bool) async {
        let fast = await installed(target, .fast)
        let quality = await installed(target, .quality)
        guard run == ticket, phase == .preparing, !Task.isCancelled else { return }
        work = nil
        if fast == .supported || quality == .supported {
            let missing: LabMode = fast == .supported ? .fast : .quality
            let label = target.title + "・" + missing.title
            if canPrepare {
                message = label + "を準備しています…"
                preparation = .init(source: japanese, target: target.language, preferredStrategy: missing.strategy)
                return
            }
            message = label + "はまだ準備できていません。接続したまま、少し待って同じ言語をもう一度押してください。"
        } else if fast == .installed && quality == .installed {
            ready.insert(target.rawValue)
            message = target.title + "の両方式を準備できました。"
        } else {
            message = target.title + "には非対応の方式があります。使える方式だけ測定します。"
        }
        preparation = nil
        phase = .idle
    }

    func download(_ session: TranslationSession) async {
        guard phase == .preparing, let configuration = preparation, !Task.isCancelled else { return }
        let ticket = run
        guard configuration.target == session.targetLanguage,
              let target = LabTarget.allCases.first(where: { $0.language == configuration.target }) else {
            cancel("準備する言語を確認できませんでした。")
            return
        }
        do {
            try await session.prepareTranslation()
            try Task.checkCancellation()
            guard run == ticket else { return }
            await checkLanguages(target, ticket: ticket, canPrepare: false)
        } catch {
            guard run == ticket else { return }
            cancel("この言語を準備できませんでした。通信・空き容量・端末の対応状況を確認してください。")
        }
    }

    #if !PHRABIT_FIXED_LAB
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
    #endif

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
        runMeasurement(nil)
    }

    func measureQuality(englishFirst: Bool) {
        guard let quality else { return }
        runMeasurement(quality, englishFirst: englishFirst)
    }

    private func attempt(_ source: String, readiness: LabReadiness, since origin: UInt64) async throws -> LabReply {
        try checkIsolation()
        guard let engine = translation else { throw LabIssue.translation }
        let startMs = elapsed(origin)
        var readyMs: Double?
        var readyChecks: Int?
        if readiness != .skip {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try await readiness.check(elapsedMs: { self.elapsed(start) }, sleep: { delay in
                try await Task.sleep(for: .milliseconds(delay))
            }, probe: {
                try self.checkIsolation()
                let ready = await engine.isReady
                try self.checkIsolation()
                return ready
            })
            readyMs = elapsed(start)
            readyChecks = result.checks
            try checkIsolation()
            if !result.ready {
                let trace = LabAttempt(outcome: .notReady, startMs: startMs, readyMs: readyMs,
                                       callMs: nil, readyChecks: readyChecks)
                return LabReply(attempt: trace, text: nil)
            }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let text: String?
        let outcome: LabOutcome
        let callMs: Double
        do {
            let response = try await engine.translate(source)
            callMs = elapsed(start)
            let value = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            text = value.isEmpty ? nil : value
            outcome = value.isEmpty ? .empty : .ok
        } catch {
            callMs = elapsed(start)
            text = nil
            outcome = LabOutcome.failure(error)
        }
        try checkIsolation()
        let trace = LabAttempt(outcome: outcome, startMs: startMs, readyMs: readyMs,
                               callMs: callMs, readyChecks: readyChecks)
        return LabReply(attempt: trace, text: text)
    }

    private func restart(_ target: LabTarget, mode: LabMode) throws {
        try checkIsolation()
        translation?.cancel()
        message = target.title + "の準備を確認中です。準備が整い次第、同じ文で1回だけ再試行します…"
        watchForStalls()
        translation = session(target, mode)
    }

    private func runMeasurement(_ study: LabQuality?, englishFirst: Bool = true) {
        guard phase == .idle, offline == true, !cases.isEmpty else { return }
        report = nil
        voiceResult = ""
        message = "言語の準備状況を確認中…"
        start(.measuring) { [self] in
            let origin = DispatchTime.now().uptimeNanoseconds
            var rows: [LabReading] = []
            var repeats: [LabRepeat] = []
            let rounds = study?.rounds(cases, englishFirst: englishFirst) ?? LabRound.schedule(cases)
            let count = rounds.reduce(0) { $0 + $1.examples.count }
            for round in rounds {
                try checkIsolation()
                guard let target = LabTarget(rawValue: round.language) else { throw LabIssue.translation }
                watchForStalls()
                let setupStart = DispatchTime.now().uptimeNanoseconds
                let history = try await LabAvailability.history(recheck: study != nil, elapsedMs: {
                    self.elapsed(setupStart)
                }, sleep: { delay in
                    self.message = target.title + "の利用可否を再確認しています…"
                    try await Task.sleep(for: .milliseconds(delay))
                }, probe: {
                    try self.checkIsolation()
                    let state = await self.installed(target, round.mode)
                    try self.checkIsolation()
                    if state == .installed { return .installed }
                    if state == .supported { return .missing }
                    return .unsupported
                })
                try checkIsolation()
                guard let availability = history.last else { throw LabIssue.translation }
                translation = availability == .installed ? session(target, round.mode) : nil
                let setupMs = elapsed(setupStart)
                let recovery = LabRecovery()
                let firstIndex = rows.count
                for (index, example) in round.examples.enumerated() {
                    try checkIsolation()
                    if !recovery.stopped {
                        watchForStalls()
                        message = "\(rows.count + 1) / \(count)　\(target.title)・\(round.mode.title)"
                    }
                    var status = availability.rawValue
                    var text: String?
                    var pinyin: String?
                    var milliseconds: Double?
                    var readingMs: Double?
                    var traces: [LabAttempt]?
                    if recovery.stopped {
                        status = "skipped"
                    } else if translation != nil {
                        let replies: [LabReply]
                        if study != nil {
                            replies = try await recovery.translate(example.source, attempt: { source, readiness in
                                try await self.attempt(source, readiness: readiness, since: origin)
                            }, restart: {
                                try self.restart(target, mode: round.mode)
                            })
                            traces = replies.map(\.attempt)
                        } else {
                            replies = [try await attempt(example.source, readiness: .skip, since: origin)]
                        }
                        if let reply = replies.last, let value = reply.text {
                            status = "ok"
                            milliseconds = reply.attempt.callMs
                            text = value
                            if target != .en {
                                let readingStart = DispatchTime.now().uptimeNanoseconds
                                pinyin = reading(value, target)
                                readingMs = elapsed(readingStart)
                            }
                        } else {
                            status = "failed"
                        }
                    }
                    try checkIsolation()
                    var row = LabReading(id: example.id, language: round.language, mode: round.mode, first: index == 0,
                        status: status, setupMs: index == 0 ? setupMs : nil, translationMs: milliseconds,
                        pinyinMs: readingMs, text: text, reading: pinyin, attempts: traces,
                        availability: study != nil && index == 0 ? history : nil)
                    if let study, let text {
                        let reviewStart = DispatchTime.now().uptimeNanoseconds
                        row.decision = try study.review(source: example.source, language: round.language,
                                                        text: text, reading: pinyin)
                        row.reviewMs = elapsed(reviewStart)
                    }
                    rows.append(row)
                    await Task.yield()
                }
                try checkIsolation()
                if study != nil, target != .traditional, !recovery.stopped, let example = round.examples.first,
                   let original = rows[firstIndex].text {
                    watchForStalls()
                    message = target.title + "の先頭の文をもう一度確認しています…"
                    let control = try await attempt(example.source, readiness: .once, since: origin)
                    repeats.append(LabRepeat(language: round.language, id: example.id, attempt: control.attempt,
                                             sameText: control.text.map { $0 == original }))
                }
                try checkIsolation()
                translation = nil
            }
            let summary = try LabReport(cases: cases + (study?.extras ?? []), rows: rows,
                                        scores: study?.diagnostics(), repeats: study == nil ? nil : repeats)
            try checkIsolation()
            report = summary
            let succeeded = rows.filter { $0.status == "ok" }.count
            if study != nil {
                let recovered = rows.filter(\.recovered).count
                let skipped = rows.filter { $0.status == "skipped" }.count
                return "訳文を取得 \(succeeded) / \(count) 件（うち再試行で取得 \(recovered) 件）。連続失敗を防ぐため未実施 \(skipped) 件。"
            }
            return "訳文を取得 \(succeeded) / \(count) 件。訳の正しさを示す件数ではありません。"
        }
    }

    #if !PHRABIT_FIXED_LAB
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
    #endif
}
