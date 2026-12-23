import SwiftUI
import WebKit

enum OriginalInputOptions {
    static let shortcut = "phrabit.original.startAfterAuthentication"
    static var build: String? {
        guard Bundle.main.bundleIdentifier == "com.phrabit.app",
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              version.range(of: #"\A[1-9][0-9]{1,3}\.[1-9][0-9]{0,3}\z"#, options: .regularExpression) != nil,
              version != "42.1", version != "27.1",
              Bundle.main.object(forInfoDictionaryKey: "PhrabitOriginalBuild") as? String == version
        else { return nil }
        return version
    }
    static var permittedBuild: Bool { build != nil }
}

@MainActor
protocol OriginalInputPort: AnyObject {
    func setActive(_ value: Bool)
    func receiveAuthenticatedShortcut(_ request: ContinuousClock.Instant)
}

@available(iOS 27.0, *)
extension IntegratedBridge: OriginalInputPort {}

@available(iOS 27.0, *)
struct OriginalInputSettings: View {
    let useTerra: (PilotBrowser) -> Void
    let disableTerra: () -> Void
    @StateObject private var browser = PilotBrowser()
    @AppStorage(OriginalInputOptions.shortcut) private var shortcut = false
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var preparing = false
    @State private var accepting = false
    @State private var opened = false
    @State private var handedOff = false

    var body: some View {
        NavigationStack {
            Form {
                Section("端末内で認識") {
                    Toggle("認証後のショートカットで録音を開始", isOn: $shortcut)
                    Button("日本語の認識データを準備") {
                        preparing = true
                        Task {
                            defer { preparing = false }
                            do {
                                try await TrialSpeech().prepare()
                                message = "音声認識の準備ができました。録音はしていません。"
                            } catch { message = "認識データを準備できませんでした。" }
                        }
                    }.disabled(preparing)
                    if !message.isEmpty { Text(message) }
                    Text("オフライン時は端末にインストール済みの翻訳言語を使用します。")
                }
                Section("Terra") {
                    Text("本人限定・日本国内の18歳以上。端末を確認して接続します。「送信」を押したときだけ日本語の文章をOpenAIに送ります。音声は送りません。解説はログインメニューで別途オンにしてください。")
                    Toggle("条件を満たし、文章の送信に同意する", isOn: $accepting)
                    if opened && !browser.ready {
                        OriginalConnectionPage(web: browser.web).frame(minHeight: 300)
                        Text(browser.message)
                    }
                    if browser.ready {
                        Button("本人端末を確認してTerraを使う") {
                            handedOff = true
                            useTerra(browser)
                            dismiss()
                        }.disabled(!accepting)
                    } else {
                        Button(opened ? "再接続" : "検証先に接続") {
                            opened = true
                            browser.open()
                        }.disabled(!accepting || browser.page == nil)
                    }
                    Button("端末内だけで使う") {
                        disableTerra()
                        dismiss()
                    }
                }
            }
            .navigationTitle("翻訳と音声")
            .toolbar { Button("閉じる") { dismiss() } }
            .onDisappear { if !handedOff { browser.close() } }
        }
    }
}

private struct OriginalConnectionPage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
