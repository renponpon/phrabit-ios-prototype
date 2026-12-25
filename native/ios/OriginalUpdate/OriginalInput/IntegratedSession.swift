import Foundation

@MainActor
@available(iOS 27.0, *)
final class IntegratedSession {
    enum Issue: Error { case invalid, unavailable, interrupted }

    private let recognition = TrialSpeech()
    private let translator = TrialTranslator()
    private var deadline: Task<Void, Never>?
    private var captureID: UUID?
    private var finishing = false
    private var epoch = UUID()
    private var activeTranslation: UUID?
    private let emit: ([String: Any]) -> Void
    private let stillActive: () -> Bool
    private let online: () -> DailyTransport?

    init(stillActive: @escaping () -> Bool, online: @escaping () -> DailyTransport? = { nil },
         emit: @escaping ([String: Any]) -> Void) {
        self.stillActive = stillActive
        self.online = online
        self.emit = emit
    }

    func interrupt() {
        epoch = UUID()
        activeTranslation = nil
        deadline?.cancel()
        deadline = nil
        captureID = nil
        finishing = false
        recognition.discard()
        translator.reset()
    }

    private func requireActive(_ token: UUID) throws {
        try Task.checkCancellation()
        guard epoch == token, stillActive() else { throw Issue.interrupted }
    }

    private func announce(_ id: UUID, phase: String, transcript: TrialTranscript? = nil) {
        guard stillActive(), captureID == id else { return }
        var fields: [String: Any] = ["id": id.uuidString.lowercased(), "language": "ja", "phase": phase]
        if let transcript {
            fields["source"] = transcript.text
            fields["alternatives"] = Array(transcript.alternatives.prefix(3))
        }
        emit(fields)
    }

    func startInput(id: UUID, language: String, fromAuthenticatedShortcut: Bool) async throws {
        guard stillActive(), captureID == nil, activeTranslation == nil, language == "ja",
              !fromAuthenticatedShortcut || recognition.hasPermission else { throw Issue.unavailable }
        let token = epoch
        captureID = id
        announce(id, phase: "preparing")
        do {
            guard await recognition.isPrepared() else { throw Issue.unavailable }
            try requireActive(token)
            try await recognition.begin()
            try requireActive(token)
            guard let limit = recognition.recordingDeadline else { throw Issue.unavailable }
            announce(id, phase: "recording")
            deadline = Task { [weak self] in
                do {
                    try await Task.sleep(until: limit, clock: .continuous)
                    guard self?.epoch == token else { return }
                    self?.deadline = nil
                    try await self?.stopInput(id: id)
                } catch {}
            }
        } catch {
            if epoch == token {
                announce(id, phase: "error")
                interrupt()
            }
            throw error
        }
    }

    func cancelInput(id: UUID) {
        guard id == captureID else { return }
        announce(id, phase: "cancelled")
        interrupt()
    }

    func stopInput(id: UUID) async throws {
        guard stillActive(), captureID == id, !finishing, deadline != nil || recognition.recordingDeadline != nil else {
            throw Issue.invalid
        }
        finishing = true
        deadline?.cancel()
        deadline = nil
        let token = epoch
        announce(id, phase: "finalizing")
        defer {
            if epoch == token {
                captureID = nil
                finishing = false
                recognition.discard()
            }
        }
        do {
            let transcript = try await recognition.recognizeTranscript()
            try requireActive(token)
            announce(id, phase: "transcript", transcript: transcript)
        } catch {
            if epoch == token { announce(id, phase: "error") }
            throw error
        }
    }

    func submit(_ request: IntegratedTranslationRequest, permitsTerra: Bool,
                currentPage: @MainActor () -> Bool) async throws -> [String: String] {
        guard stillActive(), currentPage() else { throw DeviceTranslationIssue.inactive }
        guard activeTranslation == nil, captureID == nil else { throw DeviceTranslationIssue.busy }
        let id = request.id
        let source = request.source
        let direction = request.direction
        activeTranslation = id
        defer { if activeTranslation == id { activeTranslation = nil } }
        let token = epoch
        @MainActor func validate() throws {
            try Task.checkCancellation()
            guard epoch == token, stillActive(), currentPage() else { throw DeviceTranslationIssue.inactive }
        }
        let text: String
        let reading: String
        let engine: String
        if request.route == "preferTerra", permitsTerra, DailyInput.accepts(source), let service = online() {
            try requireActive(token)
            let result = try await service.translate(source)
            try requireActive(token)
            text = result.text
            reading = result.reading ?? ""
            engine = "terra"
        } else {
            engine = "device"
            switch direction {
            case "ja-to-zh", "ja-to-en":
                text = try await translator.translate(source, target: direction == "ja-to-zh" ? .zh : .en,
                                                      reverse: false, validate: validate)
                reading = direction == "ja-to-zh" ? LabReading.mandarin(text) ?? "" : ""
            case "zh-to-ja", "en-to-ja":
                text = try await translator.translate(source, target: direction == "zh-to-ja" ? .zh : .en,
                                                      reverse: true, validate: validate)
                reading = direction == "zh-to-ja" ? LabReading.mandarin(source) ?? "" : ""
            default:
                throw DeviceTranslationIssue.request
            }
        }
        try validate()
        guard (1...2048).contains(text.utf16.count), reading.utf16.count <= 4096 else { throw DeviceTranslationIssue.output }
        return ["id": request.rawID, "direction": direction, "engine": engine, "text": text, "reading": reading]
    }
}
