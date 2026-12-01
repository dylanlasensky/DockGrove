import SwiftUI
import AppKit
import Combine

@MainActor extension NSPanel {
    func showAppChoices(duration: TimeInterval, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                        present: (NSPanel) -> Void) {
        alphaValue = reduceMotion ? 1 : 0
        present(self)
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                animator().alphaValue = 1
            }
        }
    }

    func dismissAppChoices(duration: TimeInterval, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        let finish = { @MainActor in
            self.orderOut(nil)
            self.contentView = nil
        }
        if reduceMotion || !isVisible || !occlusionState.contains(.visible) {
            finish()
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                animator().alphaValue = 0
            }) { MainActor.assumeIsolated { finish() } }
        }
    }
}

/// The Dock's "View Content As" choices for a stack. Fan rises from a bottom Dock only, as on macOS
/// where docks on other edges lose Fan; Automatic picks Fan for small stacks and Grid otherwise.
enum StackViewStyle: String, CaseIterable, Identifiable {
    case fan, grid, list, automatic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fan: return "Fan"
        case .grid: return "Grid"
        case .list: return "List"
        case .automatic: return "Automatic"
        }
    }
    /// The concrete style to draw: never `.automatic`, and never `.fan` when the stack opens downward.
    func resolved(itemCount: Int, opensUpward: Bool) -> StackViewStyle {
        switch self {
        case .automatic: return opensUpward && itemCount <= StackPopoverLayout.fanLimit ? .fan : .grid
        case .fan: return opensUpward ? .fan : .list
        case .grid, .list: return self
        }
    }
}

extension DockModel {
    static let applicationsStackStyleKey = "applicationsStackView"
    var applicationsStackStyle: StackViewStyle {
        get { defaults.string(forKey: Self.applicationsStackStyleKey).flatMap(StackViewStyle.init(rawValue:)) ?? .automatic }
        set { objectWillChange.send(); defaults.set(newValue.rawValue, forKey: Self.applicationsStackStyleKey) }
    }
    /// The edge the Dock actually sits on; replacing the system Dock always lays out at the bottom.
    var effectiveEdge: String { replacingDock ? "Bottom" : toolkit.edge }
}

/// Where a stack popover sits: its panel frame in screen coordinates (arrow included), whether it
/// rises above the tile, and the arrow tip's x offset from the panel's left edge.
struct StackPopoverPlacement: Equatable {
    var frame: CGRect
    var opensUpward: Bool
    var arrowX: CGFloat
}

/// Pure sizing and anchoring math for the stack popover, kept free of windows so it is testable.
enum StackPopoverLayout {
    static let arrowHeight: CGFloat = 11, arrowWidth: CGFloat = 24, gap: CGFloat = 2, margin: CGFloat = 8, cornerRadius: CGFloat = 18
    static let fanLimit = 12
    static let gridCell = CGSize(width: 96, height: 100), gridMaxColumns = 7, gridMaxRows = 5, gridPadding: CGFloat = 16
    static let listWidth: CGFloat = 260, listRow: CGFloat = 24, listMaxRows = 18
    static let fanWidth: CGFloat = 340, fanRow: CGFloat = 56
    static let footer: CGFloat = 44

    static func gridColumns(count: Int, fitting width: CGFloat = .infinity) -> Int {
        let ideal = min(gridMaxColumns, max(3, Int(Double(max(count, 1)).squareRoot().rounded(.up))))
        let available = (width - 2 * gridPadding) / gridCell.width
        return Int(max(1, min(CGFloat(ideal), available)))
    }

    static func visibleFanCount(in panelHeight: CGFloat) -> Int {
        // Leave one full row for Open in Finder above the applications.
        let rows = floor((panelHeight - arrowHeight - fanRow) / fanRow)
        return Int(max(0, min(CGFloat(fanLimit), rows)))
    }

