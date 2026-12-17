import Foundation

/// Sortie API d'un preset : l'URL de réception peut contenir un jeton, elle
/// n'est donc jamais écrite dans le JSON des presets. Un élément de Trousseau
/// par preset la conserve, dérivé de son identifiant.
public enum PresetAPIOutput {
    public static let accountPrefix = "preset-"

    /// Compte Trousseau du preset : même service que la sortie API courante,
    /// compte distinct par preset.
    public static func account(for presetID: UUID) -> String {
        accountPrefix + presetID.uuidString.lowercased()
    }

    /// Hôte seul, pour l'affichage : jamais le chemin, la requête ni le jeton.
    public static func host(in urlText: String) -> String? {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return host
    }
}

/// Élément de Trousseau d'un preset. Vide veut dire absent : aucun secret
/// n'est conservé et le preset ne prétend pas porter de sortie API.
public final class PresetAPIOutputStore {
    private let secrets: SecretStore

    public init(secrets: SecretStore = KeychainSecretStore()) {
        self.secrets = secrets
    }

    public func urlText(for presetID: UUID) throws -> String? {
        let account = PresetAPIOutput.account(for: presetID)
        guard let text = try secrets.secret(for: account) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func setURLText(_ text: String?, for presetID: UUID) throws {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try secrets.setSecret(
            trimmed.isEmpty ? nil : trimmed,
            for: PresetAPIOutput.account(for: presetID)
        )
    }

    public func removeURL(for presetID: UUID) throws {
        try setURLText(nil, for: presetID)
    }
}

/// Échec de la sortie API d'un preset, sans jamais porter l'URL elle-même.
public enum PresetAPIOutputFailure: Error, Equatable, Sendable {
    /// Le Trousseau a refusé la lecture, l'écriture ou la suppression.
    case keychain
    /// Le preset annonce une sortie API que le Trousseau ne rend plus.
    case missing
}

/// Résultat d'une application : les réglages visibles, et la sortie API à
/// installer seulement si le preset en porte une.
public struct PresetApplication: Equatable, Sendable {
    public let configuration: RecordingConfiguration
    /// URL relue du Trousseau, ou `nil` pour conserver la sortie API courante.
    public let apiOutputURLText: String?
    /// Non nil seulement quand le preset annonce une sortie API indisponible.
    public let apiOutputFailure: PresetAPIOutputFailure?

    public init(
        configuration: RecordingConfiguration,
        apiOutputURLText: String? = nil,
        apiOutputFailure: PresetAPIOutputFailure? = nil
    ) {
        self.configuration = configuration
        self.apiOutputURLText = apiOutputURLText
        self.apiOutputFailure = apiOutputFailure
    }
}

/// Assemble les presets et leurs sorties API : la liste reste dans
/// `UserDefaults`, les URL dans le Trousseau. Aucune URL n'est écrite dans le
/// JSON ; le preset ne porte que `hasAPIOutput`.
public final class RecordingPresetLibrary {
    private let presetStore: RecordingPresetStore
    private let apiOutputs: PresetAPIOutputStore

    public init(
        presetStore: RecordingPresetStore = RecordingPresetStore(),
        apiOutputs: PresetAPIOutputStore = PresetAPIOutputStore()
    ) {
        self.presetStore = presetStore
        self.apiOutputs = apiOutputs
    }

    public func load() -> [RecordingPreset] {
        presetStore.load()
    }

