#if os(iOS) && PHRABIT_VOICE_PILOT && PHRABIT_TEXT_PILOT && PHRABIT_SPEECH_STREAM
import AVFoundation
import SwiftUI
import WebKit

@main
struct VoicePilotApp: App {
    @StateObject private var session = VoicePilotSession()

    var body: some Scene {
        WindowGroup {
            VoicePilotPanel(session: session, browser: session.browser)
        }
    }
}

private struct LoginWindow: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct VoiceTrial: Identifiable {
    typealias Instant = ContinuousClock.Instant
    let id = UUID()
    let prompt: String
    let start = ContinuousClock.now
    var recording: Instant?
    var authorized: Instant?
    var stopped: Instant?
    var automatic = false
    var voiceEnd: Instant?
    var recognized: Instant?
    var submitted: Instant?
    var received: Instant?
    var displayed: Instant?
    var completed: Instant?
    var translation = ""
    var reading: String?
    var failure: String?

    var expires: Instant { start.advanced(by: .seconds(24)) }

    func duration(_ from: Instant?, _ to: Instant?) -> String {
        guard let from, let to, from <= to else { return "—" }
        let span = from.duration(to: to).components
        return "\(span.seconds * 1000 + span.attoseconds / 1_000_000_000_000_000) ms"
    }

    var metGoal: Bool? {
        guard let voiceEnd, let stopped, let displayed, voiceEnd <= stopped, stopped <= displayed else { return nil }
        return voiceEnd.duration(to: displayed) <= .milliseconds(1500)
    }

    var voiceTime: String {
        metGoal == nil ? "推定不可" : duration(voiceEnd, displayed)
    }

    var authorizationWait: String {
        guard let stopped, let authorized else { return "—" }
        return authorized <= stopped ? "停止前に完了" : duration(stopped, authorized)
    }
}

@MainActor
private final class VoicePilotSession: ObservableObject {
    enum Phase { case consent, idle, preparing, starting, recording, finalizing, confirming, sending, ended }

    @Published private(set) var phase = Phase.consent
    @Published private(set) var prepared = false
    @Published private(set) var settling = false
    @Published private(set) var message = ""
    @Published private(set) var current: VoiceTrial?
    @Published private(set) var results: [VoiceTrial] = []
    let browser = PilotBrowser()
    private let speech = TrialSpeech()
    private var active = false
    private var revision = UUID()
    private var work: Task<Void, Never>?
    private var verification: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var ticket: PilotTicket?
    private var matched: String?
    private lazy var connection = TrialDeviceConnection(browser: browser) { [weak self] in
        let allowed = self?.canUseTicket == true
        return TrialTextAccess(textConsent: allowed, deviceVerified: false, regionAllowed: allowed,
                               ageAllowed: allowed, connected: allowed)
    }

    var prompt: String? {
        guard PilotSentence.samples.count == 3, results.count < 3,
              results.allSatisfy({ $0.completed != nil }) else { return nil }
        return PilotSentence.samples[results.count]
    }

    func markVisible(_ id: UUID) {
        if let index = results.firstIndex(where: { $0.id == id && $0.completed != nil && $0.displayed == nil }) {
            results[index].displayed = .now
        }
    }

    private var connected: Bool {
        active && UIApplication.shared.applicationState == .active && phase != .consent && phase != .ended
            && browser.ready && browser.page != nil && browser.web.url == browser.page && !browser.web.isLoading
    }

    private var canUseTicket: Bool {
        guard connected, let current else { return false }
        return current.prompt == prompt && ContinuousClock.now < current.expires
    }

    func open() {
        guard phase == .consent, active, PilotSentence.samples.count == 3,
              Set(PilotSentence.samples).count == 3 else { return }
        phase = .idle
        browser.open()
    }

    func scene(_ state: ScenePhase) {
        active = state == .active
        if !active && !(state == .inactive && phase == .preparing) {
            cancel("画面を離れたため中止しました。")
        }
    }

    func cancel(_ status: String = "中止しました。") {
        guard phase != .ended, phase != .consent else { return }
        if phase == .sending, var trial = current {
            trial.failure = status
            results.append(trial)
            reset("試験を停止しました。送信済みの可能性があるため再送しません。")
        } else {
            reset(phase == .idle ? "" : status)
        }
    }

