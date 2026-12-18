import SwiftUI
import WebKit

@main
struct PilotApp: App {
    var body: some Scene {
        WindowGroup { PilotScreen() }
    }
}

private struct LoginWindow: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
private final class PilotSession: ObservableObject {
    @Published private(set) var attempted = false
    @Published private(set) var prepared = false
    @Published private(set) var timing = ""
    @Published var message = ""
    @Published var busy = false
    let browser = PilotBrowser()
    private var consent = false
    private var operation: Task<Void,Never>?
    private var service: TrialVerifiedTextService?
    private var request: TrialTextRequest?
    private var preparation = ""
    private lazy var connection = TrialDeviceConnection(browser: browser) { [weak self] in
        let allowed = self?.consent == true
        return TrialTextAccess(textConsent: allowed, deviceVerified: false, regionAllowed: allowed,
                               ageAllowed: allowed, connected: self?.browser.ready == true)
    }

    private func elapsed(_ start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now).components
        return "\(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000) ms"
    }

    func prepare() {
        guard !attempted, !busy, !prepared, browser.ready else { return }
        let start = ContinuousClock.now
        consent = true
        timing = ""
        run {
            self.message = "端末を確認しています。例文はまだ送信していません。"
            let ticket = try await self.connection.confirmPreparedDevice()
            try Task.checkCancellation()
            let service = try self.connection.service()
            let request = try service.prepare(ticket, started: start)
            try Task.checkCancellation()
            self.service = service
            self.request = request
            self.preparation = "認証・準備 " + self.elapsed(start)
            self.timing = self.preparation
            self.prepared = true
            return "準備できました。ボタンを押すまで例文は送りません。"
        }
    }

    func translate() {
        guard prepared, !busy, !attempted, browser.ready, let service, let request else { return }
        let start = ContinuousClock.now
        prepared = false
        run {
            var shown: String?
            self.browser.onTranslation = { [weak self] text in
                guard let self, self.consent, self.attempted, service.access.permitted else { return }
                shown = self.elapsed(start)
                self.timing = self.preparation + " ／ 訳文 " + (shown ?? "")
                self.message = text + "\nピンインを確認中…（未確定）"
            }
            guard service.access.permitted else { throw TrialIssue.unavailable }
            try Task.checkCancellation()
            self.attempted = true
            self.message = "例文を翻訳しています…"
            let reply = try await service.translate(request)
            try Task.checkCancellation()
            let total = self.elapsed(start)
            self.timing = self.preparation + " ／ 訳文 " + (shown ?? total) + " ／ 完了 " + total
            return "\(reply.text)\n\(reply.reading ?? "ピンインは確認できませんでした。")"
        }
    }

    func invalidate() {
        consent = false
        prepared = false
        browser.onTranslation = nil
        service = nil
        request = nil
        operation?.cancel()
        connection.invalidate()
    }

    func end() {
        invalidate()
        browser.close()
        message = ""
    }

    private func run(_ action: @escaping @MainActor () async throws -> String) {
        guard consent, browser.ready, !busy else { return }
        busy = true
        message = "準備しています…"
        operation = Task {
            defer {
                busy = false
                operation = nil
                if !prepared { invalidate() }
            }
            do {
                let result = try await action()
                try Task.checkCancellation()
                message = result
            } catch where attempted {
                message = "訳文を受け取れませんでした。送信済みの可能性があるため、再送せず終了してください。"
            } catch PilotBrowser.Failure.closed {
                message = "検証枠が閉じているか、端末の照合ができません。キーを作り直さず、この表示を担当者へ伝えてください。"
            } catch PilotBrowser.Failure.login {
                message = "ログイン状態を確認できません。「接続し直す」を押してください。"
            } catch GuestDeviceCheckError.unsupportedKeyState {
                message = "登録済みの端末キーが見つかりません。再インストールせず、このまま終了してください。"
            } catch GuestDeviceCheckError.unsupported {
                message = "この端末ではAppleの端末確認を利用できません。"
            } catch {
                message = "接続または検証に失敗しました。自動再送やキーの作り直しは行いません。"
            }
        }
    }
}

private struct PilotScreen: View {
    @StateObject private var session = PilotSession()
    var body: some View {
        PilotPanel(session: session, browser: session.browser)
            .id(ObjectIdentifier(session))
    }
}

private struct PilotPanel: View {
    @ObservedObject var session: PilotSession
    @ObservedObject var browser: PilotBrowser
    @State private var consent = false
    @State private var started = false
    @State private var ended = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Phrabit   本人用テスト").font(.title2.bold())
            if ended {
                Text("確認を終了しました。")
                Spacer()
            } else if !started {
                Text(PilotSentence.text).font(.headline)
                Text("ログイン後、検証先にキー指紋と署名を送り端末を確認します。翻訳ボタンを押すと上の例文だけをOpenAIに送ります。録音や保存フレーズの送信はしません。")
                Toggle("日本国内にいる成人のテスト担当者本人として、この確認に同意します", isOn: $consent)
                Button("本人用の検証先を開く") {
                    started = true
                    browser.open()
                }.disabled(!consent)
                Spacer()
            } else {
                Text(browser.message).font(.callout)
                if !browser.ready, let host = browser.web.url?.host {
                    Text(host).font(.caption).foregroundStyle(.secondary)
                }
                LoginWindow(web: browser.web)
                    .frame(maxHeight: browser.ready ? 0 : .infinity)
                    .accessibilityHidden(browser.ready)
                if browser.ready {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(PilotSentence.text).font(.headline)
                            Text(session.message).textSelection(.enabled)
                            if !session.timing.isEmpty {
                                Text(session.timing).font(.footnote).monospacedDigit()
                            }
                            if session.prepared {
                                Button("例文をOpenAIで1回翻訳") { session.translate() }
                            } else if !session.busy && !session.attempted {
                                Button("端末確認をやり直す") { session.prepare() }
                            }
                            if session.busy { ProgressView() }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.disabled(session.busy)
                } else if !session.message.isEmpty {
                    Text(session.message).font(.footnote)
                }
                HStack {
                    if !session.attempted && !browser.ready {
                        Button("接続し直す") { browser.open() }.disabled(session.busy)
                    }
                    Spacer()
                    Button("終了") { session.end(); ended = true }
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .onChange(of: browser.ready) { _, ready in
            if ready && consent && started && !ended { session.prepare() }
            if !ready { session.invalidate() }
        }
        .padding()
    }
}
