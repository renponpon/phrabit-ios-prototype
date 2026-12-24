import SwiftUI
import WebKit

@MainActor
struct OwnerAccess: UIViewRepresentable {
    static let host = "owner-preview.vercel.app.invalid"
    static let origin = "https://" + host
    static let entry = origin + "/api/ios/guest/ready"
    static let storage = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "1993C26A-D4A6-4397-9E87-77E3A0EA8790")!)
    let connected: () -> Void

    func makeCoordinator() -> Delegate { Delegate(connected) }

    func makeUIView(context: Context) -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = Self.storage
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: settings)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: URL(string: Self.entry)!, cachePolicy: .reloadIgnoringLocalCacheData))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
        coordinator.done = nil
        view.stopLoading()
    }

    @MainActor
    final class Delegate: NSObject, WKNavigationDelegate, WKUIDelegate {
        var done: (() -> Void)?
        init(_ ready: @escaping () -> Void) { done = ready }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame == true,
                  let url = action.request.url, url.scheme == "https",
                  url.port == nil, url.user == nil, url.password == nil,
                  let host = url.host else { decisionHandler(.cancel); return }
            let login = host == "vercel.com" || host == "www.vercel.com"
            let callback = host == OwnerAccess.host && url.path.hasPrefix("/.well-known/vercel/")
            decisionHandler(login || callback || url.absoluteString == OwnerAccess.entry ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard response.isForMainFrame, let http = response.response as? HTTPURLResponse,
                  http.url?.absoluteString == OwnerAccess.entry, http.statusCode == 200,
                  http.value(forHTTPHeaderField: "X-Phrabit-Ready") == "43.1", let ready = done else {
                decisionHandler(.allow)
                return
            }
            done = nil
            decisionHandler(.cancel)
            ready()
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }
    }

    static func exchange(web: WKWebView, path: String, headers: [String:String], body: Data) async throws -> GuestCheckJSONAPI.Reply {
        try Task.checkCancellation()
        guard OriginalInputOptions.build == "43.1", !web.isLoading,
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
          headers:{'Content-Type':'application/json','X-Phrabit-Owner-Device':'43.1'}, body:payload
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
