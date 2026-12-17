import AppKit
import Foundation
import NaadaCore
import UniformTypeIdentifiers

@MainActor
final class RecorderViewModel: ObservableObject {
    static let shared = RecorderViewModel()

    @Published private(set) var applications: [SourceApplication] = []
    @Published var selectedApplicationID: RememberedSource? {
        didSet {
            guard !isRestoringSettings else { return }

            settings.rememberedSource = selectedApplicationID
            applications.removeAll {
                !$0.isRunning && $0.rememberedSource != selectedApplicationID
            }

            suggestTitleFromSources()
        }
    }

    /// Entrées de microphone proposées, y compris un micro mémorisé absent.
    @Published private(set) var microphones: [MicrophoneOption] = []
    @Published private(set) var defaultMicrophoneName: String?
    /// Vrai quand macOS expose une entrée par défaut, même sans nom lisible.
    @Published private(set) var hasDefaultMicrophone = false

    @Published var selectedMicrophone: MicrophoneChoice = .none {
        didSet {
            guard !isRestoringSettings else { return }

            settings.rememberedMicrophone = selectedMicrophone
            refreshMicrophones()
            suggestTitleFromSources()
        }
    }

    @Published var audioFormat: RecordingAudioFormat = .standardCapture {
        didSet {
            guard !isRestoringSettings else { return }
            settings.audioFormat = audioFormat
        }
    }

    @Published var sessionTitle: String = "" {
        didSet {
            guard !isRestoringSettings else { return }
            settings.sessionTitle = sessionTitle
        }
    }
    /// URL de réception de la sortie API. Vide veut dire désactivé ; le texte
    /// complet, qui contient un jeton, n'est écrit que dans le Trousseau.
    @Published var apiOutputURLText: String = "" {
        didSet {
            guard !isRestoringSettings else { return }
            persistApiOutputURL()
        }
    }
    @Published private(set) var uploadState: UploadState = .idle
    @Published var outputFolder: URL? {
        didSet {
            if let outputFolder {
                UserDefaults.standard.set(outputFolder.path, forKey: Self.outputFolderKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.outputFolderKey)
            }
        }
    }
    @Published private(set) var session = RecordingSession()
    @Published private(set) var now = Date()
    @Published private(set) var lastOutputURL: URL?
    /// Vrai quand le dernier fichier a été écrit dans le dossier de travail
    /// temporaire, faute de dossier choisi. Seul ce fichier peut être supprimé,
    /// et seulement au démarrage de l'enregistrement suivant ; jamais un
    /// fichier du dossier de l'utilisateur.
    @Published private(set) var lastOutputWasTemporary = false
    /// Vrai quand le dernier fichier existe déjà ailleurs : envoi réussi ou
    /// copie enregistrée par l'utilisateur. Sans cette preuve, le fichier du
    /// dossier de travail est toujours conservé.
    @Published private(set) var lastOutputExistsElsewhere = false
    /// Dernière copie enregistrée par l'utilisateur. La carte la nomme et son
    /// bouton Finder la vise.
    @Published private(set) var savedCopyURL: URL?
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var presets: [RecordingPreset] = [] {
        didSet { refreshScheduling() }
    }
    @Published var errorMessage: String?
    /// Enregistrement lancé par une programmation : son preset et son heure
    /// d'arrêt. Seul celui-ci est arrêté automatiquement ; une capture lancée
    /// à la main ne l'est jamais.
    @Published private(set) var scheduledRecording: ActiveScheduledRecording?
    /// Prochain démarrage programmé, pour l'indication de la fenêtre.
    @Published private(set) var nextScheduledStart: UpcomingScheduledRecording?

    private static let outputFolderKey = SessionSettingsStore.outputFolderPathKey

    private let settings: SessionSettingsStore
    private let presetLibrary: RecordingPresetLibrary
    private let apiOutputStore: RemoteUploadSettingsStore
    private let uploadService: RemoteUploadService
    private var isRestoringSettings = false
    private var ticker: Timer?
    private var engine: AudioCaptureEngine?
    private var sessionToken: UUID?
    private var uploadTask: Task<Void, Never>?
    private var uploadToken: UUID?
    /// Durée de la dernière capture finalisée, en secondes entières, pour
    /// l'en-tête `X-Naada-Duration`. Absente si la durée n'est pas connue.
    private var lastRecordingDuration: Int?
    /// Dossier de travail réellement utilisé pour la dernière capture, quand
    /// aucun dossier n'était choisi. Sert de frontière à la suppression.
    private var lastTemporaryOutputFolder: URL?
    private var lastSuggestedTitle = ""
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Vrai dès le premier buffer non vide : la phase « enregistrement » ne
    /// s'affiche qu'après une réception réelle, jamais sur le seul démarrage
    /// matériel.
    private var hasReceivedAudio = false
    private var waitingForAudioTask: Task<Void, Never>?
    private var waitingWarningMessage: String?
    private let scheduleLog: ScheduledOccurrenceLog
    private let schedulesEnabled: Bool
    private var scheduleTimer: Timer?
    /// Tient App Nap à distance tant qu'une programmation est armée : sans
    /// cela, macOS peut retarder de plusieurs minutes le minuteur d'une
    /// fenêtre cachée. La veille du Mac, elle, n'est jamais empêchée.
    private var scheduleActivity: NSObjectProtocol?
    /// Séance attendue mais pas encore démarrée (application source pas
    /// encore ouverte, par exemple) : le preset est déjà appliqué, le
    /// démarrage est retenté à chaque passage jusqu'à l'heure d'arrêt.
    private var pendingScheduledStart: ScheduledRecordingPlanner.Due?
    private var pendingScheduledMessage: String?

