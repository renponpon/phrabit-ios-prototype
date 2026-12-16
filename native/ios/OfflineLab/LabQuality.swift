import Foundation
import JavaScriptCore

struct LabDecision: Codable {
    struct Choice: Codable {
        let label: String
        let text: String
        let reading: String?
    }

    struct Pinyin: Codable {
        let text: String?
        let changes: Int
        let uncertain: [String]
    }

    let topic: String?
    let prompt: String?
    let options: [Choice]
    let reading: Pinyin?
}

struct LabPronunciation: Codable {
    let id: String
    let expected: String
    let raw: String?
    let original: String?
    let proposed: String?
}

final class LabQuality {
    private struct Curriculum: Decodable {
        struct Pair: Decodable {
            let id: String
            let first: String
            let second: String
            let intentA: String
            let intentB: String
            let traditional: Bool
        }

        struct Probe: Decodable {
            let id: String
            let text: String
            let character: String
            let hanIndex: Int
            let expected: String
        }

        let pairs: [Pair]
        let probes: [Probe]
    }

    private struct Syllables: Decodable {
        let original: String?
        let proposed: String?
    }

    private let context: JSContext
    private let engine: JSValue
    private let curriculum: Curriculum
    let extras: [LabCase]

    init(directory: URL) throws {
        let script = try String(contentsOf: directory.appendingPathComponent("Quality.js"), encoding: .utf8)
        let data = try Data(contentsOf: directory.appendingPathComponent("QualityChecks.json"))
        let fixed = try JSONDecoder().decode(Curriculum.self, from: data)
        guard fixed.pairs.count == 12, Set(fixed.pairs.map(\.id)).count == 12,
              fixed.pairs.filter(\.traditional).count == 3,
              Set(fixed.pairs.flatMap { [$0.first, $0.second] }).count == 24,
              fixed.probes.count == 108, Set(fixed.probes.map(\.id)).count == 108,
              fixed.probes.filter({ $0.id.hasPrefix("pin-") }).count == 36,
              fixed.probes.filter({ $0.id.hasPrefix("trad-") }).count == 24,
              fixed.probes.filter({ $0.id.hasPrefix("extra-") }).count == 48,
              fixed.probes.allSatisfy({ probe in
                  let letters = Array(probe.text.filter(\.isLetter))
                  return letters.indices.contains(probe.hanIndex) &&
                      String(letters[probe.hanIndex]) == probe.character && !probe.expected.isEmpty
              }),
              let runtime = JSContext(), let program = runtime.evaluateScript(script),
              runtime.exception == nil, program.isObject else { throw CocoaError(.fileReadCorruptFile) }
        context = runtime
        engine = program
        curriculum = fixed
        extras = fixed.pairs.flatMap { pair -> [LabCase] in
            let group = pair.traditional ? "contrast-macau" : "contrast"
            return [
                LabCase(id: pair.id + "-a", source: pair.first, check: pair.intentA, group: group, card: nil),
                LabCase(id: pair.id + "-b", source: pair.second, check: pair.intentB, group: group, card: nil)
            ]
        }
    }

    func rounds(_ cases: [LabCase], englishFirst: Bool = true) -> [LabRound] {
        var rounds = LabRound.schedule(cases).filter { $0.mode == .fast }.map { round in
            let examples = extras.filter { round.language != "traditional" || $0.group == "contrast-macau" }
            return LabRound(language: round.language, mode: round.mode, examples: round.examples + examples)
        }
        if !englishFirst { rounds.swapAt(0, 1) }
        return rounds
    }

    private func invoke<Result: Decodable>(_ method: String, arguments: [Any]) throws -> Result {
        context.exception = nil
        guard let response = engine.invokeMethod(method, withArguments: arguments),
              context.exception == nil, response.isString, let json = response.toString() else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(Result.self, from: Data(json.utf8))
    }

    func review(source: String, language: String, text: String, reading: String?) throws -> LabDecision {
        try invoke("review", arguments: [source, language, text, reading ?? ""])
    }

    func diagnostics() throws -> [LabPronunciation] {
        var results: [LabPronunciation] = []
        func append(_ id: String, _ text: String, _ index: Int, _ expected: String) throws {
            let raw = LabReading.mandarin(text)
            let syllables: Syllables = try invoke("probe", arguments: [text, raw ?? "", index])
            results.append(LabPronunciation(id: id, expected: expected, raw: raw,
                                            original: syllables.original, proposed: syllables.proposed))
        }
        for (index, probe) in LabReading.probes.enumerated() {
            try append("base-\(index + 1)", probe.0, probe.1, probe.2)
        }
        for probe in curriculum.probes {
            try append(probe.id, probe.text, probe.hanIndex, probe.expected)
        }
        return results
    }
}
