#if PHRABIT_ACCOUNT_PILOT
import Foundation

@MainActor
protocol GuestInvitationStore: GuestAttestKeyStore {
    func installationClaim() throws -> String
}

@MainActor
final class GuestInvitedDevice {
    typealias Delivery = @MainActor (URL, [String: String], Data) async throws -> GuestCheckJSONAPI.Reply
    private let configuration: GuestTabsConfiguration
    private let provider: GuestAttestProvider
    private let store: GuestInvitationStore
    private let deliver: Delivery
    private var checking = false

    init(configuration: GuestTabsConfiguration, provider: GuestAttestProvider,
         store: GuestInvitationStore, deliver: @escaping Delivery) {
        self.configuration = configuration
        self.provider = provider
        self.store = store
        self.deliver = deliver
    }

    func verify(link: URL?, consent: @escaping () -> Bool) async throws {
        guard !checking else { throw GuestDeviceCheckError.busy }
        checking = true
        defer { checking = false }
        try Task.checkCancellation()
        guard consent() else { throw CancellationError() }
        guard provider.isSupported, let host = configuration.web.host,
              host.range(of: #"\Aphrabit-invite[a-z0-9]{4,18}-beta-web\.vercel\.app\z"#, options: .regularExpression) != nil
        else { throw GuestBetaTranslation.Failure.unavailable }
        let previous = try store.read()
        let opaque = #"\A[0-9a-f]{64}\z"#
        let api = configuration.api
        let headers = ["Content-Type": "application/json"]
        let installation = try store.installationClaim()
        guard installation.range(of: opaque, options: .regularExpression) != nil else {
            throw GuestBetaTranslation.Failure.unavailable
        }
        var deviceHeaders = headers
        deviceHeaders["X-Phrabit-Installation"] = installation
        if previous == nil {
            guard let link, let invitation = link.fragment, invitation != installation,
                  invitation.range(of: opaque, options: .regularExpression) != nil,
                  link.absoluteString == configuration.web.appendingPathComponent("join").absoluteString + "#" + invitation else {
                throw GuestBetaTranslation.Failure.unavailable
            }
            var grant = deviceHeaders
            grant["X-Phrabit-Invitation"] = invitation
            let reply = try await deliver(api.appendingPathComponent("api/ios/guest/admit"), grant,
                                          Data(#"{"consent":"adults-jp-v1"}"#.utf8))
            guard reply.status == 200, reply.body.count <= 256,
                  try JSONDecoder().decode([String: String].self, from: reply.body) == ["status": "admitted"]
            else { throw GuestBetaTranslation.Failure.unavailable }
        } else if link != nil {
            throw GuestDeviceCheckError.unsupportedKeyState
        }
        try Task.checkCancellation()
        guard consent(), try store.read() == previous, try store.installationClaim() == installation else {
            throw CancellationError()
        }
        let client = GuestBetaTranslation(provider: provider, store: store, consent: consent) { [deliver, deviceHeaders] path, fields, body in
            guard fields == headers, ["/api/ios/guest/challenge", "/api/ios/guest/register", "/api/ios/guest/device-check"].contains(path),
                  body.count <= (path == "/api/ios/guest/register" ? 35 * 1024 : 2048) else {
                throw GuestBetaTranslation.Failure.unavailable
            }
            return try await deliver(api.appendingPathComponent(String(path.dropFirst())), deviceHeaders, body)
        }
        _ = try await client.prepareWithoutAudio(allowEnrollment: previous?.phase != .registered)
    }
}
#endif
