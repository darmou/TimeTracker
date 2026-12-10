import SwiftUI
import Combine
import TimeTracker
import os

private let logger = Logger(subsystem: "com.darmou.TimeTracker", category: "UI")

@main
struct TimeTrackerApp: App {
    @StateObject private var store = TimerStore()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(store)
        } label: {
            MenuBarLabel()
                .environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class TimeEditorController {
    static let shared = TimeEditorController()
    private var window: NSWindow?

    func show(store: TimerStore) {
        if window == nil {
            let hosting = NSHostingController(
                rootView: AnyView(TimeHistoryView().environmentObject(store)))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Time Entries"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.setContentSize(NSSize(width: 640, height: 480))
            window.isReleasedWhenClosed = false
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        logger.notice("UI: edit-times window shown")
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject var store: TimerStore
    @State private var now = Date()
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let running = store.running
        let elapsed = running.map { max(0, now.timeIntervalSince($0.start)).hhmmss } ?? "0:00:00"
        Label(elapsed, systemImage: running == nil ? "stopwatch" : "stopwatch.fill")
            .labelStyle(.titleAndIcon)
            .monospacedDigit()
            .onReceive(ticker) { now = $0 }
            .onAppear {
                now = Date()
                logger.notice("UI: menu-bar timer appeared")
            }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var store: TimerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = store.persistenceError {
                Text("Data could not be saved or loaded: \(error)")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            timerSection
            Divider()
            todaySection
            Divider()
            exportSection
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 300)
    }

    private var timerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let running = store.running {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        Text(running.duration.hhmmss).font(.system(.title2, design: .monospaced))
                        Spacer()
                        Button("Stop") { store.stopRunning() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                Text(running.description).foregroundStyle(.secondary)
                    .onAppear { logger.notice("UI: running timer section appeared") }
            } else {
                TextField("What are you working on?", text: $store.draftDescription)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { start() }
                Button("Start Timer") { start() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Today").font(.headline)
                Spacer()
                Button("Add/Edit Times…") {
                    TimeEditorController.shared.show(store: store)
                }
            }
            let today = store.dailyTotals().first(where: { Calendar.current.isDateInToday($0.day) })
            Text((today?.total ?? 0).hhmmss)
                .font(.system(.body, design: .monospaced))
            ForEach(store.entries.filter { Calendar.current.isDateInToday($0.start) && !$0.isRunning }.prefix(5)) { e in
                HStack {
                    Text(e.description.isEmpty ? "(no description)" : e.description)
                        .lineLimit(1)
                    Spacer()
                    Text(e.duration.hhmmss)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var entriesInRange: [TimeEntry] {
        let cal = Calendar.current
        let from = cal.startOfDay(for: store.exportSettings.exportFrom)
        let to = cal.startOfDay(for: store.exportSettings.exportTo)
        return store.entries.filter {
            guard !$0.isRunning else { return false }
            let day = cal.startOfDay(for: $0.start)
            return day >= from && day <= to
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Export Kimai2 CSV").font(.headline)
            exportField("User", text: $store.exportSettings.user)
            exportField("Email", text: $store.exportSettings.email)
            exportField("Customer", text: $store.exportSettings.customer)
            exportField("Project", text: $store.exportSettings.project)
            exportField("Activity", text: $store.exportSettings.activity)
            Text("These values apply to all exported rows.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("From").frame(width: 60, alignment: .leading)
                DatePicker("From", selection: $store.exportSettings.exportFrom, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .labelsHidden()
            }
            HStack {
                Text("To").frame(width: 60, alignment: .leading)
                DatePicker("To", selection: $store.exportSettings.exportTo, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .labelsHidden()
            }
            if store.exportSettings.exportFrom > store.exportSettings.exportTo {
                Text("From must not be later than To.")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text("\(entriesInRange.count) entries in range")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Entries") { export(daily: false) }
                Button("Daily totals") { export(daily: true) }
            }
        }
    }

    private func exportField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func start() {
        logger.notice("UI: Start invoked")
        store.start(description: store.draftDescription, project: store.exportSettings.project,
                    activity: store.exportSettings.activity)
        logger.notice("UI: store.start returned; clearing description")
        store.draftDescription = ""
        logger.notice("UI: Start action completed")
    }

    private func export(daily: Bool) {
        let settings = store.exportSettings
        let csv = daily
            ? KimaiExporter.dailyTotalsCSV(entries: store.entries, user: settings.user, email: settings.email,
                                           customer: settings.customer, project: settings.project, activity: settings.activity,
                                           from: settings.exportFrom, to: settings.exportTo)
            : KimaiExporter.csv(entries: store.entries, user: settings.user, email: settings.email,
                                customer: settings.customer, project: settings.project, activity: settings.activity,
                                from: settings.exportFrom, to: settings.exportTo)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = daily ? "kimai-daily-totals.csv" : "kimai-timesheet.csv"
        if panel.runModal() == .OK, let url = panel.url {
            try? csv.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

struct TimeHistoryView: View {
    @EnvironmentObject var store: TimerStore
    @State private var editing: TimeEntry?
    @State private var addingEntry = false

    var body: some View {
        Group {
            if addingEntry {
                ManualTimeEntryEditor(defaultProject: store.exportSettings.project,
                                      defaultActivity: store.exportSettings.activity) {
                    addingEntry = false
                }
            } else if let editing {
                TimeEntryEditor(entry: editing) { self.editing = nil }
            } else {
                listView
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 340)
    }

    private var listView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Time entries").font(.title2)
                Spacer()
                Button("Add Entry…") { addingEntry = true }
            }
            Text("Add a missed entry, or choose Edit to correct an entry’s start and end times.")
                .foregroundStyle(.secondary)
            if store.entries.isEmpty {
                Text("No time entries yet.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.entries.sorted { $0.start > $1.start }) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.description.isEmpty ? "(no description)" : entry.description)
                                .lineLimit(1)
                            Text(entry.start.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let end = entry.end {
                                Text("To \(end.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(entry.isRunning ? "Running" : entry.duration.hhmmss)
                            .monospacedDigit()
                        Button("Edit") { editing = entry }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

struct ManualTimeEntryEditor: View {
    @EnvironmentObject var store: TimerStore
    let onClose: () -> Void
    @State private var entryDescription = ""
    private let project: String
    private let activity: String
    @State private var start: Date
    @State private var end: Date
    @State private var error: String?

    init(defaultProject: String, defaultActivity: String, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.project = defaultProject
        self.activity = defaultActivity
        let now = Date()
        _start = State(initialValue: now.addingTimeInterval(-3600))
        _end = State(initialValue: now)
    }

    private var validRange: Bool { start <= end }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add time entry").font(.title2)
            Text("Create a completed entry for time you forgot to track.")
                .foregroundStyle(.secondary)
            labeledField("Description", text: $entryDescription)
            DatePicker("Start", selection: $start, displayedComponents: [.date, .hourAndMinute])
            DatePicker("End", selection: $end, displayedComponents: [.date, .hourAndMinute])
            Text("Duration: \(max(0, end.timeIntervalSince(start)).hhmmss)")
                .monospacedDigit()
            if !validRange {
                Text("Start must not be later than end.")
                    .foregroundStyle(.red)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Entry") {
                    do {
                        try store.addEntry(description: entryDescription, project: project,
                                           activity: activity, start: start, end: end)
                        onClose()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!validRange)
            }
        }
        .datePickerStyle(.field)
    }

    private func labeledField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title).frame(width: 80, alignment: .leading)
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }
}

struct TimeEntryEditor: View {
    @EnvironmentObject var store: TimerStore
    let entry: TimeEntry
    let onClose: () -> Void
    @State private var start: Date
    @State private var end: Date
    @State private var error: String?

    init(entry: TimeEntry, onClose: @escaping () -> Void) {
        self.entry = entry
        self.onClose = onClose
        _start = State(initialValue: entry.start)
        _end = State(initialValue: entry.end ?? Date())
    }

    private var validRange: Bool { start <= (entry.isRunning ? Date() : end) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit entry times").font(.title2)
            Text(entry.description.isEmpty ? "(no description)" : entry.description)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            DatePicker("Start", selection: $start, displayedComponents: [.date, .hourAndMinute])
            if entry.isRunning {
                Text("This timer is running. Only its start time will change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                DatePicker("End", selection: $end, displayedComponents: [.date, .hourAndMinute])
                Text("Duration: \(max(0, end.timeIntervalSince(start)).hhmmss)")
                    .monospacedDigit()
            }
            if !validRange {
                Text("Start must not be later than \(entry.isRunning ? "now" : "end").")
                    .foregroundStyle(.red)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Changes") {
                    do {
                        try store.updateTimes(for: entry.id, start: start, end: entry.isRunning ? nil : end)
                        onClose()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!validRange)
            }
        }
        .datePickerStyle(.field)
    }
}

extension TimeInterval {
    var hhmmss: String {
        let t = Int(self)
        return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }
}
