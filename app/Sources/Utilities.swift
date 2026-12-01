import AppKit
import SwiftUI
import EventKit
import ServiceManagement
import UniformTypeIdentifiers
import RegexBuilder

struct Bookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var address: String
    static func url(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://" + trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
}
struct Habit: Codable, Identifiable {
    var id = UUID(); var title: String; var completedDays: [String] = []
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    mutating func toggle(at date: Date) {
        let day = Self.day(date)
        if completedDays.contains(day) { completedDays.removeAll { $0 == day } }
        else { completedDays.append(day); completedDays = Array(completedDays.suffix(366)) }
    }
}
/// Parse the complete field, including the Mac’s decimal and grouping separators.
func localizedAmount(_ text: String, locale: Locale) -> Double? {
    let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let format = FloatingPointFormatStyle<Double>.number.locale(locale)
    let localized = input.wholeMatch(of: format)?.output
    guard let value = localized ?? Double(input), value.isFinite else { return nil }
    return value
}

struct UnitConversion {
    enum Category: String, CaseIterable { case length = "Length", mass = "Mass", temperature = "Temperature", data = "Data" }
    static func units(_ category: Category) -> [String] {
        switch category {
        case .length: return ["m", "km", "cm", "in", "ft", "mi"]
        case .mass: return ["kg", "g", "lb", "oz"]
        case .temperature: return ["°C", "°F", "K"]
        case .data: return ["B", "KB", "MB", "GB", "KiB", "MiB", "GiB"]
        }
    }
    static func convert(_ value: Double, from: String, to: String, category: Category) -> Double? {
        guard value.isFinite, units(category).contains(from), units(category).contains(to) else { return nil }
        if from == to { return value }
        if category == .temperature {
            let celsius = from == "°F" ? (value - 32) * (5.0 / 9) : from == "K" ? value - 273.15 : value
            let result = to == "°F" ? celsius * (9.0 / 5) + 32 : to == "K" ? celsius + 273.15 : celsius
            return result.isFinite ? result : nil
        }
        let factors: [String: Double] = ["m": 1, "km": 1000, "cm": 0.01, "in": 0.0254, "ft": 0.3048, "mi": 1609.344, "kg": 1, "g": 0.001, "lb": 0.45359237, "oz": 0.028349523125, "B": 1, "KB": 1000, "MB": 1e6, "GB": 1e9, "KiB": 1024, "MiB": 1048576, "GiB": 1073741824]
        let result = value * (factors[from]! / factors[to]!)
        return result.isFinite ? result : nil
    }
}

/// A directory snapshot. Filename comparisons and filesystem metadata reads happen once per load.
struct FolderContents: Sendable {
    private struct Entry: Sendable {
        let url: URL
        let name: String
        let modified: Date
    }
    private let byName: [Entry]
    private let byDate: [Entry]

