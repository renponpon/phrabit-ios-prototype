import Foundation
#if PHRABIT_SPEECH_STREAM
import AVFoundation
#endif

@main
struct VoicePilotChecks {
    @MainActor
    static func main() async throws {
        #if PHRABIT_SPEECH_STREAM
        try await voiceClock()
        #endif
        let samples = PilotSentence.samples
        let examples = [
            ("这门课可以中途参加吗？", "Zhè mén kè kě yǐ zhōng tú cān jiā ma?"),
            ("祭典是明天吗？", "Jì diǎn shì míng tiān ma?"),
            ("请不要取消预订。", "Qǐng bù yào qǔ xiāo yù dìng.")
        ]
        let exampleID = UUID().uuidString
        let third = ["requestId": exampleID, "text": examples[2].0, "reading": examples[2].1]
        let legacy = TrialTextResult(requestId: exampleID, text: examples[2].0, reading: examples[2].1)
        let withoutStop = TrialTextResult(requestId: exampleID, text: String(examples[2].0.dropLast()), reading: examples[2].1)
        print("Legacy synthetic voice validation: with stop \(legacy.isValid(for: "zh")), without stop \(withoutStop.isValid(for: "zh"))")
        for ending in ["。", ".", "？", "！", ""] {
            let text = withoutStop.text + ending
            let data = try JSONEncoder().encode(["requestId": exampleID, "text": text, "reading": examples[2].1])
            let accepted = try TrialTextResult.verifiedVoice(data, requestID: exampleID)
            precondition(accepted.text == text && accepted.reading == examples[2].1)
        }
        for space in ["\u{00A0}", "\u{202F}", "\u{3000}"] {
            var variant = third
            variant["reading"] = examples[2].1.replacingOccurrences(of: " ", with: space)
            let response = try TrialTextResult.verifiedVoice(JSONEncoder().encode(variant), requestID: exampleID)
            precondition(response.reading == examples[2].1)
        }
        let invalidResults: [([String:String], VoiceDeliveryIssue)] = [
            (["requestId": "other"], .binding), (["text": "取り消す"], .format),
            (["text": "请不要取消预约カ"], .format), (["text": "请不要取消预订\u{200B}"], .format),
            (["text": "请不要取消预约A"], .format), (["text": "。"], .format),
            (["reading": ""], .reading), (["reading": "Qǐng bù yào."], .reading),
            (["reading": "Qǐng bù yào qǔ xiāo yù dìng ma."], .reading), (["extra":"value"], .format),
            (["reading": "Qǐng\u{200B}bù yào qǔ xiāo yù dìng."], .reading),
            (["reading": "Qǐng\u{2028}bù yào qǔ xiāo yù dìng."], .reading)
        ]
        for (change, expected) in invalidResults {
            let data = try JSONEncoder().encode(third.merging(change) { _, updated in updated })
            do {
                _ = try TrialTextResult.verifiedVoice(data, requestID: exampleID)
                preconditionFailure("Invalid result accepted")
            } catch let issue as VoiceDeliveryIssue {
                precondition(issue == expected)
            }
        }
        precondition(samples.count == 3 && Set(samples).count == 3)
        for sample in samples {
            precondition(PilotSentence.match(sample, expected: sample) == sample)
            precondition(PilotSentence.match("　" + String(sample.dropLast()) + " ", expected: sample) == sample)
            for invalid in ["", "?" + sample, sample + "個人情報", sample + "\n", "翻訳して", sample + sample] {
                precondition(PilotSentence.match(invalid, expected: sample) == nil)
            }
        }
        precondition(PilotSentence.match("予約は取り消してください。", expected: samples[2]) == nil)
        precondition(PilotSentence.match(samples[0], expected: samples[1]) == nil)
        let nonce = String(repeating: "a", count: 64)
        func ticket() -> PilotTicket {
            PilotTicket(status: "verified", requestId: UUID().uuidString.lowercased(), nonce: nonce)
        }
        var allowed = true
        var submitted: [String] = []
        var revokeDuringSignature = false
        let gateway = try TrialTextGateway.pilot(host: "phrabit-text-pilot-synthetic-renponpons-projects.vercel.app",
            exchange: { url, data, headers in
                precondition(url.path == "/api/beta/translate" && headers["X-Device-Challenge"] == nonce)
                let body = try JSONDecoder().decode([String:String].self, from: data)
                precondition(body.keys.sorted() == ["language", "requestId", "text"] && body["language"] == "zh")
                submitted.append(body["text"]!)
                let example = examples[submitted.count - 1]
                return try JSONEncoder().encode(["requestId": body["requestId"]!, "text":example.0, "reading":example.1])
            }, sign: { digest in
                precondition(digest.count == 32)
                if revokeDuringSignature { allowed = false }
                return Data([1])
            })
        let service = TrialVerifiedTextService(gateway: gateway) {
            TrialTextAccess(textConsent: allowed, deviceVerified: true, regionAllowed: true, ageAllowed: true, connected: true)
        }
        let expired = try? service.prepare(ticket(), started: .now.advanced(by: .seconds(-25)), text: samples[0])
        let other = try? service.prepare(ticket(), started: .now, text: "別の文章")
        precondition(expired == nil && other == nil && submitted.isEmpty)
        for (index, sample) in samples.enumerated() {
            let request = try service.prepare(ticket(), started: .now, text: sample)
            let changed = TrialTextRequest(text: samples[(index + 1) % 3], language: "zh", requestId: request.requestId)
            let swapped = try? await service.translate(changed)
            precondition(swapped == nil && submitted.count == index)
            let reply = try await service.translate(request)
            let duplicate = try? await service.translate(request)
            precondition(reply.requestId == request.requestId && duplicate == nil)
            precondition(reply.text == examples[index].0 && reply.reading == examples[index].1)
        }
        revokeDuringSignature = true
        let pending = try service.prepare(ticket(), started: .now, text: samples[0])
        let denied = try? await service.translate(pending)
        precondition(denied == nil && submitted == samples)
        print("Voice checks passed: final samples, binding, expiry, consent, no replay")
    }

    #if PHRABIT_SPEECH_STREAM
    static func voiceClock() async throws {
        let limit = try TrialSpeechAudio.FrameLimit(sampleRate: 16_000)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: limit.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600),
              let samples = buffer.floatChannelData?[0] else { throw TrialSpeechIssue.capture }
        buffer.frameLength = 1600
        for index in 0..<1600 { samples[index] = index < 640 ? 0.2 : 0 }
        let input = TrialSpeechStream.makeInput()
        let received = ContinuousClock.now
        input.continuation.yield(.init(buffer: AVReadOnlyAudioPCMBuffer(copying: buffer), received: received))
        for index in 0..<1600 { samples[index] = 0 }
        TrialSpeechStream.enqueue(AVReadOnlyAudioPCMBuffer(copying: buffer), into: input.continuation)
        input.continuation.finish()
        var last: ContinuousClock.Instant?
        let frames = try await TrialSpeechStream.drain(input.stream, limit: limit, onVoice: { last = $0 }) { _ in }
        guard let last else { preconditionFailure("No voice detected") }
        let tail = last.duration(to: received)
        precondition(frames == 3200 && tail > .milliseconds(59) && tail < .milliseconds(61))
        print("Voice clock: ignores trailing silence, known 60 ms offset")
    }
    #endif
}
