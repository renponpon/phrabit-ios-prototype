import AVFAudio
import Foundation

@main
struct GuestAudioProbeTests {
    private enum TestError: Error { case missingPCM }

    static func main() throws {
        let limit = GuestM4AMetrics.maxBytes
        precondition(GuestAudioSample.allCases.map(\.rawValue) == [3_000, 14_800, 15_000])
        precondition(GuestM4AMetrics.maxPackets == 645)
        precondition(metrics(bytes: limit, packets: 645).check == .withinLimits)
        precondition(metrics(bytes: limit + 1, packets: 645).check == .sizeExceeded)
        precondition(metrics(packets: 646).check == .packetLimitExceeded)
        precondition(metrics(packets: 645).packetMilliseconds == 14_977)
        precondition(metrics(packets: 646).packetMilliseconds == 15_001)
        precondition(metrics(packets: nil).check == .missingMetrics)
        precondition(metrics(packets: .max).packetMilliseconds == nil)
        precondition(metrics(channels: 2).check == .formatMismatch)
        precondition(metrics(sampleRate: 48_000).check == .formatMismatch)
        precondition(metrics(playback: 249).check == .tooShort)
        precondition(GuestM4AMetrics.playbackMilliseconds(validFrames: 44_100, sampleRate: 44_100, estimatedSeconds: 1.2) == 1_000)
        precondition(GuestM4AMetrics.playbackMilliseconds(validFrames: nil, sampleRate: 44_100, estimatedSeconds: 1.2) == 1_200)
        precondition(GuestM4AMetrics.playbackMilliseconds(validFrames: nil, sampleRate: 44_100, estimatedSeconds: .infinity) == nil)
        try testSyntheticFile()
        print("Local M4A metadata and numeric boundaries passed without a microphone or network")
    }

    private static func metrics(bytes: Int = 20_000, playback: Int = 3_000, sampleRate: Int = 44_100,
                                channels: Int = 1, packets: UInt64? = 130) -> GuestM4AMetrics {
        GuestM4AMetrics(bytes: bytes, playbackMilliseconds: playback, isM4A: true, isAAC: true, sampleRate: sampleRate,
                        channels: channels, framesPerPacket: 1_024, packets: packets)
    }

    private static func testSyntheticFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("guest-probe-test-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeSyntheticFile(file)
        let measured = try GuestM4AFileReader.measure(file)
        precondition(measured.bytes > 0 && measured.sampleRate == 44_100 && measured.channels == 1)
        precondition(measured.isM4A && measured.isAAC && measured.check == .withinLimits)
        precondition(measured.playbackMilliseconds.map { (950...1_100).contains($0) } == true)
    }

    private static func writeSyntheticFile(_ url: URL) throws {
        let output = try AVAudioFile(forWriting: url, settings: CaptureM4AEncoder.settings,
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
        let count: AVAudioFrameCount = 44_100
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: count),
              let channel = buffer.floatChannelData?.pointee else { throw TestError.missingPCM }
        buffer.frameLength = count
        for frame in 0..<Int(count) {
            channel[frame] = 0.1 * Float(sin(2 * Double.pi * 440 * Double(frame) / 44_100))
        }
        try output.write(from: buffer)
    }
}
