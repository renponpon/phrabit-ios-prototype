import Combine
import Foundation

@MainActor
final class GuestProbeBrowserExchange: ObservableObject {
    enum Phase: Equatable {
        case firstExchange, preparingProof, secondExchange, checkingResult

        var title: String {
            switch self {
            case .firstExchange: return "1/2 · 操作待ち：1回目の確認データ"
            case .preparingProof: return "2/2 · 準備中：端末の確認データを作成しています"
            case .secondExchange: return "2/2 · 操作待ち：2回目の確認データ"
            case .checkingResult: return "2/2 · 最終結果を確認しています"
            }
        }

        var timeoutMessage: String {
            switch self {
            case .firstExchange: return "1回目の結果が貼り付けられる前に、操作時間が切れました。"
            case .preparingProof: return "端末が2回目の確認データを時間内に作成できませんでした。"
            case .secondExchange: return "2回目の結果が貼り付けられる前に、確認データの期限が切れました。"
            case .checkingResult: return "最後の結果を時間内に確認できませんでした。"
            }
        }
    }

    struct Step: Equatable {
        let phase: Phase
        let deadline: Date
    }

    enum Failure: Error, Equatable {
        case timedOut(Phase), serverRejected(Int), invalidChallengeReply, expiredChallenge

        var message: String {
            switch self {
            case .timedOut(let phase): return phase.timeoutMessage
            case .expiredChallenge: return "ブラウザから受け取った確認データの期限が切れています。"
            case .invalidChallengeReply: return "ブラウザから受け取った1回目の結果の形式を確認できませんでした。"
            case .serverRejected(let status):
                switch status {
                case 401, 403: return "検証先で端末確認が拒否されました（\(status)）。"
                case 404, 410: return "検証先にアクセスできません（\(status)）。URL・検証枠・コードを担当者に確認してください。"
                case 429: return "検証先が一時的にリクエストを制限しています（429）。"
                case 500...599: return "検証先でエラーが発生しました（\(status)）。"
                default: return "検証先が確認を受け付けませんでした（\(status)）。"
                }
            }
        }
    }

    enum PasteResult: Equatable {
        case accepted, wrongResult, expired
    }

    struct Outgoing: Encodable {
        let id: String
        let path: String
        let body: String
    }

    private struct Incoming: Decodable {
        let id: String
        let status: Int
        let body: String
    }

    @Published private(set) var pending: Outgoing?
    @Published private(set) var step: Step?
    private var waiting: CheckedContinuation<GuestCheckJSONAPI.Reply, Error>?
    private var proofExpiresAt: Date?
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func send(_ route: GuestCheckJSONAPI.Route, _ body: Data) async throws -> GuestCheckJSONAPI.Reply {
        guard waiting == nil, body.count <= 35 * 1024,
              let json = String(data: body, encoding: .utf8) else { throw GuestDeviceCheckError.unexpectedResponse }
        let current = now()
        let next: Step
        switch route {
        case .challenge:
            guard step == nil else { throw GuestDeviceCheckError.unexpectedResponse }
            next = Step(phase: .firstExchange, deadline: current.addingTimeInterval(110))
        case .confirm:
            guard let step, step.phase == .preparingProof, let proofExpiresAt else {
                throw GuestDeviceCheckError.unexpectedResponse
            }
            guard current < proofExpiresAt else { throw Failure.expiredChallenge }
            guard current < step.deadline else { throw Failure.timedOut(.preparingProof) }
            next = Step(phase: .secondExchange, deadline: min(proofExpiresAt, current.addingTimeInterval(110)))
        case .register:
            throw GuestDeviceCheckError.unexpectedResponse
        }
        let item = Outgoing(id: UUID().uuidString.lowercased(), path: route.rawValue, body: json)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                pending = item
                step = next
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.pending?.id == item.id { self?.cancel() }
            }
        }
    }

    func copyableRequest() -> String? {
        guard let step, now() < step.deadline, let pending, let data = try? JSONEncoder().encode(pending) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func accept(_ value: String) -> PasteResult {
        guard let step, let pending, let waiting else { return .wrongResult }
        let current = now()
        guard current < step.deadline else { return .expired }
        guard value.utf8.count <= 4_096,
              let result = try? JSONDecoder().decode(Incoming.self, from: Data(value.utf8)),
              result.id == pending.id, (200...599).contains(result.status),
              (1...2_048).contains(result.body.utf8.count) else { return .wrongResult }
        self.waiting = nil
        self.pending = nil
        guard result.status == 200 else {
            waiting.resume(throwing: Failure.serverRejected(result.status))
            return .accepted
        }
        let body = Data(result.body.utf8)
        switch step.phase {
        case .firstExchange:
            guard let challenge = try? JSONDecoder().decode(GuestDeviceChallenge.self, from: body),
                  let expiration = challenge.expirationDate, expiration.timeIntervalSince(current) <= 120 else {
                waiting.resume(throwing: Failure.invalidChallengeReply)
                return .accepted
            }
            guard expiration > current else {
                waiting.resume(throwing: Failure.expiredChallenge)
                return .accepted
            }
            proofExpiresAt = expiration
            self.step = Step(phase: .preparingProof, deadline: min(expiration, current.addingTimeInterval(15)))
        case .secondExchange:
            self.step = Step(phase: .checkingResult, deadline: current.addingTimeInterval(5))
        case .preparingProof, .checkingResult:
            waiting.resume(throwing: GuestDeviceCheckError.unexpectedResponse)
            return .accepted
        }
        waiting.resume(returning: .init(status: result.status, body: body))
        return .accepted
    }

    func cancel() {
        let continuation = waiting
        waiting = nil
        pending = nil
        step = nil
        proofExpiresAt = nil
        continuation?.resume(throwing: CancellationError())
    }
}
