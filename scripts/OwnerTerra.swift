import CryptoKit
import WebKit

@MainActor
final class OwnerTerra: DailyTransport {
    private weak var web: WKWebView?
    private let available: () -> Bool
    private let store = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)
    private let key: GuestAttestKey
    private var generation = UUID()
    private var pending: (id: UUID, account: String, bearer: String, source: String)?

    init(web: WKWebView, key: GuestAttestKey, available: @escaping () -> Bool) {
        self.web = web
        self.key = key
        self.available = available
    }

    func authorize(_ id: UUID, account: String?, bearer: String?, source: String) throws {
        guard available(), pending == nil, let account, let user = UUID(uuidString: account),
              user.uuidString.lowercased() == account, user.uuid.6 >> 4 == 4, user.uuid.8 >> 6 == 2,
              let bearer, bearer.utf8.count <= 8192,
              bearer.range(of: #"\ABearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil,
              DailyInput.accepts(source) else { throw GuestDeviceCheckError.invalidProof }
        pending = (id, account, bearer, source)
    }

    func discard(_ id: UUID) {
        if pending?.id == id { pending = nil }
    }

    func prepareDevice() {}
    func invalidate() { pending = nil; generation = UUID() }
    func close() { invalidate(); web = nil }

    func translate(_ text: String) async throws -> TrialTextResult {
        guard let grant = pending, grant.source == text else { throw GuestDeviceCheckError.invalidProof }
        pending = nil
        let token = generation
        guard let web, let page = web.url, GuestTabsConfiguration()?.permits(page) == true,
              ["/", "/add", "/conversation"].contains(page.path), page.query == nil, page.fragment == nil,
              OriginalInputOptions.build == "43.6" else { throw GuestDeviceCheckError.unsupported }
        @MainActor func check() throws {
            try Task.checkCancellation()
            guard available(), generation == token, self.web === web, web.url == page, !web.isLoading,
                  key.phase == .registered, try store.read() == key else { throw CancellationError() }
        }
        try check()
        let fingerprint = try key.fingerprint()
        let request = TrialTextRequest(text: text, language: "zh", requestId: grant.id.uuidString.lowercased())
        let payload = try JSONEncoder().encode(request)
        let issued = try await OwnerAccess.exchange(web: web, path: "/api/ios/guest/device-check",
            headers: ["Content-Type": "application/json"],
            body: JSONEncoder().encode(["purpose": "device-check", "keyHash": fingerprint]))
        try check()
        guard issued.body.count <= 2048 else { throw GuestDeviceCheckError.invalidChallenge }
        let challenge = try JSONDecoder().decode(GuestDeviceChallenge.self, from: issued.body)
        _ = try challenge.nonceData(at: Date())
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let message = ["phrabit-owner-terra-v1", "POST", "/api/phrase/terra", "terra-v1",
                       challenge.challengeId, challenge.nonce, fingerprint, grant.account, digest].joined(separator: "\n")
        let proof = try await AppleGuestAttest().generateAssertion(key.identifier,
            clientDataHash: Data(SHA256.hash(data: Data(message.utf8))))
        try check()
        _ = try challenge.nonceData(at: Date())
        guard (1...1024).contains(proof.count) else { throw GuestDeviceCheckError.invalidProof }
        let reply = try await web.callAsyncJavaScript(Self.submit, arguments: [
            "host": OwnerAccess.origin, "pageURL": page.absoluteString, "authorization": grant.bearer,
            "payload": String(decoding: payload, as: UTF8.self), "challenge": challenge.challengeId,
            "fingerprint": fingerprint, "assertion": proof.base64EncodedString()
        ], in: nil, contentWorld: .defaultClient)
        try check()
        guard let json = reply as? String else { throw VoiceDeliveryIssue.format }
        return try TrialTextResult.verifiedVoice(Data(json.utf8), requestID: request.requestId)
    }

    private static let submit = """
    if (location.origin !== host || location.href !== pageURL || document.visibilityState !== 'visible' ||
        document.documentElement.dataset.phrabitStudy !== 'original-input') return null;
    const url = host + '/api/phrase/terra';
    const reply = await fetch(url, {
      method:'POST', credentials:'same-origin', mode:'same-origin', redirect:'error', cache:'no-store',
      referrerPolicy:'strict-origin', signal:AbortSignal.timeout(25000), body:payload,
      headers:{'Content-Type':'application/json','Authorization':authorization,
        'X-Phrabit-Terra-Consent':'terra-v1','X-Phrabit-Challenge-Id':challenge,
        'X-Phrabit-Key-Hash':fingerprint,'X-Phrabit-Assertion':assertion}
    });
    if (reply.status !== 200 || reply.url !== url || reply.redirected ||
        reply.headers.get('content-type')?.split(';')[0] !== 'application/json') return null;
    const result = await reply.text();
    return result.length <= 2048 ? result : null;
    """
}
