import SwiftUI
import AppKit

enum StudioSection: String, CaseIterable {
    case library = "Library", widgets = "Widgets", appearance = "Appearance", layouts = "Saved layouts", behavior = "Behavior", connections = "Connections", purchases = "Purchases"
    var icon: String {
        switch self { case .library: return "square.grid.2x2"; case .widgets: return "macwindow.on.rectangle"; case .appearance: return "paintpalette"; case .layouts: return "rectangle.3.group"; case .behavior: return "slider.horizontal.3"; case .connections: return "person.crop.circle.badge.checkmark"; case .purchases: return "sparkles" }
    }
    func title(storeKit: Bool) -> String {
        self == .purchases && !storeKit ? "Access" : rawValue
    }
    var subtitle: String {
        switch self {
        case .library: return "Add, remove, and arrange apps and widgets."
        case .widgets: return "Add and style widgets on your desktop."
        case .appearance: return "Adjust the size, color, and position of your Dock."
        case .layouts: return "Save this Dock or switch to an earlier arrangement."
        case .behavior: return "Set visibility, displays, and window controls."
        case .connections: return "Manage the accounts and apps your widgets use."
        case .purchases: return "Manage access on this Mac."
        }
    }
}

extension SettingsView where Store == PurchaseManager {
    init(model: DockModel, section: StudioSection = .library, showQuickStart: Bool = false) {
        self.init(model: model, section: section, purchases: .shared, terminate: NSApplication.shared.terminate, showQuickStart: showQuickStart)
    }
}

private final class StudioSettingsWindow: NSWindow {
    private let layoutHistory: UndoManager

    init(layoutHistory: UndoManager) {
        self.layoutHistory = layoutHistory
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 780),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    }

    private var editingHistory: UndoManager? {
        // AppKit can cache the window's undo manager while a field is acquiring
        // focus. Keep layout operations out of the text system's manager entirely.
        if let editor = firstResponder as? NSText { return editor.undoManager }
        return layoutHistory
    }

    @objc func undo(_ sender: Any?) {
        if let history = editingHistory, history.canUndo { history.undo() }
    }
    @objc func redo(_ sender: Any?) {
        if let history = editingHistory, history.canRedo { history.redo() }
    }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = editingHistory?.undoMenuItemTitle ?? "Undo"
            return editingHistory?.canUndo == true
        case #selector(redo(_:)):
            item.title = editingHistory?.redoMenuItemTitle ?? "Redo"
            return editingHistory?.canRedo == true
        default:
            return super.validateMenuItem(item)
        }
    }
}

@MainActor enum StudioWindow {
    static let minimumContent = NSSize(width: 720, height: 440)

    static func make(for model: DockModel, showQuickStart: Bool = false, visibleFrame: NSRect?) -> NSWindow {
        let window = StudioSettingsWindow(layoutHistory: model.layoutUndoManager)
        window.isReleasedWhenClosed = false
        window.title = model.isAdditionalDock ? model.dockName : "DockGrove"
        let host = NSHostingView(rootView: SettingsView(model: model, showQuickStart: showQuickStart))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = minimumContent
        if let visibleFrame {
            window.fit(in: visibleFrame, minimum: window.frameRect(forContentRect: NSRect(origin: .zero, size: minimumContent)).size, centered: true)
        } else {
            window.center()
        }
        return window
    }
}

struct SettingsView<Store: PurchaseStore>: View {
    @ObservedObject var model: DockModel
    @ObservedObject private var purchases: Store
    @Environment(\.studioAccess) private var access
    @State private var section: StudioSection = .library
    @State private var showLayoutEditor = false
    private enum GuideLocation {
        case closed
        case guide(focus: StudioLibraryTab?)
        case browsing(from: StudioLibraryTab)
    }
    @State private var guideLocation: GuideLocation
    @State private var starterAddition: DockQuickStart.Addition?
    @State private var navigationID = UUID()
    @State private var findingSetting = false
    @State private var appearancePane = StudioAppearance.Pane.theme
    @State private var libraryTab = StudioLibraryTab.widgets
    @State private var focusLibrarySearch = false
    @State private var librarySearch = ""
    @State private var behaviorAnchor: BehaviorAnchor?
    private let terminate: (Any?) -> Void
    init(model: DockModel, section: StudioSection, purchases: Store, terminate: @escaping (Any?) -> Void, showQuickStart: Bool = false) {
        self.model = model
        self.purchases = purchases
        _section = State(initialValue: section)
        _guideLocation = State(initialValue: showQuickStart ? .guide(focus: nil) : .closed)
        self.terminate = terminate
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(findingSetting ? "Find a setting" : section == .library ? "Build your Dock" : section.title(storeKit: access.purchasesEnabled)).font(.system(size: 27, weight: .bold, design: .rounded))
                        Text(findingSetting ? "Find a setting, widget, or app for your Dock." : section.subtitle).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if findingSetting {
                        Button("Back") { findingSetting = false }.keyboardShortcut(.cancelAction)
                    } else if section == .library, case .browsing(let origin) = guideLocation {
                        Button("Back to guide") { openGuide(focusing: origin) }.keyboardShortcut(.cancelAction)
                        doneButton
                    } else {
                        doneButton.keyboardShortcut(.cancelAction)
                    }
                }
                settingsPane
                    .opacity(findingSetting ? 0 : 1)
                    .disabled(findingSetting)
                    .accessibilityHidden(findingSetting)
                    .overlay(alignment: .topLeading) {
                        if findingSetting {
                            StudioSettingsSearch(model: model, choose: goToSetting, dismiss: { findingSetting = false }, searchLibrary: { tab, query in
                                navigate(to: .library, library: tab, focusSearch: true)
                                librarySearch = query
                            })
                        }
                    }
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(idealWidth: 1080, maxWidth: .infinity, idealHeight: 780, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(model.scheme)
        .toggleStyle(.switch)
        .onReceive(model.studioSectionRequests) { navigate(to: $0) }
        .onReceive(model.$codexConnectionSelected) { if $0 { findingSetting = false; section = .connections } }
        .onReceive(model.$connectionSettingsKind) { kind in if kind != nil { findingSetting = false; section = .connections } }
    }

    private var doneButton: some View {
        Button("Done") { model.closeSettingsAction?() }
    }

    private func openGuide(focusing origin: StudioLibraryTab? = nil) {
        navigate(to: .library)
        guideLocation = .guide(focus: origin)
    }