    private static let scheduleCheckInterval: TimeInterval = 5

    /// Délai borné avant d'expliquer qu'aucun son n'arrive. Ce n'est pas un
    /// arrêt automatique : l'utilisateur peut encore lancer la lecture.
    private static let firstAudioTimeout: TimeInterval = 8

    init(
        settings: SessionSettingsStore = SessionSettingsStore(),
        presetStore: RecordingPresetStore = RecordingPresetStore(),
        presetAPIOutputStore: PresetAPIOutputStore = PresetAPIOutputStore(),
        apiOutputStore: RemoteUploadSettingsStore = RemoteUploadSettingsStore(),
        uploadService: RemoteUploadService = RemoteUploadService(),
        scheduleLog: ScheduledOccurrenceLog = ScheduledOccurrenceLog(),
        observesWorkspace: Bool = true,
        runsSchedules: Bool = true
    ) {
        self.settings = settings
        self.scheduleLog = scheduleLog
        self.schedulesEnabled = runsSchedules
        self.presetLibrary = RecordingPresetLibrary(
            presetStore: presetStore,
            apiOutputs: presetAPIOutputStore
        )
        self.apiOutputStore = apiOutputStore
        self.uploadService = uploadService
        restoreOutputFolder()

        // La source et le titre restaurés sont posés avant la première liste
        // d'applications : la sélection retrouvée ne doit pas déclencher la
        // suggestion de titre.
        isRestoringSettings = true
        let restored = settings.restore()
        selectedApplicationID = restored.rememberedSource
        selectedMicrophone = restored.microphone
        sessionTitle = restored.title
        audioFormat = settings.audioFormat
        apiOutputURLText = (try? apiOutputStore.loadURLText()) ?? ""
        refreshApplications()
        refreshMicrophones()
        isRestoringSettings = false

        // Une première utilisation n'écrit rien : la liste vide ne remplace ni
        // la source, ni le titre, ni le dossier restaurés ci-dessus.
        presets = presetLibrary.load()

        if observesWorkspace {
            observeWorkspace()
        }
        // Les observateurs de propriété ne jouent pas dans l'initialiseur.
        refreshScheduling()
    }

