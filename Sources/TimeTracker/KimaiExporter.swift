import Foundation

/// Exports time entries in Kimai2 (kimai.org) timesheet CSV format.
/// One row per entry: Date;From;To;Duration (decimal hours);...;Project;Activity;Description
public enum KimaiExporter {

    public static let header = "Date;From;To;Duration;User;Email;Customer;Project;Activity"

    private static func identityFields(user: String, email: String, customer: String,
                                       project: String, activity: String) -> String {
        [user, email, customer, project, activity]
            .map(quote).joined(separator: ";")
    }

    public static func csv(entries: [TimeEntry], user: String = "user",
                           email: String = "user@example.com", customer: String = "Example Customer",
                           project: String = "Example Project", activity: String = "Development",
                           from: Date? = nil, to: Date? = nil) -> String {
        let identity = identityFields(user: user, email: email, customer: customer,
                                      project: project, activity: activity)
        var lines = [header]
        for e in filtered(entries, from: from, to: to) {
            lines.append(row(for: e, identity: identity))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One row per day with total hours — for summary-style import.
    public static func dailyTotalsCSV(entries: [TimeEntry], user: String = "user",
                           email: String = "user@example.com", customer: String = "Example Customer",
                           project: String = "Example Project", activity: String = "Development",
                           from: Date? = nil, to: Date? = nil) -> String {
        let cal = Calendar.current
        var totals: [Date: TimeInterval] = [:]
        for e in filtered(entries, from: from, to: to) {
            let day = cal.startOfDay(for: e.start)
            totals[day, default: 0] += e.duration
        }
        let dayFmt = DateFormatter.yyyyMMdd
        let identity = identityFields(user: user, email: email, customer: customer,
                                      project: project, activity: activity)
        var lines = [header]
        for (day, total) in totals.sorted(by: { $0.key < $1.key }) {
            let hours = String(format: "%.2f", total / 3600)
            // Date;From;To;Duration;Rate;Internal rate;Discount;Mileage;User;Customer;Project;Activity;Description;Exported;Billable;Tags;Hourly rate;Fixed rate
            lines.append("\(dayFmt.string(from: day));00:00;00:00;\(hours);\(identity)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Completed entries whose start falls within the inclusive day range `from`...`to`.
    private static func filtered(_ entries: [TimeEntry], from: Date?, to: Date?) -> [TimeEntry] {
        let cal = Calendar.current
        return entries.sorted { $0.start < $1.start }.filter { e in
            guard !e.isRunning else { return false }
            let day = cal.startOfDay(for: e.start)
            if let from, day < cal.startOfDay(for: from) { return false }
            if let to, day > cal.startOfDay(for: to) { return false }
            return true
        }
    }

    private static func row(for e: TimeEntry, identity: String) -> String {
        let dayFmt = DateFormatter.yyyyMMdd
        let timeFmt = DateFormatter.HHmm
        let hours = String(format: "%.2f", e.duration / 3600)
        let fields: [String] = [
            dayFmt.string(from: e.start),
            timeFmt.string(from: e.start),
            timeFmt.string(from: e.end ?? e.start),
            hours,
            identity, // Customer
        ]
        return fields.joined(separator: ";")
    }

    private static func quote(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

extension DateFormatter {
    static let yyyyMMdd: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let HHmm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}
