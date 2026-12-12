import SwiftUI
import WebKit
import PhrabitCaptureCore

@main
struct GuestTabsApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var tabs = GuestTabsController()

    var body: some Scene {
        WindowGroup {
            Group {
                if let web = tabs.web {
                    GuestTabsView(web: web)
                        .alert("音声を使って翻訳しますか？", isPresented: $tabs.askConsent) {
                            Button("キャンセル", role: .cancel) { tabs.cancel() }
                            Button("同意して録音") { tabs.accept() }
                        } message: {
                            Text("「停止して翻訳」を押すと、音声をOpenAIに、認識した日本語をGoogle Geminiに送ります。14.8秒で自動停止した場合は送信しません。ログインメニューで同意を取り消せます。")
                        }
                        .overlay {
                            if tabs.failed {
                                ContentUnavailableView {
                                    Label("Phrabitを開けませんでした", systemImage: "wifi.exclamationmark")
                                } description: {
                                    Text("通信を確認してからお試しください。")
                                } actions: {
                                    Button("再読み込み") { tabs.load() }
                                }
                                .background(.background)
                            }
                        }
                } else {
                    Text("接続先が設定されていません。")
                }
            }
            .onChange(of: phase, initial: true) { _, next in tabs.changePhase(next) }
            .onReceive(NotificationCenter.default.publisher(for: CaptureLaunchRequest.notification)) { _ in
                if phase == .active { tabs.openFromControl() }
            }
        }
    }
}

