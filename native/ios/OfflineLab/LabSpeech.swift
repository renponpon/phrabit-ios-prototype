import Foundation

enum LabIssue: String, LocalizedError {
    #if !PHRABIT_FIXED_LAB
    case unavailable = "この端末の日本語音声認識は利用できません。"
    case missing = "日本語の音声認識データを先に準備してください。"
    case denied = "マイクを使えません。設定で許可してください。"
    case stopped = "録音を終了し破棄しました。14.8秒以内に停止してください。"
    case silent = "日本語を認識できませんでした。録音は残していません。"
    #endif
    case disconnected = "通信の状態が変わったため中止しました。"
    case translation = "この言語は未準備または非対応です。"

    var errorDescription: String? { rawValue }
}

#if !PHRABIT_FIXED_LAB
import AVFoundation
import Speech

@MainActor
final class LabSpeech {
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var sessionActive = false
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalLabVoice", isDirectory: true)

    init() {
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "caf" {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func module() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")) else {
            throw LabIssue.unavailable
        }
        return SpeechTranscriber(locale: locale, preset: .transcription)
    }

    func prepare() async throws {
        let transcriber = try await module()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try Task.checkCancellation()
            try await request.downloadAndInstall()
        }
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { throw LabIssue.missing }
    }

    func begin() async throws {
        let transcriber = try await module()
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { throw LabIssue.missing }
        try Task.checkCancellation()
        guard await AVAudioApplication.requestRecordPermission() else { throw LabIssue.denied }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        let file = directory.appendingPathComponent(UUID().uuidString + ".caf")
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        sessionActive = true
        recordingURL = file
        do {
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            self.recorder = recorder
            guard recorder.record(forDuration: 14.8) else { throw LabIssue.stopped }
        } catch {
            discard()
            throw error
        }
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
        if let file = recordingURL { try? FileManager.default.removeItem(at: file) }
        recordingURL = nil
    }

    func recognize() async throws -> String {
        guard let file = recordingURL, let recorder, recorder.isRecording,
              recorder.currentTime < 14.8 else {
            discard()
            throw LabIssue.stopped
        }
        stop()
        let audio = try AVAudioFile(forReading: file)
        try FileManager.default.removeItem(at: file)
        recordingURL = nil
        let transcriber = try await module()
        try Task.checkCancellation()
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { throw LabIssue.missing }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer { collector.cancel() }
        do {
            guard let end = try await analyzer.analyzeSequence(from: audio) else { throw LabIssue.silent }
            try await analyzer.finalizeAndFinish(through: end)
            let text = try await collector.value
            guard !text.isEmpty else { throw LabIssue.silent }
            return text
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
#endif