    private func reset(_ status: String) {
        revision = UUID()
        if let pending = phase == .sending ? work : (ticket == nil ? verification : nil) {
            settling = true
            Task { [weak self] in
                await pending.value
                self?.settling = false
            }
        }
        work?.cancel()
        verification?.cancel()
        timer?.cancel()
        expiry?.cancel()
        work = nil
        verification = nil
        timer = nil
        expiry = nil
        current = nil
        matched = nil
        ticket = nil
        speech.discard()
        connection.invalidate()
        phase = .idle
        message = status
    }

    func end() {
        reset("")
        phase = .ended
        results.removeAll()
        browser.close()
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == revision, connected, current == nil || canUseTicket else { throw CancellationError() }
    }

    private func run(_ action: @escaping @MainActor (UUID) async throws -> Void) -> Task<Void, Never> {
        let token = revision
        return Task {
            do {
                try check(token)
                try await action(token)
            } catch {
                guard revision == token else { return }
                switch error {
                case let issue as VoiceDeliveryIssue:
                    cancel(issue.message)
                case PilotBrowser.Failure.login:
                    cancel("検証ページの接続を確認できませんでした。")
                case PilotBrowser.Failure.unexpected:
                    cancel("検証ページの応答を確認できませんでした。")
                case TrialIssue.unavailable:
                    cancel("端末確認の有効時間または送信条件を確認できませんでした。")
                case TrialIssue.response:
                    cancel("端末確認の応答または署名を確認できませんでした。")
                case is CancellationError:
                    cancel("処理が中断されたか、確認の有効時間を過ぎました。")
                case TrialSpeechIssue.missing, TrialSpeechIssue.denied, TrialSpeechIssue.unavailable:
                    prepared = false
                    cancel(error.localizedDescription)
                case let issue as TrialSpeechIssue:
                    cancel(issue.rawValue)
                case GuestDeviceCheckError.unsupportedKeyState:
                    cancel("登録済みキーを確認できません。再インストールせず終了してください。")
                case PilotBrowser.Failure.closed:
                    cancel("検証枠または端末の確認に失敗しました。終了してください。")
                default:
                    cancel("確認に失敗したか、有効時間を過ぎました。自動再送はしません。")
                }
            }
        }
    }

    func prepare() {
        guard connected, phase == .idle, !prepared else { return }
        phase = .preparing
        message = "マイクと日本語の認識データを準備中…"
        work = run { [self] token in
            if AVAudioApplication.shared.recordPermission == .undetermined {
                let granted = await AVAudioApplication.requestRecordPermission()
                guard granted else { throw TrialSpeechIssue.denied }
                for _ in 0..<20 {
                    if connected { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            try check(token)
            guard speech.hasPermission else { throw TrialSpeechIssue.denied }
            try await speech.prepare()
            try check(token)
            prepared = true
            reset("準備できました。「録音中」と表示されたら例文を読んでください。")
        }
    }

    func begin() {
        guard phase == .idle, !settling, connected, prepared, let prompt else { return }
        let trial = VoiceTrial(prompt: prompt)
        revision = trial.id
        current = trial
        phase = .starting
        message = "マイクを起動中…"
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: trial.expires, clock: .continuous) } catch { return }
            guard self?.revision == trial.id else { return }
            self?.cancel("確認の有効時間を過ぎました。")
        }
        work = run { [self] token in
            try await speech.begin()
            try check(token)
            guard let limit = speech.recordingDeadline else { throw TrialSpeechIssue.capture }
            current?.recording = .now
            phase = .recording
            message = "録音中 ・ 最長14.8秒"
            timer = Task { [weak self] in
                do { try await Task.sleep(until: limit, clock: .continuous) } catch { return }
                guard self?.revision == token else { return }
                self?.stop(automatic: true)
            }
        }
        verification = run { [self] token in
            let verified = try await connection.confirmPreparedDevice()
            try check(token)
            guard verified.valid else { throw TrialIssue.response }
            ticket = verified
            current?.authorized = .now
        }
    }

