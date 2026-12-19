import AVFoundation
import Foundation
import Speech
#if os(iOS)
import UIKit
#endif

struct TrialSpeechAnalysis {
    let analyzer: SpeechAnalyzer
    let collector: Task<String, Error>

    init(_ transcriber: SpeechTranscriber) {
        analyzer = SpeechAnalyzer(modules: [transcriber])
        collector = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                try Task.checkCancellation()
                text += String(result.text.characters)
            }
            try Task.checkCancellation()
            return try TrialSpeechAudio.transcript(text)
        }
    }

    func cancel() {
        collector.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }

    @MainActor
    func afterStop(_ audio: AVAudioFile, check: () throws -> Void) async throws -> String {
        guard let end = try await analyzer.analyzeSequence(from: audio) else {
            throw TrialSpeechIssue.silent
        }
        try check()
        try await analyzer.finalizeAndFinish(through: end)
        try check()
        let text = try await collector.value
        try check()
        return text
    }

    static func module() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")),
              locale.language.languageCode?.identifier == "ja", locale.region?.identifier == "JP" else {
            throw TrialSpeechIssue.unavailable
        }
        return SpeechTranscriber(locale: locale, preset: .transcription)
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
    private var cancelAnalysis: (() -> Void)?
    private lazy var policy = TrialSpeechPolicy { [weak self] in
        #if PHRABIT_SPEECH_STREAM
        self?.stream?.cancel()
        self?.stream = nil
        #endif
        self?.cancelAnalysis?()
        self?.cancelAnalysis = nil
        self?.capture.discard()
    }

    init() {
        if TrialSpeechPolicy.isIdle {
            try? TrialSpeechAudio.removeOrphans(in: capture.directory)
        }
    }

    var hasPermission: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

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
            #if PHRABIT_SPEECH_STREAM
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
            #if PHRABIT_SPEECH_STREAM
            let input = TrialSpeechStream.makeInput()
            let rate = try capture.startStream(input.continuation)
            stream = try TrialSpeechStream(input: input, sampleRate: rate, transcriber: transcriber)
            #else
            try capture.start()
            #endif
        }
    }

    func discard() {
        policy.discard()
    }

    func recognize() async throws -> String {
        try await policy.run(.recognize) { ticket in
            #if PHRABIT_SPEECH_STREAM
            capture.stop()
            guard hasPermission else { throw TrialSpeechIssue.denied }
            guard let stream else { throw TrialSpeechIssue.empty }
            let result = try await stream.finish()
            try policy.check(ticket)
            self.stream = nil
            return result.text
            #else
            let audio = try capture.takeAudio()
            guard hasPermission else { throw TrialSpeechIssue.denied }
            let transcriber = try await TrialSpeechAnalysis.installedModule { try policy.check(ticket) }
            try policy.check(ticket)
            let analysis = TrialSpeechAnalysis(transcriber)
            cancelAnalysis = analysis.cancel
            let text = try await analysis.afterStop(audio) { try policy.check(ticket) }
            cancelAnalysis = nil
            return text
            #endif
        }
    }
}

private final class TrialSpeechCapture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineTrialVoice", isDirectory: true)
    private var recordingURL: URL?
    private var recorder: AVAudioRecorder?
    private var sessionActive = false
    #if PHRABIT_SPEECH_STREAM
    private var engine: AVAudioEngine?
    private var deadline: Task<Void, Never>?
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
        deadline = Task { [weak self, weak engine] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard let engine, self?.engine === engine else { return }
            self?.stop()
            input.finish()
        }
        return rate
    }
    #endif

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
        recorder?.stop()
        recorder = nil
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }

    func discard() {
        stop()
        if let file = recordingURL {
            try? FileManager.default.removeItem(at: file)
            recordingURL = nil
        }
    }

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
}
#endif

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

#if PHRABIT_SPEECH_STREAM
final class TrialSpeechStream {
    typealias Input = AsyncThrowingStream<AVReadOnlyAudioPCMBuffer, Error>
    typealias Channel = (stream: Input, continuation: Input.Continuation)

    struct Output: Sendable {
        let text: String
        let frames: Int
        let firstInput: ContinuousClock.Instant
    }

    private let input: Input.Continuation
    private let worker: Task<Output, Error>

    static func makeInput() -> Channel {
        Input.makeStream(bufferingPolicy: .bufferingOldest(256))
    }

    static func enqueue(_ chunk: AVReadOnlyAudioPCMBuffer, into input: Input.Continuation) {
        if case .dropped = input.yield(chunk) {
            input.finish(throwing: TrialSpeechIssue.capture)
        }
    }

    static func drain(_ stream: Input, limit: TrialSpeechAudio.FrameLimit,
                      consume: (AVAudioPCMBuffer) throws -> Void) async throws -> Int {
        var budget = limit
        var signal = false
        for try await chunk in stream {
            try Task.checkCancellation()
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
                    let frames = try await TrialSpeechStream.drain(input.stream, limit: limit) { buffer in
                        try send(converter.convert(buffer, at: nil))
                    }
                    try send(converter.flush())
                    feed.finish()
                    guard let firstInput else { throw TrialSpeechIssue.silent }
                    try await analysis.analyzer.finalizeAndFinishThroughEndOfInput()
                    let text = try await analysis.collector.value
                    try Task.checkCancellation()
                    return Output(text: text, frames: frames, firstInput: firstInput)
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
