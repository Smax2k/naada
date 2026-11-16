import Foundation

/// Garde-fou avant un nouvel enregistrement : un fichier écrit dans le dossier
/// de travail et jamais envoyé ni copié ne doit pas devenir inaccessible en
/// silence. La décision est pure : elle ne lit que des URL et l'existence du
/// fichier, sans interface ni capture.
public enum RecordingStartGuard {
    /// Vrai quand il faut demander à l'utilisateur avant de démarrer.
    ///
    /// Trois conditions ensemble : le fichier est encore dans le dossier de
    /// travail, il n'existe nulle part ailleurs, et il est toujours sur disque.
    /// Un fichier du dossier choisi par l'utilisateur, un fichier déjà envoyé
    /// ou copié, ou un fichier disparu ne déclenchent aucune alerte.
    public static func needsUnsavedConfirmation(
        outputURL: URL?,
        workspace: URL?,
        existsElsewhere: Bool,
        fileManager: FileManager = .default
    ) -> Bool {
        guard !existsElsewhere,
              let outputURL,
              let workspace,
              RemoteUploadWorkspace.contains(outputURL, in: workspace),
              fileManager.fileExists(atPath: outputURL.path)
        else {
            return false
        }
        return true
    }
}
