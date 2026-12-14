import CryptoKit
import Foundation

@MainActor
final class GuestBetaTranslation {
    enum Target: String { case chinese = "zh", english = "en" }
    enum Failure: Error, Equatable {
        case invalidRecording, unavailable, daily(Date?), tooFrequent(Date?), device, provider, invalidReply
        case budget, duplicate, timeout

        var message: String {
            switch self {
            case .daily(let reset): return "音声翻訳の利用上限に達しました。" + nextTime(reset)
            case .tooFrequent(let retry):
                return retry == nil ? "少し待ってからお試しください。" : "利用が集中しています。" + nextTime(retry)
            case .budget: return "現在、音声翻訳を休止しています。保存とドリルは引き続き使えます。"
            case .duplicate: return "この音声はすでに受け付けました。再送はしていません。"
            case .device: return "端末を確認できませんでした。アプリを削除せず、更新がないかご確認ください。"
            case .invalidRecording: return "録音を確認できませんでした。短く区切って話してください。"
            case .timeout: return "翻訳に時間がかかっています。自動で再送はしません。"
            case .provider, .invalidReply: return "翻訳結果を取得できませんでした。自動で再送はしません。"
            case .unavailable: return "現在、音声翻訳を利用できません。しばらくしてからお試しください。"
            }
        }

        private func nextTime(_ date: Date?) -> String {
            guard let date else { return "" }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ja_JP")
            formatter.timeZone = .autoupdatingCurrent
            formatter.dateFormat = "M/d HH:mm"
            return formatter.string(from: date) + "以降にお試しください。"
        }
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
    private struct Problem: Decodable {
        let code: String
        let resetAt: Date?
        let retryAt: Date?
    }
    private struct Challenge: Encodable {
        let purpose = "capture"
        let keyHash: String
        let requestId: String
    }

    typealias Exchange = @MainActor (String, [String: String], Data) async throws -> GuestCheckJSONAPI.Reply
    private let provider: GuestAttestProvider
    private let store: GuestAttestKeyStore
    private let enrollment: GuestDeviceCheckFlow
    private let confirmation: GuestDeviceCheckFlow
    private let exchange: Exchange
    private let now: () -> Date
    private let consent: () -> Bool
    private var active = false

    init(provider: GuestAttestProvider, store: GuestAttestKeyStore, now: @escaping () -> Date = Date.init,
         consent: @escaping () -> Bool, exchange: @escaping Exchange) {
        self.provider = provider
        self.store = store
        self.exchange = exchange
        self.now = now
        self.consent = consent
        let api = GuestCheckJSONAPI { route, body in
            try Task.checkCancellation()
            guard consent() else { throw CancellationError() }
            return try await exchange(route.rawValue, ["Content-Type": "application/json"], body)
        }
        enrollment = GuestDeviceCheckFlow(provider: provider, keyStore: store, api: api, now: now)
        let check = GuestCheckJSONAPI { route, body in
            try Task.checkCancellation()
            guard consent() else { throw CancellationError() }
            guard route != .register else { throw Failure.device }
            return try await exchange("/api/ios/guest/device-check", ["Content-Type": "application/json"], body)
        }
        confirmation = GuestDeviceCheckFlow(provider: provider, keyStore: store, api: check, now: now)
    }

    func verifyExistingKey() async throws {
        guard !active else { throw GuestDeviceCheckError.busy }
        active = true
        defer { active = false }
        try requireConsent()
        try await confirmation.confirm(registeredOnly: true)
        try requireConsent()
    }

    func prepareWithoutAudio(allowEnrollment: Bool = false) async throws -> GuestAttestKey {
        if !allowEnrollment {
            try requireConsent()
            let key = try registeredKey()
            try await verifyExistingKey()
            guard try store.read() == key else { throw GuestDeviceCheckError.unsupportedKeyState }
            return key
        }
        guard !active else { throw GuestDeviceCheckError.busy }
        active = true
        defer { active = false }
        try requireConsent()
        do {
            _ = try await enrollment.registeredKeyForTranslation(consent: consent)
        } catch GuestDeviceCheckError.confirmationRequired {}
        try requireConsent()
        try await confirmation.confirm()
        try requireConsent()
        return try registeredKey()
    }

    private func registeredKey() throws -> GuestAttestKey {
        guard provider.isSupported, let key = try store.read(), key.phase == .registered else {
            throw GuestDeviceCheckError.unsupportedKeyState
        }
        return key
    }

