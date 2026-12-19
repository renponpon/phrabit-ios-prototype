import Foundation

@main
@MainActor
struct TrialSpeechChecks {
    static func main() async throws {
        try checkAudio()
        try checkFrameLimit()
        try checkCleanup()
        try await checkTransitions()
        try await checkFailures()
        try await checkLateWork()
        try await checkCancellation()
        precondition(TrialSpeechPolicy.isIdle)
        print("TrialSpeech checks passed")
    }

    private static func checkFrameLimit() throws {
        for rate in [0.0, -1, .infinity, .nan] {
            do {
                _ = try TrialSpeechAudio.FrameLimit(sampleRate: rate)
                preconditionFailure("Invalid input rate accepted")
            } catch TrialSpeechIssue.capture {}
        }
        for (rate, expected) in [(16_000.0, 236_800), (44_100.0, 652_680), (48_000.0, 710_400)] {
            var budget = try TrialSpeechAudio.FrameLimit(sampleRate: rate)
            let first = try budget.accept(1, at: rate)
            let middle = try budget.accept(expected - 8, at: rate)
            let last = try budget.accept(2048, at: rate)
            let late = try budget.accept(2048, at: rate)
            precondition(first == 1 && middle == expected - 8 && last == 7 && late == 0)
            precondition(budget.frames == expected)
            do {
                _ = try budget.accept(1, at: rate * 2)
                preconditionFailure("Sample rate changed during recording")
            } catch TrialSpeechIssue.capture {}
        }
    }

    private static func checkAudio() throws {
        let silence = [Float](repeating: 0, count: 2048)
        precondition(!silence.withUnsafeBufferPointer(TrialSpeechAudio.hasSignal))
        let noise = [Float](repeating: 0.0001, count: 2048) + [.nan, .infinity, 1]
        precondition(!noise.withUnsafeBufferPointer(TrialSpeechAudio.hasSignal))
        let signal = (0..<2048).map { index in Float(sin(Double(index) * 0.1) * 0.01) }
        precondition(signal.withUnsafeBufferPointer(TrialSpeechAudio.hasSignal))
        let text = try TrialSpeechAudio.transcript(" \nこんにちは。 \n")
        precondition(text == "こんにちは。")
        for empty in ["", "　\n ", "…。"] {
            do {
                _ = try TrialSpeechAudio.transcript(empty)
                preconditionFailure("Empty result accepted")
            } catch TrialSpeechIssue.silent {}
        }
    }

