import Foundation

enum GuestAudioSample: Int, CaseIterable, Hashable, Identifiable {
    case short = 3_000
    case headroom = 14_800
    case boundary = 15_000

    var id: Int { rawValue }
    var seconds: TimeInterval { Double(rawValue) / 1_000 }

    var label: String {
        switch self {
        case .short: return "3秒（短い録音）"
        case .headroom: return "14.8秒（余裕あり）"
        case .boundary: return "15秒（上限）"
        }
    }
}

struct GuestM4AMetrics {
    static let maxBytes = 512 * 1_024
    static let expectedSampleRate = 44_100
    static let expectedPacketFrames = 1_024
    static let maxPackets = UInt64(15 * expectedSampleRate / expectedPacketFrames)

    let bytes: Int
    let playbackMilliseconds: Int?
    let isM4A: Bool
    let isAAC: Bool
    let sampleRate: Int
    let channels: Int
    let framesPerPacket: Int
    let packets: UInt64?

    enum Check: Equatable {
        case withinLimits, sizeExceeded, formatMismatch, missingMetrics, tooShort, packetLimitExceeded

        var label: String {
            switch self {
            case .withinLimits: return "容量・パケット数ともに上限内"
            case .sizeExceeded: return "ファイルが512 KiBを超えています"
            case .formatMismatch: return "想定形式（M4A／AAC・44.1 kHz・モノラル）と異なります"
            case .missingMetrics: return "計測できない項目があります"
            case .tooShort: return "再生時間が0.25秒未満です"
            case .packetLimitExceeded: return "AACのパケット数が15秒の上限を超えています"
            }
        }
    }

    var packetMilliseconds: Int? {
        guard sampleRate == Self.expectedSampleRate, framesPerPacket == Self.expectedPacketFrames,
              let packets, packets > 0, packets <= 100_000 else { return nil }
        let samplesInMilliseconds = Int(packets) * framesPerPacket * 1_000
        return (samplesInMilliseconds + sampleRate - 1) / sampleRate
    }

    var check: Check {
        if bytes > Self.maxBytes { return .sizeExceeded }
        if !isM4A || !isAAC || sampleRate != Self.expectedSampleRate || channels != 1 || framesPerPacket != Self.expectedPacketFrames {
            return .formatMismatch
        }
        guard bytes > 0, let packets, packets > 0 else { return .missingMetrics }
        if packets > Self.maxPackets { return .packetLimitExceeded }
        guard let playbackMilliseconds else { return .missingMetrics }
        return playbackMilliseconds < 250 ? .tooShort : .withinLimits
    }

    static func playbackMilliseconds(validFrames: Int64?, sampleRate: Double, estimatedSeconds: Double?) -> Int? {
        let seconds: Double?
        if let validFrames, validFrames > 0, sampleRate.isFinite, sampleRate > 0 {
            seconds = Double(validFrames) / sampleRate
        } else {
            seconds = estimatedSeconds
        }
        guard let seconds, seconds.isFinite, seconds > 0, seconds <= 60 else { return nil }
        return Int((seconds * 1_000).rounded())
    }
}
