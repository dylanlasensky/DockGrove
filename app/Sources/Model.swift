import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

struct DockApp: Identifiable, Equatable {
    let url: URL
    var id: String { url.standardizedFileURL.path }
    static func == (lhs: DockApp, rhs: DockApp) -> Bool { lhs.id == rhs.id }
    var finderName: String { FileManager.default.displayName(atPath: url.path) }
    var name: String { Self.name(for: url, finderName: finderName) }

    /// Finder may already have hidden the bundle extension or supplied a localized title.
    static func name(for url: URL, finderName: String) -> String {
        let filename = url.lastPathComponent
        let label = finderName == url.path ? filename : finderName
        guard url.pathExtension.lowercased() == "app" else { return label }
        // Finder can append a canonical ".app" to a filename with a mixed-case bundle extension.
        if label == filename || label == filename + ".app" { return url.deletingPathExtension().lastPathComponent }
        return label
    }
    private enum Availability { case available, missing, invalid }
    private var availability: Availability {
        guard url.isFileURL, url.pathExtension.lowercased() == "app" else { return .invalid }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return .missing }
        return directory.boolValue ? .available : .invalid
    }
    var isAvailable: Bool { availability == .available }
    /// Keep the chosen .app shortcut. Finder bookmark files themselves cannot be launched as bundles.
    var applicationForPinning: DockApp? {
        guard url.isFileURL else { return nil }
        if isAvailable { return self }
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true,
              let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) else { return nil }
        let app = DockApp(url: target.standardizedFileURL)
        return app.isAvailable ? app : nil
    }

    /// The path on disk also normalizes case on volumes that treat different spellings as the same file.
    static func installationPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard let canonical = try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return resolved.path }
        // Finder and the app catalog commonly spell /private/var and /private/tmp without /private.
        return (canonical as NSString).standardizingPath
    }
    /// Retain explicit pins even when their volume is disconnected; reject malformed imported paths.
    static func savedApps(_ paths: [String]) -> [DockApp] {
        var seen = Set<String>()
        return paths.compactMap { path in
            guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let app = DockApp(url: url)
            guard app.availability != .invalid, seen.insert(installationPath(url)).inserted else { return nil }
            return app
        }
    }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

/// All docks in a workspace share the outstanding launches requested from their tiles or chooser.
@MainActor final class DockAppLaunchActivity: ObservableObject {
    enum Intent: Equatable { case open, hideOthers }
    @Published private var requests: [String: Intent] = [:]

    subscript(path: String) -> Intent? {
        get { requests[path] }
        set { if requests[path] != newValue { requests[path] = newValue } }
    }
}

