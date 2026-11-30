import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// The window list an app tile's Windows sheet reads; WindowManager is the live source.
@MainActor protocol AppWindowListing: ObservableObject {
    var windows: [ManagedWindow] { get }
    var status: String { get }
    var trusted: Bool { get }
    var selectedID: String { get set }
    func requestAccess()
    func refresh()
    @discardableResult func focus() async -> Bool
}
extension WindowManager: AppWindowListing {}

/// System work behind Dock tiles and windows, replaceable so tests never activate DockGrove,
/// open Finder or other apps, or hide or quit real applications.
@MainActor enum DockSystemEffect {
    case present(NSWindow)
    case open(URL)
    case reveal([URL])
    case openFiles([URL], application: URL, completion: (NSRunningApplication?, Error?) -> Void)
    case setHidden(NSRunningApplication, Bool)
    case terminate(NSRunningApplication)
    case forceTerminate(NSRunningApplication)
    static var handler: (DockSystemEffect) -> Void = DockSystemEffect.perform
    /// Keys held while a menu is built; Option turns Quit into Force Quit.
    static var modifiers: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    static var runningApplications: () -> [NSRunningApplication] = { NSWorkspace.shared.runningApplications }
    static func perform(_ effect: DockSystemEffect) {
        switch effect {
        case .present(let window): window.deminiaturize(nil); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        case .open(let url): NSWorkspace.shared.open(url)
        case .reveal(let urls): NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .openFiles(let urls, let application, let completion):
            NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration(), completionHandler: completion)
        case .setHidden(let app, let hidden): if hidden { app.hide() } else { app.unhide() }
        case .terminate(let app): app.terminate()
        case .forceTerminate(let app): app.forceTerminate()
        }
    }
}

struct AppWindowsView<Manager: AppWindowListing>: View {
    @ObservedObject var manager: Manager
    let app: DockApp
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(app.name) windows").font(.headline)
            Text(manager.status).font(.caption)
            if !manager.trusted { Button("Allow Accessibility", action: manager.requestAccess) }
            Button("Refresh", action: manager.refresh)
            List(manager.windows.filter { $0.owner.bundleURL?.standardizedFileURL.path == app.id }) { window in
                Button(window.title + (window.isMinimized ? " — Minimized" : "")) { manager.selectedID = window.id; Task { await manager.focus() } }
            }.frame(height: 240)
            Text("Choose a window to restore and bring it forward.").font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(width: 440).onAppear { manager.refresh() }
    }
}
extension ManagedWindow {
    /// The window's own title, without the owning app's name that the Windows widget leads with.
    var menuTitle: String {
        let prefix = WindowManager.windowTitle(app: owner.localizedName, window: "", fallback: "")
        return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
    }
}
extension DockModel {
    func runningApplication(_ app: DockApp) -> NSRunningApplication? {
        DockSystemEffect.runningApplications().first { $0.bundleURL?.standardizedFileURL.path == app.id }
    }
    func showAppWindows(_ app: DockApp) {
        guard canUseFeatures else { settingsAction?(); return }
        appPickerWindow?.close()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.title = "App windows"
        window.contentView = NSHostingView(rootView: AppWindowsView(manager: toolkit.windows, app: app).preferredColorScheme(scheme))
        appPickerWindow = window; window.center(); DockSystemEffect.handler(.present(window))
    }
    func acceptFiles(_ providers: [NSItemProvider], for app: DockApp) -> Bool {
        guard canUseFeatures else { return false }
        return NotchFileIntake.receive(providers) { [weak self] urls in
            guard let self, self.canUseFeatures, !urls.isEmpty else { return }
            DockSystemEffect.handler(.openFiles(urls, application: app.url) { _, error in
                if error != nil {
                    Task { @MainActor in
                        self.systemError = urls.count == 1 ? "This app could not open the dropped file." : "This app could not open the dropped files."
                    }
                }
            })
        }
    }
}