    /// The popover's content size (without the arrow) for a resolved style and item count.
    static func contentSize(style: StackViewStyle, count: Int, fitting width: CGFloat = .infinity) -> CGSize {
        switch style {
        case .list:
            return CGSize(width: listWidth, height: CGFloat(min(max(count, 1), listMaxRows)) * listRow + 12 + footer)
        case .fan:
            return CGSize(width: fanWidth, height: CGFloat(min(count, fanLimit) + 1) * fanRow + 8)
        case .grid, .automatic:
            let columns = gridColumns(count: count, fitting: width)
            let rows = min(gridMaxRows, max(1, (count + columns - 1) / columns))
            return CGSize(width: CGFloat(columns) * gridCell.width + gridPadding * 2, height: CGFloat(rows) * gridCell.height + gridPadding * 2 + footer)
        }
    }

    /// Anchors `content` to the tile at `anchor`: above it on a bottom Dock, below it on a top Dock,
    /// and on a floating Dock above unless there is more room below. The frame is clamped to
    /// `visible` (shrinking height so the grid scrolls) and the arrow keeps pointing at the tile.
    static func place(content: CGSize, anchor: CGRect, visible: CGRect, edge: String) -> StackPopoverPlacement {
        let wanted = content.height + arrowHeight
        let roomAbove = visible.maxY - margin - (anchor.maxY + gap)
        let roomBelow = anchor.minY - gap - (visible.minY + margin)
        let up: Bool
        switch edge {
        case "Top": up = false
        case "Floating": up = roomAbove >= wanted || roomAbove >= roomBelow
        default: up = true
        }
        let height = max(arrowHeight + cornerRadius * 2, min(wanted, up ? roomAbove : roomBelow))
        let width = min(content.width, visible.width - margin * 2)
        let x = min(max(anchor.midX - width / 2, visible.minX + margin), visible.maxX - margin - width)
        let y = up ? anchor.maxY + gap : anchor.minY - gap - height
        let inset = min(width / 2, cornerRadius + arrowWidth / 2)
        let arrowX = min(max(anchor.midX - x, inset), width - inset)
        return StackPopoverPlacement(frame: CGRect(x: x, y: y, width: width, height: height), opensUpward: up, arrowX: arrowX)
    }
}

/// Rounded panel with a callout arrow on the edge facing the Dock tile.
struct StackCalloutShape: Shape {
    var arrowOnBottom: Bool
    var arrowX: CGFloat
    func path(in rect: CGRect) -> Path {
        let h = StackPopoverLayout.arrowHeight, w = StackPopoverLayout.arrowWidth
        let body = arrowOnBottom ? CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - h)
                                 : CGRect(x: rect.minX, y: rect.minY + h, width: rect.width, height: rect.height - h)
        var path = Path(roundedRect: body, cornerRadius: StackPopoverLayout.cornerRadius, style: .continuous)
        let x = rect.minX + arrowX
        var arrow = Path()
        if arrowOnBottom {
            arrow.move(to: CGPoint(x: x - w / 2, y: body.maxY - 1))
            arrow.addQuadCurve(to: CGPoint(x: x, y: rect.maxY), control: CGPoint(x: x - w / 6, y: body.maxY))
            arrow.addQuadCurve(to: CGPoint(x: x + w / 2, y: body.maxY - 1), control: CGPoint(x: x + w / 6, y: body.maxY))
        } else {
            arrow.move(to: CGPoint(x: x - w / 2, y: body.minY + 1))
            arrow.addQuadCurve(to: CGPoint(x: x, y: rect.minY), control: CGPoint(x: x - w / 6, y: body.minY))
            arrow.addQuadCurve(to: CGPoint(x: x + w / 2, y: body.minY + 1), control: CGPoint(x: x + w / 6, y: body.minY))
        }
        arrow.closeSubpath()
        path.addPath(arrow)
        return path
    }
}