    private var settingsPane: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if section == .library, case .guide(let origin) = guideLocation, access.canUseFeatures(model) {
                        DockQuickStart(model: model, kit: model.toolkit, addition: $starterAddition,
                                       returnFocus: origin, dismiss: { guideLocation = .closed }) { tab in
                            navigate(to: .library, library: tab, focusSearch: true)
                            guideLocation = .browsing(from: tab)
                        }
                    }
                    if access.canUseFeatures(model) && (section == .library || section == .appearance) {
                        DisclosureGroup("Arrange items on your Dock", isExpanded: $showLayoutEditor) {
                            DockStudioPreview(model: model)
                        }
                        if showLayoutEditor {
                            Text("Changes save automatically. Page sizes follow the width of the editor and your Dock.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Group {
                        if !access.canUseFeatures(model) && section != .purchases {
                            ContentUnavailableView {
                                Label("Activation required", systemImage: "key")
                            } description: {
                                Text("Activate DockGrove on this Mac to customize your Dock.")
                            } actions: {
                                Button("Open license settings") { navigate(to: .purchases) }
                            }
                        } else {
                            sectionContent
                        }
                    }.frame(maxWidth: .infinity, alignment: .topLeading).padding(.bottom, 16)
                }
            }.scrollIndicators(.visible)
                .task {
                    if let behaviorAnchor, section == .behavior {
                        await Task.yield()
                        scroll.scrollTo(behaviorAnchor, anchor: .top)
                    }
                }
        }.id(navigationID)
    }

    private func navigate(to destination: StudioSection, library: StudioLibraryTab = .widgets, focusSearch: Bool = false) {
        findingSetting = false
        guideLocation = .closed
        showLayoutEditor = false
        libraryTab = library
        focusLibrarySearch = focusSearch
        librarySearch = ""
        appearancePane = .theme
        behaviorAnchor = nil
        section = destination
        navigationID = UUID()
    }

    private func goToSetting(_ task: StudioSettingsTask) {
        findingSetting = false
        switch task.command {
        case .renameCompanion:
            model.showCompanionPlayroom(editName: true)
        case .showWindows:
            model.showWindowOverview()
        case .manageDocks:
            model.manageDocksAction?()
        case nil:
            navigate(to: task.section, library: task.library)
            appearancePane = task.appearance
            showLayoutEditor = task.arrange
            behaviorAnchor = task.anchor
        }
    }

    @ViewBuilder private var sectionContent: some View {
        switch section {
        case .library: StudioLibrary(model: model, initialTab: libraryTab, initialQuery: librarySearch, focusSearchOnOpen: focusLibrarySearch, openPurchases: { section = .purchases })
        case .widgets: DesktopWidgetSettings(store: .shared) { navigate(to: .library, library: .widgets, focusSearch: true) }
        case .appearance: StudioAppearance(model: model, pane: appearancePane)
        case .layouts: StudioSavedLayouts(model: model, kit: model.toolkit)
        case .behavior: StudioBehavior(model: model)
        case .connections: StudioConnections(model: model)
        case .purchases:
            if access.purchasesEnabled { PurchaseSettingsView(store: purchases) }
            else { LicenseSettingsView() }
        }
    }

    private var sidebar: some View {
        GeometryReader { viewport in
            ScrollView {
                sidebarContents
                    .frame(minHeight: max(0, viewport.size.height - 36), alignment: .topLeading)
                    .padding(18)
            }
        }.frame(width: 200)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    private var sidebarContents: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 9) { BrandIcon().frame(width: 32, height: 32); Text("DockGrove").font(.system(size: 17, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.9) }
            VStack(alignment: .leading, spacing: 6) {
                Button { findingSetting = true } label: {
                    Label("Find a setting", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                }.buttonStyle(.plain)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                    .keyboardShortcut("k", modifiers: .command).help("Find a setting (⌘K)")
                ForEach(StudioSection.allCases, id: \.self) { item in
                    Button { navigate(to: item) } label: {
                        Label(item.title(storeKit: access.purchasesEnabled), systemImage: item.icon).font(.system(size: 13, weight: section == item ? .semibold : .regular))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 11)
                            .background(section == item && !findingSetting ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.primary)
                    }.buttonStyle(.plain).accessibilityAddTraits(section == item && !findingSetting ? .isSelected : [])
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                if access.purchasesEnabled {
                    Label(purchases.tier.title, systemImage: purchases.tier == .free ? "leaf" : "checkmark.seal.fill").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                if !model.isAdditionalDock { Button("Manage docks…") { model.manageDocksAction?() }.buttonStyle(.link) }
                if access.canUseFeatures(model) { Button("Quick start guide") { openGuide() }.buttonStyle(.link) }
                Button("Restore Apple Dock…") { model.restoreAppleDockAction?() }.buttonStyle(.link)
                Button("Quit DockGrove") { terminate(nil) }.buttonStyle(.link)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum BehaviorAnchor { case display, snapping }

struct StudioSettingsTask: Identifiable {
    let title: String
    let section: StudioSection
    let keywords: String
    var library: StudioLibraryTab = .widgets
    var appearance: StudioAppearance.Pane = .theme
    var arrange = false
    var anchor: BehaviorAnchor?
    var primaryOnly = false
    enum Command { case renameCompanion, showWindows, manageDocks }
    var command: Command?
    var id: String { title }
    var icon: String {
        switch command {
        case .renameCompanion: "pawprint"
        case .showWindows: "macwindow.on.rectangle"
        case .manageDocks: "dock.rectangle"
        case nil: section.icon
        }
    }
    func destination(storeKit: Bool) -> String {
        switch command {
        case .renameCompanion: "Playroom"
        case .showWindows: "Window overview"
        case .manageDocks: "Your Docks"
        case nil: section.title(storeKit: storeKit)
        }
    }

    static let all = [
        Self(title: "Size & position", section: .appearance, keywords: "resize dock height width length fit icon size edge floating alignment position", appearance: .position),
        Self(title: "Theme & color", section: .appearance, keywords: "light dark mode appearance automatic accent colours colors glass graphite pearl palette"),
        Self(title: "Manage docks", section: .behavior, keywords: "create add new another extra additional multiple second third fourth independent hide show remove rename restore recover removed deleted", command: .manageDocks),
        Self(title: "Choose apps", section: .library, keywords: "add pin unpin remove installed applications bulk favorites favourites manage", library: .apps),
        Self(title: "Arrange Dock items", section: .library, keywords: "reorder move rearrange drag remove tile order undo redo layout", arrange: true),
        Self(title: "Rename companion", section: .library, keywords: "edit name nickname animal playroom " + ToolKind.pet.libraryDetails.aliases, command: .renameCompanion),
        Self(title: "Open and minimized windows", section: .library, keywords: "show all overview switch between restore find minimised running app windows", command: .showWindows),
        Self(title: "Saved layouts", section: .layouts, keywords: "save switch restore undo import export backup layout profiles"),
        Self(title: "Widget shapes", section: .appearance, keywords: "square round circle pill rich cards album art colors style", appearance: .widgets),
        Self(title: "Desktop widgets", section: .widgets, keywords: "photo picture video wallpaper calendar font color corner desktop"),
        Self(title: "Dock visibility", section: .behavior, keywords: "show hide apple dock replace restore clock date applications stack"),
        Self(title: "Display & login", section: .behavior, keywords: "which screen monitor launch at startup login log in auto hide overlap running apps", anchor: .display),
        Self(title: "Window snapping", section: .behavior, keywords: "snap windows resize tile halves quarters option key", anchor: .snapping, primaryOnly: true),
        Self(title: "Widget accounts", section: .connections, keywords: "sign in connect accounts permissions calendar reminders spotify music codex chatgpt openai google claude gemini cursor api"),
        Self(title: "License & access", section: .purchases, keywords: "activate activation purchase paid purchases restore upgrade unlock license licence")
    ]

    static func matches(_ query: String, primary: Bool, activated: Bool, companionAccess: Bool = true, companionName: String = "") -> [Self] {
        let words = AppSearchIndex.fold(query).split { !$0.isLetter && !$0.isNumber }
        let filler: Set<Substring> = ["a", "an", "can", "change", "do", "dock", "dockgrove", "how", "i", "in", "my", "of", "on", "set", "the", "to", "turn"]
        let terms = words.filter { !filler.contains($0) }
        let naming = terms.contains { ["rename", "name", "nickname"].contains($0) }
        let arranging = terms.contains { ["move", "reorder", "rearrange", "arrange", "sort", "order", "drag"].contains($0) }
        let windows = terms.contains { ["window", "windows"].contains($0) }
        let overview = terms.contains { ["open", "show", "overview", "switch", "restore", "minimized", "minimised", "find"].contains($0) }
        let dockQualifier = terms.contains { ["new", "another", "extra", "additional", "second", "third", "fourth", "removed", "deleted"].contains($0) }
        let dockAction = terms.count == 1 && terms.contains { ["manage", "add", "create", "rename", "remove", "recover"].contains($0) }
        let multipleDocks = words.contains("docks") || (words.contains("dock") && (dockQualifier || dockAction))
        return all.filter { task in
            guard (primary || !task.primaryOnly) && (activated || task.section == .purchases) else { return false }
            if task.command == .renameCompanion && (!companionAccess || (!terms.isEmpty && !naming)) { return false }
            if task.command == .showWindows && !terms.isEmpty && !(windows && overview) { return false }
            if task.command == .manageDocks && !terms.isEmpty && !multipleDocks { return false }
            // Plain “apps” and widget names should still lead to their existing search results.
            let items = task.arrange && arranging ? " widgets apps applications icons pinned positions sort" : ""
            let pet = task.command == .renameCompanion ? " " + companionName : ""
            let text = AppSearchIndex.fold(task.title + " " + task.section.rawValue + " " + task.keywords + items + pet)
            // “Move an app” and “remove an app” lead to different controls.
            if terms.contains("move") && !text.split(separator: " ").contains("move") { return false }
            return terms.allSatisfy { text.contains($0) }
        }
    }
}

extension AppSearchIndex {
    struct SettingsAppMatch {
        let query: String
        let first: DockApp?
        let title: String
    }

    func settingsMatch(_ input: String, includingPins pins: [DockApp]) -> SettingsAppMatch? {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        func match(_ name: String) -> SettingsAppMatch? {
            let apps = search(name, includingPins: pins, availableOnly: false)
            guard let first = apps.first else { return nil }
            let title = apps.count == 1 ? "Show \(first.name) in Apps" : "Show apps matching “\(name)”"
            return SettingsAppMatch(query: name, first: first, title: title)
        }
        // Try the literal name first. Apps can have names like “Pin It” or “Add to Dock”.
        if let literal = match(query) { return literal }
        var words = query.split(whereSeparator: \.isWhitespace)
        guard words.count > 1, ["pin", "add", "remove", "unpin"].contains(words[0].lowercased()) else { return nil }
        words.removeFirst()
        if words.last?.lowercased() == "dock",
           let preposition = words.lastIndex(where: { ["to", "from"].contains($0.lowercased()) }) {
            let suffix = words[preposition...].dropFirst().dropLast().map { $0.lowercased() }
            if suffix.isEmpty || suffix == ["my"] || suffix == ["the"] {
                words.removeSubrange(preposition...)
            }
        }
        guard !words.isEmpty else { return nil }
        let name = words.joined(separator: " ")
        // On first launch the catalog may still be arriving. Keep an explicit
        // pin request actionable and let the Apps library finish finding it.
        return SettingsAppMatch(query: name, first: match(name)?.first, title: "Find “\(name)” in Apps")
    }
}

private struct StudioSettingsSearch: View {
    private enum Result: Identifiable {
        case task(StudioSettingsTask)
        case widgets(String)
        case apps(AppSearchIndex.SettingsAppMatch)

        enum ID: Hashable { case task(String), widgets(String), apps(String) }
        var title: String {
            switch self {
            case .task(let task): task.title
            case .widgets(let query): "Search widgets for “\(query)”"
            case .apps(let match): match.title
            }
        }
        var id: ID {
            switch self {
            case .task(let task): .task(task.id)
            case .widgets(let query): .widgets(query)
            case .apps(let match): .apps(match.query)
            }
        }
    }

    @ObservedObject var model: DockModel
    let choose: (StudioSettingsTask) -> Void
    let dismiss: () -> Void
    let searchLibrary: (StudioLibraryTab, String) -> Void
    @Environment(\.studioAccess) private var access
    @State private var query = ""
    @State private var appIndex = AppSearchIndex()
    @State private var selection: Result.ID?
    @FocusState private var focused: Bool

    private func results() -> [Result] {
        let activated = access.canUseFeatures(model)
        let tasks = StudioSettingsTask.matches(query, primary: !model.isAdditionalDock, activated: activated,
                                              companionAccess: access.canAccess(model, .pet), companionName: model.toolkit.pet.displayName)
        var rows = tasks.map(Result.task)
        guard activated, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return rows }
        if !StudioLibraryWidget.search(query, category: "All").isEmpty { rows.append(.widgets(query)) }
        if let apps = appIndex.settingsMatch(query, includingPins: model.apps) { rows.append(.apps(apps)) }
        return rows
    }

    private func selected(in rows: [Result]) -> Result? {
        rows.first { $0.id == selection } ?? rows.first
    }

    private func open(_ row: Result) {
        switch row {
        case .task(let task): choose(task)
        case .widgets(let text): searchLibrary(.widgets, text)
        case .apps(let match): searchLibrary(.apps, match.query)
        }
    }

    private func edit(_ text: String) {
        guard text != query else { return }
        selection = nil
        query = text
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.intersection([.shift, .control, .option, .command]).isEmpty,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
        if press.key == .escape { dismiss(); return .handled }
        let rows = results()
        guard !rows.isEmpty else { return .ignored }
        let current = rows.firstIndex { $0.id == selection } ?? 0
        let index = min(rows.count - 1, max(0, current + (press.key == .downArrow ? 1 : -1)))
        selection = rows[index].id
        return .handled
    }

    var body: some View {
        let rows = results()
        let active = selected(in: rows)?.id
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search settings", text: Binding(get: { query }, set: edit)).textFieldStyle(.plain).focused($focused)
                    .onKeyPress(keys: [.upArrow, .downArrow, .escape], phases: [.down, .repeat], action: handleKey)
                    .onSubmit { if let row = selected(in: results()) { open(row) } }
                    .accessibilityHint("Use the arrow keys to choose a result and Return to open it.")
                if !query.isEmpty {
                    Button { edit(""); focused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear settings search")
                }
            }.padding(10).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(rows) { row in
                            Button { open(row) } label: {
                                label(for: row).padding(10).contentShape(Rectangle())
                            }
                                .buttonStyle(.plain)
                                .accessibilityLabel(row.title)
                                .background(row.id == active ? Color.accentColor.opacity(0.14) : .clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .leading) {
                                    if row.id == active {
                                        Capsule().fill(Color.accentColor).frame(width: 3, height: 18)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                                .accessibilityAddTraits(row.id == active ? .isSelected : [])
                                .id(row.id)
                        }
                        if rows.isEmpty { ContentUnavailableView.search(text: query) }
                    }
                }
                .onChange(of: active) { _, id in if let id { scroll.scrollTo(id) } }
                .onChange(of: rows.map(\.id)) { _, ids in
                    if let selection, !ids.contains(selection) { self.selection = nil }
                }
            }
            if rows.count > 1 {
                Text("↑↓ to choose  ·  Return to open").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }.onReceive(model.toolkit.$appIndex) { appIndex = $0 }
        .task {
            await Task.yield()
            if !Task.isCancelled {
                focused = true
                if access.canUseFeatures(model) { model.toolkit.scanApplications() }
            }
        }
    }

    @ViewBuilder private func label(for result: Result) -> some View {
        switch result {
        case .task(let task):
            HStack {
                Label(task.title, systemImage: task.icon)
                Spacer()
                Text(task.destination(storeKit: access.purchasesEnabled)).font(.caption).foregroundStyle(.secondary)
            }
        case .widgets:
            HStack {
                Label(result.title, systemImage: "square.grid.2x2")
                Spacer()
                Text("Widgets").font(.caption).foregroundStyle(.secondary)
            }
        case .apps(let match):
            HStack {
                Group {
                    if let app = match.first { Image(nsImage: app.icon).resizable() }
                    else { Image(systemName: "square.grid.2x2").resizable().scaledToFit() }
                }.frame(width: 24, height: 24).accessibilityHidden(true)
                Text(match.title)
                Spacer()
                Text("Apps").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DockQuickStart: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    @Environment(\.studioAccess) private var access
    struct Addition {
        let widgets: [ToolKind]
        let historyID: UUID
    }
    @Binding var addition: Addition?
    let returnFocus: StudioLibraryTab?
    let dismiss: () -> Void
    let browse: (StudioLibraryTab) -> Void
    @FocusState private var focusedBrowse: StudioLibraryTab?
    @AccessibilityFocusState private var accessibleBrowse: StudioLibraryTab?

    var body: some View {
        let availableSets = DockStarterSet.allCases.filter { set in
            set.widgets.allSatisfy { access.canAccess(model, $0) }
        }
        let hasMissingWidgets = availableSets.contains { set in
            set.widgets.contains { !kit.enabled.contains($0.rawValue) }
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Start with a few widgets").font(.headline)
                Spacer()
                Button("Skip guide", action: dismiss).buttonStyle(.link)
            }
            Text(hasMissingWidgets ? "Pick a set to add its missing widgets, or choose items individually below." : "Your starter widgets are already on the Dock. Choose apps or browse below to make it yours.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 8) {
                ForEach(availableSets, id: \.self) { set in
                    let complete = set.widgets.allSatisfy { kit.enabled.contains($0.rawValue) }
                    Button {
                        let added = model.addStarterSet(set)
                        if !added.isEmpty, let id = model.studioHistory.last?.id {
                            addition = Addition(widgets: added, historyID: id)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(complete ? set.rawValue + " · Added" : set.rawValue, systemImage: complete ? "checkmark" : "plus").font(.callout.weight(.semibold))
                            Text(set.widgets.map(\.title).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }.disabled(complete)
                    .accessibilityLabel(complete ? set.rawValue + " widgets already added" : "Add " + set.rawValue + " widgets")
                    .accessibilityValue(complete ? "On your Dock" : set.widgets.map(\.title).joined(separator: ", "))
                }
            }
            if let addition, addition.historyID == model.studioHistory.last?.id {
                HStack {
                    Text("Added " + addition.widgets.map(\.title).joined(separator: ", ")).font(.caption)
                    Button("Undo") { model.undoStudioLayout(); self.addition = nil }.buttonStyle(.link)
                }
            }
            HStack(spacing: 16) {
                browseButton("Choose apps…", tab: .apps)
                browseButton("Browse widgets", tab: .widgets)
            }.controlSize(.small)
        }.padding(14).background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            .task {
                guard let returnFocus else { return }
                await Task.yield()
                if !Task.isCancelled {
                    focusedBrowse = returnFocus
                    accessibleBrowse = returnFocus
                }
            }
    }

    private func browseButton(_ title: LocalizedStringKey, tab: StudioLibraryTab) -> some View {
        Button(title) { browse(tab) }
            .focusable()
            .focused($focusedBrowse, equals: tab)
            .accessibilityFocused($accessibleBrowse, equals: tab)
            .onKeyPress(keys: [.space, .return]) { press in
                guard press.modifiers.isEmpty else { return .ignored }
                browse(tab)
                return .handled
            }
    }
}

enum StudioLibraryTab: String {
    case widgets = "Widgets", apps = "Apps"
}

private struct StudioLibrary: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    let openPurchases: () -> Void
    let focusSearchOnOpen: Bool
    @Environment(\.studioAccess) private var access
    @FocusState private var searchFocused: Bool
    @State private var library: StudioLibraryTab
    @State private var appNotice: String?
    @State private var widgetQuery = ""
    @State private var appQuery = ""
    @State private var category = "All"
    @State private var dockWidgetsOnly = false
    @State private var dockAppsOnly = false
    @State private var compactToolbar = false

    init(model: DockModel, initialTab: StudioLibraryTab, initialQuery: String, focusSearchOnOpen: Bool, openPurchases: @escaping () -> Void) {
        self.model = model; kit = model.toolkit; self.openPurchases = openPurchases
        self.focusSearchOnOpen = focusSearchOnOpen
        _library = State(initialValue: initialTab)
        _widgetQuery = State(initialValue: initialTab == .widgets ? initialQuery : "")
        _appQuery = State(initialValue: initialTab == .apps ? initialQuery : "")
    }

    private func browseWidgets() {
        library = .widgets
        widgetQuery = ""
        category = "All"
        dockWidgetsOnly = false
    }

    private var widgets: [StudioLibraryWidget] {
        StudioLibraryWidget.gallery(query: widgetQuery, category: category, dockOnly: dockWidgetsOnly, model: model, access: access)
    }

    private var apps: [DockApp] {
        let matches = kit.appIndex.search(appQuery, includingPins: model.apps, availableOnly: false)
        guard dockAppsOnly else { return matches }
        let pins = Set(model.apps.map(\.id))
        return matches.filter { pins.contains($0.id) }
    }

    private func browseApp() {
        guard let app = model.pickApplicationFile() else { return }
        appNotice = model.chooseApp(app, replacing: nil) ? "Added " + app.name + " to your Dock." : model.systemError
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let toolbar = compactToolbar && library == .apps
                ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 12))
            toolbar {
                HStack(spacing: 12) {
                    Picker("Library", selection: $library) { Text("Widgets").tag(StudioLibraryTab.widgets); Text("Apps").tag(StudioLibraryTab.apps) }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 155)
                    let query = library == .widgets ? $widgetQuery : $appQuery
                    HStack {
                        Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .keyboardShortcut("f", modifiers: .command)
                            .accessibilityLabel("Focus Library search").help("Search the Library (⌘F)")
                        TextField(library == .widgets ? "Search widgets or tasks" : "Find an app", text: query)
                            .textFieldStyle(.plain).focused($searchFocused)
                        if !query.wrappedValue.isEmpty {
                            Button { query.wrappedValue = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .accessibilityLabel("Clear search").help("Clear search")
                        }
                    }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    Toggle("In my Dock", isOn: library == .widgets ? $dockWidgetsOnly : $dockAppsOnly)
                        .toggleStyle(.button).controlSize(.small)
                        .help("Show only items already in this Dock")
                }
                if library == .apps {
                    HStack(spacing: 12) {
                        Button("Browse…", action: browseApp).accessibilityLabel("Browse for an app").help("Choose an application from any folder or mounted drive")
                        Button { kit.scanApplications(force: true) } label: { Image(systemName: "arrow.clockwise") }
                            .disabled(kit.scanningApps).help("Refresh installed apps").accessibilityLabel("Refresh installed apps")
                    }
                }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 600 } action: { compactToolbar = $0 }
            if library == .widgets {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(["All", "Everyday", "Productivity", "Media", "Developer", "Companions"], id: \.self) { value in
                            Button { category = value } label: {
                                Text(value).font(.system(size: 11, weight: .medium)).padding(.horizontal, 11).padding(.vertical, 7)
                                    .background(category == value ? Color.primary.opacity(0.11) : .clear, in: Capsule())
                            }.buttonStyle(.plain).accessibilityAddTraits(category == value ? .isSelected : [])
                                .accessibilityIdentifier("library.category." + value)
                        }
                    }
                }.scrollIndicators(.hidden)
                let matches = widgets
                if matches.isEmpty {
                    ContentUnavailableView {
                        Label(widgetQuery.isEmpty ? "No widgets in this view" : "No widgets found", systemImage: "square.grid.2x2")
                    } description: {
                        Text(dockWidgetsOnly ? "Browse all widgets to find something to add." : "Try a task like “timer” or “play music”, or browse the full library.")
                    } actions: { Button("Browse all widgets", action: browseWidgets) }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 12)], spacing: 12) {
                        ForEach(matches) { widget in
                            StudioWidgetCard(widget: widget, model: model, openPurchases: openPurchases)
                        }
                    }
                }
            } else {
                if kit.scanningApps { ProgressView("Finding your apps…").controlSize(.small) }
                if let appNotice { Text(appNotice).font(.caption).foregroundStyle(.secondary) }
                let matches = apps
                if !kit.scanningApps && matches.isEmpty {
                    ContentUnavailableView {
                        Label(appQuery.isEmpty ? "No apps in this view" : "No apps found", systemImage: "square.grid.2x2")
                    } description: {
                        Text(dockAppsOnly ? "Browse installed apps to choose one for your Dock." : "Try another app name or refresh your installed apps.")
                    } actions: {
                        if dockAppsOnly || !appQuery.isEmpty {
                            Button("Browse all apps") { appQuery = ""; dockAppsOnly = false }
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
                    ForEach(matches) { app in
                        let pinned = model.apps.contains(app)
                        let toggle = {
                            appNotice = nil
                            let item = DockStudioItem(kind: .app, value: app.id)
                            if pinned { _ = model.removeStudioItem(item) } else { _ = model.placeStudioItem(item) }
                        }
                        VStack(spacing: 9) {
                            VStack(spacing: 9) {
                                Image(nsImage: app.icon).resizable().frame(width: 44, height: 44)
                                Text(app.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                Text(pinned ? "In your Dock" : "Drag to add").font(.system(size: 9)).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity).padding(.top, 14)
                                .overlay { NativeStudioDragSource(item: DockStudioItem(kind: .app, value: app.id), clicked: {}) }
                            Button(pinned ? "Remove from Dock" : "Add to Dock", action: toggle)
                                .controlSize(.small)
                                .accessibilityLabel(pinned ? "Remove " + app.name + " from Dock" : "Add " + app.name + " to Dock")
                        }.padding(12)
                            .frame(maxWidth: .infinity)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(pinned ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.06)))
                    }
                }
            }
        }.onChange(of: library, initial: true) { _, value in
            appNotice = nil
            if value == .apps { kit.scanApplications() }
        }
            .onChange(of: appQuery) { appNotice = nil }
            .task {
                if focusSearchOnOpen {
                    // The previous guide button is torn down in this same update.
                    // Let the new search field join its window's responder chain first.
                    await Task.yield()
                    if !Task.isCancelled { searchFocused = true }
                }
            }
            .onReceive(model.studioSectionRequests) { if $0 == .library { browseWidgets() } }
    }
}

