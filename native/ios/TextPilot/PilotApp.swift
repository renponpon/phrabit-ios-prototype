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
    @Published var message = ""
    @Published var busy = false
    let browser = PilotBrowser()
    private var consent = false
    private var operation: Task<Void,Never>?
    private lazy var connection = TrialDeviceConnection(browser: browser) { [weak self] in
        let allowed = self?.consent == true
        return TrialTextAccess(textConsent: allowed, deviceVerified: false, regionAllowed: allowed,
                               ageAllowed: allowed, connected: self?.browser.ready == true)
    }

    func check() {
        guard !attempted, !busy, browser.ready else { return }
        consent = true
        run {
            self.message = "端末を確認しています…"
            try await self.connection.confirmPreparedDevice()
            try Task.checkCancellation()
            let service = try self.connection.service()
            self.attempted = true
            self.message = "端末を確認しました。例文を翻訳しています…"
            let reply = try await service.translate(TrialTextRequest(text: PilotSentence.text, language: "zh"))
            return "\(reply.text)\n\(reply.reading ?? "ピンインは確認できませんでした。")"
        }
    }

    func end() {
        consent = false
        operation?.cancel()
        connection.invalidate()
        browser.close()
        message = ""
    }

    private func run(_ action: @escaping @MainActor () async throws -> String) {
        guard consent, browser.ready, !busy else { return }
        busy = true
        message = "準備しています…"
        operation = Task {
            defer { busy = false; operation = nil; consent = false; connection.invalidate() }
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
                Text("Vercelにログイン後、登録済みのキーで端末を確認します。検証先にキー指紋と署名を送り、上の例文だけをOpenAIに送って中国語に翻訳します。録音や保存フレーズの送信はしません。")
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
                            if !session.attempted {
                                Button("端末を確認し、例文をOpenAIで1回翻訳") { session.check() }
                            }
                            if session.busy { ProgressView() }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.disabled(session.busy)
                } else if !session.message.isEmpty {
                    Text(session.message).font(.footnote)
                }
                HStack {
                    if !session.attempted {
                        Button("接続し直す") { browser.open() }.disabled(session.busy)
                    }
                    Spacer()
                    Button("終了") { session.end(); ended = true }
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .padding()
    }
}
