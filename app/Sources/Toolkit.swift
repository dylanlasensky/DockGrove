import AppKit
import CoreFoundation
import CoreTransferable
import WeatherKit
import SwiftUI
import Combine
import EventKit
import IOKit.ps

extension Timer {
    @MainActor static func widgetRefresh(every interval: TimeInterval, perform: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { perform() }
        }
        timer.tolerance = interval * 0.1
        return timer
    }
}

/// A bookmark follows Finder moves. The file number distinguishes an original from a
/// different document that later takes the same name.
struct ShelfFileReference: Codable, Equatable, Sendable, Transferable {
    struct Identity: Codable, Equatable, Sendable {
        let fileNumber: UInt64
        let volume: String?

        init?(at url: URL, volumeUUID: (URL) throws -> String? = { try $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString }) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let number = attrs[.systemFileNumber] as? NSNumber else { return nil }
            fileNumber = number.uint64Value
            let uuid = try? volumeUUID(url)
            volume = uuid ?? (attrs[.systemNumber] as? NSNumber)?.stringValue
        }
    }

    /// A document ID can survive a save, but macOS can also assign it to a new file at
    /// the old name. Recognize a replacement only when the original creation date survived too.
    struct DocumentStamp: Codable, Equatable, Sendable {
        let identifier: Int
        let created: Date

        init?(at url: URL) {
            let location = URL(fileURLWithPath: url.path)
            guard let values = try? location.resourceValues(forKeys: [.documentIdentifierKey, .creationDateKey]),
                  let identifier = values.documentIdentifier, identifier > 0, let created = values.creationDate else { return nil }
            self.identifier = identifier
            self.created = created
        }
    }

    let path: String
    let identity: Identity?
    let documentStamp: DocumentStamp?
    let bookmark: Data?
    let fileReference: String?

    init?(url: URL) {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        path = url.path
        identity = Identity(at: url)
        documentStamp = DocumentStamp(at: url)
        fileReference = CFURLCreateFileReferenceURL(nil, url as CFURL, nil).map { CFURLGetString($0.takeRetainedValue()) as String }
        bookmark = try? url.bookmarkData(options: [.withoutImplicitSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve() -> URL? {
        let lastURL = URL(fileURLWithPath: path)
        if let identity, Identity(at: lastURL) == identity { return lastURL }
        if let identity, let fileReference, let ref = CFURLCreateWithString(nil, fileReference as CFString, nil),
           let location = CFURLCreateFilePathURL(nil, ref, nil)?.takeRetainedValue() {
            let found = location as URL
            if Identity(at: found) == identity { return found }
        }
        var stale = false
        guard let bookmark,
              let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        guard let identity else { return !stale && FileManager.default.fileExists(atPath: found.path) ? found : nil }
        guard let current = Identity(at: found) else { return nil }
        if current == identity { return found }
        guard let volume = identity.volume, current.volume == volume, let documentStamp,
              found.standardizedFileURL == lastURL.standardizedFileURL,
              DocumentStamp(at: found) == documentStamp else { return nil }
        // A bookmark may spell /var as /private/var. A save at the same location
        // should keep this row and its keyboard focus under the existing key.
        return lastURL
    }

    // The system may request a share after its menu opens. Resolve the original at handoff time.
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (reference: Self) -> URL in
            guard let url = reference.resolve() else { throw CocoaError(.fileNoSuchFile) }
            return url
        })
    }
}