struct StudioWidgetCard: View {
    let widget: StudioLibraryWidget
    @ObservedObject var model: DockModel
    let openPurchases: () -> Void
    @Environment(\.studioAccess) private var access
    private var available: Bool { widget.available(in: model, access: access) }
    private var pinned: Bool { available && widget.pinned(in: model) }
    private var item: DockStudioItem { model.studioItem(widget.entry)! }

    private func activate() {
        guard available else { openPurchases(); return }
        if pinned { _ = model.removeStudioItem(item) } else { _ = model.placeStudioItem(item) }
    }

    @ViewBuilder private var setupButton: some View {
        if pinned {
            switch widget.entry {
            case .usage:
                setupLink(action: model.openCodexConnection)
            case .tool(let kind) where kind.hasConnectionSettings:
                setupLink { model.openConnectionSettings(kind) }
            default:
                EmptyView()
            }
        }
    }

    private func setupLink(action: @escaping () -> Void) -> some View {
        Button("Set up…", action: action)
            .buttonStyle(.link)
            .accessibilityLabel("Set up " + widget.entry.title)
    }

    @ViewBuilder private var preview: some View {
        if case .tool(let kind) = widget.entry {
            let shape = model.toolkit.shape(for: kind)
            if let width = shape.width(height: 72) {
                ShapedWidgetFace(kind: kind, style: shape, caption: kind == .focus ? "25:00" : kind == .weather ? "72°" : kind.title, accent: model.color)
                    .frame(width: width).frame(maxWidth: .infinity)
            } else { WidgetShowcase(kind: kind) }
        } else { StudioEntryPreview(entry: widget.entry, model: model, usesDockSize: false) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                preview.frame(height: 72).allowsHitTesting(false).accessibilityHidden(true)
                HStack {
                    Text(widget.entry.title).font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 2)
                    if pinned { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor).accessibilityLabel("In your Dock") }
                }
                Text(widget.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            }.overlay {
                if available { NativeStudioDragSource(item: item, clicked: {}) }
            }
            HStack(spacing: 8) {
                Button(pinned ? "Remove from Dock" : available ? "Add to Dock" : "View access options", action: activate)
                    .accessibilityLabel(widget.entry.title + (pinned ? ", remove from Dock" : available ? ", add to Dock" : ", view access options"))
                setupButton
            }.controlSize(.small)
            if pinned, case .tool(.music) = widget.entry {
                HStack(spacing: 8) {
                    Text("Set up").foregroundStyle(.secondary)
                    ForEach([ToolKind.spotify, .appleMusic]) { player in
                        Button(player.title) { model.openConnectionSettings(player) }
                            .buttonStyle(.link).accessibilityLabel("Set up " + player.title)
                    }
                }.font(.caption)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(pinned ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08)))
    }
}

