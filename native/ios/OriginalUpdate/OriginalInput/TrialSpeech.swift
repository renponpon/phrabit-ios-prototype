import AVFoundation
import Foundation
import Speech
import UIKit

@available(iOS 27.0, *)
struct TrialSpeechAnalysis {
    let analyzer: SpeechAnalyzer
    let collector: Task<TrialTranscript, Error>

    init(_ transcriber: SpeechTranscriber) {
        analyzer = SpeechAnalyzer(modules: [transcriber])
        collector = Task {
            var transcript = TrialTranscript.Builder()
            for try await result in transcriber.results where result.isFinal {
                try Task.checkCancellation()
                let text = String(result.text.characters)
                let alternatives = result.alternatives.dropFirst().prefix(3).map { String($0.characters) }
                transcript.append(text, alternatives: alternatives)
            }
            try Task.checkCancellation()
            return try transcript.finish()
        }
    }

    func cancel() {
        collector.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }

    static func module() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")),
              locale.language.languageCode?.identifier == "ja", locale.region?.identifier == "JP" else {
            throw TrialSpeechIssue.unavailable
        }
        return SpeechTranscriber(locale: locale, preset: .transcriptionWithAlternatives)
    }

    @MainActor
    static func installedModule(check: () throws -> Void) async throws -> SpeechTranscriber {
        let transcriber = try await module()
        try check()
        let status = await AssetInventory.status(forModules: [transcriber])
        try check()
        guard status != .unsupported else { throw TrialSpeechIssue.unavailable }
        guard status == .installed else { throw TrialSpeechIssue.missing }
        return transcriber
    }
}

@MainActor
@available(iOS 27.0, *)
final class TrialSpeech {
    private let capture = TrialSpeechCapture()
    private var stream: TrialSpeechStream?
    private lazy var policy = TrialSpeechPolicy { [weak self] in
        self?.stream?.cancel()
        self?.stream = nil
        self?.capture.discard()
        self?.captureSetupStarted = nil
    }

    init() {
    }

    var hasPermission: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    private(set) var captureSetupStarted: ContinuousClock.Instant?

    func isPrepared() async -> Bool {
        guard !Task.isCancelled, let transcriber = try? await TrialSpeechAnalysis.module() else { return false }
        let status = await AssetInventory.status(forModules: [transcriber])
        return !Task.isCancelled && status == .installed
    }

    func prepare() async throws {
        try await policy.run(.prepare) { ticket in
            let transcriber = try await TrialSpeechAnalysis.module()
            try policy.check(ticket)
            let status = await AssetInventory.status(forModules: [transcriber])
            try policy.check(ticket)
            guard status != .unsupported else { throw TrialSpeechIssue.unavailable }
            if status == .installed { return }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try policy.check(ticket)
                try await request.downloadAndInstall()
            }
            try policy.check(ticket)
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                throw TrialSpeechIssue.missing
            }
        }
    }

    func begin() async throws {
        try await policy.run(.begin) { ticket in
            let transcriber = try await TrialSpeechAnalysis.installedModule { try policy.check(ticket) }
            try policy.check(ticket)
            if AVAudioApplication.shared.recordPermission == .undetermined {
                let granted = await AVAudioApplication.requestRecordPermission()
                try policy.check(ticket)
                guard granted else { throw TrialSpeechIssue.denied }
                let status = await AssetInventory.status(forModules: [transcriber])
                try policy.check(ticket)
                guard status == .installed else { throw TrialSpeechIssue.missing }
                for _ in 0..<10 {
                    if UIApplication.shared.applicationState == .active { break }
                    try await Task.sleep(for: .milliseconds(50))
                    try policy.check(ticket)
                }
            }
            guard hasPermission else { throw TrialSpeechIssue.denied }
            guard UIApplication.shared.applicationState == .active else { throw CancellationError() }
            captureSetupStarted = .now
            let input = TrialSpeechStream.makeInput()
            let rate = try capture.startStream(input.continuation)
            stream = try TrialSpeechStream(input: input, sampleRate: rate, transcriber: transcriber)
        }
    }

    func discard() {
        policy.discard()
    }

    var recordingDeadline: ContinuousClock.Instant? { capture.streamDeadline }

    func recognizeTranscript() async throws -> TrialTranscript {
        try await finishStream().result.transcript
    }

    func finishStream() async throws -> (result: TrialSpeechStream.Output, automatic: Bool) {
        try await policy.run(.recognize) { ticket in
            guard let end = capture.streamDeadline, capture.streamIntact else { throw TrialSpeechIssue.capture }
            let automatic = ContinuousClock.now >= end
            capture.stop()
            guard hasPermission else { throw TrialSpeechIssue.denied }
            guard let stream else { throw TrialSpeechIssue.empty }
            let result = try await stream.finish()
            try policy.check(ticket)
            self.stream = nil
            return (result, automatic)
        }
    }

    func recognize() async throws -> String {
        return try await finishStream().result.text
    }
}

@available(iOS 27.0, *)
private final class TrialSpeechCapture {
    private var sessionActive = false
    private var engine: AVAudioEngine?
    private var deadline: Task<Void, Never>?
    private(set) var streamDeadline: ContinuousClock.Instant?
    private(set) var stoppedAtLimit = false
    var streamIntact: Bool { stoppedAtLimit || engine?.isRunning == true }

    deinit {
        discard()
    }

