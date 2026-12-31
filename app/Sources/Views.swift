import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

final class TileInteraction: ObservableObject {
    @Published var hovered = false
    @Published var expanded = false
}

struct DockView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: DockModel
    @State private var page = 0
    @ObservedObject private var keyboard: DockKeyboardNavigation
    @AccessibilityFocusState private var accessibleTile: String?
    @State private var lastDrag = CGSize.zero
    @State private var draggedID: String?
    @State private var dragPoint = CGPoint.zero
    @State private var dwell = DragPageDwell()
    @State private var arrowFrames: [Int: CGRect] = [:]
    @State private var dropTarget: String?
    @State private var turnedDuringDrag = false
    @State private var studioDropTarget: String?
    @State private var studioBarTarget = false
    @GestureState private var dragging: Bool
    private let dragClock: Publishers.Autoconnect<Timer.TimerPublisher>
    var screenLookup: @MainActor (DockModel) -> NSScreen?
    init(model: DockModel, screenLookup: @escaping @MainActor (DockModel) -> NSScreen? = { $0.selectedScreen }) {
        self.model = model
        self.screenLookup = screenLookup
        self.keyboard = model.keyboard
        _dragging = GestureState(initialValue: false)
        dragClock = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    }
    var body: some View {
        // The running-app list can change during a drop. Keep page contents and indices
        // from the same render pass, including in the gesture and drop closures.
        let entries = model.canUseFeatures ? model.dockEntries : []
        let screen = screenLookup(model)
        let (width, pages) = layout(entries, on: screen)
        let current = min(page, pages.count - 1)
        let keyboardPages = pages.map { page in
            page.compactMap { entry -> String? in
                if case .tool(let kind) = entry, kind == .separator || kind == .spacer { return nil }
                return entry.id
            }
        }
        HStack(spacing: 8) {
            DockActivateButton(model: model, locked: !model.canUseFeatures)
                .modifier(keyboardTarget(DockKeyboardNavigation.activation))
            Button { page = max(0, current - 1) } label: { Image(systemName: "chevron.left").frame(width: 24, height: 46) }
                .background(arrowGeometry(-1))
                .foregroundStyle(dwell.direction == -1 ? model.color : .primary)
                .disabled(current == 0).help("Previous Dock page. Swipe horizontally with two fingers, or hold a dragged tile here.").accessibilityLabel("Previous Dock page")
                .dropDestination(for: DockStudioItem.self) { items, _ in
                    acceptStudioPageDrop(items, destination: current - 1, pages: pages)
                }
            HStack(spacing: DockPageLayout.gap) {
                ForEach(pages[current]) { item in
                    tile(item, in: entries)
                }
            }.frame(width: max(1, width - DockPageLayout.chrome), height: model.tileHeight, alignment: .leading).clipped()
            VStack(spacing: 3) {
                Button { page = min(pages.count - 1, current + 1) } label: { Image(systemName: "chevron.right").frame(width: 24, height: 26) }
                    .background(arrowGeometry(1))
                    .foregroundStyle(dwell.direction == 1 ? model.color : .primary)
                    .disabled(current == pages.count - 1).help("Next Dock page. Swipe horizontally with two fingers, or hold a dragged tile here.").accessibilityLabel("Next Dock page")
                    .dropDestination(for: DockStudioItem.self) { items, _ in
                        acceptStudioPageDrop(items, destination: current + 1, pages: pages)
                    }
                Text("\(current + 1)/\(pages.count)").font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
            }.frame(width: 32)
            WindowShelfButton(model: model, dockIconSize: model.iconSize)
                .modifier(keyboardTarget(DockKeyboardNavigation.windows))
            DockTrashButton(accent: model.color)
                .modifier(keyboardTarget(DockKeyboardNavigation.trash))
            Button { model.settingsAction?() } label: { Image(systemName: "slider.horizontal.3").frame(width: 26, height: 46) }
                .help("DockGrove settings").accessibilityLabel("DockGrove settings")
                .modifier(keyboardTarget(DockKeyboardNavigation.settings))
        }
        .contentShape(Rectangle())
        .dropDestination(for: DockStudioItem.self) { items, _ in
            guard items.count == 1 else { return false }
            return placeAndReveal(items[0], before: nil)
        } isTargeted: { studioBarTarget = $0 }
        // This recognizer belongs to the stable Dock, not a tile removed by paging.
        .highPriorityGesture(DragGesture(minimumDistance:8,coordinateSpace:.global)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                if draggedID == nil {
                    draggedID = model.tileFrames.first(where: { $0.value.contains(value.startLocation) })?.key
                }
                guard draggedID != nil else { return }
                dragPoint = value.location
                dropTarget = model.tileFrames.first(where: { $0.key != draggedID && $0.value.contains(value.location) })?.key
            }
            .onEnded { value in
                defer { clearDrag() }
                guard let source = draggedID else { return }
                if let target = model.tileFrames.first(where: { $0.key != source && $0.value.contains(value.location) })?.key {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { moveAndReveal(source, onto: target) }
                } else if let direction = arrowFrames.first(where: { $0.value.insetBy(dx:-5,dy:-8).contains(value.location) })?.key {
                    let destination = turnedDuringDrag ? current : current + direction
                    guard pages.indices.contains(destination), destination != current || turnedDuringDrag else { return }
                    let candidates = pages[destination].map(\.id).filter { $0 != source }
                    guard let target = direction > 0 ? candidates.first : candidates.last else { return }
                    moveAndReveal(source, onto: target)
                }
            })
        .onReceive(draggedID != nil && dragging ? dragClock.eraseToAnyPublisher() : Empty<Date, Never>().eraseToAnyPublisher()) { date in
            guard draggedID != nil, dragging else { return }
            let direction = arrowFrames.first(where: { $0.value.insetBy(dx:-5,dy:-8).contains(dragPoint) })?.key ?? 0
            if let next = dwell.update(direction:direction,page:current,count:pages.count,now:date.timeIntervalSinceReferenceDate) {
                dropTarget = nil
                model.tileFrames.removeAll()
                turnedDuringDrag = true
                page = next
            }
        }
        .onChange(of:dragging) { active in if !active { clearDrag() } }
        .onDisappear { clearDrag() }
        .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 10)
        .frame(width: width, height: model.tileHeight + 24)
        .background {
            DockPlate(theme: model.theme)
            if pages.count > 1 && !dragging {
                DockPageScrollSurface { step in
                    let destination = min(page, pages.count - 1) + step
                    guard pages.indices.contains(destination) else { return false }
                    page = destination
                    return true
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .overlay(alignment:.top) {
            Capsule().fill(model.color.opacity(0.6)).frame(width:28,height:4).padding(7).contentShape(Rectangle())
                .help("Drag to move this Dock. Replacement docks stay at the bottom.")
                .gesture(DragGesture().onChanged { value in
                    guard let screen else { return }
                    let dx = value.translation.width-lastDrag.width, dy = value.translation.height-lastDrag.height
                    model.alignment = min(1,max(0,model.alignment + dx/max(1,screen.frame.width-width-20)))
                    if !model.replacingDock {
                        if model.toolkit.edge != "Floating" { model.elevation = model.toolkit.edge == "Top" ? 1 : 0; model.toolkit.edge = "Floating" }
                        model.elevation = min(1,max(0,model.elevation-dy/max(1,screen.visibleFrame.height-model.dockHeight)))
                    }
                    lastDrag = value.translation
                }.onEnded { _ in lastDrag = .zero })
        }
        .overlay(RoundedRectangle(cornerRadius: 27).stroke(studioBarTarget ? model.color : Color(nsColor: .separatorColor), lineWidth: studioBarTarget ? 2 : 0.7))
        .clipShape(RoundedRectangle(cornerRadius: 27))
        // The whole plate, padding included, offers the bar's menu; tiles keep their own.
        .contentShape(RoundedRectangle(cornerRadius: 27))
        .contextMenu { DockBarMenu(model: model, kit: model.toolkit) }
        .padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 4)
        .overlay(alignment:.top) {
            if let source = entries.first(where: { $0.id == draggedID }) {
                Text("Moving " + source.title).font(.system(size:9,weight:.medium)).padding(.horizontal,8).padding(.vertical,2)
                    .background(.regularMaterial,in:Capsule()).allowsHitTesting(false)
            } else if let id = keyboard.selection, let title = keyboardTitle(id, entries: entries) {
                HStack(spacing: 6) {
                    if let feedback = keyboard.reorderFeedback {
                        Text(feedback)
                    } else {
                        Text(title).fontWeight(.semibold)
                        if model.studioEntries.contains(where: { $0.id == id }) {
                            Text("⌥←/⌥→ reorder").foregroundStyle(.secondary)
                        }
                        Text(id.hasPrefix("dock:") ? "← → select · Return open · Esc leave" : "← → select · Return open · ⌃Return menu · Esc leave")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10)).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 2)
                .background(.regularMaterial, in: Capsule()).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary).preferredColorScheme(model.scheme)
        .onChange(of: entries.map(\.id)) { page = min(page, pages.count - 1) }
        .onAppear { keyboard.layout(pages: keyboardPages, currentPage: current, unlocked: model.canUseFeatures) }
        .onChange(of: keyboardPages) { updated in
            keyboard.layout(pages: updated, currentPage: current, unlocked: model.canUseFeatures)
            showSelectedPage(keyboard.selection, in: updated)
        }
        .onChange(of: current) { keyboard.layout(pages: keyboardPages, currentPage: $0, unlocked: model.canUseFeatures) }
        .onChange(of: keyboard.selection) { selected in
            showSelectedPage(selected, in: keyboardPages)
            accessibleTile = selected
        }
        .onReceive(keyboard.open) { id in
            showSelectedPage(id, in: keyboardPages)
            if id == DockKeyboardNavigation.activation { model.openStudioSection(.purchases) }
            else if id == DockKeyboardNavigation.settings { model.settingsAction?() }
            else if id == DockKeyboardNavigation.windows, model.canUseFeatures { model.showWindowOverview() }
            else if id == DockKeyboardNavigation.trash { DockTrashButton.openTrash() }
            else if id == ToolKind.pet.rawValue, model.toolkit.enabled.contains(id) { model.showCompanionPlayroom() }
            else if case .app(let app) = entries.first(where: { $0.id == id }) { model.activateFromDock(app) }
        }
    }
    private func showSelectedPage(_ id: String?, in pages: [[String]]) {
        if let id, let destination = pages.firstIndex(where: { $0.contains(id) }) { page = destination }
    }
    private func layout(_ entries: [DockEntry], on screen: NSScreen?) -> (width: CGFloat, pages: [[DockEntry]]) {
        let widths = entries.map { $0.width(iconSize: model.iconSize, rich: model.toolkit.richWidgets, shapes: model.toolkit.widgetShapes, tileHeight: model.tileHeight) }
        let width = model.toolbarWidth(screenWidth: screen?.frame.width ?? 1440, widths: widths)
        let pages = DockPageLayout.pages(widths: widths, available: width - DockPageLayout.chrome)
        return (width, pages.map { indices in indices.map { entries[$0] } })
    }
    private func revealAfterDrop(_ id: String) {
        let pages = layout(model.dockEntries, on: screenLookup(model)).pages
        showSelectedPage(id, in: pages.map { $0.map(\.id) })
    }
    private func moveAndReveal(_ source: String, onto target: String) {
        if model.moveEntry(source, onto: target) { revealAfterDrop(source) }
    }
    private func placeAndReveal(_ item: DockStudioItem, before target: String?) -> Bool {
        guard model.placeStudioItem(item, before: target) else { return false }
        revealAfterDrop(item.id)
        return true
    }
    private func keyboardTitle(_ id: String, entries: [DockEntry]) -> String? {
        switch id {
        case DockKeyboardNavigation.windows: return "Your windows"
        case DockKeyboardNavigation.trash: return "Trash"
        case DockKeyboardNavigation.settings: return "Settings"
        case DockKeyboardNavigation.activation: return "Activate DockGrove"
        default: return entries.first(where: { $0.id == id })?.title
        }
    }
    private func keyboardTarget(_ id: String) -> DockKeyboardTarget {
        DockKeyboardTarget(id: id, selected: keyboard.selection == id, accessibleTile: $accessibleTile)
    }
    @ViewBuilder private func tile(_ item: DockEntry, in entries: [DockEntry]) -> some View {
        let width = item.width(iconSize: model.iconSize, rich: model.toolkit.richWidgets, shapes: model.toolkit.widgetShapes, tileHeight: model.tileHeight)
        let content = UnifiedDockTile(item: item, model: model,
            targeted: dropTarget == item.id || studioDropTarget == item.id, dragged: draggedID == item.id) { entry(item) }
            .frame(width: width, height: model.tileHeight)
            .modifier(keyboardTarget(item.id))
        let highlight: (Bool) -> Void = { active in
            if active { studioDropTarget = item.id }
            else if studioDropTarget == item.id { studioDropTarget = nil }
        }
        let place: (DockStudioItem, CGPoint) -> Bool = { studioItem, point in
            let fromTile = entries.drop(while: { $0.id != item.id })
            let candidates = point.x < width / 2 ? fromTile : fromTile.dropFirst()
            let target = item.id == "add" ? nil : firstSavedTile(in: candidates)
            return placeAndReveal(studioItem, before: target)
        }
        if item.id == "add" || item.id == DockEntry.applicationsID {
            // Both sources share one destination so Finder and Library drops can reach it.
            content.onDrop(of: [.dockStudioItem, .fileURL],
                           isTargeted: Binding(get: { studioDropTarget == item.id }, set: highlight)) { providers, point in
                DockPinDrop.receive(providers) { studioItem in
                    _ = place(studioItem, point)
                } files: { files in
                    if let pin = model.pinDroppedApplications(files) { revealAfterDrop("app:" + pin.id) }
                }
            }
        } else {
            content.dropDestination(for: DockStudioItem.self) { items, point in
                items.count == 1 && place(items[0], point)
            } isTargeted: { highlight($0) }
        }
    }
    private func acceptStudioPageDrop(_ items: [DockStudioItem], destination: Int, pages: [[DockEntry]]) -> Bool {
        guard items.count == 1, pages.indices.contains(destination) else { return false }
        let target = firstSavedTile(in: pages[destination...].joined())
        return placeAndReveal(items[0], before: target)
    }
    // The fixed Applications stack and temporary running apps have no saved position.
    // Use the first editable tile at or beyond the drop so it stays near the pointer.
    private func firstSavedTile(in candidates: some Sequence<DockEntry>) -> String? {
        let savedIDs = Set(model.studioEntries.map(\.id))
        return candidates.first { savedIDs.contains($0.id) }?.id
    }
    private func clearDrag() { draggedID = nil; dropTarget = nil; turnedDuringDrag = false; dwell.reset() }
    private func arrowGeometry(_ direction: Int) -> some View {
        GeometryReader { geometry in
            Color.clear.onAppear { arrowFrames[direction] = geometry.frame(in:.global) }
                .onChange(of:geometry.frame(in:.global)) { arrowFrames[direction] = $0 }
        }
    }
    @ViewBuilder private func entry(_ item: DockEntry) -> some View {
        switch item {
        case .app(let app): AppTile(app: app, model: model)
        case .applications: ApplicationsStackTile(model: model)
        case .add:
            Menu("Add to Dock", systemImage: "plus") {
                DockAddCommands(model: model)
            }
            .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 28, height: model.iconSize)
            .help("Add an app or widget, or drop apps here from Finder")
            .contextMenu { DockAddCommands(model: model) }
        case .usage: UsageTile(model: model)
        case .tool(let kind):
            if kind == .spacer { Color.clear.contentShape(Rectangle()).contextMenu { DockWidgetLayoutCommands(kind: kind, model: model) } }
            else if kind == .separator { Divider().frame(height: 40).contentShape(Rectangle()).contextMenu { DockWidgetLayoutCommands(kind: kind, model: model) } }
            else { ToolTile(kind: kind, model: model, kit: model.toolkit) }
        case .clock:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.date, format: .dateTime.hour().minute()).font(.system(size: 20, weight: .medium, design: .rounded)).monospacedDigit()
                    Text(context.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day()).font(.system(size: 10)).foregroundStyle(.secondary)
                }.padding(.horizontal, 14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).modifier(WidgetSurface()).lineLimit(1).minimumScaleFactor(0.75)
            }
            .contextMenu {
                Button("Date & Time Settings…") { DockSystemEffect.handler(.open(DockClockMenu.settingsURL)) }
                Divider()
                Button("Remove from Dock") { model.removeStudioItem(DockStudioItem(kind: .clock)) }
            }
        }
    }
}

