import CryptoKit
import Foundation
import PhrabitCaptureCore
import SwiftUI
import WebKit

#if PHRABIT_TABS_DEVICE_ONLY || PHRABIT_GUEST_OWNER_VOICE
#error("Preservation is separate from trial and voice modes")
#endif

@main
struct GuestTabsApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var session = PreservationSession()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Text("Phrabit　学習記録の保全").font(.headline)
                if let web = session.web {
                    PreservationView(web: web)
                } else if session.closed {
                    Text("保全の受付を終了しました。アプリを削除せず、担当者に確認してください。")
                } else {
                    Text("この端末とWebの控えを別々に確認します。録音・翻訳・同期は行いません。音声同意の設定も変えません。")
                    Button("保全の本人確認を始める") { session.open() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .alert("この端末で保全を許可しますか？", isPresented: $session.prompt) {
                Button("中止", role: .cancel) { session.close() }
                Button("今回だけ許可") { session.approve() }
            } message: {
                Text("登録済みの端末であることを証明し、暗号化した控えの復旧確認を行います。認証記録のみ更新されます。")
            }
            .onChange(of: phase) { _, state in
                if state == .background { session.suspend() }
            }
        }
    }
}

private struct PreservationView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

private struct PreservationRoute {
    static let path = "/__phrabit_preserve/v1"
    static let app = "com.phrabit.app"
    let page: URL
    let issuer: String
    let build: String
    let end: Date
    let verifier: Curve25519.Signing.PublicKey
    let script: String
    let scriptHash: String

    init?() {
        guard Bundle.main.bundleIdentifier == Self.app, let info = Bundle.main.infoDictionary,
              let build = info["CFBundleVersion"] as? String,
              build == (info["PhrabitPreservationBuild"] as? String),
              build.range(of: #"\A[1-9][0-9]{0,3}\.[1-9][0-9]?\z"#, options: .regularExpression) != nil,
              !["42.1", "43.9"].contains(build),
              let endText = info["PhrabitPreservationEnd"] as? String,
              let end = ISO8601DateFormatter().date(from: endText), end > Date(),
              let web = info["PhrabitTabsOrigin"] as? String,
              web.range(of: #"\Ahttps://phrabit-[a-z0-9]{3,24}-beta-web\.vercel\.app\z"#, options: .regularExpression) != nil,
              let page = URL(string: web + Self.path),
              let issuer = info["PhrabitTabsAuthOrigin"] as? String,
              issuer.range(of: #"\Ahttps://[a-z]{20}\.supabase\.co\z"#, options: .regularExpression) != nil,
              let encoded = info["PhrabitPreservationPublicKey"] as? String,
              let bytes = Data(base64Encoded: encoded), bytes.count == 32,
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes),
              let resource = Bundle.main.url(forResource: "Preservation", withExtension: "js"),
              let data = try? Data(contentsOf: resource), !data.isEmpty, data.count <= 1048576,
              let script = String(data: data, encoding: .utf8), !script.contains("\r"),
              script.range(of: "</script", options: .caseInsensitive) == nil,
              let digest = info["PhrabitPreservationScriptHash"] as? String,
              Data(SHA256.hash(data: data)).base64EncodedString() == digest else { return nil }
        self.page = page
        self.issuer = issuer
        self.build = build
        self.end = end
        self.verifier = verifier
        self.script = script
        self.scriptHash = digest
    }

    func login(_ challenge: String) -> URL? {
        guard challenge.range(of: #"\A[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil,
              var url = URLComponents(string: issuer + "/auth/v1/authorize") else { return nil }
        url.queryItems = [
            URLQueryItem(name: "provider", value: "google"),
            URLQueryItem(name: "redirect_to", value: Self.app + "://auth/callback"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "s256"),
            URLQueryItem(name: "prompt", value: "select_account")
        ]
        return url.url
    }

    func load(_ web: WKWebView) -> WKNavigation? {
        let policy = "default-src 'none'; script-src 'sha256-\(scriptHash)'; connect-src \(page.absoluteString)/; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        let headers = ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
                       "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff",
                       "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
                       "Content-Security-Policy": policy]
        guard let response = HTTPURLResponse(url: page, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: headers) else { return nil }
        let html = """
        <!doctype html><html lang="ja"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>本人確認</title><body><main>保全の準備中です。</main><script>\(script)</script></body></html>
        """
        return web.loadSimulatedRequest(URLRequest(url: page), response: response, responseData: Data(html.utf8))
    }
}

@MainActor
private final class PreservationSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    private typealias Reply = @MainActor @Sendable (Any?, String?) -> Void
    private enum Stage { case idle, loading, ready, login, authenticated, asking, proving, done, closed }
    @Published private(set) var web: WKWebView?
    @Published private(set) var closed = false
    @Published var prompt = false
    private let store = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)
    private let provider = AppleGuestAttest()
    private let browser = CaptureBrowserLogin()
    private let channel = "phrabitPreserve"
    private var route: PreservationRoute?
    private var navigation: WKNavigation?
    private var stage = Stage.idle
    private var pending: (GuestDeviceChallenge, Date, Reply)?
    private var registration: GuestAttestKey?
    private var expiration: Task<Void, Never>?
    private var timeLimit: Date?

