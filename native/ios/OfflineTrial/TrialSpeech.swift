import AVFoundation
import Foundation
import Speech
import UIKit

@MainActor
final class TrialSpeech {
    private let capture = TrialSpeechCapture()
    private var cancelAnalysis: (() -> Void)?
    private lazy var policy = TrialSpeechPolicy { [weak self] in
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

    private func module() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")),
              locale.language.languageCode?.identifier == "ja", locale.region?.identifier == "JP" else {
            throw TrialSpeechIssue.unavailable
        }
        return SpeechTranscriber(locale: locale, preset: .transcription)
    }

    func isPrepared() async -> Bool {
        guard !Task.isCancelled, let transcriber = try? await module() else { return false }
        let status = await AssetInventory.status(forModules: [transcriber])
        return !Task.isCancelled && status == .installed
    }

    func prepare() async throws {
        try await policy.run(.prepare) { ticket in
            let transcriber = try await module()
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

    private func installedModule(_ ticket: UUID) async throws -> SpeechTranscriber {
        let transcriber = try await module()
        try policy.check(ticket)
        let status = await AssetInventory.status(forModules: [transcriber])
        try policy.check(ticket)
        guard status != .unsupported else { throw TrialSpeechIssue.unavailable }
        guard status == .installed else { throw TrialSpeechIssue.missing }
        return transcriber
    }

    func begin() async throws {
        try await policy.run(.begin) { ticket in
            let transcriber = try await installedModule(ticket)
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
            try capture.start()
        }
    }

    func discard() {
        policy.discard()
    }

    func recognize() async throws -> String {
        try await policy.run(.recognize) { ticket in
            let audio = try capture.takeAudio()
            guard hasPermission else { throw TrialSpeechIssue.denied }
            let transcriber = try await installedModule(ticket)
            try policy.check(ticket)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let collector = Task {
                var text = ""
                for try await result in transcriber.results where result.isFinal {
                    try Task.checkCancellation()
                    text += String(result.text.characters)
                }
                return text
            }
            cancelAnalysis = {
                collector.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
            guard let end = try await analyzer.analyzeSequence(from: audio) else {
                throw TrialSpeechIssue.silent
            }
            try policy.check(ticket)
            try await analyzer.finalizeAndFinish(through: end)
            try policy.check(ticket)
            let text = try await collector.value
            try policy.check(ticket)
            cancelAnalysis = nil
            return try TrialSpeechAudio.transcript(text)
        }
    }
}

private final class TrialSpeechCapture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineTrialVoice", isDirectory: true)
    private var recordingURL: URL?
    private var recorder: AVAudioRecorder?
    private var sessionActive = false

    deinit {
        discard()
    }

    func start() throws {
        let manager = FileManager.default
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        do {
            try TrialSpeechAudio.removeOrphans(in: directory)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: protection)
        } catch {
            throw TrialSpeechIssue.storage
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        sessionActive = true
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
        guard recorder.record(forDuration: 14.8) else { throw TrialSpeechIssue.capture }
    }

    private func stop() {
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