    /// Crée un preset. L'URL courante n'est reprise que si elle est non vide
    /// et valide ; une URL invalide laisse simplement `hasAPIOutput` à faux.
    ///
    /// Si le Trousseau refuse l'écriture, le preset est retiré et l'erreur est
    /// relancée : aucun preset ne doit prétendre contenir une sortie API
    /// absente.
    public func create(
        name: String,
        source: RememberedSource? = nil,
        microphone: MicrophoneChoice = .none,
        title: String,
        folderPath: String?,
        apiOutputURLText: String,
        audioFormat: RecordingAudioFormat = .standardCapture
    ) throws -> RecordingPreset? {
        guard let preset = presetStore.create(
            name: name,
            source: source,
            microphone: microphone,
            title: title,
            folderPath: folderPath,
            audioFormat: audioFormat
        ) else {
            return nil
        }

        guard let validURL = Self.validURLText(apiOutputURLText) else {
            return preset
        }

        do {
            try apiOutputs.setURLText(validURL, for: preset.id)
        } catch {
            presetStore.delete(id: preset.id)
            throw PresetAPIOutputFailure.keychain
        }

        var flagged = preset
        flagged.hasAPIOutput = true
        guard let updated = presetStore.update(flagged) else {
            try? apiOutputs.removeURL(for: preset.id)
            presetStore.delete(id: preset.id)
            throw PresetAPIOutputFailure.keychain
        }
        return updated
    }

    /// Applique un preset à la configuration courante. La sortie API n'est
    /// remplacée que si le preset en porte une ; sinon la valeur courante est
    /// conservée, comme le dossier absent.
    public func application(
        of preset: RecordingPreset,
        to current: RecordingConfiguration
    ) -> PresetApplication {
        let configuration = preset.applied(to: current)
        guard preset.hasAPIOutput else {
            return PresetApplication(configuration: configuration)
        }

        do {
            guard let text = try apiOutputs.urlText(for: preset.id) else {
                return PresetApplication(
                    configuration: configuration,
                    apiOutputFailure: .missing
                )
            }
            return PresetApplication(
                configuration: configuration,
                apiOutputURLText: text
            )
        } catch {
            return PresetApplication(
                configuration: configuration,
                apiOutputFailure: .keychain
            )
        }
    }

    /// Remplace les champs du preset et aligne son élément Trousseau sur la
    /// sortie API courante : enregistrée si elle est valide, retirée sinon.
    public func update(
        _ preset: RecordingPreset,
        apiOutputURLText: String
    ) throws -> RecordingPreset? {
        var updated = preset
        if let validURL = Self.validURLText(apiOutputURLText) {
            do {
                try apiOutputs.setURLText(validURL, for: preset.id)
            } catch {
                throw PresetAPIOutputFailure.keychain
            }
            updated.hasAPIOutput = true
        } else {
            do {
                try apiOutputs.removeURL(for: preset.id)
            } catch {
                throw PresetAPIOutputFailure.keychain
            }
            updated.hasAPIOutput = false
        }

        return presetStore.update(updated)
    }

    /// Renomme le preset sans toucher à son élément Trousseau.
    @discardableResult
    public func rename(id: UUID, to name: String) -> RecordingPreset? {
        presetStore.rename(id: id, to: name)
    }

    /// Remplace la programmation du preset sans toucher à son élément Trousseau.
    @discardableResult
    public func setSchedule(_ schedule: RecordingSchedule?, id: UUID) -> RecordingPreset? {
        presetStore.setSchedule(schedule, id: id)
    }

    /// Supprime le preset et son élément Trousseau. Un échec de suppression
    /// du secret laisse le preset en place : aucun élément orphelin n'est
    /// créé, et l'utilisateur peut réessayer.
    public func delete(id: UUID) throws -> Bool {
        do {
            try apiOutputs.removeURL(for: id)
        } catch {
            throw PresetAPIOutputFailure.keychain
        }
        return presetStore.delete(id: id)
    }

    /// Hôtes affichables des presets qui portent une sortie API. Un secret
    /// introuvable ou illisible est simplement absent : l'interface ne montre
    /// jamais d'URL ni de jeton.
    public func apiOutputHosts() -> [UUID: String] {
        var hosts: [UUID: String] = [:]
        for preset in presetStore.load() where preset.hasAPIOutput {
            guard let text = try? apiOutputs.urlText(for: preset.id),
                  let host = PresetAPIOutput.host(in: text)
            else {
                continue
            }
            hosts[preset.id] = host
        }
        return hosts
    }

    private static func validURLText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              (try? RemoteUploadEndpoint.validate(trimmed)) != nil
        else {
            return nil
        }
        return trimmed
    }
}