/// Keyboard selection inside the open stack: arrows move, Return opens, typing jumps by name.
@MainActor final class StackNavigator: ObservableObject {
    @Published var selection: Int?
    var names: [String] = []
    /// Items per row; 1 for List, -1 for Fan (whose first item sits nearest the Dock, so Up moves forward).
    var columns = 1
    var activate: (Int) -> Void = { _ in }
    private var typePrefix = ""
    private var lastTypedAt: TimeInterval = 0

    func reset(names: [String], columns: Int) {
        self.names = names
        self.columns = columns
        selection = nil
        typePrefix = ""
    }

    func move(_ delta: Int) {
        typePrefix = ""
        guard !names.isEmpty else { return }
        guard let current = selection else { selection = delta < 0 ? names.count - 1 : 0; return }
        selection = min(max(0, current + delta), names.count - 1)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.keyCode {
        case 123: move(-1); return true
        case 124: move(1); return true
        case 125: move(columns); return true
        case 126: move(-columns); return true
        case 36, 76:
            if let selection { activate(selection) }
            return true
        default:
            guard let text = event.characters, text.count == 1,
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
            // Rapid keystrokes narrow the name. After a pause, start a fresh selection.
            let elapsed = event.timestamp - lastTypedAt
            let prefix = (0..<1).contains(elapsed) ? typePrefix + text : text
            guard let index = names.firstIndex(where: {
                $0.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }) else { return false }
            typePrefix = prefix
            lastTypedAt = event.timestamp
            selection = index
            return true
        }
    }
}