    #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
    func explanationProof(accountId: String, body: String) async throws -> [String: String] {
        guard !active else { throw GuestDeviceCheckError.busy }
        active = true
        defer { active = false }
        try requireConsent()
        guard let account = UUID(uuidString: accountId), account.uuidString.lowercased() == accountId,
              account.uuid.6 >> 4 == 4, account.uuid.8 >> 6 == 2, (1...24576).contains(body.utf8.count),
              let fields = try? JSONDecoder().decode([String: String].self, from: Data(body.utf8)),
              fields.count == 5, let phrase = fields["phraseId"], (1...100).contains(phrase.utf16.count),
              let direction = fields["direction"], ["ja-to-zh", "ja-to-en"].contains(direction),
              let source = fields["sourceText"], (1...500).contains(source.utf16.count),
              let target = fields["targetText"], (1...2000).contains(target.utf16.count),
              let reading = fields["pinyin"], reading.utf16.count <= 2000 else { throw Failure.invalidReply }
        let key = try registeredKey()
        let fingerprint = try key.fingerprint()
        let request = ["purpose": "device-check", "keyHash": fingerprint]
        let issued = try await exchange("/api/ios/guest/device-check", ["Content-Type": "application/json"],
                                        JSONEncoder().encode(request))
        let challenge = try decode(GuestDeviceChallenge.self, issued, limit: 2048)
        _ = try challenge.nonceData(at: now())
        try requireConsent()
        let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        let message = ["phrabit-ios-guest-explanation-v1", "POST", "/api/phrase/explain", "gemini-v1",
                       challenge.challengeId, challenge.nonce, fingerprint, accountId, digest].joined(separator: "\n")
        let assertion = try await provider.generateAssertion(key.identifier, clientDataHash: Data(SHA256.hash(data: Data(message.utf8))))
        try requireConsent()
        _ = try challenge.nonceData(at: now())
        guard (1...1024).contains(assertion.count), try store.read() == key else { throw GuestDeviceCheckError.invalidProof }
        return ["challengeId": challenge.challengeId, "keyHash": fingerprint, "assertion": assertion.base64EncodedString()]
    }
    #endif

    func submitStoppedRecording(_ audio: Data, milliseconds: Int, target: Target, sessionID: UUID) async throws -> Result {
        guard !active else { throw GuestDeviceCheckError.busy }
        guard (1...(512 * 1024)).contains(audio.count), (1..<14_800).contains(milliseconds),
              sessionID.uuid.6 >> 4 == 4, sessionID.uuid.8 >> 6 == 2 else { throw Failure.invalidRecording }
        active = true
        defer { active = false }
        try requireConsent()
        let key = try registeredKey()
        let fingerprint = try key.fingerprint()
        let requestId = sessionID.uuidString.lowercased()
        let request = Challenge(keyHash: fingerprint, requestId: requestId)
        try requireConsent()
        let issued = try await exchange("/api/ios/guest/challenge", ["Content-Type": "application/json"],
                                        JSONEncoder().encode(request))
        let challenge = try decode(GuestDeviceChallenge.self, issued, limit: 2048)
        _ = try challenge.nonceData(at: now())
        try requireConsent()
        guard try store.read() == key else { throw GuestDeviceCheckError.unsupportedKeyState }
        let path = "/api/ios/guest/capture"
        let version = "audio-consent-v1"
        let digest = SHA256.hash(data: audio).map { String(format: "%02x", $0) }.joined()
        let message = ["phrabit-ios-guest-preview-v1", "POST", path, version, challenge.challengeId,
                       challenge.nonce, fingerprint, requestId, target.rawValue, digest].joined(separator: "\n")
        let proof = try await provider.generateAssertion(key.identifier, clientDataHash: Data(SHA256.hash(data: Data(message.utf8))))
        guard (1...1024).contains(proof.count) else { throw GuestDeviceCheckError.invalidProof }
        _ = try challenge.nonceData(at: now())
        try requireConsent()
        guard try store.read() == key else { throw GuestDeviceCheckError.unsupportedKeyState }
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
            let problem = try? decoder.decode(Problem.self, from: reply.body)
            switch problem?.code {
            case "daily_limited": throw Failure.daily(problem?.resetAt)
            case "burst_limited", "challenge_rate_limited", "busy": throw Failure.tooFrequent(problem?.retryAt)
            case "budget_limited": throw Failure.budget
            case "duplicate": throw Failure.duplicate
            case "timeout": throw Failure.timeout
            case "unverified": throw Failure.device
            case "provider_failed": throw Failure.provider
            default: throw Failure.unavailable
            }
        }
        guard let value = try? decoder.decode(type, from: reply.body) else { throw Failure.invalidReply }
        return value
    }
}
