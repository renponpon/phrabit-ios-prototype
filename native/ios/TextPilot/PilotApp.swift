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
    @Published var fingerprint = ""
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

    func prepare() {
        consent = true
        run {
            self.fingerprint = try await self.connection.prepareFingerprint()
            return "初回のみ、下のキー指紋を担当者へ渡してください。登録済みなら同じキーで再確認できます。"
        }
    }

    func check() {
        run {
            self.message = "端末を確認しています…"
            try await self.connection.confirmPreparedDevice()
            self.message = "端末を確認しました。模擬翻訳を確認しています…"
            let service = try self.connection.service()
            let reply = try await service.translate(TrialTextRequest(text: "こんにちは", language: "zh"))
            guard reply.text == "你好！", reply.reading == "nǐ hǎo" else { throw TrialIssue.response }
            return "端末確認・模擬翻訳に成功しました。\nこんにちは → 你好！\nnǐ hǎo"
        }
    }

    func end() {
        consent = false
        operation?.cancel()
        connection.invalidate()
        browser.close()
        fingerprint = ""
        message = ""
    }

    private func run(_ action: @escaping @MainActor () async throws -> String) {
        guard consent, browser.ready, !busy else { return }
        busy = true
        message = "準備しています…"
        operation = Task {
            defer { busy = false; operation = nil }
            do {
                let result = try await action()
                try Task.checkCancellation()
                message = result
            } catch PilotBrowser.Failure.closed {
                message = "検証枠が閉じているか、端末の照合ができません。キーを作り直さず、この表示を担当者へ伝えてください。"
            } catch PilotBrowser.Failure.login {
                message = "ログイン状態を確認できません。「接続し直す」を押してください。"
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
                Text("確認を終了しました。再度試すにはアプリを終了して開き直してください。")
                Spacer()
            } else if !started {
                Text("専用の検証環境で、初回登録・再認証・固定文の表示を試します。音声や保存済みの内容は使いません。")
                Text("Vercelにログイン後、Appleの端末確認を使います。検証先にはキー指紋、署名などの確認情報と「こんにちは」だけを送ります。実際のAI翻訳は行いません。")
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
                            if session.fingerprint.isEmpty {
                                Button("検証用のキー指紋を確認") { session.prepare() }
                            }
                            Text(session.message)
                            if !session.fingerprint.isEmpty {
                                Text(session.fingerprint).font(.footnote.monospaced()).textSelection(.enabled)
                                Button("登録・再確認して「こんにちは」を試す") { session.check() }
                            }
                            if session.busy { ProgressView() }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.disabled(session.busy)
                } else if !session.message.isEmpty {
                    Text(session.message).font(.footnote)
                }
                HStack {
                    Button("接続し直す") { browser.open() }.disabled(session.busy)
                    Spacer()
                    Button("終了") { session.end(); ended = true }
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .padding()
    }
}
