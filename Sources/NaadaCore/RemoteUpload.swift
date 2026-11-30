import Foundation

/// Sortie API : envoi du MP3 finalisé vers l'URL de réception.
///
/// Toute la logique ci-dessous est pure : elle ne lit aucun fichier, n'ouvre
/// aucune connexion et ne touche ni au Trousseau ni aux préférences. Le
/// service réseau et le stockage vivent ailleurs, ce qui rend cette partie
/// testable sans réseau ni capture.

/// Erreurs typées de la sortie API. Aucune ne contient l'URL ni son jeton :
/// elle peut donc être affichée sans exposer le secret.
public enum RemoteUploadError: Error, Equatable, Sendable {
    case emptyURL
    case malformedURL
    case insecureScheme
    case missingHost
    case missingFile
    case invalidResponse
    case invalidLink
    case fileTooLarge
    case unsupportedFormat
    case unexpectedStatus(Int)
    case transport

    /// Message destiné à l'interface. La clé anglaise est traduite par
    /// `packaging/en.lproj` et `packaging/fr.lproj`.
    public var message: String {
        switch self {
        case .emptyURL:
            return NSLocalizedString(
                "No reception URL is set.",
                bundle: .main,
                comment: "API output without URL"
            )
        case .malformedURL:
            return NSLocalizedString(
                "Invalid reception URL.",
                bundle: .main,
                comment: "API output malformed URL"
            )
        case .insecureScheme:
            return NSLocalizedString(
                "The reception URL must use https.",
                bundle: .main,
                comment: "API output non-https URL"
            )
        case .missingHost:
            return NSLocalizedString(
                "The reception URL has no host.",
                bundle: .main,
                comment: "API output URL without host"
            )
        case .missingFile:
            return NSLocalizedString(
                "The output MP3 file is no longer available.",
                bundle: .main,
                comment: "Missing MP3 output file"
            )
        case .invalidResponse:
            return NSLocalizedString(
                "The server did not return a valid response.",
                bundle: .main,
                comment: "API output invalid response"
            )
        case .invalidLink:
            return NSLocalizedString(
                "This link is unknown or was revoked.",
                bundle: .main,
                comment: "API output 404"
            )
        case .fileTooLarge:
            return NSLocalizedString(
                "The file is too large for this destination. Send a smaller copy.",
                bundle: .main,
                comment: "API output 413"
            )
        case .unsupportedFormat:
            return NSLocalizedString(
                "The server refused this file format.",
                bundle: .main,
                comment: "API output 415"
            )
        case let .unexpectedStatus(status):
            return String(
                format: NSLocalizedString(
                    "The server answered with an unexpected status (%ld).",
                    bundle: .main,
                    comment: "API output unexpected HTTP status"
                ),
                status
            )
        case .transport:
            return NSLocalizedString(
                "The upload could not be completed.",
                bundle: .main,
                comment: "API output network failure"
            )
        }
    }
}

/// Validation de l'adresse de réception : `https` obligatoire, sauf `http`
/// sur la machine locale pour les tests ; hôte non vide.
public enum RemoteUploadEndpoint {
    public static let multipartPartBytes = 16 * 1024 * 1024

    /// The public ingress for Les Amis de la Ligerie rejects bodies over 100 MB
    /// at the edge, before the audio Worker can apply its own limit.
    public static func maximumUploadBytes(for endpoint: URL) -> Int64? {
        guard endpoint.scheme?.lowercased() == "https",
              endpoint.host?.lowercased() == "amisdelaligerie.fr",
              endpoint.path.hasPrefix("/api/audios/ingest/") else { return nil }
        return 100_000_000
    }

    public static func requiresMultipart(_ bytes: Int64, for endpoint: URL) -> Bool {
        guard let limit = maximumUploadBytes(for: endpoint) else { return false }
        return bytes > limit
    }

    public static func validate(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RemoteUploadError.emptyURL
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            throw RemoteUploadError.malformedURL
        }

        switch scheme {
        case "https":
            break
        case "http":
            guard let host = url.host?.lowercased(),
                  host == "localhost" || host == "127.0.0.1"
            else {
                throw RemoteUploadError.insecureScheme
            }
        default:
            throw RemoteUploadError.insecureScheme
        }

        guard let host = url.host, !host.isEmpty else {
            throw RemoteUploadError.missingHost
        }
        return url
    }
}

/// Dossier de travail temporaire utilisé quand aucun dossier de sortie n'est
/// choisi : l'enregistrement y est écrit et reste récupérable. Un fichier n'y
/// est supprimé que s'il existe déjà ailleurs (envoi réussi ou copie
/// enregistrée) et seulement au démarrage de l'enregistrement suivant. Un
/// fichier hors de ce dossier n'est jamais supprimé par ce chemin.
public enum RemoteUploadWorkspace {
    /// Sous-dossier des caches de l'utilisateur, nommé d'après le bundle id.
    /// Vide en entrée, le nom de repli `Naada` évite un dossier de caches
    /// racine.
    public static func folder(
        in cachesDirectory: URL,
        bundleIdentifier: String?
    ) -> URL {
        let trimmed = bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmed.isEmpty ? "Naada" : trimmed
        return cachesDirectory.appendingPathComponent(name, isDirectory: true)
    }