private enum StudioFinish: String, CaseIterable {
    case automatic = "Automatic", glass = "Glass", graphite = "Graphite", pearl = "Pearl"

    var detail: String {
        switch self {
        case .automatic: return "Follows your Mac"
        case .glass: return "Dark glass"
        case .graphite: return "Solid dark"
        case .pearl: return "Light glass"
        }
    }

    var stops: [Gradient.Stop] {
        switch self {
        case .automatic:
            return [.init(color: .white, location: 0), .init(color: Color(white: 0.85), location: 0.48),
                    .init(color: Color(white: 0.24), location: 0.49), .init(color: Color(white: 0.15), location: 1)]
        case .glass:
            return [.init(color: Color(white: 0.4), location: 0), .init(color: Color(white: 0.14), location: 1)]
        case .graphite:
            return [.init(color: Color(white: 0.14), location: 0), .init(color: Color(white: 0.14), location: 1)]
        case .pearl:
            return [.init(color: .white, location: 0), .init(color: Color(white: 0.85), location: 1)]
        }
    }
}

struct StudioAppearance: View {
    @ObservedObject var model: DockModel
    @ObservedObject private var kit: Toolkit
    @State private var pane: Pane = .theme

    enum Pane: String, CaseIterable {
        case theme = "Theme & Color"
        case position = "Size & Position"
        case widgets = "Widgets"
    }

