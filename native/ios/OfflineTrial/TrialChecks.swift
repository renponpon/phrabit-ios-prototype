import Foundation
import SwiftUI

@MainActor
private final class TrialFakeVoice: TrialVoiceInput {
    var hasPermission = true
    var active = false
    var starts = 0
    var preparations = 0
    var transcript = "こんにちは"
    var late: CheckedContinuation<String, Never>?
    var delay = false

    func prepare() async throws { preparations += 1 }
    func begin() async throws {
        guard hasPermission else { throw TrialSpeechIssue.denied }
        precondition(!active)
        starts += 1
        active = true
    }

    func discard() { active = false }

    func recognize() async throws -> String {
        precondition(active)
        active = false
        if delay { return await withCheckedContinuation { late = $0 } }
        return transcript
    }
}

@MainActor
private final class TrialFakeTranslator: TrialTranslation {
    var installed = true
    var inputs: [String] = []
    var checked: [LabTarget] = []
    var output = "Hello!"

    func status(_ target: LabTarget) async throws -> LabAvailability {
        checked.append(target)
        return installed ? .installed : .missing
    }
    func warmIfInstalled(_ target: LabTarget) async {}
    func reset() {}
    func translate(_ text: String, target: LabTarget) async throws -> String {
        guard installed else { throw TrialIssue.missing }
        inputs.append(text)
        return output
    }
}

@main
@MainActor
struct TrialChecks {
    private static func eventually(_ ready: @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Trial simulation timeout")
    }

    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let resources = root.appendingPathComponent("Bundled", isDirectory: true)
        try manager.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for file in ["../OfflineLab/Quality.js", "Meaning.js", "StudyNotes.js"] {
            let path = URL(fileURLWithPath: file)
            try manager.copyItem(at: path, to: resources.appendingPathComponent(path.lastPathComponent))
        }
        let suite = "test.phrabit." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        let voice = TrialFakeVoice()
        let translation = TrialFakeTranslator()
        let directory = root.appendingPathComponent("App", isDirectory: true)
        @MainActor func newSession() -> TrialSession {
            TrialSession(directory: directory, resources: resources, translator: translation, speech: voice, settings: settings)
        }
        let model = newSession()
        model.scene(.active)
        try await eventually { !model.readingDeck }
        precondition(model.deck?.cards.isEmpty == true && voice.starts == 0)
        model.prepareLanguage(all: true)
        try await eventually { model.idle }
        precondition(translation.checked == [.en, .zh, .traditional] && voice.preparations == 1 && voice.starts == 0)
        model.prepareLanguage()
        try await eventually { model.idle }
        precondition(voice.preparations == 1 && voice.starts == 0)
        model.changeLanguage(.en)
        model.edit("書きかけ")
        TrialLaunch.enqueue()
        model.handleShortcut()
        precondition(model.idle && voice.starts == 0)
        settings.set(true, forKey: TrialLaunch.optIn)
        voice.hasPermission = false
        TrialLaunch.enqueue()
        model.handleShortcut()
        precondition(model.idle && voice.starts == 0)
        voice.hasPermission = true
        model.changeTab(.library)
        TrialLaunch.enqueue()
        model.handleShortcut()
        model.handleShortcut()
        try await eventually { model.phase == .recording }
        precondition(voice.starts == 1 && model.tab == .home && voice.active)
        model.cancel()
        precondition(!voice.active && model.input == "書きかけ")
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.scene(.background)
        model.scene(.active)
        precondition(model.idle && !voice.active && translation.inputs.isEmpty)
        voice.delay = true
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { voice.late != nil }
        model.changeTab(.library)
        voice.late?.resume(returning: "古い応答")
        voice.late = nil
        voice.delay = false
        await Task.yield()
        precondition(model.input == "書きかけ" && translation.inputs.isEmpty)
        model.changeTab(.home)
        translation.installed = false
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.input == "書きかけ" && model.answer == nil && model.message == TrialIssue.missing.rawValue)
        translation.installed = true
        model.beginVoice()
        try await eventually { model.phase == .recording }
        model.finishVoice(automatic: true)
        model.finishVoice()
        try await eventually { model.idle }
        precondition(model.automaticStop && translation.inputs == ["こんにちは"])
        precondition(model.timing.contains("録音要求") && model.timing.contains("音声認識"))
        precondition(model.answer?.text == "Hello!" && model.answer?.reading == nil)
        model.save()
        model.save()
        guard let first = model.deck?.cards.first else { preconditionFailure("Not saved") }
        precondition(model.deck?.cards.count == 1 && first.phrase.note.confidence == .matched)
        model.changeTab(.practice)
        model.grade(first.id, .good)
        model.grade(first.id, .easy)
        precondition(model.deck?.cards.first?.interval == 1 && model.deck?.studyDays.count == 1)
        let restored = newSession()
        restored.scene(.active)
        try await eventually { !restored.readingDeck }
        precondition(restored.deck == model.deck && restored.target == .en && restored.input.isEmpty)
        restored.edit("次の次で降ります。")
        translation.output = "I'll get off at the next stop."
        restored.submit()
        try await eventually { restored.idle }
        precondition(restored.answer?.confirmed == false)
        precondition(restored.timing.contains("翻訳・判定") && !restored.timing.contains("録音要求"))
        restored.save()
        restored.choose(99)
        restored.save()
        precondition(restored.deck?.cards.count == 1)
        restored.choose(1)
        restored.save()
        precondition(restored.deck?.cards.count == 2 && restored.deck?.cards.first?.phrase.text.contains("after next") == true)
        restored.changeLanguage(.zh)
        precondition(restored.answer == nil)
        translation.installed = false
        restored.submit()
        try await eventually { restored.idle }
        precondition(restored.message == TrialIssue.missing.rawValue && restored.answer == nil)
        restored.edit("こんにちは")
        translation.output = "你好！"
        translation.installed = true
        restored.submit()
        try await eventually { restored.idle }
        restored.save()
        guard let second = restored.deck?.cards.first else { preconditionFailure("No Chinese entry") }
        precondition(second.phrase.language == "zh" && second.phrase.note.confidence == .matched)
        restored.changeTab(.library)
        restored.remove(second.id)
        precondition(restored.deck?.cards.count == 2 && restored.deck?.studyDays.count == 1)
        model.changeTab(.library)
        model.remove(first.id)
        precondition(model.message == TrialIssue.persistence.rawValue)
        let intact = try TrialDeck.read(directory: directory)
        precondition(intact == restored.deck)
        let file = directory.appendingPathComponent("cards-v1.json")
        try Data("[]".utf8).write(to: file)
        let stopped = newSession()
        stopped.scene(.active)
        try await eventually { !stopped.readingDeck }
        precondition(stopped.deck == nil)
        restored.remove(first.id)
        let bytes = try Data(contentsOf: file)
        precondition(bytes == Data("[]".utf8))
        var review = first
        let now = Date(timeIntervalSince1970: 0)
        let schedule: [(TrialCard.Grade, Double)] = [
            (.retry, 10.0 / 1440), (.good, 1), (.good, 3), (.easy, 14), (.good, 45), (.good, 120), (.good, 180)
        ]
        for (grade, interval) in schedule {
            review.record(grade, now: now)
            precondition(review.interval == interval)
        }
        print("Trial: simulated voice, gating, both entry points, cancellation, saved explanations, scheduling, replay and corruption checks passed")
    }
}
