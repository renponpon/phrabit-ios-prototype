import Foundation
import Translation

@main
@MainActor
struct OwnerTranslationChecks {
    typealias Issue = DeviceTranslationIssue

    static func expect(_ expected: Issue, _ operation: () async throws -> Void) async throws {
        do {
            try await operation()
            preconditionFailure("Expected a rejection")
        } catch let issue as Issue {
            precondition(issue == expected)
        }
    }

    static func inputChecks() async throws {
        let request = ["action": "translate", "id": UUID().uuidString, "source": "fixture",
                       "direction": "ja-to-zh", "route": "device"]
        let decoded = try IntegratedTranslationRequest(request, confirmedText: "fixture")
        precondition(decoded.rawID == request["id"] && decoded.route == "device")
        for confirmation: String? in [nil, "other", "fixture "] {
            try await expect(.mismatch) {
                _ = try IntegratedTranslationRequest(request, confirmedText: confirmation)
            }
        }
        for (key, value) in [("id", "bad"), ("action", "start"), ("source", " \n"), ("extra", "field"),
                             ("source", String(repeating: "😀", count: 251)), ("route", "auto"), ("direction", "other")] {
            var invalid = request
            invalid[key] = value
            try await expect(.request) {
                _ = try IntegratedTranslationRequest(invalid, confirmedText: invalid["source"])
            }
        }
        var boundary = request
        boundary["source"] = String(repeating: "😀", count: 250)
        _ = try IntegratedTranslationRequest(boundary, confirmedText: boundary["source"])
        for direction in ["zh-to-ja", "ja-to-en", "en-to-ja"] {
            var reverse = request
            reverse["direction"] = direction
            _ = try IntegratedTranslationRequest(reverse, confirmedText: "fixture")
            reverse["route"] = "preferTerra"
            try await expect(.request) {
                _ = try IntegratedTranslationRequest(reverse, confirmedText: "fixture")
            }
        }
    }

    static func availabilityChecks() async throws {
        let cases: [([LabAvailability], [Int], Issue?)] = [
            ([.installed], [], nil),
            ([.missing, .installed], [200], nil),
            ([.unsupported, .missing, .installed], [200, 700], nil),
            ([.missing, .missing, .missing], [200, 700], .languageMissing),
            ([.unsupported, .unsupported, .unsupported], [200, 700], .languageUnsupported)
        ]
        for (sequence, expectedWaits, failure) in cases {
            var remaining = sequence
            var waits: [Int] = []
            let state = try await LabAvailability.resolve(wait: { waits.append($0) }, probe: { remaining.removeFirst() })
            precondition(waits == expectedWaits && remaining.isEmpty)
            if let failure {
                try await expect(failure) { try state.requireInstalled() }
            } else {
                try state.requireInstalled()
            }
        }
    }

    static func readinessChecks() async throws {
        var calls = 0
        var waits: [Int] = []
        let value = try await LabReadiness.translateOnce(wait: { waits.append($0) },
            ready: { waits.count == 2 }, validate: {}, translate: { calls += 1; return " result " })
        precondition(value == "result" && calls == 1 && waits == [80, 200])
        waits.removeAll()
        try await expect(.notReady) {
            _ = try await LabReadiness.translateOnce(wait: { waits.append($0) }, ready: { false },
                validate: {}, translate: { preconditionFailure("Engine unavailable") })
        }
        precondition(waits.count == 9 && waits.last == 3000)
        for issue in [Issue.engine, .service, .notInstalled, .empty] {
            calls = 0
            try await expect(issue) {
                _ = try await LabReadiness.translateOnce(wait: { _ in preconditionFailure("Unexpected retry") },
                    ready: { true }, validate: {}, translate: {
                        calls += 1
                        if issue == .empty { return " \n" }
                        throw issue
                    })
            }
            precondition(calls == 1)
        }
        for leaveBeforeCall in [true, false] {
            var valid = true
            calls = 0
            try await expect(.inactive) {
                _ = try await LabReadiness.translateOnce(wait: { _ in preconditionFailure("Unexpected delay") },
                    ready: { valid = !leaveBeforeCall; return true },
                    validate: { if !valid { throw Issue.inactive } },
                    translate: { calls += 1; valid = false; return "late" })
            }
            precondition(calls == (leaveBeforeCall ? 0 : 1))
        }
        let task = Task { @MainActor in
            try await LabReadiness.translateOnce(wait: { _ in preconditionFailure("Unexpected delay") },
                ready: { true },
                validate: {}, translate: { preconditionFailure("Cancelled before engine call") })
        }
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("Cancellation ignored")
        } catch is CancellationError {}
    }

    static func rejectionChecks() {
        precondition(Set(Issue.allCases.map(\.rawValue)).count == 17)
        for issue in Issue.allCases {
            precondition(Issue.rejection(issue, action: "translate", route: "device") == issue.rawValue)
            precondition(Issue.rejection(issue, action: "translate", route: "preferTerra") == nil)
            precondition(Issue.rejection(issue, action: "start", route: "device") == nil)
        }
        precondition(Issue.rejection(CancellationError(), action: "translate", route: "device") == Issue.cancelled.rawValue)
        let unknown = NSError(domain: "private.fixture", code: 7)
        precondition(Issue.rejection(unknown, action: "translate", route: "device") == nil)
        if #available(macOS 26.4, *) {
            precondition(Issue.engineFailure(TranslationError.notInstalled) == .notInstalled)
            precondition(Issue.engineFailure(TranslationError.unsupportedLanguagePairing) == .unsupported)
            precondition(Issue.engineFailure(TranslationError.nothingToTranslate) == .noText)
            precondition(Issue.engineFailure(TranslationError.unableToIdentifyLanguage) == .unidentified)
            precondition(Issue.engineFailure(TranslationError.internalError) == .engine)
            precondition(Issue.engineFailure(TranslationError.alreadyCancelled) == .cancelled)
            precondition(Issue.engineFailure(CocoaError(.xpcConnectionInterrupted)) == .service)
            precondition(Issue.engineFailure(unknown) == .other)
        }
    }

    static func main() async throws {
        try await inputChecks()
        try await availabilityChecks()
        try await readinessChecks()
        rejectionChecks()
        print("PASS: device diagnostics, bounded readiness, one call and stale result rejection")
    }
}