    init(model: DockModel, pane: Pane = .theme) {
        self.model = model
        kit = model.toolkit
        _pane = State(initialValue: pane)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Appearance controls", selection: $pane) {
                ForEach(Pane.allCases, id: \.self) { pane in
                    Text(pane.rawValue).tag(pane)
                }
            }.pickerStyle(.segmented).labelsHidden()
            switch pane {
            case .theme:
                themeControls
            case .position:
                StudioToolbarSize(model: model)
                positionControls
            case .widgets:
                StudioWidgetShapes(model: model)
                StudioPanel(title: "Widget style") {
                    Toggle("Rich widget cards", isOn: $kit.richWidgets)
                    Toggle("Use album colors in music widgets", isOn: $model.albumColors)
                }
            }
        }
    }

    @ViewBuilder private var themeControls: some View {
        let selectedTheme = model.theme == "System" ? "Automatic" : model.theme
        StudioPanel(title: "Theme") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    ForEach(StudioFinish.allCases, id: \.self) { finishCard($0, selected: selectedTheme) }
                }
                VStack(spacing: 12) {
                    HStack(spacing: 12) { finishCard(.automatic, selected: selectedTheme); finishCard(.glass, selected: selectedTheme) }
                    HStack(spacing: 12) { finishCard(.graphite, selected: selectedTheme); finishCard(.pearl, selected: selectedTheme) }
                }
            }
        }
        StudioPanel(title: "Color") {
            StudioColorPacks(model: model)
            Text("Color packs adapt to light and dark appearance. Your custom color stays available.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func finishCard(_ finish: StudioFinish, selected selectedTheme: String) -> some View {
        let theme = finish.rawValue
        return Button { model.theme = theme } label: {
            VStack(spacing: 4) {
                HStack(spacing: 5) { ForEach(0..<4) { i in RoundedRectangle(cornerRadius: 5).fill([Color.blue, .purple, .orange, .green][i].gradient).frame(width: 19, height: 23) } }
                    .padding(10).background {
                        LinearGradient(stops: finish.stops, startPoint: .topLeading, endPoint: .bottomTrailing)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.12)))
                    }.padding(.bottom, 4)
                Text(theme).font(.caption.weight(.medium))
                Text(finish.detail).font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).padding(12).background(selectedTheme == theme ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(selectedTheme == theme ? Color.accentColor : .secondary.opacity(0.15)))
        }.buttonStyle(.plain).accessibilityLabel(theme).accessibilityHint(finish.detail)
            .accessibilityAddTraits(selectedTheme == theme ? .isSelected : [])
    }

    private var positionControls: some View {
        StudioPanel(title: "Position") {
            TextField("Dock name", text: $model.dockName).textFieldStyle(.roundedBorder)
            StudioNumberControl(title: "Horizontal position", value: $model.alignment, range: 0...1, step: 0.01, scale: 100, unit: "%")
            LabeledContent("Edge") {
                DockEdgeSegments(selection: model.edgeSelection).fixedSize()
            }.disabled(model.replacingDock)
            if model.effectiveEdge == "Floating" { StudioNumberControl(title: "Vertical position", value: $model.elevation, range: 0...1, step: 0.01, scale: 100, unit: "%") }
            Toggle("Automatically hide and show the Dock", isOn: Binding(get: { kit.autoHide }, set: { kit.autoHide = $0; model.visibilityAction?() }))
            Text(model.isAdditionalDock
                 ? "When hiding is on, move the pointer to this Dock’s screen edge to show it."
                 : "Press ⌥⌘D anywhere to turn hiding on or off. While hidden, move the pointer to the screen edge to show the Dock.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct StudioWidgetShapes: View {
    @ObservedObject var model: DockModel
    @State private var selected: ToolKind = .focus
    var body: some View {
        StudioPanel(title: "Widget shapes") {
            StudioChoiceControl(title: "Customize widget", selection: Binding(get: { selected.rawValue }, set: { selected = ToolKind(rawValue: $0) ?? .focus }), options: ToolKind.allCases.filter { $0 != .spacer && $0 != .separator }.map { StudioChoice(value: $0.rawValue, title: $0.title, icon: $0.icon) })
            HStack(spacing: 10) {
                ForEach(WidgetShapeStyle.allCases) { shape in
                    Button { model.setWidgetShape(shape, for: selected) } label: {
                        VStack(spacing: 8) {
                            WidgetSilhouette(style: shape).fill(model.color.opacity(0.2))
                                .overlay(Image(systemName: selected.icon).foregroundStyle(model.color))
                                .frame(width: shape.width(height: 48) == 48 ? 48 : 86, height: 48)
                            Text(shape.title).font(.caption.weight(.medium))
                        }.frame(maxWidth: .infinity).padding(10)
                            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(model.toolkit.shape(for: selected) == shape ? Color.accentColor : Color.secondary.opacity(0.15), lineWidth: model.toolkit.shape(for: selected) == shape ? 2 : 1))
                    }.buttonStyle(.plain).accessibilityLabel(shape.title + " shape for " + selected.title)
                }
            }
            Text("Mix shapes on the same Dock. Compact shapes open the full widget when clicked. Right-click a Dock or preview widget to change its shape there.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct StudioColorPacks: View {
    @ObservedObject var model: DockModel
    @State private var group = "All"
    @State private var selectedPack = "Classic"
    private var pack: AccentPalette.Pack {
        AccentPalette.packs.first { $0.name == selectedPack } ?? AccentPalette.packs[0]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Color collections").font(.headline)
                Spacer()
                Text("\(AccentPalette.packs.count) packs · \(AccentPalette.packs.reduce(0) { $0 + $1.colors.count }) colors")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(AccentPalette.groups, id: \.self) { category in
                        Button {
                            group = category
                            if category != "All", pack.group != category,
                               let first = AccentPalette.packs.first(where: { $0.group == category }) {
                                selectedPack = first.name
                            }
                        } label: {
                            Text(category).font(.caption.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 6)
                                .background(group == category ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.06), in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(group == category ? .isSelected : [])
                    }
                }
            }.scrollIndicators(.hidden)
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pack.name + " accents").font(.callout.weight(.semibold))
                    Text("Current · " + model.accent).font(.caption).foregroundStyle(.secondary)
                }.frame(minWidth: 100, alignment: .leading)
                Spacer(minLength: 0)
                ForEach(pack.colors, id: \.self) { name in
                    Button { model.accent = name } label: {
                        Circle().fill(AccentPalette.color(name)).frame(width: 23, height: 23).padding(3)
                            .overlay(Circle().stroke(model.accent == name ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 2))
                    }.buttonStyle(.plain).help(name).accessibilityLabel(name + " accent")
                        .accessibilityAddTraits(model.accent == name ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                ColorPicker("Custom color", selection: Binding(get: { model.color }, set: { model.accent = AccentPalette.hex($0) }), supportsOpacity: false)
                    .fixedSize().help("Choose a custom accent")
                if let custom = model.lastCustomAccent, custom != model.accent {
                    Button { model.accent = custom } label: {
                        HStack(spacing: 5) {
                            Circle().fill(AccentPalette.color(custom)).frame(width: 12, height: 12)
                            Text("Use " + custom)
                        }
                    }.accessibilityLabel("Use custom accent " + custom)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                ForEach(AccentPalette.packs.filter { group == "All" || $0.group == group }) { collection in
                    Button {
                        selectedPack = collection.name
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 0) {
                                ForEach(collection.colors, id: \.self) { name in
                                    Rectangle().fill(AccentPalette.color(name)).frame(height: 24)
                                }
                            }.clipShape(RoundedRectangle(cornerRadius: 7))
                            HStack {
                                Text(collection.name).font(.callout.weight(.semibold))
                                Spacer(minLength: 2)
                                if collection.colors.contains(model.accent) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                }
                            }
                            Text(collection.mood).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                .frame(height: 27, alignment: .topLeading)
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selectedPack == collection.name ? Color.accentColor : Color.secondary.opacity(0.15), lineWidth: selectedPack == collection.name ? 2 : 1))
                    }.buttonStyle(.plain).help(collection.mood)
                        .accessibilityLabel(collection.name + " color pack, " + collection.mood)
                        .accessibilityAddTraits(selectedPack == collection.name ? .isSelected : [])
                }
            }
        }.onAppear {
            selectedPack = AccentPalette.packs.first { $0.colors.contains(model.accent) }?.name ?? "Classic"
        }
    }
}