/// A stable system control outside paged and removable Dock content.
struct WindowShelfButton: View {
    @ObservedObject var manager: WindowManager
    var enabled: Bool
    var dockIconSize: CGFloat = 48
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button { manager.showOverview() } label: {
            Image(systemName: "macwindow.on.rectangle")
                .symbolRenderingMode(.monochrome)
                .font(.system(size: min(25, max(18, dockIconSize * 0.46)), weight: contrast == .increased ? .semibold : .medium))
                .frame(width: 44, height: 46)
                .background(hovered ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .help("Open and minimized windows")
        .accessibilityLabel("Open and minimized windows")
    }
}

private final class WindowOverviewWindow: NSWindow {
    let searchMovement = PassthroughSubject<Int, Never>()
    override func sendEvent(_ event: NSEvent) {
        // Keep text editing, input-method composition, and navigation of other controls native.
        if event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
           let editor = firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText() {
            switch event.keyCode {
            case 125, 126: searchMovement.send(event.keyCode == 125 ? 1 : -1); return
            case 53: close(); return
            default: break
            }
        }
        super.sendEvent(event)
    }
    var onClose: (() -> Void)?
    override func close() {
        onClose?()
        contentView = nil
        super.close()
    }
}

extension NSWindow {
    /// Fit the entire window, including the title bar, inside the screen's working area.
    @MainActor func fit(in visibleFrame: NSRect, minimum: NSSize, centered: Bool) {
        let available = visibleFrame.insetBy(dx: 16, dy: 16)
        let size = NSSize(width: min(frame.width, available.width), height: min(frame.height, available.height))
        minSize = NSSize(width: min(minimum.width, available.width), height: min(minimum.height, available.height))
        let origin = centered
            ? NSPoint(x: available.midX - size.width / 2, y: available.midY - size.height / 2)
            : NSPoint(x: min(max(frame.minX, available.minX), available.maxX - size.width), y: min(max(frame.minY, available.minY), available.maxY - size.height))
        setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

extension WindowManager {
    func showOverview(visibleFrame: NSRect? = nil) {
        let visibleFrame = visibleFrame ?? NSScreen.main?.visibleFrame
        if let overviewWindow {
            overviewWindow.deminiaturize(nil)
            if let visibleFrame, !overviewWindow.styleMask.contains(.fullScreen) { overviewWindow.fit(in: visibleFrame, minimum: NSSize(width: 620, height: 440), centered: false) }
            DockSystemEffect.handler(.present(overviewWindow)); refresh(); return
        }
        // A real key window, rather than a popover on a nonactivating Dock panel, lets
        // search always accept typing and gives the overview room to grow.
        let window = WindowOverviewWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Your windows"
        window.minSize = NSSize(width: 620, height: 440)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        let host = NSHostingView(rootView: WindowShelfView(manager: self, searchMovement: window.searchMovement.eraseToAnyPublisher()) { [weak window] in window?.close() })
        // AppKit owns the resizable viewport. A growing list must not turn SwiftUI's
        // ideal content height into an offscreen window frame.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.onClose = { [weak self] in self?.cancelDiscovery(); self?.overviewWindow = nil }
        overviewWindow = window
        window.center()
        if let visibleFrame { window.fit(in: visibleFrame, minimum: NSSize(width: 620, height: 440), centered: true) }
        DockSystemEffect.handler(.present(window))
    }
}

enum WindowShelfFilter: String, CaseIterable {
    case all = "All", minimized = "Minimized", open = "Open"
    func includes(_ window: ManagedWindow) -> Bool {
        self == .all || (self == .minimized ? window.isMinimized : !window.isMinimized)
    }
}

struct WindowShelfGroup: Identifiable {
    let id: pid_t
    let name: String
    let windows: [ManagedWindow]
    static func make(from windows: [ManagedWindow]) -> [WindowShelfGroup] {
        Dictionary(grouping: windows, by: { $0.owner.processIdentifier }).map { pid, windows in
            let sorted = windows.sorted { lhs, rhs in
                let order = lhs.menuTitle.localizedStandardCompare(rhs.menuTitle)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
            return WindowShelfGroup(id: pid, name: windows.first?.owner.localizedName ?? "App", windows: sorted)
        }.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
}

struct WindowShelfView: View {
    @ObservedObject var manager: WindowManager
    var refreshEvents: AnyPublisher<Date, Never> = Timer.publish(every: 3, on: .main, in: .common).autoconnect().eraseToAnyPublisher()
    var searchMovement: AnyPublisher<Int, Never> = Empty().eraseToAnyPublisher()
    var dismiss: () -> Void
    @State private var query = ""
    @State private var filter = WindowShelfFilter.all
    @State private var selectedResult: String?
    @FocusState private var searchFocused: Bool
    var matches: [ManagedWindow] {
        let search = AppSearchIndex.fold(query)
        return manager.windows.filter { filter.includes($0) && (search.isEmpty || AppSearchIndex.fold($0.title).contains(search)) }
    }
    var body: some View {
        let groups = WindowShelfGroup.make(from: matches)
        let results = groups.flatMap(\.windows)
        let selected = results.first { $0.id == selectedResult } ?? results.first
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your windows").font(.system(size: 27, weight: .bold))
                    if manager.trusted { Text("↑ ↓ to select a window · Return to open").foregroundStyle(.secondary) }
                }
                Spacer()
                Button {
                    dismiss()
                    DockSystemEffect.handler(.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app")))
                } label: { Label("Mission Control", systemImage: "rectangle.3.group") }
                    .help("Show live window previews with macOS Mission Control")
                    .accessibilityLabel("Mission Control")
                if manager.loading { ProgressView().controlSize(.small).accessibilityLabel("Finding windows") }
                Button { manager.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh windows").accessibilityLabel("Refresh windows").disabled(manager.loading || manager.acting)
                Button("Done", action: dismiss).keyboardShortcut(.cancelAction)
            }
            if !manager.trusted {
                VStack(spacing: 14) {
                    Image(systemName: "macwindow.badge.plus").font(.system(size: 42)).foregroundStyle(.secondary)
                    Text("Bring all your windows together").font(.title2.weight(.semibold))
                    Text("Allow Accessibility to find, minimize and restore windows from your apps.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Allow Accessibility", action: manager.requestAccess).buttonStyle(.borderedProminent)
                    Text(manager.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Text("Already allowed access? macOS may need you to enable it again for this installed build.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(32)
            } else {
                HStack(spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search apps or window titles", text: $query).textFieldStyle(.plain)
                            .focused($searchFocused)
                            .accessibilityHint("Use the Up and Down Arrow keys to choose a window, then press Return to open it.")
                            .onSubmit(restoreSelectedResult)
                    }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    Picker("Show windows", selection: $filter) {
                        ForEach(WindowShelfFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Show windows").frame(width: 230)
                }
                if results.isEmpty {
                    ContentUnavailableView(manager.loading ? "Finding windows…" : "No matching windows", systemImage: "macwindow", description: Text(query.isEmpty ? "Open an app window or choose another filter." : "Try a different app or window title."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 24) {
                                ForEach(groups) { group in
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack(spacing: 7) {
                                            Text(group.name).font(.headline)
                                            Text("\(group.windows.count)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                        }
                                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 178, maximum: 280), spacing: 12)], spacing: 12) {
                                            ForEach(group.windows) { window in
                                                let isSelected = selected?.id == window.id
                                                Button { restore(window) } label: { WindowShelfCard(window: window, selected: isSelected) }
                                                    .buttonStyle(.plain).disabled(manager.acting)
                                                    .contextMenu { WindowShelfActions(manager: manager, window: window) }
                                                    .accessibilityLabel("\(window.title), \(window.isMinimized ? "minimized" : "open"). Restore window")
                                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                                    .id(window.id)
                                            }
                                        }
                                    }
                                }
                            }.padding(2)
                        }.onChange(of: selected?.id) { _, id in
                            if let id { proxy.scrollTo(id) }
                        }
                    }.frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                }
                HStack(alignment: .top, spacing: 16) {
                    Text(manager.status).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    Spacer(minLength: 0)
                    Text("\(results.count) \(results.count == 1 ? "window" : "windows")")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
                Text("Browser tabs stay inside their browser window. This overview shows app windows, including minimized ones.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .onReceive(searchMovement) { movement in
            guard !manager.acting, !results.isEmpty else { return }
            let current = results.firstIndex { $0.id == selectedResult } ?? 0
            selectedResult = results[min(max(current + movement, 0), results.count - 1)].id
        }
        .onChange(of: query) { selectedResult = nil }
        .onChange(of: filter) { selectedResult = nil }
        .onChange(of: results.map(\.id)) { _, ids in
            if let selectedResult, !ids.contains(selectedResult) { self.selectedResult = nil }
        }
        .onAppear { manager.refresh(); searchFocused = true }
        .onReceive(refreshEvents) { _ in
            if let window = manager.overviewWindow {
                guard window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible) else { return }
            }
            manager.refresh()
        }
        .onDisappear { manager.cancelDiscovery() }
    }
    private func restoreSelectedResult() {
        // The native field editor can stay alive while the filter or the window list
        // changes. Resolve against the current list when the user actually hits Return.
        let current = WindowShelfGroup.make(from: matches).flatMap(\.windows)
        if let target = current.first(where: { $0.id == selectedResult }) ?? current.first { restore(target) }
    }
    private func restore(_ window: ManagedWindow) {
        Task {
            guard !manager.acting else { return }
            manager.selectedID = window.id
            if await manager.focus() { dismiss() }
        }
    }
}

private struct WindowShelfCard: View {
    let window: ManagedWindow
    let selected: Bool
    @State private var hovering = false
    var body: some View {
        let border = hovering ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.14)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(nsImage: window.owner.icon ?? NSImage()).resizable().frame(width: 34, height: 34)
                Spacer()
                Image(systemName: window.isMinimized ? "minus.square" : "macwindow")
                    .foregroundStyle(window.isMinimized ? Color.secondary : Color.accentColor)
            }
            Text(window.menuTitle).font(.system(size: 13, weight: .medium)).lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            HStack(spacing: 5) {
                Circle().fill(window.isMinimized ? Color.secondary : Color.accentColor).frame(width: 5, height: 5)
                Text(window.isMinimized ? "Minimized" : "Open").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected || hovering ? Color.accentColor.opacity(0.09) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Color.accentColor : border, lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onHover { hovering = $0 }
    }
}

/// Shared menu controls can be exercised without opening a system menu or touching real windows.
struct WindowShelfActions: View {
    @ObservedObject var manager: WindowManager
    let window: ManagedWindow
    var body: some View {
        Group {
            Button(window.isMinimized ? "Restore window" : "Bring forward") {
                manager.selectedID = window.id
                Task { await manager.focus() }
            }
            if !window.isMinimized {
                Button("Minimize window") {
                    manager.selectedID = window.id
                    Task { await manager.minimize() }
                }
            }
        }.disabled(manager.acting)
    }
}
