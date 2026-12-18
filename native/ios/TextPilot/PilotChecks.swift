import CryptoKit
import Foundation

@MainActor
private final class MockDevice: GuestAttestProvider, GuestAttestKeyStore {
    var isSupported = true
    var saved: GuestAttestKey?
    var allocations = 0
    var registrations = 0

    func read() throws -> GuestAttestKey? { saved }
    func insert(_ key: GuestAttestKey) throws {
        precondition(saved == nil)
        saved = key
    }
    func replace(_ old: GuestAttestKey, with new: GuestAttestKey) throws {
        precondition(saved == old && old.permitsUpdate(to: new))
        saved = new
    }
    func generateKey() async throws -> String {
        allocations += 1
        return Data(repeating: 8, count: 32).base64EncodedString()
    }
    func attestKey(_ identifier: String, clientDataHash: Data) async throws -> Data {
        precondition(saved?.identifier == identifier && clientDataHash.count == 32)
        registrations += 1
        return Data([1])
    }
    func generateAssertion(_ identifier: String, clientDataHash: Data) async throws -> Data {
        precondition(saved?.identifier == identifier && clientDataHash.count == 32)
        return Data([2])
    }
}

@main
struct PilotChecks {
    @MainActor
    static func main() async throws {
        let host = "phrabit-text-pilot-synthetic-renponpons-projects.vercel.app"
        let page = PilotOrigin.page(host: host)!
        precondition(PilotOrigin.page(host: host + ".example.com") == nil)
        precondition(PilotOrigin.page(host: "phrabit-text-pilot.vercel.app") == nil)
        for input in ["https://vercel.com/sso-api", "https://"+host+"/?return=1"] {
            precondition(PilotOrigin.permits(URL(string: input)!, page: page))
        }
        for input in ["http://"+host, "https://vercel.com.example.com/", "https://user@"+host, "https://"+host+":444"] {
            precondition(!PilotOrigin.permits(URL(string: input)!, page: page))
        }
        let device = MockDevice()
        let nonce = String(repeating: "a", count: 64)
        var confirmations = 0
        let api = GuestCheckJSONAPI { route, data in
            let body = try JSONDecoder().decode([String:String].self, from: data)
            precondition(body["keyHash"] == String(repeating: "08", count: 32))
            switch route {
            case .challenge:
                let reply = ["challengeId":UUID().uuidString.lowercased(), "nonce":nonce,
                             "expiresAt":ISO8601DateFormatter().string(from: Date().addingTimeInterval(30))]
                return .init(status: 200, body: try JSONEncoder().encode(reply))
            case .register:
                precondition(body["proof"] == "AQ==")
                return .init(status: 201, body: Data(#"{"status":"registered"}"#.utf8))
            case .confirm:
                confirmations += 1
                precondition(body["proof"] == "Ag==")
                return .init(status: 200, body: Data(#"{"status":"verified"}"#.utf8))
            }
        }
        let empty = GuestDeviceCheckFlow(provider: device, keyStore: device, api: api)
        do {
            try await empty.confirm(registeredOnly: true)
            preconditionFailure("Missing key must not be accepted")
        } catch GuestDeviceCheckError.unsupportedKeyState {}
        precondition(device.allocations == 0 && device.registrations == 0)
        for index in 0..<2 {
            let flow = GuestDeviceCheckFlow(provider: device, keyStore: device, api: api)
            if index == 0 {
                _ = try await flow.prepare()
                _ = try await flow.registeredKeyForTranslation { true }
                try await flow.confirm()
            } else {
                try await flow.confirm(registeredOnly: true)
            }
        }
        precondition(device.allocations == 1 && device.registrations == 1 && confirmations == 2)
        var allowed = true
        var attempts = 0
        let gateway = try TrialTextGateway.pilot(host: host, exchange: { url, data, headers in
            attempts += 1
            precondition(url.host == host)
            let body = try JSONDecoder().decode([String:String].self, from: data)
            let request = body["requestId"]!
            if url.path == "/api/beta/challenge" {
                return try JSONEncoder().encode(["requestId":request,"nonce":nonce])
            }
            precondition(url.path == "/api/beta/translate" && body["text"] == PilotSentence.text)
            precondition(headers["X-Device-Challenge"] == nonce && headers["X-Device-Proof"] == "Ag==")
            return try JSONEncoder().encode(["requestId":request,"text":"这节课可以中途参加吗？","reading":"Zhè jié kè kě yǐ zhōng tú cān jiā ma?"])
        }, sign: { digest in
            try await device.generateAssertion(device.saved!.identifier, clientDataHash: digest)
        })
        let service = TrialVerifiedTextService(gateway: gateway) {
            TrialTextAccess(textConsent: allowed, deviceVerified: true, regionAllowed: true, ageAllowed: true, connected: true)
        }
        let original = TrialTextRequest(text: PilotSentence.text, language: "zh")
        let blocked = try? await service.translate(TrialTextRequest(text: "別の文", language: "zh"))
        precondition(blocked == nil && attempts == 0)
        let unprepared = try? await service.translate(original)
        precondition(unprepared == nil && attempts == 0)
        let ticket = PilotTicket(status: "verified", requestId: original.requestId, nonce: nonce)
        let request = try service.prepare(ticket, started: .now)
        precondition(attempts == 0)
        let other = try? await service.translate(TrialTextRequest(text: PilotSentence.text, language: "zh"))
        precondition(other == nil && attempts == 0)
        let result = try await service.translate(request)
        precondition(result.text == "这节课可以中途参加吗？" && result.reading == "Zhè jié kè kě yǐ zhōng tú cān jiā ma?")
        let replay = try? await service.translate(request)
        precondition(replay == nil && attempts == 1)
        let old = PilotTicket(status: "verified", requestId: UUID().uuidString.lowercased(), nonce: String(repeating: "b", count: 64))
        let refreshed = try service.prepare(old, started: ContinuousClock.now.advanced(by: .seconds(-31)))
        _ = try await service.translate(refreshed)
        precondition(attempts == 3)
        allowed = false
        let denied = try? await service.translate(request)
        precondition(denied == nil && attempts == 3)
        print("Protected pilot checks passed")
    }
}