/// Clicking the Applications stack: a Dock-anchored popover in Fan, Grid or List style, like a
/// macOS Dock stack, rather than a full-screen launcher.
@MainActor final class AppsStackPopover {
    static let shared = AppsStackPopover()
    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { AppsStackPopover.shared.close(restorePrevious: true) }
        override func keyDown(with event: NSEvent) { if !AppsStackPopover.shared.navigator.handleKey(event) { super.keyDown(with: event) } }
    }
    private(set) var panel: NSPanel?
    private(set) var placement: StackPopoverPlacement?
    private(set) var style: StackViewStyle = .grid
    private(set) var apps: [DockApp] = []
    private(set) var anchor: CGRect = .zero
    /// Brings the popover on screen through the system-effect seam, so tests never show it.
    var present: (NSPanel) -> Void = { DockSystemEffect.handler(.present($0)) }
    /// A click on the tile first dismisses the popover (click-outside or losing key); the tile's own
    /// action that follows within this window must not reopen it.
    var dismissalGrace: TimeInterval = 0.35
    let navigator = StackNavigator()
    private weak var model: DockModel?
    private var previousApplication: NSRunningApplication?
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    private var catalogObserver: AnyCancellable?
    private var dismissedAt: Date?

    /// The stack's contents: every catalogued application, in the stack's "Sort by" order.
    static func contents(of index: AppSearchIndex, sort: StackSortOrder = .name) -> [(app: DockApp, name: String)] {
        let apps: [DockApp] = index.apps
        let byName: [(app: DockApp, name: String)] = zip(apps, index.records).map { ($0, $1.name.isEmpty ? $0.name : $1.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard sort != .name else { return byName }
        let urls: [URL] = byName.map { $0.app.url }
        var byURL: [URL: (app: DockApp, name: String)] = [:]
        for item in byName where byURL[item.app.url] == nil { byURL[item.app.url] = item }
        return sort.sorted(urls).compactMap { byURL[$0] }
    }

    func toggle(model: DockModel, anchor: CGRect?) {
        if panel != nil { close(restorePrevious: true); return }
        if let dismissedAt, Date().timeIntervalSince(dismissedAt) < dismissalGrace { self.dismissedAt = nil; return }
        let anchor = anchor ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) } ?? NSScreen.main ?? NSScreen.screens.first
        show(model: model, anchor: anchor, visible: screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900))
    }

    func show(model: DockModel, anchor: CGRect, visible: CGRect) {
        let previous = panel == nil ? NSWorkspace.shared.frontmostApplication : previousApplication
        close()
        dismissedAt = nil
        previousApplication = previous
        self.model = model
        self.anchor = anchor
        model.toolkit.scanApplications()
        navigator.reset(names: [], columns: 1)
        navigator.activate = { [weak self] index in
            guard let self, self.apps.indices.contains(index) else { return }
            self.launch(self.apps[index])
        }

        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.isReleasedWhenClosed = false
        self.panel = panel
        // @Published sends the new index before the toolkit stores it. Use the emitted
        // snapshot so a first scan can populate the already-open stack immediately.
        catalogObserver = model.toolkit.$appIndex.sink { [weak self] index in
            self?.updateContents(index, model: model, panel: panel, visible: visible)
        }
        panel.showAppChoices(duration: 0.14, present: present)
        // Only a presented stack can lose focus or be dismissed by clicking elsewhere.
        guard panel.isVisible else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.panel { self.dismiss() }
            return event
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in
            MainActor.assumeIsolated { AppsStackPopover.shared.dismiss() }
        } as Any)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated { AppsStackPopover.shared.dismiss() }
        }
    }

    private func updateContents(_ index: AppSearchIndex, model: DockModel, panel: NSPanel, visible: CGRect) {
        let items = Self.contents(of: index, sort: model.stackSort)
        let newApps = items.map(\.app)
        let edge = model.effectiveEdge
        let availableWidth = visible.width - 2 * StackPopoverLayout.margin
        let probe = StackPopoverLayout.place(content: StackPopoverLayout.contentSize(style: .grid, count: items.count, fitting: availableWidth), anchor: anchor, visible: visible, edge: edge)
        let newStyle = items.isEmpty ? .list : model.applicationsStackStyle.resolved(itemCount: items.count, opensUpward: probe.opensUpward)
        let layout = StackPopoverLayout.place(content: StackPopoverLayout.contentSize(style: newStyle, count: items.count, fitting: availableWidth), anchor: anchor, visible: visible, edge: edge)
        let visibleCount = newStyle == .fan ? StackPopoverLayout.visibleFanCount(in: layout.frame.height) : items.count
        let displayed = items.prefix(visibleCount)
        let names = displayed.map(\.name)
        let host = panel.contentView as? NSHostingView<AppsStackView>
        // A launch-frequency or alias update alone does not change the visible stack.
        guard host == nil || newApps != apps || names != navigator.names || newStyle != style || layout != placement else { return }

        let selected = navigator.selection.flatMap { apps.indices.contains($0) ? apps[$0] : nil }
        let columns: Int
        switch newStyle {
        case .grid, .automatic: columns = StackPopoverLayout.gridColumns(count: items.count, fitting: layout.frame.width)
        case .list: columns = 1
        case .fan: columns = -1
        }
        apps = newApps
        style = newStyle
        placement = layout
        if let selected, let newSelection = displayed.firstIndex(where: { $0.app == selected }) {
            navigator.names = names
            navigator.columns = columns
            navigator.selection = newSelection
        } else {
            navigator.reset(names: names, columns: columns)
        }

        let content = AppsStackView(model: model, kit: model.toolkit, navigator: navigator, style: newStyle, placement: layout, items: items,
                                    launch: { [weak self] in self?.launch($0) }, openInFinder: { [weak self] in self?.openInFinder() })
        if let host { host.rootView = content }
        else { panel.contentView = NSHostingView(rootView: content) }
        panel.hasShadow = newStyle != .fan
        panel.setFrame(layout.frame, display: true)
    }

    /// Closes because the user clicked elsewhere or the popover lost focus.
    func dismiss() {
        guard panel != nil else { return }
        close()
        dismissedAt = Date()
    }

    func close(ownedBy owner: DockModel) {
        if model === owner { close(immediately: true) }
    }

    func close(restorePrevious: Bool = false, immediately: Bool = false) {
        guard let panel else { return }
        self.panel = nil
        model = nil
        catalogObserver = nil
        if restorePrevious, let previousApplication, previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApplication.activate() }
        previousApplication = nil
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel.dismissAppChoices(duration: 0.1, reduceMotion: immediately || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func launch(_ app: DockApp) {
        let model = model
        close()
        model?.open(app)
    }

    func openInFinder() {
        close()
        DockSystemEffect.handler(.open(URL(fileURLWithPath: "/Applications")))
    }
}