    private func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        sessionActive = true
    }

    @MainActor
    func startStream(_ input: TrialSpeechStream.Input.Continuation) throws -> Double {
        try activate()
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        let rate = format.sampleRate
        _ = try TrialSpeechAudio.FrameLimit(sampleRate: rate)
        guard format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved || format.channelCount == 1 else { throw TrialSpeechIssue.capture }
        try node.installAudioTap(onBus: 0, bufferSize: AVAudioFrameCount(rate / 10), format: nil) { buffer, _ in
            TrialSpeechStream.enqueue(buffer, into: input)
        }
        self.engine = engine
        try Task.checkCancellation()
        let end = ContinuousClock.now.advanced(by: .milliseconds(TrialSpeechAudio.limitMilliseconds))
        try engine.start()
        streamDeadline = end
        stoppedAtLimit = false
        deadline = Task { [weak self, weak engine] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard let engine, self?.engine === engine else { return }
            self?.stoppedAtLimit = engine.isRunning
            self?.stop()
            input.finish()
        }
        return rate
    }

    func stop() {
        deadline?.cancel()
        deadline = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }

    func discard() {
        stop()
        streamDeadline = nil
        stoppedAtLimit = false
    }

}

@available(iOS 27.0, *)
final class TrialSpeechStream {
    struct Chunk: Sendable {
        let buffer: AVReadOnlyAudioPCMBuffer
        let received: ContinuousClock.Instant
    }

    typealias Input = AsyncThrowingStream<Chunk, Error>
    typealias Channel = (stream: Input, continuation: Input.Continuation)

    struct Output: Sendable {
        let transcript: TrialTranscript
        var text: String { transcript.text }
        let frames: Int
        let firstInput: ContinuousClock.Instant
        let lastVoice: ContinuousClock.Instant?
    }

    private let input: Input.Continuation
    private let worker: Task<Output, Error>

    static func makeInput() -> Channel {
        Input.makeStream(bufferingPolicy: .bufferingOldest(256))
    }

    static func enqueue(_ chunk: AVReadOnlyAudioPCMBuffer, into input: Input.Continuation) {
        let packet = Chunk(buffer: chunk, received: .now)
        if case .dropped = input.yield(packet) {
            input.finish(throwing: TrialSpeechIssue.capture)
        }
    }

    static func drain(_ stream: Input, limit: TrialSpeechAudio.FrameLimit,
                      onVoice: (ContinuousClock.Instant) -> Void = { _ in },
                      consume: (AVAudioPCMBuffer) throws -> Void) async throws -> Int {
        var budget = limit
        var signal = false
        for try await packet in stream {
            try Task.checkCancellation()
            let chunk = packet.buffer
            let count = try budget.accept(chunk.frameLength, at: chunk.format.sampleRate)
            guard count > 0 else { continue }
            let buffer = AVAudioPCMBuffer(copying: chunk)
            buffer.frameLength = AVAudioFrameCount(count)
            guard buffer.stride == 1, let channel = buffer.floatChannelData?[0] else {
                throw TrialSpeechIssue.capture
            }
            if !signal {
                signal = TrialSpeechAudio.hasSignal(UnsafeBufferPointer(start: channel, count: count))
            }
            let window = max(1, Int(limit.sampleRate / 50))
            var end = count
            while end > 0 {
                let start = max(0, end - window)
                var energy: Float = 0
                for index in start..<end { energy += channel[index] * channel[index] }
                if energy.isFinite && energy >= 0.0001 * Float(end - start) {
                    let tail = Double(chunk.frameLength - end) / limit.sampleRate
                    onVoice(packet.received.advanced(by: .seconds(-tail)))
                    break
                }
                end = start
            }
            try consume(buffer)
        }
        try Task.checkCancellation()
        guard signal else { throw TrialSpeechIssue.silent }
        return budget.frames
    }

    init(input: Channel, sampleRate: Double, transcriber: SpeechTranscriber) throws {
        let limit = try TrialSpeechAudio.FrameLimit(sampleRate: sampleRate)
        self.input = input.continuation
        worker = Task.detached(priority: .userInitiated) {
            defer { input.continuation.finish() }
            try Task.checkCancellation()
            let analysis = TrialSpeechAnalysis(transcriber)
            return try await withTaskCancellationHandler {
                do {
                    let converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])
                    try Task.checkCancellation()
                    let (sequence, feed) = AsyncStream<AnalyzerInput>.makeStream()
                    defer { feed.finish() }
                    try await analysis.analyzer.start(inputSequence: sequence)
                    var firstInput: ContinuousClock.Instant?
                    func send(_ buffers: [AnalyzerInput]) throws {
                        for converted in buffers {
                            guard case .enqueued = feed.yield(converted) else { throw TrialSpeechIssue.recognition }
                            if firstInput == nil { firstInput = ContinuousClock.now }
                        }
                    }
                    var lastVoice: ContinuousClock.Instant?
                    let frames = try await TrialSpeechStream.drain(input.stream, limit: limit, onVoice: { lastVoice = $0 }) { buffer in
                        try send(converter.convert(buffer, at: nil))
                    }
                    try send(converter.flush())
                    feed.finish()
                    guard let firstInput else { throw TrialSpeechIssue.silent }
                    try await analysis.analyzer.finalizeAndFinishThroughEndOfInput()
                    let transcript = try await analysis.collector.value
                    try Task.checkCancellation()
                    return Output(transcript: transcript, frames: frames, firstInput: firstInput, lastVoice: lastVoice)
                } catch {
                    if !Task.isCancelled { analysis.cancel() }
                    throw error
                }
            } onCancel: {
                analysis.cancel()
            }
        }
    }

    deinit {
        cancel()
    }

    func cancel() {
        worker.cancel()
        input.finish(throwing: CancellationError())
    }

    func finish() async throws -> Output {
        input.finish()
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: { [worker] in
            worker.cancel()
        }
    }
}
