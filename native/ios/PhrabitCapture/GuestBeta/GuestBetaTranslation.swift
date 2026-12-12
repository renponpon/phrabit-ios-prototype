import CryptoKit
import Foundation

@MainActor
final class GuestBetaTranslation {
    enum Target: String { case chinese = "zh", english = "en" }
    enum Failure: Error, Equatable {
        case invalidRecording, unavailable, daily, tooFrequent, device, provider, invalidReply
    }
    struct Result: Decodable {
        let requestId: String
        let mode: String
        let sourceText: String
        let targetLanguage: String
        let targetText: String
        let reading: String?
        let readingType: String?
        let consumed: Bool
        let remaining: Int
        let resetAt: Date
    }
    private struct Problem: Decodable { let code: String }
    private struct Challenge: Encodable {
        let purpose = "capture"
        let keyHash: String
        let requestId: String
    }

    typealias Exchange = @MainActor (String, [String: String], Data) async throws -> GuestCheckJSONAPI.Reply
    private let provider: GuestAttestProvider
    private let enrollment: GuestDeviceCheckFlow
    private let exchange: Exchange
    private let now: () -> Date
    private let consent: () -> Bool
    private var active = false

    init(provider: GuestAttestProvider, store: GuestAttestKeyStore, now: @escaping () -> Date = Date.init,
         consent: @escaping () -> Bool, exchange: @escaping Exchange) {
        self.provider = provider
        self.exchange = exchange
        self.now = now
        self.consent = consent
        let api = GuestCheckJSONAPI { route, body in
            try Task.checkCancellation()
            guard consent() else { throw CancellationError() }
            return try await exchange(route.rawValue, ["Content-Type": "application/json"], body)
        }
        enrollment = GuestDeviceCheckFlow(provider: provider, keyStore: store, api: api, now: now)
    }

    func submitStoppedRecording(_ audio: Data, milliseconds: Int, target: Target, sessionID: UUID) async throws -> Result {
        guard !active else { throw GuestDeviceCheckError.busy }
        guard (1...(512 * 1024)).contains(audio.count), (1...15_000).contains(milliseconds),
              sessionID.uuid.6 >> 4 == 4, sessionID.uuid.8 >> 6 == 2 else { throw Failure.invalidRecording }
        active = true
        defer { active = false }
        try requireConsent()
        let key = try await enrollment.registeredKeyForTranslation(consent: consent)
        let fingerprint = try key.fingerprint()
        let requestId = sessionID.uuidString.lowercased()
        let request = Challenge(keyHash: fingerprint, requestId: requestId)
        try requireConsent()
        let issued = try await exchange("/api/ios/guest/challenge", ["Content-Type": "application/json"],
                                        JSONEncoder().encode(request))
        let challenge = try decode(GuestDeviceChallenge.self, issued, limit: 2048)
        _ = try challenge.nonceData(at: now())
        try requireConsent()
        let path = "/api/ios/guest/capture"
        let version = "audio-consent-v1"
        let digest = SHA256.hash(data: audio).map { String(format: "%02x", $0) }.joined()
        let message = ["phrabit-ios-guest-preview-v1", "POST", path, version, challenge.challengeId,
                       challenge.nonce, fingerprint, requestId, target.rawValue, digest].joined(separator: "\n")
        let proof = try await provider.generateAssertion(key.identifier, clientDataHash: Data(SHA256.hash(data: Data(message.utf8))))
        guard (1...1024).contains(proof.count) else { throw GuestDeviceCheckError.invalidProof }
        _ = try challenge.nonceData(at: now())
        try requireConsent()
        let reply = try await exchange(path, [
            "Content-Type": "audio/mp4", "X-Phrabit-Consent": version,
            "X-Phrabit-Challenge-Id": challenge.challengeId, "X-Phrabit-Key-Hash": fingerprint,
            "X-Phrabit-Request-Id": requestId, "X-Phrabit-Language": target.rawValue,
            "X-Phrabit-Assertion": proof.base64EncodedString()
        ], audio)
        try requireConsent()
        let result = try decode(Result.self, reply, limit: 32 * 1024)
        guard result.mode == "live", result.requestId == requestId, result.consumed, result.remaining >= 0,
              result.targetLanguage == target.rawValue, valid(result.sourceText, limit: 500),
              valid(result.targetText, limit: 2000) else { throw Failure.invalidReply }
        switch target {
        case .chinese:
            guard result.readingType == "pinyin", valid(result.reading ?? "", limit: 2000) else { throw Failure.invalidReply }
        case .english:
            guard result.reading == nil, result.readingType == nil else { throw Failure.invalidReply }
        }
        return result
    }

    private func valid(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= limit
    }

    private func requireConsent() throws {
        try Task.checkCancellation()
        guard consent() else { throw CancellationError() }
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ reply: GuestCheckJSONAPI.Reply, limit: Int) throws -> Value {
        guard (1...limit).contains(reply.body.count) else { throw Failure.invalidReply }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = parser.date(from: raw) else { throw Failure.invalidReply }
            return date
        }
        guard reply.status == 200 else {
            switch (try? decoder.decode(Problem.self, from: reply.body))?.code {
            case "daily_limited": throw Failure.daily
            case "burst_limited", "challenge_rate_limited", "busy": throw Failure.tooFrequent
            case "unverified": throw Failure.device
            case "provider_failed": throw Failure.provider
            default: throw Failure.unavailable
            }
        }
        guard let value = try? decoder.decode(type, from: reply.body) else { throw Failure.invalidReply }
        return value
    }
}