    func stop(automatic: Bool = false) {
        guard phase == .recording, let limit = speech.recordingDeadline else { return }
        let pressed = ContinuousClock.now
        timer?.cancel()
        timer = nil
        phase = .finalizing
        message = "日本語を確定中…"
        work = run { [self] token in
            let finished = try await speech.finishStream()
            try check(token)
            let timedOut = automatic || pressed >= limit || finished.automatic
            current?.automatic = timedOut
            current?.stopped = timedOut ? limit : pressed
            current?.recognized = .now
            current?.voiceEnd = finished.result.lastVoice
            let transcript = finished.result.text
            guard let prompt, let fixed = PilotSentence.match(transcript, expected: prompt), fixed == prompt else {
                message = "例文と一致しません。送信せず、再録音の準備をしています。"
                await verification?.value
                try check(token)
                reset("例文と一致しないため未送信です。もう一度録音できます。\n端末内の認識：\(transcript)")
                return
            }
            matched = fixed
            if timedOut {
                phase = .confirming
                message = "14.8秒で自動停止しました。例文と一致しましたが、まだ送信していません。"
            } else {
                try await send(token)
            }
        }
    }

    func confirm() {
        guard phase == .confirming, current?.automatic == true, canUseTicket else { return }
        phase = .finalizing
        work = run { [self] token in try await send(token) }
    }

    private func send(_ token: UUID) async throws {
        message = "端末確認を待っています…"
        await verification?.value
        try check(token)
        guard phase == .finalizing, let ticket, let matched, matched == prompt, let start = current?.start,
              current?.submitted == nil else { throw TrialIssue.unavailable }
        let service = try connection.service()
        let request = try service.prepare(ticket, started: start, text: matched)
        try check(token)
        guard service.access.permitted, request.text == matched, request.language == "zh",
              request.requestId == ticket.requestId else { throw TrialIssue.input }
        phase = .sending
        current?.submitted = .now
        message = "例文を翻訳中…"
        let reply = try await service.translate(request)
        try check(token)
        guard var trial = current, trial.id == token, phase == .sending, service.access.permitted,
              reply.requestId == ticket.requestId else {
            throw VoiceDeliveryIssue.binding
        }
        trial.received = .now
        trial.translation = reply.text
        trial.reading = reply.reading
        trial.completed = .now
        results.append(trial)
        reset(results.count == 3 ? "3文の試験が終了しました。" : "次の例文に進めます。")
    }
}

