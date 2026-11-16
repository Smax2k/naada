import Foundation

/// Erreurs typées de la copie d'un enregistrement. Aucune ne touche à
/// l'original : une copie qui échoue laisse le fichier source intact et toute
/// destination existante inchangée.
public enum RecordingCopyError: Error, Equatable, Sendable {
    /// La source a disparu ou n'est pas un fichier.
    case sourceMissing
    /// La destination choisie est un dossier.
    case destinationIsDirectory
    /// L'écriture a échoué ; le motif vient du système, sans chemin sensible.
    case writeFailed(String)

    /// Message destiné à l'interface. La clé anglaise est traduite par
    /// `packaging/en.lproj` et `packaging/fr.lproj`.
    public var message: String {
        switch self {
        case .sourceMissing:
            return NSLocalizedString(
                "The recorded file is no longer available.",
                bundle: .main,
                comment: "Save copy: missing source file"
            )
        case .destinationIsDirectory:
            return NSLocalizedString(
                "The destination is a folder, not a file.",
                bundle: .main,
                comment: "Save copy: destination is a directory"
            )
        case let .writeFailed(reason):
            return String(
                format: NSLocalizedString(
                    "The copy could not be saved: %@",
                    bundle: .main,
                    comment: "Save copy: write failure"
                ),
                reason
            )
        }
    }
}

/// Copie d'un enregistrement vers un emplacement choisi par l'utilisateur.
///
/// Le fichier d'origine n'est jamais déplacé ni supprimé : seule une copie est
/// écrite. L'écriture passe par un fichier temporaire voisin de la destination,
/// puis par un renommage (ou un remplacement atomique quand la destination
/// existe déjà). Une copie interrompue ne tronque donc jamais une destination
/// existante.
public enum RecordingCopy {
    /// Copie `source` vers `destination` et retourne la destination écrite.
    ///
    /// La confirmation d'écrasement relève de l'appelant : ici, remplacer une
    /// destination existante n'est fait qu'après une copie complète réussie.
    @discardableResult
    public static func copy(
        _ source: URL,
        to destination: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        var sourceIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &sourceIsDirectory),
              !sourceIsDirectory.boolValue
        else {
            throw RecordingCopyError.sourceMissing
        }

        var destinationIsDirectory: ObjCBool = false
        let destinationExists = fileManager.fileExists(
            atPath: destination.path,
            isDirectory: &destinationIsDirectory
        )
        if destinationExists, destinationIsDirectory.boolValue {
            throw RecordingCopyError.destinationIsDirectory
        }

        let temporary = destination
            .deletingLastPathComponent()
            .appendingPathComponent(
                ".naada-copy-\(UUID().uuidString).tmp",
                isDirectory: false
            )

        do {
            try fileManager.copyItem(at: source, to: temporary)
            if destinationExists {
                _ = try fileManager.replaceItemAt(
                    destination,
                    withItemAt: temporary,
                    backupItemName: nil,
                    options: []
                )
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            // Le temporaire voisin ne doit jamais rester derrière un échec.
            try? fileManager.removeItem(at: temporary)
            throw RecordingCopyError.writeFailed(error.localizedDescription)
        }

        return destination
    }

    /// Dossier proposé par le panneau d'enregistrement : le dernier dossier de
    /// sortie choisi s'il existe encore, sinon Musique, sinon Téléchargements.
    public static func preferredSaveDirectory(
        chosenFolder: URL?,
        musicDirectory: URL?,
        downloadsDirectory: URL?,
        fileManager: FileManager = .default
    ) -> URL? {
        for candidate in [chosenFolder, musicDirectory, downloadsDirectory]
            .compactMap({ $0 }) {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(
                atPath: candidate.path,
                isDirectory: &isDirectory
            ), isDirectory.boolValue
            else {
                continue
            }
            return candidate
        }
        return nil
    }
}
