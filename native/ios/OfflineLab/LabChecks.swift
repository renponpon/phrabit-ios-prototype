import Foundation

@main
struct LabChecks {
    static func main() throws {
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
        print("Offline lab: corpus, schedule, statistics and export checks passed.")
    }

    static func checkQuality(_ cases: [LabCase]) throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let study = try LabQuality(directory: directory)
        let schedule = study.rounds(cases)
        precondition(schedule.map(\.language) == ["en", "zh", "traditional"])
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
        print("Offline quality: 118 scheduled examples and 120 separate reading checks; local rules and export OK.")
    }
}
