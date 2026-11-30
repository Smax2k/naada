import NaadaCore
import SwiftUI

struct AudioFormatControl: View {
    @Binding var format: RecordingAudioFormat
    @State private var showsSettings = false

    var body: some View {
        Button {
            showsSettings.toggle()
        } label: {
            HStack(spacing: 8) {
                Text(format.summary)
                Spacer(minLength: 4)
                Text(format.hourlyEstimate)
                    .foregroundStyle(.secondary)
                Image(systemName: "slider.horizontal.3")
            }
        }
        .accessibilityIdentifier("audioFormatButton")
        .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("MP3 settings")
                    .font(.headline)

                Picker("Quality", selection: $format.quality) {
                    ForEach(RecordingAudioQuality.allCases, id: \.self) { quality in
                        let option = RecordingAudioFormat(quality: quality, channels: format.channels)
                        Text(option.qualityAndBitrate).tag(quality)
                    }
                }
                .accessibilityIdentifier("audioQualityPicker")

                Picker("Channels", selection: $format.channels) {
                    ForEach(RecordingAudioChannels.allCases, id: \.self) { channels in
                        Text(channels.localizedName).tag(channels)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("audioChannelsPicker")

                Divider()
                Text(String(format: NSLocalizedString(
                    "Estimated size: %@ per hour · %@ for 1 h 30 min",
                    comment: "Estimated decimal MP3 size for two reference durations"
                ), format.sizeText(seconds: 3600), format.sizeText(seconds: 5400)))
                .font(.callout.weight(.medium))
                .accessibilityIdentifier("audioSizeEstimate")

                Text("Mono mixes both channels and is useful for voice calls. These settings apply to the next recording and are saved with presets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(width: 350)
        }
    }
}

extension RecordingAudioFormat {
    var qualityAndBitrate: String {
        String(format: NSLocalizedString("%@ · %d kbps", comment: "MP3 quality and bitrate"),
               quality.localizedName, bitrate)
    }

    var summary: String {
        "\(qualityAndBitrate) · \(channels.localizedName)"
    }

    var hourlyEstimate: String {
        String(format: NSLocalizedString("≈ %@ / h", comment: "Estimated MP3 size per hour"),
               sizeText(seconds: 3600))
    }

    func sizeText(seconds: Int) -> String {
        let megabytes = Double(estimatedBytes(seconds: seconds)) / 1_000_000
        let number = megabytes.formatted(.number.precision(.fractionLength(0)))
        return String(format: NSLocalizedString("%@ MB", comment: "Decimal MP3 size"), number)
    }
}

private extension RecordingAudioQuality {
    var localizedName: String {
        switch self {
        case .voice: NSLocalizedString("Voice", comment: "MP3 quality level")
        case .standard: NSLocalizedString("Standard", comment: "MP3 quality level")
        case .high: NSLocalizedString("High", comment: "MP3 quality level")
        case .maximum: NSLocalizedString("Maximum", comment: "MP3 quality level")
        }
    }
}

private extension RecordingAudioChannels {
    var localizedName: String {
        switch self {
        case .mono: NSLocalizedString("Mono", comment: "MP3 channel mode")
        case .stereo: NSLocalizedString("Stereo", comment: "MP3 channel mode")
        }
    }
}
