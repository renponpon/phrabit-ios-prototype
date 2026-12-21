#if PHRABIT_INTEGRATION_PREVIEW
import CryptoKit
import Foundation

enum IntegratedPreviewRoute {
    static func destination(host: String, bundle: String?, version: String?) -> URL? {
        guard bundle == "com.phrabit.accounts", version == "23.1",
              host.range(of: #"\Aphrabit-integration-preview-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app\z"#,
                         options: .regularExpression) != nil,
              SHA256.hash(data: Data(host.utf8)).map({ String(format: "%02x", $0) }).joined()
                == "7456dc3c58108b80d8c3f1f42c9222201e1d6c9f86d790ab7272a7991d6021f0"
        else { return nil }
        return URL(string: "https://" + host + "/")
    }

    static func allows(_ url: URL, root: URL, login: Bool) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host else { return false }
        if login && ["vercel.com", "www.vercel.com"].contains(host) { return true }
        guard host == root.host else { return false }
        if login && parts.percentEncodedPath.hasPrefix("/.well-known/vercel/") { return true }
        return ["/", "/add", "/library", "/drill", "/conversation", "/learning", "/data-safety"].contains(parts.percentEncodedPath)
            && (login || (parts.query == nil && parts.fragment == nil))
    }

    static let handoff = #"""
    if (location.origin !== expected || location.search || location.hash ||
        !document.querySelector('script[src="/simulation.js"]') ||
        document.visibilityState !== 'visible') return 'blocked';
    const home = ['/', '/add'].includes(location.pathname);
    const port = window.webkit?.messageHandlers?.phrabitIntegrated;
    if (!port || Object.getPrototypeOf(port) !== Object.prototype ||
        !Object.hasOwn(port, 'postMessage') || typeof port.postMessage !== 'function' ||
        typeof window.webkit.messageHandlers.phrabitApp?.postMessage !== 'function') return 'blocked';
    if (!home) {
      if (!['/drill', '/library', '/conversation', '/learning', '/data-safety'].includes(location.pathname)) return 'blocked';
      if (!routed) window.dispatchEvent(new Event('phrabit:iphone-open'));
      return 'routing';
    }
    const input = document.getElementById('translation-input');
    if (!input) return document.querySelector('[role="alert"]') ? 'blocked' : 'waiting';
    const control = document.querySelector('button[data-phrabit-input="start"]');
    if (!control || document.querySelector('dialog[open], [aria-modal="true"], [aria-label="意味の確認"]')) return 'busy';
    if (!sample || input.value.trim()) {
      window.dispatchEvent(new Event('phrabit:iphone-open'));
      return 'opened';
    }
    if (control.disabled || !control.getClientRects().length || control.closest('[inert]')) return 'waiting';
    const send = port.postMessage;
    let context;
    try {
      port.postMessage = function(message) {
        if (message?.action === 'ready') context = message;
        return send.call(port, message);
      };
      window.dispatchEvent(new Event('phrabit:iphone-open'));
    } finally {
      port.postMessage = send;
    }
    if (!context) return 'waiting';
    if (context.language !== 'ja' || !/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i.test(context.id) ||
        !control.isConnected || control.disabled || input.value.trim() ||
        location.origin !== expected || document.visibilityState !== 'visible') return 'opened';
    await send.call(port, {action:'start', id:context.id, language:'ja'});
    return 'sample';
    """#
}

#if os(iOS)
import SwiftUI
import WebKit

@MainActor
final class IntegratedPreviewBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    private let root: URL?
    private var current: WKNavigation?
    private var confirmed = false
    private var foreground = false
    private var navigating = false
    private var handoff: Task<Void, Never>?
    @Published private(set) var notice = "検証画面を確認しています…"
    @Published var sampleEnabled = false

    override init() {
        let bundle = Bundle.main
        root = IntegratedPreviewRoute.destination(
            host: bundle.object(forInfoDictionaryKey: "PhrabitIntegrationHost") as? String ?? "",
            bundle: bundle.bundleIdentifier,
            version: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func open() {
        guard let root else {
            TrialLaunch.clear()
            notice = "統合版の検証先を確認できません。"
            return
        }
        if current != nil { reset() }
        notice = "検証画面を確認しています…"
        current = web.load(URLRequest(url: root, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    func scene(_ state: ScenePhase) {
        foreground = state == .active
        if foreground {
            if current == nil { open() }
            receiveShortcut()
        } else {
            handoff?.cancel()
            handoff = nil
            if state == .background { TrialLaunch.clear() }
        }
    }

    private func reset() {
        handoff?.cancel()
        handoff = nil
        TrialLaunch.clear()
        confirmed = false
        sampleEnabled = false
    }

    func close() {
        reset()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    private var usable: Bool {
        guard foreground, confirmed, !navigating, !web.isLoading, web.window != nil,
              UIApplication.shared.applicationState == .active,
              let root, let url = web.url else { return false }
        return IntegratedPreviewRoute.allows(url, root: root, login: false)
    }

    func receiveShortcut() {
        guard foreground, confirmed, let root, !navigating, let request = TrialLaunch.take() else { return }
        guard handoff == nil else { return }
        let wantsSample = sampleEnabled
        handoff = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.handoff = nil } }
            var routed = false
            while !Task.isCancelled, self.foreground, self.confirmed, request.duration(to: .now) < .seconds(5) {
                if !self.usable {
                    if routed { return }
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                    continue
                }
                let origin = "https://" + (root.host ?? "")
                let reply = try? await self.web.callAsyncJavaScript(
                    IntegratedPreviewRoute.handoff,
                    arguments: ["expected": origin, "sample": wantsSample && self.sampleEnabled, "routed": routed],
                    in: nil, contentWorld: .page)
                guard !Task.isCancelled, self.usable else { return }
                switch reply as? String {
                case "routing": routed = true
                case "waiting": break
                case "sample", "opened": self.notice = ""; return
                case "busy": return
                default: self.notice = "画面を確認できないため、見本入力を中止しました。"; return
                }
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            if !Task.isCancelled { self.notice = "起動要求の期限が切れました。自動では再開しません。" }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === web, action.targetFrame?.isMainFrame == true, let root,
              let url = action.request.url, IntegratedPreviewRoute.allows(url, root: root, login: true) else { return .cancel }
        if !IntegratedPreviewRoute.allows(url, root: root, login: false) { reset() }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard webView === web, response.isForMainFrame, let http = response.response as? HTTPURLResponse,
              let root, let url = http.url, IntegratedPreviewRoute.allows(url, root: root, login: true) else { return .cancel }
        confirmed = http.statusCode == 200 && http.mimeType == "text/html" &&
            IntegratedPreviewRoute.allows(url, root: root, login: false) &&
            http.value(forHTTPHeaderField: "Permissions-Policy")?.contains("microphone=()") == true &&
            http.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("connect-src 'self'") == true
        if !confirmed { reset() }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if current != nil && current !== navigation { reset() }
        navigating = true
        confirmed = false
        current = navigation
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web, let navigation, navigation === current else { return }
        navigating = false
        if confirmed {
            notice = ""
            receiveShortcut()
        } else {
            reset()
            notice = "Vercelでログイン後、必要なら再接続してください。"
        }
    }

    private func failed() {
        reset()
        navigating = false
        notice = "検証画面を開けません。通信を確認して再接続してください。"
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === current { failed() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === current { failed() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

private struct IntegratedPreviewPage: UIViewRepresentable {
    let browser: IntegratedPreviewBrowser
    func makeUIView(context: Context) -> WKWebView { browser.web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
struct IntegratedPreviewScreen: View {
    @StateObject private var browser = IntegratedPreviewBrowser()
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if browser.notice.isEmpty {
                    Toggle("ショートカットで見本入力", isOn: $browser.sampleEnabled)
                } else {
                    Text(browser.notice)
                    Spacer()
                    Button("再接続") { browser.open() }
                }
            }
            .font(.footnote)
            .padding(.horizontal)
            .frame(minHeight: 44)
            IntegratedPreviewPage(browser: browser)
        }
        .overlay { if scene != .active { Color.ink.ignoresSafeArea() } }
        .onChange(of: scene, initial: true) { _, state in browser.scene(state) }
        .onReceive(NotificationCenter.default.publisher(for: TrialLaunch.notification)) { _ in browser.receiveShortcut() }
        .onDisappear { browser.close() }
    }
}
#endif
#endif
