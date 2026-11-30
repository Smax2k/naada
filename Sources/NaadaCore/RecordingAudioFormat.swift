import Foundation

public enum RecordingAudioQuality: String, CaseIterable, Codable, Hashable, Sendable {
    case voice, standard, high, maximum
}

public enum RecordingAudioChannels: String, CaseIterable, Codable, Hashable, Sendable {
    case mono, stereo
}

public struct RecordingAudioFormat: Codable, Hashable, Sendable {
    public static let standardCapture = Self()
    public var quality: RecordingAudioQuality
    public var channels: RecordingAudioChannels

    public init(quality: RecordingAudioQuality = .high, channels: RecordingAudioChannels = .stereo) {
        self.quality = quality
        self.channels = channels
    }

    public var bitrate: Int {
        switch (quality, channels) {
        case (.voice, .mono): 64
        case (.standard, .mono): 96
        case (.high, .mono): 128
        case (.maximum, .mono): 192
        case (.voice, .stereo): 96
        case (.standard, .stereo): 128
        case (.high, .stereo): 192
        case (.maximum, .stereo): 320
        }
    }

    public func estimatedBytes(seconds: Int) -> Int64 {
        let bytesPerSecond = Int64(bitrate * 125)
        return min(Int64(max(0, seconds)), Int64.max / bytesPerSecond) * bytesPerSecond
    }
}
