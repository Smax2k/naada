import Foundation
import Security

/// Petit contrat de stockage de secret, pour que le réglage de sortie API
/// soit testable sans toucher au vrai Trousseau.
public protocol SecretStore {
    func secret(for account: String) throws -> String?
    func setSecret(_ value: String?, for account: String) throws
}

public struct SecretStoreError: Error, Equatable, Sendable {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }
}

/// Mot de passe générique du Trousseau macOS. L'URL de réception contient un
/// jeton : elle n'est écrite ni dans `UserDefaults`, ni dans un preset, ni dans
/// un journal.
public final class KeychainSecretStore: SecretStore {
    public static let service = "com.naada.recorder.remote-upload"

    private let service: String

    public init(service: String = KeychainSecretStore.service) {
        self.service = service
    }

    public func secret(for account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data,
                  let text = String(data: data, encoding: .utf8)
            else {
                throw SecretStoreError(status: errSecDecode)
            }
            return text
        case errSecItemNotFound:
            return nil
        default:
            throw SecretStoreError(status: status)
        }
    }

    public func setSecret(_ value: String?, for account: String) throws {
        guard let value else {
            try deleteSecret(for: account)
            return
        }

        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )

        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] =
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SecretStoreError(status: addStatus)
            }
        default:
            throw SecretStoreError(status: updateStatus)
        }
    }

    private func deleteSecret(for account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError(status: status)
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

/// Réglage « sortie API » : un seul secret, l'URL complète. Vide veut dire
/// désactivé et efface l'élément du Trousseau.
public final class RemoteUploadSettingsStore {
    public static let account = "reception-url"

    private let secrets: SecretStore

    public init(secrets: SecretStore = KeychainSecretStore()) {
        self.secrets = secrets
    }

    public func loadURLText() throws -> String {
        try secrets.secret(for: Self.account) ?? ""
    }

    public func saveURLText(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try secrets.setSecret(trimmed.isEmpty ? nil : trimmed, for: Self.account)
    }
}