struct DockTrashButton: View {
    let accent: Color
    var recycle: Recycler = Self.recycleInWorkspace
    @State private var targeted = false
    @State private var failure = ""
    @State private var showsFailure = false

    var body: some View {
        Button(action: Self.openTrash) {
            Image(systemName: targeted ? "trash.fill" : "trash")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(targeted ? accent : .primary)
                .frame(width: 34, height: 46)
                .background(targeted ? accent.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Trash")
        .help("Open macOS Trash. Drop files or folders here to move them to Trash.")
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: receive)
        .alert("Couldn’t move items to Trash", isPresented: $showsFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure)
        }
    }

    static func openTrash() {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        DockSystemEffect.handler(.open(directory))
    }

    private func receive(_ providers: [NSItemProvider]) -> Bool {
        Self.receiveFiles(providers, recycle: recycle) { message in
            failure = message
            showsFailure = true
        }
    }

    typealias Recycler = ([URL], @escaping ([URL: URL], Error?) -> Void) -> Void
    static func recycleInWorkspace(_ urls: [URL], completion: @escaping ([URL: URL], Error?) -> Void) {
        NSWorkspace.shared.recycle(urls, completionHandler: completion)
    }

    static func receiveFiles(_ providers: [NSItemProvider],
                             recycle: @escaping Recycler, report: @escaping (String) -> Void) -> Bool {
        guard !providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.dockStudioItem.identifier) }) else { return false }
        return FileDropIntake.receive(providers) { urls in
            guard !urls.isEmpty else { report("Those items are no longer available."); return }
            recycle(urls) { moved, error in
                let remaining = urls.count - moved.count
                let detail = error?.localizedDescription
                Task { @MainActor in
                    if remaining > 0 {
                        report(detail ?? "\(remaining) of \(urls.count) items remain in their original locations.")
                    }
                }
            }
        }
    }
}

