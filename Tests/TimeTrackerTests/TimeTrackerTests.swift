import Foundation
import Testing
@testable import TimeTracker

@MainActor
struct TimeTrackerTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".sqlite")
    }

    @Test func startStopsExistingTimer() {
        let store = TimerStore(fileURL: tempURL())
        store.start(description: "first")
        store.start(description: "second")
        #expect(store.entries.count == 2)
        #expect(store.running?.description == "second")
        #expect(store.entries[1].isRunning == false)
    }

    @Test func manualEntriesPersistAndExport() throws {
        let url = tempURL()
        let store = TimerStore(fileURL: url)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let start = try #require(cal.date(from: .init(year: 2026, month: 6, day: 15, hour: 9)))
        let end = start.addingTimeInterval(8 * 3600)
        try store.addEntry(description: "Missed day", project: "Finance", activity: "Review",
                           start: start, end: end)
        let entry = try #require(store.entries.first)
        #expect(entry.description == "Missed day")
        #expect(entry.project == "Finance")
        #expect(entry.activity == "Review")
        #expect(entry.start == start)
        #expect(entry.end == end)
        #expect(!entry.isRunning)
        #expect(entry.duration == 8 * 3600)
        #expect(store.dailyTotals().first?.total == 28800.0)
        #expect(KimaiExporter.csv(entries: store.entries).contains("2026-06-15"))
        #expect(TimerStore(fileURL: url).entries == store.entries)
    }

    @Test func manualEntriesRejectInvalidRanges() throws {
        let store = TimerStore(fileURL: tempURL())
        let start = Date().addingTimeInterval(-3600)
        #expect(throws: (any Error).self) {
            try store.addEntry(description: "Invalid", start: start, end: start.addingTimeInterval(-1))
        }
        #expect(store.entries.isEmpty)
    }

    @Test func editedTimesPersistAndUpdateTotalsAndExport() throws {
        let url = tempURL()
        let store = TimerStore(fileURL: url)
        store.start(description: "Edit me", project: "Finance", activity: "Review")
        store.stopRunning()
        let original = try #require(store.entries.first)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let end = start.addingTimeInterval(5400)
        try store.updateTimes(for: original.id, start: start, end: end)
        #expect(store.entries[0].id == original.id)
        #expect(store.entries[0].description == original.description)
        #expect(store.entries[0].project == original.project)
        #expect(store.entries[0].activity == original.activity)
        #expect(store.entries[0].duration == 5400)
        #expect(store.dailyTotals().first?.total == 5400)
        #expect(KimaiExporter.csv(entries: store.entries).contains(";01:00;02:30;1.50;"))
        #expect(TimerStore(fileURL: url).entries == store.entries)
    }

    @Test func timeEditsRejectInvalidRangesAndStaleTimers() throws {
        let store = TimerStore(fileURL: tempURL())
        store.start(description: "Running")
        let entry = try #require(store.running)
        let earlier = entry.start.addingTimeInterval(-600)
        try store.updateTimes(for: entry.id, start: earlier, end: nil)
        #expect(store.running?.start == earlier)
        #expect(throws: (any Error).self) {
            try store.updateTimes(for: entry.id, start: Date().addingTimeInterval(3600), end: nil)
        }
        #expect(store.running?.start == earlier)
        store.stopRunning()
        let stopped = store.entries
        #expect(throws: (any Error).self) {
            try store.updateTimes(for: entry.id, start: earlier, end: nil)
        }
        #expect(throws: (any Error).self) {
            try store.updateTimes(for: entry.id, start: earlier, end: earlier.addingTimeInterval(-1))
        }
        #expect(throws: (any Error).self) {
            try store.updateTimes(for: UUID(), start: earlier, end: earlier)
        }
        #expect(store.entries == stopped)
    }

    @Test func sqlitePersistsEntriesSettingsAndDraft() throws {
        let url = tempURL()
        let store = TimerStore(fileURL: url)
        store.start(description: "Quotes ' \" and Unicode 日本語", project: "Finance", activity: "Review")
        store.exportSettings.user = "different"
        store.exportSettings.email = "different@example.com"
        store.exportSettings.customer = "Customer"
        store.exportSettings.project = "Project"
        store.exportSettings.activity = "Activity"
        store.draftDescription = "Next task"
        #expect(store.persistenceError == nil)
        let reloaded = TimerStore(fileURL: url)
        #expect(reloaded.entries == store.entries)
        #expect(reloaded.running != nil)
        #expect(reloaded.exportSettings == store.exportSettings)
        #expect(reloaded.draftDescription == "Next task")
        #expect(try Data(contentsOf: url).prefix(16) == Data("SQLite format 3\0".utf8))
        reloaded.stopRunning()
        let stopped = TimerStore(fileURL: url)
        #expect(stopped.running == nil)
        #expect(stopped.entries == reloaded.entries)
        stopped.delete(try #require(stopped.entries.first))
        #expect(TimerStore(fileURL: url).entries.isEmpty)
    }

    @Test func migratesLegacyDataOnlyOnce() throws {
        let url = tempURL()
        let legacy = tempURL().appendingPathExtension("json")
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("legacy-user", forKey: "kimai.user")
        defaults.set("legacy@example.com", forKey: "kimai.email")
        let entry = TimeEntry(description: "Legacy", start: Date(timeIntervalSince1970: 1000))
        try JSONEncoder.iso8601.encode([entry]).write(to: legacy)
        let store = TimerStore(fileURL: url, legacyURL: legacy, defaults: defaults)
        #expect(store.persistenceError == nil)
        #expect(store.entries == [entry])
        #expect(store.exportSettings.user == "legacy-user")
        #expect(store.exportSettings.email == "legacy@example.com")
        store.exportSettings.user = "new-user"
        store.delete(entry)
        let reloaded = TimerStore(fileURL: url, legacyURL: legacy, defaults: defaults)
        #expect(reloaded.entries.isEmpty)
        #expect(reloaded.exportSettings.user == "new-user")
        #expect(try JSONDecoder.iso8601.decode([TimeEntry].self, from: Data(contentsOf: legacy)) == [entry])
    }

    @Test func failedTransactionPreservesExistingData() throws {
        let database = try TrackerDatabase(url: tempURL())
        let entry = TimeEntry(description: "Original", start: Date(timeIntervalSince1970: 1000))
        let settings = ExportSettings()
        try database.save(entries: [entry], settings: settings, draft: "Original draft")
        #expect(throws: (any Error).self) {
            try database.save(entries: [entry, entry], settings: settings, draft: "Replacement")
        }
        let loaded = try database.load(legacyURL: nil, defaults: .standard)
        #expect(loaded.entries == [entry])
        #expect(loaded.draft == "Original draft")
    }

    @Test func invalidLegacyDataIsNotSilentlyDiscarded() throws {
        let url = tempURL()
        let legacy = tempURL().appendingPathExtension("json")
        try Data("invalid".utf8).write(to: legacy)
        let failed = TimerStore(fileURL: url, legacyURL: legacy)
        #expect(failed.persistenceError != nil)
        let entry = TimeEntry(description: "Recovered", start: Date(timeIntervalSince1970: 1000))
        try JSONEncoder.iso8601.encode([entry]).write(to: legacy)
        let recovered = TimerStore(fileURL: url, legacyURL: legacy)
        #expect(recovered.persistenceError == nil)
        #expect(recovered.entries == [entry])
    }

    @Test func dailyTotalsAggregateByDay() throws {
        let store = TimerStore(fileURL: tempURL())
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let yesterday = try #require(cal.date(byAdding: .day, value: -1, to: today))
        store.entries.append(contentsOf: [
            TimeEntry(description: "a", start: today, end: today.addingTimeInterval(3600)),
            TimeEntry(description: "b", start: today.addingTimeInterval(7200), end: today.addingTimeInterval(10800)),
            TimeEntry(description: "c", start: yesterday, end: yesterday.addingTimeInterval(5400)),
        ])
        let totals = store.dailyTotals()
        #expect(totals.count == 2)
        #expect(totals[0].total == 7200)
        #expect(totals[1].total == 5400)
    }
}

