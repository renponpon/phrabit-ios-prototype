import Combine
import Foundation
import WebKit

@MainActor
final class GuestInAppBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    enum Failure {
        case blockedReturn
        case pageUnavailable
        case navigation

        var message: String {
            switch self {
            case .blockedReturn:
                return "Vercelの画面から、許可されていない戻り先を開こうとしたため停止しました。"
            case .pageUnavailable:
                return "検証ページに戻りましたが、ページを確認できませんでした。"
            case .navigation:
                return "検証ページへの移動が途中で止まりました。"
            }
        }
    }

    @Published private(set) var isReady = false
    @Published private(set) var isLoading = false
    @Published private(set) var failure: Failure?
    let webView: WKWebView
    private var page: URL?
    private var activeNavigation: WKNavigation?
    private var navigationResponseMatches = false
    private let proofWorld = WKContentWorld.world(name: "PhrabitDeviceCheck")

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func open(_ url: URL) {
        guard GuestInAppWebRequest.page(url.absoluteString) == url else { return }
        page = url
        navigationResponseMatches = false
        isReady = false
        isLoading = true
        failure = nil
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        activeNavigation = webView.load(request)
        if activeNavigation == nil {
            handleNavigationFailure()
        }
    }

    func send(_ route: GuestCheckJSONAPI.Route, _ data: Data, code: String) async throws -> GuestCheckJSONAPI.Reply {
        guard route == .challenge || route == .confirm, isReady, let page, webView.url == page,
              let pass = GuestInAppWebRequest.code(code), !data.isEmpty, data.count <= 35 * 1024,
              let body = String(data: data, encoding: .utf8) else {
            throw GuestDeviceCheckError.unexpectedResponse
        }
        try Task.checkCancellation()
        let value = try await webView.callAsyncJavaScript(
            GuestInAppWebRequest.confirmScript,
            arguments: ["expected": page.absoluteString, "path": route.rawValue, "body": body, "code": pass],
            in: nil, contentWorld: proofWorld
        )
        try Task.checkCancellation()
        guard isReady, webView.url == page, let result = value as? [String: Any],
              let status = result["status"] as? Int, (200...599).contains(status),
              let reply = result["body"] as? String, (1...2_048).contains(reply.utf8.count) else {
            throw GuestDeviceCheckError.unexpectedResponse
        }
        return .init(status: status, body: Data(reply.utf8))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let page, let url = action.request.url else { return .cancel }
        guard action.targetFrame?.isMainFrame == true else {
            if action.targetFrame == nil, action.sourceFrame.isMainFrame {
                handleNavigationFailure(.blockedReturn)
            }
            return .cancel
        }
        guard url == page || GuestInAppWebRequest.isVercelAuthNavigation(url) else {
            handleNavigationFailure(.blockedReturn)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse,
              let url = response.url else { return .cancel }
        guard let page, url == page || GuestInAppWebRequest.isVercelAuthNavigation(url) else {
            handleNavigationFailure(.blockedReturn)
            return .cancel
        }
        navigationResponseMatches = url == page && response.statusCode == 200 && response.mimeType == "text/html"
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activeNavigation = navigation
        navigationResponseMatches = false
        isReady = false
        isLoading = true
        failure = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, navigation === activeNavigation else { return }
        activeNavigation = nil
        isLoading = false
        isReady = navigationResponseMatches && webView.url == page
        if isReady {
            failure = nil
        } else if webView.url == page {
            failure = .pageUnavailable
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation, navigation === activeNavigation else { return }
        handleNavigationFailure()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let navigation, navigation === activeNavigation else { return }
        handleNavigationFailure()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        handleNavigationFailure()
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    private func handleNavigationFailure(_ reason: Failure? = nil) {
        activeNavigation = nil
        navigationResponseMatches = false
        isReady = false
        isLoading = false
        failure = reason ?? failure ?? .navigation
    }
}
