#if PHRABIT_GUEST_OWNER_VOICE
import CryptoKit
import Foundation
import PhrabitCaptureCore

@MainActor
final class GuestOwnerVoiceClient {
    private let origin: URL
    private let ticket: String
    private let store = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)
    private let attestation = AppleGuestAttest()
    private let delegate = GuestOwnerVoiceConnection()
    private var expiresAt: Date?
    private var attempted = false

    private struct Status: Decodable { let mode: String; let expiresAt: String }
    private struct Challenge: Encodable { let purpose = "capture"; let keyHash: String; let requestId: String }
    private struct SignatureReply: Decodable { let status: String; let requestId: String }
    enum SignatureCheckError: Error { case rejected }
    private struct Reply: Decodable {
        let requestId: String
        let mode: String
        let sourceText: String
        let targetText: String
        let reading: String?
        let targetLanguage: String
        let readingType: String?
    }

    init(origin: String, ticket: String) throws {
        guard origin.range(of: #"\Ahttps://phrabit-ios-enrollment-preview-[a-z0-9]{9,16}-renponpons-projects\.vercel\.app\z"#,
                           options: .regularExpression) != nil, let url = URL(string: origin),
              ticket.range(of: #"\Av1\.[1-9][0-9]{9}\.[0-9a-f]{32}\.[0-9a-f]{64}\z"#,
                           options: .regularExpression) != nil else { throw CaptureClientError.invalidConfiguration }
        self.origin = url
        self.ticket = ticket
    }

    var ready: Bool { !attempted && (expiresAt.map { $0 > Date() } ?? false) }

    func checkWithoutAudio() async throws {
        expiresAt = try await checkWindow(expectedMode: "live")
    }

    func verifySignatureWithoutRecording() async throws {
        let expiry = try await checkWindow(expectedMode: "mock")
        let requestId = UUID().uuidString.lowercased()
        let sample = Data("phrabit-owner-voice-no-recording-v1".utf8)
        let proof = try await signatureHeaders(for: sample, language: .chinese, requestId: requestId, expiresAt: expiry)
        let response = try await request("signature", body: nil, mediaType: nil, headers: proof)
        let reply = try JSONDecoder().decode(SignatureReply.self, from: response)
        guard reply.status == "verified", reply.requestId == requestId else { throw CaptureClientError.invalidResponse }
    }

    private func checkWindow(expectedMode: String) async throws -> Date {
        _ = try existingKey()
        let response = try await request("status", body: nil, mediaType: nil)
        let status = try JSONDecoder().decode(Status.self, from: response)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard status.mode == expectedMode, let expiry = formatter.date(from: status.expiresAt),
              expiry > Date(), expiry.timeIntervalSinceNow <= 900 else { throw CaptureClientError.unavailable }
        return expiry
    }

    func submit(audio: Data, durationMilliseconds: Int, language: CaptureLanguage, sessionID: UUID) async throws -> CaptureTranslation {
        guard ready, let expiresAt else { throw CaptureClientError.pilotAlreadyAttempted }
        guard !audio.isEmpty, audio.count <= 512 * 1024, (1...15_000).contains(durationMilliseconds) else {
            throw CaptureClientError.invalidInput
        }
        let identifier = sessionID.uuidString.lowercased()
        attempted = true
        var proof = try await signatureHeaders(for: audio, language: language, requestId: identifier, expiresAt: expiresAt)
        proof["X-Phrabit-Consent"] = "audio-consent-v1"
        let response = try await request("capture", body: audio, mediaType: "audio/mp4", headers: proof)
        let reply = try JSONDecoder().decode(Reply.self, from: response)
        let source = reply.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = reply.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        let reading = reply.reading?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reply.mode == "live", reply.requestId == identifier, reply.targetLanguage == language.rawValue,
              !source.isEmpty, source.utf16.count <= 500, !target.isEmpty, target.utf16.count <= 2000,
              language == .chinese ? (reply.readingType == "pinyin" && (1...2000).contains(reading?.utf16.count ?? 0))
                                  : (reply.readingType == nil && reading == nil) else { throw CaptureClientError.invalidResponse }
        return CaptureTranslation(sourceText: source, targetText: target, reading: reading, language: language)
    }

    private func signatureHeaders(for input: Data, language: CaptureLanguage, requestId: String, expiresAt: Date) async throws -> [String: String] {
        let key = try existingKey()
        let fingerprint = try key.fingerprint()
        let encoded = try JSONEncoder().encode(Challenge(keyHash: fingerprint, requestId: requestId))
        let responseData = try await request("challenge", body: encoded, mediaType: "application/json")
        let challenge = try JSONDecoder().decode(GuestDeviceChallenge.self, from: responseData)
        _ = try challenge.nonceData(at: Date())
        let digest = SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
        let message = ["phrabit-ios-guest-preview-v1", "POST", "/api/ios/guest/capture", "audio-consent-v1",
                       challenge.challengeId, challenge.nonce, fingerprint, requestId, language.rawValue, digest].joined(separator: "\n")
        let assertion = try await attestation.generateAssertion(key.identifier, clientDataHash: Data(SHA256.hash(data: Data(message.utf8))))
        guard !assertion.isEmpty, assertion.count <= 1024, expiresAt > Date() else { throw CaptureClientError.unavailable }
        _ = try challenge.nonceData(at: Date())
        try Task.checkCancellation()
        return ["X-Phrabit-Challenge-Id": challenge.challengeId, "X-Phrabit-Key-Hash": fingerprint,
                "X-Phrabit-Request-Id": requestId, "X-Phrabit-Language": language.rawValue, "X-Phrabit-Assertion": assertion.base64EncodedString()]
    }

    private func existingKey() throws -> GuestAttestKey {
        guard attestation.isSupported, let key = try store.read(), key.phase == .registered else {
            throw CaptureClientError.unavailable
        }
        return key
    }

    private func request(_ path: String, body: Data?, mediaType: String?, headers: [String: String] = [:]) async throws -> Data {
        guard ["status", "challenge", "capture", "signature"].contains(path) else { throw CaptureClientError.invalidConfiguration }
        var request = URLRequest(url: origin.appendingPathComponent("api/ios/guest/" + path),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: path == "capture" ? 90 : 12)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(mediaType, forHTTPHeaderField: "Content-Type")
        request.setValue(ticket, forHTTPHeaderField: "X-Phrabit-Voice-Ticket")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = path == "capture" ? 92 : 15
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw CaptureClientError.invalidResponse }
        if http.statusCode == 429 { throw CaptureClientError.limited }
        if path == "signature" && http.statusCode == 401 { throw SignatureCheckError.rejected }
        if [401, 403, 404, 409, 410, 503].contains(http.statusCode) { throw CaptureClientError.unavailable }
        guard http.statusCode == 200, http.mimeType == "application/json", http.expectedContentLength <= 16_384 else {
            throw CaptureClientError.invalidResponse
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 16_384 else { throw CaptureClientError.invalidResponse }
            data.append(byte)
        }
        return data
    }
}

private final class GuestOwnerVoiceConnection: NSObject, URLSessionTaskDelegate {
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
#endif
