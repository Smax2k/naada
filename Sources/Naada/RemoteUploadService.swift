import Foundation
import NaadaCore

/// Envoi du MP3 finalisé vers l'URL de réception.
///
/// `URLSession.upload(for:fromFile:)` lit le fichier par morceaux : le MP3
/// n'est jamais chargé en mémoire, et il n'est ni déplacé ni supprimé — le
/// dossier de sortie reste la seule copie de référence. L'URL, qui contient
/// un jeton, n'est jamais écrite dans un journal.
final class RemoteUploadService: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = RemoteUploadService.makeSession()) {
        self.session = session
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 600
        return URLSession(configuration: configuration)
    }

    /// Envoie le fichier et rapporte la fraction transmise. Le succès est le
    /// seul `201` ; chaque autre réponse devient une `RemoteUploadError`.
    func upload(
        _ request: RemoteUploadRequest,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard FileManager.default.fileExists(atPath: request.fileURL.path) else {
            throw RemoteUploadError.missingFile
        }

        let totalBytes = Int64(
            (try? request.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        )
        let delegate = UploadProgressDelegate(
            totalBytes: totalBytes,
            onProgress: onProgress
        )

        do {
            let (_, response) = try await session.upload(
                for: request.urlRequest(),
                fromFile: request.fileURL,
                delegate: delegate
            )
            guard let http = response as? HTTPURLResponse else {
                throw RemoteUploadError.invalidResponse
            }
            if let error = RemoteUploadResponse.error(forStatus: http.statusCode) {
                throw error
            }
            onProgress(1)
        } catch let error as RemoteUploadError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            // Message générique volontaire : le texte de l'erreur réseau peut
            // citer l'URL, donc le jeton.
            throw RemoteUploadError.transport
        }
    }
}

/// Reçoit l'avancement de l'envoi depuis la file d'URLSession.
private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let totalBytes: Int64
    private let onProgress: @Sendable (Double) -> Void

    init(totalBytes: Int64, onProgress: @escaping @Sendable (Double) -> Void) {
        self.totalBytes = totalBytes
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let expected = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : totalBytes
        guard expected > 0 else { return }
        onProgress(min(1, max(0, Double(totalBytesSent) / Double(expected))))
    }
}
