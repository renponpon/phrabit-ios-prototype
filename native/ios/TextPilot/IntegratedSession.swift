#if PHRABIT_DAILY_BETA && PHRABIT_SPEECH_STREAM
import Foundation
import Translation

@MainActor
final class IntegratedSession {
    enum Issue: Error { case invalid, unavailable, interrupted }

    private let recognition = TrialSpeech()
    private let translator = TrialTranslator()
    private var deadline: Task<Void, Never>?
    private var captureID: UUID?
    private var finishing = false
    private var epoch = UUID()
    private var activeTranslation: UUID?
    private var reverse: TranslationSession?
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
        reverse?.cancel()
        reverse = nil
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

    func submit(_ message: [String: String], confirmedText: String, permitsTerra: Bool) async throws -> [String: String] {
        guard stillActive(), activeTranslation == nil, captureID == nil,
              message.count == 5, message["action"] == "translate",
              let rawID = message["id"], let id = UUID(uuidString: rawID),
              let source = message["source"], source == confirmedText,
              (1...500).contains(source.utf16.count), !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let direction = message["direction"], let route = message["route"],
              route == "device" || route == "preferTerra" && direction == "ja-to-zh"
        else { throw Issue.invalid }
        activeTranslation = id
        defer { if activeTranslation == id { activeTranslation = nil } }
        let token = epoch
        let text: String
        let reading: String
        let engine: String
        if route == "preferTerra", permitsTerra, DailyInput.accepts(source), let service = online() {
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
                text = try await translator.translate(source, target: direction == "ja-to-zh" ? .zh : .en)
                reading = direction == "ja-to-zh" ? LabReading.mandarin(text) ?? "" : ""
            case "zh-to-ja", "en-to-ja":
                let input = direction == "zh-to-ja" ? LabTarget.zh.language : LabTarget.en.language
                let japanese = Locale.Language(identifier: "ja")
                let status = await LanguageAvailability(preferredStrategy: .lowLatency).status(from: input, to: japanese)
                try requireActive(token)
                guard status == .installed else { throw Issue.unavailable }
                let session = TranslationSession(installedSource: input, target: japanese, preferredStrategy: .lowLatency)
                reverse = session
                defer { if epoch == token { reverse = nil } }
                text = try await session.translate(source).targetText
                reading = direction == "zh-to-ja" ? LabReading.mandarin(source) ?? "" : ""
            default:
                throw Issue.invalid
            }
        }
        try requireActive(token)
        guard (1...2048).contains(text.utf16.count), reading.utf16.count <= 4096 else { throw Issue.invalid }
        return ["id": rawID, "direction": direction, "engine": engine, "text": text, "reading": reading]
    }
}
#endif
