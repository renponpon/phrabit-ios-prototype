import Foundation
import CryptoKit

enum VoiceDeliveryIssue: String, Error {
    case network, timeout, interrupted, format, binding, reading, server, quality, bridge

    var message: String {
        switch self {
        case .network: return "応答が届く前に通信が途切れました。"
        case .timeout: return "応答の待ち時間を超えました。"
        case .interrupted: return "結果の受信が途中で止まりました。"
        case .format: return "応答の形式または訳文を確認できませんでした。"
        case .binding: return "今回の依頼と結果が一致しませんでした。"
        case .reading: return "訳文とピンインの対応を確認できませんでした。"
        case .server: return "検証先で処理を完了できませんでした。"
        case .quality: return "訳文または読みが検証先の品質チェックを通りませんでした。"
        case .bridge: return "検証ページからアプリに結果を渡せませんでした。"
        }
    }
}

enum PilotSentence {
    static let text = "この授業は途中からでも参加できますか？"
    static let samples = [text, "お祭りは明日ですか？", "予約は取り消さないでください。"]

    static func match(_ transcript: String, expected: String) -> String? {
        guard samples.contains(expected), transcript.utf8.count <= 256 else { return nil }
        let spaces = CharacterSet(charactersIn: " 　")
        var compact = transcript.components(separatedBy: spaces).joined()
        if let last = compact.last, "。？?.！!".contains(last) { compact.removeLast() }
        return compact == String(expected.dropLast()) ? expected : nil
    }
}

struct PilotTicket: Decodable {
    let status: String
    let requestId: String
    let nonce: String

    var valid: Bool {
        status == "verified" && UUID(uuidString: requestId)?.uuidString.lowercased() == requestId &&
            nonce.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }
}
import SwiftUI
import Translation
import AVFoundation
import Network

@MainActor
protocol TrialVoiceInput {
    var hasPermission: Bool { get }
    var captureSetupStarted: ContinuousClock.Instant? { get }
    func recognizeTranscript() async throws -> TrialTranscript
    func prepare() async throws
    func begin() async throws
    func discard()
}

@available(iOS 27.0, *)
extension TrialSpeech: TrialVoiceInput {}

@MainActor
protocol TrialTranslation {
    func status(_ target: LabTarget) async throws -> LabAvailability
    func warmIfInstalled(_ target: LabTarget) async
    func translate(_ text: String, target: LabTarget) async throws -> String
    func reset()
}

struct TrialTextRequest: Encodable, Sendable {
    let requestId: String
    init(text: String, language: String, requestId: String = UUID().uuidString.lowercased()) {
        self.requestId = requestId
        self.text = text
        self.language = language
    }
    let text: String
    let language: String
}

struct TrialTextResult: Decodable, Sendable {
    let requestId: String
    let text: String
    let reading: String?