struct KimaiExporterTests {
    private func entry() throws -> TimeEntry {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let start = try #require(cal.date(from: .init(year: 2026, month: 11, day: 18, hour: 9)))
        return TimeEntry(description: "Fix \"bug\"", project: "Website", activity: "dev",
                         start: start, end: start.addingTimeInterval(5400))
    }

    @Test func csvMatchesKimaiFormat() throws {
        let e = try entry()
        let csv = KimaiExporter.csv(entries: [e], user: "user")
        let lines = csv.split(separator: "\n").map(String.init)
        #expect(lines[0] == "Date;From;To;Duration;User;Email;Customer;Project;Activity")
        #expect(lines[1] == "2026-11-18;09:00;10:30;1.50;\"user\";\"user@example.com\";\"Example Customer\";\"Example Project\";\"Development\"")
        #expect(!csv.contains("Description"))
        #expect(!csv.contains("Fix"))
    }

    @Test func dailyTotalsCSV() throws {
        let e = try entry()
        var e2 = e
        e2.id = UUID()
        e2.start = e.start.addingTimeInterval(7200)
        e2.end = e2.start.addingTimeInterval(1800)
        let csv = KimaiExporter.dailyTotalsCSV(entries: [e, e2])
        #expect(csv.split(separator: "\n").last == "2026-11-18;00:00;00:00;2.00;\"user\";\"user@example.com\";\"Example Customer\";\"Example Project\";\"Development\"")
        #expect(!csv.contains("Description"))
    }

