import Foundation

struct OwnerLoginPolicy {
    enum Route { case vercel, callback, entry, returnToEntry, blocked }

    let entry: String
    enum Decision: Equatable { case showLogin, showChallenge, callback, verify, connected, loop, unavailable, rejected, blocked }
    private(set) var verifying = false

    init(entry: String) {
        self.entry = entry
    }

    func route(_ url: URL?) -> Route {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host, let trusted = URL(string: entry) else { return .blocked }
        let authority = url.absoluteString.dropFirst("https://".count).prefix { !"/?#".contains($0) }
        guard authority == host else { return .blocked }
        if ["vercel.com", "www.vercel.com"].contains(host) { return .vercel }
        guard host == trusted.host else { return .blocked }
        guard parts.queryItems?.allSatisfy({ item in
            let name = item.name.lowercased().replacingOccurrences(of: "_", with: "-")
            return !name.hasPrefix("x-vercel-") && !name.contains("%") && !name.contains(";")
        }) ?? true else { return .blocked }
        if url.absoluteString == entry { return .entry }
        if parts.percentEncodedPath == trusted.path || parts.percentEncodedPath == trusted.path + "/" {
            return .returnToEntry
        }
        if parts.percentEncodedPath.hasPrefix("/.well-known/vercel/"),
           parts.percentEncodedPath == parts.path,
           !parts.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
            return .callback
        }
        return .blocked
    }

    func permits(_ request: URLRequest, mainFrame: Bool, automatic: Bool) -> Route {
        guard mainFrame, request.allHTTPHeaderFields?.keys.contains(where: {
            $0.lowercased().hasPrefix("x-vercel-")
        }) != true else { return .blocked }
        let destination = route(request.url)
        if verifying && destination != .entry { return .blocked }
        if destination == .entry || destination == .returnToEntry {
            guard request.httpMethod == "GET", request.httpBody == nil,
                  request.httpBodyStream == nil, request.value(forHTTPHeaderField: "Authorization") == nil,
                  destination != .returnToEntry || automatic else { return .blocked }
        }
        return destination
    }

    func accepts(_ response: HTTPURLResponse, mainFrame: Bool) -> Bool {
        mainFrame && response.url?.absoluteString == entry && response.statusCode == 200 &&
            response.mimeType == "text/plain" && response.value(forHTTPHeaderField: "X-Phrabit-Ready") == "43.3"
    }

    mutating func decision(for response: HTTPURLResponse, mainFrame: Bool) -> Decision {
        guard mainFrame else { return .blocked }
        if accepts(response, mainFrame: mainFrame) { return .connected }
        let destination = route(response.url)
        guard destination != .blocked else { return .blocked }
        if destination == .entry && response.statusCode == 404 { return .unavailable }
        if verifying { return destination == .entry ? .rejected : .loop }
        switch destination {
        case .returnToEntry:
            guard [200, 404].contains(response.statusCode) else { return .rejected }
            verifying = true
            return .verify
        case .vercel:
            return .showLogin
        case .callback:
            return .callback
        case .entry where response.statusCode == 401 && response.mimeType == "text/html":
            return .showChallenge
        case .entry, .blocked:
            return .rejected
        }
    }
}

enum OwnerDeviceRoute: String {
    case challenge = "/api/ios/guest/challenge"
    case register = "/api/ios/guest/register"
    case confirm = "/api/ios/guest/device-check"

    var code: String {
        switch self {
        case .challenge: return "D1"
        case .register: return "D2"
        case .confirm: return "D3"
        }
    }

    var expectedStatus: Int { self == .register ? 201 : 200 }

    enum Issue: String {
        case page = "01", transport = "02", timeout = "03", authentication = "04"
        case gateway = "05", unavailable = "06", limited = "07", server = "08"
        case rejected = "09", malformed = "10"
    }

    struct Failure: Error {
        let route: OwnerDeviceRoute
        let issue: Issue
        var code: String { route.code + "-" + issue.rawValue }
    }

    func failure(_ issue: Issue) -> Failure { Failure(route: self, issue: issue) }

