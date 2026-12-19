import AVFoundation
import Foundation
import Speech
#if os(iOS)
import UIKit
#endif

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
                #if PHRABIT_DAILY_BETA
                let alternatives = result.alternatives.dropFirst().prefix(3).map { String($0.characters) }
                transcript.append(text, alternatives: alternatives)
                #else
                transcript.append(text, alternatives: [])
                #endif
            }
            try Task.checkCancellation()
            return try transcript.finish()
        }
    }

    func cancel() {
        collector.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }

    #if !PHRABIT_VOICE_PILOT
    @MainActor
    func afterStop(_ audio: AVAudioFile, check: () throws -> Void) async throws -> String {
        guard let end = try await analyzer.analyzeSequence(from: audio) else {
            throw TrialSpeechIssue.silent
        }
        try check()
        try await analyzer.finalizeAndFinish(through: end)
        try check()
        let text = try await collector.value.text
        try check()
        return text
    }
    #endif

    static func module() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")),
              locale.language.languageCode?.identifier == "ja", locale.region?.identifier == "JP" else {
            throw TrialSpeechIssue.unavailable
        }
        #if PHRABIT_DAILY_BETA
        return SpeechTranscriber(locale: locale, preset: .transcriptionWithAlternatives)
        #else
        return SpeechTranscriber(locale: locale, preset: .transcription)
        #endif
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

#if os(iOS)
@MainActor
final class TrialSpeech {
    private let capture = TrialSpeechCapture()
    #if PHRABIT_SPEECH_STREAM
    private var stream: TrialSpeechStream?
    #endif
    #if !PHRABIT_VOICE_PILOT
    private var cancelAnalysis: (() -> Void)?
    #endif
    private lazy var policy = TrialSpeechPolicy { [weak self] in
        #if PHRABIT_SPEECH_STREAM
        self?.stream?.cancel()
        self?.stream = nil
        #endif
        #if !PHRABIT_VOICE_PILOT
        self?.cancelAnalysis?()
        self?.cancelAnalysis = nil
        #endif
        self?.capture.discard()
        #if PHRABIT_DAILY_BETA
        self?.captureSetupStarted = nil
        #endif
    }

    init() {
        #if !PHRABIT_VOICE_PILOT
        if TrialSpeechPolicy.isIdle {
            try? TrialSpeechAudio.removeOrphans(in: capture.directory)
        }
        #endif
    }

    var hasPermission: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    #if PHRABIT_DAILY_BETA
    private(set) var captureSetupStarted: ContinuousClock.Instant?
    #endif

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
            #if PHRABIT_SPEECH_STREAM && !PHRABIT_VOICE_PILOT
            throw TrialSpeechIssue.missing
            #else
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try policy.check(ticket)
                try await request.downloadAndInstall()
            }
            try policy.check(ticket)
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                throw TrialSpeechIssue.missing
            }
            #endif
        }
    }

    func begin() async throws {
        try await policy.run(.begin) { ticket in
            let transcriber = try await TrialSpeechAnalysis.installedModule { try policy.check(ticket) }
            try policy.check(ticket)
            #if !PHRABIT_VOICE_PILOT || PHRABIT_DAILY_BETA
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
            #endif
            guard hasPermission else { throw TrialSpeechIssue.denied }
            guard UIApplication.shared.applicationState == .active else { throw CancellationError() }
            #if PHRABIT_DAILY_BETA
            captureSetupStarted = .now
            #endif
            #if PHRABIT_SPEECH_STREAM
            let input = TrialSpeechStream.makeInput()
            let rate = try capture.startStream(input.continuation)
            stream = try TrialSpeechStream(input: input, sampleRate: rate, transcriber: transcriber)
            #elseif !PHRABIT_VOICE_PILOT
            try capture.start()
            #else
            #error("Voice pilot requires PHRABIT_SPEECH_STREAM")
            #endif
        }
    }

    func discard() {
        policy.discard()
    }

    #if PHRABIT_SPEECH_STREAM
    var recordingDeadline: ContinuousClock.Instant? { capture.streamDeadline }

    #if PHRABIT_DAILY_BETA
    func recognizeTranscript() async throws -> TrialTranscript {
        try await finishStream().result.transcript
    }
    #endif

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
    #endif

    func recognize() async throws -> String {
        #if PHRABIT_SPEECH_STREAM
        return try await finishStream().result.text
        #elseif !PHRABIT_VOICE_PILOT
        return try await policy.run(.recognize) { ticket in
            let audio = try capture.takeAudio()
            guard hasPermission else { throw TrialSpeechIssue.denied }
            let transcriber = try await TrialSpeechAnalysis.installedModule { try policy.check(ticket) }
            try policy.check(ticket)
            let analysis = TrialSpeechAnalysis(transcriber)
            cancelAnalysis = analysis.cancel
            let text = try await analysis.afterStop(audio) { try policy.check(ticket) }
            cancelAnalysis = nil
            return text
        }
        #endif
    }
}