    func open() {
        guard stage == .idle else { return }
        guard UIApplication.shared.applicationState == .active, let target = PreservationRoute(),
              provider.isSupported, let key = try? store.read(), key.phase == .registered,
              (try? key.fingerprint()) != nil else { close(); return }
        stage = .loading
        registration = key
        route = target
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .default()
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        settings.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: channel)
        let view = WKWebView(frame: .zero, configuration: settings)
        view.navigationDelegate = self
        view.uiDelegate = self
        web = view
        navigation = target.load(view)
        guard navigation != nil else { close(); return }
        expire(at: min(target.end, Date().addingTimeInterval(300)))
    }

    private func expire(at limit: Date) {
        let end = min(timeLimit ?? limit, limit)
        timeLimit = end
        expiration?.cancel()
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            self?.close()
        }
    }

    func suspend() {
        if stage != .idle && stage != .login { close() }
    }

    func close() {
        stage = .closed
        closed = true
        expiration?.cancel()
        prompt = false
        let reply = pending?.2
        pending = nil
        reply?(nil, "closed")
        web?.configuration.userContentController.removeScriptMessageHandler(forName: channel, contentWorld: .page)
        web?.stopLoading()
        web = nil
        navigation = nil
        registration = nil
        route = nil
    }

    private var current: Bool {
        guard let route, let limit = timeLimit, let web, let key = registration else { return false }
        return web.url?.absoluteString == route.page.absoluteString && !web.isLoading &&
            Date() < limit && Date() < route.end && web.window?.windowScene?.activationState == .foregroundActive &&
            (try? store.read()) == key
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = stage == .loading && webView === web && action.targetFrame?.isMainFrame == true &&
            action.request.httpMethod == "GET" && action.request.url?.absoluteString == route?.page.absoluteString
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, didFinish finished: WKNavigation!) {
        guard webView === web, stage == .loading, let finished, navigation === finished,
              webView.url?.absoluteString == route?.page.absoluteString else { close(); return }
        stage = .ready
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { close() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { close() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { close() }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard current, let route, message.name == channel, message.webView === web, message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.absoluteString == route.page.absoluteString,
              let values = message.body as? [String: String], values.values.allSatisfy({ $0.utf8.count <= 128 }) else {
            replyHandler(nil, "unavailable")
            return
        }
        if values["action"] == "login", stage == .ready, values.count == 2,
           let pkce = values["challenge"], let url = route.login(pkce) {
            stage = .login
            Task {
                do {
                    let callback = try await browser.open(url)
                    let limit = ProcessInfo.processInfo.systemUptime + 5
                    while stage == .login && web?.window?.windowScene?.activationState != .foregroundActive &&
                            ProcessInfo.processInfo.systemUptime < limit {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    guard stage == .login, current, case .success(let code) = CaptureAuthConfiguration.checkCallback(callback)
                    else { throw CancellationError() }
                    stage = .authenticated
                    replyHandler(code, nil)
                } catch {
                    close()
                    replyHandler(nil, "unavailable")
                }
            }
            return
        }
        guard values["action"] == "confirm", stage == .authenticated, values.count == 5,
              let identifier = values["challengeId"], let nonce = values["nonce"],
              let expires = values["expiresAt"], let encoded = values["signature"],
              let signature = Data(base64Encoded: encoded), signature.count == 64,
              let key = registration, let fingerprint = try? key.fingerprint() else {
            replyHandler(nil, "unavailable")
            return
        }
        let challenge = GuestDeviceChallenge(challengeId: identifier, nonce: nonce, expiresAt: expires)
        let statement = ["phrabit-original-preservation-v1", route.page.absoluteString, PreservationRoute.app,
                         route.build, identifier, nonce, expires, fingerprint].joined(separator: "\n")
        let now = Date()
        guard (try? challenge.nonceData(at: now)) != nil, let end = challenge.expirationDate,
              end.timeIntervalSince(now) <= 90, end <= route.end,
              route.verifier.isValidSignature(signature, for: Data(statement.utf8)) else {
            close()
            replyHandler(nil, "unavailable")
            return
        }
        stage = .asking
        pending = (challenge, end, replyHandler)
        prompt = true
        expire(at: end)
    }

    func approve() {
        guard stage == .asking, let (challenge, end, reply) = pending else { return }
        pending = nil
        stage = .proving
        Task {
            do {
                guard current, Date() < end, let key = registration else { throw CancellationError() }
                let fingerprint = try key.fingerprint()
                let body = ["phrabit-ios-preservation-v1", "POST", PreservationRoute.path + "/confirm",
                            challenge.challengeId, challenge.nonce, fingerprint].joined(separator: "\n")
                let hash = Data(SHA256.hash(data: Data(body.utf8)))
                let proof = try await provider.generateAssertion(key.identifier, clientDataHash: hash)
                guard stage == .proving, current, Date() < end, (1...1024).contains(proof.count)
                else { throw CancellationError() }
                stage = .done
                reply(["challengeId": challenge.challengeId, "keyHash": fingerprint,
                       "proof": proof.base64EncodedString()], nil)
            } catch {
                close()
                reply(nil, "unavailable")
            }
        }
    }
}