@MainActor final class DockModel: ObservableObject {
    @Published var apps: [DockApp] = [] { didSet { bundleLocations.removeAll(keepingCapacity: true) } }
    // A pin keeps its saved URL, while macOS can report a different path to the same bundle.
    // Resolve locations once between app and volume changes, outside repeated tile comparisons.
    private var bundleLocations: [URL: String] = [:]
    func bundleLocation(_ url: URL) -> String {
        bundleLocations[url] ?? currentBundleLocation(url)
    }
    /// An explicit pin edit may follow a Finder change to a symbolic link on the same volume.
    func currentBundleLocation(_ url: URL) -> String {
        let location = DockApp.installationPath(url)
        bundleLocations[url] = location
        return location
    }
    func pinnedApp(matching app: DockApp) -> DockApp? {
        if let existing = apps.first(where: { $0.id == app.id }) { return existing }
        let location = currentBundleLocation(app.url)
        return apps.first { currentBundleLocation($0.url) == location }
    }
    @Published var entryOrder: [String] = [] { didSet { defaults.set(entryOrder, forKey:"entryOrder") } }
    @Published var iconSize: Double { didSet { defaults.set(iconSize, forKey: "iconSize") } }
    @Published var accent: String {
        didSet {
            defaults.set(accent, forKey: "accent")
            if AccentPalette.rgb(oldValue) != nil { defaults.set(oldValue, forKey: "lastCustomAccent") }
            if AccentPalette.rgb(accent) != nil { defaults.set(accent, forKey: "lastCustomAccent") }
            updateCompanionAccent()
        }
    }
    var lastCustomAccent: String? {
        AccentPalette.rgb(accent) == nil ? defaults.string(forKey: "lastCustomAccent") : accent
    }
    @Published var showClock: Bool { didSet { defaults.set(showClock, forKey: "showClock") } }
    @Published var showApplicationsStack: Bool { didSet { defaults.set(showApplicationsStack, forKey: "showApplicationsStack") } }
    @Published var usageEnabled: Bool { didSet { defaults.set(usageEnabled, forKey: "usageEnabled") } }
    @Published var customCLI: String { didSet { defaults.set(customCLI, forKey: "customCLI") } }
    @Published var selectedBucket: String { didSet { defaults.set(selectedBucket, forKey: "selectedBucket") } }
    @Published var usage: UsageResponse?
    @Published var usageError: String?
    @Published var fetching = false
    @Published var refreshed: Date?
    @Published var replacingDock = false
    /// Saved Dock originals exist or Apple's Dock still looks hidden by DockGrove.
    @Published var appleDockModified = false
    var canRestoreAppleDock: Bool { replacingDock || appleDockModified }
    @Published var visible = true { didSet { defaults.set(visible, forKey: "dockVisible") } }
    @Published var dockName: String { didSet { defaults.set(String(dockName.prefix(40)), forKey: "dockName") } }
    @Published var theme: String {
        didSet {
            defaults.set(theme, forKey: "theme")
            updateOpenWindowAppearance()
        }
    }
    @Published var widthFraction: Double { didSet { defaults.set(widthFraction, forKey: "widthFraction") } }
    @Published var notchEnabled: Bool { didSet { defaults.set(notchEnabled, forKey: "notchEnabled") } }
    @Published var notchWidth: Double {
        didSet {
            let normalized = NotchGeometry.normalizedWidth(notchWidth)
            if notchWidth != normalized { notchWidth = normalized }
            defaults.set(notchWidth, forKey: "notchWidth")
        }
    }
    @Published var notchOpensOnHover: Bool { didSet { defaults.set(notchOpensOnHover, forKey: "notchOpensOnHover") } }
    @Published var notchClosesOnExit: Bool { didSet { defaults.set(notchClosesOnExit, forKey: "notchClosesOnExit") } }
    var openNotchAction: (() -> Void)?
    @Published var toolbarHeight: Double { didSet { defaults.set(toolbarHeight, forKey: "toolbarHeight") } }
    @Published var fitToolbarToContent: Bool { didSet { defaults.set(fitToolbarToContent, forKey: "fitToolbarToContent") } }
    @Published var alignment: Double { didSet { defaults.set(alignment, forKey: "alignment") } }
    @Published var elevation: Double { didSet { defaults.set(elevation, forKey: "elevation") } }
    @Published var albumColors: Bool { didSet { defaults.set(albumColors, forKey: "albumColors") } }
    @Published var showUsageCard: Bool { didSet { defaults.set(showUsageCard, forKey: "showUsageCard") } }
    /// The Applications stack's Mac Dock options: Sort by, Display as and View content as.
    @Published var stackSort: StackSortOrder { didSet { defaults.set(stackSort.rawValue, forKey: "stackSort") } }
    @Published var stackDisplay: StackDisplayStyle { didSet { defaults.set(stackDisplay.rawValue, forKey: "stackDisplay") } }
    /// Paths of other apps that open at login, as last read from System Events; persisted so menus show it without a script.
    @Published var appLoginItems: Set<String> { didSet { defaults.set(appLoginItems.sorted(), forKey: "appLoginItems") } }
    var stackPreviewCache: (key: String, apps: [DockApp])?
    @Published var snappingEnabled: Bool { didSet { defaults.set(snappingEnabled, forKey: "snappingEnabled") } }
    @Published var snapRequiresOption: Bool { didSet { defaults.set(snapRequiresOption, forKey: "snapRequiresOption") } }
    @Published var studioHistory: [DockLayoutChange] = []
    let layoutUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        manager.levelsOfUndo = 30
        return manager
    }()
    var appPickerWindow: NSWindow?
    var companionWindow: NSWindow?
    var tileFrames: [String:CGRect] = [:]
    var isAdditionalDock = false
    var manageDocksAction: (() -> Void)?
    var screenID: String { get { defaults.string(forKey: "screenID") ?? "" } set { defaults.set(newValue, forKey: "screenID") } }
    var selectedScreen: NSScreen? {
        let screens = NSScreen.screens
        guard let index = selectedDisplayIndex(in: screens, identifiedBy: Self.displayID) else { return nil }
        return screens[index]
    }

    func selectedDisplayIndex<Display>(in displays: [Display], identifiedBy id: (Display) -> String) -> Int? {
        guard !displays.isEmpty else { return nil }
        let preferred = screenID
        if !preferred.isEmpty, let index = displays.firstIndex(where: { id($0) == preferred }) { return index }
        return min(max(0, toolkit.screenIndex), displays.count - 1)
    }

    static func displayID(_ screen: NSScreen) -> String {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return screen.localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
    var scheme: ColorScheme? { (theme == "System" || theme == "Automatic") ? nil : theme == "Pearl" ? .light : .dark }

    @Published var systemError: String?
    @Published var layoutTransferMessage: String?
    let toolkit: Toolkit
    let defaults: UserDefaults
    let codexSignIn = AISignIn()
    private var usageGeneration = 0
    @Published var codexConnectionSelected = false
    func openCodexConnection() {
        codexConnectionSelected = true
        openStudioSection(.connections)
    }
    @Published var connectionSettingsKind: ToolKind?
    func openConnectionSettings(_ kind: ToolKind) {
        codexConnectionSelected = false
        connectionSettingsKind = kind
        openStudioSection(.connections)
    }
    var settingsAction: (() -> Void)?
    let studioSectionRequests = PassthroughSubject<StudioSection, Never>()
    let keyboard = DockKeyboardNavigation()
    func openStudioSection(_ section: StudioSection) {
        settingsAction?()
        studioSectionRequests.send(section)
    }
    var closeSettingsAction: (() -> Void)?
    var changeDockAction: ((Bool) -> Void)?
    /// Asks for confirmation, then stops replacing the Dock and puts back the user's original settings.
    var restoreAppleDockAction: (() -> Void)?
    var visibilityAction: (() -> Void)?
    let launchActivity: DockAppLaunchActivity
    /// System side effects, replaceable so tests never launch apps, show panels or run the Codex CLI.
    var openApplication: (URL, @escaping (Error?) -> Void) -> Void = DockModel.launch
    var reportApplicationError: (String) -> Void = DockModel.showApplicationError
    var chooseApplicationFile: (String) -> URL? = SystemPicker(allowedContentTypes: [.applicationBundle]).chooseFile(message:)
    var chooseExportURL: (String) -> URL? = DockModel.runSavePanel
    var chooseImportURL: () -> URL? = DockModel.runOpenPanel
    var fetchUsage: (String) throws -> UsageResponse = UsageClient.fetch(custom:)
    static func launch(_ url: URL, completion: @escaping (Error?) -> Void) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in completion(error) }
    }
    static func showApplicationError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t open application"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    static func runSavePanel(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func runOpenPanel() -> URL? {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]
        return panel.runModal() == .OK ? panel.url : nil
    }
    /// Whether StoreKit tiers gate features; a build setting, injectable so both modes are testable.
    let purchasesEnabled: Bool
    var canUseFeatures: Bool { purchasesEnabled || LicenseManager.shared.permitsFeatures }
    var accessTier: AccessTier { purchasesEnabled ? PurchaseManager.shared.tier : .full }
    func canAccess(_ kind: ToolKind) -> Bool { canUseFeatures && accessTier >= kind.requiredAccess }
    var canAccessAI: Bool { canUseFeatures && accessTier == .full }
    private var purchaseObservation: AnyCancellable?
    private var licenseObservation: AnyCancellable?
    private(set) var timer: Timer?
    private var observations: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard, purchasesEnabled: Bool = PurchaseConfiguration.enabled, launchActivity: DockAppLaunchActivity? = nil) {
        self.launchActivity = launchActivity ?? DockAppLaunchActivity()
        self.defaults = defaults
        self.purchasesEnabled = purchasesEnabled
        entryOrder = defaults.stringArray(forKey:"entryOrder") ?? []
        dockName = defaults.string(forKey: "dockName") ?? "Main Dock"
        theme = defaults.string(forKey: "theme") ?? "Automatic"
        widthFraction = min(1,max(0.35,defaults.object(forKey: "widthFraction") as? Double ?? 1))
        notchEnabled = defaults.bool(forKey: "notchEnabled")
        notchWidth = NotchGeometry.normalizedWidth(defaults.object(forKey: "notchWidth") as? Double ?? 760)
        notchOpensOnHover = defaults.object(forKey: "notchOpensOnHover") as? Bool ?? true
        notchClosesOnExit = defaults.object(forKey: "notchClosesOnExit") as? Bool ?? true
        let storedHeight = defaults.object(forKey: "toolbarHeight") as? Double ?? 92
        toolbarHeight = storedHeight.isFinite ? min(180, max(88, storedHeight)) : 92
        fitToolbarToContent = defaults.object(forKey: "fitToolbarToContent") as? Bool ?? true
        alignment = min(1,max(0,defaults.object(forKey: "alignment") as? Double ?? 0.5))
        elevation = min(1,max(0,defaults.object(forKey: "elevation") as? Double ?? 0.5))
        albumColors = defaults.object(forKey: "albumColors") as? Bool ?? true
        showUsageCard = defaults.object(forKey: "showUsageCard") as? Bool ?? true
        stackSort = StackSortOrder(rawValue: defaults.string(forKey: "stackSort") ?? "") ?? .name
        stackDisplay = StackDisplayStyle(rawValue: defaults.string(forKey: "stackDisplay") ?? "") ?? .folder
        appLoginItems = Set(defaults.stringArray(forKey: "appLoginItems") ?? [])
        snappingEnabled = defaults.bool(forKey: "snappingEnabled")
        snapRequiresOption = defaults.object(forKey: "snapRequiresOption") as? Bool ?? true
        visible = defaults.object(forKey: "dockVisible") as? Bool ?? true
        toolkit = Toolkit(store: defaults, purchasesEnabled: purchasesEnabled)
        defaults.register(defaults: ["iconSize": 48.0, "accent": "White", "showClock": true, "usageEnabled": false])
        iconSize = defaults.double(forKey: "iconSize")
        accent = defaults.string(forKey: "accent") ?? "White"
        showClock = defaults.bool(forKey: "showClock")
        showApplicationsStack = defaults.object(forKey: "showApplicationsStack") as? Bool ?? (defaults.object(forKey: "apps") == nil)
        usageEnabled = defaults.bool(forKey: "usageEnabled")
        customCLI = defaults.string(forKey: "customCLI") ?? ""
        selectedBucket = defaults.string(forKey: "selectedBucket") ?? "codex"
        if let paths = defaults.stringArray(forKey: "apps") {
            apps = DockApp.savedApps(paths)
        } else {
            let paths = ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app", "/System/Applications/Messages.app", "/Applications/Spotify.app", "/Applications/ChatGPT.app", "/System/Applications/System Settings.app"]
            apps = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { DockApp(url: URL(fileURLWithPath: $0)) }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observations.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.bundleLocations.removeAll(keepingCapacity: true)
                    self?.objectWillChange.send()
                }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in if self?.usageEnabled == true { self?.refreshUsage() } }
        }
        licenseObservation = LicenseManager.shared.objectWillChange.debounce(for: .milliseconds(50), scheduler: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send(); self?.toolkit.stopLockedWidgets() }
        if purchasesEnabled {
            purchaseObservation = PurchaseManager.shared.$ownedProductIDs.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.toolkit.stopLockedWidgets()
                if self.canAccessAI && self.usageEnabled { self.refreshUsage() }
                if !self.canAccessAI { self.usage = nil }
            }
        }
        if usageEnabled && canAccessAI { refreshUsage() }
    }

    deinit {
        timer?.invalidate()
        for observation in observations { NSWorkspace.shared.notificationCenter.removeObserver(observation) }
    }

    var tileHeight: Double { max(64, iconSize + 20, toolbarHeight - 24) }
    var barHeight: Double { tileHeight + 24 }
    var dockHeight: Double { barHeight + 20 }
    func toolbarWidth(screenWidth: CGFloat, widths: [CGFloat]) -> CGFloat {
        let natural = widths.reduce(0, +) + Double(max(0, widths.count - 1)) * DockPageLayout.gap
        let available = max(1, screenWidth - 44)
        let requested = min(available, max((widths.max() ?? 236) + DockPageLayout.chrome, screenWidth * widthFraction - 44))
        return fitToolbarToContent ? min(requested, natural + DockPageLayout.chrome) : requested
    }
    var color: Color { (theme == "Pearl" || theme == "System" || theme == "Automatic") && accent == "White" ? .primary : AccentPalette.color(accent) }
    var activeBucket: LimitBucket? { usage?.buckets.first { $0.0 == selectedBucket }?.1 ?? usage?.buckets.first?.1 }
    func persistApps() { defaults.set(apps.map(\.id), forKey: "apps") }
    /// Modifier clicks belong to Dock tiles; chooser and menu launches always open normally.
    func activateFromDock(_ app: DockApp) {
        guard canUseFeatures else { settingsAction?(); return }
        let modifiers = DockSystemEffect.modifiers()
        if modifiers.contains([.command, .option]) { open(app, hidingOthers: true) }
        else if modifiers.contains(.command) { DockSystemEffect.handler(.reveal([app.url])) }
        else if modifiers.contains(.option), let running = runningApplication(app), running.isActive {
            DockSystemEffect.handler(.setHidden(running, true))
        } else { open(app) }
    }
    func open(_ app: DockApp) { open(app, hidingOthers: false) }
    private func open(_ app: DockApp, hidingOthers: Bool) {
        guard canUseFeatures else { settingsAction?(); return }
        let id = bundleLocation(app.url)
        let intent: DockAppLaunchActivity.Intent = hidingOthers ? .hideOthers : .open
        let activity = launchActivity
        if activity[id] != nil {
            activity[id] = intent
            return
        }
        let starting = runningApplication(app) == nil
        if starting { activity[id] = intent }
        let name = app.name
        let finish: @MainActor (Error?) -> Void = { [weak self] error in
            guard starting || error != nil || hidingOthers else { return }
            let requested = starting ? activity[id] : intent
            if starting { activity[id] = nil }
            guard let self else { return }
            if error != nil {
                reportApplicationError("“\(name)” couldn’t be opened. Try opening it in Finder. If it moved or was removed, use DockGrove’s app chooser to select an installed application.")
            } else if requested == .hideOthers, canUseFeatures, let running = runningApplication(app), running.isActive, !running.isHidden {
                // A failed or delayed launch must never hide the app the person is still using.
                for other in DockSystemEffect.runningApplications() where other.processIdentifier != running.processIdentifier && other.activationPolicy == .regular && !other.isHidden {
                    DockSystemEffect.handler(.setHidden(other, true))
                }
            }
        }
        openApplication(app.url) { error in
            if Thread.isMainThread {
                MainActor.assumeIsolated { finish(error) }
            } else {
                Task { @MainActor in finish(error) }
            }
        }
    }
    func addApps() { showAppPicker() }
    func remove(_ app: DockApp) {
        let id = "app:" + app.id
        guard apps.contains(app) || entryOrder.contains(id) else { return }
        rememberTileOrder()
        apps.removeAll { $0.id == app.id }
        entryOrder.removeAll { $0 == id }
        persistApps()
    }
    func move(_ app: DockApp, by offset: Int) {
        moveStudioEntry("app:" + app.id, by: offset)
    }
    var runningApps: [DockApp] {
        guard toolkit.showRunning else { return [] }
        var represented = Set(apps.map { bundleLocation($0.url) })
        return DockSystemEffect.runningApplications().compactMap { running in
            guard running.activationPolicy == .regular, let url = running.bundleURL,
                  !["DockGrove.app", "WaveDock.app"].contains(url.lastPathComponent),
                  represented.insert(bundleLocation(url)).inserted else { return nil }
            return DockApp(url: url)
        }
    }
    func pin(_ app: DockApp) { _ = chooseApp(app, replacing: nil) }
    var orderedEntries: [DockEntry] { orderedEntries(includingLiveItems: true) }
    var studioEntries: [DockEntry] { orderedEntries(includingLiveItems: false) }
    private func orderedEntries(includingLiveItems: Bool) -> [DockEntry] {
        let liveItems: [DockEntry] = includingLiveItems ? runningApps.map(DockEntry.app) + [.add] : []
        let available = apps.map(DockEntry.app) + liveItems + (showUsageCard && canAccessAI ? [.usage] : []) + toolkit.enabled.compactMap(ToolKind.init(rawValue:)).filter { canAccess($0) }.map(DockEntry.tool) + (showClock ? [.clock] : [])
        var seen=Set<String>()
        let unique=available.filter { seen.insert($0.id).inserted }
        let lookup=Dictionary(uniqueKeysWithValues:unique.map { ($0.id,$0) })
        var ordered=Set<String>()
        return entryOrder.compactMap { ordered.insert($0).inserted ? lookup[$0] : nil } + unique.filter { !ordered.contains($0.id) }
    }
    @discardableResult func moveEntry(_ source: String, onto target: String) -> Bool {
        let previous = orderedEntries.map(\.id)
        let destination = target == DockEntry.applicationsID && showApplicationsStack ? previous.indices.first : previous.firstIndex(of: target)
        guard canUseFeatures, let from = previous.firstIndex(of: source), let to = destination, from != to else { return false }
        rememberTileOrder(includingWidgets: true)
        var moved = previous
        moved.remove(at: from)
        moved.insert(source, at: to)
        writeTileOrder(moved, replacing: previous)
        return true
    }
    func dropApp(_ path: String, onto target: DockApp) {
        guard let source = apps.firstIndex(where: { $0.id == path }), let destination = apps.firstIndex(of: target), source != destination else { return }
        rememberTileOrder()
        let item = apps.remove(at: source); apps.insert(item, at: destination); persistApps()
    }
    func reorder(_ path: String, before target: DockApp) {
        guard let origin = apps.firstIndex(where: { $0.id == path }), let dest = apps.firstIndex(of: target) else { return }
        let insertion = origin < dest ? dest - 1 : dest
        guard origin != insertion else { return }
        rememberTileOrder()
        let item = apps.remove(at: origin); apps.insert(item, at: insertion); persistApps()
    }
    private func currentProfile(named name: String, id: UUID = UUID()) -> DockProfile {
        DockProfile(
            showClock: showClock, showUsageCard: showUsageCard, showApplicationsStack: showApplicationsStack,
            id: id, name: name, apps: apps.map(\.id), widgets: toolkit.enabled, accent: accent, size: iconSize,
            richWidgets: toolkit.richWidgets, theme: theme, widthFraction: widthFraction, alignment: alignment,
            elevation: elevation, edge: effectiveEdge, albumColors: albumColors, entryOrder: entryOrder,
            widgetShapes: toolkit.widgetShapes, toolbarHeight: toolbarHeight, fitToolbarToContent: fitToolbarToContent
        )
    }

    @discardableResult func saveProfile(asCopy: Bool = false) -> Bool {
        let requested = toolkit.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requested.isEmpty else { return false }
        let existing = Set(toolkit.profiles.map { DockProfile.nameKey($0.name) })
        var name = requested
        var suffix = 2
        while existing.contains(DockProfile.nameKey(name)) {
            guard asCopy else { return false }
            name = "\(requested) (\(suffix))"
            suffix += 1
        }
        toolkit.profiles.append(currentProfile(named: name))
        toolkit.profileName = ""
        return true
    }

    @discardableResult func updateProfile(_ id: UUID) -> DockProfile? {
        guard let index = toolkit.profiles.firstIndex(where: { $0.id == id }),
              DockProfile.nameKey(toolkit.profiles[index].name) == DockProfile.nameKey(toolkit.profileName)
        else { return nil }
        let previous = toolkit.profiles[index]
        toolkit.profiles[index] = currentProfile(named: previous.name, id: previous.id)
        toolkit.profileName = ""
        return previous
    }
    func applyProfile(_ profile: DockProfile) {
        let current = studioSnapshot(includingAppearance: true)
        var target = current
        if let value = profile.showClock { target.clock = value }
        if let value = profile.showUsageCard { target.usage = value }
        if let value = profile.showApplicationsStack { target.savedLayoutAppearance?.applicationsStack = value }
        target.shapes = WidgetShapeStyle.validated(profile.widgetShapes ?? [:])
        let height = profile.toolbarHeight ?? 92
        target.toolbarHeight = height.isFinite ? min(180, max(88, height)) : 92
        target.fitToolbarToContent = profile.fitToolbarToContent ?? true
        target.order = Array((profile.entryOrder ?? []).prefix(1000))
        if let value = profile.theme, ["Automatic", "Glass", "Graphite", "Pearl", "System"].contains(value) { target.savedLayoutAppearance?.theme = value }
        if let value = profile.widthFraction, value.isFinite { target.widthFraction = min(1, max(0.35, value)) }
        if let value = profile.alignment, value.isFinite { target.savedLayoutAppearance?.alignment = min(1, max(0, value)) }
        if let value = profile.elevation, value.isFinite { target.savedLayoutAppearance?.elevation = min(1, max(0, value)) }
        if let value = profile.edge, ["Top", "Bottom", "Floating"].contains(value), !replacingDock { target.savedLayoutAppearance?.edge = value }
        if let value = profile.albumColors { target.savedLayoutAppearance?.albumColors = value }
        if let value = profile.richWidgets { target.savedLayoutAppearance?.richWidgets = value }
        target.apps = DockApp.savedApps(profile.apps)
        var seen = Set<String>()
        target.widgets = profile.widgets.filter { ToolKind(rawValue: $0) != nil && seen.insert($0).inserted }
        target.savedLayoutAppearance?.accent = profile.accent
        target.iconSize = max(32, min(64, profile.size))
        guard target != current else { return }
        recordLayoutChange(.layout(current))
        restoreStudioSnapshot(target)
    }
    func exportProfiles(matching search: String? = nil) {
        let profiles: [DockProfile]
        if let search {
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return }
            profiles = DockProfile.rows(for: toolkit.profiles, matching: query).map(\.profile)
            guard !profiles.isEmpty else {
                layoutTransferMessage = "No saved layouts match this search."
                return
            }
        } else {
            profiles = toolkit.profiles
        }
        guard profiles.count <= DockProfile.maximumBackupCount else {
            layoutTransferMessage = "A backup can contain up to 5,000 layouts. Filter your saved layouts and export a smaller group."
            return
        }
        let suggestedName = search == nil ? "DockGrove-layouts.json" : "DockGrove-matching-layouts.json"
        guard let url = chooseExportURL(suggestedName) else { return }
        do {
            let data = try JSONEncoder().encode(profiles)
            guard data.count <= DockProfile.maximumBackupBytes else {
                layoutTransferMessage = "These layouts exceed the 16 MiB backup limit. Filter your saved layouts and export a smaller group."
                return
            }
            try data.write(to: url, options: .atomic)
            if search == nil {
                layoutTransferMessage = "Exported to \(url.lastPathComponent)."
            } else {
                let count = profiles.count == 1 ? "1 matching layout" : "\(profiles.count) matching layouts"
                layoutTransferMessage = "Exported \(count) to \(url.lastPathComponent)."
            }
        } catch {
            layoutTransferMessage = "Could not export layouts. Choose a writable folder and try again."
        }
    }
    func importProfiles() {
        guard let url = chooseImportURL() else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var data = Data()
            while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= DockProfile.maximumBackupBytes else {
                    layoutTransferMessage = "This backup exceeds the 16 MiB limit. Choose a smaller DockGrove layout backup."
                    return
                }
                data.append(chunk)
            }
            let imported = try JSONDecoder().decode([DockProfile].self, from: data)
            guard imported.count <= DockProfile.maximumBackupCount else {
                layoutTransferMessage = "This backup contains more than 5,000 layouts. Choose a smaller DockGrove layout backup."
                return
            }
            let additions = imported.map { profile in
                var copy = profile
                copy.id = UUID()
                return copy
            }
            toolkit.profiles.append(contentsOf: additions)
            layoutTransferMessage = additions.count == 1 ? "Imported 1 layout." : "Imported \(additions.count) layouts."
        } catch is DecodingError {
            layoutTransferMessage = "This file is not a valid DockGrove layout export."
        } catch {
            layoutTransferMessage = "Could not read this backup. Choose an accessible DockGrove layout file."
        }
    }
    func reloadSignedInUsage() {
        usageGeneration += 1
        usage = nil; refreshed = nil; usageError = nil; fetching = false
        refreshUsage()
    }
    func refreshUsage() {
        guard canAccessAI else { return }
        guard !fetching else { return }
        fetching = true
        let custom = customCLI
        let generation = usageGeneration
        let fetch = fetchUsage
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try fetch(custom) }
            Task { @MainActor [weak self] in
                guard let self = self, self.usageGeneration == generation else { return }
                self.fetching = false
                guard self.canAccessAI else { return }
                switch result {
                case .success(let response): self.usage = response; self.refreshed = Date(); self.usageError = nil
                case .failure(let error): self.usageError = (error as? UsageError)?.localizedDescription ?? "Could not read usage. Check your Codex connection in Settings."
                }
            }
        }
    }
}
