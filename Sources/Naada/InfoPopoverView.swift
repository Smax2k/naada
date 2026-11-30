import SwiftUI

/// Panneau d'information ouvert depuis l'en-tête de la fenêtre.
///
/// Il reprend les promesses de capture audio seule et explique la sortie API
/// facultative. Il ne modifie aucun réglage et ne démarre aucune capture.
struct InfoPopoverView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            audioSection
            Divider()
            apiOutputSection
        }
        .padding(16)
        .frame(width: 360)
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                NSLocalizedString("Audio", comment: "Information panel audio section title"),
                systemImage: "speaker.wave.2"
            )
            .font(.callout.weight(.semibold))

            Text(NSLocalizedString(
                "Audio only · no images · no automatic start.",
                comment: "Audio-only promise"
            ))
            .font(.callout)

            Text(NSLocalizedString(
                "Microphone access is requested only when a microphone is selected, and only after you click Record. macOS may also ask for permission to record system audio. No images are captured, sound stays audible, and no capture starts before your click.",
                comment: "Audio-only authorization note"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var apiOutputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                NSLocalizedString("API output", comment: "API output row title"),
                systemImage: "paperplane"
            )
            .font(.callout.weight(.semibold))

            Text(NSLocalizedString(
                "Paste the reception address given by the service into the “API output” field. Leave it empty to disable sending.",
                comment: "Information panel API output address explanation"
            ))
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)

            Text(NSLocalizedString(
                "When you stop recording, the finished MP3 is sent to that address with a PUT request: the raw MP3 is the body, and the title, file name and duration travel in the X-Naada headers. A progress bar follows the upload.",
                comment: "Information panel API output upload explanation"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(NSLocalizedString(
                "If sending fails, the local file is kept and you can retry it from its card.",
                comment: "Information panel API output failure explanation"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(NSLocalizedString(
                "Without an output folder, the recording is written to a temporary file. If it was sent or copied, it is removed only when the next recording starts; otherwise it is kept. Save a copy… always lets you put it where you want. Before the next recording, an alert offers to save a copy, start anyway or cancel when the file was neither sent nor copied.",
                comment: "Information panel temporary recording explanation"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(NSLocalizedString(
                "The address may contain a secret: it is kept in the macOS Keychain, never in preferences, a preset or a log. It must start with https.",
                comment: "Information panel API output Keychain explanation"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(NSLocalizedString(
                "201 means sent. 404 is an unknown or revoked link, 413 a file too large for the destination, 415 a refused format; a failed upload keeps the original file.",
                comment: "Information panel API output status explanation"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