    static func verifiedVoice(_ data: Data, requestID: String) throws -> TrialTextResult {
        guard (1...2048).contains(data.count),
              let fields = try? JSONDecoder().decode([String:String].self, from: data),
              fields.count == 3, let text = fields["text"], let identifier = fields["requestId"] else {
            throw VoiceDeliveryIssue.format
        }
        guard identifier == requestID else { throw VoiceDeliveryIssue.binding }
        let punctuation = CharacterSet.punctuationCharacters.union(CharacterSet(charactersIn: " "))
        let characters = text.unicodeScalars.filter { $0.properties.isIdeographic }.count
        guard (1...512).contains(text.utf16.count), characters > 0,
              text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic || punctuation.contains($0) }) else {
            throw VoiceDeliveryIssue.format
        }
        guard let rawReading = fields["reading"] else {
            throw VoiceDeliveryIssue.reading
        }
        var reading = ""
        for scalar in rawReading.precomposedStringWithCanonicalMapping.unicodeScalars {
            reading.unicodeScalars.append(scalar.properties.generalCategory == .spaceSeparator ? " " : scalar)
        }
        let alphabet = "abcdefghijklmnopqrstuvwxyzüāáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ"
        let allowed = punctuation.union(CharacterSet(charactersIn: alphabet + alphabet.uppercased()))
        let syllables = reading.split { !$0.isLetter }
        guard (1...512).contains(reading.utf16.count), reading.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              syllables.count == characters,
              syllables.allSatisfy({ $0.count <= 7 }) else { throw VoiceDeliveryIssue.reading }
        return TrialTextResult(requestId: identifier, text: text, reading: reading)
    }

    func isValid(for language: String) -> Bool {
        guard (1...512).contains(text.utf16.count),
              text.range(of: #"[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) == nil
        else { return false }
        let hasHan = text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        if language == "en" {
            return !hasHan && reading == nil && text.range(of: "[A-Za-z]", options: .regularExpression) != nil
        }
        guard hasHan, language == "zh" || language == "traditional" else { return false }
        guard let reading else { return true }
        return (1...512).contains(reading.utf16.count) &&
            reading.range(of: #"[^a-züāáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ\p{P} ]"#, options: [.regularExpression, .caseInsensitive]) == nil
    }
}

struct TrialTextAccess: Equatable {
    let textConsent: Bool
    let deviceVerified: Bool
    let regionAllowed: Bool
    let ageAllowed: Bool
    let connected: Bool

    var permitted: Bool { textConsent && deviceVerified && regionAllowed && ageAllowed && connected }
}

@MainActor
protocol TrialTextService: AnyObject {
    var access: TrialTextAccess { get }
    func translate(_ request: TrialTextRequest) async throws -> TrialTextResult
}

@MainActor
struct TrialTextGateway {
    static let path = "/api/beta/translate"
    let challenge: (String) async throws -> String
    let sign: (Data) async throws -> Data
    let deliver: (Data, String, String) async throws -> Data

    typealias Exchange = @MainActor (URL, Data, [String:String]) async throws -> Data

    static func pilot(host: String, exchange: @escaping Exchange, sign: @escaping (Data) async throws -> Data) throws -> Self {
        guard host.range(of: #"\Aphrabit-text-pilot-[a-z0-9]{6,16}-[a-z0-9-]+\.vercel\.app\z"#,
                         options: .regularExpression) != nil, host.utf8.count <= 74,
              let origin = URL(string: "https://" + host), origin.host == host else { throw TrialIssue.unavailable }
        return Self(challenge: { requestID in
            struct Reply: Decodable { let requestId: String; let nonce: String }
            let body = try JSONEncoder().encode(["requestId": requestID])
            let result = try await exchange(origin.appending(path: "api/beta/challenge"), body, [:])
            let reply = try JSONDecoder().decode(Reply.self, from: result)
            guard reply.requestId == requestID else { throw TrialIssue.response }
            return reply.nonce
        }, sign: sign, deliver: { body, nonce, proof in
            try await exchange(origin.appending(path: String(path.dropFirst())), body,
                               ["X-Device-Challenge": nonce, "X-Device-Proof": proof])
        })
    }

}

@MainActor
final class TrialVerifiedTextService: TrialTextService {
    private let gateway: TrialTextGateway
    private var prepared: (id: String, nonce: String, deadline: ContinuousClock.Instant, text: String)?
    func prepare(_ ticket: PilotTicket, started: ContinuousClock.Instant,
                 text: String = PilotSentence.text) throws -> TrialTextRequest {
        try checkAccess()
        guard prepared == nil, ticket.valid else { throw TrialIssue.response }
        let deadline = started.advanced(by: .seconds(24))
        guard DailyInput.accepts(text), ContinuousClock.now < deadline else { throw TrialIssue.input }
        prepared = (ticket.requestId, ticket.nonce, deadline, text)
        return TrialTextRequest(text: text, language: "zh", requestId: ticket.requestId)
    }
    private let currentAccess: () -> TrialTextAccess
    var access: TrialTextAccess { currentAccess() }

    init(gateway: TrialTextGateway, currentAccess: @escaping () -> TrialTextAccess) {
        self.gateway = gateway
        self.currentAccess = currentAccess
    }

    private func checkAccess() throws {
        try Task.checkCancellation()
        guard access.permitted else { throw TrialIssue.unavailable }
    }

    func translate(_ request: TrialTextRequest) async throws -> TrialTextResult {
        let data = try await deliver(request)
        return try TrialTextResult.verifiedVoice(data, requestID: request.requestId)
    }

    private func deliver(_ request: TrialTextRequest) async throws -> Data {
        try checkAccess()
        guard DailyInput.accepts(request.text), request.language == "zh" else { throw TrialIssue.input }
        guard ["zh", "traditional", "en"].contains(request.language),
              (1...500).contains(request.text.utf16.count),
              request.text == request.text.trimmingCharacters(in: .whitespacesAndNewlines),
              request.text.range(of: #"[\p{Cc}\p{Cf}]"#, options: .regularExpression) == nil
        else { throw TrialIssue.input }
        let body = try JSONEncoder().encode(request)
        guard body.count <= 2048 else { throw TrialIssue.input }
        guard let ticket = prepared, ticket.id == request.requestId, ticket.text == request.text else {
            throw TrialIssue.unavailable
        }
        prepared = nil
        guard ContinuousClock.now < ticket.deadline else { throw TrialIssue.unavailable }
        let nonce = ticket.nonce
        try checkAccess()
        guard nonce.utf8.count == 64, nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw TrialIssue.response }
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let payload = ["phrabit-owner-text-v1", "POST", TrialTextGateway.path, request.requestId, nonce, digest]
            .joined(separator: "\n")
        let signature = try await gateway.sign(Data(SHA256.hash(data: Data(payload.utf8))))
        try checkAccess()
        guard ContinuousClock.now < ticket.deadline else { throw TrialIssue.unavailable }
        guard (1...1024).contains(signature.count) else { throw TrialIssue.response }
        let data = try await gateway.deliver(body, nonce, signature.base64EncodedString())
        try checkAccess()
        return data
    }
}