private struct DockKeyboardTarget: ViewModifier {
    let id: String
    let selected: Bool
    let accessibleTile: AccessibilityFocusState<String?>.Binding

    func body(content: Content) -> some View {
        content.accessibilityFocused(accessibleTile, equals: id)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

enum DockClockMenu {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!
}

struct DockAddCommands: View {
    let model: DockModel
    var body: some View {
        Button("Add App…", action: model.addApps)
        Button("Browse Widgets…") { model.openStudioSection(.library) }
    }
}

/// Shared by regular widgets, spaces and separators so all three edit the visible layout.
struct DockWidgetLayoutCommands: View {
    let kind: ToolKind
    @ObservedObject var model: DockModel
    var body: some View {
        Button("Remove from Dock") { model.removeStudioItem(DockStudioItem(kind: .widget, value: kind.rawValue)) }
        Divider()
        Button("Move earlier") { model.moveStudioEntry(kind.rawValue, by: -1) }
            .disabled(!model.canMoveStudioEntry(kind.rawValue, by: -1))
        Button("Move later") { model.moveStudioEntry(kind.rawValue, by: 1) }
            .disabled(!model.canMoveStudioEntry(kind.rawValue, by: 1))
    }
}

/// The bar's own menu, like secondary-clicking the macOS Dock's separator.
struct DockBarMenu: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    var body: some View {
        DockAddCommands(model: model)
        Button("Dock Appearance…") { model.openStudioSection(.appearance) }
        Divider()
        Button(model.hidingMenuTitle) { model.toggleHiding() }
            .keyboardShortcut(model.isAdditionalDock ? nil : KeyboardShortcut("d", modifiers: [.option, .command]))
        Menu("Position on Screen") {
            ForEach(["Bottom", "Top", "Floating"], id: \.self) { edge in
                Toggle(edge, isOn: Binding(get: { model.effectiveEdge == edge }, set: { _ in kit.edge = edge }))
            }
        }.disabled(model.replacingDock)
        Divider()
        if !model.isAdditionalDock {
            Button("Restore Apple Dock…") { model.restoreAppleDockAction?() }.disabled(!model.canRestoreAppleDock)
        }
        Button("Dock Settings…") { model.settingsAction?() }
    }
}

/// Leads the Dock's controls until DockGrove is activated; empty once it is.
struct DockActivateButton: View {
    @ObservedObject var model: DockModel
    let locked: Bool
    var body: some View {
        if locked { Button("Activate DockGrove") { model.openStudioSection(.purchases) } }
    }
}

struct AppTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: DockApp
    @ObservedObject var model: DockModel
    @ObservedObject private var launchActivity: DockAppLaunchActivity
    @State private var dropTarget = false
    @StateObject private var interaction = TileInteraction()
    init(app: DockApp, model: DockModel) {
        self.app = app
        self.model = model
        self.launchActivity = model.launchActivity
    }
    var body: some View {
        let opening = launchActivity[model.bundleLocation(app.url)] != nil
        let available = app.isAvailable
        let running = model.runningApplication(app) != nil
        let hoverScale: CGFloat = reduceMotion ? 1 : 1.13
        let hoverOffset: CGFloat = reduceMotion ? 0 : -4
        VStack(spacing: 4) {
            Button { model.activateFromDock(app) } label: {
                Group {
                    if available {
                        Image(nsImage: app.icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "questionmark.app").resizable().scaledToFit().foregroundStyle(.secondary)
                    }
                }
                .frame(width: model.iconSize, height: model.iconSize)
                .scaleEffect(interaction.hovered ? hoverScale : 1)
                .offset(y: interaction.hovered ? hoverOffset : 0)
            }.buttonStyle(.plain)
                .accessibilityLabel(available ? app.name : "\(app.name), unavailable")
                .accessibilityValue(opening ? "Opening" : running ? "Running" : available ? "Ready to open" : "")
                .help(opening ? "Opening \(app.name)…" : available ? app.name : "\(app.name) is unavailable. Right-click to replace it or remove it from the Dock.")
            HStack(spacing: 2) {
                if opening {
                    ForEach(0..<3) { _ in Circle().fill(model.color).frame(width: 3, height: 3) }
                } else {
                    Circle().fill(running ? model.color : .clear).frame(width: 4, height: 4)
                }
            }.frame(height: 4).accessibilityHidden(true)
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget) { providers in
            model.acceptFiles(providers, for: app)
        }
        .onHover { hovering in
            interaction.hovered = hovering
            model.refreshAppTileDetails(app, whileHovering: hovering)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.23, dampingFraction: 0.65), value: interaction.hovered)
        .contextMenu { AppTileMenu(app: app, model: model, windows: model.toolkit.windows, utilities: model.toolkit.utilities) }
    }
}

