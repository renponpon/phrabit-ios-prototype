import Foundation

struct OwnerLoginPolicy {
    enum Route { case vercel, callback, entry, returnToEntry, blocked }

    let entry: String
    private(set) var checkedReturn = false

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
        if url.absoluteString == entry { return .entry }
        if url.absoluteString.hasPrefix(entry + "?") || url.absoluteString.hasPrefix(entry + "#")
            || url.absoluteString == entry + "/" { return .returnToEntry }
        if parts.percentEncodedPath.hasPrefix("/.well-known/vercel/"),
           parts.percentEncodedPath == parts.path,
           !parts.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
            return .callback
        }
        return .blocked
    }

    func permits(_ request: URLRequest, mainFrame: Bool) -> Route {
        guard mainFrame else { return .blocked }
        let destination = route(request.url)
        if destination == .entry || destination == .returnToEntry {
            guard request.httpMethod == "GET", request.httpBody == nil,
                  request.httpBodyStream == nil else { return .blocked }
        }
        return destination
    }

    mutating func checkReturn() -> Bool {
        guard !checkedReturn else { return false }
        checkedReturn = true
        return true
    }

    func accepts(_ response: HTTPURLResponse, mainFrame: Bool) -> Bool {
        mainFrame && response.url?.absoluteString == entry && response.statusCode == 200 &&
            response.value(forHTTPHeaderField: "X-Phrabit-Ready") == "43.2"
    }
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
        }

        private func checkEntry(_ webView: WKWebView) {
            guard policy.checkReturn() else {
                stop("本人確認の後、接続を確認できませんでした。（V4）")
                return
            }
            current = nil
            report("検証先への接続を確認しています…（V3）")
            openEntry(webView)
        }

        private func stop(_ message: String) {
            guard done != nil else { return }
            done = nil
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
            switch policy.permits(action.request, mainFrame: action.targetFrame?.isMainFrame == true) {
            case .vercel, .callback, .entry:
                decisionHandler(.allow)
            case .returnToEntry:
                current = nil
                decisionHandler(.cancel)
                checkEntry(webView)
            case .blocked:
                stop("安全のため、この画面への移動を止めました。（V5）")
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
            if policy.accepts(http, mainFrame: response.isForMainFrame) {
                done = nil
                decisionHandler(.cancel)
                ready()
                return
            }
            switch policy.route(http.url) {
            case .returnToEntry:
                current = nil
                decisionHandler(.cancel)
                checkEntry(webView)
            case .vercel:
                report("Vercelで本人確認中です。（V1）")
                decisionHandler(.allow)
            case .callback:
                report("本人確認の結果を受け取っています…（V13）")
                decisionHandler(.allow)
            case .entry where http.statusCode == 401 && http.mimeType == "text/html":
                report("Vercelの本人確認が必要です。（V2）")
                decisionHandler(.allow)
            case .entry, .blocked:
                stop(http.statusCode == 404 ? "検証先を開けません。受付時間をご確認ください。（V7）"
                     : "検証先から接続の確認が取れませんでした。（V8）")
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
        guard OriginalInputOptions.build == "43.2", !web.isLoading,
              let page = web.url, GuestTabsConfiguration()?.permits(page) == true,
              ["/api/ios/guest/challenge", "/api/ios/guest/register", "/api/ios/guest/device-check"].contains(path),
              headers == ["Content-Type":"application/json"], body.count <= 40960,
              let payload = String(data: body, encoding: .utf8) else { throw GuestDeviceCheckError.unsupported }
        let result = try await web.callAsyncJavaScript(#"""
        if (location.origin !== host || location.href !== pageURL ||
            document.documentElement.dataset.phrabitStudy !== 'original-input') throw Error('wrong page');
        const response = await fetch(path, {
          method:'POST', credentials:'same-origin', mode:'same-origin', cache:'no-store', redirect:'error',
          referrerPolicy:'no-referrer', signal:AbortSignal.timeout(12000),
          headers:{'Content-Type':'application/json','X-Phrabit-Owner-Device':'43.2'}, body:payload
        });
        if (response.redirected || response.url !== host + path ||
            response.headers.get('content-type')?.split(';')[0] !== 'application/json') throw Error('refused');
        const text = await response.text();
        if (text.length > 32768) throw Error('invalid size');
        return {status:response.status,body:text};
        """#, arguments: ["host":origin, "pageURL":page.absoluteString, "path":path, "payload":payload],
            in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard web.url == page, !web.isLoading, let reply = result as? [String:Any],
              let status = reply["status"] as? Int, let text = reply["body"] as? String,
              text.utf8.count <= 32768 else { throw GuestDeviceCheckError.unsupported }
        return GuestCheckJSONAPI.Reply(status: status, body: Data(text.utf8))
    }
}
#endif
