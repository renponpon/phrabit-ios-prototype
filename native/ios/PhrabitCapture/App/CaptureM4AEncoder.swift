import AVFAudio
import Foundation

enum CaptureM4AEncoder {
    static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
    }

    static func makeRecorder(at url: URL) throws -> AVAudioRecorder {
        try AVAudioRecorder(url: url, settings: settings)
    }
}
