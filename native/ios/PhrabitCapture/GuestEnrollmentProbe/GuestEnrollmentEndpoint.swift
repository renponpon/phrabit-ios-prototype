import Foundation

struct GuestEnrollmentEndpoint {
    private let origin: URL
    private let ticket: String

    init?(origin: String, ticket: String) {
        guard origin.range(of: #"\Ahttps://phrabit-ios-enrollment-preview-[a-z0-9]{9,16}-renponpons-projects\.vercel\.app\z"#,
                           options: .regularExpression) != nil,
              let url = URL(string: origin),
              ticket.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil else { return nil }
        self.origin = url
        self.ticket = ticket
    }

    @MainActor
    func request(for route: GuestCheckJSONAPI.Route, body: Data) -> URLRequest {
        var request = URLRequest(url: origin.appendingPathComponent(String(route.rawValue.dropFirst())),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(ticket, forHTTPHeaderField: "X-Phrabit-Enrollment-Ticket")
        return request
    }
}

final class GuestEnrollmentTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let serverTrust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(serverTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    @MainActor
    func exchange(_ request: URLRequest) async throws -> GuestCheckJSONAPI.Reply {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              http.mimeType == "application/json", http.expectedContentLength <= 2_048 else {
            throw GuestDeviceCheckError.unexpectedResponse
        }
        var body = Data()
        for try await byte in stream {
            guard body.count < 2_048 else { throw GuestDeviceCheckError.unexpectedResponse }
            body.append(byte)
        }
        return .init(status: http.statusCode, body: body)
    }
}