    func validatedBody(_ reply: [String: Any]) throws -> Data {
        if let problem = reply["problem"] as? String {
            switch problem {
            case "page": throw failure(.page)
            case "timeout": throw failure(.timeout)
            case "transport": throw failure(.transport)
            default: throw failure(.malformed)
            }
        }
        guard let status = reply["status"] as? Int, let json = reply["json"] as? Bool else {
            throw failure(.malformed)
        }
        guard status == expectedStatus else {
            switch status {
            case 401, 403: throw failure(.authentication)
            case 404: throw failure(json ? .unavailable : .gateway)
            case 408, 504: throw failure(.timeout)
            case 429: throw failure(.limited)
            case 500...599: throw failure(.server)
            case 400...499: throw failure(.rejected)
            default: throw failure(.malformed)
            }
        }
        guard json, let text = reply["body"] as? String, (1...2048).contains(text.utf8.count) else {
            throw failure(.malformed)
        }
        return Data(text.utf8)
    }

    static let requestScript = #"""
    if (location.origin !== host || location.href !== pageURL ||
        document.documentElement.dataset.phrabitStudy !== 'original-input') return {problem:'page'};
    try {
      const response = await fetch(path, {
        method:'POST', credentials:'same-origin', mode:'same-origin', cache:'no-store', redirect:'error',
        referrerPolicy:'strict-origin', signal:AbortSignal.timeout(12000),
        headers:{'Content-Type':'application/json','X-Phrabit-Owner-Device':'43.3'}, body:payload
      });
      if (response.redirected || response.url !== host + path) return {problem:'page'};
      const status = response.status;
      const json = response.headers.get('content-type')?.split(';')[0] === 'application/json';
      if (!json || status !== expected) return {status, json};
      const body = await response.text();
      if (body.length > 2048) return {problem:'size'};
      return {status, json, body};
    } catch (error) {
      return {problem:error.name === 'TimeoutError' ? 'timeout' : 'transport'};
    }
    """#
}

#if os(iOS)
import SwiftUI
import WebKit

@MainActor
struct OwnerAccess: View {
    static let host = "owner-preview.vercel.app.invalid"
    static let origin = "https://" + host
    static let entry = origin + "/api/ios/guest/ready"
    static let storage = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "1993C26A-D4A6-4397-9E87-77E3A0EA8790")!)
    let connected: () -> Void
    @State private var status = "本人確認の画面を開いています…（V0）"

    init(connected: @escaping () -> Void) {
        self.connected = connected
    }

    var body: some View {
        VStack {
            LoginPage(connected: connected, report: { status = $0 })
            Text(status)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
        }
    }

    @MainActor
    private struct LoginPage: UIViewRepresentable {
        let connected: () -> Void
        let report: (String) -> Void

        func makeCoordinator() -> Delegate { Delegate(connected, report: report) }

        func makeUIView(context: Context) -> WKWebView {
            let settings = WKWebViewConfiguration()
            settings.websiteDataStore = OwnerAccess.storage
            settings.preferences.javaScriptCanOpenWindowsAutomatically = false
            let view = WKWebView(frame: .zero, configuration: settings)
            view.navigationDelegate = context.coordinator
            view.uiDelegate = context.coordinator
            context.coordinator.openEntry(view)
            return view
        }

        func updateUIView(_ view: WKWebView, context: Context) {}

        static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
            coordinator.done = nil
            view.navigationDelegate = nil
            view.uiDelegate = nil
            view.stopLoading()
        }
    }

    @MainActor
    private final class Delegate: NSObject, WKNavigationDelegate, WKUIDelegate {
        var done: (() -> Void)?
        private let report: (String) -> Void
        private var policy = OwnerLoginPolicy(entry: OwnerAccess.entry)
        private var current: WKNavigation?

        init(_ ready: @escaping () -> Void, report: @escaping (String) -> Void) {
            self.done = ready
            self.report = report
        }

        func openEntry(_ webView: WKWebView) {
            guard done != nil else { return }
            let request = URLRequest(url: URL(string: OwnerAccess.entry)!,
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
            current = webView.load(request)
            if current == nil { stop("本人確認を開始できませんでした。（V10）") }
        }

        private func stop(_ message: String) {
            guard done != nil else { return }
            done = nil
            current = nil
            report(message)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard done != nil, action.targetFrame?.isMainFrame == true else {
                if done != nil && action.targetFrame == nil {
                    report("別のウィンドウを開く操作を止めました。（V12）")
                }
                decisionHandler(.cancel)
                return
            }
            let destination = policy.permits(action.request, mainFrame: true, automatic: action.navigationType == .other)
            switch destination {
            case .vercel, .callback, .entry, .returnToEntry:
                decisionHandler(.allow)
            case .blocked:
                stop(policy.verifying ? "接続確認から別の画面への移動を止めました。（V16）"
                                      : "安全のため、この画面への移動を止めました。（V5）")
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard let ready = done, response.isForMainFrame else { decisionHandler(.cancel); return }
            guard let http = response.response as? HTTPURLResponse else {
                stop("本人確認の応答を読み取れませんでした。（V6）")
                decisionHandler(.cancel)
                return
            }
            switch policy.decision(for: http, mainFrame: response.isForMainFrame) {
            case .connected:
                done = nil
                current = nil
                decisionHandler(.cancel)
                ready()
            case .verify:
                current = nil
                report("検証先への接続を確認しています…（V3）")
                decisionHandler(.cancel)
                DispatchQueue.main.async { [weak self, weak webView] in
                    guard let self, let webView, self.done != nil, self.current == nil else { return }
                    self.openEntry(webView)
                }
            case .showLogin:
                report("Vercelで本人確認中です。（V1）")
                decisionHandler(.allow)
            case .callback:
                report("本人確認の結果を受け取っています…（V13）")
                decisionHandler(.allow)
            case .showChallenge:
                report("Vercelの本人確認が必要です。（V2）")
                decisionHandler(.allow)
            case .loop:
                stop("接続確認で再び本人確認に戻ったため停止しました。（V4）")
                decisionHandler(.cancel)
            case .unavailable:
                stop("検証先を開けません。受付時間をご確認ください。（V7）")
                decisionHandler(.cancel)
            case .rejected, .blocked:
                stop("検証先から接続の確認が取れませんでした。（V8）")
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            current = navigation
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard done != nil, current === navigation else { return }
            switch policy.route(webView.url) {
            case .vercel:
                report("Vercelの画面です。検証先への接続はまだ完了していません。（V14）")
            case .callback:
                report("本人確認から検証先に戻るのを待っています。（V15）")
            default:
                break
            }
        }

        private func failed(_ navigation: WKNavigation?, _ error: Error) {
            guard current === navigation, (error as? URLError)?.code != .cancelled else { return }
            if (error as? URLError)?.code == .timedOut {
                stop("本人確認の読み込みが時間切れになりました。（V9）")
            } else {
                stop("本人確認の画面を読み込めませんでした。（V10）")
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(navigation, error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(navigation, error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            stop("本人確認の画面が終了しました。（V11）")
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }
    }

    static func exchange(web: WKWebView, path: String, headers: [String:String], body: Data) async throws -> GuestCheckJSONAPI.Reply {
        try Task.checkCancellation()
        guard let route = OwnerDeviceRoute(rawValue: path) else { throw GuestDeviceCheckError.unsupported }
        guard OriginalInputOptions.build == "43.3", !web.isLoading,
              let page = web.url, GuestTabsConfiguration()?.permits(page) == true,
              headers == ["Content-Type":"application/json"], body.count <= 40960,
              let payload = String(data: body, encoding: .utf8) else { throw route.failure(.page) }
        let result: Any?
        do {
            result = try await web.callAsyncJavaScript(OwnerDeviceRoute.requestScript,
                arguments: ["host":origin, "pageURL":page.absoluteString, "path":route.rawValue,
                            "payload":payload, "expected":route.expectedStatus],
                in: nil, contentWorld: .defaultClient)
        } catch {
            try Task.checkCancellation()
            throw route.failure(.transport)
        }
        try Task.checkCancellation()
        guard web.url == page, !web.isLoading else { throw route.failure(.page) }
        guard let reply = result as? [String:Any] else { throw route.failure(.malformed) }
        return try GuestCheckJSONAPI.Reply(status: route.expectedStatus, body: route.validatedBody(reply))
    }
}
#endif
