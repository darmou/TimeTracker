import Foundation
import SQLite3

public struct ExportSettings: Equatable {
    public var user = "user"
    public var email = "user@example.com"
    public var customer = "Example Customer"
    public var project = "Example Project"
    public var activity = "Development"
    public var exportFrom: Date
    public var exportTo: Date

    public init() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        exportFrom = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
        exportTo = today
    }

    init(defaults: UserDefaults) {
        self.init()
        user = defaults.string(forKey: "kimai.user") ?? user
        email = defaults.string(forKey: "kimai.email") ?? email
        customer = defaults.string(forKey: "kimai.customer") ?? customer
        project = defaults.string(forKey: "kimai.project") ?? project
        activity = defaults.string(forKey: "kimai.activity") ?? activity
    }
}

final class TrackerDatabase {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            let error = failure()
            sqlite3_close(handle)
            handle = nil
            throw error
        }
        do {
            sqlite3_busy_timeout(handle, 5000)
            try execute("CREATE TABLE IF NOT EXISTS entries (id TEXT PRIMARY KEY, description TEXT NOT NULL, project TEXT NOT NULL, activity TEXT NOT NULL, start REAL NOT NULL, end REAL, position INTEGER NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        } catch {
            sqlite3_close(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close(handle) }

    func load(legacyURL: URL?, defaults: UserDefaults) throws -> (entries: [TimeEntry], settings: ExportSettings, draft: String) {
        let values = try readSettings()
        if values["initialized"] == nil {
            var entries: [TimeEntry] = []
            if let legacyURL, FileManager.default.fileExists(atPath: legacyURL.path) {
                entries = try JSONDecoder.iso8601.decode([TimeEntry].self, from: Data(contentsOf: legacyURL))
            }
            let settings = ExportSettings(defaults: defaults)
            try save(entries: entries, settings: settings, draft: "")
            return (entries, settings, "")
        }
        var settings = ExportSettings()
        settings.user = values["user"] ?? settings.user
        settings.email = values["email"] ?? settings.email
        settings.customer = values["customer"] ?? settings.customer
        settings.project = values["project"] ?? settings.project
        settings.activity = values["activity"] ?? settings.activity
        let dayFmt = DateFormatter.yyyyMMdd
        settings.exportFrom = values["exportFrom"].flatMap(dayFmt.date(from:)) ?? settings.exportFrom
        settings.exportTo = values["exportTo"].flatMap(dayFmt.date(from:)) ?? settings.exportTo
        let statement = try prepare("SELECT id, description, project, activity, start, end FROM entries ORDER BY position")
        defer { sqlite3_finalize(statement) }
        var entries: [TimeEntry] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let id = UUID(uuidString: text(statement, 0)) else { throw failure("Invalid entry identifier") }
            entries.append(TimeEntry(id: id, description: text(statement, 1), project: text(statement, 2),
                                     activity: text(statement, 3), start: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 4)),
                                     end: sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 5))))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw failure() }
        return (entries, settings, values["draft"] ?? "")
    }

    func save(entries: [TimeEntry], settings: ExportSettings, draft: String) throws {
        try execute("BEGIN IMMEDIATE TRANSACTION")
        do {
            try execute("DELETE FROM entries")
            let statement = try prepare("INSERT INTO entries (id, description, project, activity, start, end, position) VALUES (?, ?, ?, ?, ?, ?, ?)")
            defer { sqlite3_finalize(statement) }
            for (position, entry) in entries.enumerated() {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                try bind([entry.id.uuidString, entry.description, entry.project, entry.activity], to: statement)
                guard sqlite3_bind_double(statement, 5, entry.start.timeIntervalSinceReferenceDate) == SQLITE_OK,
                      (entry.end.map { sqlite3_bind_double(statement, 6, $0.timeIntervalSinceReferenceDate) } ?? sqlite3_bind_null(statement, 6)) == SQLITE_OK,
                      sqlite3_bind_int64(statement, 7, Int64(position)) == SQLITE_OK,
                      sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
            }
            let values = ["initialized": "1", "user": settings.user, "email": settings.email,
                          "customer": settings.customer, "project": settings.project,
                          "activity": settings.activity, "draft": draft,
                          "exportFrom": DateFormatter.yyyyMMdd.string(from: settings.exportFrom),
                          "exportTo": DateFormatter.yyyyMMdd.string(from: settings.exportTo)]
            let setting = try prepare("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)")
            defer { sqlite3_finalize(setting) }
            for (key, value) in values {
                sqlite3_reset(setting)
                sqlite3_clear_bindings(setting)
                try bind([key, value], to: setting)
                guard sqlite3_step(setting) == SQLITE_DONE else { throw failure() }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func readSettings() throws -> [String: String] {
        let statement = try prepare("SELECT key, value FROM settings")
        defer { sqlite3_finalize(statement) }
        var values: [String: String] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            values[text(statement, 0)] = text(statement, 1)
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw failure() }
        return values
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private func bind(_ values: [String], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() {
            let result = value.withCString { sqlite3_bind_text(statement, Int32(index + 1), $0, -1, transient) }
            guard result == SQLITE_OK else { throw failure() }
        }
    }

    private func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        String(cString: sqlite3_column_text(statement, column))
    }

    private func failure(_ message: String? = nil) -> NSError {
        NSError(domain: "TimeTracker.SQLite", code: Int(sqlite3_errcode(handle)),
                userInfo: [NSLocalizedDescriptionKey: message ?? String(cString: sqlite3_errmsg(handle))])
    }
}