struct StudioBehavior: View {
    @ObservedObject var model: DockModel
    @Environment(\.studioAccess) private var access
    private var visibilityHelp: String {
        if model.isAdditionalDock {
            return "To bring this Dock back, open Settings from the DockGrove menu bar icon. Choose Manage docks… and turn on Show beside its name."
        }
        return model.replacingDock
            ? "While DockGrove is your Dock, turning this off hides it automatically instead, so a Dock is always one pointer move away."
            : "Turned off, DockGrove stays hidden until you turn this back on or press ⌥⌘D."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StudioPanel(title: "At a glance") {
                Toggle("Show Applications stack first", isOn: Binding(get: { model.showApplicationsStack }, set: model.setApplicationsStackShown))
                Toggle("Show clock and date", isOn: model.studioItemVisibility(DockStudioItem(kind: .clock)))
                Toggle(access.canAccessAI(model) ? "Show Codex usage tile" : "Codex usage · Full Access", isOn: model.studioItemVisibility(DockStudioItem(kind: .usage))).disabled(!access.canAccessAI(model))
                if !model.isAdditionalDock {
                    Toggle("Use DockGrove as my Dock", isOn: Binding(get: { model.replacingDock }, set: { model.changeDockAction?($0) }))
                    Text("Turning this off, quitting DockGrove or Restore Apple Dock… brings back Apple’s Dock with your original settings.").font(.caption).foregroundStyle(.secondary)
                    Button("Restore Apple Dock…") { model.restoreAppleDockAction?() }
                        .disabled(!model.canRestoreAppleDock)
                        .help("Put back your original Dock settings and relaunch Apple’s Dock")
                }
                Toggle(model.isAdditionalDock ? "Show this Dock" : "Show DockGrove", isOn: Binding(get: { model.visible }, set: { model.setShown($0) }))
                Text(visibilityHelp).font(.caption).foregroundStyle(.secondary)
                if let error = model.systemError { Text(error).font(.caption).foregroundStyle(.orange) }
            }
            WorkspaceSettings(model: model, kit: model.toolkit).id(BehaviorAnchor.display)
            if !model.isAdditionalDock { SnapSettings(model: model).id(BehaviorAnchor.snapping) }
            if access.canAccessAI(model) {
                StudioPanel(title: "Codex usage") {
                    Text("Manage your ChatGPT sign-in and usage refresh in Connections.").font(.callout).foregroundStyle(.secondary)
                    Button("Account settings") { model.openCodexConnection() }
                }
            }
        }
    }
}

