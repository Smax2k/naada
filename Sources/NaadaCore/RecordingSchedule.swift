import Foundation

/// Programmation d'un preset : heure de démarrage, heure d'arrêt et jours de
/// la semaine. Naada applique alors le preset et lance l'enregistrement seule,
/// à condition d'être ouverte.
///
/// Les heures sont des minutes depuis minuit, en heure locale : un preset
/// garde « 18 h 00 » même après un changement d'heure. Un arrêt plus tôt que
/// le démarrage tombe le lendemain (séance qui passe minuit). Les jours sont
/// ceux de `Calendar` : 1 = dimanche … 7 = samedi, et désignent le jour du
/// démarrage.
public struct RecordingSchedule: Hashable, Codable, Sendable {
    public static let minutesPerDay = 24 * 60

    public var isEnabled: Bool
    public var startMinute: Int
    public var stopMinute: Int
    /// Jours de démarrage, triés et sans doublon pour un JSON stable.
    public var weekdays: [Int] {
        didSet { weekdays = Self.normalized(weekdays) }
    }

    public init(
        isEnabled: Bool = true,
        startMinute: Int,
        stopMinute: Int,
        weekdays: [Int]
    ) {
        self.isEnabled = isEnabled
        self.startMinute = Self.clampedMinute(startMinute)
        self.stopMinute = Self.clampedMinute(stopMinute)
        self.weekdays = Self.normalized(weekdays)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case startMinute
        case stopMinute
        case weekdays
    }

    /// Décodage tolérant : une valeur hors bornes est ramenée dans la journée,
    /// un jour inconnu est ignoré.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? false
        self.startMinute = Self.clampedMinute((try? container.decode(Int.self, forKey: .startMinute)) ?? 0)
        self.stopMinute = Self.clampedMinute((try? container.decode(Int.self, forKey: .stopMinute)) ?? 0)
        self.weekdays = Self.normalized((try? container.decode([Int].self, forKey: .weekdays)) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(startMinute, forKey: .startMinute)
        try container.encode(stopMinute, forKey: .stopMinute)
        try container.encode(weekdays, forKey: .weekdays)
    }

    /// Durée d'une séance, en minutes. Zéro quand démarrage et arrêt sont
    /// identiques : la programmation est alors invalide.
    public var durationMinutes: Int {
        (stopMinute - startMinute + Self.minutesPerDay) % Self.minutesPerDay
    }

    /// Une programmation n'est valide qu'avec au moins un jour et une durée
    /// non nulle.
    public var isValid: Bool {
        !weekdays.isEmpty && durationMinutes > 0
    }

    /// Une programmation armée déclenche réellement des enregistrements.
    public var isArmed: Bool {
        isEnabled && isValid
    }

    /// Séance en cours à `date`, démarrée aujourd'hui ou hier (séance qui
    /// passe minuit). `nil` hors de toute séance ou si la programmation n'est
    /// pas armée.
    public func activeOccurrence(at date: Date, calendar: Calendar = .current) -> ScheduleOccurrence? {
        guard isArmed else { return nil }
        let today = calendar.startOfDay(for: date)
        for dayOffset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: today),
                  let occurrence = occurrence(startingOn: day, calendar: calendar)
            else {
                continue
            }
            if occurrence.start <= date, date < occurrence.end {
                return occurrence
            }
        }
        return nil
    }

    /// Prochain démarrage strictement après `date`, cherché sur huit jours.
    public func nextOccurrence(after date: Date, calendar: Calendar = .current) -> ScheduleOccurrence? {
        guard isArmed else { return nil }
        let today = calendar.startOfDay(for: date)
        for dayOffset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: today),
                  let occurrence = occurrence(startingOn: day, calendar: calendar)
            else {
                continue
            }
            if occurrence.start > date {
                return occurrence
            }
        }
        return nil
    }

    private func occurrence(startingOn day: Date, calendar: Calendar) -> ScheduleOccurrence? {
        let weekday = calendar.component(.weekday, from: day)
        guard weekdays.contains(weekday),
              let start = calendar.date(
                  bySettingHour: startMinute / 60,
                  minute: startMinute % 60,
                  second: 0,
                  of: day
              ),
              let end = calendar.date(byAdding: .minute, value: durationMinutes, to: start)
        else {
            return nil
        }
        return ScheduleOccurrence(start: start, end: end)
    }

    private static func clampedMinute(_ minute: Int) -> Int {
        ((minute % minutesPerDay) + minutesPerDay) % minutesPerDay
    }

    private static func normalized(_ weekdays: [Int]) -> [Int] {
        Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
    }
}

/// Une séance programmée précise : son démarrage et son arrêt.
public struct ScheduleOccurrence: Hashable, Sendable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

/// Séances déjà traitées : démarrées, ou volontairement sautées parce qu'une
/// autre capture occupait Naada. Une séance traitée n'est jamais relancée,
/// même après un arrêt manuel ou un redémarrage de l'application dans sa
/// fenêtre horaire.
public final class ScheduledOccurrenceLog {
    public static let key = "naada.scheduledOccurrencesHandled"
    private static let retainedCount = 64

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func identifier(presetID: UUID, occurrence: ScheduleOccurrence) -> String {
        "\(presetID.uuidString)|\(Int(occurrence.start.timeIntervalSinceReferenceDate))"
    }

    public func contains(presetID: UUID, occurrence: ScheduleOccurrence) -> Bool {
        entries.contains(Self.identifier(presetID: presetID, occurrence: occurrence))
    }

    public func record(presetID: UUID, occurrence: ScheduleOccurrence) {
        let identifier = Self.identifier(presetID: presetID, occurrence: occurrence)
        var current = entries.filter { $0 != identifier }
        current.append(identifier)
        defaults.set(Array(current.suffix(Self.retainedCount)), forKey: Self.key)
    }

    private var entries: [String] {
        defaults.stringArray(forKey: Self.key) ?? []
    }
}

/// Décision pure du planificateur, sans horloge ni interface.
public enum ScheduledRecordingPlanner {
    public struct Due: Equatable, Sendable {
        public var presetID: UUID
        public var occurrence: ScheduleOccurrence
    }

    /// Séances en cours et pas encore traitées, dans l'ordre des presets.
    public static func dueOccurrences(
        presets: [RecordingPreset],
        at date: Date,
        isHandled: (UUID, ScheduleOccurrence) -> Bool,
        calendar: Calendar = .current
    ) -> [Due] {
        presets.compactMap { preset in
            guard let occurrence = preset.schedule?.activeOccurrence(at: date, calendar: calendar),
                  !isHandled(preset.id, occurrence)
            else {
                return nil
            }
            return Due(presetID: preset.id, occurrence: occurrence)
        }
    }

    /// Prochain démarrage programmé parmi tous les presets.
    public static func nextStart(
        presets: [RecordingPreset],
        after date: Date,
        calendar: Calendar = .current
    ) -> (preset: RecordingPreset, occurrence: ScheduleOccurrence)? {
        presets
            .compactMap { preset -> (RecordingPreset, ScheduleOccurrence)? in
                guard let occurrence = preset.schedule?.nextOccurrence(after: date, calendar: calendar) else {
                    return nil
                }
                return (preset, occurrence)
            }
            .min { $0.1.start < $1.1.start }
    }
}