    @Test func exportMetadataCanBeOverridden() throws {
        let e = try entry()
        let exports = [
            KimaiExporter.csv(entries: [e], user: "other", email: "other@example.com",
                              customer: "A; B", project: "A \"project\"", activity: "Review"),
            KimaiExporter.dailyTotalsCSV(entries: [e], user: "other", email: "other@example.com",
                                         customer: "A; B", project: "A \"project\"", activity: "Review"),
        ]
        for csv in exports {
            #expect(csv.contains(";\"other\";\"other@example.com\";\"A; B\";\"A \"\"project\"\"\";\"Review\""))
            #expect(!csv.contains("user@example.com"))
            #expect(!csv.contains("Description"))
        }
    }

    @Test func dateRangeFiltersExports() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        func entryOn(_ day: Int) throws -> TimeEntry {
            let start = try #require(cal.date(from: .init(year: 2026, month: 6, day: day, hour: 9)))
            return TimeEntry(description: "d\(day)", start: start, end: start.addingTimeInterval(3600))
        }
        let entries = try [entryOn(10), entryOn(11), entryOn(20), entryOn(21)]
        let from = try #require(cal.date(from: .init(year: 2026, month: 6, day: 11)))
        let to = try #require(cal.date(from: .init(year: 2026, month: 6, day: 20)))
        let entriesCSV = KimaiExporter.csv(entries: entries, from: from, to: to)
        #expect(entriesCSV.contains("2026-06-11"))
        #expect(entriesCSV.contains("2026-06-20"))
        #expect(!entriesCSV.contains("2026-06-10"))
        #expect(!entriesCSV.contains("2026-06-21"))
        let dailyCSV = KimaiExporter.dailyTotalsCSV(entries: entries, from: from, to: to)
        #expect(dailyCSV.contains("2026-06-11;00:00;00:00;1.00;"))
        #expect(dailyCSV.contains("2026-06-20;00:00;00:00;1.00;"))
        #expect(dailyCSV.split(separator: "\n").count == 3)
        #expect(KimaiExporter.csv(entries: entries).contains("2026-06-10"))
    }

    @Test func runningEntriesExcluded() throws {
        let running = TimeEntry(description: "active", start: Date())
        #expect(KimaiExporter.csv(entries: [running]).split(separator: "\n").count == 1)
    }
}
