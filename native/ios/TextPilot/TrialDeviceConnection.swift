#if os(iOS) && PHRABIT_TEXT_PILOT
import Foundation

@MainActor
final class TrialDeviceConnection {
    private final class Confirmation {
        var ticket: PilotTicket?
        #if PHRABIT_VOICE_PILOT
        var unusedNonce: String?
        #endif
    }

    private let confirmation = Confirmation()
    private let store = KeychainGuestAttestKeyStore(scope: .textPilot)
    private let provider = AppleGuestAttest()
    private let browser: PilotBrowser
    private let eligibility: () -> TrialTextAccess
    private let flow: GuestDeviceCheckFlow
    private var confirmed: GuestAttestKey?
    private var expires: ContinuousClock.Instant?
    private var revision = UUID()
    private var busy = false

    init(browser: PilotBrowser, eligibility: @escaping () -> TrialTextAccess) {
        self.browser = browser
        self.eligibility = eligibility
        let ticketStore = confirmation
        let api = GuestCheckJSONAPI { route, body in
            try Task.checkCancellation()
            guard route != .register, Self.eligible(eligibility()), body.count <= 2048 else { throw TrialIssue.unavailable }
            let status = 200
            var headers: [String:String] = [:]
            #if PHRABIT_VOICE_PILOT
            if route == .challenge, let previous = ticketStore.unusedNonce {
                headers["X-Device-Challenge"] = previous
            }
            #endif
            let reply = try await browser.send(route.rawValue, body: body, headers: headers, expected: status)
            if route == .confirm {
                let ticket = try JSONDecoder().decode(PilotTicket.self, from: reply)
                guard ticket.valid else { throw TrialIssue.response }
                ticketStore.ticket = ticket
                #if PHRABIT_VOICE_PILOT
                ticketStore.unusedNonce = ticket.nonce
                #endif
            }
            return .init(status: status, body: reply)
        }
        flow = GuestDeviceCheckFlow(provider: provider, keyStore: store, api: api)
    }

    private static func eligible(_ value: TrialTextAccess) -> Bool {
        value.textConsent && value.ageAllowed && value.regionAllowed && value.connected
    }

    func invalidate() {
        revision = UUID()
        confirmation.ticket = nil
        confirmed = nil
        expires = nil
    }

    func confirmPreparedDevice() async throws -> PilotTicket {
        guard !busy, Self.eligible(eligibility()) else { throw TrialIssue.unavailable }
        guard let key = try store.read(), key.phase == .registered else {
            throw GuestDeviceCheckError.unsupportedKeyState
        }
        busy = true
        defer { busy = false }
        invalidate()
        let ticket = revision
        try await flow.confirm(registeredOnly: true)
        try Task.checkCancellation()
        guard revision == ticket, Self.eligible(eligibility()), let saved = try store.read(),
              saved.phase == .registered, saved.identifier == key.identifier else { throw TrialIssue.unavailable }
        guard let challenge = confirmation.ticket else { throw TrialIssue.response }
        confirmed = saved
        expires = ContinuousClock.now.advanced(by: .seconds(300))
        return challenge
    }

    private var access: TrialTextAccess {
        let value = eligibility()
        let verified = confirmed != nil && (expires.map { $0 > ContinuousClock.now } ?? false)
        return TrialTextAccess(textConsent: value.textConsent, deviceVerified: verified,
                               regionAllowed: value.regionAllowed, ageAllowed: value.ageAllowed,
                               connected: value.connected)
    }

    func service() throws -> TrialVerifiedTextService {
        guard let host = browser.page?.host, let challenge = confirmation.ticket else { throw TrialIssue.unavailable }
        let gateway = try TrialTextGateway.pilot(host: host, exchange: { [self] url, body, headers in
            guard url.host == host, access.permitted else { throw TrialIssue.unavailable }
            if url.path == "/api/beta/challenge" {
                let fields = try JSONDecoder().decode([String:String].self, from: body)
                guard fields["requestId"] == challenge.requestId else { throw TrialIssue.response }
                return try await browser.send(url.path, body: body, headers: ["X-Device-Challenge":challenge.nonce], expected: 200)
            }
            return try await browser.send(url.path, body: body, headers: headers, expected: 200)
        }) { [self] digest in
            try Task.checkCancellation()
            guard digest.count == 32, access.permitted, let key = confirmed,
                  try store.read() == key, provider.isSupported else { throw TrialIssue.unavailable }
            let ticket = revision
            let proof = try await provider.generateAssertion(key.identifier, clientDataHash: digest)
            try Task.checkCancellation()
            guard ticket == revision, access.permitted else { throw TrialIssue.unavailable }
            return proof
        }
        return TrialVerifiedTextService(gateway: gateway, currentAccess: { self.access })
    }
}
#endif
