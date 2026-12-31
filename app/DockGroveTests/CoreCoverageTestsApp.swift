import XCTest
import AppKit
import SwiftUI
@testable import DockGrove

/// Another DockGrove instance that records activation instead of activating anything.
private final class CoreOtherInstance: NSRunningApplication {
    var activated = false
    var recordedTerminated = false
    override var isTerminated: Bool { recordedTerminated }
    override var processIdentifier: pid_t { 999_999 }
    override var activationPolicy: NSApplication.ActivationPolicy { .regular }
    override var isHidden: Bool { false }
    override func activate(options: NSApplication.ActivationOptions = []) -> Bool { activated = true; return true }
}

/// Count requests that actually ask AppKit to display the window, including requests that AppKit rounds.
private final class CoreLayoutPanel: DockPanel {
    var displayRequests: [NSRect] = []

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if flag { displayRequests.append(frameRect) }
        super.setFrame(frameRect, display: flag)
    }
}

private final class CoreDockContent: NSView {
    var dockSize = NSSize(width: 223.75, height: 60.25)
    override var fittingSize: NSSize { dockSize }
}

private final class CoreMeasuredDockHost: NSHostingView<DockView> {
    var measurements = 0

    override var fittingSize: NSSize {
        measurements += 1
        return super.fittingSize
    }
}

private final class CoreLayoutScreen: NSScreen {
    var scale: CGFloat = 1
    override var backingScaleFactor: CGFloat { scale }
}

