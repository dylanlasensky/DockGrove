import AppKit
import EventKit
import SwiftUI

/// EventKit reads and writes used by the calendar and reminder widgets. Tests use unsaved
/// fixture items through a fake, so no real calendar or reminder is read or changed.
protocol EventStoreAccess: AnyObject {
    func requestEventAccess() async throws -> Bool
    func requestReminderAccess() async throws -> Bool
    func eventsAuthorized() -> Bool
    func eventCalendars() -> [EKCalendar]
    func events(from start: Date, to end: Date, in calendars: [EKCalendar]) -> [EKEvent]
    func incompleteReminders(_ completion: @escaping ([EKReminder]?) -> Void)
    func saveReminder(_ reminder: EKReminder) throws
}
extension EKEventStore: EventStoreAccess {
    @MainActor static let dockGroveStore = EKEventStore()
    func requestEventAccess() async throws -> Bool { try await requestFullAccessToEvents() }
    func requestReminderAccess() async throws -> Bool { try await requestFullAccessToReminders() }
    func eventsAuthorized() -> Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    func eventCalendars() -> [EKCalendar] { calendars(for: .event) }
    func events(from start: Date, to end: Date, in calendars: [EKCalendar]) -> [EKEvent] { events(matching: predicateForEvents(withStart: start, end: end, calendars: calendars)) }
    func incompleteReminders(_ completion: @escaping ([EKReminder]?) -> Void) { _ = fetchReminders(matching: predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil), completion: completion) }
    func saveReminder(_ reminder: EKReminder) throws { try save(reminder, commit: true) }
}
enum CalendarAgendaStatus {
    case initial, disconnected, denied, failed, revoked, noAccounts, chooseGoogle, unavailableSelection, emptyWeek, loaded

    var copy: (detail: String, card: String) {
        switch self {
        case .initial: return ("Connect to read calendars configured on this Mac.", "Connect your calendars")
        case .disconnected: return ("Disconnected.", "Connect your calendars")
        case .denied: return ("Calendar access was denied. Enable it in Privacy & Security > Calendars.", "Calendar access denied")
        case .failed: return ("Calendar access failed. Check macOS permissions and retry.", "Check calendar access")
        case .revoked: return ("Calendar permission was removed. Connect again when ready.", "Reconnect your calendar")
        case .noAccounts: return ("No calendars configured. Add an account in macOS Internet Accounts.", "Add a calendar account")
        case .chooseGoogle: return ("Select the calendars from your Google account below. Add the account in Internet Accounts if it is missing.", "Choose Google calendars")
        case .unavailableSelection: return ("Selected calendars are unavailable. Select another calendar.", "Choose another calendar")
        case .emptyWeek: return ("No events in the next seven days.", "Next seven days")
        case .loaded: return ("Next seven days · Syncs through macOS Calendar", "Next seven days")
        }
    }
}