struct TaskItem: Codable, Identifiable { var id = UUID(); var title: String; var done = false }
private struct FocusSession: Codable {
    let duration: Int
    let remaining: Int
    let end: Date?
    let paused: Bool
    let finished: Bool
}
struct DockProfile: Codable, Identifiable {
    static let maximumBackupBytes = 16 * 1024 * 1024
    static let maximumBackupCount = 5_000
    var showClock: Bool? = nil
    var showUsageCard: Bool? = nil
    var showApplicationsStack: Bool? = nil
    var id = UUID(); var name: String; var apps: [String]; var widgets: [String]; var accent: String; var size: Double; var richWidgets: Bool? = nil; var theme: String? = nil; var widthFraction: Double? = nil; var alignment: Double? = nil; var elevation: Double? = nil; var edge: String? = nil; var albumColors: Bool? = nil; var entryOrder: [String]? = nil; var widgetShapes: [String: String]? = nil; var toolbarHeight: Double? = nil; var fitToolbarToContent: Bool? = nil

    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
    }

    struct Row: Identifiable {
        let profile: DockProfile
        let title: String
        var id: UUID { profile.id }
    }

    static func rows(for profiles: [DockProfile], matching query: String = "") -> [Row] {
        var rows = profiles.map { profile in
            let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return Row(profile: profile, title: name.isEmpty ? "Untitled layout" : name)
        }
        let groups = Dictionary(grouping: rows.indices, by: { nameKey(rows[$0].title) })
        for group in groups.values where group.count > 1 {
            for (ordinal, index) in group.enumerated() {
                let row = rows[index]
                rows[index] = Row(profile: row.profile, title: "\(row.title) · \(ordinal + 1) of \(group.count)")
            }
        }
        // Number identical display names in the complete collection before filtering.
        let terms = AppSearchIndex.fold(query).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return rows }
        return rows.filter { row in
            let description = AppSearchIndex.fold(row.title + " " + row.profile.detail)
            return terms.allSatisfy { description.contains($0) }
        }
    }

    var detail: String {
        [theme, accent, apps.count == 1 ? "1 app" : "\(apps.count) apps"].compactMap { $0 }.joined(separator: " · ")
    }
}
@MainActor final class Toolkit: ObservableObject {
    @Published var note: String { didSet { store.set(note, forKey: "quickNote") } }
    @Published var tasks: [TaskItem] { didSet { save(tasks, "tasks") } }
    @Published var files: [String] {
        didSet {
            store.set(files, forKey: "shelfFiles")
            let remaining = Set(files)
            let removed = oldValue.filter { !remaining.contains($0) }
            if !removed.isEmpty {
                for key in removed { shelfReferences.removeValue(forKey: key) }
                save(shelfReferences, "shelfReferences")
            }
        }
    }
    private(set) var shelfReferences: [String: ShelfFileReference] = [:]
    @Published private(set) var shelfRelinkRevision = 0
    private var removedShelfItems: [(index: Int, key: String, reference: ShelfFileReference?)] = []
    @Published private(set) var shelfUndoTitle: String?
    var chooseShelfReplacement: (URL) -> URL? = { lastLocation in
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.directoryURL = lastLocation.deletingLastPathComponent()
        panel.prompt = "Reconnect"
        panel.message = "Choose the file or folder to use for “" + lastLocation.lastPathComponent + "”."
        return panel.runModal() == .OK ? panel.url : nil
    }
    @Published var enabled: [String] {
        didSet {
            store.set(enabled, forKey: "widgets")
            if enabled.contains(ToolKind.system.rawValue) != oldValue.contains(ToolKind.system.rawValue) {
                systemConfigurationChanged()
            }
            startEnabledUsage()
            if !enabled.contains("claudeCodeUsage") && !enabled.contains("anthropicUsage") { claudeCodeUsage.stop() }
            if !enabled.contains("geminiUsage") { geminiUsage.stop() }
        }
    }
    @Published var profiles: [DockProfile] { didSet { save(profiles, "profiles") } }
    @Published var widgetShapes: [String: String] {
        didSet {
            store.set(widgetShapes, forKey: "widgetShapes")
            if oldValue[ToolKind.system.rawValue] != widgetShapes[ToolKind.system.rawValue] { systemConfigurationChanged() }
        }
    }
    @Published var richWidgets: Bool {
        didSet {
            store.set(richWidgets, forKey: "richWidgets")
            if oldValue != richWidgets { systemConfigurationChanged() }
        }
    }
    @Published var autoHide: Bool { didSet { store.set(autoHide, forKey: "autoHide") } }
    @Published var hideOnOverlap: Bool { didSet { store.set(hideOnOverlap, forKey: "hideOnOverlap") } }
    @Published var showRunning: Bool { didSet { store.set(showRunning, forKey: "showRunning") } }
    @Published var edge: String { didSet { store.set(edge, forKey: "edge") } }
    @Published var screenIndex: Int { didSet { store.set(screenIndex, forKey: "screenIndex") } }
    @Published var clipboardEnabled = false { didSet { updateTickSchedule() } }
    /// Clipboard history source; tests substitute a private named pasteboard.
    var pasteboard = NSPasteboard.general
    /// System side effects, replaceable so tests never show panels or reach Apple Weather.
    var chooseFiles: () -> [URL] = Toolkit.runFilePanel
    var weatherFetch: (@MainActor (String) async throws -> WeatherSnapshot)?
    var canRefreshWeather: Bool { weatherFetch != nil || AppleWeatherClient.hasEntitlement }
    var weatherLocale: Locale = .autoupdatingCurrent
    var applicationRoots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
    static func runFilePanel() -> [URL] {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }
    @Published var clipboard: [String] = []
    @Published var weatherCity = "" {
        didSet {
            if weatherCity != oldValue {
                weatherRequestRevision &+= 1
                weatherSnapshot = nil
                weatherText = "Choose a city"
                weatherDetail = ""
            }
        }
    }
    @Published var weatherSnapshot: WeatherSnapshot?
    private var weatherRequestRevision: UInt = 0
    private var loadingWeatherRevision: UInt?
    @Published var weatherText = "Choose a city"
    @Published var weatherDetail = ""
    @Published var weatherLoading = false
    @Published var query = ""
    @Published var draftTask = ""
    @Published var profileName = ""
    /// Assigning apps directly (instead of scanning) rebuilds the search index to match.
    @Published var applications: [DockApp] = [] {
        didSet {
            guard appIndex.apps != applications else { return }
            appIndex = AppSearchIndex(applications.map { AppSearchIndex.Record(path: $0.url.path, name: $0.name, bundleIdentifier: Bundle(url: $0.url)?.bundleIdentifier, modified: nil, aliases: [], lookups: [:]) })
        }
    }
    @Published var seconds = 25 * 60
    @Published var focusEnd: Date? { didSet { updateTickSchedule() } }
    @Published var focusFinished = false
    @Published private(set) var focusPaused = false
    private(set) var focusDuration = 25 * 60
    private let focusClock: () -> Date
    @Published var battery = "Desktop"
    @Published var memory = ""
    @Published var storage = ""
    let pet: Companion
    let monitor = SystemMonitor()
    // A chart and one or more detail panels can be mounted independently on the Dock and notch.
    enum SystemReader { case chart, details }
    private var systemReaders: [UUID: SystemReader] = [:]
    let audio = AudioControl()
    let currency = CurrencyWidget()
    let voiceMemo = VoiceMemo()
    let groups: AppGroups
    private var observers = Set<AnyCancellable>()
    let calendar: CalendarWidget
    let googleCalendar: CalendarWidget
    let spotify = MusicPlayer(name: "Spotify", bundleID: "com.spotify.client")
    let appleMusic = MusicPlayer(name: "Apple Music", bundleID: "com.apple.Music")
    let windows = WindowManager()
    let claudeCodeUsage = LocalAIWidget(.claude)
    /// Usage limits refresh while the widget is on any Dock page, not only while its card is on screen.
    func startEnabledUsage() { if canAccess(.claudeCodeUsage) && (enabled.contains(ToolKind.claudeCodeUsage.rawValue) || enabled.contains(ToolKind.anthropicUsage.rawValue)) { claudeCodeUsage.start() } }
    let geminiUsage = LocalAIWidget(.gemini)
    let openaiUsage = AIUsageWidget(.openai)
    let anthropicUsage = AIUsageWidget(.anthropic)
    let cursorUsage = AIUsageWidget(.cursor)
    let github: GitHubWidget
    let utilities: Utilities
    let store: UserDefaults
    private(set) var tick: Timer?
    private var pasteboardChange = 0
    private var capturesClipboard = false
    private static let maintenanceInterval: TimeInterval = 15
    private let uptime: () -> TimeInterval
    private var nextMaintenance: TimeInterval
    /// Whether StoreKit tiers gate widgets; a build setting, injectable so both modes are testable.
    let purchasesEnabled: Bool
    init(store: UserDefaults = .standard, purchasesEnabled: Bool = PurchaseConfiguration.enabled,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         focusClock: @escaping () -> Date = Date.init) {
        self.store = store
        self.purchasesEnabled = purchasesEnabled
        self.focusClock = focusClock
        self.uptime = uptime
        nextMaintenance = uptime() + Self.maintenanceInterval
        pet = Companion(defaults: store)
        groups = AppGroups(defaults: store)
        widgetShapes = WidgetShapeStyle.validated(store.dictionary(forKey: "widgetShapes") as? [String: String] ?? [:])
        richWidgets = store.object(forKey: "richWidgets") as? Bool ?? true
        calendar = CalendarWidget(store: store)
        googleCalendar = CalendarWidget(store: store, google: true)
        utilities = Utilities(store: store)
        github = GitHubWidget(store: store)
        note = store.string(forKey: "quickNote") ?? ""
        tasks = Self.decode([TaskItem].self, store: store, key: "tasks") ?? []
        profiles = Self.decode([DockProfile].self, store: store, key: "profiles") ?? []
        files = store.stringArray(forKey: "shelfFiles") ?? []
        shelfReferences = Self.decode([String: ShelfFileReference].self, store: store, key: "shelfReferences") ?? [:]
        enabled = store.stringArray(forKey: "widgets") ?? ["search", "focus", "tasks"]
        hideOnOverlap = store.object(forKey: "hideOnOverlap") as? Bool ?? true
        autoHide = store.bool(forKey: "autoHide"); showRunning = store.object(forKey: "showRunning") as? Bool ?? true
        edge = store.string(forKey: "edge") ?? "Bottom"; screenIndex = store.integer(forKey: "screenIndex")
        for publisher in [pet.objectWillChange, claudeCodeUsage.objectWillChange, geminiUsage.objectWillChange, audio.objectWillChange, currency.objectWillChange, voiceMemo.objectWillChange, groups.objectWillChange, calendar.objectWillChange, googleCalendar.objectWillChange, spotify.objectWillChange, appleMusic.objectWillChange, openaiUsage.objectWillChange, anthropicUsage.objectWillChange, cursorUsage.objectWillChange] {
            publisher.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
        }
        NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.formatWeather() }.store(in: &observers)
        if let saved = Self.decode(FocusSession.self, store: store, key: "focusSession"),
           (0...86_400).contains(saved.duration), (0...saved.duration).contains(saved.remaining) {
            focusDuration = saved.duration
            seconds = saved.remaining
            focusEnd = saved.end
            focusPaused = saved.paused
            focusFinished = saved.finished
            updateFocus(sound: false)
        }
        systemConfigurationChanged()
        updateTickSchedule()
    }
    deinit { tick?.invalidate() }
    private static func decode<T: Decodable>(_ type: T.Type, store: UserDefaults, key: String) -> T? {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    private func save<T: Encodable>(_ value: T, _ key: String) { if let data = try? JSONEncoder().encode(value) { store.set(data, forKey: key) } }
    func canAccess(_ kind: ToolKind) -> Bool {
        (purchasesEnabled || LicenseManager.shared.permitsFeatures) && (!purchasesEnabled || PurchaseManager.shared.tier >= kind.requiredAccess)
    }
    func stopLockedWidgets() {
        updateTickSchedule()
        systemConfigurationChanged()
        if !canAccess(.claudeCodeUsage) { claudeCodeUsage.stop() }
        if !canAccess(.geminiUsage) { geminiUsage.stop() }
        if !canAccess(.clipboard) { clipboard = [] }
    }
    func toggle(_ kind: ToolKind, _ value: Bool) { guard !value || canAccess(kind) else { return }; if value { if !enabled.contains(kind.rawValue) { enabled.append(kind.rawValue) } } else { enabled.removeAll { $0 == kind.rawValue } } }
    private func updateTickSchedule() {
        let capture = clipboardEnabled && canAccess(.clipboard)
        if capture != capturesClipboard {
            capturesClipboard = capture
            if capture { pasteboardChange = pasteboard.changeCount }
        }
        let interval: TimeInterval = focusEnd != nil || capture ? 1 : Self.maintenanceInterval
        guard tick?.isValid != true || tick?.timeInterval != interval else { return }
        tick?.invalidate()
        // Switching modes near a care update must not postpone it another 15 seconds.
        let first = min(interval, max(0, nextMaintenance - uptime()))
        let timer = Timer(fire: Date(timeIntervalSinceNow: first), interval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickNow() }
        }
        timer.tolerance = interval * 0.1
        tick = timer
        RunLoop.main.add(timer, forMode: .default)
    }

    func clearClipboardHistory() {
        // A copy made before Clear may still be waiting for the next poll.
        if capturesClipboard { pasteboardChange = pasteboard.changeCount }
        clipboard.removeAll()
    }

    func tickNow() {
        let now = uptime()
        let maintenanceDue = now >= nextMaintenance
        if maintenanceDue {
            // Keep the original cadence after a late fire or sleep. The pet advances once using elapsed time.
            let intervals = ((now - nextMaintenance) / Self.maintenanceInterval).rounded(.down) + 1
            nextMaintenance += intervals * Self.maintenanceInterval
        }
        updateFocus(sound: true)
        if maintenanceDue {
            sampleSystemIfNeeded()
            pet.tick()
            utilities.updateWater()
        }
        if capturesClipboard && canAccess(.clipboard) && pasteboard.changeCount != pasteboardChange {
            pasteboardChange = pasteboard.changeCount
            let forbidden = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
            guard pasteboard.types?.contains(where: { forbidden.contains($0.rawValue) }) != true,
                  let value = pasteboard.string(forType: .string), !value.isEmpty, value.utf8.count < 100_000 else { return }
            clipboard.removeAll { $0 == value }; clipboard.insert(value, at: 0); clipboard = Array(clipboard.prefix(20))
        }
    }
    var timerText: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    var focusActionTitle: String { focusEnd != nil ? "Pause" : (focusPaused ? "Resume" : "Start") }

    private func saveFocus() {
        save(FocusSession(duration: focusDuration, remaining: seconds, end: focusEnd, paused: focusPaused, finished: focusFinished), "focusSession")
    }

    private func updateFocus(sound: Bool) {
        guard let end = focusEnd else { return }
        let remaining = Int(min(Double(focusDuration), max(0, ceil(end.timeIntervalSince(focusClock())))))
        if remaining != seconds { seconds = remaining }
        if remaining == 0 {
            focusEnd = nil
            focusPaused = false
            focusFinished = true
            saveFocus()
            pet.state.reward()
            if sound { NSSound(named: "Glass")?.play() }
        }
    }

    func toggleTimer() {
        if focusEnd != nil {
            updateFocus(sound: true)
            guard focusEnd != nil else { return }
            focusEnd = nil
            focusPaused = true
        } else {
            if focusDuration == 0 { focusDuration = 25 * 60 }
            if seconds == 0 { seconds = focusDuration }
            focusFinished = false
            focusPaused = false
            focusEnd = focusClock().addingTimeInterval(Double(seconds))
        }
        saveFocus()
    }

    func resetTimer(_ minutes: Int) {
        focusEnd = nil
        focusPaused = false
        focusFinished = false
        focusDuration = min(1_440, max(0, minutes)) * 60
        seconds = focusDuration
        saveFocus()
    }
    func addTask() { let text = draftTask.trimmingCharacters(in: .whitespacesAndNewlines); guard !text.isEmpty else { return }; tasks.append(TaskItem(title: text)); draftTask = "" }
    func addFiles() {
        for url in chooseFiles() { addFile(url) }
    }
    func addFile(_ url: URL) {
        guard url.isFileURL else { return }
        if files.contains(url.path), let tracked = shelfReferences[url.path],
           let moved = tracked.resolve(), moved.path != url.path {
            updateShelfLocation(url.path, to: moved)
        }
        guard !files.contains(url.path) else { return }
        let reference = ShelfFileReference(url: url)
        if let identity = reference?.identity,
           shelfReferences.values.contains(where: { $0.identity == identity }) { return }
        files.append(url.path)
        remember(reference, for: url.path)
    }

    func lastKnownShelfURL(_ key: String) -> URL { URL(fileURLWithPath: shelfReferences[key]?.path ?? key) }

    func shelfFile(at key: String) -> URL? {
        guard files.contains(key) else { return nil }
        if let reference = shelfReferences[key] { return reference.resolve() }
        return FileManager.default.fileExists(atPath: key) ? URL(fileURLWithPath: key) : nil
    }

    /// Resolve visible rows away from the main thread, including legacy path-only shortcuts.
    func refreshShelfFile(_ key: String) async -> URL? {
        guard files.contains(key) else { return nil }
        let previous = shelfReferences[key]
        let (url, updated) = await Task.detached(priority: .utility) {
            if let previous {
                let url = previous.resolve()
                let updated = url.flatMap { resolved -> ShelfFileReference? in
                    // Refresh after a move or recognized save. Older shortcuts can acquire a
                    // document stamp while their original file is still identifiable.
                    let current = ShelfFileReference.Identity(at: resolved)
                    guard resolved.path != previous.path || current != previous.identity ||
                            (previous.documentStamp == nil && ShelfFileReference.DocumentStamp(at: resolved) != nil) else { return nil }
                    guard let next = ShelfFileReference(url: resolved), next.identity == current,
                          previous.resolve()?.standardizedFileURL == resolved.standardizedFileURL else { return nil }
                    return next
                }
                return (url, updated)
            }
            let original = URL(fileURLWithPath: key)
            let reference = ShelfFileReference(url: original)
            return (reference == nil ? nil : original, reference)
        }.value
        guard !Task.isCancelled, files.contains(key), shelfReferences[key] == previous else { return shelfFile(at: key) }
        if let url, let updated, url.path != key {
            updateShelfLocation(key, to: url, reference: updated)
        } else { remember(updated, for: key) }
        return url
    }

    @discardableResult func reconnectShelfFile(_ key: String, to chosen: URL) -> Bool {
        guard files.contains(key), let reference = ShelfFileReference(url: chosen) else { return false }
        // Legacy rows can already occupy the destination before their bookmarks are loaded.
        if key != chosen.path && files.contains(chosen.path) { return false }
        if let identity = reference.identity,
           shelfReferences.contains(where: { $0.key != key && $0.value.identity == identity }) { return false }
        updateShelfLocation(key, to: chosen, reference: reference)
        shelfRelinkRevision &+= 1
        return true
    }

    func removeShelfFiles(_ keys: Set<String>) {
        let items = files.enumerated().compactMap { index, key in
            keys.contains(key) ? (index, key, shelfReferences[key]) : nil
        }
        guard !items.isEmpty else { return }
        removedShelfItems = items
        shelfUndoTitle = items.count == 1 ? "Undo removal" : "Undo clear"
        files.removeAll { keys.contains($0) }
    }

    func undoShelfRemoval() {
        guard !removedShelfItems.isEmpty else { return }
        var restored = files
        var references = shelfReferences
        for item in removedShelfItems {
            if restored.contains(item.key) { continue }
            if let identity = item.reference?.identity, references.values.contains(where: { $0.identity == identity }) { continue }
            restored.insert(item.key, at: min(item.index, restored.count))
            references[item.key] = item.reference
        }
        shelfReferences = references
        save(references, "shelfReferences")
        files = restored
        removedShelfItems.removeAll()
        shelfUndoTitle = nil
    }

    private func updateShelfLocation(_ key: String, to url: URL, reference: ShelfFileReference? = nil) {
        let next = reference ?? ShelfFileReference(url: url)
        if key != url.path, let index = files.firstIndex(of: key), !files.contains(url.path) {
            remember(next, for: url.path)
            files[index] = url.path
        } else { remember(next, for: key) }
    }

    private func remember(_ reference: ShelfFileReference?, for key: String) {
        guard let reference, reference != shelfReferences[key] else { return }
        shelfReferences[key] = reference
        save(shelfReferences, "shelfReferences")
    }
    @Published private(set) var scanningApps = false
    @Published private(set) var appIndex = AppSearchIndex()
    lazy var appIndexStore = AppIndexStore.shared
    private var lastApplicationScan: TimeInterval?
    /// Reopening a picker can reuse a recent discovery pass. Refresh is always immediate.
    func scanApplications(force: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !scanningApps else { return }
        if !force, let lastApplicationScan, now - lastApplicationScan < 15 { return }
        lastApplicationScan = now
        scanningApps = true
        let roots = applicationRoots
        let store = appIndexStore
        Task {
            // Show the cached catalog at once, then reconcile it with the disk.
            let cached = await Task.detached(priority: .userInitiated) { store.load() }.value
            if applications.isEmpty, !cached.isEmpty { publish(AppSearchIndex(cached)) }
            let scanned = await Task.detached(priority: .utility) {
                Self.applicationRecords(roots, cached: cached, seeds: store.seedAliases())
            }.value
            // If the user launched another result while the file was being reconciled, read
            // through that selection before publishing. All catalog I/O stays off the main actor.
            var revision: UUID
            var records: [AppSearchIndex.Record]
            repeat {
                revision = appIndex.revision
                records = await Task.detached(priority: .utility) { store.reconcile(scanned) }.value
            } while revision != appIndex.revision
            if records != appIndex.records { publish(AppSearchIndex(records)) }
            scanningApps = false
        }
    }
    private func publish(_ index: AppSearchIndex) {
        appIndex = index
        if applications != index.apps { applications = index.apps }
    }
    /// Remember that `query` led to `app`, so the next identical search ranks it first.
    func recordLaunch(_ app: DockApp, query: String) {
        guard let base = appIndex.record(for: app),
              let next = appIndex.recordingLaunch(of: app, query: query) else { return }
        appIndex = next
        appIndexStore.recordLaunch(of: base, query: query)
    }
    /// Unchanged bundles keep their cached record; new or modified ones are re-read, keeping their aliases and lookups.
    /// New apps start with aliases from the bundled seed, matched by bundle identifier, then name.
    nonisolated static func applicationRecords(_ roots: [String], cached: [AppSearchIndex.Record] = [], seeds: [String: [String]] = [:]) -> [AppSearchIndex.Record] {
        var found: [URL: (modified: Date?, isLink: Bool)] = [:]
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let codePackages: Set<String> = ["appex", "bundle", "framework", "plugin", "xpc"]
        func include(_ url: URL, values: URLResourceValues?) {
            guard DockApp(url: url).isAvailable else { return }
            // The YAML stores Unix seconds. Normalize once to that precision so unchanged
            // bundles don't get re-read or trigger an index rewrite on every refresh.
            let modified = values?.contentModificationDate.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }
            found[url.standardizedFileURL] = (modified, values?.isSymbolicLink == true)
        }
        for root in roots {
            guard let iterator = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in iterator {
                let ext = url.pathExtension.lowercased()
                guard ext == "app" || codePackages.contains(ext) else { continue }
                let values = try? url.resourceValues(forKeys: keys)
                if values?.isDirectory == true, values?.isSymbolicLink != true, values?.isPackage != true {
                    // Only prune a directory the enumerator would actually descend into.
                    iterator.skipDescendants()
                }
                if ext == "app" { include(url, values: values) }
            }
        }
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        include(finder, values: try? finder.resourceValues(forKeys: keys))
        var links: [URL: [String]] = [:]
        if found.values.contains(where: { $0.isLink }) {
            let locations = Dictionary(grouping: found.keys, by: DockApp.installationPath)
            for (location, group) in locations where group.count > 1 || found[group[0]]?.isLink == true {
                let ordered = group.sorted { lhs, rhs in
                    let leftIsLink = found[lhs]?.isLink == true, rightIsLink = found[rhs]?.isLink == true
                    return leftIsLink == rightIsLink ? lhs.path < rhs.path : !leftIsLink
                }
                let preferred = ordered[0]
                links[preferred] = ordered.dropFirst().map(\.path)
                // Sometimes the only entry in Applications is a link to a bundle on another drive.
                if !ordered.contains(where: { $0.standardizedFileURL.path == location }) {
                    links[preferred]?.append(location)
                }
                for link in ordered.dropFirst() { found.removeValue(forKey: link) }
            }
        }
        let previous = AppSearchIndex(cached)
        let installedPaths = Set(found.keys.map(\.path))
        let records = found.map { url, location -> AppSearchIndex.Record in
            let old = previous.record(atPath: url.path).flatMap { record in
                record.canSupplyHistory(for: url.path, installedPaths: installedPaths) ? record : nil
            }
            let linkedPaths = links[url] ?? []
            let app = DockApp(url: url)
            if var old, old.path == url.path, old.modified == location.modified {
                if !old.checkedFinderName {
                    // Repair the exact label older versions generated. A custom catalog name survives.
                    let finderName = app.finderName
                    if old.name == finderName.replacingOccurrences(of: ".app", with: "") {
                        old.name = DockApp.name(for: url, finderName: finderName)
                    }
                    old.checkedFinderName = true
                }
                old.linkedPaths = linkedPaths
                return old
            }
            let name = app.name
            let bundle = Bundle(url: url)?.bundleIdentifier
            let aliases = old?.aliases ?? bundle.flatMap { seeds[AppSearchIndex.fold($0)] } ?? seeds[AppSearchIndex.fold(name)] ?? []
            return AppSearchIndex.Record(path: url.path, name: name, bundleIdentifier: bundle, modified: location.modified, aliases: aliases, lookups: old?.lookups ?? [:], linkedPaths: linkedPaths, checkedFinderName: true)
        }
        return records.sorted {
            let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
            return comparison == .orderedSame ? $0.path < $1.path : comparison == .orderedAscending
        }
    }
    func beginSystemReading(_ id: UUID, showing reader: SystemReader) {
        let hadDetails = systemReaders.values.contains(.details)
        systemReaders[id] = reader
        reconcileSystemSampling()
        if reader == .details && !hadDetails { sampleSystemIfNeeded() }
    }

    func endSystemReading(_ id: UUID) {
        systemReaders.removeValue(forKey: id)
        reconcileSystemSampling()
    }

    private var systemChartPinned: Bool {
        enabled.contains(ToolKind.system.rawValue) && richWidgets && shape(for: .system) == .rounded
    }

    private func systemConfigurationChanged() {
        reconcileSystemSampling()
        sampleSystemIfNeeded()
    }

    private func reconcileSystemSampling() {
        if (systemChartPinned || !systemReaders.isEmpty) && canAccess(.system) {
            monitor.start()
        } else {
            monitor.stop()
        }
    }

    private func sampleSystemIfNeeded() {
        let details = systemReaders.values.contains(.details)
        let batteryCaption = enabled.contains(ToolKind.system.rawValue) && !systemChartPinned
        guard (details || batteryCaption) && canAccess(.system) else { return }
        if details {
            if memory.isEmpty {
                memory = ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory) + " RAM installed"
            }
            if let data = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()), let free = data[.systemFreeSize] as? NSNumber {
                let currentStorage = ByteCountFormatter.string(fromByteCount: free.int64Value, countStyle: .file) + " disk available"
                if storage != currentStorage { storage = currentStorage }
            }
        }
        let currentBattery = Self.systemBatteryDescription()
        if battery != currentBattery { battery = currentBattery }
    }

    private static func systemBatteryDescription() -> String {
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                if let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any], let current = values[kIOPSCurrentCapacityKey] as? Int, let max = values[kIOPSMaxCapacityKey] as? Int, max > 0 {
                    return "\(current * 100 / max)%" + ((values[kIOPSIsChargingKey] as? Bool == true) ? " charging" : " battery")
                }
            }
        }
        return "Desktop"
    }
    func fetchWeather() {
        Task { @MainActor in await loadWeather() }
    }

    private func formatWeather() {
        guard let snapshot = weatherSnapshot else { return }
        weatherText = WeatherSnapshot.displayTemperature(snapshot.temperature, locale: weatherLocale)
        let feelsLike = WeatherSnapshot.displayTemperature(snapshot.apparentTemperature, locale: weatherLocale)
        weatherDetail = "\(snapshot.city) · \(snapshot.condition) · Feels like \(feelsLike) · Updated \(snapshot.date.formatted(date: .omitted, time: .shortened))"
    }

    func loadWeather(using custom: (@MainActor (String) async throws -> WeatherSnapshot)? = nil) async {
        let fetch = custom ?? weatherFetch ?? { try await AppleWeatherClient.fetch(city: $0) }
        let query = weatherCity
        let revision = weatherRequestRevision
        let city = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !city.isEmpty, loadingWeatherRevision != revision else { return }
        loadingWeatherRevision = revision
        weatherLoading = true
        defer { if loadingWeatherRevision == revision { weatherLoading = false; loadingWeatherRevision = nil } }
        do {
            let snapshot = try await fetch(city)
            // An in-flight response must never appear under a newly entered city.
            guard weatherRequestRevision == revision else { return }
            weatherSnapshot = snapshot
            formatWeather()
        } catch {
            guard weatherRequestRevision == revision else { return }
            weatherSnapshot = nil
            weatherText = "Unavailable"
            if error is WeatherLookupError {
                weatherDetail = "City not found. Try adding a state or country."
            } else if let weatherError = error as? WeatherError, weatherError == .permissionDenied {
                weatherDetail = AppleWeatherClient.unavailableMessage
            } else {
                weatherDetail = "Could not load Apple Weather. Check the city and your connection, then retry."
            }
        }
    }
}