    init(_ urls: [URL]) {
        let entries = urls.map { url in
            Entry(url: url, name: url.lastPathComponent,
                  modified: (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        byName = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Stable sorting keeps equally dated items in the Finder-style name order above.
        byDate = byName.sorted { $0.modified > $1.modified }
    }

    func items(sort: String, query: String) -> [URL] {
        let entries = sort == "Newest" ? byDate : byName
        if query.isEmpty { return entries.map(\.url) }
        return entries.compactMap { $0.name.localizedCaseInsensitiveContains(query) ? $0.url : nil }
    }
}

@MainActor final class Utilities: ObservableObject {
    let store: UserDefaults
    @Published var bookmarks: [Bookmark] { didSet { save(bookmarks, "bookmarks") } }
    @Published var habits: [Habit] { didSet { save(habits, "habits") } }
    @Published var zones: [String] { didSet { store.set(zones, forKey: "worldClockZones") } }
    @Published var water = 0
    @Published var waterGoal: Int { didSet { store.set(waterGoal, forKey: "waterGoal") } }
    @Published var waterReminder: Bool {
        didSet {
            store.set(waterReminder, forKey: "waterReminder")
            if waterReminder { nextDrink = Date().addingTimeInterval(3600) }
            else { waterDue = false }
        }
    }
    @Published var waterDue = false
    @Published var stopwatchStart: Date?
    @Published var stopwatchElapsed: TimeInterval = 0
    @Published var laps: [TimeInterval] = []
    @Published var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    @Published private(set) var sortedFolderItems: [URL] = []
    @Published private(set) var folderLoading = false
    @Published private(set) var folderError: String?
    @Published var folderQuery = "" { didSet { if oldValue != folderQuery { updateFolderItems() } } }
    @Published var folderSort = "Name" { didSet { if oldValue != folderSort { updateFolderItems() } } }
    private var folderContents: FolderContents?
    var folderHasNoResults: Bool { folderContents != nil && sortedFolderItems.isEmpty }
    private var folderRequest = 0
    private var folderLoad: (directory: URL, task: Task<Void, Never>)?
    var readFolder: @Sendable (URL) throws -> [URL] = { folder in
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles])
    }
    @Published var status: String?
    @Published var colorHex = "#FFFFFF"
    @Published var reminders: [EKReminder] = []
    @Published var remindersStatus = "Connect to view and complete Apple Reminders."
    private var remindersGeneration = 0
    @Published var loginEnabled = LoginService.status() == .enabled
    @Published var busy = false
    /// System services. Tests replace these with fakes; the defaults are the real macOS services.
    lazy var reminderStore: EventStoreAccess = EKEventStore.dockGroveStore
    var chooseDirectory: () -> URL? = SystemPicker.chooseFolder
    var sampleColor: (@escaping (NSColor?) -> Void) -> Void = SystemPicker.sampleColor
    var capture: @Sendable () -> Int32? = Utilities.interactiveCapture
    var setLoginItem: (Bool) throws -> Void = LoginService.set
    var loginStatus: () -> SMAppService.Status = LoginService.status
    var chime: () -> Void = Utilities.playChime
    private(set) var timer: Timer?
    var nextDrink = Date().addingTimeInterval(3600)
    private var waterDay = ""
    init(store: UserDefaults) {
        self.store = store
        bookmarks = Self.read([Bookmark].self, store, "bookmarks") ?? []
        habits = Self.read([Habit].self, store, "habits") ?? []
        zones = store.stringArray(forKey: "worldClockZones") ?? ["America/New_York", "Europe/London", "Asia/Tokyo"]
        waterGoal = max(1, store.object(forKey: "waterGoal") as? Int ?? 8)
        waterReminder = store.bool(forKey: "waterReminder")
        waterDay = store.string(forKey: "waterDay") ?? ""
        water = store.integer(forKey: "waterCount")
        refreshDay()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in Task { @MainActor in
            guard let self else { return }; self.refreshDay()
            if self.waterReminder && Date() >= self.nextDrink {
                self.waterDue = true; self.nextDrink = Date().addingTimeInterval(3600); self.chime()
            }
        } }
    }
    deinit { timer?.invalidate(); folderLoad?.task.cancel() }
    private static func read<T: Decodable>(_ t: T.Type, _ store: UserDefaults, _ key: String) -> T? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(t, from: $0) } }
    private func save<T: Encodable>(_ value: T, _ key: String) { if let data = try? JSONEncoder().encode(value) { store.set(data, forKey: key) } }
    func refreshDay(now: Date = Date()) {
        let day = Habit.day(now)
        if day != waterDay { water = 0; waterDay = day; store.set(day, forKey: "waterDay"); store.set(0, forKey: "waterCount") }
    }
    func drink(_ delta: Int) { refreshDay(); water = max(0, water + delta); store.set(water, forKey: "waterCount"); waterDue = false }
    static func stopwatchText(_ elapsed: TimeInterval) -> String {
        let tenths = Int(elapsed * 10)
        return String(format: "%02ld:%02ld.%ld", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
    func elapsed(at now: Date) -> TimeInterval { stopwatchElapsed + (stopwatchStart.map { max(0, now.timeIntervalSince($0)) } ?? 0) }
    func toggleStopwatch(now: Date = Date()) {
        if stopwatchStart != nil { stopwatchElapsed = elapsed(at: now); stopwatchStart = nil }
        else { stopwatchStart = now }
    }
    func resetStopwatch() { stopwatchStart = nil; stopwatchElapsed = 0; laps = [] }
    func addBookmark(title: String, address: String) -> Bool {
        guard let url = Bookmark.url(address) else { status = "Enter an http or https website address."; return false }
        bookmarks.append(Bookmark(title: title.isEmpty ? url.host! : title, address: url.absoluteString)); status = nil; return true
    }
    @discardableResult func loadFolder(_ url: URL? = nil) -> Task<Void, Never> {
        if let url {
            if url != folder {
                folderContents = nil
                sortedFolderItems = []
            }
            folder = url
            folderQuery = ""
        }
        if let active = folderLoad, active.directory == folder { return active.task }
        folderLoad?.task.cancel()
        folderRequest += 1
        folderLoading = true
        folderError = nil
        let directory = folder, request = folderRequest, read = readFolder
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let urls = try? read(directory)
            guard !Task.isCancelled else { return }
            let contents = urls.map(FolderContents.init)
            await self?.finishLoadingFolder(contents, request: request)
        }
        folderLoad = (directory, task)
        return task
    }

    private func finishLoadingFolder(_ contents: FolderContents?, request: Int) {
        guard request == folderRequest else { return }
        folderLoading = false
        folderLoad = nil
        folderContents = contents
        if contents == nil { folderError = "This folder cannot be read. Choose another folder or grant access in System Settings." }
        updateFolderItems()
    }

    private func updateFolderItems() {
        sortedFolderItems = folderContents?.items(sort: folderSort, query: folderQuery) ?? []
    }
    static func playChime() { NSSound(named: "Glass")?.play() }
    nonisolated static func interactiveCapture() -> Int32? { (try? SystemDock.run("/usr/sbin/screencapture", ["-i", "-c"]))?.0 }
    func chooseFolder() { if let url = chooseDirectory() { loadFolder(url) } }
    func openFolderItem(_ url: URL, open: (URL) -> Bool) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if values?.isDirectory == true && values?.isPackage == false {
            loadFolder(url)
        } else {
            folderError = open(url) ? nil : "Couldn’t open \(url.lastPathComponent)."
        }
    }
    func pickColor() {
        sampleColor { [weak self] color in
            guard let color = color?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
            Task { @MainActor in self?.colorHex = hex }
        }
    }
    func screenshot() {
        guard !busy else { return }; busy = true; status = "Select a region. Escape cancels. The image is copied to your clipboard."
        // Interactive system capture owns its own permission flow and cancellation UI.
        let capture = capture
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = capture()
            Task { @MainActor in self?.busy = false; self?.status = result == 0 ? "Capture finished. If you selected a region, paste the image with ⌘V." : "Capture cancelled or unavailable. Check Screen Recording permission." }
        }
    }
    /// System Settings can grant or revoke startup while DockGrove is inactive.
    /// This only reads status; returning to the app never registers a login item.
    func refreshLoginStatus() {
        let current = loginStatus()
        loginEnabled = current == .enabled
        let approval = "Approve DockGrove in System Settings > General > Login Items."
        if current == .requiresApproval { status = approval }
        else if status == approval { status = nil }
    }
    func setLogin(_ enabled: Bool) {
        do { try setLoginItem(enabled)
            status = nil
            refreshLoginStatus()
        } catch { status = "Could not change login startup. Install DockGrove in Applications and try again." }
    }
    func loadReminders() {
        remindersGeneration += 1
        let requestID = remindersGeneration
        remindersStatus = "Refreshing reminders…"
        Task { @MainActor [self] in
            do {
                let allowed = try await reminderStore.requestReminderAccess()
                guard requestID == remindersGeneration else { return }
                guard allowed else { reminders = []; remindersStatus = "Reminders permission was not granted."; return }
                reminderStore.incompleteReminders { [weak self] items in
                    Task { @MainActor in
                        guard let self, requestID == self.remindersGeneration else { return }
                        guard let items else { self.reminders = []; self.remindersStatus = "Reminders could not be loaded. Refresh to try again."; return }
                        self.reminders = items.filter { !$0.isCompleted }.sorted { ($0.title ?? "") < ($1.title ?? "") }
                        self.remindersStatus = self.reminders.isEmpty ? "No incomplete reminders." : "Incomplete reminders · Refresh to sync changes"
                    }
                }
            } catch {
                guard requestID == remindersGeneration else { return }
                reminders = []; remindersStatus = "Reminders are unavailable. Check permission in System Settings."
            }
        }
    }
    func completeReminder(_ reminder: EKReminder) {
        guard !reminder.isCompleted else { return }
        reminder.isCompleted = true
        do {
            try reminderStore.saveReminder(reminder)
            // A read started before this save must not put the completed item back.
            remindersGeneration += 1
            reminders.removeAll { $0.calendarItemIdentifier == reminder.calendarItemIdentifier }
            remindersStatus = reminders.isEmpty ? "No incomplete reminders." : "Incomplete reminders · Refresh to sync changes"
        }
        catch { reminder.isCompleted = false; remindersStatus = "Could not save this reminder. Refresh and try again." }
    }
}

