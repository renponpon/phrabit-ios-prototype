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

    private let preparation = VoicePreparation()

    func prepareDevice() {
        if let pending { prepareDevice(for: pending.account) }
    }

    func prepareDevice(for account: String) {
        guard available(), let web, !web.isLoading, let page = web.url,
              GuestTabsConfiguration()?.permits(page) == true,
              ["/", "/add", "/conversation"].contains(page.path), page.query == nil, page.fragment == nil,
              let user = UUID(uuidString: account), user.uuidString.lowercased() == account,
              user.uuid.6 >> 4 == 4, user.uuid.8 >> 6 == 2,
              key.phase == .registered, (try? store.read()) == key,
              let fingerprint = try? key.fingerprint() else { return }
        let scope = VoicePreparation.Scope(account: account, page: page, generation: generation, fingerprint: fingerprint)
        preparation.begin(scope) { [weak self, weak web] in
            guard let self, let web, self.available(), self.web === web, web.url == page,
                  !web.isLoading, self.generation == scope.generation, try self.store.read() == self.key
            else { throw CancellationError() }
            return try await Self.issue(web: web, fingerprint: fingerprint)
        }
    }

    private static func issue(web: WKWebView, fingerprint: String) async throws -> GuestDeviceChallenge {
        let issued = try await OwnerAccess.exchange(web: web, path: "/api/ios/guest/device-check",
            headers: ["Content-Type": "application/json"],
            body: JSONEncoder().encode(["purpose": "device-check", "keyHash": fingerprint]))
        try Task.checkCancellation()
        guard issued.body.count <= 2048 else { throw GuestDeviceCheckError.invalidChallenge }
        let challenge = try JSONDecoder().decode(GuestDeviceChallenge.self, from: issued.body)
        _ = try challenge.nonceData(at: Date())
        return challenge
    }

    func invalidate() { preparation.clear(); pending = nil; generation = UUID() }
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
        let scope = VoicePreparation.Scope(account: grant.account, page: page, generation: token, fingerprint: fingerprint)
        let challenge: GuestDeviceChallenge
        if let prepared = try await preparation.claim(scope) {
            challenge = prepared
        } else {
            challenge = try await Self.issue(web: web, fingerprint: fingerprint)
        }
        try check()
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


@MainActor
final class VoicePreparation {
    struct Scope: Equatable {
        let account: String
        let page: URL
        let generation: UUID
        let fingerprint: String
    }

    private struct Slot {
        let scope: Scope
        let id: UUID
        let result: Task<GuestDeviceChallenge, Error>
    }

    private var slot: Slot?
    private var expiry: Task<Void, Never>?
    private var started = false

    func clear() {
        expiry?.cancel()
        expiry = nil
        slot?.result.cancel()
        slot = nil
    }

    func begin(_ scope: Scope, issue: @escaping @MainActor () async throws -> GuestDeviceChallenge) {
        guard !started else {
            if let slot, slot.scope != scope { clear() }
            return
        }
        started = true
        let id = UUID()
        let result = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                let challenge = try await issue()
                try Task.checkCancellation()
                let now = Date()
                _ = try challenge.nonceData(at: now)
                if let expires = challenge.expirationDate, self?.slot?.id == id {
                    self?.expire(id, after: expires.timeIntervalSince(now))
                }
                return challenge
            } catch {
                if self?.slot?.id == id { self?.slot = nil }
                throw error
            }
        }
        slot = Slot(scope: scope, id: id, result: result)
    }

    private func expire(_ id: UUID, after seconds: TimeInterval) {
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            if self?.slot?.id == id { self?.clear() }
        }
    }

    func claim(_ scope: Scope) async throws -> GuestDeviceChallenge? {
        guard let pending = slot else { return nil }
        guard pending.scope == scope else {
            clear()
            throw GuestDeviceCheckError.invalidChallenge
        }
        slot = nil
        expiry?.cancel()
        expiry = nil
        try Task.checkCancellation()
        let challenge = try await pending.result.value
        try Task.checkCancellation()
        _ = try challenge.nonceData(at: Date())
        return challenge
    }
}
