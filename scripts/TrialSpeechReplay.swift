#if os(macOS) && PHRABIT_SPEECH_STREAM
import AVFoundation
import Foundation
import Speech

@main
@MainActor
struct TrialSpeechReplay {
    private struct Sample {
        let text: String
        let setupMs: Int
        let waitMs: Int
        let leadMs: Int
    }

    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw TrialSpeechIssue.empty }
            if CommandLine.arguments[1] == "--preflight" {
                try await checkInput()
                guard SpeechTranscriber.isAvailable else { throw TrialSpeechIssue.unavailable }
                let installed = await SpeechTranscriber.installedLocales
                guard installed.contains(where: {
                    $0.language.languageCode?.identifier == "ja" && $0.region?.identifier == "JP"
                }) else { throw TrialSpeechIssue.missing }
                _ = try await TrialSpeechAnalysis.installedModule { try Task.checkCancellation() }
                return
            }
            let url = URL(fileURLWithPath: CommandLine.arguments[1])
            let file = try TrialSpeechAudio.checked(AVAudioFile(forReading: url))
            guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
                  file.length <= 236_800 else { throw TrialSpeechIssue.capture }
            var chunks: [AVReadOnlyAudioPCMBuffer] = []
            while file.framePosition < file.length {
                let count = min(1600, Int(file.length - file.framePosition))
                let buffer = try file.read(frameCount: AVAudioFrameCount(count))
                guard buffer.frameLength == count else { throw TrialSpeechIssue.capture }
                chunks.append(buffer)
            }
            print("fixtureFrames=\(file.length) simulatedInputMs=\(file.length / 16)")
            var savings: [Int] = []
            for reverse in [false, true] {
                let first = try await measure(url, chunks, streaming: reverse)
                let second = try await measure(url, chunks, streaming: !reverse)
                let control = reverse ? second : first
                let live = reverse ? first : second
                let same = control.text == live.text
                let matches = live.text.filter { $0.isLetter || $0.isNumber } == "明日の朝駅の前で待ち合わせましょう"
                print("order=\(reverse ? "BA" : "AB") setupMs(A,B)=\(control.setupMs),\(live.setupMs) "
                    + "stopToFinalMs(A,B)=\(control.waitMs),\(live.waitMs) firstFeedBeforeStopMs=\(live.leadMs) "
                    + "sameFinal=\(same) matchesPrompt=\(matches)")
                guard same && matches && live.leadMs > 0 else {
                    print("FAIL: final text mismatch or no input before stop")
                    exit(1)
                }
                savings.append(control.waitMs - live.waitMs)
            }
            try await checkEarlyStop(chunks)
            print("Speech replay passed: savedMs(AB,BA)=\(savings)")
        } catch TrialSpeechIssue.unavailable {
            print("::notice::SKIP speech measurement: on-device Japanese SpeechTranscriber unavailable.")
            exit(77)
        } catch TrialSpeechIssue.missing {
            print("::notice::SKIP speech measurement: Japanese recognition assets not installed.")
            exit(77)
        } catch let issue as TrialSpeechIssue {
            print("Replay incomplete: \(issue.rawValue)")
            exit(1)
        } catch {
            print("Replay incomplete: local audio or Speech failure")
            exit(1)
        }
    }

    private static func checkInput() async throws {
        let limit = try TrialSpeechAudio.FrameLimit(sampleRate: 16_000)
        func chunk(_ sample: Float) throws -> AVReadOnlyAudioPCMBuffer {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: limit.sampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048),
                  let data = buffer.floatChannelData?[0] else { throw TrialSpeechIssue.capture }
            buffer.frameLength = 2048
            for index in 0..<2048 { data[index] = sample }
            return AVReadOnlyAudioPCMBuffer(copying: buffer)
        }
        let first = try chunk(0.25)
        let rest = try chunk(0.5)
        let input = TrialSpeechStream.makeInput()
        TrialSpeechStream.enqueue(first, into: input.continuation)
        for _ in 0..<120 { TrialSpeechStream.enqueue(rest, into: input.continuation) }
        input.continuation.finish()
        var delivered = 0
        let count = try await TrialSpeechStream.drain(input.stream, limit: limit) { buffer in
            let expected: Float = delivered == 0 ? 0.25 : 0.5
            precondition(buffer.floatChannelData?[0][0] == expected)
            delivered += Int(buffer.frameLength)
        }
        precondition(count == 236_800 && delivered == count)
        for issue in [TrialSpeechIssue.silent, .capture] {
            let bad = TrialSpeechStream.makeInput()
            if issue == .silent {
                TrialSpeechStream.enqueue(try chunk(0), into: bad.continuation)
            } else {
                for _ in 0..<257 { TrialSpeechStream.enqueue(first, into: bad.continuation) }
            }
            bad.continuation.finish()
            do {
                _ = try await TrialSpeechStream.drain(bad.stream, limit: limit) { _ in }
                preconditionFailure("Silent or incomplete input accepted")
            } catch let actual as TrialSpeechIssue {
                precondition(actual == issue)
            }
        }
        print("Model-free PCM checks passed: queued prefix, 14.8s limit, silence and overflow")
    }

    private static func elapsed(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Int {
        let interval = start.duration(to: end).components
        return Int(interval.seconds) * 1000 + Int(interval.attoseconds / 1_000_000_000_000_000)
    }

    private static func measure(_ url: URL, _ chunks: [AVReadOnlyAudioPCMBuffer], streaming: Bool) async throws -> Sample {
        let request = ContinuousClock.now
        let transcriber = try await TrialSpeechAnalysis.installedModule { try Task.checkCancellation() }
        let input = TrialSpeechStream.makeInput()
        let stream = streaming ? try TrialSpeechStream(input: input, sampleRate: 16_000, transcriber: transcriber) : nil
        let ready = ContinuousClock.now
        let setup = elapsed(request, ready)
        var frames = 0
        for chunk in chunks {
            frames += chunk.frameLength
            let deadline = ready.advanced(by: .nanoseconds(frames * 62_500))
            try await Task.sleep(until: deadline, clock: .continuous)
            if streaming { TrialSpeechStream.enqueue(chunk, into: input.continuation) }
        }
        let stop = ContinuousClock.now
        if let stream {
            let result = try await stream.finish()
            let wait = elapsed(stop, ContinuousClock.now)
            precondition(result.frames == frames)
            return Sample(text: result.text, setupMs: setup, waitMs: wait, leadMs: elapsed(result.firstInput, stop))
        }
        let audio = try TrialSpeechAudio.checked(AVAudioFile(forReading: url))
        let module = try await TrialSpeechAnalysis.installedModule { try Task.checkCancellation() }
        let analysis = TrialSpeechAnalysis(module)
        do {
            let text = try await analysis.afterStop(audio) { try Task.checkCancellation() }
            return Sample(text: text, setupMs: setup, waitMs: elapsed(stop, ContinuousClock.now), leadMs: 0)
        } catch {
            analysis.cancel()
            throw error
        }
    }

    private static func checkEarlyStop(_ chunks: [AVReadOnlyAudioPCMBuffer]) async throws {
        let module = try await TrialSpeechAnalysis.installedModule { try Task.checkCancellation() }
        let input = TrialSpeechStream.makeInput()
        for chunk in chunks { input.continuation.yield(chunk) }
        input.continuation.finish()
        let queued = try TrialSpeechStream(input: input, sampleRate: 16_000, transcriber: module)
        let result = try await queued.finish()
        precondition(result.frames == chunks.reduce(0) { $0 + $1.frameLength })
        let next = try await TrialSpeechAnalysis.installedModule { try Task.checkCancellation() }
        let pending = TrialSpeechStream.makeInput()
        let cancelled = try TrialSpeechStream(input: pending, sampleRate: 16_000, transcriber: next)
        pending.continuation.yield(chunks[0])
        cancelled.cancel()
        do {
            _ = try await cancelled.finish()
            preconditionFailure("Cancelled text accepted")
        } catch is CancellationError {}
        print("Queued input and cancellation checks passed")
    }
}
#endif