private struct StudioPanel<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { Text(title).font(.headline); content() }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.primary.opacity(0.07)))
    }
}


struct StudioToolbarSize: View {
    @ObservedObject var model: DockModel
    var body: some View {
        StudioPanel(title: "Size") {
            HStack(spacing: 12) {
                preset("Compact", width: 0.65, height: 88, icon: 40)
                preset("Balanced", width: 0.85, height: 104, icon: 48)
                preset("Spacious", width: 1, height: 140, icon: 56)
            }
            DockLengthSlider(model: model, onBegin: model.rememberStudioLayout)
            Toggle("Fit length to content", isOn: Binding(get: { model.fitToolbarToContent }, set: { fit in
                guard fit != model.fitToolbarToContent else { return }
                model.rememberStudioLayout()
                model.fitToolbarToContent = fit
            }))
            if model.fitToolbarToContent {
                Text("The Dock is only as long as its items need, up to the Dock length. Moving the Dock length slider turns this off.").font(.caption).foregroundStyle(.secondary)
            }
            StudioNumberControl(title: "Dock height", value: Binding(get: { model.barHeight }, set: { model.toolbarHeight = $0 }), range: max(88, model.iconSize + 44)...180, step: 2, unit: "pt", onBegin: model.rememberStudioLayout)
            StudioNumberControl(title: "Icon size", value: $model.iconSize, range: 32...64, step: 2, unit: "pt", onBegin: model.rememberStudioLayout)
            HStack(alignment: .top) {
                Text("Dock length is a percentage of your display and applies on every edge. The Dock keeps each widget whole and uses pages when needed. Height grows to keep icons comfortable.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reset size") { apply(width: 1, height: 92, icon: 48, fit: true) }
            }
        }
    }
    private func apply(width: Double, height: Double, icon: Double, fit: Bool) {
        guard model.widthFraction != width || model.toolbarHeight != height || model.iconSize != icon || model.fitToolbarToContent != fit else { return }
        model.rememberStudioLayout()
        model.widthFraction = width; model.toolbarHeight = height; model.iconSize = icon; model.fitToolbarToContent = fit
    }
    private func preset(_ title: String, width: Double, height: Double, icon: Double) -> some View {
        Button {
            apply(width: width, height: height, icon: icon, fit: false)
        } label: {
            VStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 7).fill(model.color.opacity(0.16))
                    .overlay(HStack(spacing: 5) { ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 3).fill(model.color.opacity(0.7)).frame(width: 9, height: 9) } })
                    .frame(width: 112 * width, height: height / 4)
                    .frame(height: 35)
                Text(title).font(.caption.weight(.medium))
            }.frame(maxWidth: .infinity).padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel(title + " toolbar size")
    }
}


