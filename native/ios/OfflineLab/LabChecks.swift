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
        precondition(decoded.rows.first?.reading == row.reading)
        precondition(decoded.sources == cases.map(\.source))
        let probes = LabReading.probes
        precondition(probes.count == 12 && decoded.diagnostic.count == probes.count)
        precondition(LabReading.score([]) == 0)
        let expected = probes.map { Array(repeating: "other", count: $0.1).joined(separator: " ") + " " + $0.2 }
        precondition(LabReading.score(expected) == probes.count)
        let correct = LabReading.score(decoded.diagnostic)
        print("macOS Foundation diagnostic only: \(correct)/\(probes.count) context readings; not an iPhone result.")
        print("Offline lab: corpus, schedule, statistics and export checks passed.")
    }
}
