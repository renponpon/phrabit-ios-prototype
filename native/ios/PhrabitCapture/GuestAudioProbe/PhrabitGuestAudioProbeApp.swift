import AVFAudio
import Combine
import SwiftUI
import UIKit

@main
@MainActor
struct PhrabitGuestAudioProbeApp: App {
    var body: some Scene {
        WindowGroup { GuestAudioProbeView() }
    }
}

@MainActor
private struct GuestAudioProbeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var probe = GuestAudioProbe()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("端末内の計測専用です。録音は測ったあとに削除し、音声も数値も送信しません。")
                    Text("静かな場所で試してください。話さなくても計測できます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("試す長さ") {
                    ForEach(GuestAudioSample.allCases) { sample in
                        Button("\(sample.label)を計測") { probe.start(sample) }
                            .disabled(probe.isBusy)
                    }
                    if probe.isBusy {
                        Button("中止して録音を削除", role: .cancel) { probe.cancel() }
                    }
                    if let status = probe.status {
                        Text(status).accessibilityIdentifier("probeStatus")
                    }
                }
                ForEach(GuestAudioSample.allCases) { sample in
                    if let result = probe.results[sample] {
                        Section(sample.label) { measurement(result) }
                    }
                }
                Section {
                    Text("容量と時間の目安を確認します。サーバー側のM4A構造検査の代わりではありません。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("録音サイズの確認")
            .onChange(of: scenePhase) { _, phase in
                if phase == .background || (phase != .active && probe.isRecording) {
                    probe.cancel(interrupted: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { notice in
                if let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   AVAudioSession.InterruptionType(rawValue: raw) == .began, probe.isRecording {
                    probe.cancel(interrupted: true)
                }
            }
        }
    }

    private func measurement(_ result: GuestM4AMetrics) -> some View {
        let playback = result.playbackMilliseconds.map { "\($0) ms" } ?? "計測不可"
        let packetTime = result.packetMilliseconds.map { "\($0) ms" } ?? "計測不可"
        let packetCount = result.packets.map { String($0) } ?? "計測不可"
        let format = result.isM4A ? (result.isAAC ? "M4A / AAC" : "M4A / AAC以外") : "M4A以外"
        return VStack(alignment: .leading, spacing: 6) {
            Text(result.check.label).font(.headline)
            Text("再生時間：\(playback)")
            Text("AAC換算：\(packetTime)（\(packetCount) パケット）")
            Text("容量：\(result.bytes) バイト")
            Text("形式：\(format)・\(result.sampleRate) Hz・\(result.channels) ch")
        }
        .textSelection(.enabled)
    }
}

@MainActor
private final class GuestAudioProbe: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var isBusy = false
    @Published private(set) var status: String?
    @Published private(set) var results: [GuestAudioSample: GuestM4AMetrics] = [:]
    private var recorder: AVAudioRecorder?
    private var activeRun: UUID?
    private var activeSample: GuestAudioSample?
    private var watchdog: Task<Void, Never>?
    private var audioSessionActive = false
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("phrabit-format-probe.m4a")

    var isRecording: Bool { recorder?.isRecording == true }

    override init() {
        super.init()
        if !discardFile() { status = deletionFailure }
    }

    func start(_ sample: GuestAudioSample) {
        guard !isBusy else { return }
        guard discardFile() else {
            status = deletionFailure
            return
        }
        let run = UUID()
        activeRun = run
        activeSample = sample
        isBusy = true
        results[sample] = nil
        status = "マイクを準備しています…"
        Task { [weak self] in
            let permitted = await Self.microphonePermission()
            guard let self, self.activeRun == run else { return }
            guard permitted else {
                self.finish("マイクが許可されていません。許可する場合はiPhoneの設定から変更してください。")
                return
            }
            guard UIApplication.shared.applicationState != .background else {
                self.cancel(interrupted: true)
                return
            }
            do {
                try self.beginRecording(sample, run: run)
            } catch {
                self.finish("録音を開始できませんでした。通話などが終わってから試してください。")
            }
        }
    }

    func cancel(interrupted: Bool = false) {
        guard isBusy else { return }
        finish(interrupted ? "画面の切り替えや通話で録音を中断しました。" : "計測を中止しました。")
    }

    private static func microphonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            }
        @unknown default: return false
        }
    }

    private func beginRecording(_ sample: GuestAudioSample, run: UUID) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [])
        try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        audioSessionActive = true
        guard FileManager.default.createFile(atPath: file.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else { throw ProbeError.start }
        let recording = try CaptureM4AEncoder.makeRecorder(at: file)
        recorder = recording
        recording.delegate = self
        guard recording.prepareToRecord() else { throw ProbeError.start }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        guard recording.record(forDuration: sample.seconds) else { throw ProbeError.start }
        status = "録音中：\(sample.label)。自動で止まります。"
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(sample.seconds + 3)) } catch { return }
            guard let self, self.activeRun == run else { return }
            self.finish("録音の終了を確認できなかったため中止しました。")
        }
    }

    private func finish(_ message: String, measured: GuestM4AMetrics? = nil) {
        let sample = activeSample
        activeRun = nil
        activeSample = nil
        watchdog?.cancel()
        watchdog = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        if audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        }
        isBusy = false
        guard discardFile() else {
            status = deletionFailure
            return
        }
        if let measured, let sample { results[sample] = measured }
        status = message
    }

    private func complete(_ identity: ObjectIdentifier, succeeded: Bool) {
        guard let recorder, ObjectIdentifier(recorder) == identity else { return }
        guard succeeded else {
            finish("録音を正常に終了できませんでした。")
            return
        }
        do {
            let metrics = try GuestM4AFileReader.measure(file)
            finish("計測しました。録音ファイルは削除しました。", measured: metrics)
        } catch {
            finish("録音ファイルの情報を読み取れませんでした。")
        }
    }

    private func discardFile() -> Bool {
        do {
            try FileManager.default.removeItem(at: file)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    private var deletionFailure: String { "一時ファイルを削除できませんでした。アプリを開き直してください。" }

    private enum ProbeError: Error { case start }

    nonisolated func audioRecorderDidFinishRecording(_ recording: AVAudioRecorder, successfully flag: Bool) {
        let identity = ObjectIdentifier(recording)
        Task { @MainActor [weak self] in self?.complete(identity, succeeded: flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recording: AVAudioRecorder, error: Error?) {
        let identity = ObjectIdentifier(recording)
        Task { @MainActor [weak self] in self?.complete(identity, succeeded: false) }
    }
}