    deinit {
        ticker?.invalidate()
        scheduleTimer?.invalidate()
        if let scheduleActivity {
            ProcessInfo.processInfo.endActivity(scheduleActivity)
        }
        waitingForAudioTask?.cancel()
        uploadTask?.cancel()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    var selectedApplication: SourceApplication? {
        guard let selectedApplicationID else { return nil }
        return applications.first { $0.rememberedSource == selectedApplicationID }
    }

    /// La source ne peut être capturée que si un processus vivant correspond
    /// à l'identité mémorisée. Une source absente reste sélectionnée et
    /// visible, mais ne démarre rien.
    var selectedLiveApplication: SourceApplication? {
        guard let application = selectedApplication, application.isRunning else {
            return nil
        }
        return application
    }

    /// Sources réellement choisies, sans effet de bord.
    var captureSelection: CaptureSourceSelection {
        CaptureSourceSelection(
            application: selectedApplicationID,
            microphone: selectedMicrophone
        )
    }

    /// Décision unique de démarrage : aucune source ou source manquante
    /// bloquent le bouton et sont nommées à l'écran. Aucune destination n'est
    /// exigée : sans dossier, l'enregistrement reste récupérable.
    var startDecision: CaptureStartDecision {
        captureSelection.startDecision(
            isApplicationAvailable: { source in
                self.applications.contains { application in
                    application.rememberedSource == source && application.isRunning
                }
            },
            isMicrophoneAvailable: { choice in
                self.isMicrophoneAvailable(choice)
            }
        )
    }

    /// Nom du microphone choisi, ou `nil` si aucun ne l'est.
    var selectedMicrophoneName: String? {
        switch selectedMicrophone {
        case .none:
            return nil
        case .systemDefault:
            return defaultMicrophoneName
                ?? NSLocalizedString("System default microphone", comment: "System default microphone choice")
        case let .selected(uid, name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? uid : trimmed
        }
    }

    /// Libellé du choix « système par défaut » dans le sélecteur.
    var systemDefaultMicrophoneLabel: String {
        guard let defaultMicrophoneName else {
            return NSLocalizedString("System default microphone", comment: "System default microphone choice")
        }
        return String(
            format: NSLocalizedString(
                "System default microphone (%@)",
                comment: "System default microphone with device name"
            ),
            defaultMicrophoneName
        )
    }

    var phase: RecorderPhase {
        // Un démarrage matériel réussi n'est pas encore une capture : tant
        // qu'aucun buffer non vide n'est arrivé, l'interface reste en
        // « préparation » et la jauge ne s'anime pas. L'arrêt reste possible
        // car `canStop` suit l'état de la session, pas cette phase affichée.
        if session.state == .recording, !hasReceivedAudio {
            return .preparing
        }
        return RecorderPhase(session.state)
    }

    var elapsedText: String {
        ElapsedFormatter.string(seconds: session.elapsed(at: now.timeIntervalSinceReferenceDate))
    }

    var canStart: Bool {
        !session.state.isBusy && startDecision == .allowed
    }

    var canStop: Bool {
        session.state.isRecording
    }

    /// La carte suit le dernier fichier finalisé. Un envoi réussi ne le retire
    /// plus : « Enregistrer sous… » et « Afficher dans le Finder » restent
    /// disponibles après l'envoi.
    var showsOutputCard: Bool {
        lastOutputURL != nil
    }

    /// Vrai quand le dernier fichier n'existe nulle part ailleurs que dans le
    /// dossier de travail : la carte le dit et met « Enregistrer sous… » en
    /// avant, sans jamais bloquer l'enregistrement suivant.
    var showsSaveCopyNotice: Bool {
        lastOutputURL != nil && lastOutputWasTemporary && !lastOutputExistsElsewhere
    }

    var isBusy: Bool {
        session.state.isBusy
    }

    /// Créer un preset exige au moins une source (application ou micro). Le
    /// dossier reste facultatif : sans lui, le preset n'effacera pas le dossier
    /// courant.
    var canSavePreset: Bool {
        !isBusy && captureSelection.hasAnySource
    }

    var currentConfiguration: RecordingConfiguration {
        RecordingConfiguration(
            source: selectedApplicationID,
            microphone: selectedMicrophone,
            title: sessionTitle,
            folderPath: outputFolder?.path,
            audioFormat: audioFormat
        )
    }

    func refreshApplications() {
        applications = RunningApplicationCatalog.list(
            remembering: selectedApplicationID
        )
    }

    /// Relit les entrées audio sans ouvrir de flux, sans démarrer aucune
    /// capture et sans demander de permission.
    func refreshMicrophones() {
        defaultMicrophoneName = MicrophoneCatalog.defaultInputDeviceName()
        hasDefaultMicrophone = MicrophoneCatalog.hasDefaultInputDevice()

        var options = MicrophoneCatalog.devices().map {
            MicrophoneOption(choice: $0.choice, name: $0.name, isAvailable: true)
        }

        // Un microphone mémorisé absent reste visible et désigné : il ne doit
        // jamais disparaître en silence au profit du micro système.
        if case let .selected(uid, name) = selectedMicrophone,
           !options.contains(where: { $0.choice == selectedMicrophone }) {
            // Un micro renommé garde le même UID : son nom actuel remplace le
            // nom mémorisé, sans faire croire à une seconde entrée.
            let current = options.first { $0.choice.microphoneUID == uid }
            options.append(
                MicrophoneOption(
                    choice: selectedMicrophone,
                    name: current?.name
                        ?? (name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? uid : name),
                    isAvailable: current?.isAvailable ?? false
                )
            )
        }

        microphones = options.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order == .orderedSame {
                return Self.microphoneSortKey(lhs.choice) < Self.microphoneSortKey(rhs.choice)
            }
            return order == .orderedAscending
        }
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = NSLocalizedString("Choose", comment: "Open panel choose button")
        panel.message = NSLocalizedString(
            "Destination folder for MP3 recordings",
            comment: "Open panel message"
        )
        panel.directoryURL = outputFolder

        guard panel.runModal() == .OK, let url = panel.url else { return }
        outputFolder = url
    }

    /// Efface seulement le choix de dossier : `outputFolder = nil` retire la
    /// clé mémorisée, et aucun fichier ni dossier n'est supprimé sur disque.
    func clearOutputFolder() {
        guard !isBusy else { return }
        outputFolder = nil
    }

    // MARK: - Presets

    /// Enregistre la configuration courante sous un nom. Un dossier absent
    /// reste absent du preset, sans jamais modifier le dossier hors preset.
    /// La sortie API courante n'est reprise que si elle est valide ; elle part
    /// au Trousseau, jamais dans le JSON du preset.
    @discardableResult
    func createPreset(named name: String) -> RecordingPreset? {
        guard canSavePreset else { return nil }

        do {
            guard let preset = try presetLibrary.create(
                name: name,
                source: selectedApplicationID,
                microphone: selectedMicrophone,
                title: sessionTitle,
                folderPath: outputFolder?.path,
                apiOutputURLText: apiOutputURLText,
                audioFormat: audioFormat
            ) else {
                presets = presetLibrary.load()
                return nil
            }
            presets = presetLibrary.load()
            return preset
        } catch {
            presets = presetLibrary.load()
            errorMessage = NSLocalizedString(
                "The API output could not be saved in the Keychain, so the preset was not created.",
                comment: "Preset creation Keychain failure"
            )
            return nil
        }
    }

    /// Applique un preset aux réglages visibles. Une source fermée ou un
    /// micro absent restent sélectionnés et visibles ; aucun enregistrement
    /// ne démarre.
    ///
    /// La sortie API du preset remplace la courante seulement si le preset en
    /// porte une et que le Trousseau la rend. Sinon la sortie API courante est
    /// conservée, comme le dossier absent, et un message explique pourquoi
    /// sans jamais afficher l'URL.
    func applyPreset(_ preset: RecordingPreset) {
        guard !isBusy else { return }

        let application = presetLibrary.application(of: preset, to: currentConfiguration)
        let applied = application.configuration
        selectedApplicationID = applied.source
        refreshApplications()
        selectedMicrophone = applied.microphone
        sessionTitle = applied.title
        audioFormat = applied.audioFormat

        if let folderPath = applied.folderPath,
           folderPath != outputFolder?.path {
            outputFolder = URL(fileURLWithPath: folderPath, isDirectory: true)
        }

        if let apiOutput = application.apiOutputURLText {
            apiOutputURLText = apiOutput
        } else if let failure = application.apiOutputFailure {
            errorMessage = Self.apiOutputFailureMessage(for: failure)
        }
    }

    @discardableResult
    func renamePreset(id: UUID, to name: String) -> Bool {
        guard !isBusy, presetLibrary.rename(id: id, to: name) != nil else {
            return false
        }
        presets = presetLibrary.load()
        return true
    }

    /// Remplace les champs du preset par la configuration courante, en
    /// conservant son nom et son identifiant. Son élément Trousseau suit la
    /// sortie API courante : enregistré si elle est valide, retiré sinon.
    @discardableResult
    func updatePreset(id: UUID) -> Bool {
        guard !isBusy,
              captureSelection.hasAnySource,
              var updated = presets.first(where: { $0.id == id })
        else {
            return false
        }

        updated.source = selectedApplicationID
        updated.microphone = selectedMicrophone
        updated.title = sessionTitle
        updated.folderPath = outputFolder?.path
        updated.audioFormat = audioFormat

        do {
            guard try presetLibrary.update(
                updated,
                apiOutputURLText: apiOutputURLText
            ) != nil else {
                return false
            }
            presets = presetLibrary.load()
            return true
        } catch {
            errorMessage = NSLocalizedString(
                "The preset's API output could not be saved in the Keychain. The preset was not updated.",
                comment: "Preset update Keychain failure"
            )
            return false
        }
    }

    /// Supprime le preset et son élément Trousseau. L'ancienne sortie API
    /// courante (`reception-url`) reste intacte.
    @discardableResult
    func deletePreset(id: UUID) -> Bool {
        guard !isBusy else { return false }

        do {
            guard try presetLibrary.delete(id: id) else { return false }
            presets = presetLibrary.load()
            return true
        } catch {
            presets = presetLibrary.load()
            errorMessage = NSLocalizedString(
                "The preset's API output could not be removed from the Keychain, so the preset was kept.",
                comment: "Preset deletion Keychain failure"
            )
            return false
        }
    }

    /// Hôtes de sortie API des presets, relus du Trousseau pour l'affichage.
    var presetAPIOutputHosts: [UUID: String] {
        presetLibrary.apiOutputHosts()
    }

    // MARK: - Programmation

    /// Enregistre ou retire la programmation d'un preset. Rien ne démarre ici
    /// directement : le planificateur décide au passage suivant, qui suit
    /// immédiatement la mise à jour de la liste.
    @discardableResult
    func setSchedule(_ schedule: RecordingSchedule?, forPresetID id: UUID) -> Bool {
        guard presetLibrary.setSchedule(schedule, id: id) != nil else {
            return false
        }
        presets = presetLibrary.load()
        return true
    }

    /// Arme ou désarme le minuteur selon les programmations, puis évalue.
    private func refreshScheduling() {
        guard schedulesEnabled else { return }

        let armed = presets.contains { $0.schedule?.isArmed == true }
        if armed || scheduledRecording != nil {
            if scheduleTimer == nil {
                let timer = Timer(timeInterval: Self.scheduleCheckInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.evaluateSchedules()
                    }
                }
                timer.tolerance = 1
                RunLoop.main.add(timer, forMode: .common)
                scheduleTimer = timer
            }
            if scheduleActivity == nil {
                scheduleActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep],
                    reason: "Naada scheduled recordings"
                )
            }
        } else {
            scheduleTimer?.invalidate()
            scheduleTimer = nil
            if let scheduleActivity {
                ProcessInfo.processInfo.endActivity(scheduleActivity)
                self.scheduleActivity = nil
            }
        }

        evaluateSchedules()
    }

    /// Un passage du planificateur : arrêt de la séance programmée échue,
    /// puis démarrage de la séance due, s'il y en a une.
    private func evaluateSchedules(at date: Date = Date()) {
        guard schedulesEnabled else { return }

        if let active = scheduledRecording {
            if session.state.isRecording {
                if date >= active.stopDate {
                    stopRecording()
                }
            } else if !session.state.isBusy {
                // Échec ou arrêt inattendu : plus rien à arrêter.
                scheduledRecording = nil
            }
        }

        let due = ScheduledRecordingPlanner.dueOccurrences(
            presets: presets,
            at: date,
            isHandled: { [scheduleLog] id, occurrence in
                scheduleLog.contains(presetID: id, occurrence: occurrence)
            }
        )

        if let pending = pendingScheduledStart, !due.contains(pending) {
            // Heure d'arrêt passée ou programmation retirée avant le départ.
            clearPendingScheduledStart()
        }

        if session.state.isBusy {
            // Une capture occupe déjà Naada : la séance qui commence pendant
            // ce temps est sautée, jamais lancée après coup.
            for item in due {
                scheduleLog.record(presetID: item.presetID, occurrence: item.occurrence)
            }
            clearPendingScheduledStart()
            refreshNextScheduledStart(after: date)
            return
        }

        guard let target = pendingScheduledStart ?? due.first,
              let preset = presets.first(where: { $0.id == target.presetID })
        else {
            refreshNextScheduledStart(after: date)
            return
        }

        if pendingScheduledStart != target {
            applyPreset(preset)
            pendingScheduledStart = target
        }

        let decision = startDecision
        startRecording(confirmsUnsavedOutput: false)

        if session.state.isBusy {
            scheduleLog.record(presetID: target.presetID, occurrence: target.occurrence)
            pendingScheduledStart = nil
            pendingScheduledMessage = nil
            scheduledRecording = ActiveScheduledRecording(
                presetID: preset.id,
                presetName: preset.name,
                stopDate: target.occurrence.end
            )
        } else if decision == .allowed {
            // Les sources étaient là mais la capture n'a pas pu partir : le
            // message d'erreur est déjà affiché, la séance n'est pas retentée
            // en boucle.
            scheduleLog.record(presetID: target.presetID, occurrence: target.occurrence)
            pendingScheduledStart = nil
            pendingScheduledMessage = nil
        } else {
            let message = Self.scheduledWaitingMessage(presetName: preset.name, decision: decision)
            if pendingScheduledMessage != message {
                pendingScheduledMessage = message
                errorMessage = message
            }
        }

        refreshNextScheduledStart(after: date)
    }

    private func clearPendingScheduledStart() {
        pendingScheduledStart = nil
        if let message = pendingScheduledMessage, errorMessage == message {
            errorMessage = nil
        }
        pendingScheduledMessage = nil
    }

    private func refreshNextScheduledStart(after date: Date = Date()) {
        guard let next = ScheduledRecordingPlanner.nextStart(presets: presets, after: date) else {
            nextScheduledStart = nil
            return
        }
        let upcoming = UpcomingScheduledRecording(
            presetName: next.preset.name,
            startDate: next.occurrence.start
        )
        if nextScheduledStart != upcoming {
            nextScheduledStart = upcoming
        }
    }

    private static func scheduledWaitingMessage(
        presetName: String,
        decision: CaptureStartDecision
    ) -> String {
        switch decision {
        case let .applicationUnavailable(source):
            return String(
                format: NSLocalizedString(
                    "Scheduled recording “%@” is waiting for “%@” to open. It will start automatically.",
                    comment: "Scheduled start waiting for the source application"
                ),
                presetName,
                source.name
            )
        case .microphoneUnavailable:
            return String(
                format: NSLocalizedString(
                    "Scheduled recording “%@” is waiting for its microphone. It will start automatically.",
                    comment: "Scheduled start waiting for the microphone"
                ),
                presetName
            )
        case .noSourceSelected, .allowed:
            return String(
                format: NSLocalizedString(
                    "Scheduled recording “%@” cannot start: the preset has no source.",
                    comment: "Scheduled start without source"
                ),
                presetName
            )
        }
    }

    /// - Parameter confirmsUnsavedOutput: faux pour un démarrage programmé.
    ///   Personne n'est là pour répondre à l'alerte ; le fichier précédent
    ///   reste alors sur disque, comme avec « Démarrer quand même ».
    func startRecording(confirmsUnsavedOutput: Bool = true) {
        // Relit les deux listes juste avant de décider : une application
        // fermée ou un micro débranché depuis le dernier rafraîchissement ne
        // doit jamais laisser partir une capture.
        refreshApplications()
        refreshMicrophones()

        guard startDecision == .allowed else {
            return
        }

        // Avant d'oublier la capture précédente, demander quoi faire d'un
        // fichier du dossier de travail qui n'existe nulle part ailleurs.
        if confirmsUnsavedOutput {
            guard confirmUnsavedTemporaryOutputBeforeStart() else {
                return
            }
        }

        let folder: URL
        let usesTemporaryFolder: Bool
        if let outputFolder {
            folder = outputFolder
            usesTemporaryFolder = false
        } else {
            do {
                folder = try temporaryOutputFolder()
            } catch {
                errorMessage = String(
                    format: NSLocalizedString(
                        "The app's temporary output folder could not be created: %@",
                        comment: "Temporary output folder creation failure"
                    ),
                    error.localizedDescription
                )
                return
            }
            usesTemporaryFolder = true
        }

        // Le fichier de la capture précédente n'est retiré qu'ici, au démarrage
        // de la suivante : jamais pendant que la carte l'affiche, et seulement
        // s'il existe déjà ailleurs (envoi réussi ou copie enregistrée). Un
        // fichier jamais envoyé ni copié reste sur disque.
        if lastOutputWasTemporary,
           let previousOutput = lastOutputURL,
           let workspace = lastTemporaryOutputFolder {
            _ = RemoteUploadWorkspace.removeWhenRedundant(
                previousOutput,
                in: workspace,
                existsElsewhere: lastOutputExistsElsewhere
            )
        }

        let application = selectedLiveApplication
        let microphone = selectedMicrophone

        errorMessage = nil
        lastOutputURL = nil
        lastOutputWasTemporary = usesTemporaryFolder
        lastTemporaryOutputFolder = usesTemporaryFolder ? folder : nil
        lastOutputExistsElsewhere = false
        savedCopyURL = nil
        lastRecordingDuration = nil
        uploadTask?.cancel()
        uploadTask = nil
        uploadToken = nil
        uploadState = .idle
        hasReceivedAudio = false
        waitingWarningMessage = nil
        waitingForAudioTask?.cancel()
        waitingForAudioTask = nil
        resetAudioLevel()
        session.beginPreparation(at: Date.timeIntervalSinceReferenceDate)

        let token = UUID()
        sessionToken = token
        let startDate = Date()

        do {
            let writer = try MP3FileWriter(
                folder: folder,
                date: startDate,
                title: sessionTitle,
                format: audioFormat
            )
            let engine = AudioCaptureEngine()
            engine.onUnexpectedStop = { [weak self] error, url in
                Task { @MainActor in
                    self?.handleUnexpectedStop(error: error, url: url, token: token)
                }
            }
            engine.onAudioError = { [weak self] error in
                Task { @MainActor in
                    self?.handleAudioError(error, token: token)
                }
            }
            engine.onAudioLevel = { [weak self] level in
                Task { @MainActor in
                    self?.handleAudioLevel(level, token: token)
                }
            }
            self.engine = engine

            Task {
                do {
                    try await engine.start(
                        application: application,
                        microphone: microphone,
                        writer: writer
                    )

                    // Un arrêt inattendu peut avoir été signalé pendant le
                    // démarrage. Ne jamais réécrire cet échec en « recording ».
                    guard self.engine === engine, sessionToken == token else {
                        resetWaitingForAudio()
                        _ = try? await engine.stop()
                        return
                    }
                    guard session.state == .preparing else {
                        if self.engine === engine {
                            self.engine = nil
                        }
                        if sessionToken == token {
                            resetAudioLevel()
                            resetWaitingForAudio()
                            sessionToken = nil
                        }
                        _ = try? await engine.stop()
                        return
                    }
                    guard engine.isCaptureActive else {
                        let message = engine.startupStopMessage
                            ?? NSLocalizedString(
                                "Capture did not stabilize during startup.",
                                comment: "Capture startup failure"
                            )
                        resetAudioLevel()
                        resetWaitingForAudio()
                        sessionToken = nil
                        self.engine = nil
                        session.fail(
                            message,
                            at: Date.timeIntervalSinceReferenceDate
                        )
                        errorMessage = message
                        _ = try? await engine.stop()
                        return
                    }

                    session.captureStarted(at: Date.timeIntervalSinceReferenceDate)
                    // Un buffer peut être arrivé pendant le démarrage, avant
                    // que la session ne soit « recording » : son niveau a été
                    // filtré, mais l'état du moteur, lui, est déjà en
                    // réception.
                    hasReceivedAudio = engine.isReceivingAudio
                    now = Date()
                    startTicker()
                    startWaitingForAudioWatchdog(
                        engine: engine,
                        application: application,
                        microphone: microphone,
                        token: token
                    )
                } catch {
                    guard sessionToken == token else { return }
                    resetAudioLevel()
                    resetWaitingForAudio()
                    sessionToken = nil
                    if self.engine === engine {
                        self.engine = nil
                    }
                    session.fail(
                        error.localizedDescription,
                        at: Date.timeIntervalSinceReferenceDate
                    )
                    errorMessage = error.localizedDescription
                }
            }
        } catch {
            resetAudioLevel()
            resetWaitingForAudio()
            sessionToken = nil
            session.fail(
                error.localizedDescription,
                at: Date.timeIntervalSinceReferenceDate
            )
            errorMessage = error.localizedDescription
        }
    }

    /// Garde-fou du démarrage : alerte native avant d'oublier un fichier du
    /// dossier de travail jamais envoyé ni copié. Retourne vrai si le démarrage
    /// peut continuer.
    private func confirmUnsavedTemporaryOutputBeforeStart() -> Bool {
        guard RecordingStartGuard.needsUnsavedConfirmation(
            outputURL: lastOutputURL,
            workspace: lastTemporaryOutputFolder,
            existsElsewhere: lastOutputExistsElsewhere
        ), let workspace = lastTemporaryOutputFolder
        else {
            return true
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString(
            "The previous recording has not been saved or sent.",
            comment: "Start guard alert title"
        )
        alert.informativeText = String(
            format: NSLocalizedString(
                "It is kept in: %@",
                comment: "Start guard alert workspace folder"
            ),
            workspace.path
        )
        alert.addButton(withTitle: NSLocalizedString(
            "Save a copy…",
            comment: "Start guard alert save button"
        ))
        alert.addButton(withTitle: NSLocalizedString(
            "Start anyway",
            comment: "Start guard alert continue button"
        ))
        alert.addButton(withTitle: NSLocalizedString(
            "Cancel",
            comment: "Start guard alert cancel button"
        ))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            // Un panneau annulé ou une copie échouée ne lance pas la capture :
            // seul un enregistrement réussi par l'utilisateur le permet.
            return saveCopy()
        case .alertSecondButtonReturn:
            // Le fichier reste sur disque et rien n'est supprimé.
            return true
        default:
            return false
        }
    }

    func stopRecording() {
        guard session.state.isRecording, let engine else { return }

        scheduledRecording = nil
        refreshNextScheduledStart()

        // Remise à zéro immédiate : la jauge ne doit pas rester figée sur la
        // dernière mesure pendant la finalisation, ni après un arrêt en erreur.
        resetAudioLevel()
        let token = sessionToken
        let capturedSeconds = session.elapsed(at: Date.timeIntervalSinceReferenceDate)
        lastRecordingDuration = capturedSeconds > 0
            ? Int(capturedSeconds.rounded())
            : nil
        session.stopRequested(at: Date.timeIntervalSinceReferenceDate)
        resetWaitingForAudio()
        now = Date()
        stopTicker()

        Task {
            do {
                let result = try await engine.stop()
                lastOutputURL = result.url
                self.engine = nil
                if sessionToken == token {
                    sessionToken = nil
                }
                session.finalized()
                if let warning = result.warning {
                    errorMessage = String(
                        format: NSLocalizedString(
                            "The file was finalized, but stopping the capture reported: %@",
                            comment: "Stop warning after finalizing"
                        ),
                        warning
                    )
                }

                // L'envoi s'ajoute après la finalisation : le fichier local
                // existe déjà et n'est jamais mis en jeu par la sortie API.
                self.startRemoteUpload(
                    fileURL: result.url,
                    durationSeconds: self.lastRecordingDuration
                )
            } catch {
                self.engine = nil
                if sessionToken == token {
                    sessionToken = nil
                }
                session.fail(
                    error.localizedDescription,
                    at: Date.timeIntervalSinceReferenceDate
                )
                errorMessage = error.localizedDescription
            }
        }
    }

    func revealLastOutput() {
        guard let lastOutputURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastOutputURL])
    }

    /// Montre la copie enregistrée par l'utilisateur, jamais l'original.
    func revealSavedCopy() {
        guard let savedCopyURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([savedCopyURL])
    }

    // MARK: - Copie de secours

    /// Propose d'enregistrer une copie du dernier fichier, quel que soit l'état
    /// de l'envoi. Le panneau natif gère seul la confirmation d'écrasement ; la
    /// copie passe ensuite par `RecordingCopy`, qui ne touche jamais à
    /// l'original et n'écrase une destination qu'après réussite complète.
    /// Retourne vrai seulement quand une copie a réellement été écrite.
    @discardableResult
    func saveCopy() -> Bool {
        guard let source = lastOutputURL else { return false }

        let panel = NSSavePanel()
        panel.title = NSLocalizedString(
            "Save a copy",
            comment: "Save copy panel title"
        )
        panel.message = NSLocalizedString(
            "The original recording stays where it is.",
            comment: "Save copy panel message"
        )
        panel.prompt = NSLocalizedString(
            "Save",
            comment: "Save copy panel confirm button"
        )
        panel.nameFieldStringValue = source.lastPathComponent
        panel.allowedContentTypes = [.mp3]
        panel.canCreateDirectories = true
        panel.directoryURL = RecordingCopy.preferredSaveDirectory(
            chosenFolder: outputFolder,
            musicDirectory: FileManager.default.urls(
                for: .musicDirectory,
                in: .userDomainMask
            ).first,
            downloadsDirectory: FileManager.default.urls(
                for: .downloadsDirectory,
                in: .userDomainMask
            ).first
        )

        guard panel.runModal() == .OK, let destination = panel.url else {
            return false
        }

        do {
            let copy = try RecordingCopy.copy(source, to: destination)
            savedCopyURL = copy
            // Copier sur le fichier d'origine ne le rend pas redondant : il
            // reste l'unique exemplaire et n'est donc jamais supprimé.
            if copy.standardizedFileURL != source.standardizedFileURL {
                lastOutputExistsElsewhere = true
            }
            errorMessage = nil
            return true
        } catch {
            let message = (error as? RecordingCopyError)?.message
                ?? error.localizedDescription
            errorMessage = message
            return false
        }
    }

    // MARK: - Sortie API

    /// Relance l'envoi du dernier fichier, avec l'URL actuellement affichée :
    /// corriger l'adresse puis réessayer fait donc ce qu'on attend.
    func retryRemoteUpload() {
        guard let lastOutputURL else { return }
        startRemoteUpload(
            fileURL: lastOutputURL,
            durationSeconds: lastRecordingDuration
        )
    }

    private func startRemoteUpload(fileURL: URL, durationSeconds: Int?) {
        uploadTask?.cancel()
        uploadTask = nil
        uploadToken = nil

        let raw = apiOutputURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            uploadState = .idle
            return
        }

        let endpoint: URL
        do {
            endpoint = try RemoteUploadEndpoint.validate(raw)
        } catch let error as RemoteUploadError {
            uploadState = .failed(error)
            return
        } catch {
            uploadState = .failed(.malformedURL)
            return
        }

        let request = RemoteUploadRequest(
            endpoint: endpoint,
            title: sessionTitle,
            fileName: fileURL.lastPathComponent,
            durationSeconds: durationSeconds,
            fileURL: fileURL
        )

        let token = UUID()
        uploadToken = token
        uploadState = .progress(0)

        let service = uploadService
        // `RecorderViewModel` est isolé sur l'acteur principal, donc Sendable :
        // la progression peut le rejoindre sans capturer une variable faible
        // dans une fermeture concurrente.
        let model = self
        uploadTask = Task { @MainActor [weak self] in
            do {
                try await service.upload(request) { fraction in
                    Task { @MainActor in
                        model.receiveUploadProgress(fraction, token: token)
                    }
                }
                guard let self, self.uploadToken == token else { return }
                self.uploadToken = nil
                self.uploadTask = nil
                self.uploadState = .succeeded
                // Le fichier local n'est plus retiré ici : il existe ailleurs,
                // mais la carte et « Enregistrer sous… » restent utilisables.
                self.lastOutputExistsElsewhere = true
            } catch is CancellationError {
                // Envoi annulé volontairement : aucun échec à afficher.
            } catch let error as RemoteUploadError {
                guard let self, self.uploadToken == token else { return }
                self.uploadToken = nil
                self.uploadTask = nil
                self.uploadState = .failed(error)
            } catch {
                guard let self, self.uploadToken == token else { return }
                self.uploadToken = nil
                self.uploadTask = nil
                self.uploadState = .failed(.transport)
            }
        }
    }

    private func receiveUploadProgress(_ fraction: Double, token: UUID) {
        guard uploadToken == token else { return }
        uploadState = .progress(fraction)
    }

    private func persistApiOutputURL() {
        do {
            try apiOutputStore.saveURLText(apiOutputURLText)
        } catch {
            errorMessage = NSLocalizedString(
                "The reception URL could not be saved in the Keychain.",
                comment: "API output Keychain save failure"
            )
        }
    }

    /// Message d'une sortie API de preset indisponible. L'URL n'y figure
    /// jamais : seul l'échec est nommé.
    private static func apiOutputFailureMessage(
        for failure: PresetAPIOutputFailure
    ) -> String {
        switch failure {
        case .missing:
            return NSLocalizedString(
                "The preset's API output could not be found in the Keychain. The current API output is kept.",
                comment: "Preset API output missing from the Keychain"
            )
        case .keychain:
            return NSLocalizedString(
                "The preset's API output could not be read from the Keychain. The current API output is kept.",
                comment: "Preset API output Keychain read failure"
            )
        }
    }

    // MARK: - Private

    private func restoreOutputFolder() {
        guard let path = UserDefaults.standard.string(forKey: Self.outputFolderKey) else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return
        }
        outputFolder = URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Dossier de travail sous les caches de l'utilisateur, créé à la demande
    /// quand aucun dossier n'est choisi.
    private func temporaryOutputFolder() throws -> URL {
        let caches = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folder = RemoteUploadWorkspace.folder(
            in: caches,
            bundleIdentifier: Bundle.main.bundleIdentifier
        )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        return folder
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            let observer = center.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.phase.isBusy else { return }
                    self.refreshApplications()
                }
            }
            workspaceObservers.append(observer)
        }

        // Au réveil du Mac, une séance tombée pendant la veille démarre sans
        // attendre le prochain passage du minuteur.
        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.evaluateSchedules()
            }
        }
        workspaceObservers.append(wakeObserver)
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.now = Date()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func handleUnexpectedStop(error: Error, url: URL?, token: UUID) {
        guard sessionToken == token else { return }
        guard session.state.isRecording || session.state == .preparing else { return }

        resetAudioLevel()
        resetWaitingForAudio()
        sessionToken = nil
        session.fail(
            error.localizedDescription,
            at: Date.timeIntervalSinceReferenceDate
        )
        now = Date()
        stopTicker()
        lastOutputURL = url
        var message = String(
            format: NSLocalizedString("Capture stopped: %@", comment: "Unexpected capture stop"),
            error.localizedDescription
        )
        if url != nil {
            message += " " + NSLocalizedString(
                "The partial file was kept.",
                comment: "Unexpected capture stop with kept partial file"
            )
        }
        errorMessage = message
        engine = nil
    }

    private func handleAudioError(_ error: Error, token: UUID) {
        guard sessionToken == token, session.state.isRecording else { return }
        errorMessage = String(
            format: NSLocalizedString(
                "Write error during capture: %@",
                comment: "Audio write error during capture"
            ),
            error.localizedDescription
        )
        stopRecording()
    }

    private func handleAudioLevel(_ level: Float, token: UUID) {
        // Un callback déjà en file après l'arrêt ne doit jamais rallumer la
        // jauge : le jeton et l'état « recording » filtrent ces mesures.
        guard sessionToken == token, session.state.isRecording else { return }

        // Un buffer non vide, même silencieux, établit la réception : le
        // silence numérique n'est pas une absence de source.
        if !hasReceivedAudio {
            hasReceivedAudio = true
            waitingForAudioTask?.cancel()
            waitingForAudioTask = nil
            if let warning = waitingWarningMessage, errorMessage == warning {
                errorMessage = nil
            }
            waitingWarningMessage = nil
        }

        audioLevel = min(1, max(0, level))
    }

    /// Explique, une seule fois et sans arrêter la capture, pourquoi aucun
    /// son n'arrive encore. Aucun repli global ou helper n'est tenté.
    private func startWaitingForAudioWatchdog(
        engine: AudioCaptureEngine,
        application: SourceApplication?,
        microphone: MicrophoneChoice,
        token: UUID
    ) {
        waitingForAudioTask?.cancel()
        waitingForAudioTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(Self.firstAudioTimeout * 1_000_000_000)
            )
            guard !Task.isCancelled, let self else { return }
            guard
                self.sessionToken == token,
                self.engine === engine,
                self.session.state.isRecording
            else {
                return
            }

            // Le moteur peut déjà être en réception si le callback de niveau a
            // été filtré pendant le démarrage : ne jamais afficher un faux
            // avertissement dans ce cas.
            if engine.isReceivingAudio {
                self.hasReceivedAudio = true
                return
            }
            guard !self.hasReceivedAudio, engine.isWaitingForAudio else {
                return
            }

            let message: String
            if let application {
                if engine.selectedProcessIsProducingOutput() == false {
                    message = String(
                        format: NSLocalizedString(
                            "Naada is not receiving audio from “%@”. The selected process is not playing sound. Start playback and check that the application is not muted.",
                            comment: "No audio from the selected process"
                        ),
                        application.name
                    )
                } else {
                    message = String(
                        format: NSLocalizedString(
                            "No audio has arrived from “%@” yet. Start playback and check that the application is not muted. Naada also captures the application's audio helper processes.",
                            comment: "No audio yet from the selected application"
                        ),
                        application.name
                    )
                }
            } else {
                message = String(
                    format: NSLocalizedString(
                        "No audio has arrived from microphone “%@” yet. Check that it is not muted and that macOS input is working.",
                        comment: "No audio yet from the selected microphone"
                    ),
                    microphone.rememberedDisplayName
                )
            }

            self.waitingWarningMessage = message
            self.errorMessage = message
        }
    }

    private func isMicrophoneAvailable(_ choice: MicrophoneChoice) -> Bool {
        switch choice {
        case .none:
            return true
        case .systemDefault:
            return hasDefaultMicrophone
        case let .selected(uid, _):
            return microphones.contains { option in
                option.isAvailable && option.choice.microphoneUID == uid
            }
        }
    }

    /// Suggestion de titre : nom de l'application, sinon nom du micro, rien
    /// si les deux sources sont absentes.
    private func suggestTitleFromSources() {
        guard let sourceName = selectedApplicationID?.name ?? selectedMicrophoneName else {
            return
        }
        guard let suggested = SessionTitlePolicy.suggestedTitle(
            currentTitle: sessionTitle,
            lastSuggestedTitle: lastSuggestedTitle,
            sourceName: sourceName
        ) else {
            return
        }
        sessionTitle = suggested
        lastSuggestedTitle = suggested
    }

    private static func microphoneSortKey(_ choice: MicrophoneChoice) -> String {
        switch choice {
        case .none:
            return "0"
        case .systemDefault:
            return "1"
        case let .selected(uid, name):
            return "2\u{1F}\(uid)\u{1F}\(name)"
        }
    }

    private func resetAudioLevel() {
        audioLevel = 0
    }

    private func resetWaitingForAudio() {
        hasReceivedAudio = false
        waitingWarningMessage = nil
        waitingForAudioTask?.cancel()
        waitingForAudioTask = nil
    }
}

/// Enregistrement en cours lancé par une programmation.
struct ActiveScheduledRecording: Equatable {
    var presetID: UUID
    var presetName: String
    var stopDate: Date
}

/// Prochain démarrage programmé, montré au repos.
struct UpcomingScheduledRecording: Equatable {
    var presetName: String
    var startDate: Date
}