/// Modal system pickers. Callers expose instance seams so tests never present them.
@MainActor struct SystemPicker {
    let allowedContentTypes: [UTType]
    static func run(_ panel: NSOpenPanel) -> URL? { panel.runModal() == .OK ? panel.url : nil }
    /// Panels are created only here, so tests that replace these never start the panel service.
    static func chooseFolder() -> URL? { let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; return run(p) }
    func chooseFile(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if !allowedContentTypes.isEmpty { panel.allowedContentTypes = allowedContentTypes }
        panel.message = message
        return Self.run(panel)
    }
    static func sampleColor(_ handler: @escaping (NSColor?) -> Void) { NSColorSampler().show(selectionHandler: handler) }
}
/// The app's login item. `set` registers or unregisters DockGrove with macOS.
enum LoginService {
    static func status() -> SMAppService.Status { SMAppService.mainApp.status }
    static func set(_ enabled: Bool) throws { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
}

/// Other apps' login items, for the Dock menu's Options ▸ Open at Login. SMAppService only covers DockGrove
/// itself and there is no other public API, so this scripts System Events (macOS asks once for Automation access).
/// Tests replace `read` and `write`, so they never touch the real login items.
@MainActor enum AppLoginItems {
    /// Reads the paths of every login item, then calls back on the main actor; nil when System Events refused.
    static var read: (@escaping @MainActor (Set<String>?) -> Void) -> Void = AppLoginItems.scriptedRead
    /// Adds or removes an app's login item, then calls back on the main actor with whether it worked.
    static var write: (URL, Bool, @escaping @MainActor (Bool) -> Void) -> Void = AppLoginItems.scriptedWrite
    /// When `read` last ran, so hovering tiles re-reads at most every half minute.
    static var lastRead: Date?
    static func scriptedRead(_ done: @escaping @MainActor (Set<String>?) -> Void) {
        let args = ["-e", "tell application \"System Events\" to set p to path of every login item",
                    "-e", "set AppleScript's text item delimiters to linefeed", "-e", "return p as text"]
        DispatchQueue.global(qos: .utility).async {
            let result = try? SystemDock.run("/usr/bin/osascript", args)
            let paths = result.flatMap { $0.0 == 0 ? String(data: $0.1, encoding: .utf8) : nil }
                .map { Set($0.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }) }
            Task { @MainActor in done(paths) }
        }
    }
    static func scriptedWrite(_ url: URL, _ enabled: Bool, _ done: @escaping @MainActor (Bool) -> Void) {
        let change = enabled ? "make login item at end with properties {path:item 1 of argv, hidden:false}" : "delete (every login item whose path is item 1 of argv)"
        let args = ["-e", "on run argv", "-e", "tell application \"System Events\"", "-e", change, "-e", "end tell", "-e", "end run", url.path]
        DispatchQueue.global(qos: .userInitiated).async {
            let worked = (try? SystemDock.run("/usr/bin/osascript", args))?.0 == 0
            Task { @MainActor in done(worked) }
        }
    }
}