extension DockModel {
    func refreshAppTileDetails(_ app: DockApp, whileHovering hovering: Bool) {
        guard hovering else { return }
        // Keep the window names and login item state ready for the tile's menu.
        if let running = runningApplication(app), toolkit.windows.trusted {
            toolkit.windows.refreshIfNeeded(for: running)
        }
        refreshLoginItems()
    }
}

/// Mirrors the macOS Dock's app menu; DockGrove's own extras follow the last divider.
/// Not mirrored: Options ▸ Assign To (desktop binding needs private Spaces API), recent documents
/// (the Dock reads them from private shared-file-list stores) and an app's own Dock menu items (private).
struct AppTileMenu: View {
    let app: DockApp
    @ObservedObject var model: DockModel
    @ObservedObject var windows: WindowManager
    @ObservedObject var utilities: Utilities
    var supportsLiveQuitAlternate = true
    var body: some View {
        let running = model.runningApplication(app), pinned = model.apps.contains(app)
        if running != nil {
            let location = model.bundleLocation(app.url)
            let open = windows.windows.filter { $0.owner.bundleURL.map(model.bundleLocation) == location }
            ForEach(open) { window in
                Button(window.menuTitle + (window.isMinimized ? " — Minimized" : "")) {
                    windows.perform(.focus, on: window.id)
                }
            }
            if !open.isEmpty { Divider() }
        }
        Menu("Options") {
            if running != nil || !pinned { Toggle("Keep in Dock", isOn: Binding(get: { pinned }, set: { $0 ? model.pin(app) : model.remove(app) })) }
            else { Button("Remove from Dock") { model.remove(app) } }
            Toggle("Open at Login", isOn: Binding(get: { model.opensAtLogin(app) }, set: { model.setOpensAtLogin(app, $0) }))
            Button("Show in Finder") { DockSystemEffect.handler(.reveal([app.url])) }
        }
        Divider()
        applicationActions(for: running)
        Divider()
        // Only a pinned tile can be swapped; a running-only tile has no slot to replace.
        if pinned { Button("Replace app…") { model.showAppPicker(replacing: app) } }
        Button("Undo layout change") { model.undoStudioLayout() }.disabled(model.studioHistory.isEmpty)
        if model.layoutUndoManager.canRedo {
            Button("Redo layout change") { model.redoStudioLayout() }
        }
        Button("Move left") { model.move(app, by: -1) }.disabled(!model.canMoveStudioEntry("app:" + app.id, by: -1))
        Button("Move right") { model.move(app, by: 1) }.disabled(!model.canMoveStudioEntry("app:" + app.id, by: 1))
    }

