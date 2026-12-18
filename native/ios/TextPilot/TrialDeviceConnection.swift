#if os(iOS) && PHRABIT_TEXT_PILOT
import Foundation

@MainActor
final class TrialDeviceConnection {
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
        let api = GuestCheckJSONAPI { route, body in
            try Task.checkCancellation()
            guard Self.eligible(eligibility()), body.count <= 34000 else { throw TrialIssue.unavailable }
            let status = route == .register ? 201 : 200
            let reply = try await browser.send(route.rawValue, body: body, headers: [:], expected: status)
            return .init(status: status, body: reply)
        }
        flow = GuestDeviceCheckFlow(provider: provider, keyStore: store, api: api)
    }

    private static func eligible(_ value: TrialTextAccess) -> Bool {
        value.textConsent && value.ageAllowed && value.regionAllowed && value.connected
    }

    func prepareFingerprint() async throws -> String {
        guard !busy, Self.eligible(eligibility()) else { throw TrialIssue.unavailable }
        return try await flow.prepare()
    }

    func invalidate() {
        revision = UUID()
        confirmed = nil
        expires = nil
    }

    func confirmPreparedDevice() async throws {
        guard !busy, Self.eligible(eligibility()), let key = try store.read() else { throw TrialIssue.unavailable }
        busy = true
        defer { busy = false }
        invalidate()
        let ticket = revision
        if key.phase == .allocated {
            _ = try await flow.registeredKeyForTranslation {
                self.revision == ticket && Self.eligible(self.eligibility())
            }
        }
        guard revision == ticket, Self.eligible(eligibility()) else { throw TrialIssue.unavailable }
        try await flow.confirm()
        try Task.checkCancellation()
        guard revision == ticket, Self.eligible(eligibility()), let saved = try store.read(),
              saved.phase == .registered, saved.identifier == key.identifier else { throw TrialIssue.unavailable }
        confirmed = saved
        expires = ContinuousClock.now.advanced(by: .seconds(300))
    }

    private var access: TrialTextAccess {
        let value = eligibility()
        let verified = confirmed != nil && (expires.map { $0 > ContinuousClock.now } ?? false)
        return TrialTextAccess(textConsent: value.textConsent, deviceVerified: verified,
                               regionAllowed: value.regionAllowed, ageAllowed: value.ageAllowed,
                               connected: value.connected)
    }

    func service() throws -> TrialVerifiedTextService {
        guard let host = browser.page?.host else { throw TrialIssue.unavailable }
        let gateway = try TrialTextGateway.pilot(host: host, exchange: { [self] url, body, headers in
            guard url.host == host, access.permitted else { throw TrialIssue.unavailable }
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