    /// Vrai seulement pour un fichier contenu dans le dossier de travail :
    /// le dossier lui-même, un voisin ou un chemin choisi par l'utilisateur
    /// sont refusés.
    public static func contains(_ fileURL: URL, in folder: URL) -> Bool {
        let folderPath = folder.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        guard filePath != folderPath else { return false }
        let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        return filePath.hasPrefix(prefix)
    }

    /// Supprime un fichier seulement s'il appartient au dossier de travail.
    /// Retourne faux, sans rien toucher, pour tout autre chemin.
    @discardableResult
    public static func removeFile(
        _ fileURL: URL,
        in folder: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard contains(fileURL, in: folder) else { return false }
        do {
            try fileManager.removeItem(at: fileURL)
            return true
        } catch {
            return false
        }
    }

    /// Retire un fichier du dossier de travail seulement quand il existe déjà
    /// ailleurs : envoi réussi ou copie enregistrée par l'utilisateur. Un
    /// fichier jamais envoyé ni copié est conservé, et un chemin hors du
    /// dossier de travail est toujours refusé.
    @discardableResult
    public static func removeWhenRedundant(
        _ fileURL: URL?,
        in folder: URL?,
        existsElsewhere: Bool,
        fileManager: FileManager = .default
    ) -> Bool {
        guard existsElsewhere, let fileURL, let folder else { return false }
        return removeFile(fileURL, in: folder, fileManager: fileManager)
    }
}

/// Requête `PUT` construite à partir d'un fichier finalisé. Le corps n'est
/// jamais porté par la requête : le service envoie les octets du fichier en
/// streaming.
public struct RemoteUploadRequest: Equatable, Sendable {
    public let endpoint: URL
    public let title: String
    public let fileName: String
    public let durationSeconds: Int?
    public let fileURL: URL
    public let timeoutInterval: TimeInterval

    public init(
        endpoint: URL,
        title: String,
        fileName: String,
        durationSeconds: Int? = nil,
        fileURL: URL,
        timeoutInterval: TimeInterval = 600
    ) {
        self.endpoint = endpoint
        self.title = title
        self.fileName = fileName
        self.durationSeconds = durationSeconds
        self.fileURL = fileURL
        self.timeoutInterval = timeoutInterval
    }

    public func urlRequest() -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.timeoutInterval = timeoutInterval
        request.setValue("audio/mpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(
            Self.percentEncodedHeaderValue(title),
            forHTTPHeaderField: "X-Naada-Title"
        )
        request.setValue(
            Self.percentEncodedHeaderValue(fileName),
            forHTTPHeaderField: "X-Naada-Filename"
        )
        if let durationSeconds, durationSeconds >= 0 {
            request.setValue(
                String(durationSeconds),
                forHTTPHeaderField: "X-Naada-Duration"
            )
        }
        return request
    }

    /// Encodage percent UTF-8 restreint aux caractères non réservés RFC 3986 :
    /// un titre accentué, une espace ou un « / » ne cassent jamais l'en-tête.
    /// La forme Unicode est normalisée en NFC, car un nom de fichier lu depuis
    /// le disque peut arriver décomposé (NFD) sur APFS.
    public static func percentEncodedHeaderValue(_ value: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let normalized = value.precomposedStringWithCanonicalMapping
        return normalized.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// Lecture du contrat de réponse : seul `201` vaut succès ; les codes connus
/// deviennent des erreurs typées, tout le reste une erreur générique.
public enum RemoteUploadResponse {
    public static func error(forStatus status: Int) -> RemoteUploadError? {
        switch status {
        case 201:
            return nil
        case 404:
            return .invalidLink
        case 413:
            return .fileTooLarge
        case 415:
            return .unsupportedFormat
        default:
            return .unexpectedStatus(status)
        }
    }
}

/// État publié de l'envoi. `uploading` porte toujours une fraction entre 0 et
/// 1 : `progress(_:)` borne la valeur reçue du réseau.
public enum UploadState: Equatable, Sendable {
    case idle
    case uploading(progress: Double)
    case succeeded
    case failed(RemoteUploadError)

    public static func progress(_ raw: Double) -> UploadState {
        .uploading(progress: min(1, max(0, raw)))
    }

    public var isUploading: Bool {
        if case .uploading = self {
            return true
        }
        return false
    }

    public var fraction: Double? {
        if case let .uploading(progress) = self {
            return progress
        }
        return nil
    }
}
