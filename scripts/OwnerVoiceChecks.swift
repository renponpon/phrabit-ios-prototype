import Foundation

enum GuestDeviceCheckError: Error { case invalidChallenge }

@main
@MainActor
struct OwnerVoiceChecks {
    typealias Scope = VoicePreparation.Scope

    static func sample(validFor seconds: TimeInterval = 60) -> GuestDeviceChallenge {
        GuestDeviceChallenge(challengeId: UUID().uuidString.lowercased(), nonce: String(repeating: "a", count: 64),
                             expiresAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(seconds)))
    }

    static func main() async throws {
        let page = URL(fileURLWithPath: "/add")
        let scope = Scope(account: "owner", page: page, generation: UUID(), fingerprint: "first")
        let active = VoicePreparation()
        let untouched = try await active.claim(scope)
        precondition(untouched == nil)
        let expected = sample()
        active.begin(scope) {
            await Task.yield()
            return expected
        }
        active.begin(scope) { fatalError("second issue on repeated recording") }
        let first = try await active.claim(scope)
        precondition(first?.challengeId == expected.challengeId)
        active.begin(scope) { fatalError("second speculative issue after consumption") }
        let next = try await active.claim(scope)
        precondition(next == nil)

        for other in [
            Scope(account: "other", page: page, generation: scope.generation, fingerprint: scope.fingerprint),
            Scope(account: scope.account, page: page.appendingPathComponent("other"), generation: scope.generation, fingerprint: scope.fingerprint),
            Scope(account: scope.account, page: page, generation: UUID(), fingerprint: scope.fingerprint),
            Scope(account: scope.account, page: page, generation: scope.generation, fingerprint: "other")
        ] {
            let changed = VoicePreparation()
            changed.begin(scope) { sample() }
            do {
                _ = try await changed.claim(other)
                fatalError("cross-context use")
            } catch GuestDeviceCheckError.invalidChallenge {}
            let original = try await changed.claim(scope)
            precondition(original == nil)
        }

        let interrupted = VoicePreparation()
        interrupted.begin(scope) { sample() }
        interrupted.clear()
        let discarded = try await interrupted.claim(scope)
        precondition(discarded == nil)
        for duration: TimeInterval in [-1, 200] {
            let invalid = VoicePreparation()
            invalid.begin(scope) { sample(validFor: duration) }
            do {
                _ = try await invalid.claim(scope)
                fatalError("invalid lifetime")
            } catch GuestDeviceCheckError.invalidChallenge {}
            invalid.begin(scope) { fatalError("retry after failed preparation") }
            let retry = try await invalid.claim(scope)
            precondition(retry == nil)
        }
        print("PASS: recording preparation only, single claim, lifetime and scope checks")
    }
}
