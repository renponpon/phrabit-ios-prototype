import Foundation

@main
@MainActor
struct TrialSpeechChecks {
    static func main() async throws {
        try checkAudio()
        try checkRecognitionHints()
        try checkAlternatives()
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

    private static func checkAlternatives() throws {
        var builder = TrialTranscript.Builder()
        builder.append("今日、", alternatives: [])
        builder.append("駅で", alternatives: ["", "駅で", "。", "駅へ", "駅へ"])
        builder.append("待ちます。", alternatives: ["待ってます。", "待った。"])
        let transcript = try builder.finish()
        precondition(transcript.text == "今日、駅で待ちます。")
        precondition(transcript.choices() == ["今日、駅へ待ちます。", "今日、駅で待ってます。"])
        var empty = TrialTranscript.Builder()
        empty.append("", alternatives: ["採用しません"])
        precondition((try? empty.finish()) == nil)
        var single = TrialTranscript.Builder()
        single.append("お茶", alternatives: [String(repeating: "あ", count: 501), " お茶 "])
        let clean = try single.finish()
        precondition(clean.text == "お茶" && clean.alternatives.isEmpty)

        var greeting = TrialTranscript.Builder()
        greeting.append("よろしく", alternatives: ["よしく", "よろしく。", "よろく"])
        greeting.append("お願いします。", alternatives: ["お願いいたします。", "お願い いたします", "お願いします！"])
        let polite = try greeting.finish()
        precondition(polite.text == "よろしくお願いします。")
        precondition(polite.choices() == ["よろしくお願いいたします。"])
        let greetingText = "よろしくお願いします。"
        let spacing = ["よろしく。お願いします。", "よろしく　お願いします", "よろしく\u{00a0}お願いします"]
        for variant in spacing {
            precondition(TrialRecognitionHints.key(variant) == TrialRecognitionHints.key(greetingText))
        }
        let controls = ["よろ\u{202e}しく", "よ\nろしく", "よろ\u{200b}しく", "よろ\u{2028}しく"]
        for variant in controls { precondition(!TrialRecognitionHints.valid(variant)) }
        let noisy = TrialTranscript(text: greetingText, alternatives: spacing + controls + ["よしくお願いします。", "。"])
        precondition(noisy.choices().isEmpty)
        let quantity = TrialTranscript(text: "水を１.５リットル買う。",
                                       alternatives: ["水を1.5リットル買う", "水を15リットル買う。", "水を1.5リットル買わない。"])
        precondition(quantity.choices() == ["水を15リットル買う。", "水を1.5リットル買わない。"])
        let time = TrialTranscript(text: "３時に行く。", alternatives: ["3時に行く。", "３時に行く？", "４時に行く。"])
        precondition(time.choices() == ["３時に行く？", "４時に行く。"])
        let correct = TrialTranscript(text: "借りた傘を返す。", alternatives: ["借りた高さを返す。", "借りた日傘を返す。"])
        precondition(correct.choices() == ["借りた日傘を返す。"])
        var limited = TrialTranscript.Builder()
        limited.append("最初", alternatives: (1...50).map { "候補\($0)" })
        limited.append("です。", alternatives: [])
        let bounded = try limited.finish()
        precondition(bounded.alternatives.count == 12 && bounded.choices() == ["候補1です。", "候補2です。"])
    }

    private static func checkRecognitionHints() throws {
        for (original, expected) in [
            ("帰る前に借りた高さを受付に返してね。", "帰る前に借りた傘を受付に返してね。"),
            ("フロントに、借りた高さを返してね。", "フロントに、借りた傘を返してね。"),
            ("借りている高さを、窓口へ返却します。", "借りている傘を、窓口へ返却します。"),
            ("お借りした 高さ を カウンター に返そう！", "お借りした 傘 を カウンター に返そう！"),
            ("出発前に借りた高傘を受付に返してください。", "出発前に借りた傘を受付に返してください。"),
            ("駅で借りた高傘を返したよ。ありがとう。", "駅で借りた傘を返したよ。ありがとう。"),
            ("お借りした高傘を、フロントへ返却します。", "お借りした傘を、フロントへ返却します。"),
            ("☔️ 借りていた 高傘 を 受付 に返そう！", "☔️ 借りていた 傘 を 受付 に返そう！")
        ] {
            let transcript = try TrialSpeechAudio.transcript(original)
            precondition(transcript == original)
            precondition(TrialRecognitionHints.suggestion(for: transcript) == expected)
            precondition(TrialRecognitionHints.suggestion(for: expected) == nil)
        }
        for original in [
            "高さ", "借りた机の高さを受付に伝えて。", "借りた高さを調整する。", "借りた高さを返します。",
            "借りた高さを受付に返金する。", "借りた高さを受付に。返すのは鍵です。", "借りた高さを受付に返し縫いで直す。",
            "高さを測ってから借りた高さを受付に返す。", "「借りた高さを受付に返して」と書いた。",
            "借りた高さを受付に返してから高傘さんに連絡して。", "借りた雨傘を受付へ返す。",
            "", "高傘", "高傘さんに借りた傘を受付に返してね。", "借りた高い傘を返す。",
            "借りた日傘を受付に返す。", "傘の高さを調整して。", "高傘を受付に返してください。",
            "借りた高傘をなくした。受付に本を返してね。", "借りた高傘を受付に返金してもらう。",
            "借りた高傘を返し縫いで直す。", "借りた高傘を受付に。返してほしいのは本だよ。",
            "「借りた高傘を受付に返します。」と書いてある。",
            "借りた高傘を返して、高傘さんに連絡して。", "借りた高傘を返す。借りた高傘を返す。"
        ] {
            precondition(TrialRecognitionHints.suggestion(for: original) == nil)
        }
        let fragment = "借りた高さを返します。"
        let evidence = ["借りた傘を、返します", "借りた日傘を返します。"]
        let suggestion = TrialRecognitionHints.suggestion(for: fragment, alternatives: evidence)
        precondition(suggestion == "借りた傘を返します。")
        precondition(TrialTranscript(text: fragment, alternatives: evidence).choices(excluding: suggestion) == [evidence[1]])
        precondition(TrialRecognitionHints.suggestion(for: fragment, alternatives: ["借りた日傘を返します。", "借りた傘を返しません。"]) == nil)
        precondition(TrialRecognitionHints.suggestion(for: "机の高さを測る。", alternatives: ["机の傘を測る。"]) == nil)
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