@MainActor private func coreSleep(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// Waits for a condition (debounced Combine sinks and Tasks run on the main run loop) instead of a fixed sleep.
@MainActor @discardableResult private func coreAppWait(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline { return false }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
}

@MainActor final class CoreCoverageTestsApp: XCTestCase {
    private var suites: [String] = []
    private var delegates: [AppDelegate] = []
    private var dockFailures = false
    private var dockCalls: [[String]] = []
    private var terminated = 0
    private var savedRunner = SystemDock.runner
    private var savedStore = SystemDock.store
    private var savedPurchaseStore: StoreKitClient?

    override func setUp() async throws {
        savedRunner = SystemDock.runner; savedStore = SystemDock.store
        SystemDock.store = suite()
        // Never run `defaults` or `killall Dock`: every SystemDock call lands here.
        SystemDock.runner = { [unowned self] path, args in
            self.dockCalls.append([path] + args)
            if self.dockFailures { return (1, Data()) }
            if args.first == "export" { return (0, try PropertyListSerialization.data(fromPropertyList: ["autohide": false], format: .xml, options: 0)) }
            return (0, Data())
        }
        let purchases = PurchaseManager.shared
        savedPurchaseStore = purchases.store
        purchases.store = StoreKitClient(updates: { AsyncStream { $0.finish() } }, latest: { _ in nil }, products: { _ in [] }, sync: {})
    }

    override func tearDown() async throws {
        for delegate in delegates {
            delegate.visibilityTimer?.invalidate()
            delegate.snapper?.cancel()
            delegate.settings?.close(); delegate.workspaceWindow?.close(); delegate.panel?.close()
            for dock in delegate.workspace?.docks ?? [] {
                dock.panel.close(); dock.settings.close()
                suites.append(delegate.workspace.prefix + dock.id)
            }
            if let status = delegate.status { NSStatusBar.system.removeStatusItem(status) }
            NotificationCenter.default.removeObserver(delegate)
            NSWorkspace.shared.notificationCenter.removeObserver(delegate)
        }
        delegates = []
        SystemDock.runner = savedRunner; SystemDock.store = savedStore
        if let savedPurchaseStore { PurchaseManager.shared.store = savedPurchaseStore }
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        suites = []
    }

    private func suite() -> UserDefaults {
        let name = "CoreCoverageTestsApp." + UUID().uuidString
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func delegate(_ arguments: [String] = ["DockGrove"], preferences: UserDefaults? = nil,
                          desktopWidgetStore: DesktopWidgetStore? = nil) -> AppDelegate {
        let delegate = AppDelegate(arguments: arguments, preferences: preferences ?? suite(), desktopWidgetStore: desktopWidgetStore)
        delegate.runningApplications = { _ in [] }
        delegate.terminate = { [unowned self] _ in self.terminated += 1 }
        delegates.append(delegate)
        return delegate
    }

    private func launch(_ delegate: AppDelegate) {
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    }

    func testDesktopWidgetsRefreshWithTheDisplayAndCloseOnQuit() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let store = DesktopWidgetStore(defaults: suite())
        store.add(.photo)
        store.add(.notes)
        let widget = try XCTUnwrap(store.widgets.first)
        let app = delegate(["DockGrove", "--native-test"], desktopWidgetStore: store)
        launch(app)
        let identifier = NSUserInterfaceItemIdentifier("DockGrove.desktop.\(widget.id)")
        let panel = try XCTUnwrap(NSApp.windows.first { $0.identifier == identifier } as? DesktopWidgetPanel)
        panel.setFrameOrigin(.zero)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        XCTAssertEqual(panel.frame, widget.frame(in: screen.visibleFrame))

        store.widgets[0].corner = .bottomRight
        XCTAssertEqual(panel.frame, store.widgets[0].frame(in: screen.visibleFrame))
        store.editing = true
        let moved = panel.frame.offsetBy(dx: -40, dy: 40)
        try XCTUnwrap(panel.positionChanged)(moved, screen)
        XCTAssertEqual(store.widgets[0].position?.display, screen.desktopWidgetDisplay)
        XCTAssertEqual(panel.frame, moved)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: app.settings)
        XCTAssertFalse(store.editing)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertNil(panel.positionChanged)
        let noteID = NSUserInterfaceItemIdentifier("DockGrove.desktop.\(store.widgets[1].id)")
        let notePanel = try XCTUnwrap(NSApp.windows.first { $0.identifier == noteID } as? DesktopWidgetPanel)
        XCTAssertTrue(notePanel.canBecomeKey)
        XCTAssertFalse(notePanel.ignoresMouseEvents)
        let noteHost = try XCTUnwrap(notePanel.contentView as? NSHostingView<DesktopWidgetCard>)
        try XCTUnwrap(noteHost.rootView.onEditNote)("A note on the desktop")
        XCTAssertEqual(store.widgets[1].note, "A note on the desktop")
        XCTAssertNil(store.widgets[0].note)
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertFalse(panel.isVisible)
    }

    func testDockLayoutOnlySetsAWindowFrameWhenPlacementChanges() throws {
        let app = delegate()
        let dock = DockModel(defaults: suite())
        let screen = try XCTUnwrap(dock.selectedScreen)
        let panel = CoreLayoutPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let content = CoreDockContent()
        panel.contentView = content
        panel.displayRequests.removeAll()
        dock.toolkit.edge = "Floating"
        dock.alignment = 0.371
        dock.elevation = 0.423

        func expected() -> NSRect {
            DockGeometry.frame(size: content.fittingSize, screen: screen.frame, visible: screen.visibleFrame,
                               edge: dock.effectiveEdge, alignment: dock.alignment,
                               elevation: dock.elevation, replacing: dock.replacingDock)
        }
        func checkChange(file: StaticString = #filePath, line: UInt = #line) {
            let count = panel.displayRequests.count
            app.layout(panel, model: dock)
            XCTAssertEqual(panel.displayRequests.count, count + 1, file: file, line: line)
            XCTAssertEqual(panel.displayRequests.last, expected(), file: file, line: line)
            let placed = panel.frame
            app.layout(panel, model: dock)
            XCTAssertEqual(panel.displayRequests.count, count + 1, file: file, line: line)
            XCTAssertEqual(panel.frame, placed, file: file, line: line)
        }

        checkChange()
        for index in 0..<20 {
            dock.dockName = "Desk \(index)"
            app.layout(panel, model: dock)
        }
        XCTAssertEqual(panel.displayRequests.count, 1, "Naming or refreshing a Dock must not place its window again")

        content.dockSize.width += 63
        checkChange()
        content.dockSize.height += 10
        checkChange()
        dock.alignment = 0.85
        checkChange()
        dock.elevation = 0.1
        checkChange()
        dock.toolkit.edge = "Top"
        checkChange()
        dock.toolkit.edge = "Bottom"
        checkChange()

        let intended = panel.frame
        panel.setFrame(intended.offsetBy(dx: -25, dy: 35), display: false)
        checkChange()
        XCTAssertEqual(panel.frame, intended, "A system-initiated move must be corrected even if the requested layout is unchanged")
    }

    func testNoteEditsKeepTheHostedDockInPlaceAndWidthControlsStillResizeIt() async throws {
        let preferences = suite()
        preferences.set(true, forKey: "hasLaunched02")
        preferences.set(false, forKey: "dockVisible")
        preferences.set(false, forKey: "showRunning")
        preferences.set(false, forKey: "fitToolbarToContent")
        preferences.set(0.45, forKey: "widthFraction")
        preferences.set(["notes"], forKey: "widgets")
        preferences.set([], forKey: "apps")
        let app = delegate(["DockGrove", "--ui-test"], preferences: preferences)
        app.purchasesEnabled = false
        app.windowList = { [] }
        launch(app)
        let original = try XCTUnwrap(app.panel)
        defer { original.orderOut(nil) }
        let panel = CoreLayoutPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = CoreMeasuredDockHost(rootView: DockView(model: app.model))
        panel.contentView = host
        app.panel = panel
        app.layoutDock()
        let narrow = panel.frame.width
        let screen = try XCTUnwrap(app.model.selectedScreen)

        app.model.toolkit.note = "Review designs"
        app.model.widthFraction = 0.9
        // SwiftUI can grow the window first. DockGrove then centers the new width.
        let widened = await coreAppWait { panel.frame.width > narrow && abs(panel.frame.midX - screen.frame.midX) <= 1 }
        XCTAssertTrue(widened, "A real sizing control must resize and reposition the hosted Dock")
        let placements = panel.displayRequests.count
        let measurements = host.measurements
        app.model.toolkit.note = "Review the revised designs"
        let remeasured = await coreAppWait { host.measurements > measurements }
        XCTAssertTrue(remeasured, "The edited widget must still participate in the layout pass")
        XCTAssertEqual(panel.displayRequests.count, placements, "Updating a widget can redraw its own view without re-placing the window")
    }

    func testDockPlacementRechecksEachPanelAndDisplayScale() {
        let first = CoreLayoutPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let second = CoreLayoutPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let left = CoreLayoutScreen(), right = CoreLayoutScreen()
        let target = NSRect(x: -100.75, y: 83.25, width: 215.75, height: 62.125)
        first.displayRequests.removeAll()
        second.displayRequests.removeAll()

        first.applyDockFrame(target, on: left)
        first.applyDockFrame(target, on: left)
        second.applyDockFrame(target, on: left)
        XCTAssertEqual(first.displayRequests, [target])
        XCTAssertEqual(second.displayRequests, [target], "A secondary Dock needs its own placement")
        left.scale = 2
        first.applyDockFrame(target, on: left)
        first.applyDockFrame(target, on: left)
        XCTAssertEqual(first.displayRequests, [target, target])
        right.scale = 2
        first.applyDockFrame(target, on: right)
        first.applyDockFrame(target, on: right)
        XCTAssertEqual(first.displayRequests, [target, target, target], "A different display can share coordinates and scale")
        second.applyDockFrame(target, on: left)
        XCTAssertEqual(second.displayRequests, [target, target])
    }

    func testOverlappingOrdinaryWindowsHideEveryDockAndReleaseMouseInput() throws {
        let delegate = delegate()
        launch(delegate)
        delegate.visibilityTimer?.invalidate()
        let model = try XCTUnwrap(delegate.model)
        let panel = try XCTUnwrap(delegate.panel)
        let screen = try XCTUnwrap(model.selectedScreen)
        delegate.pointerLocation = { NSPoint(x: screen.frame.minX - 20, y: screen.frame.midY) }
        let owner = CoreOtherInstance()
        delegate.windowOwner = { _ in owner }
        delegate.frontmostPID = { owner.processIdentifier }
        model.toolkit.autoHide = false
        model.toolkit.hideOnOverlap = true
        for edge in ["Bottom", "Top", "Floating"] {
            model.toolkit.edge = edge
            model.replacingDock = false
            delegate.layout(panel, model: model)
            let frame = panel.frame
            let overlap = CGRect(x: frame.minX, y: primaryScreenTop() - frame.maxY, width: frame.width, height: frame.height)
            delegate.windowList = { [[kCGWindowOwnerPID as String: owner.processIdentifier,
                kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: overlap.dictionaryRepresentation]] }
            delegate.visibility = DockVisibility()
            delegate.checkAutoHide()
            XCTAssertFalse(panel.isVisible, "\(edge): a normal app window must not be covered")
            XCTAssertTrue(panel.ignoresMouseEvents, "\(edge): hidden dock cannot intercept website clicks")
        }
        // A retained but hidden popover is not an active interaction.
        let child = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.setFrame(NSRect(x: -10000, y: -10000, width: 80, height: 50), display: false)
        panel.orderFront(nil)
        child.orderFront(nil)
        panel.addChildWindow(child, ordered: .above)
        XCTAssertTrue(panel.childWindows?.contains(child) == true)
        delegate.checkAutoHide()
        XCTAssertTrue(panel.isVisible, "An open popover keeps its Dock usable while interacting")
        child.orderOut(nil)
        delegate.visibility = DockVisibility()
        delegate.checkAutoHide()
        XCTAssertFalse(panel.isVisible)
        panel.removeChildWindow(child); child.close()
        // Recovery is automatic once the ordinary window moves away.
        delegate.windowList = { [] }
        delegate.checkAutoHide()
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.ignoresMouseEvents)
    }

    func testWindowInspectionChecksOwnersOnlyForWindowsThatCanHideTheDock() throws {
        let delegate = delegate()
        launch(delegate)
        delegate.visibilityTimer?.invalidate()
        let model = try XCTUnwrap(delegate.model)
        let panel = try XCTUnwrap(delegate.panel)
        let screen = try XCTUnwrap(model.selectedScreen)
        delegate.pointerLocation = { NSPoint(x: screen.frame.minX - 20, y: screen.frame.midY) }
        let owner = CoreOtherInstance()
        var ownerReads = 0
        delegate.windowOwner = { _ in ownerReads += 1; return owner }
        delegate.frontmostPID = { owner.processIdentifier }
        func window(_ rect: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: owner.processIdentifier, kCGWindowLayer as String: 0,
             kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        func global(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: primaryScreenTop() - frame.maxY, width: frame.width, height: frame.height)
        }
        let clear = window(CGRect(x: screen.frame.midX, y: global(screen.frame).midY, width: 8, height: 8))
        let overlapping = window(global(panel.frame))
        var windows = Array(repeating: clear, count: 50)
        delegate.windowList = { windows }
        model.toolkit.autoHide = false
        model.toolkit.hideOnOverlap = true
        delegate.checkAutoHide()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(ownerReads, 0)
        windows += Array(repeating: overlapping, count: 8)
        ownerReads = 0
        delegate.checkAutoHide()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(ownerReads, 1)
        model.toolkit.hideOnOverlap = false
        ownerReads = 0
        delegate.checkAutoHide()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(ownerReads, 0)
        windows.insert(window(global(screen.frame)), at: 0)
        ownerReads = 0
        delegate.checkAutoHide()
        XCTAssertFalse(panel.isVisible, "a foreground full-screen window always suppresses the Dock")
        XCTAssertEqual(ownerReads, 1)
    }

    /// Records registrations instead of installing a real system-wide hot key.
    private final class FakeHotKeys: HotKeyRegistrar {
        var registered: [HotKey] = []
        var handlers: [@MainActor () -> Void] = []
        var unregistered = 0
        func register(_ key: HotKey, handler: @escaping @MainActor () -> Void) -> Bool { registered.append(key); handlers.append(handler); return true }
        func unregisterAll() { unregistered += 1; registered = []; handlers = [] }
    }

    func testHidingShortcutAndStatusMenu() throws {
        let preferences = suite()
        let delegate = delegate(preferences: preferences)
        XCTAssertTrue(delegate.hotKeys is InertHotKeyRegistrar, "XCTest launches never register a real hot key")
        let hotKeys = FakeHotKeys()
        delegate.hotKeys = hotKeys
        launch(delegate)
        let model = try XCTUnwrap(delegate.model)
        XCTAssertEqual(hotKeys.registered, [.toggleHiding], "launch registers ⌥⌘D")
        XCTAssertEqual(HotKey.toggleHiding, HotKey(keyCode: 2, modifiers: UInt32(256 | 2048)), "D with Command and Option")

        let items = try XCTUnwrap(delegate.status.menu?.items)
        XCTAssertEqual(items.filter { !$0.isSeparatorItem }.map(\.title), [
            "Focus DockGrove", "Settings…", "Turn Hiding On", "Hide DockGrove",
            "Refresh usage", "Restore Apple Dock", "Help", "Quit DockGrove"
        ])
        XCTAssertTrue(items.dropLast().last?.isSeparatorItem == true, "Quit is separated from the Help menu")
        let hiding = items[2], visibility = items[3]
        XCTAssertEqual(hiding.keyEquivalent, "d"); XCTAssertEqual(hiding.keyEquivalentModifierMask, [.option, .command], "⌥⌘D shown in the menu")
        XCTAssertEqual(visibility.keyEquivalent, "d"); XCTAssertEqual(visibility.keyEquivalentModifierMask, [.command])

        // The hot key handler toggles automatic hiding, which persists.
        hotKeys.handlers[0]()
        XCTAssertTrue(model.toolkit.autoHide, "⌥⌘D turns hiding on")
        XCTAssertTrue(preferences.bool(forKey: "autoHide"), "hiding persists")
        XCTAssertTrue(delegate.validateMenuItem(hiding))
        XCTAssertEqual(hiding.title, "Turn Hiding Off")
        hotKeys.handlers[0]()
        XCTAssertFalse(model.toolkit.autoHide, "⌥⌘D turns hiding off")
        XCTAssertFalse(preferences.bool(forKey: "autoHide"))

        // The status menu items act through the same paths.
        NSApp.sendAction(try XCTUnwrap(hiding.action), to: hiding.target, from: hiding)
        XCTAssertTrue(model.toolkit.autoHide, "status menu turns hiding on")
        NSApp.sendAction(try XCTUnwrap(visibility.action), to: visibility.target, from: visibility)
        XCTAssertFalse(model.visible, "status menu hides DockGrove")
        XCTAssertFalse(preferences.object(forKey: "dockVisible") as? Bool ?? true, "visibility persists")
        XCTAssertTrue(delegate.validateMenuItem(visibility))
        XCTAssertEqual(visibility.title, "Show DockGrove")
        XCTAssertFalse(delegate.validateMenuItem(items[0]), "explicitly hidden Dock stays hidden")
        XCTAssertTrue(delegate.validateMenuItem(items[1]), "other items stay enabled")
        XCTAssertEqual(items[1].title, "Settings…")

        // ⌥⌘D always recovers a Dock that was switched off.
        hotKeys.handlers[0]()
        XCTAssertTrue(model.visible, "⌥⌘D shows a switched-off Dock")
        XCTAssertFalse(model.toolkit.autoHide, "and leaves it shown")

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(hotKeys.unregistered, 1, "termination unregisters the hot key")
        XCTAssertTrue(self.delegate(["DockGrove", "--ui-test"]).hotKeys is InertHotKeyRegistrar, "UI-test launches stay inert")
        XCTAssertFalse(InertHotKeyRegistrar().register(.toggleHiding) {}, "inert registrar registers nothing")
        InertHotKeyRegistrar().unregisterAll()
    }

    func testSecondaryDockHidingMenuAndRecoveryTargetTheNamedDock() throws {
        let app = delegate(["DockGrove", "--ui-test"], preferences: suite())
        let hotKeys = FakeHotKeys()
        app.hotKeys = hotKeys
        app.windowList = { [] }
        launch(app)
        app.visibilityTimer?.invalidate()
        app.workspace.add()
        let primary = try XCTUnwrap(app.model)
        let secondary = try XCTUnwrap(app.workspace.docks.first?.model)
        secondary.dockName = "Reading"
        primary.toolkit.autoHide = false
        secondary.toolkit.autoHide = false

        let bar = DockHarness(Color.clear.frame(width: 180, height: 80).contentShape(Rectangle())
            .contextMenu { DockBarMenu(model: secondary, kit: secondary.toolkit) }, size: CGSize(width: 180, height: 80))
        defer { bar.close() }
        let point = CGPoint(x: 90, y: 40)
        let local = try XCTUnwrap(bar.menuItem(["Turn Hiding On"], at: point))
        XCTAssertEqual(local.keyEquivalent, "", "The system-wide shortcut controls the primary Dock")
        bar.choose("Turn Hiding On", inMenuAt: point)
        XCTAssertTrue(secondary.toolkit.autoHide)
        XCTAssertFalse(primary.toolkit.autoHide)
        let global = try XCTUnwrap(app.status.menu?.item(withTitle: "Turn Hiding On"))
        XCTAssertEqual(global.keyEquivalent, "d")
        XCTAssertEqual(global.keyEquivalentModifierMask, [.command, .option])

        let position = WidgetHost(StudioAppearance(model: secondary, pane: .position), width: 780, height: 900)
        XCTAssertFalse(position.labels().contains { $0.contains("⌥⌘D") })
        position.close()
        let behavior = WidgetHost(StudioBehavior(model: secondary), width: 780, height: 1400)
        XCTAssertFalse(behavior.labels().contains { $0.contains("⌥⌘D") })
        XCTAssertTrue(behavior.labels().contains { $0.contains("Manage docks") })
        behavior.press("Show this Dock")
        behavior.close()
        XCTAssertFalse(secondary.visible)
        try XCTUnwrap(hotKeys.handlers.first)()
        XCTAssertTrue(primary.toolkit.autoHide)
        XCTAssertFalse(secondary.visible)

        let workspace = WidgetHost(DockWorkspaceView(workspace: app.workspace, primary: primary), width: 560, height: 450)
        defer { workspace.close() }
        workspace.press("Show Reading")
        XCTAssertTrue(secondary.visible)
        XCTAssertTrue(secondary.toolkit.autoHide, "Showing an extra Dock preserves its own auto-hide setting")
    }

    func testFocusDockFromStatusMenuHonorsVisibilityAndSecondaryDock() throws {
        let preferences = suite()
        preferences.set(true, forKey: "hasLaunched02")
        let delegate = delegate(["DockGrove", "--ui-test"], preferences: preferences)
        delegate.windowList = { [] }
        delegate.pointerLocation = { NSPoint(x: -30_000, y: -30_000) }
        launch(delegate)
        delegate.visibilityTimer?.invalidate()
        let menu = try XCTUnwrap(delegate.status.menu)
        delegate.menuNeedsUpdate(menu)
        let focus = try XCTUnwrap(menu.item(withTitle: "Focus DockGrove"))
        XCTAssertEqual(focus.keyEquivalent, "")
        XCTAssertNil(focus.submenu)
        XCTAssertEqual(delegate.status.button?.accessibilityLabel(), "DockGrove")
        delegate.model.toolkit.autoHide = true
        delegate.visibility = DockVisibility()
        delegate.checkAutoHide()
        XCTAssertFalse(delegate.panel.isVisible)
        menu.performActionForItem(at: menu.index(of: focus))
        XCTAssertTrue(delegate.model.keyboard.active)
        XCTAssertTrue(delegate.panel.isVisible)
        XCTAssertTrue(delegate.model.toolkit.autoHide)
        delegate.checkAutoHide()
        XCTAssertTrue(delegate.panel.isVisible, "The pointer stays outside while navigating")
        delegate.screenSlept()
        XCTAssertFalse(delegate.model.keyboard.active)
        XCTAssertFalse(delegate.panel.isVisible)
        delegate.focusDock(focus)
        XCTAssertFalse(delegate.model.keyboard.active, "Keyboard navigation respects sleep even if the panel was hidden")
        delegate.screenAwake = true
        let screen = try XCTUnwrap(delegate.model.selectedScreen)
        let owner = CoreOtherInstance()
        delegate.windowOwner = { _ in owner }
        delegate.frontmostPID = { owner.processIdentifier }
        let full = CGRect(x: screen.frame.minX, y: primaryScreenTop() - screen.frame.maxY,
                          width: screen.frame.width, height: screen.frame.height)
        delegate.windowList = { [[kCGWindowOwnerPID as String: owner.processIdentifier, kCGWindowLayer as String: 0,
                                  kCGWindowBounds as String: full.dictionaryRepresentation]] }
        delegate.focusDock(focus)
        XCTAssertFalse(delegate.panel.isVisible, "Explicit focus respects another app’s full-screen space")
        XCTAssertFalse(delegate.model.keyboard.active)
        let overlapping = CGRect(x: delegate.panel.frame.minX, y: primaryScreenTop() - delegate.panel.frame.maxY,
                                 width: delegate.panel.frame.width, height: delegate.panel.frame.height)
        delegate.windowList = { [[kCGWindowOwnerPID as String: owner.processIdentifier, kCGWindowLayer as String: 0,
                                  kCGWindowBounds as String: overlapping.dictionaryRepresentation]] }
        delegate.model.toolkit.autoHide = false
        delegate.model.toolkit.hideOnOverlap = true
        delegate.checkAutoHide()
        XCTAssertFalse(delegate.panel.isVisible)
        delegate.focusDock(focus)
        XCTAssertTrue(delegate.panel.isVisible, "The explicit keyboard command can reach a Dock hidden for overlap")
        XCTAssertTrue(delegate.model.toolkit.hideOnOverlap)
        delegate.panel.orderOut(nil)
        delegate.windowList = { [] }
        delegate.workspace.add()
        let second = try XCTUnwrap(delegate.workspace.docks.first)
        second.model.dockName = " "
        delegate.menuNeedsUpdate(menu)
        XCTAssertNotNil(focus.submenu?.item(withTitle: "Dock 2"))
        second.model.dockName = delegate.model.dockName
        delegate.menuNeedsUpdate(menu)
        let duplicateNames = try XCTUnwrap(focus.submenu).items.map(\.title)
        XCTAssertEqual(Set(duplicateNames).count, 2, "Matching user-given names stay distinguishable")
        second.model.dockName = "Work shelf"
        delegate.menuNeedsUpdate(menu)
        let choices = try XCTUnwrap(focus.submenu)
        let secondItem = try XCTUnwrap(choices.item(withTitle: "Work shelf"))
        delegate.model.setShown(false)
        XCTAssertTrue(delegate.validateMenuItem(focus))
        XCTAssertFalse(delegate.validateMenuItem(choices.items[0]))
        XCTAssertTrue(delegate.validateMenuItem(secondItem))
        choices.performActionForItem(at: choices.index(of: secondItem))
        XCTAssertTrue(second.panel.isVisible)
        XCTAssertTrue(second.model.keyboard.active)
        XCTAssertFalse(delegate.model.keyboard.active)
        delegate.spaceChanged()
        XCTAssertFalse(second.model.keyboard.active)
        delegate.workspace.remove(second.id)
        suites.append(delegate.workspace.prefix + second.id)
        XCTAssertFalse(delegate.validateMenuItem(secondItem))
        delegate.focusDock(secondItem)
        delegate.menuNeedsUpdate(menu)
        XCTAssertNil(focus.submenu)
        delegate.model.setShown(true)
        delegate.settlingUntil = .distantPast
        XCTAssertTrue(delegate.validateMenuItem(focus))
        menu.performActionForItem(at: menu.index(of: focus))
        XCTAssertTrue(delegate.model.keyboard.active, "Removing the last extra Dock restores the direct focus command")
    }

    func testUnlaunchedDelegateIsInert() {
        let delegate = AppDelegate()
        XCTAssertEqual(delegate.arguments, CommandLine.arguments, "default arguments")
        XCTAssertFalse(delegate.testing, "XCTest host is not a UI-test launch")
        XCTAssertTrue(DockPanel().canBecomeKey, "panel can become key")
        XCTAssertFalse(DockPanel().canBecomeMain, "panel never becomes main")
        delegate.layoutDock()
        delegate.checkAutoHide()
        delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow, "unlaunched delegate terminates")
        XCTAssertTrue(AppDelegate(arguments: ["x", "--ui-test"]).testing, "--ui-test")
        XCTAssertTrue(AppDelegate(arguments: ["x", "--native-test"]).testing, "--native-test")
        _ = delegate.windowList()
        XCTAssertEqual(primaryScreenTop([]), 0, "no screens")
        XCTAssertTrue(delegate.preferences === UserDefaults.standard, "production uses standard defaults")
        _ = AppDelegate(arguments: ["x", "--ui-test"]).preferences
    }

    func testSecondInstanceHandsOver() {
        let delegate = delegate()
        let other = CoreOtherInstance()
        delegate.runningApplications = { _ in [NSRunningApplication.current, other] }
        launch(delegate)
        XCTAssertTrue(other.activated, "the running instance is activated")
        XCTAssertEqual(terminated, 1, "the second instance terminates")
        XCTAssertNil(delegate.model, "the second instance stops before creating a model")
    }

    func testEveryShippingConfigurationHandsOverBeforeChangingTheSystemDock() {
        for identifier in ["com.dylan.wavedock", "com.dylan.wavedock.development", "com.dylan.wavedock.commercial-qa"] {
            let delegate = delegate(), other = CoreOtherInstance()
            var queried: [String] = []
            delegate.runningApplications = { bundle in
                queried.append(bundle)
                return bundle == identifier ? [other] : []
            }
            let before = terminated
            launch(delegate)
            XCTAssertTrue(queried.contains(identifier))
            XCTAssertTrue(other.activated)
            XCTAssertEqual(terminated, before + 1)
            XCTAssertNil(delegate.model)
            XCTAssertTrue(dockCalls.isEmpty, "A second configuration cannot restore the first instance's Apple Dock")
        }
    }

    func testIsolatedLaunchesIgnoreOtherConfigurationsAndTerminatedInstancesAreIgnored() {
        for mode in ["--ui-test", "--native-test"] {
            let preferences = suite()
            preferences.set(true, forKey: "hasLaunched02")
            let isolated = delegate(["DockGrove", mode], preferences: preferences)
            isolated.runningApplications = { _ in XCTFail("Isolated test launches do not hand over"); return [CoreOtherInstance()] }
            launch(isolated)
            XCTAssertNotNil(isolated.model)
        }
        XCTAssertEqual(terminated, 0)
        XCTAssertTrue(dockCalls.isEmpty)
        let dead = CoreOtherInstance(); dead.recordedTerminated = true
        let ordinary = delegate()
        ordinary.runningApplications = { _ in [NSRunningApplication.current, dead] }
        launch(ordinary)
        XCTAssertFalse(dead.activated)
        XCTAssertEqual(terminated, 0)
        XCTAssertNotNil(ordinary.model)
    }

    func testReturningFromSystemSettingsRefreshesLoginApprovalForEveryDock() throws {
        let delegate = delegate(["DockGrove", "--ui-test"])
        launch(delegate)
        delegate.workspace.add()
        let extra = try XCTUnwrap(delegate.workspace.docks.first)
        let utilities = [delegate.model.toolkit.utilities, extra.model.toolkit.utilities]
        var phase = 0
        for utility in utilities {
            utility.loginStatus = { phase == 0 ? .requiresApproval : phase == 1 ? .enabled : .notRegistered }
            utility.setLoginItem = { _ in XCTFail("Refreshing the displayed login status must not change startup registration") }
        }
        let active = Notification(name: NSApplication.didBecomeActiveNotification)
        delegate.applicationDidBecomeActive(active)
        for utility in utilities {
            XCTAssertFalse(utility.loginEnabled)
            XCTAssertTrue(utility.status?.hasPrefix("Approve DockGrove") == true)
        }
        phase = 1
        delegate.applicationDidBecomeActive(active)
        for utility in utilities { XCTAssertTrue(utility.loginEnabled); XCTAssertNil(utility.status) }
        phase = 2
        for utility in utilities { utility.status = "Unrelated utility message" }
        delegate.applicationDidBecomeActive(active)
        for utility in utilities {
            XCTAssertFalse(utility.loginEnabled)
            XCTAssertEqual(utility.status, "Unrelated utility message")
        }
    }

    func testVisibilityPollingFollowsTheLastEnabledDock() async throws {
        let defaults = suite()
        defaults.set(false, forKey: "dockVisible")
        let app = delegate(["DockGrove", "--ui-test"], preferences: defaults)
        var reads = 0
        app.windowList = { reads += 1; return [] }
        launch(app)
        XCTAssertNil(app.visibilityTimer)
        XCTAssertEqual(reads, 0)
        app.workspace.add()
        let extra = try XCTUnwrap(app.workspace.docks.first)
        suites.append(app.workspace.prefix + extra.id)
        let resumed = await coreAppWait { app.visibilityTimer?.isValid == true }
        XCTAssertTrue(resumed)
        XCTAssertGreaterThan(reads, 0)
        app.workspace.remove(extra.id)
        let stopped = await coreAppWait { app.visibilityTimer == nil }
        XCTAssertTrue(stopped)
        let hiddenReads = reads
        await coreSleep(0.45)
        XCTAssertEqual(reads, hiddenReads)
        app.model.setShown(true)
        XCTAssertTrue(app.visibilityTimer?.isValid == true)
        XCTAssertGreaterThan(reads, hiddenReads)
    }

    func testRemovingExtraDockClosesAndReleasesAppLauncher() throws {
        let delegate = delegate(["DockGrove", "--ui-test"])
        launch(delegate)
        delegate.workspace.add()
        let extra = try XCTUnwrap(delegate.workspace.docks.first)
        let launcher = AppsLauncher.shared
        defer { launcher.close(immediately: true) }
        extra.model.showAppLauncher()
        let controls = try XCTUnwrap(launcher.panel)
        XCTAssertNotNil(controls.contentView)
        XCTAssertTrue(controls.isVisible)
        let name = extra.model.defaults.string(forKey: "dockName")
        delegate.workspace.remove(extra.id)
        XCTAssertFalse(controls.isVisible)
        XCTAssertNil(launcher.panel)
        XCTAssertEqual(extra.model.defaults.string(forKey: "dockName"), name, "Removal retains the user's scoped preferences")
        suites.append(delegate.workspace.prefix + extra.id)
    }

    func testNativeTestLaunchMode() async {
        let delegate = delegate(["DockGrove", "--native-test", "/tmp/core-native.json"])
        var ran: URL?
        delegate.nativeTestRunner = { _, url in ran = url }
        launch(delegate)
        await coreAppWait { ran != nil }
        XCTAssertEqual(ran?.path, "/tmp/core-native.json", "native test runner receives the output path")
        XCTAssertTrue(dockCalls.isEmpty, "test modes never touch the Dock")
        XCTAssertFalse(delegate.settings.isVisible, "native tests don't open Settings")
        XCTAssertFalse(delegate.model.defaults.bool(forKey: "hasLaunched02"), "native tests don't record first launch")
    }

    func testHelpMenuFindsTheRunningCopyAndShowsNativeAbout() async throws {
        let app = delegate()
        launch(app)
        let menu = try XCTUnwrap(app.status.menu?.item(withTitle: "Help")?.submenu)
        let appMenu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        XCTAssertEqual(appMenu.items.first?.action, #selector(AppDelegate.showAbout))
        XCTAssertEqual(NSApp.helpMenu?.item(withTitle: "DockGrove Help")?.keyEquivalent, "?")

        let previous = DockSystemEffect.handler
        var support: URL?
        var revealed: [URL] = []
        DockSystemEffect.handler = { effect in
            switch effect {
            case let .open(url): support = url
            case let .reveal(urls): revealed = urls
            default: XCTFail("Unexpected help action")
            }
        }
        defer { DockSystemEffect.handler = previous }
        func choose(_ title: String) throws {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            menu.performActionForItem(at: menu.index(of: item))
        }
        try choose("DockGrove Help")
        XCTAssertEqual(support?.absoluteString, "https://dockgrove.com/support")
        try choose("Show Running Copy in Finder")
        XCTAssertEqual(revealed, [Bundle.main.bundleURL])

        let visible = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        func newlyOpened() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && !visible.contains($0.windowNumber) }
        }
        try choose("About DockGrove")
        _ = await coreAppWait(2) { newlyOpened() != nil }
        let panel = try XCTUnwrap(newlyOpened(), "The status menu should open the system About window")
        defer { panel.orderOut(nil) }
        func text(in view: NSView) -> [String] {
            let value = (view as? NSTextField)?.stringValue ?? (view as? NSTextView)?.string
            return [value].compactMap { $0 } + view.subviews.flatMap(text(in:))
        }
        let content = text(in: try XCTUnwrap(panel.contentView)).joined(separator: " ")
        for key in ["CFBundleDisplayName", "CFBundleShortVersionString", "CFBundleVersion"] {
            let value = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: key) as? String)
            XCTAssertTrue(content.contains(value), "About should show \(key) from this copy. Saw \(content)")
        }
        try choose("About DockGrove")
        XCTAssertTrue(newlyOpened() === panel, "About reuses the same window")
    }

    func testLaunchLifecycleAndActions() async throws {
        let preferences = suite()
        preferences.set(true, forKey: "replacementEnabled")
        SystemDock.store.set(Data("corrupt".utf8), forKey: DockRestoration.key)
        let delegate = delegate(preferences: preferences)
        delegate.purchasesEnabled = true
        launch(delegate)
        let model = try XCTUnwrap(delegate.model, "launch creates the model")
        XCTAssertEqual(model.systemError, nil, "replacement is re-applied after the failed restore")
        XCTAssertTrue(model.replacingDock, "saved replacement preference is re-applied at launch")
        SystemDock.store.removeObject(forKey: DockRestoration.key)
        XCTAssertTrue(preferences.bool(forKey: "hasLaunched02"), "first launch records hasLaunched02")
        XCTAssertEqual(delegate.status.menu?.items.filter { $0.target === delegate }.compactMap(\.action), [
            #selector(AppDelegate.focusDock(_:)), #selector(AppDelegate.showSettings),
            #selector(AppDelegate.toggleHiding), #selector(AppDelegate.toggleVisibility),
            #selector(AppDelegate.refresh), #selector(AppDelegate.restore), #selector(AppDelegate.quit)
        ])
        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false), "reopen is handled")
        delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        let loaded = await coreAppWait { PurchaseManager.shared.hasLoadedEntitlements }
        XCTAssertTrue(loaded, "becoming active refreshes entitlements")

        // Model callbacks wired at launch.
        model.settingsAction?(); model.closeSettingsAction?()
        model.manageDocksAction?(); model.manageDocksAction?()
        XCTAssertNotNil(delegate.workspaceWindow, "manage docks opens the workspace window")
        model.visibilityAction?()
        let screen = try XCTUnwrap(NSScreen.screens.first, "a display is attached")
        _ = model.toolkit.windows.usableFrameProvider?(screen)
        model.changeDockAction?(false)
        XCTAssertFalse(model.replacingDock, "changeDockAction(false) restores Apple's Dock")

        // Extra docks are configured by the workspace.
        delegate.workspace.add()
        let dock = try XCTUnwrap(delegate.workspace.docks.first, "workspace.add creates an extra dock")
        dock.model.manageDocksAction?()
        dock.model.visibilityAction?()
        var restorePrompts: [String] = []
        delegate.runAlert = { restorePrompts.append($0.messageText); return .alertSecondButtonReturn }
        dock.model.restoreAppleDockAction?()
        XCTAssertEqual(restorePrompts, ["Restore Apple’s Dock?"], "an extra dock's Restore Apple Dock reaches the app's confirmation")
        _ = dock.model.toolkit.windows.usableFrameProvider?(screen)
        dock.model.objectWillChange.send()
        dock.model.toolkit.objectWillChange.send()
        model.objectWillChange.send()
        model.toolkit.objectWillChange.send(); model.toolkit.utilities.objectWillChange.send(); model.toolkit.github.objectWillChange.send()
        delegate.visibilityTimer?.fire()
        await coreSleep(0.25)
        XCTAssertGreaterThan(delegate.usableFrame(screen).width, 0, "usable frame has width")

        // Visibility: overlapping windows, hidden dock, sessions and spaces. Window owners,
        // the window list and the frontmost app are all fakes; no real window state is read.
        let pid: pid_t = 999_999
        let owner = CoreOtherInstance()
        delegate.windowOwner = { $0 == pid ? owner : nil }
        let rect = screen.frame
        delegate.windowList = { [
            [kCGWindowOwnerPID as String: getpid(), kCGWindowLayer as String: 0],
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0,
             kCGWindowBounds as String: CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height).dictionaryRepresentation],
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0,
             kCGWindowBounds as String: CGRect(x: rect.minX, y: 0, width: 10, height: 10).dictionaryRepresentation],
        ] }
        delegate.frontmostPID = { pid }
        model.toolkit.autoHide = true
        delegate.checkAutoHide()
        model.toolkit.autoHide = false
        model.toolkit.hideOnOverlap = true
        delegate.checkAutoHide()
        model.toolkit.hideOnOverlap = false
        delegate.checkAutoHide()
        XCTAssertFalse(delegate.panel.isVisible, "a full-screen frontmost window suppresses the dock")
        delegate.frontmostPID = { nil }
        var directVisibility = DockVisibility()
        delegate.check(delegate.panel, model: model, visibility: &directVisibility)
        XCTAssertTrue(delegate.panel.isVisible, "direct visibility checks fetch their own window snapshot")
        delegate.checkAutoHide()
        XCTAssertTrue(delegate.panel.isVisible, "dock shows once nothing is full screen")
        delegate.toggleVisibility()
        XCTAssertFalse(delegate.panel.isVisible, "toggling hides the dock")
        delegate.toggleVisibility()
        var snapshotReads = 0
        delegate.windowList = { snapshotReads += 1; return [] }
        model.setShown(false)
        dock.model.setShown(false)
        XCTAssertNil(delegate.visibilityTimer)
        snapshotReads = 0
        for _ in 0..<5 { delegate.checkAutoHide() }
        XCTAssertEqual(snapshotReads, 0, "Manually hidden Docks do not need window snapshots")
        dock.model.setShown(true)
        XCTAssertTrue(delegate.visibilityTimer?.isValid == true)
        XCTAssertEqual(snapshotReads, 1, "A visible secondary Dock still checks for overlap and full screen")
        delegate.toggleVisibility()
        XCTAssertEqual(snapshotReads, 2, "Showing the primary Dock shares one snapshot with other Docks")
        delegate.toggleHiding()
        XCTAssertEqual(snapshotReads, 3, "The hiding shortcut performs one visibility update")
        snapshotReads = 0
        delegate.sessionResigned()
        XCTAssertNil(delegate.visibilityTimer)
        delegate.checkAutoHide()
        XCTAssertEqual(snapshotReads, 0, "locked sessions do not inspect windows")
        delegate.screenSlept()
        delegate.sessionBecameActive()
        delegate.checkAutoHide()
        XCTAssertEqual(snapshotReads, 0, "sleeping displays do not inspect windows")
        delegate.screenWoke()
        XCTAssertTrue(delegate.visibilityTimer?.isValid == true)
        delegate.checkAutoHide()
        XCTAssertGreaterThan(snapshotReads, 0, "window inspection resumes after wake")
        delegate.spaceChanged()
        delegate.refresh()

        // Paths taken before the workspace exists.
        let workspace = delegate.workspace
        delegate.workspace = nil
        delegate.layoutDock(); delegate.checkAutoHide(); delegate.spaceChanged()
        _ = delegate.usableFrame(screen)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        delegate.workspace = workspace

        // Replacement: success, failure and the licensing kill switch.
        delegate.setReplacement(true)
        XCTAssertTrue(model.replacingDock, "setReplacement(true) replaces the Dock")
        XCTAssertEqual(model.effectiveEdge, "Bottom", "replacement pins the dock to the bottom")
        await coreSleep(0.9) // lets the delayed re-layout run; nothing asserts on it
        dockFailures = true
        delegate.setReplacement(false)
        XCTAssertEqual(model.systemError, "Could not change Apple's Dock setting. Your saved original setting is retained for recovery.", "restore failure is reported")
        dockFailures = false
        delegate.featuresAllowed = { _ in false }
        delegate.setReplacement(true)
        XCTAssertEqual(model.systemError, "Activate DockGrove before using Dock replacement.", "replacement requires activation")
        delegate.showDocks()
        delegate.setReplacement(false)
        delegate.featuresAllowed = { _ in true }
        delegate.setReplacement(true)
        XCTAssertTrue(model.replacingDock, "replacement re-enabled before the license kill switch")
        delegate.featuresAllowed = { _ in false }
        LicenseManager.shared.objectWillChange.send()
        let released = await coreAppWait { !model.replacingDock }
        XCTAssertTrue(released, "losing the license restores Apple's Dock")
        // Second change while already restored: exercises the not-replacing path of the sink.
        let restores = dockCalls.count
        LicenseManager.shared.objectWillChange.send()
        await coreAppWait(2) { false }
        XCTAssertEqual(dockCalls.count, restores, "no Dock change when already restored")
        delegate.restore()
        delegate.quit()
        XCTAssertEqual(terminated, 1, "quit terminates through the seam")

        // Termination restores Apple's Dock, retrying through an alert when it fails.
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow, "clean restore terminates")
        let journal = try JSONEncoder().encode(["autohide": DockPreference(type: "missing", value: ""), "autohide-delay": DockPreference(type: "missing", value: "")])
        SystemDock.store.set(journal, forKey: DockRestoration.key)
        dockFailures = true
        delegate.runAlert = { _ in .alertSecondButtonReturn }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow, "Quit anyway terminates")
        delegate.runAlert = { _ in .alertFirstButtonReturn }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel, "failed retry cancels")
        delegate.runAlert = { [unowned self] _ in self.dockFailures = false; return .alertFirstButtonReturn }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow, "successful retry terminates")
        let testingDelegate = self.delegate(["DockGrove", "--ui-test"])
        launch(testingDelegate)
        XCTAssertEqual(testingDelegate.applicationShouldTerminate(NSApplication.shared), .terminateNow, "UI-test mode skips Dock restore")
    }

    func testTryingReplacementKeepsTheCompanionPositionAcrossRestoreAndRelaunch() throws {
        let preferences = suite()
        let app = delegate(preferences: preferences)
        app.featuresAllowed = { _ in true }
        launch(app)
        app.visibilityTimer?.invalidate()
        let dock = try XCTUnwrap(app.model)
        let panel = try XCTUnwrap(app.panel)
        dock.toolkit.autoHide = false
        dock.toolkit.hideOnOverlap = false
        dock.elevation = 0.65
        let appearance = SettingsHarness(StudioAppearance(model: dock, pane: .position), width: 800, height: 850)
        defer { appearance.close() }
        let behavior = SettingsHarness(StudioBehavior(model: dock), width: 800, height: 1100)
        defer { behavior.close() }
        func edgeControl() throws -> NSSegmentedControl {
            try XCTUnwrap(appearance.segments().first { $0.label(forSegment: 0) == "Bottom" })
        }

        for (index, edge) in [(1, "Top"), (2, "Floating")] {
            appearance.select(index, in: try edgeControl())
            app.layout(panel, model: dock)
            let originalFrame = panel.frame
            behavior.press("Use DockGrove as my Dock")
            appearance.settle()
            XCTAssertTrue(dock.replacingDock)
            XCTAssertEqual(dock.effectiveEdge, "Bottom")
            XCTAssertLessThan(panel.frame.midY, originalFrame.midY)
            XCTAssertEqual(try edgeControl().selectedSegment, 0)
            XCTAssertFalse(try edgeControl().isEnabled)
            dock.edgeSelection.wrappedValue = "Bottom"
            XCTAssertEqual(preferences.string(forKey: "edge"), edge, "Trying replacement must keep the companion preference")
            if edge == "Top" {
                behavior.press("Use DockGrove as my Dock")
            } else {
                app.runAlert = { _ in .alertFirstButtonReturn }
                behavior.press("Restore Apple Dock…")
            }
            appearance.settle()
            XCTAssertFalse(dock.replacingDock)
            XCTAssertEqual(dock.effectiveEdge, edge)
            XCTAssertEqual(try edgeControl().selectedSegment, index)
            XCTAssertTrue(try edgeControl().isEnabled)
            XCTAssertEqual(panel.frame, originalFrame)
        }

        dock.toolkit.edge = "Top"
        dock.changeDockAction?(true)
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateNow)
        let reopened = delegate(preferences: preferences)
        reopened.featuresAllowed = { _ in true }
        launch(reopened)
        reopened.visibilityTimer?.invalidate()
        let reopenedDock = try XCTUnwrap(reopened.model)
        XCTAssertTrue(reopenedDock.replacingDock)
        XCTAssertEqual(reopenedDock.effectiveEdge, "Bottom")
        reopenedDock.changeDockAction?(false)
        XCTAssertEqual(reopenedDock.effectiveEdge, "Top")
    }

    func testRestoreAppleDockIsReachableWhenNotReplacing() throws {
        let delegate = delegate()
        var alerts: [String] = []
        var answer = NSApplication.ModalResponse.alertSecondButtonReturn
        delegate.runAlert = { alerts.append($0.messageText); return answer }
        launch(delegate)
        let model = try XCTUnwrap(delegate.model)
        XCTAssertFalse(model.replacingDock)
        XCTAssertFalse(model.canRestoreAppleDock, "nothing saved and the Dock is untouched")

        // Originals saved by an earlier run (e.g. a crash) make restore available while not replacing.
        let journal = try JSONEncoder().encode(["autohide": DockPreference(type: "boolean", value: "0"), "autohide-delay": DockPreference(type: "float", value: "0.5")])
        SystemDock.store.set(journal, forKey: DockRestoration.key)
        delegate.refreshAppleDockState()
        XCTAssertTrue(model.canRestoreAppleDock)

        // The settings button / bar menu confirm first; Cancel leaves everything alone.
        dockCalls = []
        model.restoreAppleDockAction?()
        XCTAssertEqual(alerts, ["Restore Apple’s Dock?"])
        XCTAssertTrue(dockCalls.isEmpty, "cancel never touches the Dock")
        XCTAssertNotNil(SystemDock.store.data(forKey: DockRestoration.key))
        answer = .alertFirstButtonReturn
        model.restoreAppleDockAction?()
        XCTAssertTrue(dockCalls.contains(["/usr/bin/defaults", "write", "com.apple.dock", "autohide", "-bool", "false"]), "\(dockCalls)")
        XCTAssertTrue(dockCalls.contains(["/usr/bin/defaults", "write", "com.apple.dock", "autohide-delay", "-float", "0.5"]))
        XCTAssertTrue(dockCalls.contains(["/usr/bin/killall", "Dock"]))
        XCTAssertNil(SystemDock.store.data(forKey: DockRestoration.key))
        XCTAssertFalse(model.canRestoreAppleDock)

        // The status-menu item restores without a confirmation, even when not replacing.
        let item = try XCTUnwrap(delegate.status.menu?.items.first { $0.title == "Restore Apple Dock" })
        SystemDock.store.set(journal, forKey: DockRestoration.key)
        alerts = []; dockCalls = []
        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        XCTAssertTrue(dockCalls.contains(["/usr/bin/killall", "Dock"]))
        XCTAssertTrue(alerts.isEmpty)
        XCTAssertNil(SystemDock.store.data(forKey: DockRestoration.key))

        // A failed restore says so and keeps the originals for another try.
        SystemDock.store.set(journal, forKey: DockRestoration.key)
        dockFailures = true
        delegate.restore()
        XCTAssertEqual(alerts, ["Apple Dock could not be restored"])
        XCTAssertNotNil(SystemDock.store.data(forKey: DockRestoration.key))
        XCTAssertTrue(model.canRestoreAppleDock)
        dockFailures = false
        SystemDock.store.removeObject(forKey: DockRestoration.key)
    }

    func testDefaultAlertRunsModally() {
        let alert = NSAlert()
        alert.addButton(withTitle: "Retry"); alert.addButton(withTitle: "Quit anyway")
        RunLoop.main.perform(inModes: [.modalPanel, .default, .common]) { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
        XCTAssertEqual(AppDelegate().runAlert(alert), .alertSecondButtonReturn, "default alert runner returns the modal response")
    }

    func testFrameProvidersOutliveTheDelegate() async throws {
        var delegate: AppDelegate? = AppDelegate(arguments: ["DockGrove", "--native-test"], preferences: suite())
        delegate?.nativeTestRunner = { _, _ in }
        delegate.map(launch)
        delegate?.workspace.add()
        let model = try XCTUnwrap(delegate?.model, "launch creates the model")
        let dock = try XCTUnwrap(delegate?.workspace.docks.first, "extra dock created")
        await coreSleep(0.1)
        if let delegate {
            delegate.visibilityTimer?.invalidate(); delegate.snapper?.cancel()
            delegate.settings.close(); delegate.panel.close(); dock.panel.close(); dock.settings.close()
            suites.append(delegate.workspace.prefix + dock.id)
            NSStatusBar.system.removeStatusItem(delegate.status)
        }
        weak var released = delegate
        delegate = nil
        await coreAppWait { released == nil }
        let screen = try XCTUnwrap(NSScreen.screens.first, "a display is attached")
        if released == nil {
            XCTAssertGreaterThan(model.toolkit.windows.usableFrameProvider?(screen).width ?? 0, 0, "main provider falls back without the delegate")
            XCTAssertGreaterThan(dock.model.toolkit.windows.usableFrameProvider?(screen).width ?? 0, 0, "extra dock provider falls back without the delegate")
        } else {
            XCTFail("AppDelegate leaked after launch")
        }
    }
}
