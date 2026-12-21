#if os(iOS) && PHRABIT_INTEGRATED_STUDY
import AVFoundation
import CryptoKit
import Network
import SwiftUI
import WebKit

enum StudyRoute {
    static func root(_ bundle: Bundle) -> URL? {
        guard bundle.bundleIdentifier == "com.phrabit.accounts",
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "25.1",
              let host = bundle.object(forInfoDictionaryKey: "PhrabitIntegrationHost") as? String,
              host.range(of: #"\Aphrabit-integration-preview-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app\z"#,
                         options: .regularExpression) != nil,
              let digest = bundle.object(forInfoDictionaryKey: "StudyHostDigest") as? String,
              SHA256.hash(data: Data(host.utf8)).map({ String(format: "%02x", $0) }).joined() == digest
        else { return nil }
        return URL(string: "https://" + host + "/")
    }

    static func permits(_ url: URL, root: URL, login: Bool) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host else { return false }
        if login && ["vercel.com", "www.vercel.com"].contains(host) { return true }
        guard host == root.host else { return false }
        if login && parts.percentEncodedPath.hasPrefix("/.well-known/vercel/") { return true }
        return ["/", "/add", "/library", "/drill", "/learning", "/conversation"].contains(parts.percentEncodedPath)
            && (login || (parts.query == nil && parts.fragment == nil))
    }

    static let handoff = #"""
    if (location.origin !== expected || location.search || location.hash ||
        document.documentElement.dataset.phrabitStudy !== "25.1" ||
        document.visibilityState !== 'visible' ||
        document.querySelector('dialog[open], [aria-modal="true"], [aria-label="意味の確認"]')) return 'stop';
    if (!['/', '/add'].includes(location.pathname)) {
      if (!routed) window.dispatchEvent(new Event('phrabit:iphone-open'));
      return 'routing';
    }
    const input = document.getElementById('translation-input');
    if (!input) return 'waiting';
    const button = document.querySelector('button[data-phrabit-input="start"]');
    if (!button || input.value.trim() || button.closest('[inert]')) return 'stop';
    if (button.disabled || !button.getClientRects().length) return 'waiting';
    window.dispatchEvent(new Event('phrabit:iphone-open'));
    return 'ready';
    """#
}

@MainActor
final class StudyBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    private let root = StudyRoute.root(.main)
    private let monitor = NWPathMonitor()
    private var current: WKNavigation?
    private var accepted = false
    private var foreground = false
    private var handoff: Task<Void, Never>?
    private var bridge: IntegratedBridge?
    @Published private(set) var notice = "統合版を開いています…"
    @Published private(set) var connection: DailyConnection?
    @Published var showSettings = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "42FA678E-183E-46A9-901F-CC3257FEB241")!)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        bridge = IntegratedBridge(web: web, allowsTestURL: { [weak self] url in
            guard let self, let root = self.root, self.usable else { return false }
            return StudyRoute.permits(url, root: root, login: false)
        }, permitsTerraForText: { [weak self] text in
            self?.connected == true && DailyInput.accepts(text)
        }, online: { [weak self] in self?.connected == true ? self?.connection : nil })
        bridge?.settings = { [weak self] in
            self?.showSettings = true
            self?.suspend()
        }
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        monitor.start(queue: DispatchQueue(label: "Phrabit.StudyReachability"))
    }

    private var usable: Bool {
        foreground && accepted && !showSettings && !web.isLoading && web.window != nil &&
            UIApplication.shared.applicationState == .active
    }

    private var connected: Bool {
        connection != nil && usable && monitor.currentPath.status == .satisfied
    }

    func connect(_ browser: PilotBrowser) {
        guard browser.ready, foreground, showSettings else { return }
        connection?.close()
        connection = DailyConnection(browser: browser) { [weak self] in self?.connected == true }
        showSettings = false
    }

    func disconnect() {
        connection?.close()
        connection = nil
    }

    private func suspend() {
        handoff?.cancel()
        handoff = nil
        bridge?.setActive(false)
        connection?.invalidate()
        if accepted {
            web.evaluateJavaScript("window.dispatchEvent(new Event('phrabit:study-interrupted'));", completionHandler: nil)
        }
    }

    func refresh() {
        guard usable else { return }
        bridge?.setActive(true)
        web.evaluateJavaScript("window.dispatchEvent(new Event('phrabit:study-status'));", completionHandler: nil)
        receiveShortcut()
    }

    func scene(_ phase: ScenePhase) {
        foreground = phase == .active
        if !foreground {
            suspend()
            if phase == .background { TrialLaunch.clear() }
        } else if current == nil {
            open()
        } else {
            refresh()
        }
    }

    func open() {
        suspend()
        guard let root else {
            TrialLaunch.clear()
            notice = "検証先を確認できません。"
            return
        }
        accepted = false
        notice = "統合版を開いています…"
        current = web.load(URLRequest(url: root, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    func receiveShortcut() {
        if showSettings { TrialLaunch.clear(); return }
        guard usable, let root, let request = TrialLaunch.take(), handoff == nil else { return }
        handoff = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.handoff = nil } }
            var routed = false
            while !Task.isCancelled, self.usable, request.duration(to: .now) < .seconds(5) {
                let value = try? await self.web.callAsyncJavaScript(StudyRoute.handoff,
                    arguments: ["expected": "https://" + (root.host ?? ""), "routed": routed],
                    in: nil, contentWorld: .page)
                guard !Task.isCancelled, self.usable else { return }
                switch value as? String {
                case "routing": routed = true
                case "waiting": break
                case "ready":
                    self.bridge?.receiveAuthenticatedShortcut(request)
                    return
                default: return
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }

    func close() {
        suspend()
        disconnect()
        TrialLaunch.clear()
        bridge?.detach()
        monitor.cancel()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === web, action.targetFrame?.isMainFrame == true, let root, let url = action.request.url,
              StudyRoute.permits(url, root: root, login: !accepted) else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard webView === web, response.isForMainFrame, let http = response.response as? HTTPURLResponse,
              let root, let url = http.url, StudyRoute.permits(url, root: root, login: true) else { return .cancel }
        accepted = http.statusCode == 200 && http.mimeType == "text/html" &&
            StudyRoute.permits(url, root: root, login: false) &&
            http.value(forHTTPHeaderField: "Permissions-Policy")?.contains("microphone=()") == true &&
            http.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("connect-src 'self'") == true &&
            http.value(forHTTPHeaderField: "X-Phrabit-Study") == "25.1"
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        suspend()
        accepted = false
        current = navigation
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, current === navigation else { return }
        if !accepted {
            TrialLaunch.clear()
            notice = "Vercelでログイン後、必要なら再接続してください。"
            return
        }
        notice = ""
        refresh()
    }

    private func failed() {
        suspend()
        TrialLaunch.clear()
        accepted = false
        notice = "画面を開けません。通信を確認し、再接続してください。"
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if current === navigation { failed() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if current === navigation { failed() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

private struct StudyPage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
private struct StudySettings: View {
    @ObservedObject var host: StudyBrowser
    @StateObject private var pilot = PilotBrowser()
    @State private var connecting = false
    @State private var microphone = AVAudioApplication.shared.recordPermission == .granted
    @State private var preparing = false
    @State private var speechNotice = ""
    @State private var retained = false
    @AppStorage(TrialLaunch.optIn) private var shortcut = false

    var body: some View {
        VStack(spacing: 0) {
            if connecting && pilot.ready {
                ScrollView {
                    VStack(spacing: 16) {
                        Text("Terraの準備ができました").font(.headline)
                        Text("「Terraを使う」を押すと翻訳画面に戻ります。入力内容はまだ送信されていません。")
                            .foregroundStyle(.secondary)
                        Button("Terraを使う") {
                            host.connect(pilot)
                            retained = host.connection != nil
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }
            } else if connecting {
                Text(pilot.message).font(.footnote).padding()
                StudyPage(web: pilot.web)
                Button("接続し直す") { pilot.open() }.padding()
            } else {
                Form {
                    Section("音声入力") {
                        Button(preparing ? "日本語の音声認識を準備中…" : "日本語の音声認識を準備") {
                            preparing = true
                            speechNotice = ""
                            Task {
                                defer { preparing = false }
                                do {
                                    try await TrialSpeech().prepare()
                                    speechNotice = "日本語の音声認識を利用できます。"
                                } catch {
                                    speechNotice = "準備できません。通信と空き容量をご確認ください。"
                                }
                            }
                        }.disabled(preparing)
                        if !speechNotice.isEmpty { Text(speechNotice) }
                        Text("未準備の場合は認識データをダウンロードします。準備だけでは録音しません。")
                        if !microphone {
                            Button("マイクの使用を許可") {
                                Task { microphone = await AVAudioApplication.requestRecordPermission() }
                            }
                            Text("許可できない場合はiPhoneの設定でマイクを許可してください。")
                        }
                        Toggle("ショートカットで録音を開始", isOn: $shortcut).disabled(!microphone)
                        Text("端末の認証後だけ有効です。音声は端末内で文字にし、自動送信しません。")
                    }
                    Section("翻訳と学習用の解説") {
                        Text("日本国内の18歳以上の本人限定。Terra接続時に「送信」を押すと日本語（48文字まで）を検証サーバー経由でOpenAIに送ります。")
                        Text("送信の案内がある「ドリルに追加」を押すと、その日本語と中国語訳をOpenAIに送ります。翻訳と解説の生成は各1回分です。音声・履歴は送りません。個人情報や機密情報は入力しないでください。")
                        Text("接続はアプリ終了まで。未接続時は準備済みの端末内翻訳を使います。新規カードと復習記録はこのβ版内だけに保存します。")
                        if host.connection != nil {
                            Button("接続を解除", role: .destructive) { host.disconnect() }
                        } else {
                            Button("条件を満たし、同意して接続する") {
                                connecting = true
                                pilot.open()
                            }
                        }
                    }
                }
            }
            Divider()
            Button(connecting ? "接続せずに戻る" : "閉じる") { host.showSettings = false }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
        }
        .onDisappear { if !retained { pilot.close() } }
    }
}

@MainActor
struct StudyScreen: View {
    @StateObject private var host = StudyBrowser()
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(spacing: 0) {
            if !host.notice.isEmpty {
                HStack {
                    Text(host.notice)
                    Spacer()
                    Button("再接続") { host.open() }
                }.padding().font(.footnote)
            }
            StudyPage(web: host.web)
        }
        .overlay { if scene != .active { Color.black.ignoresSafeArea() } }
        .sheet(isPresented: $host.showSettings, onDismiss: { host.refresh() }) {
            StudySettings(host: host)
        }
        .onChange(of: scene, initial: true) { _, phase in host.scene(phase) }
        .onReceive(NotificationCenter.default.publisher(for: TrialLaunch.notification)) { _ in host.receiveShortcut() }
        .onDisappear { host.close() }
    }
}
#endif
