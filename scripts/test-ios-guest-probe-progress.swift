import Foundation

@main
@MainActor
struct GuestProbeProgressTests {
    private enum TestError: Error { case missingRequest, expectedFailure }

    static func main() async throws {
        try await fullConfirmation()
        try await firstRoundTimeoutAndCancel()
        try await expiredChallenge()
        try await secondRoundTimeout()
        try await rejectedByServer()
        try await registrationIsUnavailable()
        print("6 browser probe checks passed")
    }

    private static func fullConfirmation() async throws {
        let clock = TestClock()
        let exchange = GuestProbeBrowserExchange(now: { clock.now })
        let first = request(.challenge, on: exchange)
        let challenge = try await pending(on: exchange)
        precondition(exchange.step?.phase == .firstExchange)
        precondition(exchange.copyableRequest() != nil)
        precondition(exchange.accept(reply(to: "previous", body: "{}")) == .wrongResult)
        precondition(exchange.pending?.id == challenge.id)

        let expires = clock.now.addingTimeInterval(90)
        let firstReply = reply(to: challenge.id, body: challengeBody(expires: expires))
        precondition(exchange.accept(firstReply) == .accepted)
        _ = try await first.value
        precondition(exchange.step?.phase == .preparingProof)
        precondition(exchange.step?.deadline == clock.now.addingTimeInterval(15))
        precondition(exchange.pending == nil && exchange.copyableRequest() == nil)

        clock.now = clock.now.addingTimeInterval(2)
        let second = request(.confirm, on: exchange)
        let proof = try await pending(on: exchange)
        precondition(exchange.step?.phase == .secondExchange)
        precondition(exchange.step?.deadline == expires && proof.id != challenge.id)
        precondition(exchange.accept(firstReply) == .wrongResult)
        precondition(exchange.accept(reply(to: proof.id, body: #"{"status":"verified"}"#)) == .accepted)
        let result = try await second.value
        precondition(result.status == 200 && exchange.step?.phase == .checkingResult)
        exchange.cancel()
        precondition(exchange.pending == nil && exchange.step == nil)
    }

    private static func firstRoundTimeoutAndCancel() async throws {
        let clock = TestClock()
        let exchange = GuestProbeBrowserExchange(now: { clock.now })
        let first = request(.challenge, on: exchange)
        let challenge = try await pending(on: exchange)
        clock.now = clock.now.addingTimeInterval(111)
        precondition(exchange.copyableRequest() == nil)
        precondition(exchange.accept(reply(to: challenge.id, body: "{}")) == .expired)
        exchange.cancel()
        do {
            _ = try await first.value
            throw TestError.expectedFailure
        } catch is CancellationError {}
        precondition(exchange.step == nil)

        let retry = request(.challenge, on: exchange)
        let newChallenge = try await pending(on: exchange)
        precondition(newChallenge.id != challenge.id)
        precondition(exchange.accept(reply(to: challenge.id, body: "{}")) == .wrongResult)
        exchange.cancel()
        _ = await retry.result
    }

    private static func expiredChallenge() async throws {
        let clock = TestClock()
        let exchange = GuestProbeBrowserExchange(now: { clock.now })
        let first = request(.challenge, on: exchange)
        let challenge = try await pending(on: exchange)
        let expires = clock.now.addingTimeInterval(-1)
        precondition(exchange.accept(reply(to: challenge.id, body: challengeBody(expires: expires))) == .accepted)
        do {
            _ = try await first.value
            throw TestError.expectedFailure
        } catch GuestProbeBrowserExchange.Failure.expiredChallenge {}
        precondition(exchange.pending == nil && exchange.step?.phase == .firstExchange)
        exchange.cancel()

        let retry = request(.challenge, on: exchange)
        let newChallenge = try await pending(on: exchange)
        precondition(exchange.accept(reply(to: newChallenge.id, body: challengeBody(expires: clock.now.addingTimeInterval(90)))) == .accepted)
        _ = try await retry.value
        clock.now = clock.now.addingTimeInterval(16)
        do {
            _ = try await exchange.send(.confirm, Data("{}".utf8))
            throw TestError.expectedFailure
        } catch GuestProbeBrowserExchange.Failure.timedOut(.preparingProof) {}
        precondition(exchange.pending == nil)
        exchange.cancel()
    }

    private static func rejectedByServer() async throws {
        let exchange = GuestProbeBrowserExchange()
        let first = request(.challenge, on: exchange)
        let challenge = try await pending(on: exchange)
        precondition(exchange.accept(reply(to: challenge.id, body: #"{"code":"not_found"}"#, status: 404)) == .accepted)
        do {
            _ = try await first.value
            throw TestError.expectedFailure
        } catch GuestProbeBrowserExchange.Failure.serverRejected(404) {}
        precondition(exchange.pending == nil && exchange.step?.phase == .firstExchange)
        exchange.cancel()
    }

    private static func secondRoundTimeout() async throws {
        let clock = TestClock()
        let exchange = GuestProbeBrowserExchange(now: { clock.now })
        let first = request(.challenge, on: exchange)
        let challenge = try await pending(on: exchange)
        let expires = clock.now.addingTimeInterval(30)
        precondition(exchange.accept(reply(to: challenge.id, body: challengeBody(expires: expires))) == .accepted)
        _ = try await first.value
        let second = request(.confirm, on: exchange)
        let proof = try await pending(on: exchange)
        precondition(exchange.step?.deadline == expires)
        clock.now = expires
        precondition(exchange.copyableRequest() == nil)
        precondition(exchange.accept(reply(to: proof.id, body: #"{"status":"verified"}"#)) == .expired)
        exchange.cancel()
        do {
            _ = try await second.value
            throw TestError.expectedFailure
        } catch is CancellationError {}
        precondition(exchange.step == nil)
    }

    private static func registrationIsUnavailable() async throws {
        let exchange = GuestProbeBrowserExchange()
        do {
            _ = try await exchange.send(.register, Data("{}".utf8))
            throw TestError.expectedFailure
        } catch GuestDeviceCheckError.unexpectedResponse {}
        precondition(exchange.step == nil && exchange.pending == nil)
    }

    private static func request(_ route: GuestCheckJSONAPI.Route, on exchange: GuestProbeBrowserExchange) -> Task<GuestCheckJSONAPI.Reply, Error> {
        Task { try await exchange.send(route, Data("{}".utf8)) }
    }

    private static func pending(on exchange: GuestProbeBrowserExchange) async throws -> GuestProbeBrowserExchange.Outgoing {
        for _ in 0..<100 {
            if let pending = exchange.pending { return pending }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw TestError.missingRequest
    }

    private static func challengeBody(expires: Date) -> String {
        let nonce = String(repeating: "ab", count: 32)
        let timestamp = ISO8601DateFormatter().string(from: expires)
        return """
        {"challengeId":"f2d08d31-21ec-4442-a325-2e69469a3ba2","nonce":"\(nonce)","expiresAt":"\(timestamp)"}
        """
    }

    private static func reply(to id: String, body: String, status: Int = 200) -> String {
        let json = try! JSONSerialization.data(withJSONObject: ["id": id, "status": status, "body": body])
        return String(decoding: json, as: UTF8.self)
    }

    private final class TestClock {
        var now = Date(timeIntervalSince1970: 1_799_999_900)
    }
}
