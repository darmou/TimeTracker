import Foundation
import os

public struct TimeEntry: Codable, Identifiable, Equatable {
    public var id: UUID
    public var description: String
    public var project: String
    public var activity: String
    public var start: Date
    public var end: Date?

    public var isRunning: Bool { end == nil }

    public var duration: TimeInterval {
        (end ?? Date()).timeIntervalSince(start)
    }

    public init(id: UUID = UUID(), description: String, project: String = "",
                activity: String = "", start: Date, end: Date? = nil) {
        self.id = id
        self.description = description
        self.project = project
        self.activity = activity
        self.start = start
        self.end = end
    }
}

@MainActor
public final class TimerStore: ObservableObject {
    @Published public internal(set) var entries: [TimeEntry] = []

    public var running: TimeEntry? { entries.first(where: { $0.isRunning }) }

    @Published public var exportSettings = ExportSettings() {
        didSet { save() }
    }
    @Published public var draftDescription = "" {
        didSet { save() }
    }
    @Published public private(set) var persistenceError: String?

    private var database: TrackerDatabase?
    private let logger = Logger(subsystem: "com.darmou.TimeTracker", category: "TimerStore")

    public init(fileURL: URL = TimerStore.defaultFileURL(), legacyURL: URL? = nil,
                defaults: UserDefaults = .standard) {
        do {
            let database = try TrackerDatabase(url: fileURL)
            let legacy = legacyURL ?? fileURL.deletingLastPathComponent().appendingPathComponent("entries.json")
            let state = try database.load(legacyURL: legacy == fileURL ? nil : legacy, defaults: defaults)
            entries = state.entries
            exportSettings = state.settings
            draftDescription = state.draft
            self.database = database
            logger.notice("Database: loaded \(self.entries.count) entries")
        } catch {
            persistenceError = error.localizedDescription
            logger.error("Database: load failed: \(String(describing: error), privacy: .private)")
        }
    }

    public static func defaultFileURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TimeTracker", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("timetracker.sqlite")
    }

    public func start(description: String, project: String = "", activity: String = "") {
        logger.notice("Start: entered; entries=\(self.entries.count)")
        stopRunning()
        logger.notice("Start: existing timer stopped; inserting entry")
        entries.insert(TimeEntry(description: description, project: project,
                                 activity: activity, start: Date()), at: 0)
        logger.notice("Start: entry inserted; saving")
        save()
        logger.notice("Start: completed")
    }

    public func stopRunning() {
        logger.notice("Stop: looking for running timer")
        guard let i = entries.firstIndex(where: { $0.isRunning }) else {
            logger.notice("Stop: no running timer")
            return
        }
        logger.notice("Stop: updating end time")
        entries[i].end = Date()
        logger.notice("Stop: end time updated; saving")
        save()
        logger.notice("Stop: completed")
    }

    public func addEntry(description: String, project: String = "", activity: String = "",
                         start: Date, end: Date) throws {
        guard start <= end else {
            throw timeEditError("Start must not be later than the end time.")
        }
        guard let database else {
            throw timeEditError("The database is unavailable. Your changes have not been saved.")
        }
        var updated = entries
        updated.append(TimeEntry(description: description, project: project,
                                 activity: activity, start: start, end: end))
        do {
            try database.save(entries: updated, settings: exportSettings, draft: draftDescription)
            entries = updated
            persistenceError = nil
            logger.notice("Add: created manual entry in SQLite")
        } catch {
            persistenceError = error.localizedDescription
            logger.error("Add: save failed: \(String(describing: error), privacy: .private)")
            throw error
        }
    }

    public func updateTimes(for id: UUID, start: Date, end: Date?) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw timeEditError("This entry no longer exists.")
        }
        guard entries[index].isRunning == (end == nil) else {
            throw timeEditError("The timer changed while editing. Close and reopen the editor.")
        }
        guard start <= (end ?? Date()) else {
            throw timeEditError("Start must not be later than the end time, or now for a running timer.")
        }
        guard let database else {
            throw timeEditError("The database is unavailable. Your changes have not been saved.")
        }
        var updated = entries
        updated[index].start = start
        updated[index].end = end
        do {
            try database.save(entries: updated, settings: exportSettings, draft: draftDescription)
            entries = updated
            persistenceError = nil
            logger.notice("Edit: updated entry times in SQLite")
        } catch {
            persistenceError = error.localizedDescription
            logger.error("Edit: save failed: \(String(describing: error), privacy: .private)")
            throw error
        }
    }

    private func timeEditError(_ message: String) -> NSError {
        NSError(domain: "TimeTracker.TimeEdit", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    public func delete(_ entry: TimeEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    /// Total tracked seconds per calendar day.
    public func dailyTotals() -> [(day: Date, total: TimeInterval)] {
        let cal = Calendar.current
        var totals: [Date: TimeInterval] = [:]
        for e in entries {
            let day = cal.startOfDay(for: e.start)
            totals[day, default: 0] += e.duration
        }
        return totals.map { ($0.key, $0.value) }.sorted { $0.day > $1.day }
    }

    private func save() {
        guard let database else { return }
        do {
            logger.notice("Save: writing SQLite transaction")
            try database.save(entries: entries, settings: exportSettings, draft: draftDescription)
            persistenceError = nil
            logger.notice("Save: SQLite transaction committed")
        } catch {
            persistenceError = error.localizedDescription
            logger.error("Save: failed: \(String(describing: error), privacy: .private)")
        }
    }
}

public extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

public extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
