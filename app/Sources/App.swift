import AppKit
import SwiftUI
import Combine

/// The array, or empty when absent (written without `??` so every path is a plain statement).
private func orEmpty<Element>(_ values: [Element]?) -> [Element] { if let values { return values }; return [] }
/// Top edge of the primary display, the origin for top-left (CG/Accessibility) coordinates.
func primaryScreenTop(_ screens: [NSScreen] = NSScreen.screens) -> CGFloat { guard let first = screens.first else { return 0 }; return first.frame.maxY }

/// Presents the native Dock menu; tests can substitute a recorder for individual actions.
enum DockContextMenu {
    static var present: @MainActor (NSMenu, NSEvent, NSView) -> Void = { menu, event, view in NSMenu.popUpContextMenu(menu, with: event, for: view) }
    /// How long a press on an app tile is held before its menu opens, as in the Mac Dock.
    static var holdDelay: TimeInterval = 0.5
}

/// The Dock's window. SwiftUI reads mouse input through the window's gesture recognizers,
/// which run inside `sendEvent` before any view sees the event. Left to them, a secondary click
/// on a tile that had been clicked before was taken by the tile's Button, launching the app
/// instead of showing its menu, and the bar's rim (the glass background) offered no menu at all.
/// A Dock window therefore opens its menus here, from right-click, control-click or a held
/// press on an app tile, and keeps the rest of that press away from SwiftUI.
class DockPanel: NSPanel {
    private var lastPlacement: (requested: NSRect, applied: NSRect, screen: NSScreen, scale: CGFloat)?

