import AudioToolbox
import CoreFoundation
import Foundation

enum GuestM4AFileReader {
    enum ReadError: Error { case missingFile, invalidAudio }

    static func measure(_ url: URL) throws -> GuestM4AMetrics {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let bytes = values.fileSize, bytes > 0 else { throw ReadError.missingFile }
        var opened: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &opened) == noErr,
              let file = opened else { throw ReadError.invalidAudio }
        defer { _ = AudioFileClose(file) }

        guard let format = property(file, kAudioFilePropertyDataFormat, startingWith: AudioStreamBasicDescription()),
              format.mSampleRate.isFinite, (1...384_000).contains(format.mSampleRate) else { throw ReadError.invalidAudio }
        let type = property(file, kAudioFilePropertyFileFormat, startingWith: AudioFileTypeID(0))
        let table = property(file, kAudioFilePropertyPacketTableInfo, startingWith: AudioFilePacketTableInfo())
        let estimated = property(file, kAudioFilePropertyEstimatedDuration, startingWith: Double(0))
        let duration = GuestM4AMetrics.playbackMilliseconds(validFrames: table?.mNumberValidFrames, sampleRate: format.mSampleRate,
                                                            estimatedSeconds: estimated)
        return GuestM4AMetrics(bytes: bytes, playbackMilliseconds: duration, isM4A: type == kAudioFileM4AType,
                              isAAC: format.mFormatID == kAudioFormatMPEG4AAC, sampleRate: Int(format.mSampleRate),
                              channels: Int(format.mChannelsPerFrame), framesPerPacket: Int(format.mFramesPerPacket),
                              packets: property(file, kAudioFilePropertyAudioDataPacketCount, startingWith: UInt64(0)))
    }

    private static func property<Value>(_ file: AudioFileID, _ id: AudioFilePropertyID, startingWith initial: Value) -> Value? {
        var value = initial
        let success = withUnsafeMutableBytes(of: &value) { buffer in
            guard let address = buffer.baseAddress else { return false }
            var size = UInt32(buffer.count)
            return AudioFileGetProperty(file, id, &size, address) == noErr && Int(size) == buffer.count
        }
        return success ? value : nil
    }
}
