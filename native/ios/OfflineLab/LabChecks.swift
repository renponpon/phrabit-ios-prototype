import Foundation
import Translation

@main
struct LabChecks {
    @MainActor
    static func main() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: "Cases.json"))
        let cases = try LabCase.load(data)
        precondition(cases.compactMap(\.card).count == 8)
        precondition((try? LabCase.load(Data("[]".utf8))) == nil)
        let schedule = LabRound.schedule(cases)
        precondition(schedule.count == 6)
        precondition(schedule.map(\.examples.count) == [30, 30, 30, 30, 4, 4])
        precondition(schedule.prefix(4).allSatisfy { $0.examples.suffix(12).allSatisfy { $0.group == "holdout" } })
        precondition(schedule.allSatisfy { $0.examples.first?.group != "archive" })
        let keys = schedule.flatMap { round in
            round.examples.map { round.language + "." + round.mode.rawValue + "." + $0.id }
        }
        precondition(Set(keys).count == 128)
        precondition(LabReport.median([]) == nil && LabReport.p90([]) == nil)
        precondition(LabReport.median([10]) == 10)
        precondition(LabReport.median([30, 10, 20]) == 20)
        precondition(LabReport.median([40, 20, 10, 30]) == 25)
        precondition(LabReport.p90([1, 2, 3, 4, 5, 6, 7, 8, 10, 9]) == 9)
        let row = LabReading(id: "currency", language: "zh", mode: .fast, first: true, status: "ok",
                             setupMs: 25, translationMs: 15, pinyinMs: 10, text: "你好", reading: "nǐ hǎo")
        let report = LabReport(cases: cases, rows: [row])
        precondition(report.common(.fast, cases: cases).isEmpty)
        let commonRow = LabReading(id: "return", language: "en", mode: .quality, first: false, status: "ok",
                                   setupMs: nil, translationMs: 130, pinyinMs: nil, text: "return", reading: nil)
        let combined = LabReport(cases: cases, rows: [row, commonRow])
        precondition(combined.common(.quality, cases: cases) == [130])
        precondition(combined.common(.fast, cases: cases).isEmpty)
        let bytes = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(LabReport.self, from: bytes)
        precondition(decoded.schema == "phrabit-offline-2" && decoded.scores == nil)
        let legacy = String(decoding: bytes, as: UTF8.self)
        precondition(!legacy.contains("\"decision\"") && !legacy.contains("\"scores\"") && !legacy.contains("\"reviewMs\""))
        precondition(decoded.rows.first?.reading == row.reading)
        precondition(decoded.sources == cases.map(\.source))
        let probes = LabReading.probes
        precondition(probes.count == 12 && decoded.diagnostic.count == probes.count)
        precondition(LabReading.score([]) == 0)
        let expected = probes.map { Array(repeating: "other", count: $0.1).joined(separator: " ") + " " + $0.2 }
        precondition(LabReading.score(expected) == probes.count)
        let correct = LabReading.score(decoded.diagnostic)
        print("macOS Foundation diagnostic only: \(correct)/\(probes.count) context readings; not an iPhone result.")
        try checkQuality(cases)
        try await checkAvailability()
        try await checkRecovery(cases)
        print("Offline lab: corpus, schedule, statistics and export checks passed.")
    }

    @MainActor
    static func checkAvailability() async throws {
        let scenarios: [([LabAvailability], Double)] = [
            ([.installed], 0), ([.missing], 0), ([.unsupported, .installed], 200),
            ([.unsupported, .missing], 200), ([.unsupported, .unsupported, .installed], 700),
            ([.unsupported, .unsupported, .unsupported], 700)
        ]
        for (expected, duration) in scenarios {
            var clock = 0.0
            var remaining = expected
            let states = try await LabAvailability.history(recheck: true, elapsedMs: { clock },
                sleep: { clock += $0 }, probe: { remaining.removeFirst() })
            precondition(states == expected && clock == duration)
        }
        let legacy = try await LabAvailability.history(recheck: false, elapsedMs: { 0 },
            sleep: { _ in preconditionFailure("Unexpected delay") }, probe: { .unsupported })
        precondition(legacy == [.unsupported])
        var probes = 0
        do {
            _ = try await LabAvailability.history(recheck: true, elapsedMs: { 0 },
                sleep: { _ in throw CancellationError() }, probe: {
                    probes += 1
                    return .unsupported
                })
            preconditionFailure("Availability cancellation swallowed")
        } catch is CancellationError {
            precondition(probes == 1)
        }
        print("Offline availability: immediate, recovered, missing, unsupported and cancellation passed.")
    }

    @MainActor
    static func checkRecovery(_ cases: [LabCase]) async throws {
        if #available(macOS 26.4, iOS 26.4, *) {
            let causes: [(Error, LabOutcome)] = [
                (CancellationError(), .cancelled), (TranslationError.alreadyCancelled, .cancelled),
                (TranslationError.notInstalled, .notInstalled),
                (TranslationError.unsupportedSourceLanguage, .unsupported),
                (TranslationError.unsupportedTargetLanguage, .unsupported),
                (TranslationError.unsupportedLanguagePairing, .unsupported),
                (TranslationError.nothingToTranslate, .noText),
                (TranslationError.unableToIdentifyLanguage, .unidentified),
                (TranslationError.internalError, .engine),
                (CocoaError(.xpcConnectionInterrupted), .interrupted),
                (CocoaError(.xpcConnectionInvalid), .interrupted),
                (CocoaError(.fileReadUnknown), .other)
            ]
            for (error, expected) in causes {
                precondition(LabOutcome.failure(error) == expected)
            }
        }
        let sentences = cases.map(\.source)
        func stub(_ outcome: LabOutcome, _ readiness: LabReadiness) -> LabReply {
            let checking = readiness != .skip
            let trace = LabAttempt(outcome: outcome, startMs: 20, readyMs: checking ? 1 : nil,
                                   callMs: outcome == .notReady ? nil : 12, readyChecks: checking ? 1 : nil)
            return LabReply(attempt: trace, text: outcome == .ok ? "Example" : nil)
        }
        let temporary: [LabOutcome] = [.notReady, .empty, .interrupted, .engine]
        for failure in temporary {
            let recovery = LabRecovery()
            var inputs: [String] = []
            var checks: [LabReadiness] = []
            var restarts = 0
            let replies = try await recovery.translate(sentences[0], attempt: { source, check in
                inputs.append(source)
                checks.append(check)
                return stub(inputs.count == 1 ? failure : .ok, check)
            }, restart: { restarts += 1 })
            precondition(replies.map(\.attempt.outcome) == [failure, .ok] && replies.last?.text == "Example")
            precondition(inputs == [sentences[0], sentences[0]] && checks == [.once, .recovery])
            precondition(restarts == 1 && !recovery.stopped)
            let later = try await recovery.translate(sentences[1], attempt: { source, check in
                precondition(check == .skip && source == sentences[1])
                return stub(.engine, check)
            }, restart: { preconditionFailure("Retry budget exhausted") })
            precondition(later.count == 1 && recovery.stopped)
        }
        for failure in [LabOutcome.engine, .notReady, .empty, .interrupted, .cancelled, .notInstalled, .unsupported, .other] {
            let recovery = LabRecovery()
            var calls = 0
            var restarts = 0
            for index in 0..<54 {
                let replies = try await recovery.translate(sentences[index % sentences.count], attempt: { source, check in
                    precondition(check != .skip && source == sentences[0])
                    calls += 1
                    return stub(failure, check)
                }, restart: { restarts += 1 })
                precondition(replies.isEmpty == (index > 0))
            }
            precondition(recovery.stopped && calls == 1 + restarts)
            precondition(restarts == (temporary.contains(failure) ? 1 : 0))
        }
        let scenarios: [(readyAt: Double, finish: Double, probes: Int)] = [
            (0, 0, 1), (70, 80, 3), (201, 400, 5), (2710, 3000, 11), (3001, 3000, 11)
        ]
        for scenario in scenarios {
            let warming = LabRecovery()
            var clock = 0.0
            var probes = 0
            var calls = 0
            var restarts = 0
            for index in 0..<54 {
                let sentence = sentences[index % sentences.count]
                let replies = try await warming.translate(sentence, attempt: { source, check in
                    precondition(source == sentence)
                    let result = try await check.check(elapsedMs: { clock }, sleep: { clock += $0 }, probe: {
                        probes += 1
                        return clock >= scenario.readyAt
                    })
                    guard result.ready else { return stub(.notReady, check) }
                    calls += 1
                    return stub(.ok, check)
                }, restart: { restarts += 1 })
                if scenario.readyAt > 3000 {
                    precondition(replies.count == (index == 0 ? 2 : 0))
                } else {
                    precondition(replies.last?.attempt.outcome == .ok)
                }
            }
            precondition(clock == scenario.finish && probes == scenario.probes)
            precondition(restarts == (scenario.readyAt == 0 ? 0 : 1))
            precondition(warming.stopped == (scenario.readyAt > 3000) && calls == (warming.stopped ? 0 : 54))
        }
        var slowClock = 0.0
        let slow = try await LabReadiness.recovery.check(elapsedMs: { slowClock }, sleep: { delay in
            precondition(delay == 150)
            slowClock += delay
        }, probe: {
            if slowClock == 0 { slowClock += 250; return false }
            return true
        })
        precondition(slow.ready && slow.checks == 2 && slowClock == 400)
        var probesBeforeCancel = 0
        do {
            _ = try await LabReadiness.recovery.check(elapsedMs: { 0 }, sleep: { _ in
                throw CancellationError()
            }, probe: {
                probesBeforeCancel += 1
                return false
            })
            preconditionFailure("Readiness cancellation swallowed")
        } catch is CancellationError {
            precondition(probesBeforeCancel == 1)
        }
        let nextLanguage = LabRecovery()
        for outcome in [LabOutcome.noText, .ok, .unidentified, .noText] {
            let replies = try await nextLanguage.translate(sentences[0], attempt: { _, check in
                stub(outcome, check)
            }, restart: { preconditionFailure("Input errors are not transient") })
            precondition(replies.count == 1)
        }
        precondition(nextLanguage.stopped)
        let cancelled = LabRecovery()
        var attempts = 0
        do {
            _ = try await cancelled.translate(sentences[0], attempt: { _, check in
                attempts += 1
                return stub(.engine, check)
            }, restart: { throw CancellationError() })
            preconditionFailure("Cancellation swallowed")
        } catch is CancellationError {
            precondition(attempts == 1)
        }
        print("Offline startup: same-input recovery, readiness, cutoffs and cancellation passed.")
    }

    static func checkQuality(_ cases: [LabCase]) throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let study = try LabQuality(directory: directory)
        let schedule = study.rounds(cases)
        precondition(schedule.map(\.language) == ["en", "zh", "traditional"])
        let reversed = study.rounds(cases, englishFirst: false)
        precondition(reversed.map(\.language) == ["zh", "en", "traditional"])
        for round in reversed {
            let prior = schedule.first { $0.language == round.language }
            precondition(prior?.examples.map(\.id) == round.examples.map(\.id))
        }
        precondition(schedule.map(\.examples.count) == [54, 54, 10])
        precondition(schedule.allSatisfy { $0.mode == .fast })
        let entries = schedule.flatMap { round in round.examples.map { round.language + ":" + $0.id } }
        precondition(Set(entries).count == 118)
        precondition(Set((cases + study.extras).map(\.source)).count == 54)
        let sensitive = ["quantity": "amount", "share": "amount", "stop": "stop", "plans": "invitation"]
        var offered = 0
        for round in schedule {
            for example in round.examples where sensitive[example.id] != nil {
                let decision = try study.review(source: example.source, language: round.language, text: "例", reading: nil)
                precondition(decision.topic == sensitive[example.id] && decision.prompt != nil)
                precondition(decision.options.count == 2 && decision.options[0].text != decision.options[1].text)
                offered += 1
            }
            for example in round.examples where example.group.hasPrefix("contrast") {
                let decision = try study.review(source: example.source, language: round.language, text: "例", reading: nil)
                precondition(decision.prompt != nil)
                precondition(decision.options.isEmpty || decision.options.count == 2)
                precondition(decision.options.allSatisfy { ($0.reading == nil) == (round.language == "en") })
            }
        }
        precondition(offered == 9)
        let stop = try study.review(source: "次の次の駅で降ります。", language: "traditional", text: "下一站", reading: "xià yī zhàn")
        precondition(stop.topic == "stop" && stop.options.count == 2)
        precondition(stop.options[1].text.contains("下下站下車"))
        let decline = try study.review(source: "お誘いありがとうございます。今回は辞退します。", language: "en",
                                       text: "Thank you", reading: nil)
        precondition(decline.options.count == 2 && decline.reading == nil)
        let extra = try study.review(source: "友達は次の駅で降ります。", language: "en", text: "My friend", reading: nil)
        precondition(extra.topic == "stop" && extra.options.isEmpty)
        let ban = try study.review(source: "車内での通話はご遠慮ください。", language: "zh", text: "请打电话。", reading: nil)
        let notice = try study.review(source: "車内での通話はご遠慮ください。", language: "zh", text: "请勿打电话。", reading: nil)
        precondition(ban.topic == "negation" && ban.options.isEmpty && notice.prompt == nil)
        let share = try study.review(source: "２人で１つです。", language: "zh", text: "合二为一。", reading: "hé èr wèi yī.")
        precondition(share.topic == "amount" && share.options.count == 2)
        precondition(share.reading?.text == "hé èr wéi yī." && share.reading?.changes == 1)
        let books = try study.review(source: "まだ本を返していません。", language: "zh", text: "我还没还书。", reading: "wǒ hái méi hái shū.")
        precondition(books.prompt == nil && books.reading?.text == "wǒ hái méi huán shū.")
        let mixed = try study.review(source: "二番です。", language: "zh", text: "第2行", reading: "dì 2 háng")
        precondition(mixed.reading != nil && mixed.reading?.text == nil)
        let unsure = try study.review(source: "同じです。", language: "zh", text: "同行", reading: "tóng xíng")
        precondition(unsure.reading?.text == nil && unsure.reading?.uncertain == ["行"])
        let scores = try study.diagnostics()
        precondition(scores.count == 120 && Set(scores.map(\.id)).count == 120)
        let row = LabReading(id: "share", language: "zh", mode: .fast, first: true, status: "ok",
                             setupMs: 20, translationMs: 30, pinyinMs: 4, text: "合二为一。", reading: "hé èr wèi yī.",
                             decision: share, reviewMs: 0.3)
        let report = LabReport(cases: cases + study.extras, rows: [row], scores: scores)
        let bytes = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(LabReport.self, from: bytes)
        precondition(decoded.schema == "phrabit-offline-quality-1" && decoded.sources.count == 54)
        precondition(decoded.scores?.count == 120 && decoded.diagnostic == scores.prefix(12).map(\.raw))
        precondition(decoded.rows.first?.reading == row.reading && decoded.rows.first?.reviewMs == row.reviewMs)
        precondition(decoded.rows.first?.decision?.reading?.text == share.reading?.text)
        let initial = LabAttempt(outcome: .notReady, startMs: 20, readyMs: 2, callMs: nil, readyChecks: 1)
        let final = LabAttempt(outcome: .ok, startMs: 22, readyMs: 81, callMs: 30, readyChecks: 2)
        var recovered = row
        recovered.attempts = [initial, final]
        recovered.availability = [.installed]
        precondition(final.endMs - initial.startMs == 113)
        precondition(LabReading.warmReviewTimes([recovered, row, recovered]) == [0.3])
        let later = LabAttempt(outcome: .ok, startMs: 4000, readyMs: 1, callMs: 30, readyChecks: 1)
        let control = LabRepeat(language: row.language, id: row.id, attempt: later, sameText: true)
        let diagnostic = LabReport(cases: cases + study.extras, rows: [recovered], scores: scores, repeats: [control])
        let saved = try JSONDecoder().decode(LabReport.self, from: JSONEncoder().encode(diagnostic))
        precondition(saved.schema == "phrabit-offline-quality-4" && saved.rows.first?.recovered == true)
        precondition(saved.rows.first?.availability == [.installed])
        precondition(saved.rows.first?.attempts?.last?.readyChecks == 2)
        precondition(saved.rows.first?.attempts?.first?.outcome == .notReady && saved.repeats?.first?.sameText == true)
        precondition(decoded.repeats == nil && decoded.rows.first?.attempts == nil)
        print("Offline quality: 118 scheduled examples and 120 separate reading checks; local rules and export OK.")
    }
}
