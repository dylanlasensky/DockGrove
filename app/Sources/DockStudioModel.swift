import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let dockStudioItem = UTType(exportedAs: "com.dylan.wavedock.studio-item", conformingTo: .data)
}

struct DockStudioItem: Codable, Transferable, Equatable {
    enum Kind: String, Codable { case app, widget, clock, usage }
    var kind: Kind
    var value: String
    var shape: String? = nil
    var id: String {
        switch kind { case .app: return "app:" + value; case .widget: return value; case .clock: return "clock"; case .usage: return "usage" }
    }
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .dockStudioItem)
    }
    init(kind: Kind, value: String = "") { self.kind = kind; self.value = value }
    init?(_ entry: DockEntry) {
        switch entry {
        case .app(let app): self.init(kind: .app, value: app.id)
        case .tool(let tool): self.init(kind: .widget, value: tool.rawValue)
        case .clock: self.init(kind: .clock)
        case .usage: self.init(kind: .usage)
        case .add, .applications: return nil
        }
    }
}

enum DockPinDrop {
    /// SwiftUI can finish importing several Transferables out of order. Keep Finder's
    /// original provider order while the URLs load, then pin the whole selection at once.
    @MainActor static func receive(_ providers: [NSItemProvider],
                                   place: @escaping @MainActor (DockStudioItem) -> Void,
                                   files: @escaping @MainActor ([URL]) -> Void) -> Bool {
        if providers.count == 1, let provider = providers.first,
           provider.hasItemConformingToTypeIdentifier(UTType.dockStudioItem.identifier) {
            _ = provider.loadTransferable(type: DockStudioItem.self) { result in
                if case .success(let item) = result {
                    Task { @MainActor in place(item) }
                }
            }
            return true
        }
        guard providers.allSatisfy({ $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        return NotchFileIntake.receive(providers, completion: files)
    }
}

enum DockStarterSet: String, CaseIterable {
    case study = "Study", projects = "Projects", downtime = "Downtime"

    var widgets: [ToolKind] {
        switch self {
        case .study: return [.focus, .tasks]
        case .projects: return [.files, .notes, .calculator]
        case .downtime: return [.music, .pet, .water]
        }
    }
}

struct SavedLayoutAppearance {
    var theme: String
    var accent: String
    var albumColors: Bool
    var richWidgets: Bool
    var alignment: Double
    var elevation: Double
    var edge: String
    var applicationsStack: Bool
}

struct DockStudioSnapshot {
    let id: UUID
    var apps: [DockApp]
    var widgets: [String]
    var order: [String]
    var clock: Bool
    var usage: Bool
    var shapes: [String: String]
    var iconSize: Double
    var widthFraction: Double
    var toolbarHeight: Double
    var fitToolbarToContent: Bool
    var savedLayoutAppearance: SavedLayoutAppearance?
}

/// Every editing surface undoes changes in order. A pin edit restores only pins and tile order.
enum DockLayoutChange: Identifiable {
    case tileOrder(id: UUID, apps: [DockApp], order: [String], widgets: [String]?)
    case applicationsStack(id: UUID, wasShown: Bool)
    case layout(DockStudioSnapshot)

    var id: UUID {
        switch self {
        case .tileOrder(let id, _, _, _), .applicationsStack(let id, _): return id
        case .layout(let snapshot): return snapshot.id
        }
    }
}

extension DockModel {
    var savedAndVisibleEntryIDs: [String] {
        let stored = Set(entryOrder)
        return entryOrder + orderedEntries.map(\.id).filter { !stored.contains($0) }
    }

    func rememberTileOrder(includingWidgets: Bool = false) {
        recordLayoutChange(.tileOrder(id: UUID(), apps: apps, order: entryOrder, widgets: includingWidgets ? toolkit.enabled : nil))
    }
    func canMoveStudioEntry(_ id: String, by offset: Int) -> Bool {
        studioMoveIndices(id, by: offset, in: studioEntries.map(\.id)) != nil
    }

    private func studioMoveIndices(_ id: String, by offset: Int, in ids: [String]) -> (from: Int, to: Int)? {
        guard canUseFeatures, offset != 0, let from = ids.firstIndex(of: id),
              offset >= -from, offset < ids.count - from else { return nil }
        return (from, from + offset)
    }

    @discardableResult func moveStudioEntry(_ id: String, by offset: Int) -> Bool {
        let editable = studioEntries.map(\.id)
        guard let move = studioMoveIndices(id, by: offset, in: editable) else { return false }
        var moved = editable
        let source = moved.remove(at: move.from)
        moved.insert(source, at: move.to)
        rememberTileOrder(includingWidgets: true)
        writeTileOrder(moved, replacing: editable)
        return true
    }

    /// Write a permutation into its own slots. Untouched items retain their positions even when
    /// hidden by access or missing from the currently visible Dock.
    func writeTileOrder(_ moved: [String], replacing previous: [String]) {
        let replacements = Dictionary(uniqueKeysWithValues: zip(previous, moved))
        entryOrder = savedAndVisibleEntryIDs.map { replacements[$0] ?? $0 }

        let pins = Dictionary(uniqueKeysWithValues: apps.map { ("app:" + $0.id, $0) })
        let orderedPins = moved.compactMap { pins[$0] }
        if orderedPins.count == apps.count && orderedPins != apps {
            apps = orderedPins
            persistApps()
        }
        let enabled = Set(toolkit.enabled)
        let previousWidgets = previous.filter(enabled.contains)
        let movedWidgets = moved.filter(enabled.contains)
        if previousWidgets != movedWidgets {
            let widgetSlots = Set(previousWidgets)
            var widgets = movedWidgets.makeIterator()
            var seen = Set<String>()
            toolkit.enabled = toolkit.enabled.compactMap { id in
                guard seen.insert(id).inserted else { return nil }
                return widgetSlots.contains(id) ? widgets.next() : id
            }
        }
    }

    func setApplicationsStackShown(_ shown: Bool) {
        guard canUseFeatures, showApplicationsStack != shown else { return }
        recordLayoutChange(.applicationsStack(id: UUID(), wasShown: showApplicationsStack))
        showApplicationsStack = shown
    }
    func rememberStudioLayout() {
        rememberStudioLayout(includingAppearance: false)
    }
    func rememberStudioLayout(includingAppearance: Bool) {
        let appearance = includingAppearance ? SavedLayoutAppearance(theme: theme, accent: accent, albumColors: albumColors, richWidgets: toolkit.richWidgets, alignment: alignment, elevation: elevation, edge: toolkit.edge, applicationsStack: showApplicationsStack) : nil
        recordLayoutChange(.layout(DockStudioSnapshot(id: UUID(), apps: apps, widgets: toolkit.enabled, order: entryOrder, clock: showClock, usage: showUsageCard, shapes: toolkit.widgetShapes, iconSize: iconSize, widthFraction: widthFraction, toolbarHeight: toolbarHeight, fitToolbarToContent: fitToolbarToContent, savedLayoutAppearance: appearance)))
    }
    func recordLayoutChange(_ change: DockLayoutChange) {
        studioHistory.append(change)
        if studioHistory.count > 30 { studioHistory.removeFirst() }
    }
    @discardableResult func addStarterSet(_ set: DockStarterSet) -> [ToolKind] {
        guard canUseFeatures, set.widgets.allSatisfy(canAccess) else { return [] }
        let missing = set.widgets.filter { !toolkit.enabled.contains($0.rawValue) }
        guard !missing.isEmpty else { return [] }
        rememberStudioLayout()
        toolkit.enabled.append(contentsOf: missing.map(\.rawValue))
        return missing
    }
    /// An explicit Dock length always wins: fit-to-items would otherwise cap it at the content width
    /// and the length control would appear to do nothing.
    func setDockLength(_ fraction: Double) {
        guard fraction.isFinite else { return }
        widthFraction = min(1, max(0.35, (fraction * 100).rounded() / 100))
        if fitToolbarToContent { fitToolbarToContent = false }
    }
    func undoStudioLayout() {
        guard let change = studioHistory.popLast() else { return }
        switch change {
        case .tileOrder(_, let previousApps, let previousOrder, let widgets):
            apps = previousApps
            entryOrder = previousOrder
            if let widgets, widgets != toolkit.enabled { toolkit.enabled = widgets }
            persistApps()
        case .applicationsStack(_, let wasShown):
            showApplicationsStack = wasShown
        case .layout(let snapshot):
            restoreStudioSnapshot(snapshot)
        }
    }

    private func restoreStudioSnapshot(_ snapshot: DockStudioSnapshot) {
        if let appearance = snapshot.savedLayoutAppearance {
            theme = appearance.theme
            accent = appearance.accent
            albumColors = appearance.albumColors
            toolkit.richWidgets = appearance.richWidgets
            alignment = appearance.alignment
            elevation = appearance.elevation
            if !replacingDock { toolkit.edge = appearance.edge }
            showApplicationsStack = appearance.applicationsStack
        }
        apps = snapshot.apps; toolkit.enabled = snapshot.widgets; entryOrder = snapshot.order
        toolkit.widgetShapes = snapshot.shapes
        iconSize = snapshot.iconSize; widthFraction = snapshot.widthFraction
        toolbarHeight = snapshot.toolbarHeight; fitToolbarToContent = snapshot.fitToolbarToContent
        showClock = snapshot.clock; showUsageCard = snapshot.usage; persistApps()
    }

    /// Validate before changing anything: imported drags cannot bypass purchases.
    @discardableResult func placeStudioItem(_ item: DockStudioItem, before target: String? = nil) -> Bool {
        guard canUseFeatures, item.id != target else { return false }
        if let target, !studioEntries.contains(where: { $0.id == target }) { return false }
        if let shape = item.shape, WidgetShapeStyle(rawValue: shape) == nil { return false }
        var item = item
        switch item.kind {
        case .widget:
            guard let kind = ToolKind(rawValue: item.value), canAccess(kind) else { return false }
        case .app:
            guard item.value.hasPrefix("/") else { return false }
            let url = URL(fileURLWithPath: item.value).standardizedFileURL
            guard url.path == item.value, let app = DockApp(url: url).applicationForPinning else { return false }
            if let pin = pinnedApp(matching: app) {
                // Adding the same installation by another name leaves its existing shortcut in place.
                guard item.value == pin.id || target != nil else { return false }
                item.value = pin.id
            } else { item.value = app.id }
            guard item.id != target else { return false }
        case .usage: guard canAccessAI else { return false }
        case .clock: break
        }
        if item.kind == .app { rememberTileOrder() } else { rememberStudioLayout() }
        switch item.kind {
        case .widget:
            toolkit.toggle(ToolKind(rawValue: item.value)!, true)
            if let shape = item.shape { toolkit.widgetShapes[item.value] = shape }
        case .app:
            let app = DockApp(url: URL(fileURLWithPath: item.value))
            if !apps.contains(app) { apps.append(app); persistApps() }
        case .clock: showClock = true
        case .usage: showUsageCard = true
        }
        let previous = studioEntries.map(\.id)
        var order = previous.filter { $0 != item.id }
        let insertion = target.flatMap { order.firstIndex(of: $0) } ?? order.endIndex
        order.insert(item.id, at: insertion)
        writeTileOrder(order, replacing: previous)
        return true
    }

    private func containsStudioItem(_ item: DockStudioItem) -> Bool {
        switch item.kind {
        case .widget: return toolkit.enabled.contains(item.value)
        case .app: return studioPin(item) != nil
        case .clock: return showClock
        case .usage: return showUsageCard
        }
    }

    private func studioPin(_ item: DockStudioItem) -> DockApp? {
        guard item.value.hasPrefix("/") else { return nil }
        let app = DockApp(url: URL(fileURLWithPath: item.value))
        return pinnedApp(matching: app.applicationForPinning ?? app)
    }

    func studioItemVisibility(_ item: DockStudioItem) -> Binding<Bool> {
        Binding(get: { self.containsStudioItem(item) }, set: { shown in
            guard shown != self.containsStudioItem(item) else { return }
            if shown { self.placeStudioItem(item) } else { self.removeStudioItem(item) }
        })
    }

    @discardableResult func removeStudioItem(_ item: DockStudioItem) -> Bool {
        guard canUseFeatures else { return false }
        var item = item
        if item.kind == .app {
            guard let pin = studioPin(item) else { return false }
            item.value = pin.id
        } else if !containsStudioItem(item) { return false }
        if item.kind == .app { rememberTileOrder() } else { rememberStudioLayout() }
        switch item.kind {
        case .widget: toolkit.enabled.removeAll { $0 == item.value }
        case .app: apps.removeAll { $0.id == item.value }; persistApps()
        case .clock: showClock = false
        case .usage: showUsageCard = false
        }
        entryOrder.removeAll { $0 == item.id }
        return true
    }
}