    @ViewBuilder
    private func applicationActions(for running: NSRunningApplication?) -> some View {
        if let running {
            Button("Show All Windows") { model.showAppWindows(app) }
            Button(running.isHidden ? "Show" : "Hide") { DockSystemEffect.handler(.setHidden(running, !running.isHidden)) }
            Divider()
            if #available(macOS 15, *), supportsLiveQuitAlternate {
                quitButton(for: running, force: false)
                    .modifierKeyAlternate(.option) { quitButton(for: running, force: true) }
            } else {
                // Older systems keep the command chosen when the menu was built.
                quitButton(for: running, force: DockSystemEffect.modifiers().contains(.option))
            }
        } else {
            Button("Open") { model.open(app) }
        }
    }

    private func quitButton(for running: NSRunningApplication, force: Bool) -> some View {
        Button(force ? "Force Quit" : "Quit") {
            DockSystemEffect.handler(force ? .forceTerminate(running) : .terminate(running))
        }
    }
}

struct UsageTile: View {
    @ObservedObject var model: DockModel
    @State private var dropTarget = false
    @StateObject private var interaction = TileInteraction()
    var body: some View {
        Button { interaction.expanded.toggle() } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").foregroundStyle(model.color)
                    Text(model.activeBucket?.title ?? "Codex usage").fontWeight(.semibold)
                    Spacer()
                    if model.fetching { ProgressView().controlSize(.mini) }
                    else if model.usageError != nil { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange) }
                    else { Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary) }
                }.font(.system(size: 10))
                if let bucket = model.activeBucket {
                    if let primary = bucket.primary { MiniMeter(window: primary, color: model.color) }
                    else if let secondary = bucket.secondary { MiniMeter(window: secondary, color: model.color) }
                } else {
                    HStack {
                        Text(model.usageError != nil ? "Connection unavailable" : "Connect your usage").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.system(size: 10))
                    }.foregroundStyle(.secondary)
                }
            }.padding(.horizontal, model.toolkit.richWidgets ? 12 : 0).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center).modifier(WidgetSurface())
        }.buttonStyle(.plain)
        .contextMenu {
            Button("Refresh Usage") { model.refreshUsage() }.disabled(model.fetching)
            Button("Account Settings…") { model.openCodexConnection() }
            Divider()
            Button("Remove from Dock") { model.removeStudioItem(DockStudioItem(kind: .usage)) }
        }
        .onReceive(model.keyboard.open) { if $0 == "usage" { interaction.expanded = true } }
        .popover(isPresented: $interaction.expanded, arrowEdge: model.effectiveEdge == "Top" ? .bottom : .top) { UsageDetails(model: model).padding(22).frame(width: 335).preferredColorScheme(model.scheme) }
    }
}