    func applyDockFrame(_ requested: NSRect, on screen: NSScreen) {
        let scale = screen.backingScaleFactor
        // AppKit can round a fractional window frame. Retain the actual result so
        // identical layout passes are cheap, and still correct a window moved by macOS.
        if let lastPlacement, lastPlacement.requested == requested, lastPlacement.applied == frame,
           lastPlacement.screen === screen, lastPlacement.scale == scale { return }

        setFrame(requested, display: true)
        lastPlacement = (requested, frame, screen, scale)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    weak var pageScrollSurface: DockPageScrollView?
    private var holdTimer: Timer?
    private var holdStart: NSEvent?
    /// The button whose press opened a menu; its drags and release never reach SwiftUI.
    private var swallowing: NSEvent.EventType?
    private weak var previousKeyWindow: NSWindow?
    // Sonoma predates AppKit’s configurable keyboard shortcut for context menus.
    var systemProvidesMenuShortcut = NSView.instancesRespond(to: NSSelectorFromString("showContextMenuForSelection:"))

    private var dock: NSHostingView<DockView>? { contentView as? NSHostingView<DockView> }

    func focusForKeyboard() {
        if NSApp.isActive, NSApp.keyWindow !== self { previousKeyWindow = NSApp.keyWindow }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(nil) // The panel handles navigation until a tile or its child window takes over.
    }

    override func resignKey() {
        super.resignKey()
        stopKeyboardNavigation()
    }

    override func orderOut(_ sender: Any?) {
        pageScrollSurface?.cancelGesture()
        stopKeyboardNavigation()
        super.orderOut(sender)
    }

    private func stopKeyboardNavigation() {
        if let keys = dock?.rootView.model.keyboard, keys.active { keys.end() }
        previousKeyWindow = nil
    }

    private func handleDockKey(_ event: NSEvent, dock: NSHostingView<DockView>) -> Bool {
        let model = dock.rootView.model, keys = model.keyboard
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        guard keys.active else { return false }
        if !systemProvidesMenuShortcut, modifiers == .control, event.keyCode == 36 {
            return showFocusedTileMenu()
        }
        if modifiers == .option && (event.keyCode == 123 || event.keyCode == 124) {
            if let feedback = keys.reorderSelection(earlier: event.keyCode == 123, in: model) {
                NSAccessibility.post(element: self, notification: .announcementRequested,
                                     userInfo: [.announcement: feedback, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
            return true
        }
        guard modifiers.isEmpty || (modifiers == .shift && event.keyCode == 48) else { return false }
        switch event.keyCode {
        case 123: keys.move(-1)
        case 124: keys.move(1)
        case 48: keys.move(modifiers.contains(.shift) ? -1 : 1)
        case 53:
            let previous = previousKeyWindow
            orderOut(nil)
            model.visibilityAction?() // A permanently shown Dock returns without taking key focus.
            if let previous, NSApp.isActive, previous.isVisible { previous.makeKey() }
        case 36, 76, 49:
            guard let id = keys.selection else { return true }
            // App launches and the playroom have their own windows. Only actions that
            // present from a tile need to wait for its page to finish mounting.
            let independent = id.hasPrefix("dock:") || id.hasPrefix("app:") || id == ToolKind.pet.rawValue
            keys.activate(id, mounted: independent || model.tileFrames[id] != nil) { [weak self, weak dock] in
                if let self, let dock { openSelection(id, in: dock) }
            }
        default: return false
        }
        return true
    }

    private func openSelection(_ id: String, in dock: NSHostingView<DockView>) {
        let model = dock.rootView.model
        stopKeyboardNavigation()
        if id == "add" || id == "clock" {
            openTileMenu(id, in: dock)
        } else {
            model.keyboard.open.send(id)
        }
    }

    @available(macOS 15.0, *)
    override func showContextMenuForSelection(_ sender: Any?) {
        if !showFocusedTileMenu() {
            _ = nextResponder?.tryToPerform(#selector(NSResponder.showContextMenuForSelection(_:)), with: sender)
        }
    }

    /// The panel is the first responder during keyboard navigation. Its selection is
    /// the highlighted tile, which can occupy a different page from the mouse pointer.
    private func showFocusedTileMenu() -> Bool {
        guard let dock else { return false }
        let model = dock.rootView.model, keys = model.keyboard
        guard keys.active, let id = keys.selection, !id.hasPrefix("dock:") else { return false }
        keys.activate(id, mounted: model.tileFrames[id] != nil) { [weak self, weak dock] in
            if let self, let dock { openTileMenu(id, in: dock) }
        }
        return true
    }

    private func openTileMenu(_ id: String, in dock: NSHostingView<DockView>) {
        guard let frame = dock.rootView.model.tileFrames[id] else { return }
        let point = dock.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
        _ = openMenu(at: point, in: dock, keyboard: true)
    }

    override func sendEvent(_ event: NSEvent) {
        guard let dock else { return super.sendEvent(event) }
        switch event.type {
        case .scrollWheel:
            if let surface = pageScrollSurface, surface.window === self, surface.handle(event) { stopKeyboardNavigation() }
            else { super.sendEvent(event) }
        case .keyDown:
            if !handleDockKey(event, dock: dock) { super.sendEvent(event) }
        case .rightMouseDown, .leftMouseDown:
            stopKeyboardNavigation()
            cancelHold(); swallowing = nil
            let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            if secondary, openMenu(at: event.locationInWindow, in: dock) {
                swallowing = event.type == .rightMouseDown ? .rightMouseUp : .leftMouseUp
                return
            }
            super.sendEvent(event)
            if event.type == .leftMouseDown, event.clickCount == 1, onAppTile(event.locationInWindow, in: dock) { startHold(event) }
        case .leftMouseDragged, .rightMouseDragged:
            if swallowing == (event.type == .leftMouseDragged ? .leftMouseUp : .rightMouseUp) { return }
            if let start = holdStart, hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 4 { cancelHold() }
            super.sendEvent(event)
        case .leftMouseUp, .rightMouseUp:
            if event.type == .leftMouseUp { cancelHold() }
            if swallowing == event.type { swallowing = nil; return }
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }

    /// Asks SwiftUI for the menu at `point` and shows it; false where there is none, or where an
    /// AppKit control (a text field in a widget, say) owns its own menu.
    func openMenu(at point: CGPoint, in dock: NSHostingView<DockView>, keyboard: Bool = false) -> Bool {
        if !keyboard, let frame = dock.superview, var view = frame.hitTest(frame.convert(point, from: nil)) {
            while view !== dock {
                if view is NSText || view is NSControl { return false }
                guard let parent = view.superview else { break }
                view = parent
            }
        }
        guard let secondary = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let menu = dock.menu(for: secondary) else { return false }
        DockContextMenu.present(menu, secondary, dock)
        return true
    }
    private func onAppTile(_ point: CGPoint, in dock: NSHostingView<DockView>) -> Bool {
        // SwiftUI's global space is the hosting view's flipped coordinate space.
        let local = dock.convert(point, from: nil)
        return dock.rootView.model.tileFrames.contains { $0.key.hasPrefix("app:") && $0.value.contains(local) }
    }
    private func startHold(_ event: NSEvent) {
        holdStart = event
        let timer = Timer(timeInterval: DockContextMenu.holdDelay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.holdElapsed() } }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }
    private func cancelHold() { holdTimer?.invalidate(); holdTimer = nil; holdStart = nil }
    private func holdElapsed() {
        guard let start = holdStart, let dock else { return }
        cancelHold()
        // End SwiftUI's pending press away from every control, so the tile's Button never fires.
        if let release = NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
            super.sendEvent(release)
        }
        if openMenu(at: start.locationInWindow, in: dock) { swallowing = .leftMouseUp }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: DockModel!
    var panel: DockPanel!
    var settings: NSWindow!
    var status: NSStatusItem!
    var workspace: DockWorkspace!
    var workspaceWindow: NSWindow?
    var snapper: WindowSnapper?
    private var desktopWidgets: DesktopWidgetWindows?
    var subscriptions = Set<AnyCancellable>()
    var visibilityTimer: Timer?
    var visibility = DockVisibility()
    var sessionActive = true
    var screenAwake = true
    var settlingUntil = Date.distantPast
    let arguments: [String]
    let testing: Bool
    /// Launch collaborators; the defaults are the real system. Tests inject isolated stand-ins.
    let preferences: UserDefaults
    var runningApplications: (String) -> [NSRunningApplication] = NSRunningApplication.runningApplications(withBundleIdentifier:)
    var terminate: (Any?) -> Void = NSApplication.shared.terminate
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    var windowList: () -> [[String: Any]] = { orEmpty(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) }
    var nativeTestRunner: (AppDelegate, URL) -> Void = runNativeTests
    var featuresAllowed: (DockModel) -> Bool = { $0.canUseFeatures }
    var purchasesEnabled = PurchaseConfiguration.enabled
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    var windowOwner: (pid_t) -> NSRunningApplication? = NSRunningApplication.init(processIdentifier:)
    /// System-wide ⌥⌘D; inert in test launches, and tests inject a fake before launching.
    var hotKeys: HotKeyRegistrar
    private let desktopWidgetStore: DesktopWidgetStore?
    init(arguments: [String] = CommandLine.arguments, preferences: UserDefaults? = nil,
         desktopWidgetStore: DesktopWidgetStore? = nil) {
        self.arguments = arguments
        let testing = arguments.contains("--ui-test") || arguments.contains("--native-test")
        self.testing = testing
        self.preferences = preferences ?? (testing ? UserDefaults(suiteName: "DockGroveUITests")! : .standard)
        self.desktopWidgetStore = desktopWidgetStore ?? (testing || TestEnvironment.isXCTest ? nil : .shared)
        hotKeys = testing || TestEnvironment.isXCTest ? InertHotKeyRegistrar() : CarbonHotKeyRegistrar()
        super.init()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.toolkit.utilities.refreshLoginStatus()
        for dock in orEmpty(workspace?.docks) { dock.model.toolkit.utilities.refreshLoginStatus() }
        if purchasesEnabled { Task { await PurchaseManager.shared.refreshEntitlements() } }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(); return true
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if !testing {
            // Every shipping configuration controls the same Apple Dock preferences.
            // Hand over before restoring or writing them, even across bundle IDs.
            for identifier in ["com.dylan.wavedock", "com.dylan.wavedock.development", "com.dylan.wavedock.commercial-qa"] {
                if let existing = runningApplications(identifier).first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
                    existing.activate(options: []); terminate(nil); return
                }
            }
        }
        NSApp.setActivationPolicy(.accessory)
        let mainMenu = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
        appMenu.addItem(withTitle: "About DockGrove", action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self; appMenu.addItem(settingsItem)
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit DockGrove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; mainMenu.addItem(appItem)
        let editItem = NSMenuItem(), editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z"); redo.keyEquivalentModifierMask = [.command, .shift]; editMenu.addItem(redo)
        editMenu.addItem(.separator())
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editItem.submenu = editMenu; mainMenu.addItem(editItem)
        let windowItem = NSMenuItem(), windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu; mainMenu.addItem(windowItem)
        let appHelp = helpMenuItem(forStatusBar: false)
        mainMenu.addItem(appHelp)
        NSApp.mainMenu = mainMenu; NSApp.windowsMenu = windowMenu; NSApp.helpMenu = appHelp.submenu
        if purchasesEnabled { Task { await PurchaseManager.shared.load() } }
        model = DockModel(defaults: preferences)
        if let desktopWidgetStore {
            desktopWidgets = DesktopWidgetWindows()
            desktopWidgets?.moveWidget = { [weak desktopWidgetStore] id, frame, screen in
                guard let desktopWidgetStore, let index = desktopWidgetStore.widgets.firstIndex(where: { $0.id == id }) else { return }
                desktopWidgetStore.widgets[index].place(frame, in: screen.visibleFrame, display: screen.desktopWidgetDisplay)
            }
            desktopWidgets?.editNote = { [weak desktopWidgetStore] id, value in desktopWidgetStore?.setNote(value, for: id) }
            desktopWidgetStore.$widgets.combineLatest(desktopWidgetStore.$editing).sink { [weak self] widgets, editing in
                self?.renderDesktopWidgets(widgets, editing: editing)
            }.store(in: &subscriptions)
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in
                self?.renderDesktopWidgets(desktopWidgetStore.widgets, editing: desktopWidgetStore.editing)
            }.store(in: &subscriptions)
        }
        do { if !testing { try SystemDock.restore() } } catch { model.systemError = "Could not restore the original Dock setting. Use Restore Apple Dock to retry." }
        refreshAppleDockState()
        workspace = DockWorkspace(defaults: model.defaults, testing: testing, launchActivity: model.launchActivity)
        workspace.configure = { [weak self] dock in self?.configureExtra(dock) }
        model.manageDocksAction = { [weak self] in self?.showDocks() }
        model.toolkit.windows.usableFrameProvider = { [weak self] screen in self?.usableFrame(screen) ?? WindowManager.usableFrame(screen:screen,dockHeight:0) }
        model.settingsAction = { [weak self] in self?.showSettings() }
        model.closeSettingsAction = { [weak self] in self?.settings.orderOut(nil) }
        model.changeDockAction = { [weak self] enabled in self?.setReplacement(enabled) }
        model.restoreAppleDockAction = { [weak self] in self?.confirmRestoreAppleDock() }
        model.visibilityAction = { [weak self] in self?.updateVisibility() }
        panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true; panel.level = .floating; panel.isOpaque = false
        panel.backgroundColor = .clear; panel.hasShadow = false; panel.hidesOnDeactivate = false
        // Never join another application's native full-screen Space or Mission Control.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: DockView(model: model))
        settings = StudioWindow.make(for: model, showQuickStart: !model.defaults.bool(forKey: "hasLaunched02"),
                                     visibleFrame: model.selectedScreen?.visibleFrame)
        if let desktopWidgetStore {
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: settings).sink { _ in
                desktopWidgetStore.editing = false
            }.store(in: &subscriptions)
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = BrandIcon.menuImage
        status.button?.setAccessibilityLabel("DockGrove")
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(focusItem(title: "Focus DockGrove", dock: nil))
        for (title, action, key) in [("Settings…", #selector(showSettings), ","), (model.hidingMenuTitle, #selector(toggleHiding), "d"), (model.visibilityMenuTitle, #selector(toggleVisibility), "d"), ("Refresh usage", #selector(refresh), "r"), ("Restore Apple Dock", #selector(restore), "")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
            if action == #selector(toggleHiding) { item.keyEquivalentModifierMask = [.option, .command] }
        }
        menu.addItem(helpMenuItem(forStatusBar: true))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit DockGrove", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        hotKeys.register(.toggleHiding) { [weak self] in self?.toggleHiding() }
        model.objectWillChange.debounce(for: .milliseconds(60), scheduler: RunLoop.main).sink { [weak self] _ in self?.layoutDock() }.store(in: &subscriptions)
        model.toolkit.objectWillChange.debounce(for: .milliseconds(60), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.model.objectWillChange.send()
        }.store(in: &subscriptions)
        model.toolkit.utilities.objectWillChange.debounce(for: .milliseconds(60), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.model.objectWillChange.send()
        }.store(in: &subscriptions)
        model.toolkit.github.objectWillChange.debounce(for: .milliseconds(60), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.model.objectWillChange.send()
        }.store(in: &subscriptions)
        NotificationCenter.default.addObserver(self, selector: #selector(layoutDock), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(sessionResigned), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(sessionBecameActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        if !testing && model.defaults.bool(forKey: "replacementEnabled") { setReplacement(true) }
        LicenseManager.shared.objectWillChange.debounce(for: .milliseconds(100), scheduler: RunLoop.main).sink { [weak self] _ in
            guard let self, !self.featuresAllowed(self.model) else { return }
            if self.model.replacingDock { self.setReplacement(false) }
            self.snapper?.cancel()
            self.model.appPickerWindow?.close(); self.model.companionWindow?.close(); self.model.toolkit.windows.overviewWindow?.close(); self.workspaceWindow?.close(); AppsLauncher.shared.closeEditing()
            for dock in self.workspace.docks { dock.model.appPickerWindow?.close(); dock.model.companionWindow?.close(); dock.model.toolkit.windows.overviewWindow?.close() }
        }.store(in: &subscriptions)
        self.workspace.restore()
        self.workspace.$docks.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.checkAutoHide()
        }.store(in: &subscriptions)
        model.toolkit.startEnabledUsage()
        snapper = WindowSnapper(model: model)
        if !arguments.contains("--native-test") { snapper?.start() }
        layoutDock(); checkAutoHide()
        if !arguments.contains("--native-test") && !model.defaults.bool(forKey: "hasLaunched02") { showSettings(); model.defaults.set(true, forKey: "hasLaunched02") }
        if let i = arguments.firstIndex(of: "--native-test"), arguments.indices.contains(i + 1) {
            DispatchQueue.main.async { self.nativeTestRunner(self, URL(fileURLWithPath: self.arguments[i + 1])) }
        }
    }
    func configureExtra(_ dock: ExtraDock) {
        dock.model.manageDocksAction = { [weak self] in self?.showDocks() }
        dock.model.visibilityAction = { [weak self] in self?.checkAutoHide() }
        // Every settings window's sidebar link reaches the one Apple Dock restore.
        dock.model.restoreAppleDockAction = { [weak self] in self?.confirmRestoreAppleDock() }
        dock.model.toolkit.windows.usableFrameProvider = { [weak self] screen in self?.usableFrame(screen) ?? WindowManager.usableFrame(screen:screen,dockHeight:0) }
        dock.model.objectWillChange.debounce(for:.milliseconds(60),scheduler:RunLoop.main).sink { [weak self, weak dock] _ in guard let dock else { return }; self?.layout(dock.panel, model:dock.model); self?.checkAutoHide() }.store(in:&dock.subscriptions)
        for publisher in [dock.model.toolkit.objectWillChange,dock.model.toolkit.utilities.objectWillChange,dock.model.toolkit.github.objectWillChange] {
            publisher.receive(on:RunLoop.main).sink { [weak dock] _ in dock?.model.objectWillChange.send() }.store(in:&dock.subscriptions)
        }
        layout(dock.panel,model:dock.model)
    }
    func showDocks() {
        guard featuresAllowed(model) else { showSettings(); return }
        if workspaceWindow == nil {
            workspaceWindow = NSWindow(contentRect:NSRect(x:0,y:0,width:540,height:350),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            workspaceWindow?.isReleasedWhenClosed=false; workspaceWindow?.title="Your Docks"
            workspaceWindow?.contentMinSize = NSSize(width: 440, height: 250)
            workspaceWindow?.contentView=NSHostingView(rootView:DockWorkspaceView(workspace:workspace,primary:model)); workspaceWindow?.center()
        }
        workspaceWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
    }
    @objc func layoutDock() {
        guard model != nil, panel != nil else { return }
        layout(panel,model:model)
        for dock in orEmpty(workspace?.docks) { layout(dock.panel,model:dock.model) }
    }
    func layout(_ panel: DockPanel, model: DockModel) {
        guard let screen=model.selectedScreen, let view=panel.contentView else { return }
        view.invalidateIntrinsicContentSize()
        let requested = DockGeometry.frame(size: view.fittingSize, screen: screen.frame, visible: screen.visibleFrame,
                                           edge: model.effectiveEdge, alignment: model.alignment,
                                           elevation: model.elevation, replacing: model.replacingDock)
        panel.applyDockFrame(requested, on: screen)
    }
    func usableFrame(_ screen:NSScreen) -> CGRect {
        var rects:[CGRect]=[]
        if let panel, let model, model.visible && !model.toolkit.autoHide && model.effectiveEdge != "Floating" { rects.append(panel.frame) }
        for dock in orEmpty(workspace?.docks) where dock.model.visible && !dock.model.toolkit.autoHide && dock.model.effectiveEdge != "Floating" { rects.append(dock.panel.frame) }
        let usable=DockGeometry.reserve(screen.visibleFrame,docks:rects)
        return CGRect(x:usable.minX,y:primaryScreenTop()-usable.maxY,width:usable.width,height:usable.height)
    }
    @objc func spaceChanged() { settlingUntil = Date().addingTimeInterval(0.5); panel.orderOut(nil); visibility = DockVisibility(); snapper?.cancel(); for dock in orEmpty(workspace?.docks) { dock.panel.orderOut(nil); dock.visibility=DockVisibility() } }
    @objc func sessionResigned() { sessionActive = false; checkAutoHide() }
    @objc func sessionBecameActive() { sessionActive = true; spaceChanged(); layoutDock(); checkAutoHide() }
    @objc func screenSlept() { screenAwake = false; checkAutoHide() }
    @objc func screenWoke() { screenAwake = true; spaceChanged(); layoutDock(); checkAutoHide() }
    private var visibilityWindowSnapshot: [[String: Any]]?
    func checkAutoHide() {
        guard let panel, let model else { return }
        let secondaryDocks = orEmpty(workspace?.docks)
        // Hidden Docks do not need window snapshots for overlap or full-screen detection.
        let anyDockEnabled = model.visible || secondaryDocks.contains { $0.model.visible }
        let polling = sessionActive && screenAwake && anyDockEnabled
        if polling && visibilityTimer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.checkAutoHide() }
            }
            timer.tolerance = 0.02
            visibilityTimer = timer
        } else if !polling {
            visibilityTimer?.invalidate()
            visibilityTimer = nil
        }
        visibilityWindowSnapshot = polling ? windowList() : []
        defer { visibilityWindowSnapshot = nil }
        check(panel,model:model,visibility:&visibility)
        for dock in secondaryDocks { check(dock.panel,model:dock.model,visibility:&dock.visibility) }
        if !sessionActive || !screenAwake { snapper?.cancel() }
    }
    func check(_ panel:DockPanel,model:DockModel,visibility:inout DockVisibility) {
        guard let screen=model.selectedScreen else { panel.orderOut(nil); return }
        let mouse = pointerLocation()
        let globalTop = primaryScreenTop()
        // CGWindow coordinates use a top-left origin, including on secondary displays.
        func cgRect(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: globalTop - r.maxY, width: r.width, height: r.height) }
        let bounds = cgRect(screen.frame), dock = cgRect(panel.frame)
        let windows = visibilityWindowSnapshot ?? windowList()
        let activePID = frontmostPID()
        var fullscreen = false, overlap = false
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, pid != ProcessInfo.processInfo.processIdentifier,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let data = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: data) else { continue }
            let coversDisplay = pid == activePID && DockVisibility.coversScreen(rect, bounds)
            let coversDock = model.toolkit.hideOnOverlap && !overlap && rect.intersects(dock)
            guard coversDisplay || coversDock,
                  let owner = windowOwner(pid), owner.activationPolicy == .regular, !owner.isHidden else { continue }
            if coversDisplay { fullscreen = true; break }
            overlap = true
        }
        let top = DockVisibility.revealsAtTop(edge: model.toolkit.edge, elevation: model.elevation, replacing: model.replacingDock)
        let show = visibility.visible(now: Date(), enabled: model.visible,
            suppressed: fullscreen || !sessionActive || !screenAwake || Date() < settlingUntil,
            autoHide: model.toolkit.autoHide,
            overlapping: overlap,
            pointerInside: panel.isVisible && DockVisibility.hoverRegion(dock: panel.frame, screen: screen.frame, top: top).contains(mouse),
            pointerAtEdge: DockVisibility.atEdge(mouse, screen: screen.frame, dock: panel.frame, top: top),
            interacting: model.keyboard.active || orEmpty(panel.childWindows).contains(where: { $0.isVisible }))
        panel.ignoresMouseEvents = !show
        if show { if !panel.isVisible { panel.orderFrontRegardless() } }
        else if panel.isVisible || model.keyboard.active { panel.orderOut(nil) }
    }
    @objc func showSettings() { DockSystemEffect.handler(.present(settings)) }
    @objc func toggleVisibility() { model.setShown(!model.visible) }
    /// ⌥⌘D and the status menu's "Turn Hiding On/Off".
    @objc func toggleHiding() { model.toggleHiding() }
    func updateVisibility() { checkAutoHide() }
    @objc func refresh() { model.refreshUsage() }
    /// Status-menu item: works whether or not DockGrove is replacing the Dock right now.
    @objc func restore() {
        setReplacement(false)
        guard let error = model?.systemError, model.appleDockModified else { return }
        let alert = NSAlert(); alert.messageText = "Apple Dock could not be restored"
        alert.informativeText = error + " You can also run DockGrove with --restore-dock, or turn off auto-hide in System Settings > Desktop & Dock."
        _ = runAlert(alert)
    }
    func confirmRestoreAppleDock() {
        let alert = NSAlert(); alert.messageText = "Restore Apple’s Dock?"
        alert.informativeText = "DockGrove stops replacing the Dock, puts back your original Dock settings and relaunches Apple’s Dock."
        alert.addButton(withTitle: "Restore Apple Dock"); alert.addButton(withTitle: "Cancel")
        if runAlert(alert) == .alertFirstButtonReturn { restore() }
    }
    /// Re-reads whether anything is left to restore; test modes never look at the Dock.
    func refreshAppleDockState() { model?.appleDockModified = !testing && SystemDock.needsRestore() }
    private func helpMenuItem(forStatusBar: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        let help = NSMenu(title: "Help")
        help.addItem(withTitle: "DockGrove Help", action: #selector(openSupport), keyEquivalent: forStatusBar ? "" : "?").target = self
        help.addItem(withTitle: "Show Running Copy in Finder", action: #selector(revealRunningCopy), keyEquivalent: "").target = self
        if forStatusBar {
            help.addItem(withTitle: "About DockGrove", action: #selector(showAbout), keyEquivalent: "").target = self
        }
        item.submenu = help
        return item
    }
    @objc func openSupport() {
        DockSystemEffect.handler(.open(URL(string: "https://dockgrove.com/support")!))
    }
    @objc func revealRunningCopy() {
        DockSystemEffect.handler(.reveal([Bundle.main.bundleURL]))
    }
    @objc func showAbout() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        options[.applicationName] = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName")
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
    @objc func quit() { terminate(nil) }
    func setReplacement(_ enabled: Bool) {
        guard !enabled || featuresAllowed(model) else { model.systemError = "Activate DockGrove before using Dock replacement."; return }
        do {
            if !testing { if enabled { try SystemDock.hide() } else { try SystemDock.restore() } }
            model.replacingDock = enabled; model.systemError = nil
            model.defaults.set(enabled, forKey: "replacementEnabled")
            layoutDock(); checkAutoHide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.layoutDock() }
        } catch { model.systemError = "Could not change Apple's Dock setting. Your saved original setting is retained for recovery." }
        refreshAppleDockState()
    }
    private func renderDesktopWidgets(_ widgets: [DesktopWidget], editing: Bool) {
        desktopWidgets?.update(widgets, on: NSScreen.screens.first, editing: editing)
    }
    func applicationWillTerminate(_ notification: Notification) {
        desktopWidgets?.update([], on: nil)
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        hotKeys.unregisterAll()
        model?.codexSignIn.cancel()
        model?.toolkit.claudeCodeUsage.signIn.cancel()
        for dock in orEmpty(workspace?.docks) {
            dock.model.codexSignIn.cancel()
            dock.model.toolkit.claudeCodeUsage.signIn.cancel()
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model != nil else { return .terminateNow }
        do { if !testing { try SystemDock.restore() }; return .terminateNow }
        catch {
            let alert = NSAlert(); alert.messageText = "Apple Dock could not be restored"
            alert.informativeText = "You can retry, or quit and turn off auto-hide in System Settings > Desktop & Dock. The original setting stays saved for the next DockGrove launch."
            alert.addButton(withTitle: "Retry"); alert.addButton(withTitle: "Quit anyway")
            if runAlert(alert) == .alertFirstButtonReturn { do { try SystemDock.restore(); return .terminateNow } catch { return .terminateCancel } }; return .terminateNow
        }
    }
}

extension AppDelegate: NSMenuItemValidation, NSMenuDelegate {
    private func focusItem(title: String, dock: ExtraDock?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(focusDock(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = dock?.id
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === status?.menu, let entry = menu.items.first else { return }
        guard !workspace.docks.isEmpty else { entry.submenu = nil; return }
        let choices = NSMenu(title: entry.title)
        let docks: [ExtraDock?] = [nil] + workspace.docks
        let names = docks.map { ($0?.model ?? model).dockName.trimmingCharacters(in: .whitespacesAndNewlines) }
        for (index, dock) in docks.enumerated() {
            let position = index == 0 ? "Primary Dock" : "Dock \(index + 1)"
            let name = names[index]
            let title: String
            if name.isEmpty { title = position }
            else if names.filter({ $0.caseInsensitiveCompare(name) == .orderedSame }).count > 1 { title = "\(name) (\(position))" }
            else { title = name }
            choices.addItem(focusItem(title: title, dock: dock))
        }
        entry.submenu = choices
    }

    private func focusDestination(_ item: NSMenuItem) -> (DockModel, DockPanel)? {
        guard let id = item.representedObject as? String else { return (model, panel) }
        guard let dock = workspace.docks.first(where: { $0.id == id }) else { return nil }
        return (dock.model, dock.panel)
    }

    @objc func focusDock(_ sender: NSMenuItem) {
        guard let (model, panel) = focusDestination(sender), model.visible else { return }
        model.keyboard.begin()
        checkAutoHide()
        if panel.isVisible, model.keyboard.active { panel.focusForKeyboard() }
    }

    /// Keeps the status menu's hiding and visibility titles current each time it opens.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(focusDock(_:)) {
            if item.submenu != nil { return true }
            guard let (dock, _) = focusDestination(item) else { return false }
            return dock.visible && dock.selectedScreen != nil
        }
        if item.action == #selector(toggleHiding) { item.title = model.hidingMenuTitle }
        if item.action == #selector(toggleVisibility) { item.title = model.visibilityMenuTitle }
        return true
    }
}

@main struct DockGroveMain {
    @MainActor static func main() {
        // Hosted XCTest runs need a run loop but never the Dock, menu bar item or system changes.
        if TestEnvironment.isXCTest { NSApplication.shared.run(); return }
        if CommandLine.arguments.contains("--claude-statusline") { exit(LocalAIStore.capture(.claude, then: LocalAIStore.chainedCommand(CommandLine.arguments))) }
        if CommandLine.arguments.contains("--gemini-report") { exit(LocalAIStore.capture(.gemini)) }
        if CommandLine.arguments.contains("--restore-dock") {
            do { try SystemDock.restore(); print("Apple Dock preferences restored.") } catch { print("Could not restore Apple Dock: \(error)"); exit(1) }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
