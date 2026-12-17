import Foundation
import XCTest
@testable import NaadaCore

final class RecordingScheduleTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }()

    /// Jeudi 17 décembre 2026 (weekday 5) à l'heure donnée.
    private func thursday(_ hour: Int, _ minute: Int = 0, dayOffset: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 17 + dayOffset, hour: hour, minute: minute))!
    }

    func testActiveOccurrenceInsideWindowOnScheduledDay() {
        let schedule = RecordingSchedule(startMinute: 18 * 60, stopMinute: 19 * 60 + 30, weekdays: [5])

        XCTAssertNil(schedule.activeOccurrence(at: thursday(17, 59), calendar: calendar))
        let occurrence = schedule.activeOccurrence(at: thursday(18, 0), calendar: calendar)
        XCTAssertEqual(occurrence?.start, thursday(18, 0))
        XCTAssertEqual(occurrence?.end, thursday(19, 30))
        XCTAssertNotNil(schedule.activeOccurrence(at: thursday(19, 29), calendar: calendar))
        XCTAssertNil(schedule.activeOccurrence(at: thursday(19, 30), calendar: calendar))
    }

    func testOtherDayAndDisabledScheduleNeverActive() {
        var schedule = RecordingSchedule(startMinute: 18 * 60, stopMinute: 19 * 60, weekdays: [2])
        XCTAssertNil(schedule.activeOccurrence(at: thursday(18, 30), calendar: calendar))

        schedule.weekdays = [5]
        schedule.isEnabled = false
        XCTAssertNil(schedule.activeOccurrence(at: thursday(18, 30), calendar: calendar))
        XCTAssertNil(schedule.nextOccurrence(after: thursday(10), calendar: calendar))
    }

    func testWindowCrossingMidnightBelongsToStartDay() {
        let schedule = RecordingSchedule(startMinute: 23 * 60, stopMinute: 60, weekdays: [5])

        XCTAssertEqual(schedule.durationMinutes, 120)
        let occurrence = schedule.activeOccurrence(at: thursday(0, 30, dayOffset: 1), calendar: calendar)
        XCTAssertEqual(occurrence?.start, thursday(23))
        XCTAssertEqual(occurrence?.end, thursday(1, dayOffset: 1))
        // Vendredi 23 h n'est pas programmé.
        XCTAssertNil(schedule.activeOccurrence(at: thursday(23, 30, dayOffset: 1), calendar: calendar))
    }

    func testInvalidSchedules() {
        XCTAssertFalse(RecordingSchedule(startMinute: 600, stopMinute: 600, weekdays: [1]).isValid)
        XCTAssertFalse(RecordingSchedule(startMinute: 600, stopMinute: 660, weekdays: []).isValid)
        XCTAssertEqual(RecordingSchedule(startMinute: 0, stopMinute: 1, weekdays: [9, 3, 3, 0]).weekdays, [3])
    }

    func testNextOccurrenceSkipsToFollowingWeek() {
        let schedule = RecordingSchedule(startMinute: 9 * 60, stopMinute: 10 * 60, weekdays: [5])

        XCTAssertEqual(schedule.nextOccurrence(after: thursday(8), calendar: calendar)?.start, thursday(9))
        XCTAssertEqual(
            schedule.nextOccurrence(after: thursday(9), calendar: calendar)?.start,
            thursday(9, dayOffset: 7)
        )
    }

    func testPlannerSkipsHandledOccurrences() {
        let schedule = RecordingSchedule(startMinute: 18 * 60, stopMinute: 19 * 60, weekdays: [5])
        let scheduled = RecordingPreset(name: "Séance", title: "Séance", schedule: schedule)
        let plain = RecordingPreset(name: "Libre", title: "Libre")
        let now = thursday(18, 10)

        let due = ScheduledRecordingPlanner.dueOccurrences(
            presets: [plain, scheduled],
            at: now,
            isHandled: { _, _ in false },
            calendar: calendar
        )
        XCTAssertEqual(due.map(\.presetID), [scheduled.id])

        let suiteName = "naada.schedule.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let log = ScheduledOccurrenceLog(defaults: defaults)
        log.record(presetID: scheduled.id, occurrence: due[0].occurrence)

        XCTAssertTrue(ScheduledRecordingPlanner.dueOccurrences(
            presets: [plain, scheduled],
            at: now,
            isHandled: { log.contains(presetID: $0, occurrence: $1) },
            calendar: calendar
        ).isEmpty)
    }

    func testPresetJSONKeepsOlderFormatAndRoundTripsSchedule() throws {
        let plain = RecordingPreset(name: "Libre", title: "Libre")
        let plainJSON = String(data: try JSONEncoder().encode(plain), encoding: .utf8)!
        XCTAssertFalse(plainJSON.contains("schedule"))

        var preset = plain
        preset.schedule = RecordingSchedule(startMinute: 18 * 60, stopMinute: 19 * 60, weekdays: [5, 2])
        let decoded = try JSONDecoder().decode(RecordingPreset.self, from: JSONEncoder().encode(preset))
        XCTAssertEqual(decoded.schedule, preset.schedule)
        XCTAssertEqual(decoded.schedule?.weekdays, [2, 5])
    }

    func testStoreSetScheduleKeepsOtherFields() throws {
        let suiteName = "naada.schedule.store.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = RecordingPresetStore(defaults: defaults)
        let preset = try XCTUnwrap(store.create(name: "Visio", title: "Cours", folderPath: "/tmp/naada"))

        let schedule = RecordingSchedule(startMinute: 600, stopMinute: 660, weekdays: [1])
        store.setSchedule(schedule, id: preset.id)
        var loaded = try XCTUnwrap(store.load().first)
        XCTAssertEqual(loaded.schedule, schedule)
        XCTAssertEqual(loaded.title, "Cours")
        XCTAssertEqual(loaded.folderPath, "/tmp/naada")

        store.setSchedule(nil, id: preset.id)
        loaded = try XCTUnwrap(store.load().first)
        XCTAssertNil(loaded.schedule)
    }
}
