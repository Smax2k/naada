import AVFoundation
import Foundation
import XCTest
@testable import NaadaCore

final class RecordingAudioFormatTests: XCTestCase {
    func testRealMP3EncodingMatchesAllEightFormats() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = 48_000
        let samples: [Int16] = (0..<frames * 2).map { index in
            // Only the right input contains a tone. A mono implementation
            // that discarded this input would produce silence.
            if index.isMultiple(of: 2) { return 0 }
            return Int16(sin(Double(index / 2) * 2 * .pi / 100) * 20_000)
        }

        for channels in RecordingAudioChannels.allCases {
            for quality in RecordingAudioQuality.allCases {
                let format = RecordingAudioFormat(quality: quality, channels: channels)
                let writer = try MP3FileWriter(folder: folder, date: Date(), title: quality.rawValue, format: format)
                try writer.append(samples)
                let url = try writer.finish()
                let data = try Data(contentsOf: url)
                XCTAssertEqual(writer.framesSubmitted, frames)
                // Frame padding and encoder flushing can move the total by
                // up to two 24ms MPEG frames, not by a different bitrate.
                XCTAssertLessThanOrEqual(
                    abs(Int64(data.count) - format.estimatedBytes(seconds: 1)),
                    Int64(format.bitrate * 6)
                )
                let decoded = try AVAudioFile(forReading: url)
                XCTAssertEqual(decoded.fileFormat.channelCount, channels == .mono ? 1 : 2)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 48_000))
                try decoded.read(into: buffer)
                let audio = try XCTUnwrap(buffer.floatChannelData)
                let signalChannel = channels == .mono ? 0 : 1
                let peak = (0..<Int(buffer.frameLength)).map { abs(audio[signalChannel][$0]) }.max() ?? 0
                XCTAssertGreaterThan(peak, 0.1)
            }
        }
    }

    func testPresetRoundTripAndLegacyDefaults() throws {
        let legacy = Data(#"{"name":"Visio","title":"Sophro"}"#.utf8)
        let previous = try JSONDecoder().decode(RecordingPreset.self, from: legacy)
        XCTAssertEqual(previous.audioFormat, .standardCapture)
        let voice = RecordingAudioFormat(quality: .voice, channels: .mono)
        let limit = RecordingAudioFormat(quality: .maximum, channels: .stereo)
        let preset = RecordingPreset(name: "Visio", title: "Sophro", audioFormat: voice)
        let restored = try JSONDecoder().decode(RecordingPreset.self, from: JSONEncoder().encode(preset))
        XCTAssertEqual(restored.applied(to: RecordingConfiguration(audioFormat: limit)).audioFormat, voice)
        XCTAssertEqual(previous.applied(to: RecordingConfiguration(audioFormat: voice)).audioFormat, .standardCapture)
        XCTAssertEqual(voice.estimatedBytes(seconds: 5400), 43_200_000)
        XCTAssertEqual(RecordingAudioFormat.standardCapture.estimatedBytes(seconds: 3600), 86_400_000)
        XCTAssertEqual(limit.estimatedBytes(seconds: -1), 0)
    }

    func testCurrentAudioFormatPersistsSeparatelyFromPresets() throws {
        let suite = "audio-format-tests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let format = RecordingAudioFormat(quality: .standard, channels: .mono)
        XCTAssertEqual(SessionSettingsStore(defaults: defaults).audioFormat, .standardCapture)
        SessionSettingsStore(defaults: defaults).audioFormat = format
        XCTAssertEqual(SessionSettingsStore(defaults: defaults).audioFormat, format)
    }
}