    private static func checkCleanup() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let orphan = directory.appendingPathComponent(UUID().uuidString + ".caf")
        let unrelated = directory.appendingPathComponent("other.caf")
        let anotherType = directory.appendingPathComponent(UUID().uuidString + ".txt")
        let nested = directory.appendingPathComponent(UUID().uuidString + ".caf", isDirectory: true)
        let link = directory.appendingPathComponent(UUID().uuidString + ".caf")
        for file in [orphan, unrelated, anotherType] {
            try Data([0]).write(to: file)
        }
        try manager.createDirectory(at: nested, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: link, withDestinationURL: unrelated)
        try TrialSpeechAudio.removeOrphans(in: directory)
        try TrialSpeechAudio.removeOrphans(in: directory)
        precondition(!manager.fileExists(atPath: orphan.path))
        for file in [unrelated, anotherType, nested, link] {
            precondition(manager.fileExists(atPath: file.path))
        }
    }

    private static func expect(_ issue: TrialSpeechIssue, _ work: @MainActor () async throws -> Void) async throws {
        do {
            try await work()
            preconditionFailure("Unexpected success")
        } catch let actual as TrialSpeechIssue {
            precondition(actual == issue)
        }
    }

    private static func checkTransitions() async throws {
        var resets = 0
        let policy = TrialSpeechPolicy { resets += 1 }
        let other = TrialSpeechPolicy { preconditionFailure("Unrelated reset") }
        try await expect(.empty) {
            try await policy.run(.recognize) { _ in preconditionFailure("No capture") }
        }
        try await policy.run(.prepare) { ticket in
            try await expect(.busy) { try await policy.run(.begin) { _ in } }
            try policy.check(ticket)
        }
        for automaticStop in [false, true] {
            var running = false
            try await policy.run(.begin) { ticket in
                try await expect(.busy) { try await policy.run(.begin) { _ in } }
                try await expect(.busy) { try await policy.run(.recognize) { _ in } }
                try policy.check(ticket)
                running = true
            }
            if automaticStop { running = false }
            try await expect(.busy) { try await policy.run(.prepare) { _ in } }
            try await expect(.busy) { try await other.run(.begin) { _ in } }
            other.discard()
            let result = try await policy.run(.recognize) { ticket in
                precondition(running != automaticStop)
                running = false
                try await expect(.busy) { try await policy.run(.recognize) { _ in } }
                try policy.check(ticket)
                return "はい"
            }
            precondition(result == "はい" && !running)
            policy.discard()
        }
        precondition(resets == 3)
    }

    private static func checkFailures() async throws {
        let policy = TrialSpeechPolicy {}
        let failures: [(TrialSpeechPolicy.Action, TrialSpeechIssue)] = [
            (.prepare, .preparation), (.begin, .capture), (.recognize, .recognition)
        ]
        for (action, expected) in failures {
            if action == .recognize { try await policy.run(.begin) { _ in } }
            try await expect(expected) {
                try await policy.run(action) { _ in throw CocoaError(.fileReadUnknown) }
            }
            precondition(TrialSpeechPolicy.isIdle)
        }
        for issue in [TrialSpeechIssue.denied, .missing, .unavailable, .storage] {
            try await expect(issue) {
                try await policy.run(.begin) { _ in throw issue }
            }
            precondition(TrialSpeechPolicy.isIdle)
        }
    }

    private static func checkLateWork() async throws {
        let policy = TrialSpeechPolicy {}
        for action in [TrialSpeechPolicy.Action.prepare, .begin, .recognize] {
            if action == .recognize { try await policy.run(.begin) { _ in } }
            do {
                _ = try await policy.run(action) { oldTicket in
                    policy.discard()
                    try await policy.run(.begin) { _ in }
                    if action != .recognize { try policy.check(oldTicket) }
                    return "古い結果"
                }
                preconditionFailure("Stale response accepted")
            } catch is CancellationError {}
            let fresh = try await policy.run(.recognize) { _ in "新しい結果" }
            precondition(fresh == "新しい結果")
        }
    }

    private static func checkCancellation() async throws {
        var resets = 0
        let policy = TrialSpeechPolicy { resets += 1 }
        try await policy.run(.begin) { _ in }
        let (ready, started) = AsyncStream<Void>.makeStream()
        let (wait, release) = AsyncStream<Void>.makeStream()
        let task = Task { @MainActor in
            try await policy.run(.recognize) { _ in
                started.finish()
                for await _ in wait {}
                return "遅れた結果"
            }
        }
        for await _ in ready {}
        task.cancel()
        release.finish()
        do {
            _ = try await task.value
            preconditionFailure("Cancelled result accepted")
        } catch is CancellationError {}
        precondition(resets == 1)
        try await policy.run(.begin) { _ in }
        let oldTimer = Task { @MainActor in
            try await policy.run(.recognize) { _ in "古い停止要求" }
        }
        oldTimer.cancel()
        do {
            _ = try await oldTimer.value
            preconditionFailure("An old timer claimed a new capture")
        } catch is CancellationError {}
        precondition(resets == 1)
        let fresh = try await policy.run(.recognize) { _ in "新しい結果" }
        precondition(fresh == "新しい結果")
        try await policy.run(.begin) { _ in }
        policy.discard()
        policy.discard()
        precondition(resets == 3)
    }
}