/// Records the tile's backing view so a click can find its on-screen rectangle.
final class StackAnchor: ObservableObject {
    weak var view: NSView?
    var screenRect: CGRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

struct StackAnchorView: NSViewRepresentable {
    let anchor: StackAnchor
    func makeNSView(context: Context) -> NSView { let view = NSView(); anchor.view = view; return view }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

struct AppsStackView: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    @ObservedObject var navigator: StackNavigator
    let style: StackViewStyle
    let placement: StackPopoverPlacement
    let items: [(app: DockApp, name: String)]
    var launch: (DockApp) -> Void
    var openInFinder: () -> Void

    private var arrowOnBottom: Bool { placement.opensUpward }
    private var shape: StackCalloutShape { StackCalloutShape(arrowOnBottom: arrowOnBottom, arrowX: placement.arrowX) }

    var body: some View {
        Group {
            if style == .fan { fan }
            else {
                VStack(spacing: 0) {
                    if items.isEmpty { empty } else if style == .list { list } else { grid }
                    footer
                }
                .padding(arrowOnBottom ? .bottom : .top, StackPopoverLayout.arrowHeight)
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.14), lineWidth: 0.5))
                .clipShape(shape)
            }
        }
        .frame(width: placement.frame.width, height: placement.frame.height)
        .onExitCommand { AppsStackPopover.shared.close(restorePrevious: true) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Applications stack")
        .preferredColorScheme(model.scheme)
    }

    @ViewBuilder private var empty: some View {
        if items.isEmpty {
            Group {
                if kit.scanningApps { ProgressView("Finding installed applications…") }
                else { Text("No applications found").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var grid: some View {
        let columns = Array(repeating: GridItem(.fixed(StackPopoverLayout.gridCell.width), spacing: 0),
                            count: StackPopoverLayout.gridColumns(count: items.count, fitting: placement.frame.width))
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVGrid(columns: columns, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.app.id) { index, item in
                        StackItemButton(app: item.app, name: item.name, selected: navigator.selection == index, style: .grid) { launch(item.app) }
                            .frame(width: StackPopoverLayout.gridCell.width, height: StackPopoverLayout.gridCell.height)
                            .id(index)
                    }
                }
                .padding(StackPopoverLayout.gridPadding)
            }
            .onChange(of: navigator.selection) { _, index in if let index { proxy.scrollTo(index) } }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.app.id) { index, item in
                        StackItemButton(app: item.app, name: item.name, selected: navigator.selection == index, style: .list) { launch(item.app) }
                            .frame(height: StackPopoverLayout.listRow)
                            .id(index)
                    }
                }
                .padding(.horizontal, 6).padding(.top, 6)
            }
            .onChange(of: navigator.selection) { _, index in if let index { proxy.scrollTo(index) } }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            Button(action: openInFinder) {
                Label("Open in Finder", systemImage: "arrow.forward.circle").font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Open in Finder").help("Open Applications in Finder")
        }
        .frame(height: StackPopoverLayout.footer)
    }

    /// Items rise from the tile along a gentle arc, nearest first, with "Open in Finder" on top.
    private var fan: some View {
        let shown = Array(items.prefix(StackPopoverLayout.visibleFanCount(in: placement.frame.height)).enumerated())
        return ZStack(alignment: .topLeading) {
            ForEach(shown, id: \.element.app.id) { index, item in
                fanEntry(at: index) {
                    StackItemButton(app: item.app, name: item.name, selected: navigator.selection == index, style: .fan,
                                    fanLabelOnRight: fanLabelOnRight) { launch(item.app) }
                }
            }
            fanEntry(at: shown.count, tilted: false) {
                Button(action: openInFinder) {
                    StackFanLabel(name: "Open in Finder", labelOnRight: fanLabelOnRight, highlighted: false,
                                  icon: Image(systemName: "arrow.forward.circle.fill").font(.system(size: 34)).foregroundStyle(.white, .gray))
                }
                .buttonStyle(.plain).accessibilityLabel("Open in Finder").help("Open Applications in Finder")
            }
        }
        .frame(width: placement.frame.width, height: placement.frame.height, alignment: .topLeading)
    }

    /// Keep labels on the roomy side of a tile close to either screen edge.
    private var fanLabelOnRight: Bool { placement.arrowX < placement.frame.width * 0.45 }

    private func fanEntry<Content: View>(at index: Int, tilted: Bool = true, @ViewBuilder content: () -> Content) -> some View {
        let width = placement.frame.width
        let iconRadius: CGFloat = 24, inset: CGFloat = 6
        let direction: CGFloat = placement.arrowX > width * 0.6 ? -1 : 1
        let drift = CGFloat(index * index) * 0.55
        let iconCenter = min(width - inset - iconRadius, max(inset + iconRadius, placement.arrowX + drift * direction))
        let start = fanLabelOnRight ? iconCenter - iconRadius : inset
        let end = fanLabelOnRight ? width - inset : iconCenter + iconRadius
        let row = StackPopoverLayout.fanRow
        let y = placement.frame.height - StackPopoverLayout.arrowHeight - row * (CGFloat(index) + 0.5)
        let angle = tilted ? -Double(index) * 0.9 * direction : 0
        return content()
            .rotationEffect(.degrees(angle), anchor: fanLabelOnRight ? .leading : .trailing)
            .frame(width: max(0, end - start), height: row, alignment: fanLabelOnRight ? .leading : .trailing)
            .position(x: (start + end) / 2, y: y)
    }
}