struct MiniMeter: View {
    let window: LimitWindow
    let color: Color
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("\(Int(window.remaining))% left").font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                Spacer()
                Text(window.title).font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(window.remaining < 15 ? .orange : color).frame(width: geometry.size.width * window.remaining / 100)
                }
            }.frame(height: 4)
        }
    }
}

struct UsageDetails: View {
    @ObservedObject var model: DockModel
    var showAccountSettings = true
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(model.color)
                Text("Your plan usage").font(.headline)
                Spacer()
                if model.fetching { ProgressView().controlSize(.small) }
            }
            if let usage = model.usage, usage.buckets.count > 1 {
                Picker("Allowance", selection: $model.selectedBucket) {
                    ForEach(usage.buckets, id: \.0) { id, bucket in Text(bucket.title).tag(id) }
                }
            }
            if let bucket = model.activeBucket {
                if let primary = bucket.primary { detail(primary) }
                if let secondary = bucket.secondary { detail(secondary) }
            }
            if let error = model.usageError {
                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let refreshed = model.refreshed {
                Text("Updated \(refreshed.formatted(date: .omitted, time: .shortened))\(model.usageError != nil ? " · Previous reading" : "")").font(.caption).foregroundStyle(.secondary)
            }
            Text("Uses the limits reported by your signed-in Codex service. Regular ChatGPT message counts may not be included.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button { model.refreshUsage() } label: { FontAwesomeLabel("Refresh", icon: .refresh) }.disabled(model.fetching).buttonStyle(.bordered)
                Spacer()
                if showAccountSettings { Button { model.openCodexConnection() } label: { FontAwesomeLabel("Account settings", icon: .settings) }.buttonStyle(.bordered) }
            }
        }
    }
    private func detail(_ window: LimitWindow) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            MiniMeter(window: window, color: model.color)
            Text(window.resetDescription).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct UnifiedDockTile<Content:View>: View {
    let item:DockEntry
    @ObservedObject var model:DockModel
    var targeted: Bool
    var dragged: Bool
    @ViewBuilder var content:()->Content
    var body:some View {
        content().contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius:14).stroke(targeted ? model.color : .clear,lineWidth:2))
            .background(GeometryReader { geometry in
                Color.clear.onAppear {
                    model.tileFrames[item.id] = geometry.frame(in: .global)
                    model.keyboard.tileAppeared(item.id)
                }
                    .onChange(of:geometry.frame(in:.global)) { model.tileFrames[item.id]=$0 }
            })
            .opacity(dragged ? 0.45 : 1)
            .onDisappear { model.tileFrames.removeValue(forKey:item.id) }

    }
}
