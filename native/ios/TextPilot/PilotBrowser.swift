import Foundation

enum PilotOrigin {
    static func page(host: String) -> URL? {
        guard host.range(of: #"\Aphrabit-text-pilot-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app\z"#,
                         options: .regularExpression) != nil, host.utf8.count <= 74 else { return nil }
        return URL(string: "https://" + host + "/pilot.html")
    }

    static func permits(_ url: URL, page: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host else { return false }
        return host == page.host || host == "vercel.com" || host == "www.vercel.com"
    }
}

#if os(iOS)
import WebKit
import Combine

@MainActor
final class PilotBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    enum Failure: Error { case login, closed, unexpected }
    @Published private(set) var ready = false
    @Published private(set) var message = ""
    let page: URL?
    let web: WKWebView
    private let world = WKContentWorld.world(name: "PhrabitTerraMock")
    private var current: WKNavigation?
    private var closed = false
    private var documentAccepted = false
    private var revision = UUID()

    override init() {
        let host = Bundle.main.object(forInfoDictionaryKey: "PhrabitTextPilotHost") as? String
        page = Bundle.main.bundleIdentifier == "com.phrabit.accounts" ? PilotOrigin.page(host: host ?? "") : nil
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func open() {
        guard !closed else { return }
        guard let page else { message = "検証先が設定されていません。"; return }
        reset("接続しています…")
        current = web.load(URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    func close() {
        closed = true
        current = nil
        reset("")
        web.stopLoading()
        let store = web.configuration.websiteDataStore
        if !store.isPersistent {
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        }
    }

    private func reset(_ text: String) {
        revision = UUID()
        ready = false
        documentAccepted = false
        message = text
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !closed, let page, let url = action.request.url, action.targetFrame != nil,
              PilotOrigin.permits(url, page: page) else {
            if action.targetFrame?.isMainFrame == true { reset("許可された画面以外への移動を中止しました。") }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let page, let http = response.response as? HTTPURLResponse,
              let url = http.url, PilotOrigin.permits(url, page: page) else { return .cancel }
        if response.isForMainFrame {
            documentAccepted = url == page && http.statusCode == 200 && http.mimeType == "text/html"
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        current = navigation
        reset("画面を確認しています…")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !closed, let navigation, navigation === current, let page else { return }
        guard documentAccepted, web.url == page else {
            message = web.url?.host == page.host ? "ログイン後に「接続し直す」を押してください。" :
                "Vercelにメールでログインしてください。二段階認証には認証アプリのコードを使います。"
            return
        }
        let token = revision
        Task {
            guard token == revision, web.url == page else { return }
            let valid = try? await web.callAsyncJavaScript(
                "return location.href === expected && !!document.getElementById('phrabit-fixed-zh-once-v1')",
                arguments: ["expected": page.absoluteString], in: nil, contentWorld: world)
            guard token == revision, web.url == page else { return }
            ready = valid as? Bool == true
            message = ready ? "本人用の検証先に接続しました。" : "検証ページを確認できませんでした。"
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === current { reset("通信が中断されました。接続し直してください。") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === current { reset("ログインまたは通信を確認してください。") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reset("接続が終了しました。接続し直してください。")
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func send(_ path: String, body: Data, headers: [String:String], expected: Int) async throws -> Data {
        try Task.checkCancellation()
        guard ready, let page, web.url == page, !web.isLoading else { throw Failure.login }
        guard (1...2048).contains(body.count), let value = String(data: body, encoding: .utf8) else {
            throw Failure.unexpected
        }
        let token = revision
        let result = try await web.callAsyncJavaScript(Self.exchange,
            arguments: ["expected":page.absoluteString, "path":path, "body":value, "headers":headers],
            in: nil, contentWorld: world)
        try Task.checkCancellation()
        guard token == revision, ready, web.url == page, let reply = result as? [String:Any],
              let status = reply["status"] as? Int else { throw Failure.login }
        if status == 503 { throw Failure.closed }
        guard status == expected, let data = reply["data"] as? String,
              (1...2048).contains(data.utf8.count) else { throw Failure.unexpected }
        return Data(data.utf8)
    }

    private static let exchange = #"""
    if (location.href !== expected || !document.getElementById("phrabit-fixed-zh-once-v1") ||
        !["/api/ios/guest/challenge","/api/ios/guest/device-check",
          "/api/beta/challenge","/api/beta/translate"].includes(path)) throw Error("origin");
    const payload = JSON.parse(body);
    const fields = Object.keys(payload).sort().join();
    const allowed = path === "/api/beta/translate" ? "language,requestId,text" :
        path === "/api/beta/challenge" ? "requestId" :
        path.endsWith("/challenge") ? "keyHash,purpose" : "challengeId,keyHash,proof";
    if (fields !== allowed || (path === "/api/ios/guest/challenge" && payload.purpose !== "device-check"))
        throw Error("fields");
    const outgoing = {"Content-Type":"application/json","Accept":"application/json"};
    if (path === "/api/beta/translate") {
        if (payload.text !== "この授業は途中からでも参加できますか？" || payload.language !== "zh" ||
            !/^[a-f0-9]{64}$/.test(headers["X-Device-Challenge"]) ||
            !/^[a-zA-Z0-9+/]{1,1366}={0,2}$/.test(headers["X-Device-Proof"] ?? "")) throw Error("sample");
        outgoing["X-Device-Challenge"] = headers["X-Device-Challenge"];
        outgoing["X-Device-Proof"] = headers["X-Device-Proof"];
    }
    const target = new URL(path, expected).href;
    const result = await fetch(target, {method:"POST", body, headers:outgoing, mode:"same-origin",
        credentials:"same-origin", redirect:"error", cache:"no-store", referrerPolicy:"no-referrer",
        signal:AbortSignal.timeout(path === "/api/beta/translate" ? 20000 : 12000)});
    if (result.url !== target || result.redirected || result.headers.get("content-type")?.split(";")[0] !== "application/json")
        throw Error("response");
    const reader = result.body.getReader();
    const decoder = new TextDecoder("utf-8",{fatal:true});
    let length = 0, data = "";
    while (true) {
        const part = await reader.read();
        if (part.done) break;
        length += part.value.length;
        if (length > 2048) { await reader.cancel(); throw Error("limit"); }
        data += decoder.decode(part.value,{stream:true});
    }
    return {status:result.status, data:data+decoder.decode()};
    """#
}
#endif