@MainActor final class CalendarWidget: ObservableObject {
    private let suppliedAccess: EventStoreAccess?
    var access: EventStoreAccess { suppliedAccess ?? EKEventStore.dockGroveStore }
    /// Opens system URLs and apps. Tests record the requested URL instead.
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private let store: UserDefaults
    @Published var calendars: [EKCalendar] = []
    @Published var events: [EKEvent] = []
    @Published var selected: Set<String> { didSet { store.set(Array(selected), forKey: key); refreshIfAuthorized() } }
    @Published private(set) var agendaStatus: CalendarAgendaStatus = .initial
    var status: String { agendaStatus.copy.detail }
    @Published var connected = false {
        didSet {
            if connected != oldValue { updateMonitoring() }
        }
    }
    @Published var loading = false
    let google: Bool
    private let key: String
    private var observer: NSObjectProtocol?
    private(set) var timer: Timer?
    private var generation = 0
    init(store: UserDefaults, google: Bool = false, access: EventStoreAccess? = nil) {
        self.store = store; self.google = google
        suppliedAccess = access
        key = google ? "googleCalendarSelection" : "calendarSelection"
        selected = Set(store.stringArray(forKey: key) ?? [])
    }
    deinit {
        timer?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func updateMonitoring() {
        guard connected else {
            timer?.invalidate()
            timer = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            return
        }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: access, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshIfAuthorized() }
        }
        // The seven-day agenda also changes as time passes without an EventKit notification.
        let refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshIfAuthorized() }
        }
        refreshTimer.tolerance = 6
        timer = refreshTimer
    }

    func connect() {
        guard !loading else { return }; loading = true
        let requestID = generation
        Task { @MainActor in
            defer { if requestID == generation { loading = false } }
            do {
                let allowed = try await access.requestEventAccess()
                guard requestID == generation else { return }
                guard allowed else { disconnect(); agendaStatus = .denied; return }
                connected = true; refreshIfAuthorized(justAuthorized: true)
            } catch { guard requestID == generation else { return }; disconnect(); agendaStatus = .failed }
        }
    }
    func disconnect() { generation += 1; loading = false; connected = false; events = []; calendars = []; agendaStatus = .disconnected }
    func refreshIfAuthorized(justAuthorized: Bool = false) {
        guard connected else { return }
        guard justAuthorized || access.eventsAuthorized() else { disconnect(); agendaStatus = .revoked; return }
        calendars = access.eventCalendars().sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        guard !calendars.isEmpty else {
            events = []
            agendaStatus = .noAccounts
            return
        }
        let chosen = calendars.filter { selected.contains($0.calendarIdentifier) }
        if selected.isEmpty && !google {
            // Empty selection means all calendars only for the general Calendar widget.
            load(calendars)
        } else if chosen.isEmpty {
            events = []; agendaStatus = google ? .chooseGoogle : .unavailableSelection
        } else { load(chosen) }
    }
    private func load(_ calendars: [EKCalendar]) {
        let now = Date()
        let end = Calendar.current.date(byAdding: .day, value: 7, to: now)!
        events = access.events(from: now, to: end, in: calendars).sorted { $0.startDate < $1.startDate }
        agendaStatus = events.isEmpty ? .emptyWeek : .loaded
    }
    func select(_ calendar: EKCalendar, enabled: Bool) { if enabled { selected.insert(calendar.calendarIdentifier) } else { selected.remove(calendar.calendarIdentifier) } }
}
struct CalendarAgendaView: View {
    @Environment(\.connectionSetupAllowed) private var environmentSetupAllowed
    @ObservedObject var calendar: CalendarWidget
    /// Overrides the environment's setup permission so tests can drive both layouts directly.
    var setupAllowedOverride: Bool?
    private var setupAllowed: Bool { setupAllowedOverride ?? environmentSetupAllowed }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(calendar.status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if setupAllowed {
                if calendar.google { Text("Add Google in Internet Accounts, then allow access and select calendars below.").font(.caption) }
                Toggle("Allow calendar access", isOn: Binding(get: { calendar.connected }, set: { $0 ? calendar.connect() : calendar.disconnect() })).disabled(calendar.loading)
                    .accessibilityIdentifier("setup.calendar.access")
                Button("Open Internet Accounts") { calendar.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!) }
            } else { ConnectionSettingsButton() }
            if calendar.connected { Button("Refresh", action: calendar.connect).disabled(calendar.loading) }
            if setupAllowed && !calendar.calendars.isEmpty {
                Text(calendar.google ? "Choose Google calendars" : "Choose calendars (none selected = all)").font(.caption.bold())
                ScrollView { VStack(alignment: .leading) { ForEach(calendar.calendars, id: \.calendarIdentifier) { item in
                    Toggle("\(item.source.title) · \(item.title)", isOn: Binding(get: { calendar.selected.contains(item.calendarIdentifier) }, set: { calendar.select(item, enabled: $0) }))
                } }}.frame(maxHeight: 110)
            }
            ScrollView { LazyVStack(alignment: .leading, spacing: 14) { ForEach(Array(calendar.events.enumerated()), id: \.offset) { _, event in
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.title ?? "Untitled event").font(.headline)
                    Text(event.isAllDay ? event.startDate.formatted(date: .abbreviated, time: .omitted) + " · All day" : event.startDate.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    Text(event.calendar.title).font(.caption).foregroundStyle(.secondary)
                    if let url = event.url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") { Link("Open event link", destination: url) }
                }
            } }}.frame(maxHeight: 260)
            Button("Open Calendar") { calendar.open(URL(fileURLWithPath: "/System/Applications/Calendar.app")) }
        }
    }
}