private struct VoicePilotPanel: View {
    @ObservedObject var session: VoicePilotSession
    @ObservedObject var browser: PilotBrowser
    @Environment(\.scenePhase) private var scene
    @State private var consent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Phrabit   本人用音声テスト").font(.headline)
                Spacer()
                if session.phase != .consent && session.phase != .ended {
                    Button("終了") { session.end() }.buttonStyle(.bordered)
                }
            }
            if session.phase == .ended {
                Text("確認を終了しました。")
                Spacer()
            } else if session.phase == .consent {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("次の3文を順に、各1回だけ中国語に翻訳します。")
                        ForEach(PilotSentence.samples, id: \.self) { sample in
                            Text(sample).font(.headline)
                        }
                        Text("録音開始時に、検証先にキー指紋と署名を送って端末を確認します。音声と途中の認識結果はこの端末だけで処理します。")
                        Text("「停止して翻訳」を押し、確定した日本語が例文と一致した場合のみ、その定型文を検証先経由でOpenAIに送ります。自動停止した場合は別途確認します。")
                        Text("音声は保存しません。認識文・訳文・計測結果はこの画面だけに表示します。")
                        Toggle("日本国内にいる成人のテスト担当者本人として、この確認に同意します", isOn: $consent)
                        Button("本人用の検証先を開く") { session.open() }.disabled(!consent)
                    }
                }
            } else {
                Text(browser.message).font(.footnote).foregroundStyle(.secondary)
                if !browser.ready, let host = browser.web.url?.host {
                    Text(host).font(.caption).foregroundStyle(.secondary)
                }
                LoginWindow(web: browser.web)
                    .frame(maxHeight: browser.ready ? 0 : .infinity)
                    .clipped()
                    .allowsHitTesting(!browser.ready)
                    .accessibilityHidden(browser.ready)
                if browser.ready {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            controls
                            if session.results.count == 3 && session.results.allSatisfy({ $0.completed != nil }) {
                                summary
                                DisclosureGroup("詳しい時間の内訳") {
                                    ForEach(session.results) { trial in result(trial) }
                                }
                            } else if !session.results.isEmpty {
                                Divider()
                                let completed = session.results.filter { $0.completed != nil }.count
                                Text("完了 \(completed) / 3　試行 \(session.results.count) / 3").font(.headline)
                                ForEach(session.results.reversed()) { trial in
                                    result(trial)
                                    Divider()
                                }
                                Text("発話末は音量からの推定です。表示は中国語の全文が画面に現れるときの計測です。自動停止時は確認待ちも含みます。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(session.message).font(.footnote)
                    Button("接続し直す") { browser.open() }.disabled(session.phase != .idle)
                }
            }
        }
        .padding()
        .buttonStyle(.borderedProminent)
        .overlay { if scene != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
        .onChange(of: scene, initial: true) { _, state in session.scene(state) }
        .onChange(of: browser.ready) { _, ready in
            if !ready { session.cancel("接続が失効したため中止しました。") }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if session.phase != .sending && session.phase != .idle,
               let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue {
                session.cancel("音声が中断されたため破棄しました。")
            }
        }
        .onDisappear { session.end() }
    }

    private var summary: some View {
        let count = session.results.filter { $0.metGoal == true }.count
        let measured = session.results.filter { $0.metGoal != nil }.count
        return VStack(alignment: .leading, spacing: 8) {
            Text(measured == 0 ? "発話末を推定できませんでした" : "発話末から1.5秒以内　\(count) / \(measured) 件").font(.headline)
            ForEach(session.results) { trial in
                Divider()
                Text(trial.prompt).font(.footnote)
                Text(trial.translation).font(.headline)
                    .onAppear { session.markVisible(trial.id) }
                Text(trial.reading ?? "ピンインなし").font(.footnote).foregroundStyle(.secondary)
                let stop = trial.automatic ? "自動停止" : "停止"
                Text("発話末 \(trial.voiceTime) ／ \(stop) \(trial.duration(trial.stopped, trial.displayed))")
                    .font(.footnote.bold()).monospacedDigit()
            }
            Text("いずれも訳文表示まで。発話末は音量からの推定です。自動停止時は確認待ちを含みます。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var controls: some View {
        if let prompt = session.prompt {
            Text("例文 \(session.results.count + 1) / 3").font(.subheadline).foregroundStyle(.secondary)
            Text(prompt).font(.title3.bold())
        }
        if !session.message.isEmpty { Text(session.message) }
        switch session.phase {
        case .idle where session.prompt != nil:
            if session.settling {
                ProgressView("直前の処理を終了中…")
            } else if session.prepared {
                Button("録音を開始") { session.begin() }
            } else {
                Text("必要な場合はAppleから日本語の認識データをダウンロードします。まだ録音は始まりません。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("マイクを許可して認識データを準備") { session.prepare() }
            }
        case .recording:
            Button("停止して翻訳") { session.stop() }
        case .confirming:
            Button("この例文をOpenAIに送信して翻訳") { session.confirm() }
        case .starting, .preparing, .finalizing, .sending:
            ProgressView()
        default:
            EmptyView()
        }
        if session.phase == .sending {
            Button("表示を中止（送信は取り消せません）") { session.cancel() }.buttonStyle(.bordered)
        } else if session.phase != .idle {
            Button("中止して破棄") { session.cancel() }.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func result(_ trial: VoiceTrial) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(trial.prompt).font(.subheadline.bold())
            if trial.completed != nil {
                Text(trial.translation).font(.title3.bold())
                    .onAppear { session.markVisible(trial.id) }
                Text(trial.reading ?? "ピンインなし").foregroundStyle(.secondary)
                let stop = trial.automatic ? "自動停止" : "停止ボタン"
                Text("発話末（推定）→ 訳文表示　\(trial.voiceTime)")
                    .font(.subheadline.bold())
                Group {
                    Text("\(stop) → 訳文表示　\(trial.duration(trial.stopped, trial.displayed))")
                    Text("\(stop) → 認識確定　\(trial.duration(trial.stopped, trial.recognized))")
                    Text("\(stop) → 認証準備　\(trial.authorizationWait)")
                    Text("送信処理 → 訳文受信　\(trial.duration(trial.submitted, trial.received))")
                    Text("訳文受信 → 表示　\(trial.duration(trial.received, trial.displayed))")
                    Text("\(stop) → ピンイン完了　\(trial.duration(trial.stopped, trial.reading == nil ? nil : trial.completed))")
                    Text("開始 → 録音中　\(trial.duration(trial.start, trial.recording))")
                    Text("開始 → 認証準備　\(trial.duration(trial.start, trial.authorized))")
                    Text("開始 → 訳文表示　\(trial.duration(trial.start, trial.displayed))")
                }.font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(trial.failure ?? "応答を確認できませんでした。").foregroundStyle(.orange)
                Text("未完了 ・ 再送しません").font(.footnote)
            }
        }.monospacedDigit()
    }
}
#endif
