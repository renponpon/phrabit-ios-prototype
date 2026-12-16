import Foundation

struct TrialSample: Decodable {
    let id: String
    let language: String
    let source: String

    static let voiceIDs = ["u01", "q35", "u47"]

    static func load(directory: URL) throws -> [Self] {
        func read(_ file: String, prefix: String) throws -> [Self] {
            let data = try Data(contentsOf: directory.appendingPathComponent(file))
            let samples = try JSONDecoder().decode([Self].self, from: data)
            guard samples.count == 48, samples.enumerated().allSatisfy({ index, item in
                item.id == prefix + String(format: "%02d", index + 1) &&
                    (1...120).contains(item.source.utf16.count) &&
                    item.language == (index < 24 ? "en" : index < 40 ? "zh" : "traditional")
            }) else { throw TrialIssue.input }
            return samples
        }

        let fresh = try read("TrialRecheck.json", prefix: "u")
        let original = try read("TrialSamples.json", prefix: "q")
        let samples = fresh + original
        guard Set(samples.map(\.source)).count == 96 else { throw TrialIssue.input }
        return samples
    }
}

struct TrialObservation: Encodable {
    let id: String
    let text: String?
    let rawReading: String?
    let reading: String?
    let topic: String?
    let alternatives: Int?
    let blocked: Bool?
    let elapsedMs: Double?
    let failure: String?

    init(_ sample: TrialSample, answer: TrialAnswer, elapsedMs: Double) throws {
        guard sample.source == answer.source, sample.language == answer.language, answer.selected == nil,
              elapsedMs.isFinite, elapsedMs >= 0 else { throw TrialIssue.response }
        id = sample.id
        text = answer.original
        rawReading = answer.rawReading
        reading = answer.reading
        topic = answer.decision.topic
        alternatives = answer.decision.options.count
        blocked = !answer.originalAllowed
        self.elapsedMs = elapsedMs
        failure = nil
    }

    init(_ sample: TrialSample, failure: String, elapsedMs: Double? = nil) {
        id = sample.id
        text = nil
        rawReading = nil
        reading = nil
        topic = nil
        alternatives = nil
        blocked = nil
        self.elapsedMs = elapsedMs
        self.failure = failure
    }
}

struct TrialVoiceTimes: Encodable {
    let startMs: Int
    let speechMs: Int
    let translationMs: Int
    let stopToResultMs: Int
}

struct TrialVoiceScore: Encodable {
    enum Failure: String, Encodable {
        case microphone, recognition, translation
    }

    let id: String
    let failure: Failure?
    let matchesPrompt: Bool?
    let matchesTranslation: Bool?
    let matchesReading: Bool?
    let needsReview: Bool?
    let readingAvailable: Bool?
    let times: TrialVoiceTimes?
    let automaticStop: Bool?

    init(prompt: TrialSample, reference: TrialObservation, answer: TrialAnswer,
         times: TrialVoiceTimes, automaticStop: Bool) {
        func normalize(_ value: String) -> String {
            value.precomposedStringWithCompatibilityMapping.filter {
                !$0.isWhitespace && !"、。，,.!?！？".contains($0)
            }
        }
        id = prompt.id
        failure = nil
        self.times = times
        self.automaticStop = automaticStop
        let matched = normalize(answer.source) == normalize(prompt.source)
        matchesPrompt = matched
        needsReview = answer.requiresChoice
        readingAvailable = answer.language == "en" ? nil : answer.reading != nil
        let aligned = matched && reference.id == prompt.id && answer.language == prompt.language
        matchesTranslation = aligned ? reference.text.map { $0 == answer.original } : nil
        if aligned, reference.text == answer.original, let expected = reference.reading, let heard = answer.reading {
            matchesReading = expected == heard
        } else {
            matchesReading = nil
        }
    }

    init(failed prompt: TrialSample, at stage: Failure) {
        id = prompt.id
        failure = stage
        matchesPrompt = nil
        matchesTranslation = nil
        matchesReading = nil
        needsReview = nil
        readingAvailable = nil
        times = nil
        automaticStop = nil
    }
}

struct TrialMeasurement: Encodable {
    let schema = "phrabit-recheck-1"
    let fresh: [TrialObservation]
    let baseline: [TrialObservation]
    let voice: [TrialVoiceScore]?

    init(rows: [TrialObservation], voice: [TrialVoiceScore]?) throws {
        guard rows.count == 96, rows.enumerated().allSatisfy({ index, row in
            row.id == (index < 48 ? "u" : "q") + String(format: "%02d", index % 48 + 1)
        }) else { throw TrialIssue.response }
        if let voice {
            guard !voice.isEmpty, voice.allSatisfy({ TrialSample.voiceIDs.contains($0.id) }),
                  TrialSample.voiceIDs.allSatisfy({ id in voice.filter { $0.id == id }.count <= 3 }) else {
                throw TrialIssue.response
            }
        }
        fresh = Array(rows.prefix(48))
        baseline = Array(rows.suffix(48))
        self.voice = voice
    }
}
