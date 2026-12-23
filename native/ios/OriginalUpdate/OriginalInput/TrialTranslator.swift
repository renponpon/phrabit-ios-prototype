import Foundation
import Translation

@MainActor
@available(iOS 27.0, *)
final class TrialTranslator: TrialTranslation {
    private let japanese = Locale.Language(identifier: "ja")
    private var engine: TranslationSession?
    private var currentLanguage: String?
    private var epoch = UUID()

    nonisolated private static func elapsed(from start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    func status(_ target: LabTarget) async throws -> LabAvailability {
        let start = DispatchTime.now().uptimeNanoseconds
        let checker = LanguageAvailability(preferredStrategy: .lowLatency)
        let states = try await LabAvailability.history(recheck: true, elapsedMs: {
            Self.elapsed(from: start)
        }, sleep: { duration in
            try await Task.sleep(for: .milliseconds(duration))
        }, probe: {
            let state = await checker.status(from: self.japanese, to: target.language)
            if state == .installed { return .installed }
            if state == .supported { return .missing }
            return .unsupported
        })
        return states.last ?? .unsupported
    }

    func reset() {
        epoch = UUID()
        engine?.cancel()
        engine = nil
        currentLanguage = nil
    }

    private func start(_ target: LabTarget) {
        engine?.cancel()
        engine = TranslationSession(installedSource: japanese, target: target.language, preferredStrategy: .lowLatency)
        currentLanguage = target.rawValue
    }

    private func ensureInstalled(_ target: LabTarget, ticket: UUID) async throws {
        let state = try await status(target)
        try Task.checkCancellation()
        guard epoch == ticket else { throw CancellationError() }
        guard state != .missing else { throw TrialIssue.missing }
        guard state == .installed else { throw TrialIssue.unavailable }
    }

    func warmIfInstalled(_ target: LabTarget) async {
        guard currentLanguage != target.rawValue || engine == nil else { return }
        let ticket = epoch
        guard let state = try? await status(target), state == .installed,
              epoch == ticket, !Task.isCancelled else { return }
        start(target)
        _ = await engine?.isReady
    }

    func translate(_ text: String, target: LabTarget) async throws -> String {
        let ticket = UUID()
        epoch = ticket
        if engine == nil || currentLanguage != target.rawValue {
            try await ensureInstalled(target, ticket: ticket)
            start(target)
        }
        let attempts = try await LabRecovery().translate(text, attempt: { source, readiness in
            guard self.epoch == ticket, let session = self.engine else { throw CancellationError() }
            let began = DispatchTime.now().uptimeNanoseconds
            let check = try await readiness.check(elapsedMs: {
                Self.elapsed(from: began)
            }, sleep: { delay in
                try await Task.sleep(for: .milliseconds(delay))
            }, probe: { await session.isReady })
            try Task.checkCancellation()
            guard self.epoch == ticket else { throw CancellationError() }
            let available = DispatchTime.now().uptimeNanoseconds
            let readyMs = Self.elapsed(from: began)
            func reply(_ outcome: LabOutcome, value: String? = nil) -> LabReply {
                LabReply(attempt: LabAttempt(outcome: outcome, startMs: 0, readyMs: readyMs,
                                             callMs: Self.elapsed(from: available), readyChecks: check.checks), text: value)
            }
            guard check.ready else { return reply(.notReady) }
            do {
                let response = try await session.translate(source)
                let value = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? reply(.empty) : reply(.ok, value: value)
            } catch {
                return reply(LabOutcome.failure(error))
            }
        }, restart: {
            guard self.epoch == ticket else { throw CancellationError() }
            try await self.ensureInstalled(target, ticket: ticket)
            self.start(target)
        })
        try Task.checkCancellation()
        guard epoch == ticket else { throw CancellationError() }
        if let value = attempts.last?.text { return value }
        reset()
        switch attempts.last?.attempt.outcome {
        case .notInstalled: throw TrialIssue.missing
        case .unsupported: throw TrialIssue.unavailable
        default: throw TrialIssue.response
        }
    }
}
