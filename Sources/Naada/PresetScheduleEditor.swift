import NaadaCore
import SwiftUI

/// Édition en place de la programmation d'un preset : heure de démarrage,
/// heure d'arrêt et jours. Rien ne démarre ici ; le planificateur du modèle
/// décide une fois la programmation enregistrée.
struct PresetScheduleEditor: View {
    let presetName: String
    let onSave: (RecordingSchedule?) -> Void
    let onCancel: () -> Void
    private let hadSchedule: Bool

    @State private var isEnabled: Bool
    @State private var start: Date
    @State private var stop: Date
    @State private var weekdays: Set<Int>

    init(
        presetName: String,
        schedule: RecordingSchedule?,
        onSave: @escaping (RecordingSchedule?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.presetName = presetName
        self.onSave = onSave
        self.onCancel = onCancel
        self.hadSchedule = schedule != nil

        let calendar = Calendar.current
        let initial = schedule ?? Self.defaultSchedule(calendar: calendar)
        _isEnabled = State(initialValue: schedule?.isEnabled ?? true)
        _start = State(initialValue: Self.date(forMinute: initial.startMinute, calendar: calendar))
        _stop = State(initialValue: Self.date(forMinute: initial.stopMinute, calendar: calendar))
        _weekdays = State(initialValue: Set(initial.weekdays))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(
                format: NSLocalizedString("Schedule “%@”", comment: "Schedule preset title"),
                presetName
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(
                NSLocalizedString("Start and stop automatically", comment: "Schedule enable toggle"),
                isOn: $isEnabled
            )
            .toggleStyle(.switch)
            .controlSize(.small)

            Group {
                HStack(spacing: 14) {
                    timeField(NSLocalizedString("Start time", comment: "Schedule start time"), selection: $start)
                    timeField(NSLocalizedString("Stop time", comment: "Schedule stop time"), selection: $stop)
                    Spacer(minLength: 0)
                }

                weekdayPicker

                Text(hint)
                    .font(.caption)
                    .foregroundStyle(isValid ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.5)

            HStack(spacing: 8) {
                if hadSchedule {
                    Button(NSLocalizedString("Remove", comment: "Remove preset schedule"), role: .destructive) {
                        onSave(nil)
                    }
                }
                Spacer()
                Button(NSLocalizedString("Cancel", comment: "Cancel preset schedule")) {
                    onCancel()
                }
                Button(NSLocalizedString("Save", comment: "Save preset schedule")) {
                    onSave(schedule)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isEnabled && !isValid)
            }
            .controlSize(.small)
        }
        .accessibilityIdentifier("presetScheduleEditor")
    }

    private func timeField(_ title: String, selection: Binding<Date>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            DatePicker(title, selection: selection, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.field)
        }
    }

    private var weekdayPicker: some View {
        HStack(spacing: 4) {
            ForEach(PresetScheduleFormatter.orderedWeekdays(), id: \.self) { weekday in
                let isOn = weekdays.contains(weekday)
                Button {
                    if isOn {
                        weekdays.remove(weekday)
                    } else {
                        weekdays.insert(weekday)
                    }
                } label: {
                    Text(PresetScheduleFormatter.shortWeekday(weekday))
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isOn ? Color.red.opacity(0.85) : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color(nsColor: .separatorColor).opacity(isOn ? 0 : 0.7))
                        )
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(PresetScheduleFormatter.weekdayName(weekday)))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private var schedule: RecordingSchedule {
        let calendar = Calendar.current
        return RecordingSchedule(
            isEnabled: isEnabled,
            startMinute: Self.minute(of: start, calendar: calendar),
            stopMinute: Self.minute(of: stop, calendar: calendar),
            weekdays: Array(weekdays)
        )
    }

    private var isValid: Bool {
        schedule.isValid
    }

    private var hint: String {
        let candidate = schedule
        if candidate.weekdays.isEmpty {
            return NSLocalizedString("Choose at least one day.", comment: "Schedule without day")
        }
        if candidate.durationMinutes == 0 {
            return NSLocalizedString("Start and stop must differ.", comment: "Schedule with zero duration")
        }
        var text = NSLocalizedString(
            "Naada must stay open. At the start time the preset is applied and recording starts; it stops on its own at the stop time.",
            comment: "Schedule explanation"
        )
        if candidate.stopMinute < candidate.startMinute {
            text += " " + NSLocalizedString("It stops the next day.", comment: "Schedule crossing midnight")
        }
        return text
    }

    /// Valeur proposée pour une première programmation : l'heure pleine
    /// suivante, une heure de séance, le jour d'aujourd'hui.
    private static func defaultSchedule(calendar: Calendar) -> RecordingSchedule {
        let now = Date()
        let hour = (calendar.component(.hour, from: now) + 1) % 24
        return RecordingSchedule(
            startMinute: hour * 60,
            stopMinute: ((hour + 1) % 24) * 60,
            weekdays: [calendar.component(.weekday, from: now)]
        )
    }

    private static func date(forMinute minute: Int, calendar: Calendar) -> Date {
        calendar.date(
            bySettingHour: minute / 60,
            minute: minute % 60,
            second: 0,
            of: Date()
        ) ?? Date()
    }

    private static func minute(of date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }
}

/// Libellés de programmation, dans la langue et le premier jour de semaine
/// de l'utilisateur.
enum PresetScheduleFormatter {
    static func orderedWeekdays(calendar: Calendar = .current) -> [Int] {
        (0..<7).map { ((calendar.firstWeekday - 1 + $0) % 7) + 1 }
    }

    static func shortWeekday(_ weekday: Int, calendar: Calendar = .current) -> String {
        calendar.veryShortStandaloneWeekdaySymbols[weekday - 1]
    }

    static func weekdayName(_ weekday: Int, calendar: Calendar = .current) -> String {
        calendar.standaloneWeekdaySymbols[weekday - 1]
    }

    static func time(minute: Int) -> String {
        var components = DateComponents()
        components.hour = minute / 60
        components.minute = minute % 60
        let date = Calendar.current.date(from: components) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// « lun., mer. · 18:00 – 19:30 », ou « Tous les jours · … ».
    static func summary(of schedule: RecordingSchedule, calendar: Calendar = .current) -> String {
        let days: String
        if schedule.weekdays.count == 7 {
            days = NSLocalizedString("Every day", comment: "Schedule on every day")
        } else {
            days = orderedWeekdays(calendar: calendar)
                .filter { schedule.weekdays.contains($0) }
                .map { calendar.shortStandaloneWeekdaySymbols[$0 - 1] }
                .joined(separator: ", ")
        }
        return "\(days) · \(time(minute: schedule.startMinute)) – \(time(minute: schedule.stopMinute))"
    }
}
