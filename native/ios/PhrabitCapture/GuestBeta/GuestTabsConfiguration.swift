import CryptoKit
import Foundation

struct GuestTabsConfiguration {
    let web: URL
    let api: URL
    let auth: URL
    private let build: String?

    init?(settings: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        func origin(_ key: String, suffix: String) -> URL? {
            guard let raw = settings[key] as? String,
                  let parts = URLComponents(string: raw), parts.scheme == "https",
                  let host = parts.host, host.hasSuffix(suffix),
                  parts.port == nil, parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.percentEncodedPath),
                  let url = parts.url else { return nil }
            return url
        }
        guard let web = origin("PhrabitTabsOrigin", suffix: ".vercel.app"),
              let api = origin("PhrabitGuestAPIOrigin", suffix: ".vercel.app"),
              let auth = origin("PhrabitTabsAuthOrigin", suffix: ".supabase.co") else { return nil }
        #if !PHRABIT_GUEST_OWNER_VOICE
        guard let webHost = web.host, let authHost = auth.host,
              webHost.range(of: #"\Aphrabit-[a-z0-9]{3,24}-beta-web\.vercel\.app\z"#,
                            options: .regularExpression) != nil,
              api.host == webHost.replacingOccurrences(of: "-beta-web.", with: "-beta-voice."),
              authHost.range(of: #"\A[a-z]{20}\.supabase\.co\z"#,
                             options: .regularExpression) != nil else { return nil }
        #endif
        self.web = web
        self.api = api
        self.auth = auth
        build = settings["CFBundleVersion"] as? String
    }

    func betaConsentMarker(for key: GuestAttestKey) throws -> Data {
        guard let build, !build.isEmpty, key.phase == .registered else {
            throw GuestDeviceCheckError.unsupportedKeyState
        }
        let scope = ["phrabit-beta-audio-consent-v1", web.absoluteString, api.absoluteString, build, try key.fingerprint()]
        return Data(SHA256.hash(data: Data(scope.joined(separator: "\n").utf8)))
    }

    func permits(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == web.scheme && url.host == web.host && url.port == nil && url.user == nil && url.password == nil
    }

    func loginURL(_ raw: String) -> URL? {
        guard var parts = URLComponents(string: raw), parts.scheme == auth.scheme,
              parts.host == auth.host, parts.port == nil, parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.percentEncodedPath == "/auth/v1/authorize",
              let items = parts.queryItems, Set(items.map(\.name)).count == items.count else { return nil }
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard Set(query.keys).isSubset(of: ["provider", "redirect_to", "code_challenge", "code_challenge_method", "prompt", "skip_http_redirect"]),
              query["provider"] == "google", query["prompt"] == "select_account",
              query["redirect_to"] == "com.phrabit.app://auth/callback",
              query["code_challenge_method"]?.lowercased() == "s256",
              query["code_challenge"]?.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { return nil }
        parts.queryItems = items.filter { $0.name != "skip_http_redirect" }
        return parts.url
    }

    @MainActor
    func exchange(path: String, headers: [String: String], body: Data) async throws -> GuestCheckJSONAPI.Reply {
        #if PHRABIT_TABS_DEVICE_ONLY
        guard path == "/api/ios/guest/device-check", headers == ["Content-Type": "application/json"],
              body.count <= 2048 else { throw GuestBetaTranslation.Failure.unavailable }
        let capture = false
        #else
        guard ["/api/ios/guest/challenge", "/api/ios/guest/register", "/api/ios/guest/device-check", "/api/ios/guest/capture"].contains(path)
        else { throw GuestBetaTranslation.Failure.unavailable }
        let capture = path == "/api/ios/guest/capture"
        #endif
        try Task.checkCancellation()
        var request = URLRequest(url: api.appendingPathComponent(String(path.dropFirst())),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: capture ? 90 : 12)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = capture ? 92 : 15
        let session = URLSession(configuration: configuration, delegate: GuestTabsConnection(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw GuestBetaTranslation.Failure.invalidReply }
        guard http.mimeType == "application/json", http.expectedContentLength <= 32_768 else {
            throw GuestBetaTranslation.Failure.invalidReply
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 32_768 else { throw GuestBetaTranslation.Failure.invalidReply }
            data.append(byte)
        }
        return GuestCheckJSONAPI.Reply(status: http.statusCode, body: data)
    }
}

private final class GuestTabsConnection: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
