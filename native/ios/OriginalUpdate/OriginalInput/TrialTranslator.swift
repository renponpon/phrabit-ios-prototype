import Foundation
import Translation

@MainActor
@available(iOS 27.0, *)
final class TrialTranslator: TrialTranslation {
    private let japanese = Locale.Language(identifier: "ja")
    private var engine: TranslationSession?
    private var currentTarget: LabTarget?
    private var isReverse = false
    private var epoch = UUID()

    private func status(from source: Locale.Language, to target: Locale.Language, ticket: UUID) async throws -> LabAvailability {
        let checker = LanguageAvailability(preferredStrategy: .lowLatency)
        let start = ContinuousClock.now
        return try await LabAvailability.resolve(wait: { checkpoint in
            try await Task.sleep(until: start.advanced(by: .milliseconds(checkpoint)), clock: .continuous)
        }, probe: {
            guard self.epoch == ticket else { throw CancellationError() }
            let state = await checker.status(from: source, to: target)
            guard self.epoch == ticket else { throw CancellationError() }
            if state == .installed { return .installed }
            if state == .supported { return .missing }
            return .unsupported
        })
    }

    func status(_ target: LabTarget) async throws -> LabAvailability {
        try await status(from: japanese, to: target.language, ticket: epoch)
    }

    func reset() {
        epoch = UUID()
        engine?.cancel()
        engine = nil
        currentTarget = nil
    }

    private func prepare(_ target: LabTarget, reverse: Bool, ticket: UUID) async throws -> TranslationSession {
        if let engine, currentTarget == target, isReverse == reverse { return engine }
        let source = reverse ? target.language : japanese
        let destination = reverse ? japanese : target.language
        let state = try await status(from: source, to: destination, ticket: ticket)
        try Task.checkCancellation()
        guard epoch == ticket else { throw CancellationError() }
        try state.requireInstalled()
        engine?.cancel()
        let session = TranslationSession(installedSource: source, target: destination, preferredStrategy: .lowLatency)
        engine = session
        currentTarget = target
        isReverse = reverse
        return session
    }

    func warmIfInstalled(_ target: LabTarget) async {
        guard let session = try? await prepare(target, reverse: false, ticket: epoch) else { return }
        _ = await session.isReady
    }

    func translate(_ text: String, target: LabTarget) async throws -> String {
        try await translate(text, target: target, reverse: false, validate: {})
    }

    func translate(_ text: String, target: LabTarget, reverse: Bool, validate: @MainActor () throws -> Void) async throws -> String {
        let ticket = UUID()
        epoch = ticket
        do {
            try validate()
            let session = try await prepare(target, reverse: reverse, ticket: ticket)
            let start = ContinuousClock.now
            return try await LabReadiness.translateOnce(wait: { checkpoint in
                try await Task.sleep(until: start.advanced(by: .milliseconds(checkpoint)), clock: .continuous)
            }, ready: {
                await session.isReady
            }, validate: {
                guard self.epoch == ticket else { throw CancellationError() }
                try validate()
            }, translate: {
                do {
                    return try await session.translate(text).targetText
                } catch {
                    throw DeviceTranslationIssue.engineFailure(error)
                }
            })
        } catch {
            if epoch == ticket { reset() }
            throw error
        }
    }
}