/// Native Dock length slider, like System Settings ▸ Desktop & Dock ▸ Size. Moving it sets an
/// explicit length, which turns off fit-to-items so the change is always visible.
struct DockLengthSlider: View {
    @ObservedObject var model: DockModel
    var onBegin: () -> Void = {}
    @State private var editing = false
    @State private var recordedEdit = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dock length")
                Spacer()
                Text("\(Int((model.widthFraction * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("Short").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { model.widthFraction }, set: { fraction in
                    model.setDockLength(fraction) {
                        if !editing || !recordedEdit { onBegin() }
                        recordedEdit = editing
                    }
                }), in: 0.35...1) { active in
                    editing = active
                    recordedEdit = false
                }
                .accessibilityLabel("Dock length")
                .accessibilityValue("\(Int((model.widthFraction * 100).rounded())) percent of the display")
                .help("Drag to change how long the Dock is")
                Text("Long").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Scrubbable value badge with discrete buttons for keyboard and assistive access.
struct StudioNumberControl: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var scale: Double = 1
    let unit: String
    var onBegin: () -> Void = {}
    @State private var dragOrigin: Double?
    @State private var recordedDrag = false
    static func bounded(_ value: Double, range: ClosedRange<Double>, step: Double) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(range.upperBound, max(range.lowerBound, range.lowerBound + ((value - range.lowerBound) / step).rounded() * step))
    }
    private func change(_ proposed: Double, dragging: Bool = false) {
        let next = Self.bounded(proposed, range: range, step: step)
        guard next != value else { return }
        if !dragging || !recordedDrag { onBegin() }
        recordedDrag = dragging
        value = next
    }
    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer()
            Button { change(value - step) } label: { Image(systemName: "minus").frame(width: 28, height: 28) }
                .buttonStyle(.plain).disabled(value <= range.lowerBound).accessibilityLabel("Decrease " + title.lowercased())
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.and.right").font(.caption2).foregroundStyle(.secondary)
                Text("\(Int((value * scale).rounded())) \(unit)").monospacedDigit().fontWeight(.semibold)
            }.frame(width: 104, height: 36)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(dragOrigin == nil ? 0.15 : 0.6)))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { gesture in
                    let origin = dragOrigin ?? value
                    if dragOrigin == nil { dragOrigin = origin }
                    change(origin + Double(gesture.translation.width / 4) * step, dragging: true)
                }.onEnded { _ in dragOrigin = nil; recordedDrag = false })
                .help("Drag left or right to adjust " + title.lowercased())
                .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue("\(Int((value * scale).rounded())) \(unit)")
            Button { change(value + step) } label: { Image(systemName: "plus").frame(width: 28, height: 28) }
                .buttonStyle(.plain).disabled(value >= range.upperBound).accessibilityLabel("Increase " + title.lowercased())
        }
    }
}

struct StudioChoice: Identifiable {
    let value: String
    let title: String
    var icon: String = "circle.grid.2x2"
    var id: String { value }
}

struct StudioChoiceControl: View {
    let title: String
    @Binding var selection: String
    let options: [StudioChoice]
    @State private var showing = false
    @State private var query = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var filtered: [StudioChoice] {
        options.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if !showing { query = "" }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { showing.toggle() }
            } label: {
                HStack {
                    Text(title).foregroundStyle(.primary)
                    Spacer()
                    Label(options.first { $0.value == selection }?.title ?? selection, systemImage: options.first { $0.value == selection }?.icon ?? "circle.grid.2x2")
                    Image(systemName: showing ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }.padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(title + ": " + (options.first { $0.value == selection }?.title ?? selection))
                .accessibilityValue(showing ? "Expanded" : "Collapsed")
                .help(showing ? "Collapse choices" : "Show choices inline")
            if showing {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search " + title.lowercased(), text: $query).textFieldStyle(.plain)
                    }.padding(9).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190))], spacing: 10) {
                            ForEach(filtered) { option in
                                Button { selection = option.value } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: option.icon).font(.title3).frame(width: 28)
                                        Text(option.title).fontWeight(.medium).multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                        if selection == option.value { Image(systemName: "checkmark.circle.fill") }
                                    }.frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).padding(10)
                                        .background(selection == option.value ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                                }.buttonStyle(.plain).accessibilityAddTraits(selection == option.value ? .isSelected : [])
                            }
                        }
                        if filtered.isEmpty { Text("No matching choices").foregroundStyle(.secondary).padding() }
                    }.frame(height: options.count > 6 ? 220 : 90)
                    HStack {
                        Text("Select a card to apply it.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Collapse") { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { showing = false } }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 12)
            }
        }.background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
    }
}
