import SwiftUI
import WebKit

#if !PHRABIT_ACCOUNT_PILOT || !PHRABIT_ISOLATED_ACCOUNT
#error("Standalone pilot only")
#endif

@main
struct AccountPilotApp: App {
    @StateObject private var session = PilotSession()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                Text("アカウント検証専用・録音なし").font(.caption).padding(6)
                if session.failed {
                    ContentUnavailableView {
                        Label("検証画面を開けません", systemImage: "network.slash")
                    } description: {
                        Text("試験期間と通信環境を確認してください。")
                    } actions: {
                        Button("開き直す") { session.load() }
                    }
                } else {
                    PilotView(session: session)
                }
            }
            .preferredColorScheme(.dark)
            .sheet(item: $session.prompt, onDismiss: session.finish) { prompt in
                AccountPromptView(prompt: prompt, choose: session.choose)
            }
        }
    }
}

private struct PilotView: UIViewRepresentable {
    let session: PilotSession
    func makeUIView(context: Context) -> WKWebView { session.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
private final class PilotSession: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    @Published var prompt: AccountPrompt?
    @Published var failed = false
    private var page = UUID()
    private var pending: AccountPrompt?
    private var result: [String: String]?
    private let host = Bundle.main.object(forInfoDictionaryKey: "AccountPreviewHost") as? String ?? ""
    private let expires = TimeInterval(Bundle.main.object(forInfoDictionaryKey: "AccountPreviewExpires") as? String ?? "") ?? 0
    let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())

    override init() {
        super.init()
        web.navigationDelegate = self
        web.configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "phrabitApp")
        load()
    }

    private var origin: URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = "/"
        return parts.url
    }

    func load() {
        guard Bundle.main.bundleIdentifier == "com.phrabit.accounts",
              host.range(of: #"\Aphrabit-accounts[a-z0-9]{4,16}-beta-web\.vercel\.app\z"#, options: .regularExpression) != nil,
              let url = origin, permits(url) else { failed = true; return }
        failed = false
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private func permits(_ url: URL?) -> Bool {
        guard let url else { return false }
        return Date().timeIntervalSince1970 < expires &&
            url.scheme == "https" && url.host == host && url.port == nil &&
            url.user == nil && url.password == nil &&
            ["/", "/add", "/drill", "/library", "/learning", "/data-safety"].contains(url.path)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && permits(action.request.url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse,
              permits(http.url), http.statusCode == 200, http.mimeType == "text/html",
              http.value(forHTTPHeaderField: "X-Phrabit-Pilot") == "accounts-v1" else {
            failed = true
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        invalidate()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        invalidate()
        failed = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { webViewWebContentProcessDidTerminate(webView) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webViewWebContentProcessDidTerminate(webView)
    }

    private func invalidate() {
        page = UUID()
        let old = pending
        pending = nil
        result = nil
        prompt = nil
        old?.reply(["failure": "page"], nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard !failed, pending == nil, message.webView === web, message.frameInfo.isMainFrame,
              message.name == "phrabitApp", permits(message.frameInfo.request.url), permits(web.url),
              let data = message.body as? [String: String] else {
            replyHandler(nil, "unavailable")
            return
        }
        if ["ready", "leave", "cancel"].contains(data["action"] ?? "") {
            replyHandler(true, nil)
            return
        }
        guard UIApplication.shared.applicationState == .active, data.count == 3, data["action"] == "account",
              let purpose = data["purpose"], ["login", "confirm"].contains(purpose),
              let nonce = data["nonce"], nonce.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil else {
            replyHandler(nil, "unavailable")
            return
        }
        let next = AccountPrompt(page: page, nonce: nonce, purpose: purpose, reply: replyHandler)
        pending = next
        prompt = next
    }

    func choose(_ id: UUID, _ choice: [String: String]) {
        guard prompt?.id == id else { return }
        result = choice
        prompt = nil
    }

    func finish() {
        guard let current = pending else { return }
        Task {
            for _ in 0..<30 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard pending?.id == current.id else { return }
            let valid = current.page == page && !failed && permits(web.url) && UIApplication.shared.applicationState == .active
            let reply = valid ? result ?? ["failure": "cancelled"] : ["failure": "page"]
            pending = nil
            result = nil
            current.reply(reply, nil)
        }
    }
}