private struct StackFanLabel<Icon: View>: View {
    let name: String
    let labelOnRight: Bool
    let highlighted: Bool
    let icon: Icon

    var body: some View {
        HStack(spacing: 8) {
            if labelOnRight { icon.frame(width: 48, height: 48) }
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(highlighted ? Color.accentColor : Color.black.opacity(0.55), in: Capsule())
                .foregroundStyle(.white)
            if !labelOnRight { icon.frame(width: 48, height: 48) }
        }
        .contentShape(Rectangle())
    }
}

private struct StackItemButton: View {
    let app: DockApp
    let name: String
    let selected: Bool
    let style: StackViewStyle
    var fanLabelOnRight = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(name)
            .onHover { hovered = $0 }
            .contextMenu {
                Button("Open", action: action)
                Button("Show in Finder") { DockSystemEffect.handler(.reveal([app.url])) }
            }
    }

    @ViewBuilder private var label: some View {
        switch style {
        case .list:
            HStack(spacing: 7) {
                Image(nsImage: app.icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                Text(name).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(maxHeight: .infinity)
            .foregroundStyle(selected || hovered ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(selected || hovered ? Color.accentColor : .clear))
        case .fan:
            StackFanLabel(name: name, labelOnRight: fanLabelOnRight, highlighted: selected || hovered,
                          icon: Image(nsImage: app.icon).resizable().interpolation(.high).shadow(color: .black.opacity(0.25), radius: 3, y: 1))
        default:
            VStack(spacing: 5) {
                Image(nsImage: app.icon).resizable().interpolation(.high).frame(width: 56, height: 56)
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(2).multilineTextAlignment(.center).frame(width: 84)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(selected ? 0.18 : hovered ? 0.09 : 0)))
        }
    }
}