private final class TrialSpeechCapture {
    #if !PHRABIT_VOICE_PILOT
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineTrialVoice", isDirectory: true)
    private var recordingURL: URL?
    private var recorder: AVAudioRecorder?
    #endif
    private var sessionActive = false
    #if PHRABIT_SPEECH_STREAM
    private var engine: AVAudioEngine?
    private var deadline: Task<Void, Never>?
    private(set) var streamDeadline: ContinuousClock.Instant?
    private(set) var stoppedAtLimit = false
    var streamIntact: Bool { stoppedAtLimit || engine?.isRunning == true }
    #endif

    deinit {
        discard()
    }

    private func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        sessionActive = true
    }

    #if PHRABIT_SPEECH_STREAM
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
    #endif

    #if !PHRABIT_VOICE_PILOT
    func start() throws {
        let manager = FileManager.default
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        do {
            try TrialSpeechAudio.removeOrphans(in: directory)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: protection)
        } catch {
            throw TrialSpeechIssue.storage
        }
        try activate()
        let file = directory.appendingPathComponent(UUID().uuidString + ".caf")
        recordingURL = file
        let recorder = try AVAudioRecorder(url: file, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        self.recorder = recorder
        guard recorder.prepareToRecord() else { throw TrialSpeechIssue.capture }
        do {
            try manager.setAttributes(protection, ofItemAtPath: file.path)
        } catch {
            throw TrialSpeechIssue.storage
        }
        try Task.checkCancellation()
        let duration = Double(TrialSpeechAudio.limitMilliseconds) / 1000
        guard recorder.record(forDuration: duration) else { throw TrialSpeechIssue.capture }
    }
    #endif

    func stop() {
        #if PHRABIT_SPEECH_STREAM
        deadline?.cancel()
        deadline = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        #endif
        #if !PHRABIT_VOICE_PILOT
        recorder?.stop()
        recorder = nil
        #endif
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }

    func discard() {
        stop()
        #if PHRABIT_SPEECH_STREAM
        streamDeadline = nil
        stoppedAtLimit = false
        #endif
        #if !PHRABIT_VOICE_PILOT
        if let file = recordingURL {
            try? FileManager.default.removeItem(at: file)
            recordingURL = nil
        }
        #endif
    }

    #if !PHRABIT_VOICE_PILOT
    func takeAudio() throws -> AVAudioFile {
        stop()
        guard let file = recordingURL else { throw TrialSpeechIssue.empty }
        let audio = try AVAudioFile(forReading: file)
        do {
            try FileManager.default.removeItem(at: file)
            recordingURL = nil
        } catch {
            throw TrialSpeechIssue.storage
        }
        return try TrialSpeechAudio.checked(audio)
    }
    #endif
}
#endif

#if !PHRABIT_VOICE_PILOT
extension TrialSpeechAudio {
    static func checked(_ audio: AVAudioFile) throws -> AVAudioFile {
        guard audio.length > 0 else { throw TrialSpeechIssue.silent }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 2048) else {
            throw TrialSpeechIssue.recognition
        }
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            guard let channel = buffer.floatChannelData?[0] else { throw TrialSpeechIssue.recognition }
            let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            if TrialSpeechAudio.hasSignal(samples) {
                audio.framePosition = 0
                return audio
            }
        }
        throw TrialSpeechIssue.silent
    }
}
#endif

#if PHRABIT_SPEECH_STREAM
final class TrialSpeechStream {
    #if PHRABIT_VOICE_PILOT
    struct Chunk: Sendable {
        let buffer: AVReadOnlyAudioPCMBuffer
        let received: ContinuousClock.Instant
    }
    #else
    typealias Chunk = AVReadOnlyAudioPCMBuffer
    #endif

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
        #if PHRABIT_VOICE_PILOT
        let packet = Chunk(buffer: chunk, received: .now)
        #else
        let packet = chunk
        #endif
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
            #if PHRABIT_VOICE_PILOT
            let chunk = packet.buffer
            #else
            let chunk = packet
            #endif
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
            #if PHRABIT_VOICE_PILOT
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
            #endif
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
#endif