extension DockModel {
    func isDockGrove(_ app: DockApp) -> Bool { app.id == Bundle.main.bundleURL.standardizedFileURL.path }
    /// DockGrove's own login item comes from SMAppService; other apps' from the System Events cache.
    func opensAtLogin(_ app: DockApp) -> Bool { isDockGrove(app) ? toolkit.utilities.loginEnabled : appLoginItems.contains(app.id) }
    func setOpensAtLogin(_ app: DockApp, _ enabled: Bool) {
        if isDockGrove(app) { toolkit.utilities.setLogin(enabled); objectWillChange.send(); return }
        AppLoginItems.write(app.url, enabled) { [weak self] worked in
            guard let self else { return }
            guard worked else { systemError = "Could not change whether \(app.name) opens at login. Allow DockGrove to control System Events in System Settings > Privacy & Security > Automation."; return }
            if enabled { appLoginItems.insert(app.id) } else { appLoginItems.remove(app.id) }
        }
    }
    /// Re-reads other apps' login items, but only once Open at Login has been used, so hovering never prompts for Automation access.
    func refreshLoginItems(now: Date = Date()) {
        guard defaults.object(forKey: "appLoginItems") != nil, now.timeIntervalSince(AppLoginItems.lastRead ?? .distantPast) > 30 else { return }
        AppLoginItems.lastRead = now
        AppLoginItems.read { [weak self] paths in
            if let paths { self?.appLoginItems = Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }) }
        }
    }
}

enum TestEnvironment {
    /// True inside an `xcodebuild test` host process.
    static let isXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}