private struct GuestTabsView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
private final class GuestTabsController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    @Published var askConsent = false
    @Published var failed = false
    private(set) var web: WKWebView?
    private let config = GuestTabsConfiguration()
    private let browser = CaptureBrowserLogin()
    private let recorder = AudioRecorder()
    private var context: String?
    private var target: GuestBetaTranslation.Target?
    private var pendingUntil: TimeInterval = 0
    private var active = false
    private var recording = false
    private var operation: UUID?
    private var task: Task<Void, Never>?
    private var pageID = UUID()
    private var loggingIn = false
    private let consentKey = "phrabit.tabs.audio-consent-v1"
    private var consent: Bool {
        guard let config else { return false }
        return UserDefaults.standard.string(forKey: consentKey) == config.api.absoluteString
    }

    override init() {
        super.init()
        guard config != nil else { return }
        let settings = WKWebViewConfiguration()
        let content = settings.userContentController
        content.addScriptMessageHandler(self, contentWorld: .page, name: "phrabitApp")
        content.addScriptMessageHandler(self, contentWorld: .defaultClient, name: "phrabitTap")
        let taps = """
        document.addEventListener('click', event => {
          if (!event.isTrusted) return;
          const button = event.target.closest('button[data-phrabit-mic]:enabled');
          if (button) window.webkit.messageHandlers.phrabitTap.postMessage(button.dataset.phrabitMic);
        }, true);
        """
        content.addUserScript(WKUserScript(source: taps, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: settings)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.contentInsetAdjustmentBehavior = .never
        web = view
        recorder.onTimeLimit = { [weak self] in self?.cancel("14.8秒で停止しました。音声は送信していません。") }
        recorder.onFailure = { [weak self] in self?.cancel("録音できませんでした。") }
        recorder.onInterruption = { [weak self] in self?.cancel("録音が中断されました。") }
        load()
    }

    func load() {
        guard let config else { return }
        failed = false
        web?.load(URLRequest(url: config.web))
    }

    func changePhase(_ phase: ScenePhase) {
        active = phase == .active
        if active {
            openFromControl()
        } else if phase == .background {
            pendingUntil = 0
            cancel()
        }
    }

    func openFromControl() {
        guard CaptureLaunchRequest.consume(), !loggingIn, operation == nil, !failed else { return }
        pendingUntil = ProcessInfo.processInfo.systemUptime + 5
        requestTranslationTab()
    }

    private func requestTranslationTab() {
        guard active, pendingUntil > ProcessInfo.processInfo.systemUptime, config?.permits(web?.url) == true else { return }
        web?.evaluateJavaScript("window.dispatchEvent(new Event('phrabit:iphone-open'))")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && config?.permits(action.request.url) == true ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pageID = UUID()
        context = nil
        cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        requestTranslationTab()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        context = nil
        pendingUntil = 0
        cancel()
        failed = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { webViewWebContentProcessDidTerminate(webView) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webViewWebContentProcessDidTerminate(webView)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let config, message.webView === web, message.frameInfo.isMainFrame,
              config.permits(message.frameInfo.request.url), config.permits(web?.url) else {
            replyHandler(nil, "origin")
            return
        }
        if message.name == "phrabitTap" {
            if active, onTranslationTab {
                switch message.body as? String {
                case "start": begin()
                case "stop": stop()
                default: break
                }
            }
            replyHandler(true, nil)
            return
        }
        guard message.name == "phrabitApp", let data = message.body as? [String: String] else {
            replyHandler(nil, "invalid")
            return
        }
        if data["action"] == "login" {
            guard active, operation == nil, !loggingIn, let raw = data["url"], let url = config.loginURL(raw) else {
                replyHandler(nil, "unavailable")
                return
            }
            loggingIn = true
            pendingUntil = 0
            let page = pageID
            Task {
                defer { loggingIn = false }
                do {
                    let callback = try await browser.open(url)
                    guard page == pageID, config.permits(web?.url) else { throw CancellationError() }
                    replyHandler(try CaptureAuthConfiguration.authorizationCode(from: callback), nil)
                } catch {
                    replyHandler(nil, "cancelled")
                }
            }
            return
        }
        if data["action"] == "revoke" {
            UserDefaults.standard.removeObject(forKey: consentKey)
            pendingUntil = 0
            cancel()
        } else if let identifier = data["context"], UUID(uuidString: identifier) != nil {
            switch data["action"] {
            case "ready":
                guard onTranslationTab, let language = GuestBetaTranslation.Target(rawValue: data["target"] ?? "") else {
                    replyHandler(nil, "tab")
                    return
                }
                if context != identifier || target != language { cancel() }
                context = identifier
                target = language
                if active, pendingUntil > ProcessInfo.processInfo.systemUptime { begin() }
            case "leave" where context == identifier:
                context = nil
                cancel()
            case "cancel" where context == identifier:
                cancel()
            default: break
            }
        }
        replyHandler(true, nil)
    }

    private var onTranslationTab: Bool {
        guard config?.permits(web?.url) == true, let path = web?.url?.path else { return false }
        return ["", "/", "/add"].contains(path)
    }

    private func emit(_ phase: String, _ values: [String: String] = [:]) {
        guard let context, onTranslationTab else { return }
        var payload = values
        payload["context"] = context
        payload["phase"] = phase
        web?.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('phrabit:iphone-capture',{detail:payload}));",
                                 arguments: ["payload": payload], in: nil, in: .page, completionHandler: nil)
    }

    private func begin() {
        pendingUntil = 0
        guard active, context != nil, operation == nil, !loggingIn, onTranslationTab else { return }
        operation = UUID()
        emit("preparing")
        if consent { start() } else { askConsent = true }
    }

    func accept() {
        guard operation != nil, let config else { return }
        UserDefaults.standard.set(config.api.absoluteString, forKey: consentKey)
        start()
    }

    private func start() {
        guard let identifier = operation else { return }
        task = Task {
            do {
                try await recorder.start(maximumDuration: 14.8, authorized: {
                    self.operation == identifier && self.consent && self.onTranslationTab
                })
                recording = true
                emit("recording")
            } catch {
                if operation == identifier { cancel("録音できません。マイクの許可を確認してください。") }
            }
        }
    }

    private func stop() {
        guard let identifier = operation, let config, let target, recording, consent else { return }
        recording = false
        let data: Data
        do {
            let file = try recorder.stop()
            defer { recorder.discard(file) }
            guard recorder.completedDurationMilliseconds < 14_800 else {
                cancel("14.8秒で停止しました。音声は送信していません。")
                return
            }
            data = try Data(contentsOf: file)
        } catch {
            cancel("もう少し長く話してください。音声は送信していません。")
            return
        }
        let duration = recorder.completedDurationMilliseconds
        emit("sending")
        task = Task {
            let client = GuestBetaTranslation(provider: AppleGuestAttest(),
                                              store: KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe),
                                              consent: { [weak self] in
                self?.operation == identifier && self?.consent == true && self?.onTranslationTab == true
            }, exchange: config.exchange)
            do {
                let result = try await client.submitStoppedRecording(data, milliseconds: duration, target: target, sessionID: identifier)
                guard operation == identifier else { return }
                emit("result", ["source": result.sourceText, "text": result.targetText,
                                "language": result.targetLanguage, "reading": result.reading ?? ""])
                operation = nil
                task = nil
            } catch {
                guard operation == identifier else { return }
                switch error {
                case GuestBetaTranslation.Failure.daily: cancel("今日の利用上限に達しました。")
                case GuestBetaTranslation.Failure.tooFrequent: cancel("少し待ってからお試しください。")
                default: cancel("音声翻訳を完了できませんでした。")
                }
            }
        }
    }

    func cancel(_ message: String? = nil) {
        guard operation != nil else { return }
        operation = nil
        task?.cancel()
        task = nil
        askConsent = false
        recording = false
        recorder.cancel()
        if let message { emit("error", ["message": message]) } else { emit("cancelled") }
    }
}
