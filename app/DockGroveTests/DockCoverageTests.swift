import XCTest
import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers
import ServiceManagement
@testable import DockGrove

// MARK: - Harness

@MainActor private final class DockPointerFixtureWindow: NSWindow {
    var virtualPointer: NSPoint?

    // Active AppKit windows query the current pointer as they process tracking-area events.
    override var mouseLocationOutsideOfEventStream: NSPoint { virtualPointer ?? super.mouseLocationOutsideOfEventStream }
}

/// Hosts SwiftUI in an offscreen borderless window that never becomes key, so synthesized
/// mouse events, accessibility presses and context menus drive real view code without focus.
@MainActor final class DockHarness {
    let window: NSWindow
    let host: NSView
    private static var accessibilityReady = false

    init(view host: NSView, size: CGSize, window existingWindow: NSWindow? = nil) {
        if !Self.accessibilityReady {
            // Builds SwiftUI's accessibility tree in-process, as an assistive client would.
            _ = NSApp.perform(Selector(("setAccessibilityEnhancedUserInterface:")), with: NSNumber(value: true))
            Self.accessibilityReady = true
        }
        window = existingWindow ?? DockPointerFixtureWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        self.host = host
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        spin(0.15)
    }

    convenience init<V: View>(_ view: V, size: CGSize = CGSize(width: 900, height: 400)) {
        self.init(view: NSHostingView(rootView: view), size: size)
    }

    func spin(_ seconds: TimeInterval = 0.05) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        host.layoutSubtreeIfNeeded()
    }

    func resize(_ size: CGSize) {
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        spin(0.1)
    }

    func close() { window.makeFirstResponder(nil); window.orderOut(nil); window.contentView = nil; window.close() }

    // Accessibility

    nonisolated static func get(_ node: NSObject, _ key: String) -> Any? {
        let selector = NSSelectorFromString(key)
        guard node.responds(to: selector) else { return nil }
        if key == "accessibilityFrame" { return node.value(forKey: key) }
        return node.perform(selector)?.takeUnretainedValue()
    }
    nonisolated private static func label(_ node: NSObject) -> String {
        (get(node, "accessibilityLabel") as? String) ?? ""
    }
    func nodes() -> [NSObject] {
        var result: [NSObject] = []
        func walk(_ any: Any, _ depth: Int) {
            guard depth < 40, let node = any as? NSObject else { return }
            result.append(node)
            for child in (Self.get(node, "accessibilityChildren") as? [Any]) ?? [] { walk(child, depth + 1) }
        }
        walk(host, 0)
        return result
    }
    func labels() -> [String] { nodes().map(Self.label).filter { !$0.isEmpty } }
    func node(_ label: String) -> NSObject? {
        let all = nodes()
        return all.first { Self.label($0) == label } ?? all.first { Self.label($0).hasPrefix(label + ",") }
    }
    func has(_ label: String) -> Bool { node(label) != nil }

    @discardableResult func press(_ label: String, index: Int = 0, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let all = nodes()
        let matches = all.filter { Self.label($0) == label } + all.filter { Self.label($0).hasPrefix(label + ",") }
        guard matches.indices.contains(index) else {
            XCTFail("No accessibility element labelled \(label). Have: \(labels())", file: file, line: line); return false
        }
        _ = matches[index].perform(Selector(("accessibilityPerformPress")))
        spin()
        return true
    }

    /// Converts a SwiftUI global (top-left origin) point into window coordinates.
    func windowPoint(_ global: CGPoint) -> CGPoint { host.convert(global, to: nil) }

    @discardableResult func act(_ name: String, at index: Int = 0, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let actions = nodes().flatMap { (Self.get($0, "accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? [] }.filter { $0.name == name }
        guard actions.indices.contains(index) else {
            XCTFail("No accessibility action \(name)", file: file, line: line); return false
        }
        _ = actions[index].handler?()
        spin()
        return true
    }

    /// The element's frame in window coordinates (origin bottom-left).
    func frame(_ label: String) -> CGRect? {
        guard let node = node(label), let screen = (Self.get(node, "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
        return window.convertFromScreen(screen)
    }

    func center(_ label: String) -> CGPoint? { frame(label).map { CGPoint(x: $0.midX, y: $0.midY) } }
    func frame(of node: NSObject) -> CGRect? {
        if let view = node as? NSView { return view.convert(view.bounds, to: nil) }
        return (Self.get(node, "accessibilityFrame") as? NSValue).map { window.convertFromScreen($0.rectValue) }
    }

    /// Moves a virtual pointer over `point`, driving SwiftUI hover tracking.
    func hover(_ point: CGPoint, entering: Bool) {
        // Typing hides the cursor. A hardware move reveals it before AppKit delivers hover.
        NSCursor.setHiddenUntilMouseMoves(false)
        (window as? DockPointerFixtureWindow)?.virtualPointer = point
        var areas: [NSTrackingArea] = []
        func collect(_ view: NSView) { view.layoutSubtreeIfNeeded(); view.updateTrackingAreas(); areas += view.trackingAreas; view.subviews.forEach(collect) }
        collect(host)
        let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        for area in areas {
            guard let owner = area.owner as? NSObject else { continue }
            let tracking = Int(bitPattern: Unmanaged.passUnretained(area).toOpaque())
            let crossing = NSEvent.enterExitEvent(with: entering ? .mouseEntered : .mouseExited, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: tracking, userData: nil)!
            let enter = #selector(NSResponder.mouseEntered(with:)), exit = #selector(NSResponder.mouseExited(with:)), move = #selector(NSResponder.mouseMoved(with:))
            for (selector, event) in entering ? [(enter, crossing), (move, moved)] : [(move, moved), (exit, crossing)] where owner.responds(to: selector) {
                owner.perform(selector, with: event)
            }
        }
        window.sendEvent(moved)
        spin(0.1)
    }

    // Context menus

    func menu(at point: CGPoint) -> NSMenu? {
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let target = host.hitTest(host.convert(point, from: nil)) ?? host
        return target.menu(for: event) ?? host.menu(for: event)
    }

    @discardableResult func choose(_ title: String, inMenuAt point: CGPoint, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let menu = menu(at: point) else { XCTFail("No context menu at \(point)", file: file, line: line); return false }
        guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
            XCTFail("No menu item \(title) in \(menu.items.map(\.title))", file: file, line: line); return false
        }
        menu.performActionForItem(at: index)
        spin()
        return true
    }

    func menuTitles(at point: CGPoint) -> [String] {
        menu(at: point)?.items.filter { !$0.isAlternate }.map(\.title) ?? []
    }

    /// Follows submenu titles, as `["Options", "Keep in Dock"]`, to an item of the menu at `point`.
    func menuItem(_ path: [String], at point: CGPoint) -> NSMenuItem? {
        var items = menu(at: point)?.items ?? []
        for (depth, title) in path.enumerated() {
            guard let item = items.first(where: { $0.title == title }) else { return nil }
            if depth == path.count - 1 { return item }
            guard let submenu = item.submenu else { return nil }
            submenu.update()
            items = submenu.items
        }
        return nil
    }

    @discardableResult func choose(_ path: [String], inMenuAt point: CGPoint, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let item = menuItem(path, at: point), let menu = item.menu else {
            XCTFail("No menu item \(path.joined(separator: " > ")) in \(menuTitles(at: point))", file: file, line: line); return false
        }
        menu.performActionForItem(at: menu.index(of: item))
        spin()
        return true
    }

    /// Scans the window for the first context menu offering `title`, then chooses it.
    @discardableResult func chooseAnywhere(_ title: String, skip: Int = 0, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        var skipped = 0
        let bounds = host.bounds
        for y in stride(from: bounds.minY + 3, to: bounds.maxY, by: 6) {
            for x in stride(from: bounds.minX + 3, to: bounds.maxX, by: 6) {
                let point = host.convert(CGPoint(x: x, y: y), to: nil)
                guard let menu = menu(at: point), let index = menu.items.firstIndex(where: { $0.title == title }) else { continue }
                if skipped < skip { skipped += 1; continue }
                menu.performActionForItem(at: index)
                spin()
                return true
            }
        }
        XCTFail("No context menu offers \(title)", file: file, line: line)
        return false
    }

    // Mouse

    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }

    func click(_ point: CGPoint) { mouse(.leftMouseDown, point); mouse(.leftMouseUp, point); spin() }

    /// Drags in small steps; `hold` keeps the button down at the end so timers can observe it.
    func drag(from start: CGPoint, to end: CGPoint, steps: Int = 6, hold: TimeInterval = 0, release: Bool = true) {
        mouse(.leftMouseDown, start)
        spin(0.02)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            spin(0.02)
        }
        if hold > 0 {
            let until = Date().addingTimeInterval(hold)
            while Date() < until { mouse(.leftMouseDragged, end); spin(0.05) }
        }
        if release { mouse(.leftMouseUp, end); spin() }
    }

    // Text

    func textFields() -> [NSTextField] {
        var found: [NSTextField] = []
        func walk(_ view: NSView) { if let field = view as? NSTextField, field.isEditable { found.append(field) }; view.subviews.forEach(walk) }
        walk(host)
        return found
    }

    func enter(_ text: String, intoField index: Int = 0) {
        let fields = textFields()
        guard fields.indices.contains(index) else { XCTFail("No text field \(index)"); return }
        let field = fields[index]
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        field.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        spin()
    }

    func popUps() -> [NSPopUpButton] {
        var found: [NSPopUpButton] = []
        func walk(_ view: NSView) { if let popup = view as? NSPopUpButton { found.append(popup) }; view.subviews.forEach(walk) }
        walk(host)
        return found
    }
}

/// A drag that never touches the system drag server.
final class DockFakeDrag: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    var location: CGPoint
    weak var window: NSWindow?
    init(pasteboard: NSPasteboard, location: CGPoint = .zero, window: NSWindow? = nil) { self.pasteboard = pasteboard; self.location = location; self.window = window }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false)
        for (index, item) in (pasteboard.pasteboardItems ?? []).enumerated() {
            block(NSDraggingItem(pasteboardWriter: item), index, &stop)
            if stop.boolValue { break }
        }
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    // Private hooks AppKit and SwiftUI call on real dragging infos.
    @objc func _lastDragDestinationOperation() -> NSDragOperation { .copy }
    @objc func _setLastDragDestinationOperation(_ operation: NSDragOperation) {}
    func resetSpringLoading() {}
}

/// A display with a camera housing, placed far offscreen so nothing ever appears to the user.
final class DockFakeNotchScreen: NSScreen {
    static let origin = CGPoint(x: -30000, y: -30000)
    override var frame: NSRect { NSRect(x: Self.origin.x, y: Self.origin.y, width: 1512, height: 982) }
    override var visibleFrame: NSRect { NSRect(x: Self.origin.x, y: Self.origin.y, width: 1512, height: 950) }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0) }
    override var __auxiliaryTopLeftArea: NSRect { NSRect(x: Self.origin.x, y: Self.origin.y + 950, width: 663.5, height: 32) }
    override var __auxiliaryTopRightArea: NSRect { NSRect(x: Self.origin.x + 848.5, y: Self.origin.y + 950, width: 663.5, height: 32) }
    override var localizedName: String { "Fake Notch Display" }
}

/// Records open-panel requests and answers them without any panel.
final class DockFakeOpenPanel {
    var response: NSApplication.ModalResponse = .OK
    var chosen: [URL] = []
    var message: String?
    func choose(_ message: String) -> [URL]? { self.message = message; return response == .OK ? chosen : nil }
}

final class DockFakeSharingService: NSSharingService {
    var performable = true
    var performed: [[Any]] = []
    override func canPerform(withItems items: [Any]?) -> Bool { performable }
    override func perform(withItems items: [Any]) { performed.append(items) }
}

final class DockRecordingSource: NativeStudioDragSource.SourceView {
    var sessions: [[NSDraggingItem]] = []
    override func startSession(_ items: [NSDraggingItem], event: NSEvent) { sessions.append(items) }
}

// MARK: - Tests

@MainActor final class DockCoverageTests: XCTestCase {
    private var suites: [String] = []
    private var effects: [DockSystemEffect] = []
    private var scratch: URL!
    private var savedHandler: ((DockSystemEffect) -> Void)?

    override func setUpWithError() throws {
        try super.setUpWithError()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("DockCoverage." + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        savedHandler = DockSystemEffect.handler
        DockSystemEffect.handler = { [weak self] in self?.effects.append($0) }
    }

    override func tearDownWithError() throws {
        if let savedHandler { DockSystemEffect.handler = savedHandler }
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        try? FileManager.default.removeItem(at: scratch)
        try super.tearDownWithError()
    }

    /// Spins the main run loop (where main-actor tasks run) until `condition` holds.
    private func wait(timeout: TimeInterval = 5, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    private var openFileEffects: [((NSRunningApplication?, Error?) -> Void)] {
        effects.compactMap { if case .openFiles(_, _, let completion) = $0 { return completion }; return nil }
    }

    private func defaults(_ configure: (UserDefaults) -> Void = { _ in }) -> UserDefaults {
        let suite = "DockCoverageTests." + UUID().uuidString
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set([], forKey: "apps"); defaults.set(false, forKey: "showRunning")
        configure(defaults)
        return defaults
    }

    private func model(_ configure: (UserDefaults) -> Void = { _ in }) -> DockModel {
        let model = DockModel(defaults: defaults(configure))
        model.openApplication = { _, completion in completion(nil) }
        model.fetchUsage = { _ in throw UsageError.service }
        model.toolkit.applicationRoots = []
        return model
    }

    private func file(_ name: String) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func filePasteboard(_ urls: [URL]) -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    private func notchController(_ model: DockModel, airDrop: (([URL]) -> Bool)? = nil) -> NotchController {
        let controller = NotchController(model: model, airDropAction: airDrop)
        controller.compatibleDisplay = { DockFakeNotchScreen() }
        controller.mouseLocation = { CGPoint(x: -1, y: -1) }
        controller.chooseFiles = { _ in nil }
        controller.installDismissMonitors = { _, _ in [] }
        addTeardownBlock { controller.hide() }
        return controller
    }

    // MARK: Notch controller

    func testDefaultSystemEffectHandler() {
        // Unhiding the visible test host is a no-op, so the live handler can run here.
        savedHandler?(.setHidden(.current, false))
        XCTAssertFalse(NSRunningApplication.current.isHidden)
    }

    func testNotchDefaultHooksAreSideEffectFree() {
        let controller = NotchController(model: model())
        XCTAssertNotNil(controller.makeAirDropService())
        _ = controller.compatibleDisplay()
        XCTAssertGreaterThan(controller.clock(), 0)
        _ = controller.mouseLocation()
        // The real Esc/click-outside monitors only observe events; install them, feed them synthetic
        // in-process events, then remove them.
        // Blank off-screen stand-ins play the notch panel and another DockGrove window, so the
        // synthetic events dispatched below reach no real control.
        final class Sink: NSView {
            override func mouseDown(with event: NSEvent) {}
            override func rightMouseDown(with event: NSEvent) {}
        }
        func standIn() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: DockFakeNotchScreen.origin.x, y: DockFakeNotchScreen.origin.y, width: 80, height: 32), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = Sink(); window.orderFrontRegardless()
            addTeardownBlock { window.orderOut(nil) }
            return window
        }
        let notch = standIn(), other = standIn()
        var seen: [NotchDismissEvent] = []
        let monitors = controller.installDismissMonitors(notch) { seen.append($0); return $0 == .escape }
        XCTAssertGreaterThanOrEqual(monitors.count, 2)
        func key(_ code: UInt16, in window: NSWindow) -> NSEvent {
            let text = code == 53 ? "\u{1b}" : "a"
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }
        func click(_ type: NSEvent.EventType = .leftMouseDown, in window: NSWindow) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: 4, y: 4), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.sendEvent(key(0, in: notch))
        NSApp.sendEvent(key(53, in: other))
        XCTAssertEqual(seen, [], "Only Esc typed in the notch panel is handled locally")
        NSApp.sendEvent(key(53, in: notch))
        XCTAssertEqual(seen, [.escape])
        NSApp.sendEvent(click(in: notch))
        XCTAssertEqual(seen.last, .pointerDown(insidePanel: true))
        NSApp.sendEvent(click(.rightMouseDown, in: other))
        XCTAssertEqual(seen.last, .pointerDown(insidePanel: false))
        monitors.forEach(controller.removeDismissMonitor)
        NSApp.sendEvent(click(in: other))
        XCTAssertEqual(seen.count, 3, "Removed monitors stop observing")
        let screen = NSScreen.screens[0]
        _ = NotchController.fullscreen(on: screen)
        XCTAssertNotNil(BrandIcon.loadArtwork("DockGrove-icon"))
        XCTAssertEqual(NotchFileIntake.urls(from: NSPasteboard.withUniqueName()), [])
        let local = URL(string: "file://localhost" + scratch.path)!
        XCTAssertEqual(NotchFileIntake.existingURLs([local, URL(string: "file://elsewhere" + scratch.path)!]).count, 1)
        let zone = DockHarness(NotchDropZone(destination: .tray, controller: controller), size: CGSize(width: 300, height: 100))
        zone.close()
    }

    func testNotchFullscreenDetection() {
        let screen = DockFakeNotchScreen()
        let me = ProcessInfo.processInfo.processIdentifier
        let other: pid_t = me + 1
        let top = screen.frame.maxY + 1000
        let frame = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        func window(_ pid: pid_t, layer: Int = 0, alpha: Double? = 1, bounds: CGRect? = frame) -> [String: Any] {
            var info: [String: Any] = [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer]
            if let alpha { info[kCGWindowAlpha as String] = alpha }
            if let bounds { info[kCGWindowBounds as String] = bounds.dictionaryRepresentation }
            return info
        }
        XCTAssertFalse(NotchController.fullscreen(on: screen, frontmost: nil, primaryTop: top, windows: [window(other)]))
        XCTAssertFalse(NotchController.fullscreen(on: screen, frontmost: me, primaryTop: top, windows: [window(me)]))
        XCTAssertTrue(NotchController.fullscreen(on: screen, frontmost: other, primaryTop: top, windows: [window(other)]))
        XCTAssertTrue(NotchController.fullscreen(on: screen, frontmost: other, primaryTop: top, windows: [window(other, alpha: nil)]))
        XCTAssertFalse(NotchController.fullscreen(on: screen, frontmost: other, primaryTop: top, windows: [window(me), window(other, layer: 3), window(other, alpha: 0), window(other, bounds: nil)]))
        XCTAssertFalse(NotchController.fullscreen(on: screen, frontmost: other, primaryTop: nil, windows: nil))
    }

    func testNotchUpdateFollowsHoverAndDisplay() {
        let model = model()
        model.notchEnabled = true
        let controller = notchController(model)
        XCTAssertEqual(controller.expandedWidth, CGFloat(NotchGeometry.normalizedWidth(model.notchWidth)))
        var now: TimeInterval = 100
        controller.clock = { now }
        controller.update(suppressed: false)
        let geometry = try? XCTUnwrap(controller.geometry)
        XCTAssertNotNil(geometry)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertGreaterThan(controller.expandedWidth, 600)
        // Hovering the housing for longer than the delay expands; leaving collapses.
        let housing = geometry!.housing
        controller.mouseLocation = { CGPoint(x: housing.midX, y: housing.midY) }
        controller.update(suppressed: false)
        now += 0.3
        controller.update(suppressed: false)
        XCTAssertTrue(controller.expanded)
        controller.mouseLocation = { CGPoint(x: -1, y: -1) }
        now += 1
        controller.update(suppressed: false)
        controller.update(suppressed: false)
        XCTAssertFalse(controller.expanded)
        controller.selectedWidget = .focus
        controller.update(suppressed: false)
        XCTAssertEqual(controller.selectedWidget, .focus)
        controller.compatibleDisplay = { nil }
        controller.update(suppressed: false)
        XCTAssertNil(controller.geometry)
        XCTAssertFalse(controller.panel.isVisible)
    }

    func testNotchAirDropAndPicker() throws {
        let model = model()
        let controller = notchController(model)
        let fixture = try file("Share.txt")
        let service = DockFakeSharingService(title: "Fake", image: NSImage(), alternateImage: nil, handler: {})
        controller.makeAirDropService = { nil }
        XCTAssertFalse(controller.startAirDrop())
        XCTAssertEqual(controller.airDropMessage, "Add files before choosing a device.")
        controller.airDropFiles = [fixture]
        XCTAssertFalse(controller.startAirDrop())
        XCTAssertEqual(controller.airDropMessage, "AirDrop is unavailable for these files.")
        service.performable = false
        controller.makeAirDropService = { service }
        XCTAssertFalse(controller.startAirDrop())
        service.performable = true
        XCTAssertTrue(controller.startAirDrop())
        XCTAssertEqual(service.performed.count, 1)
        XCTAssertTrue(controller.airDropBusy)
        var scope = NSSharingService.SharingContentScope.item
        XCTAssertTrue(controller.sharingService(service, sourceWindowForShareItems: [], sharingContentScope: &scope) === controller.panel)
        // Busy AirDrop keeps its selection and refuses new AirDrop work.
        controller.clearAirDropFiles(); controller.removeAirDropFile(fixture)
        XCTAssertEqual(controller.airDropFiles, [fixture.standardizedFileURL])
        XCTAssertFalse(controller.canAccept(.airDrop))
        controller.activateDropZone(.airDrop)
        controller.addFiles(to: .airDrop)
        controller.sharingService(service, didFailToShareItems: [], error: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        XCTAssertEqual(controller.airDropMessage, "AirDrop cancelled. Drop to try again.")
        XCTAssertTrue(controller.startAirDrop())
        controller.sharingService(service, didFailToShareItems: [], error: NSError(domain: NSCocoaErrorDomain, code: 1))
        XCTAssertEqual(controller.airDropMessage, "AirDrop did not finish. Try again.")

        // The drop zones open review first, then choose files through the open panel.
        let panel = DockFakeOpenPanel()
        panel.chosen = [try file("Picked.txt")]
        controller.chooseFiles = panel.choose
        controller.airDropReview = false
        controller.activateDropZone(.airDrop)
        XCTAssertTrue(controller.airDropReview && controller.expanded && controller.showingFiles)
        XCTAssertEqual(controller.defaultDropDestination, .airDrop)
        controller.activateDropZone(.airDrop)
        XCTAssertEqual(panel.message, "Choose files to share with AirDrop.")
        XCTAssertTrue(controller.airDropFiles.contains(panel.chosen[0].standardizedFileURL))
        controller.activateDropZone(.tray)
        XCTAssertEqual(panel.message, "Choose files to keep in the tray.")
        XCTAssertEqual(model.toolkit.files, [panel.chosen[0].standardizedFileURL.path])
        panel.response = .cancel
        controller.addFiles()
        XCTAssertEqual(model.toolkit.files.count, 1)
    }

    func testNotchDropViews() throws {
        let model = model()
        let controller = notchController(model)
        let fixture = try file("Drop.txt")
        let files = filePasteboard([fixture])
        let text = NSPasteboard.withUniqueName(); text.clearContents(); text.setString("plain", forType: .string)
        addTeardownBlock { text.releaseGlobally() }
        let host = try XCTUnwrap(controller.panel.contentView as? NotchDropHostingView)
        XCTAssertEqual(host.draggingEntered(DockFakeDrag(pasteboard: text)), [])
        XCTAssertEqual(host.draggingEntered(DockFakeDrag(pasteboard: files)), .copy)
        XCTAssertTrue(controller.fileDragActive && controller.showingFiles)
        XCTAssertEqual(host.draggingUpdated(DockFakeDrag(pasteboard: files)), .copy)
        XCTAssertEqual(controller.activeDropDestination, .tray)
        host.draggingExited(nil)
        XCTAssertFalse(controller.fileDragActive)
        XCTAssertTrue(host.prepareForDragOperation(DockFakeDrag(pasteboard: files)))
        XCTAssertTrue(host.performDragOperation(DockFakeDrag(pasteboard: files)))
        XCTAssertEqual(model.toolkit.files, [fixture.standardizedFileURL.path])
        controller.fileDragActive = true
        host.concludeDragOperation(nil)
        XCTAssertFalse(controller.fileDragActive)
        // Without a controller the stable host declines everything.
        let orphan = NotchDropHostingView(rootView: NotchShelfView(model: model, controller: controller))
        XCTAssertEqual(orphan.draggingUpdated(DockFakeDrag(pasteboard: files)), [])
        XCTAssertFalse(orphan.performDragOperation(DockFakeDrag(pasteboard: files)))
        XCTAssertFalse(orphan.prepareForDragOperation(DockFakeDrag(pasteboard: files)))
        controller.makeAirDropService = { DockFakeSharingService(title: "Fake", image: NSImage(), alternateImage: nil, handler: {}) }
        controller.airDropFiles = [fixture]
        XCTAssertTrue(controller.startAirDrop())
        controller.expanded = true; controller.showingFiles = true; controller.airDropReview = true
        XCTAssertEqual(host.draggingUpdated(DockFakeDrag(pasteboard: files)), [])

        // The per-zone native targets.
        let target = NotchDropTargetView(frame: .zero)
        target.controller = controller
        target.destination = .airDrop
        XCTAssertEqual(target.draggingEntered(DockFakeDrag(pasteboard: files)), [])
        XCTAssertEqual(target.draggingUpdated(DockFakeDrag(pasteboard: files)), [])
        XCTAssertFalse(target.prepareForDragOperation(DockFakeDrag(pasteboard: files)))
        target.destination = .tray
        XCTAssertEqual(target.draggingEntered(DockFakeDrag(pasteboard: text)), [])
        XCTAssertEqual(target.draggingEntered(DockFakeDrag(pasteboard: files)), .copy)
        XCTAssertEqual(target.draggingUpdated(DockFakeDrag(pasteboard: files)), .copy)
        XCTAssertEqual(controller.activeDropDestination, .tray)
        target.draggingExited(nil)
        XCTAssertNil(controller.activeDropDestination)
        controller.activeDropDestination = .airDrop; controller.fileDragActive = true
        target.concludeDragOperation(nil)
        XCTAssertTrue(controller.fileDragActive, "Another zone's highlight stays")
        XCTAssertTrue(target.prepareForDragOperation(DockFakeDrag(pasteboard: files)))
        XCTAssertTrue(target.performDragOperation(DockFakeDrag(pasteboard: filePasteboard([try file("Second.txt")]))))
        XCTAssertEqual(model.toolkit.files.count, 2)
        let panel = DockFakeOpenPanel(); panel.response = .cancel
        controller.chooseFiles = panel.choose
        target.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        XCTAssertEqual(panel.message, "Choose files to keep in the tray.")
        target.controller = nil
        XCTAssertFalse(target.accept(files))
    }

    // MARK: Notch views

    func testNotchWidgetControlsKeepReadableSizesAndActions() throws {
        let model = model { $0.set(["focus"], forKey: "widgets") }
        let controller = notchController(model)
        let harness = DockHarness(NotchShelfView(model: model, controller: controller), size: CGSize(width: 1100, height: 160))
        defer { model.appPickerWindow?.close(); model.appPickerWindow = nil; model.companionWindow?.close(); harness.close() }
        harness.press("Expand DockGrove notch")
        harness.spin(0.2)
        harness.press("Open Focus from notch")
        let firstControls = try XCTUnwrap(model.appPickerWindow)
        harness.spin(0.3)
        XCTAssertEqual(firstControls.title, "Focus")
        XCTAssertGreaterThanOrEqual(firstControls.contentView!.frame.height, 240)
        XCTAssertGreaterThanOrEqual(firstControls.contentMinSize.width, 360)
        XCTAssertGreaterThanOrEqual(firstControls.contentMinSize.height, 240)
        harness.spin(0.3)
        harness.press("Open full Focus controls")
        XCTAssertFalse(firstControls === model.appPickerWindow)
        model.showNotchWidgetControls(.pet)
        XCTAssertEqual(model.companionWindow?.title, "Companion Playroom")
        let petControls = DockHarness(NotchWidgetControls(kind: .pet, model: model), size: CGSize(width: 420, height: 560))
        XCTAssertTrue(petControls.has("Feed"), "\(petControls.labels())")
        XCTAssertTrue(petControls.has("Play"))
        XCTAssertTrue(petControls.has("Rest"))
        petControls.close()
        let calendarControls = DockHarness(NotchWidgetControls(kind: .calendar, model: model), size: CGSize(width: 420, height: 560))
        calendarControls.press("Connection settings")
        XCTAssertEqual(model.connectionSettingsKind, .calendar)
        calendarControls.close()
        model.appPickerWindow?.close()
    }

    func testNotchShelfInteractions() throws {
        let model = model { $0.set(["focus", "notes", "search"], forKey: "widgets") }
        let controller = notchController(model)
        let harness = DockHarness(NotchShelfView(model: model, controller: controller), size: CGSize(width: 1100, height: 160))
        defer { harness.close() }
        harness.press("Expand DockGrove notch")
        XCTAssertTrue(controller.expanded)
        harness.spin(0.2)
        XCTAssertTrue(harness.has("Collapse notch"), "\(harness.labels())")
        harness.press("Close notch")
        XCTAssertFalse(controller.expanded, "Clicking the notch housing again closes the strip")
        harness.press("Expand DockGrove notch")
        XCTAssertTrue(controller.expanded)
        harness.spin(0.2)
        harness.press("Open Focus from notch")
        XCTAssertEqual(controller.selectedWidget, .focus)
        harness.spin(0.3)
        harness.press("Close Focus controls")
        XCTAssertNil(controller.selectedWidget)
        model.toolkit.query = "Fin"
        harness.press("Open App search from notch")
        XCTAssertNil(controller.selectedWidget, "App search opens the launcher instead of inline controls")
        XCTAssertNotNil(AppsLauncher.shared.panel)
        if case .present(let window)? = effects.last { XCTAssertTrue(window === AppsLauncher.shared.panel) } else { XCTFail("the launcher should present through effects") }
        XCTAssertEqual(AppsLauncher.shared.chooser.query, "Fin", "the widget's query pre-fills the search")
        AppsLauncher.shared.close()
        model.toolkit.query = ""
        harness.press("Files notch tab")
        XCTAssertTrue(controller.showingFiles)
        harness.spin(0.1)
        controller.airDropReview = true
        harness.spin(0.1)
        controller.fileDragActive = true
        harness.spin(0.1)
        controller.fileDragActive = false
        harness.press("Home notch tab")
        XCTAssertFalse(controller.showingFiles)
        harness.enter("Fo")
        for query in ["  Focus  ", "Fócus", "ＦＯＣＵＳ"] {
            harness.enter(query)
            harness.spin(0.1)
            XCTAssertTrue(harness.has("Open Focus from notch"), "Search should normalize \(query)")
            XCTAssertFalse(harness.has("No matching widgets"))
        }
        harness.enter("   ")
        harness.spin(0.1)
        XCTAssertGreaterThan(harness.labels().filter { $0.hasPrefix("Notch slide ") }.count, 1, "Whitespace restores Home and all widget pages")
        harness.enter("zzzz-no-widget")
        harness.spin(0.1)
        controller.showingFiles = true
        harness.spin(0.1)
        controller.showingFiles = false
        harness.spin(0.1)
        harness.enter("")
        harness.spin(0.1)
        controller.showingFiles = true
        harness.spin(0.1)
        controller.showingFiles = false
        harness.spin(0.1)
        // Slides: pills page through widgets, opening a widget jumps to its slide, nothing scrolls.
        let slides = harness.labels().filter { $0.hasPrefix("Notch slide ") }.count
        XCTAssertGreaterThan(slides, 1, "\(harness.labels())")
        XCTAssertFalse(harness.has("Open \(model.notchWidgets.last!.title) from notch"))
        harness.press(try XCTUnwrap(harness.labels().first { $0.hasPrefix("Notch slide \(slides) of \(slides):") }))
        harness.spin(0.4)
        XCTAssertTrue(harness.has("Open \(model.notchWidgets.last!.title) from notch"), "\(harness.labels())")
        XCTAssertFalse(harness.has("Open Focus from notch"))
        harness.press(try XCTUnwrap(harness.labels().first { $0.hasPrefix("Notch slide 1 of \(slides):") }))
        harness.spin(0.4)
        XCTAssertTrue(harness.has("Open Focus from notch"))
        controller.selectedWidget = model.notchWidgets.last
        harness.spin(0.4)
        XCTAssertTrue(harness.has("Close \(model.notchWidgets.last!.title) controls"), "\(harness.labels())")
        controller.selectedWidget = nil
        // The file tray header counts files and clears them, leaving originals alone.
        let kept = try file("Kept.txt")
        model.toolkit.files = [kept.path]
        controller.showingFiles = true
        harness.spin(0.2)
        XCTAssertTrue(harness.has("File tray · 1 file"), "\(harness.labels())")
        harness.chooseAnywhere("Clear tray")
        XCTAssertTrue(model.toolkit.files.isEmpty)
        model.toolkit.files = [kept.path, try file("Also.txt").path]
        harness.spin(0.1)
        XCTAssertTrue(harness.has("File tray · 2 files"), "\(harness.labels())")
        harness.act("Clear tray")
        XCTAssertTrue(model.toolkit.files.isEmpty)
        XCTAssertEqual(controller.trayMessage, "Tray cleared.")
        XCTAssertEqual(model.toolkit.shelfUndoTitle, "Undo clear")
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        harness.press("Undo clear")
        XCTAssertEqual(controller.trayMessage, "Shortcuts restored.")
        XCTAssertEqual(model.toolkit.files.first, kept.path)
        controller.showingFiles = false
        harness.spin(0.1)

        // With housing geometry known, the shelf mirrors its measurements.
        controller.update(suppressed: false)
        controller.setExpanded(true)
        harness.spin(0.1)
        harness.press("Collapse notch")
        XCTAssertFalse(controller.expanded)
    }

    func testNotchHomeTrayAndAirDropViews() throws {
        let model = model()
        let controller = notchController(model)
        let existing = try file("Existing.txt")
        model.toolkit.files = [existing.path, scratch.appendingPathComponent("Gone.txt").path]
        controller.setExpanded(true); controller.showingFiles = true
        let fileActions = WidgetEffectLog()
        let harness = DockHarness(NotchTrayStrip(model: model, kit: model.toolkit, controller: controller)
            .environment(\.widgetEffects, fileActions.handler), size: CGSize(width: 1800, height: 120))
        defer { harness.close() }
        XCTAssertTrue(harness.has("File tray drop zone"), "\(harness.labels())")
        let panel = DockFakeOpenPanel(); panel.response = .cancel
        controller.chooseFiles = panel.choose
        harness.press("File tray drop zone")
        XCTAssertEqual(panel.message, "Choose files to keep in the tray.")
        harness.press("AirDrop drop zone")
        XCTAssertTrue(controller.airDropReview)
        harness.spin(0.1)
        // Review with nothing selected, then with files.
        XCTAssertTrue(harness.has("Close AirDrop review"), "\(harness.labels())")
        controller.airDropFiles = [existing, try file("Other.txt")]
        harness.spin(0.1)
        harness.act("Remove from AirDrop")
        XCTAssertEqual(controller.airDropFiles.count, 1)
        harness.chooseAnywhere("Remove from AirDrop")
        XCTAssertTrue(controller.airDropFiles.isEmpty)
        controller.airDropFiles = [existing]
        harness.spin(0.1)
        harness.chooseAnywhere("Clear selection")
        controller.airDropFiles = [existing]
        harness.spin(0.1)
        harness.act("Clear selection")
        XCTAssertTrue(controller.airDropFiles.isEmpty)
        controller.airDropFiles = [existing]
        harness.spin(0.1)
        let service = DockFakeSharingService(title: "Fake", image: NSImage(), alternateImage: nil, handler: {})
        controller.makeAirDropService = { service }
        harness.press("Choose device")
        XCTAssertEqual(service.performed.count, 1)
        harness.spin(0.1)
        controller.sharingService(service, didShareItems: [])
        harness.spin(0.1)
        harness.press("Add files to AirDrop")
        harness.press("Close AirDrop review")
        XCTAssertFalse(controller.airDropReview)

        // Tray items: open, reveal, remove; clearing keeps originals.
        harness.press("Existing.txt")
        if case .open(let url)? = fileActions.effects.last { XCTAssertEqual(url.path, existing.path) } else { XCTFail("Tray item should open its file") }
        let itemPoint = try XCTUnwrap(harness.center("Existing.txt"))
        harness.choose("Reveal in Finder", inMenuAt: itemPoint)
        if case .reveal(let urls)? = fileActions.effects.last { XCTAssertEqual(urls.map(\.path), [existing.path]) } else { XCTFail("Reveal should go through effects") }
        harness.choose("Remove shortcut", inMenuAt: itemPoint)
        XCTAssertEqual(controller.trayMessage, "Shortcut removed. Original file is unchanged.")
        harness.act("Remove shortcut")
        XCTAssertTrue(model.toolkit.files.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.path))
        let gated = DockModel(defaults: defaults(), purchasesEnabled: true)
        if !gated.canAccess(.files) { XCTAssertEqual(NotchTrayItem.items(model: gated, kit: gated.toolkit), [.locked]) }
        XCTAssertEqual(NotchTrayItem.locked.width(760), 220)

        let locked = DockHarness(NotchTrayView(model: model, kit: model.toolkit, controller: controller, item: .locked, previewURL: .constant(nil)), size: CGSize(width: 300, height: 100))
        locked.close()
        let placeholder = DockHarness(NotchFocusPlaceholder(), size: CGSize(width: 400, height: 100))
        placeholder.close()
    }

    func testShelfReportsARejectedOpenAndCanRetryFromWidgetAndNotch() throws {
        let model = dockModel(widgets: ["files"])
        let document = try file("Meeting notes.txt")
        model.toolkit.addFile(document)
        let key = try XCTUnwrap(model.toolkit.files.first)
        let folder = try XCTUnwrap(model.toolkit.shelfFile(at: key)).deletingLastPathComponent().path
        let log = WidgetEffectLog()
        let widget = DockHarness(VStack {
            ToolTileContents(kind: .files, model: model, kit: model.toolkit, interaction: TileInteraction())
        }.environment(\.widgetEffects, log.handler), size: CGSize(width: 350, height: 370))
        let notch = DockHarness(NotchTrayView(model: model, kit: model.toolkit, controller: notchController(model), item: .file(key), previewURL: .constant(nil))
            .environment(\.widgetEffects, log.handler), size: CGSize(width: 350, height: 84))
        defer { widget.close(); notch.close() }
        for host in [widget, notch] {
            func status() -> String? { host.node(document.lastPathComponent).flatMap { DockHarness.get($0, "accessibilityValue") as? String } }
            wait { status() == folder }
            let point = try XCTUnwrap(host.center(document.lastPathComponent))
            let reveal = try XCTUnwrap(host.menuItem(["Reveal in Finder"], at: point))
            XCTAssertTrue(reveal.isEnabled)
            log.openResult = false
            host.click(point)
            XCTAssertTrue(status()?.contains("Couldn’t open this item.") == true, "A rejected open must be visible to someone using assistive technology")
            XCTAssertTrue(FileManager.default.fileExists(atPath: document.path))
            host.choose("Reveal in Finder", inMenuAt: point)
            if case .reveal(let urls)? = log.effects.last {
                XCTAssertEqual(urls.map(\.standardizedFileURL), [document.standardizedFileURL])
            } else { XCTFail("Reveal should still locate the original after a rejected open") }
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            host.spin(0.1)
            XCTAssertTrue(status()?.contains("Couldn’t open this item.") == true, "An ordinary refresh should keep the open error")
            log.openResult = true
            host.press(document.lastPathComponent)
            XCTAssertEqual(status(), folder, "A successful retry should clear the error and announce the containing folder")
            XCTAssertEqual(model.toolkit.files, [key])
        }
        XCTAssertEqual(log.effects.compactMap { if case .open(let url) = $0 { url.standardizedFileURL } else { nil } }, Array(repeating: document.standardizedFileURL, count: 4))
    }

    func testNotchHomeAndMusicCard() throws {
        let model = model()
        let controller = notchController(model)
        var opened: [ToolKind?] = []
        model.settingsAction = { opened.append(model.connectionSettingsKind) }
        let harness = DockHarness(NotchHomeView(model: model, kit: model.toolkit, controller: controller), size: CGSize(width: 700, height: 100))
        defer { harness.close() }
        harness.press("Open Apple Music connection settings")
        XCTAssertEqual(opened, [.appleMusic])
        harness.press("Start focus")
        XCTAssertNotNil(model.toolkit.focusEnd)
        harness.press("Pause focus")
        XCTAssertNil(model.toolkit.focusEnd)

        let player = MusicPlayer(name: "Fake Player", bundleID: "com.example.dockgrove.not-installed")
        var settings = 0
        let card = DockHarness(NotchMusicCard(player: player, openSettings: { settings += 1 }), size: CGSize(width: 400, height: 100))
        defer { card.close() }
        card.press("Open Fake Player connection settings")
        XCTAssertEqual(settings, 1)
        player.connected = true
        player.track = TrackSnapshot(title: "Song", artist: "Artist", playing: true)
        player.artwork = NSImage(size: NSSize(width: 8, height: 8))
        card.spin(0.1)
        card.press("Previous track")
        player.connected = true; card.spin()
        card.press("Play music")
        player.connected = true; card.spin()
        card.press("Next track")
        XCTAssertFalse(player.connected, "A player that is not running disconnects instead of running AppleScript")
    }

    func testNotchSettingsView() {
        let model = model()
        var opened = 0
        model.openNotchAction = { opened += 1 }
        let changes = PassthroughSubject<Notification, Never>()
        var name: String? = nil
        let harness = DockHarness(NotchSettingsView(model: model, displayLookup: { name }, screenChanges: changes.eraseToAnyPublisher()), size: CGSize(width: 700, height: 500))
        defer { harness.close() }
        harness.press("Compact"); XCTAssertEqual(model.notchWidth, 640)
        harness.press("Wide"); XCTAssertEqual(model.notchWidth, 1000)
        harness.press("Balanced"); XCTAssertEqual(model.notchWidth, 760)
        XCTAssertTrue(model.notchOpensOnHover && model.notchClosesOnExit)
        let switches = IntegrationsUI.toggles(in: IntegrationsUI.body(NotchSettingsView(model: model, displayLookup: { "Built-in Display" })))
        XCTAssertEqual(switches.count, 3, "Enable, open on hover, close on exit")
        switches[1].isOn = false; XCTAssertFalse(model.notchOpensOnHover)
        switches[2].isOn = false; XCTAssertFalse(model.notchClosesOnExit)
        XCTAssertEqual(NotchSettingsView.openCaption(onHover: false), "Click the notch to open it.")
        XCTAssertTrue(NotchSettingsView.closeCaption(onExit: false).hasPrefix("Click outside or press Esc to close."))
        func strings(_ value: Any, _ depth: Int = 0) -> [String] {
            if let text = value as? String { return [text] }
            let mirror = Mirror(reflecting: value)
            guard depth < 40, mirror.displayStyle != .class else { return [] }
            return mirror.children.flatMap { strings($0.value, depth + 1) }
        }
        func captions() -> [String] { strings(IntegrationsUI.body(NotchSettingsView(model: model, displayLookup: { "Built-in Display" }))) }
        XCTAssertTrue(captions().contains(NotchSettingsView.openCaption(onHover: false)), "Explains how to open with hover off")
        XCTAssertTrue(captions().contains(NotchSettingsView.closeCaption(onExit: false)), "Explains how to close with close-on-exit off")
        switches[1].isOn = true; switches[2].isOn = true
        XCTAssertTrue(model.notchOpensOnHover && model.notchClosesOnExit)
        XCTAssertTrue(captions().contains(NotchSettingsView.openCaption(onHover: true)) && captions().contains(NotchSettingsView.closeCaption(onExit: true)))
        name = "Built-in Display"
        changes.send(Notification(name: NSApplication.didChangeScreenParametersNotification))
        harness.spin(0.1)
        model.notchEnabled = true
        harness.spin(0.1)
        harness.press("Open notch")
        XCTAssertEqual(opened, 1)
        let live = DockHarness(NotchSettingsView(model: model), size: CGSize(width: 700, height: 500))
        live.close()
    }

    // MARK: Dock views

    private func studioPasteboard(_ item: DockStudioItem) throws -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        let entry = NSPasteboardItem()
        entry.setData(try JSONEncoder().encode(item), forType: NSPasteboard.PasteboardType(UTType.dockStudioItem.identifier))
        pasteboard.writeObjects([entry])
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    /// Delivers a fake drop to whatever SwiftUI drop target sits under `point` (window coordinates).
    @discardableResult private func drop(_ pasteboard: NSPasteboard, at point: CGPoint, in harness: DockHarness, perform: Bool = true) -> Bool {
        let info = DockFakeDrag(pasteboard: pasteboard, location: point, window: harness.window)
        // SwiftUI registers one platform view per drop destination; deliver to the innermost (smallest)
        // under the point, since subview order does not follow the SwiftUI hierarchy on every runner.
        var targets: [(view: NSView, area: CGFloat)] = []
        func collect(_ view: NSView) {
            let frame = view.convert(view.bounds, to: nil)
            if !view.registeredDraggedTypes.isEmpty, !view.isHiddenOrHasHiddenAncestor, frame.contains(point) { targets.append((view, frame.width * frame.height)) }
            view.subviews.forEach(collect)
        }
        collect(harness.host)
        guard let host = targets.min(by: { $0.area < $1.area })?.view as? NSDraggingDestination else { XCTFail("No drop destination at \(point)"); return false }
        let entered = host.draggingEntered?(info)
        let updated = host.draggingUpdated?(info)
        _ = (entered, updated)
        harness.spin(0.05)
        guard perform else { host.draggingExited?(info); harness.spin(); return false }
        _ = host.prepareForDragOperation?(info)
        let accepted = host.performDragOperation?(info) ?? false
        host.concludeDragOperation?(info)
        harness.spin(0.3)
        return accepted
    }

    private var hostApp: DockApp { DockApp(url: Bundle.main.bundleURL) }

    private func dockModel(widgets: [String]) -> DockModel {
        let apps = ["/System/Library/CoreServices/Finder.app", "/System/Applications/Calculator.app", Bundle.main.bundlePath].filter { FileManager.default.fileExists(atPath: $0) }
        let model = model { defaults in
            defaults.set(apps, forKey: "apps")
            defaults.set(widgets, forKey: "widgets")
            defaults.set(0.35, forKey: "widthFraction")
        }
        return model
    }

    func testFinderDropPinsAppsWithoutOpeningThemAndUndoesTheBatch() throws {
        let model = dockModel(widgets: [])
        model.widthFraction = 1
        model.apps = []
        model.showApplicationsStack = true
        model.showClock = false
        model.showUsageCard = false
        model.toolkit.showRunning = false
        let harness = DockHarness(DockView(model: model, screenLookup: { _ in nil }))
        defer { harness.close() }
        harness.resize(harness.host.fittingSize)
        var launches = 0
        model.openApplication = { _, done in launches += 1; done(nil) }
        let first = scratch.appendingPathComponent("Fern Editor.app", isDirectory: true)
        let second = scratch.appendingPathComponent("Pine Notes.app", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let otherApps = try ["Maple", "Birch", "Willow", "Ash", "Elm", "Alder"].map { name in
            let url = scratch.appendingPathComponent(name + ".app", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let selectedApps = [first, second] + otherApps
        let document = try file("notes.txt")
        func dropFiles(_ urls: [URL], on id: String) throws {
            let frame = try XCTUnwrap(model.tileFrames[id])
            let target = harness.windowPoint(CGPoint(x: frame.midX, y: frame.midY))
            let pasteboard = filePasteboard(urls)
            XCTAssertEqual(NotchFileIntake.urls(from: pasteboard).map(\.path), urls.map(\.path),
                           "The native drag must contain the exact selected URLs in order")
            _ = drop(pasteboard, at: target, in: harness)
        }
        for target in ["add", DockEntry.applicationsID] {
            try dropFiles([document], on: target)
            XCTAssertTrue(model.apps.isEmpty)
            XCTAssertTrue(model.studioHistory.isEmpty)
            try dropFiles([first, document, second, first] + otherApps, on: target)
            XCTAssertEqual(model.apps.map(\.id), selectedApps.map(\.path), "Finder application URLs should pin in selection order")
            XCTAssertEqual(model.defaults.stringArray(forKey: "apps"), selectedApps.map(\.path))
            XCTAssertEqual(model.studioHistory.count, 1)
            XCTAssertEqual(launches, 0)
            try dropFiles([second], on: target)
            XCTAssertEqual(model.studioHistory.count, 1, "Dropping an existing pin adds no undo step")
            model.undoStudioLayout()
            XCTAssertTrue(model.apps.isEmpty)
            XCTAssertTrue(model.studioHistory.isEmpty)
            harness.spin()
        }
    }

    func testBatchPinWaitsForSlowerFileProvidersAndRejectsMixedStudioDrops() throws {
        let first = scratch.appendingPathComponent("First.app", isDirectory: true)
        let second = scratch.appendingPathComponent("Second.app", isDirectory: true)
        for app in [first, second] { try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true) }
        let slow = NSItemProvider()
        slow.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { done(first.dataRepresentation, nil) }
            return nil
        }
        let fast = NSItemProvider(object: second as NSURL)
        let model = dockModel(widgets: [])
        model.apps = []
        let place: (DockStudioItem) -> Void = { _ in XCTFail("File drops cannot rearrange a Library item") }
        let pin: ([URL]) -> Void = { _ = model.pinDroppedApplications($0) }
        let studio = NSItemProvider()
        studio.registerDataRepresentation(forTypeIdentifier: UTType.dockStudioItem.identifier, visibility: .all) { done in
            done(Data("invalid".utf8), nil); return nil
        }
        XCTAssertFalse(DockPinDrop.receive([slow, studio], place: place, files: pin))
        XCTAssertTrue(DockPinDrop.receive([studio], place: place, files: pin))
        XCTAssertTrue(DockPinDrop.receive([slow, fast, fast], place: place, files: pin))
        wait { model.apps.count == 2 }
        XCTAssertEqual(model.apps.map(\.id), [first.path, second.path])
        XCTAssertEqual(model.studioHistory.count, 1)
        model.undoStudioLayout()
        XCTAssertTrue(model.apps.isEmpty)
    }

    func testLibraryDropBetweenExistingWidgetsKeepsItsExactPosition() throws {
        let model = dockModel(widgets: ["focus", "notes"])
        model.apps = []
        model.showApplicationsStack = false
        model.showClock = false
        model.showUsageCard = false
        model.toolkit.showRunning = false
        model.widthFraction = 1
        let harness = DockHarness(DockView(model: model, screenLookup: { _ in nil }))
        defer { harness.close() }
        harness.resize(harness.host.fittingSize)
        let notes = try XCTUnwrap(model.tileFrames["notes"])
        let at = harness.windowPoint(CGPoint(x: notes.minX + 8, y: notes.midY))
        XCTAssertTrue(drop(try studioPasteboard(.init(kind: .clock)), at: at, in: harness))
        XCTAssertEqual(model.studioEntries.map(\.id), ["focus", "clock", "notes"])
        model.undoStudioLayout()
        XCTAssertEqual(model.studioEntries.map(\.id), ["focus", "notes"])
    }

    func testLibraryDropOnApplicationsStackStaysAtTheFrontOfAPagedDock() throws {
        let model = dockModel(widgets: ["focus", "notes", "tasks", "stopwatch", "water", "habits"])
        model.showApplicationsStack = true
        model.showClock = false
        let original = model.studioEntries.map(\.id)
        let harness = DockHarness(DockView(model: model, screenLookup: { _ in nil }))
        defer { harness.close() }
        harness.resize(harness.host.fittingSize)
        let applications = try XCTUnwrap(model.tileFrames[DockEntry.applicationsID])
        XCTAssertLessThan(model.tileFrames.count, model.dockEntries.count)

        let point = harness.windowPoint(CGPoint(x: applications.midX, y: applications.midY))
        XCTAssertTrue(drop(try studioPasteboard(DockStudioItem(kind: .clock)), at: point, in: harness))
        let expected = ["clock"] + original
        XCTAssertEqual(model.studioEntries.map(\.id), expected)
        XCTAssertNotNil(model.tileFrames["clock"], "The dropped clock should stay on the visible first page")
        XCTAssertEqual(DockModel(defaults: model.defaults).studioEntries.map(\.id), expected)
        model.undoStudioLayout()
        XCTAssertEqual(model.studioEntries.map(\.id), original)
    }

    func testDraggingPinnedAppOntoApplicationsStackMovesItFirst() throws {
        let model = dockModel(widgets: ["focus", "notes", "tasks"])
        model.showApplicationsStack = true
        let original = model.studioEntries.map(\.id)
        let harness = DockHarness(DockView(model: model, screenLookup: { _ in nil }))
        defer { harness.close() }
        harness.resize(harness.host.fittingSize)
        let secondID = try XCTUnwrap(original.dropFirst().first)
        let source = try XCTUnwrap(model.tileFrames[secondID])
        let stack = try XCTUnwrap(model.tileFrames[DockEntry.applicationsID])
        harness.drag(from: harness.windowPoint(CGPoint(x: source.midX, y: source.midY)),
                     to: harness.windowPoint(CGPoint(x: stack.midX, y: stack.midY)))
        let expected = [secondID] + original.filter { $0 != secondID }
        XCTAssertEqual(model.studioEntries.map(\.id), expected)
        XCTAssertEqual(DockModel(defaults: model.defaults).studioEntries.map(\.id), expected)
        model.undoStudioLayout()
        XCTAssertEqual(model.studioEntries.map(\.id), original)
    }

    func testLibraryDropOnPageArrowSkipsFixedTilesAtPageBoundary() throws {
        let model = dockModel(widgets: ["notes", "tasks", "stopwatch"])
        model.apps = []
        model.persistApps()
        model.showApplicationsStack = true
        model.showUsageCard = true
        model.showClock = false
        let original = model.studioEntries.map(\.id)
        let harness = DockHarness(DockView(model: model, screenLookup: { _ in nil }))
        defer { harness.close() }
        harness.resize(harness.host.fittingSize)
        XCTAssertEqual(Set(model.tileFrames.keys), Set([DockEntry.applicationsID, "add"]))
        harness.press("Next Dock page")
        let arrow = try XCTUnwrap(harness.center("Previous Dock page"))
        let calendar = DockStudioItem(kind: .widget, value: "calendar")
        XCTAssertTrue(drop(try studioPasteboard(calendar), at: arrow, in: harness))
        XCTAssertEqual(model.studioEntries.map(\.id), [calendar.id] + original)
        XCTAssertNotNil(model.tileFrames[calendar.id], "Follow the inserted calendar when the fixed controls leave too little space on page one")
    }

    func testTrackpadPagingOnTheLiveDockIsBoundedAndRequiresAHorizontalGesture() throws {
        let model = dockModel(widgets: ["focus", "notes", "tasks", "files", "pet", "water", "habits", "stopwatch", "calendar", "controls", "clocks"])
        let panel = DockPanel(contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 160),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DockView(model: model, screenLookup: { _ in nil }))
        let harness = DockHarness(view: host, size: host.fittingSize, window: panel)
        defer { harness.close() }
        harness.resize(host.fittingSize)
        let point = try XCTUnwrap(harness.center("Next Dock page"))
        func visible() -> Set<String> { Set(model.tileFrames.keys) }
        var pages = [visible()]
        for _ in 0..<24 {
            harness.press("Next Dock page")
            guard visible() != pages.last else { break }
            pages.append(visible())
        }
        XCTAssertGreaterThanOrEqual(pages.count, 3)
        for _ in pages.dropFirst() { harness.press("Previous Dock page") }

        func send(_ phase: CGScrollPhase?, x: Int32 = 0, y: Int32 = 0, at location: CGPoint? = nil,
                  momentum: CGMomentumScrollPhase = .none, units: CGScrollEventUnit = .pixel,
                  flags: CGEventFlags = [], to recipient: NSWindow? = nil) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
            cg.flags = flags
            // A directly delivered CG event has no target window. Its unassociated AppKit
            // coordinates must match the window-local position normally set by the WindowServer.
            cg.location = .zero
            let top = try XCTUnwrap(NSEvent(cgEvent: cg)).locationInWindow.y
            let target = location ?? point
            cg.location = CGPoint(x: target.x, y: top - target.y)
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            XCTAssertEqual(event.locationInWindow, target)
            (recipient ?? panel).sendEvent(event)
        }
        func swipe(_ x: Int32, y: Int32 = 0, at location: CGPoint? = nil) throws {
            try send(.began, at: location)
            try send(.changed, x: x, y: y, at: location)
            try send(.ended, at: location)
            harness.spin()
        }

        final class ScrollReceiver: NSView {
            var vertical: CGFloat = 0
            var horizontal: CGFloat = 0
            override func scrollWheel(with event: NSEvent) {
                vertical += event.scrollingDeltaY
                horizontal += event.scrollingDeltaX
            }
        }
        // The Dock's native responder must still receive vertical scrolling. A separate
        // window behind it keeps its horizontal/vertical input when it is the recipient.
        let local = ScrollReceiver(frame: host.bounds)
        host.addSubview(local)
        try send(.began); try send(.changed, y: 60); try send(.ended)
        XCTAssertEqual(local.vertical, 60)
        local.removeFromSuperview()
        let behind = NSPanel(contentRect: panel.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        behind.isReleasedWhenClosed = false
        let receiver = ScrollReceiver(frame: CGRect(origin: .zero, size: panel.frame.size))
        behind.contentView = receiver
        behind.order(.below, relativeTo: panel.windowNumber)
        defer { behind.close() }
        try send(.began, to: behind); try send(.changed, x: -80, y: 12, to: behind); try send(.ended, to: behind)
        XCTAssertEqual(receiver.horizontal, -80)
        XCTAssertEqual(receiver.vertical, 12)
        XCTAssertEqual(visible(), pages[0])

        try swipe(90)
        try swipe(-10)
        try swipe(-90, y: 130)
        try swipe(-60, y: 50)
        try send(.began); try send(.changed, y: 30); try send(.changed, x: -120); try send(.ended)
        try swipe(-90, at: CGPoint(x: 1, y: 1))
        try send(.began, at: CGPoint(x: 1, y: 1)); try send(.changed, x: -100); try send(.ended)
        try send(.began); try send(.changed, x: -80)
        panel.orderOut(nil); panel.orderFrontRegardless()
        try send(.ended)
        panel.ignoresMouseEvents = true
        try swipe(-100)
        panel.ignoresMouseEvents = false
        try send(.began); try send(.changed, x: -90); try send(.cancelled)
        try send(.began, units: .line); try send(.ended, x: -90, units: .line)
        try send(.began, flags: .maskControl); try send(.ended, x: -90, flags: .maskControl)
        XCTAssertEqual(visible(), pages[0])

        try send(.began); try send(.changed, x: -20); try send(.changed, x: -60); try send(.changed, x: -120)
        try send(.ended)
        try send(nil, x: -160, momentum: .begin); try send(nil, x: -80, momentum: .end)
        harness.spin()
        XCTAssertEqual(visible(), pages[1], "One physical gesture should reveal the same tiles as one next-arrow click")
        try swipe(100)
        XCTAssertEqual(visible(), pages[0], "The reverse gesture returns to the original page")
        for _ in 0...pages.count { try swipe(-90) }
        XCTAssertEqual(visible(), pages.last)

        model.apps = []; model.toolkit.enabled = []; model.showApplicationsStack = false
        model.showClock = false; model.showUsageCard = false; model.toolkit.showRunning = false
        harness.spin()
        let only = visible()
        try swipe(-80); try swipe(80)
        XCTAssertEqual(visible(), only)
    }

    func testDockViewPagingDragsAndDrops() throws {
        let model = dockModel(widgets: ["focus", "notes", "tasks", "spacer", "separator", "stopwatch", "water", "habits", "progress", "clocks", "converter"])
        var settings = 0
        model.settingsAction = { settings += 1 }
        let harness = DockHarness(DockView(model: model), size: CGSize(width: 900, height: 160))
        defer { harness.close() }
        let fitting = harness.host.fittingSize
        harness.resize(CGSize(width: max(400, fitting.width), height: fitting.height))
        harness.press("DockGrove settings")
        XCTAssertEqual(settings, 1)
        harness.press("Next Dock page")
        harness.press("Next Dock page")
        harness.press("Previous Dock page")
        harness.press("Previous Dock page")

        // Reordering by dragging one tile onto another.
        harness.spin(0.2)
        let frames = model.tileFrames.filter { $0.key.hasPrefix("app:") }.sorted { $0.value.minX < $1.value.minX }
        XCTAssertGreaterThanOrEqual(frames.count, 2, "\(model.tileFrames)")
        if frames.count >= 2 {
            let before = model.orderedEntries.map(\.id)
            harness.drag(from: harness.windowPoint(CGPoint(x: frames[0].value.midX, y: frames[0].value.midY)), to: harness.windowPoint(CGPoint(x: frames[1].value.midX, y: frames[1].value.midY)))
            XCTAssertNotEqual(model.orderedEntries.map(\.id), before)
        }
        // A drag that starts away from every tile does nothing.
        harness.drag(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 60, y: 2))

        // Releasing a tile on the next arrow sends it to the next page.
        harness.spin(0.1)
        if let next = harness.center("Next Dock page"), let first = model.tileFrames.filter({ $0.key.hasPrefix("app:") }).min(by: { $0.value.minX < $1.value.minX }) {
            harness.drag(from: harness.windowPoint(CGPoint(x: first.value.midX, y: first.value.midY)), to: next)
            harness.press("Previous Dock page"); harness.press("Previous Dock page")
            // Holding over the arrow turns pages, then releasing drops onto the turned page.
            harness.spin(0.1)
            if let tile = model.tileFrames.filter({ $0.key.hasPrefix("app:") }).min(by: { $0.value.minX < $1.value.minX }) {
                harness.drag(from: harness.windowPoint(CGPoint(x: tile.value.midX, y: tile.value.midY)), to: next, hold: 0.8)
            }
            harness.press("Previous Dock page"); harness.press("Previous Dock page")
            if let prev = harness.center("Previous Dock page"), let tile = model.tileFrames.filter({ $0.key.hasPrefix("app:") }).min(by: { $0.value.minX < $1.value.minX }) {
                harness.drag(from: harness.windowPoint(CGPoint(x: tile.value.midX, y: tile.value.midY)), to: prev)
            }
        } else { XCTFail("Dock arrows missing: \(harness.labels())") }

        // Moving the Dock by its handle.
        let handle = harness.windowPoint(CGPoint(x: harness.host.bounds.midX, y: 16 + 9))
        model.toolkit.edge = "Bottom"
        harness.drag(from: handle, to: CGPoint(x: handle.x + 40, y: handle.y + 20))
        XCTAssertEqual(model.toolkit.edge, "Floating")
        model.toolkit.edge = "Top"
        harness.drag(from: handle, to: CGPoint(x: handle.x - 40, y: handle.y - 20))
        harness.drag(from: handle, to: CGPoint(x: handle.x - 30, y: handle.y - 10))
        model.replacingDock = true
        harness.drag(from: handle, to: CGPoint(x: handle.x + 30, y: handle.y))
        model.replacingDock = false

        // Studio items dropped on tiles, arrows and the bar.
        let widget = try studioPasteboard(DockStudioItem(kind: .widget, value: "calculator"))
        // The bar was just dragged between edges; slower runners report tile frames late.
        var settled = model.tileFrames
        for _ in 0..<40 {
            harness.spin(0.1)
            if model.tileFrames["notes"] != nil, model.tileFrames == settled { break }
            settled = model.tileFrames
        }
        let notes = try XCTUnwrap(model.tileFrames["notes"] ?? model.tileFrames.values.first)
        drop(widget, at: harness.windowPoint(CGPoint(x: notes.minX + 4, y: notes.midY)), in: harness, perform: false)
        drop(widget, at: harness.windowPoint(CGPoint(x: notes.minX + 4, y: notes.midY)), in: harness)
        let clock = try studioPasteboard(DockStudioItem(kind: .clock))
        if let tile = model.tileFrames.values.first { drop(clock, at: harness.windowPoint(CGPoint(x: tile.maxX - 3, y: tile.midY)), in: harness) }
        if let add = model.tileFrames["add"] { drop(try studioPasteboard(DockStudioItem(kind: .widget, value: "github")), at: harness.windowPoint(CGPoint(x: add.midX, y: add.midY)), in: harness) }
        if let next = harness.center("Next Dock page") { drop(try studioPasteboard(DockStudioItem(kind: .widget, value: "weather")), at: next, in: harness) }
        if let prev = harness.center("Previous Dock page") { drop(try studioPasteboard(DockStudioItem(kind: .widget, value: "colors")), at: prev, in: harness) }
        if let settingsPoint = harness.center("DockGrove settings") { drop(try studioPasteboard(DockStudioItem(kind: .widget, value: "controls")), at: CGPoint(x: settingsPoint.x - 20, y: settingsPoint.y), in: harness) }

        // Layout changes move tiles and arrows; removing entries clamps the page.
        harness.resize(CGSize(width: harness.window.frame.width + 120, height: harness.window.frame.height + 10))
        harness.press("Next Dock page")
        model.toolkit.enabled = ["focus"]
        harness.spin(0.2)
        model.theme = "Pearl"
        harness.spin(0.1)
    }

    func testDockViewWithoutScreenAndTiles() throws {
        let model = dockModel(widgets: ["focus"])
        let harness = DockHarness(DockView(model: model, screenLookup: { _ in nil }), size: CGSize(width: 1500, height: 160))
        defer { harness.close() }
        let fitting = harness.host.fittingSize
        harness.resize(CGSize(width: fitting.width, height: fitting.height))
        let handle = harness.windowPoint(CGPoint(x: harness.host.bounds.midX, y: 16 + 9))
        let alignment = model.alignment
        harness.drag(from: handle, to: CGPoint(x: handle.x + 50, y: handle.y))
        XCTAssertEqual(model.alignment, alignment, "Without a screen the handle cannot move the Dock")

        let activate = DockHarness(DockActivateButton(model: model, locked: true), size: CGSize(width: 200, height: 40))
        var settings = 0
        model.settingsAction = { settings += 1 }
        activate.press("Activate DockGrove")
        XCTAssertEqual(settings, 1)
        activate.close()
    }

    func testDockActivationGoesStraightToAccessFromPointerAndKeyboard() throws {
        let model = dockModel(widgets: [])
        let store = SettingsFakePurchaseStore()
        let panel = DockPanel(contentRect: CGRect(x: -20000, y: -20000, width: 600, height: 100),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DockView(model: model))
        let dock = DockHarness(view: host, size: host.fittingSize, window: panel)
        defer { dock.close() }
        let settings = SettingsHarness(
            SettingsView(model: model, section: .layouts, purchases: store, terminate: { _ in })
                .environment(\.studioAccess, .fixed(features: false, tier: .free, purchases: false)),
            width: 960, height: 700)
        defer { settings.close() }
        var presentations = 0
        model.settingsAction = { presentations += 1 }
        func expectAccess(line: UInt = #line) {
            settings.settle()
            XCTAssertEqual(presentations, 1, line: line)
            XCTAssertNil(settings.element("Open license settings"), "Activation should bypass the restricted section", line: line)
            XCTAssertNotNil(settings.element("Manage access on this Mac."), "Open the actual Access pane", line: line)
            if LicenseConfiguration.commercial {
                XCTAssertNotNil(settings.textFields().first { $0.placeholderString == "License key" }, line: line)
            }
            XCTAssertTrue(store.calls.isEmpty, "Opening Access must not start a transaction", line: line)
        }
        XCTAssertNotNil(settings.element("Open license settings"))
        // The commercial test build provides its real locked Dock. In Development, mount its locked control explicitly.
        let activation = model.canUseFeatures
            ? DockHarness(DockActivateButton(model: model, locked: true), size: CGSize(width: 200, height: 48)) : dock
        defer { if activation !== dock { activation.close() } }
        let button = try XCTUnwrap(activation.frame("Activate DockGrove"))
        activation.click(CGPoint(x: button.midX, y: button.midY))
        expectAccess()

        settings.press("Saved layouts")
        XCTAssertNotNil(settings.element("Open license settings"))
        presentations = 0
        if model.canUseFeatures { model.keyboard.layout(pages: [[]], currentPage: 0, unlocked: false) }
        model.keyboard.begin()
        panel.focusForKeyboard()
        XCTAssertEqual(model.keyboard.selection, DockKeyboardNavigation.activation)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        panel.sendEvent(enter)
        expectAccess()
    }

    func testUnavailableAppTileHasAccessiblePlaceholder() {
        let model = dockModel(widgets: [])
        let missing = DockApp(url: URL(fileURLWithPath: "/Volumes/Disconnected-" + UUID().uuidString + "/Missing.app"))
        let harness = DockHarness(AppTile(app: missing, model: model), size: CGSize(width: 80, height: 80))
        defer { harness.close() }
        harness.spin()
        XCTAssertTrue(harness.has("Missing, unavailable"))
    }

    func testColdLaunchShowsOpeningAndRepeatedClicksShareOneResult() throws {
        let model = dockModel(widgets: [])
        let app = hostApp
        let savedRunning = DockSystemEffect.runningApplications
        let savedModifiers = DockSystemEffect.modifiers
        defer {
            DockSystemEffect.runningApplications = savedRunning
            DockSystemEffect.modifiers = savedModifiers
        }
        var running: [NSRunningApplication] = []
        DockSystemEffect.runningApplications = { running }
        DockSystemEffect.modifiers = { [] }
        var requests: [(Error?) -> Void] = []
        var errors: [String] = []
        model.openApplication = { _, completion in requests.append(completion) }
        model.reportApplicationError = { errors.append($0) }
        let tile = DockHarness(AppTile(app: app, model: model), size: CGSize(width: 80, height: 80))
        defer { tile.close() }
        func status() throws -> String? {
            DockHarness.get(try XCTUnwrap(tile.node(app.name)), "accessibilityValue") as? String
        }
        tile.press(app.name)
        XCTAssertEqual(try status(), "Opening")
        tile.press(app.name)
        XCTAssertEqual(requests.count, 1, "A cold app should receive one outstanding open request")
        for complete in requests { complete(CocoaError(.fileReadNoSuchFile)) }
        tile.spin()
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(try status(), "Ready to open")
        tile.press(app.name)
        XCTAssertEqual(requests.count, 2, "The user can retry a failed launch")
        running = [.current]
        requests.last?(nil)
        tile.spin()
        XCTAssertEqual(try status(), "Running")
        tile.press(app.name)
        XCTAssertEqual(requests.count, 3, "Clicking a running app still asks macOS to bring it forward")
        requests.last?(nil)
    }

    func testAppTileExposesRunningIndicatorToAssistiveTechnology() throws {
        let model = dockModel(widgets: [])
        let app = hostApp
        let saved = DockSystemEffect.runningApplications
        defer { DockSystemEffect.runningApplications = saved }
        var running: [NSRunningApplication] = []
        DockSystemEffect.runningApplications = { running }
        let tile = DockHarness(AppTile(app: app, model: model), size: CGSize(width: 80, height: 80))
        defer { tile.close() }
        func value() throws -> String? { DockHarness.get(try XCTUnwrap(tile.node(app.name)), "accessibilityValue") as? String }
        XCTAssertEqual(try value(), "Ready to open")
        running = [.current]
        model.objectWillChange.send()
        tile.spin()
        XCTAssertEqual(try value(), "Running")
    }

    func testAppMenuUpdatesOpenActionWhenRunningStateChanges() {
        let model = dockModel(widgets: [])
        let app = hostApp
        model.apps = [app]
        let savedRunning = DockSystemEffect.runningApplications
        defer { DockSystemEffect.runningApplications = savedRunning }
        var running: [NSRunningApplication] = []
        DockSystemEffect.runningApplications = { running }
        var launches: [URL] = []
        model.openApplication = { url, completion in launches.append(url); completion(nil) }
        // Render the menu content itself so AppKit's cached contextual menu cannot
        // stand in for reevaluating availability when an application starts or quits.
        let harness = DockHarness(VStack {
            AppTileMenu(app: app, model: model, windows: model.toolkit.windows, utilities: model.toolkit.utilities)
        }, size: CGSize(width: 400, height: 480))
        defer { harness.close() }
        XCTAssertTrue(harness.has("Open"))
        XCTAssertFalse(harness.has("Quit"))
        harness.press("Open")
        XCTAssertEqual(launches, [app.url])

        running = [.current]
        model.objectWillChange.send()
        harness.spin()
        XCTAssertFalse(harness.has("Open"), "a running app offers its window and quit actions")
        XCTAssertTrue(harness.has("Show All Windows"))
        XCTAssertTrue(harness.has("Quit"))

        running = []
        model.objectWillChange.send()
        harness.spin()
        XCTAssertTrue(harness.has("Open"), "Open must return after the application quits")
        XCTAssertFalse(harness.has("Show All Windows"))
        XCTAssertFalse(harness.has("Quit"))
        harness.press("Open")
        XCTAssertEqual(launches, [app.url, app.url])
        XCTAssertEqual(model.apps, [app], "running state changes must preserve the pinned app")
    }

    func testQuitMenuActionsAlwaysMatchTheChosenCommand() throws {
        let model = dockModel(widgets: [])
        let app = hostApp
        let previousModifiers = DockSystemEffect.modifiers
        defer { DockSystemEffect.modifiers = previousModifiers }
        DockSystemEffect.modifiers = { [] }
        let tile = DockHarness(AppTile(app: app, model: model), size: CGSize(width: 80, height: 80))
        defer { tile.close() }
        let menu = try XCTUnwrap(tile.menu(at: CGPoint(x: 40, y: 45)))
        let quit = try XCTUnwrap(menu.item(withTitle: "Quit"))

        // Keep the same open menu and its exact item. A late modifier must never
        // change the action behind a command which still identifies itself as Quit.
        DockSystemEffect.modifiers = { .option }
        menu.performActionForItem(at: menu.index(of: quit))
        guard case .terminate(let target)? = effects.last else { return XCTFail("Quit performed a different action after Option was pressed") }
        XCTAssertEqual(target.processIdentifier, getpid())
        if #available(macOS 15, *) {
            let force = try XCTUnwrap(menu.item(withTitle: "Force Quit"))
            XCTAssertTrue(force.isAlternate)
            XCTAssertEqual(force.keyEquivalentModifierMask, .option)
            XCTAssertEqual(menu.index(of: force), menu.index(of: quit) + 1)
            DockSystemEffect.modifiers = { [] }
            menu.performActionForItem(at: menu.index(of: force))
            guard case .forceTerminate(let target)? = effects.last else { return XCTFail("Force Quit performed a different action after Option was released") }
            XCTAssertEqual(target.processIdentifier, getpid())
        }
    }

    func testFixedQuitCommandsKeepTheirTitlesAndActionsWhenModifiersChange() throws {
        let model = dockModel(widgets: [])
        let app = hostApp
        let previousModifiers = DockSystemEffect.modifiers
        defer { DockSystemEffect.modifiers = previousModifiers }
        for force in [false, true] {
            DockSystemEffect.modifiers = { force ? .option : [] }
            let tile = DockHarness(Color.blue.contextMenu {
                AppTileMenu(app: app, model: model, windows: model.toolkit.windows, utilities: model.toolkit.utilities,
                            supportsLiveQuitAlternate: false)
            }, size: CGSize(width: 80, height: 80))
            defer { tile.close() }
            let menu = try XCTUnwrap(tile.menu(at: CGPoint(x: 40, y: 45)))
            let command = try XCTUnwrap(menu.item(withTitle: force ? "Force Quit" : "Quit"))
            XCTAssertNil(menu.item(withTitle: force ? "Quit" : "Force Quit"))
            DockSystemEffect.modifiers = { force ? [] : .option }
            let count = effects.count
            menu.performActionForItem(at: menu.index(of: command))
            XCTAssertEqual(effects.count, count + 1)
            switch effects.last {
            case .terminate(let target)?:
                XCTAssertFalse(force)
                XCTAssertEqual(target.processIdentifier, getpid())
            case .forceTerminate(let target)?:
                XCTAssertTrue(force)
                XCTAssertEqual(target.processIdentifier, getpid())
            default:
                XCTFail("The selected command must operate on its own running app")
            }
        }
    }

    func testAppTileActions() throws {
        let model = dockModel(widgets: [])
        var launched: [URL] = []
        model.openApplication = { url, completion in launched.append(url); completion(nil) }
        let app = hostApp
        // A fake Accessibility client: hover refreshes and window focus never reach real apps.
        let savedAX = AccessibilityClient.current, savedModifiers = DockSystemEffect.modifiers
        defer { AccessibilityClient.current = savedAX; DockSystemEffect.modifiers = savedModifiers }
        final class Activations { var pids: [pid_t] = [] }
        let activations = Activations()
        var client = AccessibilityClient()
        client.isTrusted = { true }
        client.runningApplications = { [] }
        client.set = { _, _, _ in .success }
        client.perform = { _, _ in .success }
        client.activate = { activations.pids.append($0.processIdentifier) }
        AccessibilityClient.current = client
        let harness = DockHarness(AppTile(app: app, model: model), size: CGSize(width: 80, height: 80))
        defer { harness.close() }
        let point = CGPoint(x: 40, y: 45)
        func hoverVisibleTile(_ tile: DockHarness) {
            // AppKit need not maintain SwiftUI hover regions for an offscreen window.
            tile.window.center()
            tile.window.acceptsMouseMovedEvents = true
            tile.window.orderFrontRegardless()
            tile.spin(0.1)
            tile.hover(CGPoint(x: 200, y: 200), entering: false)
            tile.hover(point, entering: true)
        }
        harness.click(point)
        XCTAssertEqual(launched, [app.url])
        DockSystemEffect.modifiers = { .command }
        harness.click(point)
        XCTAssertEqual(launched, [app.url], "Command-click must not launch the tile")
        if case .reveal(let urls)? = effects.last { XCTAssertEqual(urls, [app.url]) } else { XCTFail("Command-click should reveal the app") }
        DockSystemEffect.modifiers = { [] }
        hoverVisibleTile(harness)
        wait { !model.toolkit.windows.loading }
        harness.hover(CGPoint(x: 200, y: 200), entering: false)

        // Running: its windows lead, then the Mac Dock's actions, then DockGrove's extras.
        let element = AXUIElementCreateApplication(getpid())
        model.toolkit.windows.windows = [
            ManagedWindow(id: "report", owner: .current, element: element, title: WindowManager.windowTitle(app: NSRunningApplication.current.localizedName, window: "Report", fallback: "")),
            ManagedWindow(id: "bare", owner: .current, element: element, title: "Bare")
        ]
        harness.spin()
        let hide = NSRunningApplication.current.isHidden ? "Show" : "Hide"
        XCTAssertEqual(harness.menuTitles(at: point).filter { !$0.isEmpty }, ["Report", "Bare", "Options", "Show All Windows", hide, "Quit", "Replace app…", "Undo layout change", "Move left", "Move right"])
        harness.choose("Report", inMenuAt: point)
        XCTAssertEqual(model.toolkit.windows.selectedID, "report")
        XCTAssertEqual(activations.pids, [getpid()])
        harness.choose("Show All Windows", inMenuAt: point)
        if case .present(let window)? = effects.last {
            XCTAssertTrue(window === model.appPickerWindow)
            XCTAssertEqual(window.title, app.name + " windows")
        } else { XCTFail("Show All Windows should present a window") }
        model.appPickerWindow?.close()
        harness.choose("Replace app…", inMenuAt: point)
        if case .present(let window)? = effects.last { XCTAssertTrue(window === AppsLauncher.shared.panel) } else { XCTFail("Replace app… should present the launcher") }
        AppsLauncher.shared.close()
        harness.choose(hide, inMenuAt: point)
        if case .setHidden(let running, _)? = effects.last { XCTAssertEqual(running.processIdentifier, getpid()) } else { XCTFail("Hide should go through effects") }
        harness.choose("Quit", inMenuAt: point)
        if case .terminate(let running)? = effects.last { XCTAssertEqual(running.processIdentifier, getpid()) } else { XCTFail("Quit should go through effects") }
        DockSystemEffect.modifiers = { .option }
        hoverVisibleTile(harness)
        harness.hover(CGPoint(x: 200, y: 200), entering: false)
        harness.choose("Force Quit", inMenuAt: point)
        if case .forceTerminate(let running)? = effects.last { XCTAssertEqual(running.processIdentifier, getpid()) } else { XCTFail("Force Quit should go through effects") }
        DockSystemEffect.modifiers = { [] }
        let options = harness.menuItem(["Options"], at: point)?.submenu
        options?.update()
        XCTAssertEqual(options?.items.map(\.title), ["Keep in Dock", "Open at Login", "Show in Finder"])
        harness.choose(["Options", "Show in Finder"], inMenuAt: point)
        if case .reveal(let urls)? = effects.last { XCTAssertEqual(urls, [app.url]) } else { XCTFail("Reveal should go through effects") }

        // DockGrove's own Open at Login goes through SMAppService (faked), never System Events.
        let savedRead = AppLoginItems.read, savedWrite = AppLoginItems.write
        defer { AppLoginItems.read = savedRead; AppLoginItems.write = savedWrite }
        var scripted: [(String, Bool)] = []
        AppLoginItems.write = { url, on, done in scripted.append((url.lastPathComponent, on)); done(true) }
        var loginRequests: [Bool] = [], loginState = SMAppService.Status.notRegistered
        model.toolkit.utilities.setLoginItem = { on in loginRequests.append(on); loginState = on ? .enabled : .notRegistered }
        model.toolkit.utilities.loginStatus = { loginState }
        model.toolkit.utilities.loginEnabled = false
        harness.spin() // Re-render after replacing the real login state with the fixture.
        XCTAssertTrue(model.isDockGrove(app))
        XCTAssertEqual(harness.menuItem(["Options", "Open at Login"], at: point)?.state, .off)
        harness.choose(["Options", "Open at Login"], inMenuAt: point)
        XCTAssertEqual(loginRequests, [true])
        XCTAssertEqual(harness.menuItem(["Options", "Open at Login"], at: point)?.state, .on)
        harness.choose(["Options", "Open at Login"], inMenuAt: point)
        XCTAssertEqual(loginRequests, [true, false])
        XCTAssertTrue(scripted.isEmpty)

        // Keep in Dock is a checkmark that pins and unpins.
        XCTAssertEqual(harness.menuItem(["Options", "Keep in Dock"], at: point)?.state, .on)
        harness.choose(["Options", "Keep in Dock"], inMenuAt: point)
        XCTAssertFalse(model.apps.contains(app))
        harness.spin(0.1)
        XCTAssertEqual(harness.menuItem(["Options", "Keep in Dock"], at: point)?.state, .off)
        // A running app that is not pinned has no tile slot to replace.
        XCTAssertEqual(harness.menuTitles(at: point).filter { !$0.isEmpty && !["Report", "Bare"].contains($0) }, ["Options", "Show All Windows", hide, "Quit", "Undo layout change", "Move left", "Move right"])
        XCTAssertEqual(harness.menuItem(["Move left"], at: point)?.isEnabled, false)
        harness.choose("Undo layout change", inMenuAt: point)
        XCTAssertTrue(model.apps.contains(app))
        harness.choose("Redo layout change", inMenuAt: point)
        XCTAssertFalse(model.apps.contains(app))
        harness.choose("Undo layout change", inMenuAt: point)
        XCTAssertTrue(model.apps.contains(app))
        harness.spin(0.1)
        harness.choose(["Options", "Keep in Dock"], inMenuAt: point)
        harness.spin(0.1)
        harness.choose(["Options", "Keep in Dock"], inMenuAt: point)
        XCTAssertTrue(model.apps.contains(app))
        harness.choose("Move left", inMenuAt: point)
        XCTAssertNotEqual(model.apps.last, app)
        harness.choose("Move right", inMenuAt: point)
        XCTAssertEqual(model.apps.last, app)

        // Dropping a file opens it with the app.
        let fixture = try file("Dropped.txt")
        drop(filePasteboard([fixture]), at: point, in: harness)
        wait { !openFileEffects.isEmpty }
        XCTAssertEqual(openFileEffects.count, 1)

        // Not running: Open, and Options offers Remove from Dock.
        let idle = DockApp(url: scratch.appendingPathComponent("Idle.app"))
        model.apps.append(idle)
        let idleTile = DockHarness(AppTile(app: idle, model: model), size: CGSize(width: 80, height: 80))
        defer { idleTile.close() }
        XCTAssertEqual(idleTile.menuTitles(at: point).filter { !$0.isEmpty }, ["Options", "Open", "Replace app…", "Undo layout change", "Move left", "Move right"])
        let idleOptions = idleTile.menuItem(["Options"], at: point)?.submenu
        idleOptions?.update()
        XCTAssertEqual(idleOptions?.items.map(\.title), ["Remove from Dock", "Open at Login", "Show in Finder"])
        idleTile.choose("Open", inMenuAt: point)
        XCTAssertEqual(launched.last, idle.url)

        // Another app's Open at Login goes through the System Events seam (faked) and is remembered.
        XCTAssertFalse(model.isDockGrove(idle))
        XCTAssertEqual(idleTile.menuItem(["Options", "Open at Login"], at: point)?.state, .off)
        idleTile.choose(["Options", "Open at Login"], inMenuAt: point)
        XCTAssertEqual(scripted.map(\.0), ["Idle.app"]); XCTAssertEqual(scripted.map(\.1), [true])
        XCTAssertTrue(model.appLoginItems.contains(idle.id))
        XCTAssertEqual(model.defaults.stringArray(forKey: "appLoginItems"), [idle.id])
        idleTile.spin(0.1)
        XCTAssertEqual(idleTile.menuItem(["Options", "Open at Login"], at: point)?.state, .on)
        idleTile.choose(["Options", "Open at Login"], inMenuAt: point)
        XCTAssertFalse(model.appLoginItems.contains(idle.id))
        AppLoginItems.write = { _, _, done in done(false) }
        idleTile.choose(["Options", "Open at Login"], inMenuAt: point)
        XCTAssertFalse(model.appLoginItems.contains(idle.id))
        XCTAssertTrue(model.systemError?.contains("System Events") == true)

        // Once used, hovering re-reads login items, at most every half minute.
        var reads = 0
        AppLoginItems.read = { done in reads += 1; done(["/Applications/Elsewhere.app/", idle.url.path]) }
        AppLoginItems.lastRead = nil
        hoverVisibleTile(idleTile)
        idleTile.hover(CGPoint(x: 200, y: 200), entering: false)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.appLoginItems, ["/Applications/Elsewhere.app", idle.id])
        model.refreshLoginItems()
        XCTAssertEqual(reads, 1, "throttled")
        AppLoginItems.read = { done in reads += 1; done(nil) }
        model.refreshLoginItems(now: Date().addingTimeInterval(60))
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(model.appLoginItems.count, 2, "a refused read keeps the cache")
        model.defaults.removeObject(forKey: "appLoginItems")
        model.refreshLoginItems(now: Date().addingTimeInterval(120))
        XCTAssertEqual(reads, 2, "never read before Open at Login was used")
        idleTile.choose(["Options", "Remove from Dock"], inMenuAt: point)
        XCTAssertFalse(model.apps.contains(idle))
    }

    func testKeyboardOpensPinnedAppsWidgetsAndShelfAcrossPages() throws {
        let model = dockModel(widgets: ["spacer", "separator", "notes", "focus", "pet"])
        model.showApplicationsStack = true
        model.showClock = true
        model.showUsageCard = true
        model.toolkit.showRunning = false
        let panel = DockPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 150),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DockView(model: model))
        let harness = DockHarness(view: host, size: host.fittingSize, window: panel)
        defer {
            model.companionWindow?.close()
            model.toolkit.windows.overviewWindow?.close()
            harness.close()
        }
        let firstApp = try XCTUnwrap(model.apps.first)
        var launched: [URL] = []
        var settings = 0
        model.openApplication = { url, done in launched.append(url); done(nil) }
        model.settingsAction = { settings += 1 }
        let oldMenus = DockContextMenu.present
        var menus: [[String]] = []
        DockContextMenu.present = { menu, _, _ in menus.append(menu.items.map(\.title)) }
        defer { DockContextMenu.present = oldMenus }
        func begin() {
            model.keyboard.begin()
            panel.focusForKeyboard()
            harness.spin()
        }
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], settle: Bool = true) {
            let chars: String
            switch code {
            case 36: chars = "\r"
            case 48: chars = "\t"
            case 49: chars = " "
            case 53: chars = "\u{1b}"
            case 123: chars = "\u{f702}"
            default: chars = "\u{f703}"
            }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            panel.sendEvent(event)
            if settle { harness.spin(0.03) }
        }
        func move(to id: String, line: UInt = #line) {
            var visited = Set<String>()
            while let current = model.keyboard.selection, current != id, visited.insert(current).inserted { key(124) }
            XCTAssertEqual(model.keyboard.selection, id, line: line)
            XCTAssertTrue(visited.isDisjoint(with: ["spacer", "separator"]), line: line)
        }
        begin()
        XCTAssertEqual(model.keyboard.selection, DockEntry.applicationsID)
        key(48); key(48, .shift)
        XCTAssertEqual(model.keyboard.selection, DockEntry.applicationsID)
        key(123)
        XCTAssertEqual(model.keyboard.selection, DockKeyboardNavigation.settings)
        key(36)
        XCTAssertEqual(settings, 1)
        XCTAssertFalse(model.keyboard.active)
        begin()
        move(to: "app:" + firstApp.id)
        key(36)
        XCTAssertEqual(launched, [firstApp.url])
        XCTAssertFalse(model.keyboard.active)
        begin()
        move(to: DockEntry.applicationsID)
        XCTAssertNil(model.tileFrames["pet"], "The pet lives on another page")
        var traversed = Set<String>()
        while let current = model.keyboard.selection, current != "pet", traversed.insert(current).inserted {
            key(124, settle: false)
        }
        XCTAssertEqual(model.keyboard.selection, "pet")
        XCTAssertNil(model.tileFrames["pet"], "SwiftUI has not mounted the selected page yet")
        key(49, settle: false)
        XCTAssertNotNil(model.companionWindow, "Opening a separate playroom window does not require a mounted tile")
        begin()
        move(to: DockKeyboardNavigation.windows)
        model.theme = "Graphite"
        key(36)
        let overview = try XCTUnwrap(model.toolkit.windows.overviewWindow)
        XCTAssertEqual(overview.appearance?.name, .darkAqua)
        begin()
        move(to: "clock")
        key(36)
        XCTAssertTrue(menus.last?.contains("Date & Time Settings…") == true, "Keyboard opens the clock menu: \(menus)")
        begin()
        move(to: "add")
        key(36)
        XCTAssertTrue(menus.last?.contains("Browse Widgets…") == true, "Keyboard opens the Add options: \(menus)")
        begin()
        move(to: DockEntry.applicationsID)
        XCTAssertNil(model.tileFrames["notes"], "Notes lives on another page")
        var beforeNotes = Set<String>()
        while let current = model.keyboard.selection, current != "notes", beforeNotes.insert(current).inserted {
            key(124, settle: false)
        }
        XCTAssertEqual(model.keyboard.selection, "notes")
        XCTAssertNil(model.tileFrames["notes"])
        let windowsBeforeNotes = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        key(36, settle: false)
        // The Notes popover needs the tile's new position as its anchor.
        let deadline = Date().addingTimeInterval(2)
        func newPopover() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && !windowsBeforeNotes.contains(ObjectIdentifier($0)) }
        }
        while newPopover() == nil, Date() < deadline { harness.spin(0.02) }
        let notesPopover = try XCTUnwrap(newPopover(), "Rapid cross-page Return presents the Notes popover")
        XCTAssertNotNil(model.tileFrames["notes"])
        XCTAssertFalse(model.keyboard.active)
        notesPopover.orderOut(nil)
        begin()
        move(to: "usage")
        let visibleBeforeUsage = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        key(36)
        harness.spin(0.3)
        let usagePopover = NSApp.windows.first { $0.isVisible && !visibleBeforeUsage.contains(ObjectIdentifier($0)) }
        XCTAssertNotNil(usagePopover, "Return opens the usage details popover")
        usagePopover?.orderOut(nil)
        begin()
        key(53)
        XCTAssertFalse(model.keyboard.active)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertEqual(launched.count, 1)
    }

    func testOptionArrowsMoveTheFocusedPinAcrossPagesAndRespectFixedControls() throws {
        let model = dockModel(widgets: ["notes", "tasks"])
        let app = try XCTUnwrap(model.apps.first)
        let id = "app:" + app.id
        model.apps = [app]
        model.persistApps()
        model.showApplicationsStack = true
        model.showClock = false
        model.showUsageCard = false
        model.entryOrder = [id, "notes", "tasks", "add"]
        let initial = model.studioEntries.map(\.id)
        let panel = DockPanel(contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 160),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DockView(model: model, screenLookup: { _ in nil }))
        let harness = DockHarness(view: host, size: host.fittingSize, window: panel)
        defer { harness.close() }
        let keys = model.keyboard
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let character = code == 123 ? "\u{f702}" : code == 124 ? "\u{f703}" : "\r"
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
            panel.sendEvent(event)
            harness.spin()
        }
        key(124, .option)
        XCTAssertTrue(model.studioHistory.isEmpty)
        keys.begin()
        panel.focusForKeyboard()
        harness.spin()
        XCTAssertEqual(keys.selection, DockEntry.applicationsID)
        key(124, .option)
        XCTAssertEqual(keys.reorderFeedback, "This Dock control stays in place.")
        key(124)
        XCTAssertEqual(keys.selection, id)
        XCTAssertNil(keys.reorderFeedback)
        key(123, .option)
        XCTAssertEqual(keys.reorderFeedback, "\(app.name) is already the first pinned item.")
        XCTAssertTrue(model.studioHistory.isEmpty)
        key(124, .option)
        XCTAssertEqual(model.studioEntries.map(\.id), ["notes", id, "tasks"])
        XCTAssertEqual(keys.selection, id)
        XCTAssertNotNil(model.tileFrames[id], "The selected app follows its new page")
        XCTAssertNil(model.tileFrames[DockEntry.applicationsID])
        XCTAssertEqual(keys.reorderFeedback, "\(app.name), position 2 of 3 pinned items.")
        XCTAssertEqual(DockModel(defaults: model.defaults).studioEntries.map(\.id), ["notes", id, "tasks"])
        key(124, .option)
        key(124, .option)
        XCTAssertEqual(keys.reorderFeedback, "\(app.name) is already the last pinned item.")
        XCTAssertEqual(model.studioHistory.count, 2)
        key(124)
        XCTAssertEqual(keys.selection, "add")
        key(123, .option)
        XCTAssertEqual(model.studioHistory.count, 2)
        key(123)
        XCTAssertEqual(keys.selection, id)
        key(123, .option)
        XCTAssertEqual(model.studioEntries.map(\.id), ["notes", id, "tasks"])
        model.undoStudioLayout()
        model.undoStudioLayout()
        model.undoStudioLayout()
        XCTAssertEqual(DockModel(defaults: model.defaults).studioEntries.map(\.id), initial)
        harness.spin()
        key(124)
        XCTAssertEqual(keys.selection, "notes")
        key(123, .option)
        XCTAssertEqual(model.studioEntries.map(\.id), ["notes", id, "tasks"])
        XCTAssertNotNil(model.tileFrames["notes"])
        model.undoStudioLayout()
        harness.spin()
        key(123)
        XCTAssertEqual(keys.selection, id)
        key(124, [.command, .option])
        XCTAssertEqual(model.studioEntries.map(\.id), initial)
        var opened: URL?
        model.openApplication = { url, done in opened = url; done(nil) }
        key(36)
        XCTAssertEqual(opened, app.url)
        XCTAssertFalse(keys.active)
        XCTAssertNil(keys.reorderFeedback)
    }

    func testKeyboardReorderFeedbackForSinglePinAndTemporaryApp() {
        let model = dockModel(widgets: ["notes"])
        model.apps = []
        model.showUsageCard = false
        model.showClock = false
        let keys = model.keyboard
        keys.layout(pages: [["notes", "app:/Temporary.app"]], currentPage: 0, unlocked: true)
        keys.begin()
        XCTAssertEqual(keys.reorderSelection(earlier: false, in: model), "Quick note is the only pinned item.")
        keys.move(1)
        XCTAssertEqual(keys.reorderSelection(earlier: true, in: model), "Pin this app to move it with the keyboard.")
        keys.activate("app:/Temporary.app", mounted: false) {}
        XCTAssertNil(keys.reorderSelection(earlier: true, in: model))
        XCTAssertTrue(model.studioHistory.isEmpty)
    }

    func testFocusedDockTileOpensItsOwnShortcutMenuAndKeepsSelection() throws {
        let model = dockModel(widgets: ["notes", "focus", "pet"])
        model.showApplicationsStack = false
        model.toolkit.showRunning = false
        let app = try XCTUnwrap(model.apps.first)
        let panel = DockPanel(contentRect: CGRect(x: -20000, y: -20000, width: 600, height: 150),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DockView(model: model))
        let harness = DockHarness(view: host, size: host.fittingSize, window: panel)
        defer { harness.close() }
        var launches = 0
        model.openApplication = { _, done in launches += 1; done(nil) }
        var menus: [NSMenu] = []
        let show = DockContextMenu.present
        DockContextMenu.present = { menu, _, _ in menus.append(menu) }
        defer { DockContextMenu.present = show }
        // Count any menu AppKit displays by itself as well. Cancel its modal tracking
        // in-process so the test never clicks a real application or changes user preferences.
        let watching = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                if let menu = note.object as? NSMenu { menus.append(menu); menu.cancelTrackingWithoutAnimation() }
            }
        }
        defer { NotificationCenter.default.removeObserver(watching) }
        func showMenu() {
            if #available(macOS 15.0, *) {
                _ = panel.tryToPerform(#selector(NSResponder.showContextMenuForSelection(_:)), with: nil)
            } else {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
                panel.sendEvent(event)
            }
            harness.spin()
        }
        model.keyboard.begin()
        panel.focusForKeyboard()
        harness.spin()
        let appID = "app:" + app.id
        XCTAssertEqual(model.keyboard.selection, appID)
        showMenu()
        XCTAssertTrue(menus.last?.items.contains { $0.title == "Replace app…" } == true, "The app shortcut menu should open")
        XCTAssertTrue(model.keyboard.active)
        XCTAssertEqual(model.keyboard.selection, appID)
        XCTAssertEqual(launches, 0)
        var visited = Set<String>()
        while let id = model.keyboard.selection, id != "pet", visited.insert(id).inserted {
            model.keyboard.move(1); harness.spin()
        }
        XCTAssertEqual(model.keyboard.selection, "pet")
        showMenu()
        let widget = try XCTUnwrap(menus.last)
        let species = try XCTUnwrap(widget.item(withTitle: "Choose companion")?.submenu)
        let labels = species.items.map(\.title)
        for animal in Companion.animals { XCTAssertTrue(labels.contains(Companion.displayName(animal)), "\(labels)") }
        let fox = try XCTUnwrap(species.item(withTitle: "Fox"))
        species.performActionForItem(at: species.index(of: fox))
        harness.spin()
        XCTAssertEqual(model.toolkit.pet.animal, "Fox")
        XCTAssertEqual(Companion(defaults: model.defaults).animal, "Fox")
        XCTAssertNil(model.companionWindow, "Changing a companion should keep the Dock in place")
        let playroom = widget.indexOfItem(withTitle: "Open Companion Playroom")
        XCTAssertNotEqual(playroom, -1)
        let remove = widget.indexOfItem(withTitle: "Remove from Dock")
        XCTAssertNotEqual(remove, -1, "The focused widget has its own editing commands")
        if remove >= 0 { widget.performActionForItem(at: remove); harness.spin() }
        XCTAssertFalse(model.toolkit.enabled.contains("pet"))
        XCTAssertNil(model.companionWindow, "Opening the pet menu must not launch its playroom")
        XCTAssertTrue(model.keyboard.active)
        XCTAssertNotEqual(model.keyboard.selection, "pet", "A removed tile cannot keep selection")
        // Add it back, invoke the same menu from the keyboard, and use the named action.
        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .widget, value: "pet")))
        harness.spin()
        visited.removeAll()
        while let id = model.keyboard.selection, id != "pet", visited.insert(id).inserted {
            model.keyboard.move(1); harness.spin()
        }
        XCTAssertEqual(model.keyboard.selection, "pet")
        showMenu()
        let restoredMenu = try XCTUnwrap(menus.last)
        let openPlayroom = try XCTUnwrap(restoredMenu.item(withTitle: "Open Companion Playroom"))
        restoredMenu.performActionForItem(at: restoredMenu.index(of: openPlayroom))
        harness.spin()
        let room = try XCTUnwrap(model.companionWindow)
        XCTAssertEqual(room.title, "Companion Playroom")
        room.close()
        let count = menus.count
        panel.orderOut(nil)
        showMenu()
        XCTAssertEqual(menus.count, count, "An idle Dock cannot intercept shortcut menu requests")
    }

    private func focusedMenuFixture(_ model: DockModel) -> (DockPanel, DockHarness) {
        model.showApplicationsStack = false
        model.toolkit.showRunning = false
        let panel = DockPanel(contentRect: CGRect(x: -20000, y: -20000, width: 600, height: 150),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // A tracking menu belongs on the display with its Dock. The real Dock stays
        // visible while AppKit changes focus for its menu.
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: DockView(model: model))
        let harness = DockHarness(view: host, size: host.fittingSize, window: panel)
        panel.center()
        // The Dock is a nonactivating panel. It can receive keyboard events while
        // another app is frontmost, so wait for the panel itself to acquire focus.
        panel.focusForKeyboard()
        wait { panel.isKeyWindow }
        model.keyboard.begin()
        wait { model.keyboard.selection != nil }
        XCTAssertTrue(panel.isKeyWindow && model.keyboard.active)
        return (panel, harness)
    }

    func testMacContextMenuKeyAndAccessibilityShowMenuForAppAndWidget() throws {
        let model = dockModel(widgets: ["pet"])
        let app = try XCTUnwrap(model.apps.first)
        let (panel, harness) = focusedMenuFixture(model)
        defer { harness.close() }
        var opened: [[String]] = []
        var sendEscape = false
        var postedEscape: NSEvent?
        var trackedMenu: NSMenu?
        var dismissTimer: Timer?
        var escapeTimeout: Timer?
        var escapeTimedOut = false
        var finishedMenus = 0
        var focusChanges: [String] = []
        let observations = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    let window = note.object as? NSWindow
                    let sender = window === panel ? "Dock" : window.map { NSStringFromClass(type(of: $0)) } ?? "test app"
                    focusChanges.append("\(name.rawValue) from \(sender), Dock key=\(panel.isKeyWindow)")
                }
            }
        }
        defer { observations.forEach(NotificationCenter.default.removeObserver) }
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard trackedMenu == nil, let menu = note.object as? NSMenu else { return }
                trackedMenu = menu
                opened.append(menu.items.map(\.title))
                if sendEscape {
                    // AppKit can end tracking on a focus transfer before a tracking-mode
                    // timer ever fires. Put this key first as soon as the real menu opens.
                    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                    postedEscape = escape
                    NSApp.postEvent(escape, atStart: true)
                    let timeout = Timer(timeInterval: 0.8, repeats: false) { _ in
                        MainActor.assumeIsolated { escapeTimedOut = true; menu.cancelTrackingWithoutAnimation() }
                    }
                    escapeTimeout = timeout
                    RunLoop.main.add(timeout, forMode: .eventTracking)
                    RunLoop.main.add(timeout, forMode: .common)
                } else {
                    let dismiss = Timer(timeInterval: 0, repeats: false) { _ in
                        MainActor.assumeIsolated {
                            if trackedMenu === menu { menu.cancelTrackingWithoutAnimation() }
                        }
                    }
                    dismissTimer = dismiss
                    RunLoop.main.add(dismiss, forMode: .eventTracking)
                }
            }
        }
        // Native menus can also be cancelled by AppKit. A pending test Escape must
        // never escape its tracking session and dismiss the underlying Dock.
        let finished = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, trackedMenu === menu else { return }
                dismissTimer?.invalidate()
                escapeTimeout?.invalidate()
                trackedMenu = nil
                finishedMenus += 1
            }
        }
        defer {
            dismissTimer?.invalidate()
            escapeTimeout?.invalidate()
            NotificationCenter.default.removeObserver(watch)
            NotificationCenter.default.removeObserver(finished)
        }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if #available(macOS 15.0, *) {
            sendEscape = true
            panel.contextMenuKeyDown(event)
            escapeTimeout?.invalidate()
            sendEscape = false
            let escape = try XCTUnwrap(postedEscape, "The menu must start tracking before sending Escape. \(focusChanges)")
            // If an independent dismissal won, remove only our exact queued event
            // before it can reach the Dock. The test still requires real consumption.
            if let pending = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: false),
               pending.keyCode == escape.keyCode && pending.timestamp == escape.timestamp {
                _ = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true)
                XCTFail("AppKit closed the menu before consuming the posted Escape. \(focusChanges)")
            }
            XCTAssertNil(trackedMenu, "AppKit must end this menu’s tracking session")
            XCTAssertFalse(escapeTimedOut, "A real Escape event closes AppKit's tracking menu")
            XCTAssertTrue(opened.last?.contains("Replace app…") == true, "The system shortcut or hardware Menu key opens the app menu")
            XCTAssertTrue(model.keyboard.active, "Cancelling the system menu should keep the Dock selection; panel key=\(panel.isKeyWindow). \(focusChanges)")
        }
        let node = try XCTUnwrap(harness.node(app.name))
        let showMenu = NSSelectorFromString("accessibilityPerformShowMenu")
        XCTAssertTrue(node.responds(to: showMenu))
        opened = []
        func showAccessibleMenu(_ node: NSObject) {
            let previousCount = finishedMenus
            _ = node.perform(showMenu)
            // AX can deliver the request asynchronously. Assert at the end of the
            // requested menu, before unrelated desktop events can take focus.
            wait { finishedMenus > previousCount }
            XCTAssertGreaterThan(finishedMenus, previousCount, "\(focusChanges)")
        }
        showAccessibleMenu(node)
        XCTAssertTrue(opened.last?.contains("Replace app…") == true, "The native Accessibility ShowMenu action should present the same app menu")
        XCTAssertTrue(model.keyboard.active, "Cancelling Accessibility ShowMenu should keep the Dock selection; panel key=\(panel.isKeyWindow). \(focusChanges)")
        opened = []
        panel.systemProvidesMenuShortcut = false // Sonoma lacks AppKit’s system-wide menu-key routing.
        panel.sendEvent(event)
        XCTAssertTrue(opened.last?.contains("Replace app…") == true, "Control-Return opens the menu on the older event path. \(focusChanges)")
        XCTAssertEqual(model.keyboard.selection, "app:" + app.id, "Dismissing a shortcut menu preserves keyboard selection. \(focusChanges)")
        var visited = Set<String>()
        while let id = model.keyboard.selection, id != "pet", visited.insert(id).inserted {
            model.keyboard.move(1); harness.spin()
        }
        let pet = model.toolkit.pet
        let petButton = try XCTUnwrap(harness.node("\(pet.displayName), \(pet.state.mood). Open companion care."), "\(focusChanges)")
        XCTAssertTrue(petButton.responds(to: showMenu))
        opened = []
        showAccessibleMenu(petButton)
        XCTAssertTrue(opened.last?.contains("Open Companion Playroom") == true, "The widget’s accessibility action should show its editing commands. Received \(opened)")
        XCTAssertNil(model.companionWindow)
    }

    func testLeavingAnOpenShortcutMenuEndsDockNavigation() throws {
        let model = dockModel(widgets: [])
        let (panel, harness) = focusedMenuFixture(model)
        defer { harness.close() }

        // Like an independent app's utility panel, this window can take actual
        // keyboard focus even when the XCTest host itself is in the background.
        let otherWindow = NSPanel(contentRect: NSRect(x: 30, y: 75, width: 180, height: 80),
                                  styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        otherWindow.hidesOnDeactivate = false
        defer { otherWindow.close() }
        var transferStarted = false
        var tookFocus = false
        let keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                                 object: otherWindow, queue: nil) { _ in
            MainActor.assumeIsolated { if transferStarted { tookFocus = true } }
        }
        defer { NotificationCenter.default.removeObserver(keyObserver) }
        var dismissMenu: Timer?
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard !transferStarted, let menu = note.object as? NSMenu else { return }
                // AppKit may finish tracking before a timer's first turn. Request
                // the real focus change while the menu is known to be open.
                transferStarted = true
                otherWindow.makeKeyAndOrderFront(nil)
                tookFocus = tookFocus || otherWindow.isKeyWindow
                let dismiss = Timer(timeInterval: 0, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                dismissMenu = dismiss
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { dismissMenu?.invalidate(); NotificationCenter.default.removeObserver(observer) }
        panel.systemProvidesMenuShortcut = false
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertNotNil(model.keyboard.selection)
        panel.sendEvent(event)
        wait { tookFocus && !model.keyboard.active }
        XCTAssertTrue(transferStarted, "The shortcut must open a native tracking menu")
        XCTAssertTrue(tookFocus, "The requested transfer must make the other window key")
        XCTAssertFalse(model.keyboard.active)
        XCTAssertNil(model.keyboard.selection)

        panel.makeKeyAndOrderFront(nil)
        wait { panel.isKeyWindow }
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertFalse(model.keyboard.active, "Regaining focus alone must not restart keyboard navigation")
        XCTAssertNil(model.keyboard.selection)
    }

    func testKeyboardHandlesAChangingLayoutWithoutOpeningAStaleTile() {
        let keys = DockKeyboardNavigation()
        keys.begin()
        XCTAssertNil(keys.selection, "A newly revealed Dock can populate after the command arrives")
        keys.layout(pages: [["first"], ["next"]], currentPage: 1, unlocked: true)
        XCTAssertEqual(keys.selection, "next")
        var opened = 0
        keys.activate("next", mounted: false) { opened += 1 }
        keys.tileAppeared("next")
        keys.end() // Escape or a focus change before the view finished mounting.
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        XCTAssertEqual(opened, 0)

        keys.begin()
        keys.activate("next", mounted: false) { opened += 1 }
        keys.layout(pages: [[]], currentPage: 0, unlocked: false)
        keys.tileAppeared("next")
        XCTAssertEqual(keys.selection, DockKeyboardNavigation.activation)
        keys.move(-1)
        XCTAssertEqual(keys.selection, DockKeyboardNavigation.settings)
        keys.move(1)
        XCTAssertEqual(keys.selection, DockKeyboardNavigation.activation)
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        XCTAssertEqual(opened, 0, "A revoked or removed tile cannot open when an old render callback arrives")
    }

    func testFittedDockLeavesBothEndTilesFullyVisible() throws {
        let model = dockModel(widgets: [])
        model.apps = [hostApp]
        model.showApplicationsStack = false
        model.showClock = false
        model.showUsageCard = false
        model.widthFraction = 1
        model.fitToolbarToContent = true
        let view = NSHostingView(rootView: DockView(model: model))
        let harness = DockHarness(view: view, size: view.fittingSize)
        defer { harness.close() }
        let firstTile = try XCTUnwrap(model.tileFrames["app:" + hostApp.id])
        let lastTile = try XCTUnwrap(model.tileFrames["add"])
        let previous = try XCTUnwrap(harness.frame("Previous Dock page"))
        let next = try XCTUnwrap(harness.frame("Next Dock page"))
        XCTAssertGreaterThanOrEqual(firstTile.minX - previous.maxX, 7.5, "No leading edge of the first tile gets clipped")
        XCTAssertGreaterThanOrEqual(next.minX - lastTile.maxX, 7.5, "The last tile fits within the same page")
    }

    func testWindowShelfButtonKeepsItsAccessibleTargetAtEveryDockSize() throws {
        let model = dockModel(widgets: [])
        defer { model.toolkit.windows.overviewWindow?.close() }
        for (size, appearance) in [(32.0, NSAppearance.Name.aqua), (48, .darkAqua), (64, .accessibilityHighContrastDarkAqua)] {
            let view = WindowShelfButton(model: model, dockIconSize: size).buttonStyle(.plain)
            let harness = DockHarness(view, size: CGSize(width: 90, height: 70))
            defer { harness.close() }
            harness.window.appearance = NSAppearance(named: appearance)
            harness.spin()
            let frame = try XCTUnwrap(harness.frame("Open and minimized windows"))
            XCTAssertGreaterThanOrEqual(frame.width, 44)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            harness.hover(center, entering: true)
            harness.hover(center, entering: false)
            XCTAssertTrue(harness.press("Open and minimized windows"))
            XCTAssertNotNil(model.toolkit.windows.overviewWindow)
        }
    }

    func testAddTileMenu() throws {
        let model = dockModel(widgets: [])
        model.widthFraction = 1
        model.toolkit.showRunning = false
        let host = WidgetHost(DockView(model: model), width: 1000, height: 140)
        defer { host.close() }
        let delegate = AppDelegate(arguments: ["DockGrove", "--ui-test"], preferences: model.defaults)
        delegate.settings = NSWindow()
        delegate.settings.isReleasedWhenClosed = false
        defer { delegate.settings.close() }
        model.settingsAction = { delegate.showSettings() }
        var requests: [StudioSection] = []
        let subscription = model.studioSectionRequests.sink { requests.append($0) }
        defer { subscription.cancel() }
        host.choose("Browse Widgets…", in: "Add to Dock")
        XCTAssertEqual(requests, [.library])
        if case .present(let window)? = effects.last { XCTAssertTrue(window === delegate.settings) } else { XCTFail("Browsing should present the primary Dock's settings") }
        host.choose("Add App…", in: "Add to Dock")
        XCTAssertNotNil(AppsLauncher.shared.panel)
        XCTAssertEqual(AppsLauncher.shared.mode, .add)
        AppsLauncher.shared.close()
    }

    func testDockBarMenu() throws {
        let model = dockModel(widgets: [])
        model.widthFraction = 1
        model.toolkit.showRunning = false
        var settings = 0
        model.settingsAction = { settings += 1 }
        var requests: [StudioSection] = []
        let routes = model.studioSectionRequests.sink { requests.append($0) }
        defer { routes.cancel() }
        let dock = DockHarness(DockView(model: model), size: CGSize(width: 900, height: 160))
        dock.resize(dock.host.fittingSize)
        dock.chooseAnywhere("Dock Settings…")
        XCTAssertEqual(settings, 1)
        dock.close()

        let harness = DockHarness(Color.clear.frame(width: 200, height: 100).contentShape(Rectangle()).contextMenu { DockBarMenu(model: model, kit: model.toolkit) }, size: CGSize(width: 200, height: 100))
        defer { harness.close() }
        let point = CGPoint(x: 100, y: 50)
        model.toolkit.autoHide = false
        model.toolkit.edge = "Bottom"
        var restores = 0
        model.restoreAppleDockAction = { restores += 1 }
        XCTAssertEqual(harness.menuTitles(at: point), ["Add App…", "Browse Widgets…", "Dock Appearance…", "", "Turn Hiding On", "Position on Screen", "", "Restore Apple Dock…", "Dock Settings…"])
        XCTAssertEqual(harness.menuItem(["Restore Apple Dock…"], at: point)?.isEnabled, false, "nothing to restore yet")
        model.appleDockModified = true
        harness.spin()
        XCTAssertEqual(harness.menuItem(["Restore Apple Dock…"], at: point)?.isEnabled, true, "saved originals enable restore")
        harness.choose("Restore Apple Dock…", inMenuAt: point)
        XCTAssertEqual(restores, 1)
        model.appleDockModified = false
        harness.choose("Turn Hiding On", inMenuAt: point)
        XCTAssertTrue(model.toolkit.autoHide)
        harness.choose("Turn Hiding Off", inMenuAt: point)
        XCTAssertFalse(model.toolkit.autoHide)
        XCTAssertEqual(harness.menuItem(["Position on Screen", "Bottom"], at: point)?.state, .on)
        for edge in ["Top", "Floating", "Bottom"] {
            harness.choose(["Position on Screen", edge], inMenuAt: point)
            XCTAssertEqual(model.toolkit.edge, edge)
        }
        model.replacingDock = true
        harness.spin()
        let position = harness.menuItem(["Position on Screen"], at: point), top = harness.menuItem(["Position on Screen", "Top"], at: point)
        XCTAssertTrue(position?.isEnabled == false || top?.isEnabled == false, "a replacement Dock stays at the bottom")
        XCTAssertEqual(harness.menuItem(["Restore Apple Dock…"], at: point)?.isEnabled, true, "replacing enables restore")
        harness.choose("Dock Settings…", inMenuAt: point)
        XCTAssertEqual(settings, 2)
        let pinned = model.apps
        harness.choose("Add App…", inMenuAt: point)
        XCTAssertNotNil(AppsLauncher.shared.panel)
        XCTAssertEqual(AppsLauncher.shared.mode, .add)
        AppsLauncher.shared.close()
        XCTAssertEqual(model.apps, pinned, "closing the picker keeps existing pins")
        for title in ["Browse Widgets…", "Dock Appearance…", "Browse Widgets…"] {
            harness.choose(title, inMenuAt: point)
        }
        XCTAssertEqual(requests, [.library, .appearance, .library])
        XCTAssertEqual(settings, 5, "each command brings the studio forward")
        model.isAdditionalDock = true
        model.objectWillChange.send()
        harness.spin()
        XCTAssertFalse(harness.menuTitles(at: point).contains("Restore Apple Dock…"), "additional docks don't own Apple's Dock")
    }

    func testUsageTileMenu() throws {
        let model = dockModel(widgets: [])
        model.fetchUsage = { _ in throw UsageError.service }
        var settings = 0
        model.settingsAction = { settings += 1 }
        let harness = DockHarness(UsageTile(model: model), size: CGSize(width: 220, height: 90))
        defer { harness.close() }
        let point = CGPoint(x: 110, y: 45)
        XCTAssertEqual(harness.menuTitles(at: point), ["Refresh Usage", "Account Settings…", "", "Remove from Dock"])
        harness.choose("Refresh Usage", inMenuAt: point)
        wait { !model.fetching }
        harness.choose("Account Settings…", inMenuAt: point)
        XCTAssertEqual(settings, 1)
        XCTAssertTrue(model.codexConnectionSelected)
        harness.choose("Remove from Dock", inMenuAt: point)
        XCTAssertFalse(model.showUsageCard)
        model.undoStudioLayout()
        XCTAssertTrue(model.showUsageCard)
    }

    func testSpacerSeparatorAndClockMenus() throws {
        let model = dockModel(widgets: ["spacer", "separator"])
        model.toolkit.showRunning = false
        model.showUsageCard = false
        model.widthFraction = 1 // one page, so the clock is on screen
        let dock = DockHarness(DockView(model: model, screenLookup: { _ in nil }), size: CGSize(width: 1500, height: 160))
        dock.resize(dock.host.fittingSize)
        dock.spin(0.2)
        func point(_ id: String) -> CGPoint? { model.tileFrames[id].map { dock.windowPoint(CGPoint(x: $0.midX, y: $0.midY)) } }
        for id in ["spacer", "separator"] {
            guard let at = point(id) else { XCTFail("No \(id) tile in \(model.tileFrames.keys)"); continue }
            XCTAssertEqual(dock.menuTitles(at: at), ["Remove from Dock", "", "Move earlier", "Move later"], id)
        }
        if let clock = point("clock") {
            XCTAssertEqual(dock.menuTitles(at: clock), ["Date & Time Settings…", "", "Remove from Dock"])
            dock.choose("Date & Time Settings…", inMenuAt: clock)
            if case .open(let url)? = effects.last { XCTAssertEqual(url, DockClockMenu.settingsURL) } else { XCTFail("Clock settings should open through effects") }
            dock.choose("Remove from Dock", inMenuAt: clock)
            XCTAssertFalse(model.showClock)
            model.undoStudioLayout()
            XCTAssertTrue(model.showClock)
        } else { XCTFail("No clock tile") }
        dock.close()

        let harness = DockHarness(Color.clear.frame(width: 120, height: 80).contentShape(Rectangle()).contextMenu { DockWidgetLayoutCommands(kind: .separator, model: model) }, size: CGSize(width: 120, height: 80))
        defer { harness.close() }
        let point = CGPoint(x: 60, y: 40)
        XCTAssertEqual(harness.menuTitles(at: point), ["Remove from Dock", "", "Move earlier", "Move later"])
        harness.choose("Move later", inMenuAt: point)
        XCTAssertEqual(model.studioEntries.last?.id, "separator", "the spacer can move past the clock")
        XCTAssertEqual(harness.menuItem(["Move later"], at: point)?.isEnabled, false)
        XCTAssertEqual(model.toolkit.enabled, ["spacer", "separator"])
        harness.choose("Move earlier", inMenuAt: point)
        harness.choose("Move earlier", inMenuAt: point)
        XCTAssertEqual(model.toolkit.enabled, ["separator", "spacer"])
        harness.choose("Remove from Dock", inMenuAt: point)
        XCTAssertEqual(model.toolkit.enabled, ["spacer"])
        model.undoStudioLayout()
        XCTAssertEqual(model.toolkit.enabled, ["separator", "spacer"])
    }

    func testMixedLayoutMovePreservesUnavailableSlots() throws {
        let storedWidgets = ["focus", "focus", "offline-widget", "notes"]
        let model = dockModel(widgets: storedWidgets)
        model.toolkit.showRunning = false
        model.showUsageCard = false
        let app = "app:" + (try XCTUnwrap(model.apps.first)).id
        let original = ["clock", "unavailable-widget", "focus", "add", app, "notes"]
        model.entryOrder = original
        XCTAssertFalse(model.canMoveStudioEntry("clock", by: -1))
        XCTAssertFalse(model.moveStudioEntry("add", by: 1))
        XCTAssertFalse(model.moveStudioEntry("unavailable-widget", by: 1))
        XCTAssertFalse(model.moveStudioEntry("focus", by: 0))
        XCTAssertFalse(model.moveStudioEntry("focus", by: .max))
        XCTAssertTrue(model.studioHistory.isEmpty)
        let previous = model.studioEntries.map(\.id)
        XCTAssertTrue(model.canMoveStudioEntry("focus", by: 1))
        XCTAssertTrue(model.moveStudioEntry("focus", by: 1))
        XCTAssertEqual(Array(model.entryOrder.prefix(6)), ["clock", "unavailable-widget", app, "add", "focus", "notes"])
        XCTAssertEqual(model.toolkit.enabled, storedWidgets)
        XCTAssertTrue(model.moveStudioEntry("focus", by: 1))
        XCTAssertEqual(Array(model.entryOrder.prefix(6)), ["clock", "unavailable-widget", app, "add", "notes", "focus"])
        XCTAssertEqual(model.toolkit.enabled, ["notes", "offline-widget", "focus"])
        XCTAssertEqual(model.studioHistory.count, 2)
        model.undoStudioLayout()
        model.undoStudioLayout()
        XCTAssertEqual(model.entryOrder, original)
        XCTAssertEqual(model.studioEntries.map(\.id), previous)
        XCTAssertEqual(model.toolkit.enabled, storedWidgets)
    }

    func testBuiltInVisibilityEditsUndoOncePerChange() {
        let model = dockModel(widgets: [])
        model.showClock = true
        model.showUsageCard = false
        model.showApplicationsStack = false
        model.entryOrder = ["usage", "temporarily-hidden", "clock"]
        let original = model.entryOrder
        let clock = model.studioItemVisibility(DockStudioItem(kind: .clock))
        let usage = model.studioItemVisibility(DockStudioItem(kind: .usage))
        clock.wrappedValue = true
        usage.wrappedValue = false
        model.setApplicationsStackShown(false)
        XCTAssertTrue(model.studioHistory.isEmpty)
        clock.wrappedValue = false
        usage.wrappedValue = true
        model.setApplicationsStackShown(true)
        model.setApplicationsStackShown(true)
        XCTAssertEqual(model.studioHistory.count, 3)
        model.undoStudioLayout()
        XCTAssertFalse(model.showApplicationsStack)
        model.undoStudioLayout()
        XCTAssertFalse(usage.wrappedValue)
        model.undoStudioLayout()
        XCTAssertTrue(clock.wrappedValue)
        XCTAssertEqual(model.entryOrder, original)
    }

    func testDraggingAndReplacingPreserveMixedOrderAcrossRestarts() throws {
        let model = dockModel(widgets: ["notes", "focus"])
        model.toolkit.showRunning = false
        let pins = model.apps
        let originalApp = try XCTUnwrap(pins.first)
        let originalID = "app:" + originalApp.id
        let replacementURL = scratch.appendingPathComponent("Replacement.app", isDirectory: true)
        try FileManager.default.createDirectory(at: replacementURL, withIntermediateDirectories: false)
        let replacement = DockApp(url: replacementURL)
        let replacementID = "app:" + replacement.id
        let original = ["notes", "unavailable", originalID, "add", "focus", replacementID]
        model.entryOrder = original

        model.move(originalApp, by: -1)
        XCTAssertEqual(Array(model.entryOrder.prefix(5)), [originalID, "unavailable", "notes", "add", "focus"])
        model.undoStudioLayout()
        model.moveEntry("focus", onto: "notes")
        XCTAssertEqual(model.entryOrder[1], "unavailable")
        XCTAssertEqual(model.toolkit.enabled, ["focus", "notes"])
        XCTAssertEqual(DockModel(defaults: model.defaults).toolkit.enabled, ["focus", "notes"])
        model.iconSize = 52
        model.undoStudioLayout()
        XCTAssertEqual(model.entryOrder, original)
        XCTAssertEqual(model.iconSize, 52)
        XCTAssertEqual(DockModel(defaults: model.defaults).toolkit.enabled, ["notes", "focus"])

        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .widget, value: "focus"), before: originalID))
        XCTAssertEqual(Array(model.entryOrder.prefix(5)), ["notes", "unavailable", "focus", "add", originalID])
        model.undoStudioLayout()
        XCTAssertTrue(model.chooseApp(replacement, replacing: originalApp))
        XCTAssertEqual(Array(model.entryOrder.prefix(5)), ["notes", "unavailable", replacementID, "add", "focus"])
        XCTAssertEqual(model.entryOrder.filter { $0 == replacementID }.count, 1)
        XCTAssertEqual(DockModel(defaults: model.defaults).entryOrder, model.entryOrder)
        model.undoStudioLayout()
        XCTAssertEqual(model.apps, pins)
        XCTAssertEqual(model.entryOrder, original)
    }

    func testWindowOverviewKeepsResultsInsideItsResizableViewport() throws {
        let savedAX = AccessibilityClient.current
        var client = AccessibilityClient()
        client.isTrusted = { true }
        client.runningApplications = { [] }
        AccessibilityClient.current = client
        defer { AccessibilityClient.current = savedAX }
        let manager = WindowManager()
        let display = try XCTUnwrap(NSScreen.main).visibleFrame
        manager.showOverview(visibleFrame: display)
        let window = try XCTUnwrap(manager.overviewWindow)
        let host = try XCTUnwrap(window.contentView as? NSHostingView<WindowShelfView>)
        host.rootView.refreshEvents = Empty<Date, Never>().eraseToAnyPublisher()
        let initialFrame = window.frame
        let harness = DockHarness(view: host, size: host.frame.size, window: window)
        defer { harness.close() }
        wait { !manager.loading }
        manager.cancelDiscovery()
        let element = AXUIElementCreateApplication(getpid())
        manager.windows = (0..<36).map { index in
            ManagedWindow(id: "overview-\(index)", owner: .current, element: element,
                title: index == 0 ? "Unique Draft" : "Document \(index)", isMinimized: index.isMultiple(of: 2))
        }
        manager.status = "36 windows ready."
        harness.spin(0.2)
        let footer = "Browser tabs stay inside their browser window. This overview shows app windows, including minimized ones."
        func textNode(_ text: String) -> NSObject? {
            harness.nodes().first {
                DockHarness.get($0, "accessibilityValue") as? String == text || DockHarness.get($0, "accessibilityLabel") as? String == text
            }
        }
        func assertViewport(_ expectedSize: NSSize) throws {
            XCTAssertEqual(window.frame.size.width, expectedSize.width, accuracy: 1)
            XCTAssertEqual(window.frame.size.height, expectedSize.height, accuracy: 1)
            let contentBounds = host.convert(host.bounds, to: nil).insetBy(dx: -1, dy: -1)
            let footerFrame = try XCTUnwrap(harness.frame(of: XCTUnwrap(textNode(footer))))
            XCTAssertTrue(contentBounds.contains(footerFrame), "the footer stays inside the content viewport")
        }
        XCTAssertTrue(display.contains(window.frame))
        XCTAssertNotNil(textNode("36 windows"))
        try assertViewport(initialFrame.size)
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        XCTAssertTrue(scrollViews(host).contains { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height }, "many cards must scroll rather than enlarge the window")
        XCTAssertTrue(harness.has("Show windows"), "the hidden picker label remains available to accessibility")
        XCTAssertFalse(harness.nodes().contains { DockHarness.get($0, "accessibilityRole") as? String == NSAccessibility.Role.staticText.rawValue && DockHarness.get($0, "accessibilityValue") as? String == "Show windows" })

        harness.enter("Unique Draft")
        XCTAssertNotNil(textNode("1 window"))
        try assertViewport(initialFrame.size)
        harness.enter("")
        harness.press("Minimized")
        XCTAssertNotNil(textNode("18 windows"))
        try assertViewport(initialFrame.size)
        harness.resize(CGSize(width: 720, height: 480))
        let resized = window.frame.size
        harness.press("All")
        XCTAssertNotNil(textNode("36 windows"))
        try assertViewport(resized)

        // Reopening after moving to a smaller display keeps the same window in bounds.
        let smallerDisplay = NSRect(x: display.minX + 16, y: display.minY + 16, width: min(720, display.width - 32), height: min(540, display.height - 32))
        manager.showOverview(visibleFrame: smallerDisplay)
        harness.spin()
        XCTAssertTrue(manager.overviewWindow === window)
        XCTAssertTrue(smallerDisplay.contains(window.frame))
        XCTAssertLessThanOrEqual(window.frame.width, smallerDisplay.width - 32)
        XCTAssertLessThanOrEqual(window.frame.height, smallerDisplay.height - 32)
    }

    func testAcceptFilesAndAppWindows() throws {
        let model = dockModel(widgets: [])
        let app = hostApp
        let fixture = try file("Doc.txt")
        let second = try file("Second.txt")
        XCTAssertFalse(model.acceptFiles([NSItemProvider(object: "text" as NSString)], for: app))
        let data = NSItemProvider()
        data.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { done(second.dataRepresentation, nil) }
            return nil
        }
        let remote = NSItemProvider()
        remote.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { done in done(URL(string: "https://example.com/a")!.dataRepresentation, nil); return nil }
        let duplicate = NSItemProvider(object: fixture as NSURL)
        XCTAssertTrue(model.acceptFiles([data, NSItemProvider(contentsOf: fixture)!, remote, duplicate], for: app))
        wait { !openFileEffects.isEmpty }
        XCTAssertEqual(openFileEffects.count, 1)
        if case .openFiles(let urls, let application, _)? = effects.first {
            XCTAssertEqual(urls.map(\.path), [second.standardizedFileURL.path, fixture.standardizedFileURL.path])
            XCTAssertEqual(application, app.url)
        }
        openFileEffects.first?(nil, nil)
        openFileEffects.first?(nil, NSError(domain: NSCocoaErrorDomain, code: 1))
        wait { model.systemError != nil }
        XCTAssertEqual(model.systemError, "This app could not open the dropped files.")
        XCTAssertTrue(model.acceptFiles([duplicate], for: app))
        wait { openFileEffects.count == 2 }
        openFileEffects.last?(nil, NSError(domain: NSCocoaErrorDomain, code: 1))
        wait { model.systemError == "This app could not open the dropped file." }

        let original = AccessibilityClient.current
        defer { AccessibilityClient.current = original }
        var trusted = false
        var requested = 0
        AccessibilityClient.current.isTrusted = { trusted }
        AccessibilityClient.current.promptForTrust = { requested += 1 }
        AccessibilityClient.current.runningApplications = { [] }
        model.theme = "Pearl"
        model.showAppWindows(app)
        let window = try XCTUnwrap(model.appPickerWindow)
        XCTAssertEqual(window.appearance?.name, .aqua)
        XCTAssertEqual(requested, 0)
        XCTAssertEqual(window.title, app.name + " windows")
        XCTAssertTrue(window.styleMask.contains(.resizable))
        let host = try XCTUnwrap(window.contentView)
        window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        let harness = DockHarness(view: host, size: host.frame.size, window: window)
        defer { harness.close() }
        harness.press("Allow Accessibility")
        XCTAssertEqual(requested, 1)
        trusted = true
        harness.press("Refresh windows")
        wait { harness.has("Minimized") }
        XCTAssertFalse(harness.has("Allow Accessibility"))
        window.orderOut(nil)
        model.theme = "Graphite"
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        model.showAppWindows(app)
        XCTAssertTrue(model.appPickerWindow === window, "Reopening the same app preserves its search and filters")
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        window.close()
        model.showAppWindows(app)
        XCTAssertFalse(model.appPickerWindow === window)
        model.appPickerWindow?.close()
    }

    func testUsageTileAndDetails() throws {
        let model = dockModel(widgets: [])
        func window(_ used: Double, mins: Int?) -> LimitWindow { LimitWindow(usedPercent: used, windowDurationMins: mins, resetsAt: Date().addingTimeInterval(3600).timeIntervalSince1970) }
        let both = LimitBucket(limitId: "codex", limitName: nil, primary: window(20, mins: 300), secondary: window(90, mins: 10080), planType: "plus")
        let secondaryOnly = LimitBucket(limitId: "other", limitName: "Other", primary: nil, secondary: window(50, mins: 60), planType: nil)
        let tile = DockHarness(UsageTile(model: model), size: CGSize(width: 220, height: 90))
        defer { tile.close() }
        model.fetching = true; tile.spin()
        model.fetching = false; model.usageError = "Offline"; tile.spin()
        model.usageError = nil; tile.spin()
        model.usage = UsageResponse(rateLimits: secondaryOnly, rateLimitsByLimitId: nil); tile.spin()
        model.usage = UsageResponse(rateLimits: nil, rateLimitsByLimitId: ["codex": both, "other": secondaryOnly]); tile.spin()
        model.toolkit.edge = "Top"; model.toolkit.richWidgets = false; tile.spin()
        tile.click(CGPoint(x: 110, y: 45))
        tile.spin(0.3)
        tile.click(CGPoint(x: 110, y: 45))
        tile.spin(0.2)

        model.fetchUsage = { _ in throw UsageError.service }
        var settings = 0
        model.settingsAction = { settings += 1 }
        model.refreshed = Date()
        model.usageError = "Stale"
        let details = DockHarness(UsageDetails(model: model), size: CGSize(width: 335, height: 400))
        defer { details.close() }
        details.press("Account settings")
        XCTAssertEqual(settings, 1)
        XCTAssertTrue(model.codexConnectionSelected)
        details.press("Refresh")
        model.fetching = true; model.usageError = nil; details.spin()
        model.fetching = false; model.usage = nil; model.refreshed = nil; details.spin()
        let bare = DockHarness(UsageDetails(model: model, showAccountSettings: false), size: CGSize(width: 335, height: 300))
        XCTAssertFalse(bare.has("Account settings"))
        bare.close()
    }

    // MARK: Workspace, design and drag source

    func testRemovedDocksCanBeRestoredByNameAfterRelaunch() throws {
        let store = defaults()
        let workspace = DockWorkspace(defaults: store, testing: true)
        let first = UUID().uuidString, second = UUID().uuidString, third = UUID().uuidString
        let original = [first, second, third]
        for id in original { suites.append(workspace.prefix + id) }
        store.set(["invalid", first, first, second, third], forKey: "additionalDocks")
        workspace.restore()
        workspace.restore()
        XCTAssertEqual(workspace.docks.map(\.id), original)
        let model = workspace.docks[1].model
        model.dockName = "Study"
        model.toolkit.note = "Review chapter four"
        model.toolkit.edge = "Floating"
        model.toolkit.enabled = ["note", "pet"]
        model.setShown(false)
        workspace.remove(first)
        workspace.remove(second)
        let relaunched = DockWorkspace(defaults: store, testing: true)
        relaunched.restore()
        XCTAssertEqual(relaunched.docks.map(\.id), [third])
        XCTAssertEqual(relaunched.removedDocks.map(\.name), ["Dock 2", "Study"])
        let view = WidgetHost(DockWorkspaceView(workspace: relaunched, primary: self.model()), width: 440, height: 250)
        defer { view.close() }
        let footer = try XCTUnwrap(view.center(of: "Add a Dock"))
        XCTAssertTrue(view.host.bounds.contains(footer), "The footer stays visible at the minimum window size")
        view.choose("Dock 2", in: "Restore a Dock")
        view.press("Restore Study")
        XCTAssertEqual(relaunched.docks.map(\.id), original, "Restoring out of removal order preserves Dock order")
        let restored = try XCTUnwrap(relaunched.docks.first(where: { $0.id == second })?.model)
        XCTAssertEqual(restored.toolkit.note, "Review chapter four")
        XCTAssertEqual(restored.toolkit.enabled, ["note", "pet"])
        XCTAssertEqual(restored.toolkit.edge, "Floating")
        XCTAssertFalse(restored.visible)
        XCTAssertTrue(relaunched.removedDocks.isEmpty)
        relaunched.remove(first)
        relaunched.add()
        let newDock = try XCTUnwrap(relaunched.docks.last)
        suites.append(relaunched.prefix + newDock.id)
        XCTAssertEqual(newDock.model.dockName, "Dock 5")
        relaunched.restoreRemovedDock(first)
        relaunched.restoreRemovedDock("unknown")
        XCTAssertEqual(relaunched.removedDocks.map(\.id), [first])
        XCTAssertEqual(relaunched.docks.count, 3, "Restoring cannot displace a live Dock")
    }

    func testDockRecoveryKeepsPartiallyNamedDataAndDistinguishesDuplicates() throws {
        let store = defaults()
        let workspace = DockWorkspace(defaults: store, testing: true)
        let ids = (0..<3).map { _ in UUID().uuidString }
        for id in ids { suites.append(workspace.prefix + id) }
        let first = UserDefaults(suiteName: workspace.prefix + ids[0])!
        first.set(["note"], forKey: "widgets")
        first.set("Handwritten plan", forKey: "quickNote")
        first.set("Floating", forKey: "edge")
        first.set(["/Volumes/Offline/Study.app"], forKey: "apps")
        store.set(ids, forKey: "additionalDocks")
        workspace.restore()
        let recovered = try XCTUnwrap(workspace.docks.first?.model)
        XCTAssertEqual(recovered.toolkit.enabled, ["note"])
        XCTAssertEqual(recovered.apps.map(\.id), ["/Volumes/Offline/Study.app"])
        XCTAssertEqual(recovered.toolkit.note, "Handwritten plan")
        workspace.docks[1].model.dockName = "Study"
        workspace.docks[2].model.dockName = " study "
        for id in ids { workspace.remove(id) }
        first.removeObject(forKey: "dockName")
        let second = try XCTUnwrap(UserDefaults(suiteName: workspace.prefix + ids[1]))
        second.removeObject(forKey: "edge")
        let relaunched = DockWorkspace(defaults: store, testing: true)
        relaunched.restore()
        XCTAssertEqual(relaunched.removedDocks.map(\.name), ["Untitled Dock", "Study", "study"])
        XCTAssertEqual(relaunched.removedDocks.map(relaunched.restoreLabel), ["Untitled Dock", "Study (Bottom, #2)", "study (Floating, #3)"])
        relaunched.restoreRemovedDock(ids[0])
        XCTAssertEqual(relaunched.docks.first?.model.toolkit.note, "Handwritten plan")
        XCTAssertEqual(relaunched.docks.first?.model.toolkit.edge, "Floating")
        relaunched.restoreRemovedDock(ids[1])
        XCTAssertEqual(relaunched.docks.last?.model.toolkit.edge, "Bottom")
    }

    func testDockWorkspaceLifecycle() throws {
        let store = defaults()
        let workspace = DockWorkspace(defaults: store, testing: true)
        XCTAssertEqual(DockWorkspace(defaults: store, testing: false).prefix, "com.wavedock.development.extra.")
        workspace.restore()
        XCTAssertTrue(workspace.docks.isEmpty)
        var configured: [String] = []
        workspace.configure = { configured.append($0.id) }
        let first = UUID().uuidString
        let preset = UUID().uuidString
        let presetStore = UserDefaults(suiteName: workspace.prefix + preset)!
        presetStore.set("Named", forKey: "dockName")
        let unavailable = "/Volumes/Disconnected-" + UUID().uuidString + "/Saved.app"
        presetStore.set([unavailable], forKey: "apps")
        presetStore.set(["app:" + unavailable], forKey: "entryOrder")
        presetStore.set(["search"], forKey: "widgets")
        for id in [first, preset, UUID().uuidString, UUID().uuidString] { suites.append(workspace.prefix + id) }
        store.set([first, first, preset, "not-a-uuid"], forKey: "additionalDocks")
        workspace.restore()
        XCTAssertEqual(workspace.docks.map(\.id), [first, preset])
        XCTAssertEqual(workspace.docks[0].model.toolkit.edge, "Top")
        XCTAssertEqual(workspace.docks[1].model.dockName, "Named")
        XCTAssertEqual(workspace.docks[1].model.apps.map(\.id), [unavailable])
        XCTAssertEqual(workspace.docks[1].model.entryOrder, ["app:" + unavailable])
        XCTAssertEqual(workspace.docks[1].model.toolkit.enabled, ["search"])
        workspace.add()
        suites.append(workspace.prefix + workspace.docks[2].id)
        XCTAssertEqual(workspace.docks[2].model.toolkit.edge, "Floating")
        workspace.add()
        XCTAssertEqual(workspace.docks.count, 3)
        XCTAssertEqual(configured.count, 3)
        let dock = workspace.docks[0]
        dock.model.dockName = "Renamed"
        dock.model.settingsAction?()
        if case .present(let window)? = effects.last { XCTAssertTrue(window === dock.settings); XCTAssertEqual(window.title, "Renamed") } else { XCTFail("Settings should present") }
        dock.model.closeSettingsAction?()

        let primary = model()
        var primaryRequests: [StudioSection] = []
        var secondaryRequests: [StudioSection] = []
        let primaryRoute = primary.studioSectionRequests.sink { primaryRequests.append($0) }
        let secondaryRoute = dock.model.studioSectionRequests.sink { secondaryRequests.append($0) }
        defer { primaryRoute.cancel(); secondaryRoute.cancel() }
        dock.model.openStudioSection(.appearance)
        XCTAssertEqual(secondaryRequests, [.appearance])
        XCTAssertTrue(primaryRequests.isEmpty)
        if case .present(let window)? = effects.last { XCTAssertTrue(window === dock.settings) } else { XCTFail("Appearance should open this Dock’s settings") }
        dock.model.closeSettingsAction?()
        var customized = 0
        primary.settingsAction = { customized += 1 }
        let harness = DockHarness(DockWorkspaceView(workspace: workspace, primary: primary), size: CGSize(width: 540, height: 700))
        defer { harness.close() }
        harness.press("Customize", index: 0)
        XCTAssertEqual(customized, 1)
        harness.press("Customize", index: 1)
        harness.enter("Desk", intoField: 0)
        // "Show" is a switch (NSSwitch), which SwiftUI exposes as a control rather than a pressable label.
        func switches(_ view: NSView) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(switches) }
        let shown = workspace.docks[0].model.visible
        let toggle = try XCTUnwrap(switches(harness.host).first, "each Dock row has a Show switch")
        toggle.performClick(nil); harness.spin()
        XCTAssertNotEqual(workspace.docks[0].model.visible, shown, "the Show switch toggles that Dock")
        harness.press("Remove")
        XCTAssertEqual(workspace.docks.count, 2)
        harness.press("Add a Dock")
        XCTAssertEqual(workspace.docks.count, 3)
        suites.append(workspace.prefix + workspace.docks[2].id)
        workspace.remove("missing")
        XCTAssertEqual(store.stringArray(forKey: "additionalDocks"), workspace.docks.map(\.id))
    }

    func testDockAppearanceSettings() {
        let model = model()
        var manage = 0
        model.manageDocksAction = { manage += 1 }
        model.toolkit.edge = "Floating"
        let harness = DockHarness(DockAppearanceSettings(model: model), size: CGSize(width: 600, height: 500))
        defer { harness.close() }
        harness.press("Manage all docks…")
        XCTAssertEqual(manage, 1)
        harness.press("Reset position")
        XCTAssertEqual(model.toolkit.edge, "Bottom")
        model.isAdditionalDock = true
        harness.press("Reset position")
        XCTAssertEqual(model.toolkit.edge, "Top")
        model.edgeSelection.wrappedValue = "Floating"
        XCTAssertEqual(model.toolkit.edge, "Floating")
        harness.spin(0.1)
        model.replacingDock = true
        harness.spin(0.1)
    }

    func testDesignHelpers() throws {
        XCTAssertNotNil(BrandIcon.loadArtwork("dockgrove-missing-image").size)
        _ = AccentPalette.color("#FF8800")
        _ = AccentPalette.color("not a color")
        _ = AccentPalette.color("Mint")
        XCTAssertEqual(AccentPalette.hex(Color(red: 1, green: 0, blue: 0)), "#FF0000")
        let pattern = NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2)))
        XCTAssertEqual(AccentPalette.hex(Color(nsColor: pattern)), "#FFFFFF")
        let menu = BrandIcon.menuImage
        XCTAssertNotNil(menu.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let harness = DockHarness(VStack {
            BrandIcon().frame(width: 20, height: 20)
            Sparkline(values: [1, 4, 2, 8], color: .blue).frame(width: 80, height: 20)
            Sparkline(values: [], color: .blue).frame(width: 80, height: 20)
            RingMetric(value: 0.4, label: "40", color: .green).frame(width: 40, height: 40)
            ShapedWidgetFace(kind: .weather, style: .pill, caption: "72°", accent: .blue, weatherAttribution: true).frame(width: 160, height: 60)
            ShapedWidgetFace(kind: .weather, style: .circle, caption: "72°", accent: .blue, weatherAttribution: true).frame(width: 70, height: 70)
        }, size: CGSize(width: 200, height: 300))
        harness.close()
    }

    func testNativeStudioDragSource() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let source = DockRecordingSource(frame: NSRect(x: 20, y: 20, width: 100, height: 50))
        container.addSubview(source)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer { window.close() }
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        var clicks = 0
        source.clicked = { clicks += 1 }
        XCTAssertTrue(source.acceptsFirstMouse(for: nil))
        source.mouseDown(with: event(.leftMouseDown, 40, 40))
        source.mouseDragged(with: event(.leftMouseDragged, 50, 50))
        XCTAssertTrue(source.sessions.isEmpty, "Without an item there is nothing to drag")
        source.item = DockStudioItem(kind: .widget, value: "focus")
        source.mouseDragged(with: event(.leftMouseDragged, 41, 41))
        XCTAssertTrue(source.sessions.isEmpty, "Small movements stay clicks")
        source.mouseDragged(with: event(.leftMouseDragged, 60, 60))
        source.mouseDragged(with: event(.leftMouseDragged, 70, 70))
        XCTAssertEqual(source.sessions.count, 1)
        source.mouseUp(with: event(.leftMouseUp, 70, 70))
        XCTAssertEqual(clicks, 0)
        let session = unsafeBitCast(NSObject(), to: NSDraggingSession.self)
        XCTAssertEqual(source.draggingSession(session, sourceOperationMaskFor: .outsideApplication), .copy)
        source.draggingSession(session, endedAt: .zero, operation: .copy)
        source.mouseDown(with: event(.leftMouseDown, 40, 40))
        source.mouseUp(with: event(.leftMouseUp, 40, 40))
        XCTAssertEqual(clicks, 1)
        source.mouseDown(with: event(.leftMouseDown, 40, 40))
        source.mouseUp(with: event(.leftMouseUp, 190, 95))
        source.mouseUp(with: event(.leftMouseUp, 40, 40))
        XCTAssertEqual(clicks, 1)
        let orphan = DockRecordingSource(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        orphan.item = DockStudioItem(kind: .clock)
        orphan.mouseDown(with: event(.leftMouseDown, 0, 0))
        orphan.mouseDragged(with: event(.leftMouseDragged, 30, 30))
        XCTAssertEqual(orphan.sessions.count, 1)
    }

    /// Real AppKit dispatch: events go through `NSWindow.sendEvent`, hit-testing and
    /// `rightMouseDown`, not the menu builder; only the final pop-up is faked.
    func testSecondaryClicksAndHoldOpenMenusThroughAppKit() throws {
        let model = dockModel(widgets: [])
        var launched = 0
        model.openApplication = { _, completion in launched += 1; completion(nil) }
        final class Shown { var menus: [[String]] = []; var views: [NSView] = [] }
        let shown = Shown()
        let savedPresent = DockContextMenu.present
        defer { DockContextMenu.present = savedPresent }
        DockContextMenu.present = { menu, event, view in
            shown.menus.append(menu.items.map(\.title).filter { !$0.isEmpty }); shown.views.append(view)
            // As AppKit does around its menu loop.
            view.willOpenMenu(menu, with: event); view.didCloseMenu(menu, with: event)
        }
        // The live Dock's window: a non-activating panel in an inactive app.
        let panel = DockPanel(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 160), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true; panel.level = .floating; panel.isOpaque = false; panel.backgroundColor = .clear
        let host = NSHostingView(rootView: DockView(model: model))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            spin(0.1)
        }
        spin(0.4)
        let frame = try XCTUnwrap(model.tileFrames.filter { $0.key.hasPrefix("app:") }.min { $0.value.minX < $1.value.minX }?.value)
        let tile = host.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
        func expectAppMenu(_ message: String, line: UInt = #line) {
            XCTAssertEqual(shown.menus.count, 1, message, line: line)
            XCTAssertTrue(shown.menus.last?.contains("Options") == true && shown.menus.last?.contains("Replace app…") == true, "\(message): \(shown.menus)", line: line)
            XCTAssertTrue(shown.views.last === host, message, line: line)
            shown.menus = []
        }

        // A first right-click, before any left click.
        send(.rightMouseDown, tile); send(.rightMouseUp, tile)
        expectAppMenu("right-click opens the tile's menu")
        // After a primary click SwiftUI used to take the secondary press as a Button press.
        send(.leftMouseDown, tile); send(.leftMouseUp, tile)
        XCTAssertEqual(launched, 1)
        XCTAssertTrue(shown.menus.isEmpty, "a plain click opens no menu")
        send(.rightMouseDown, tile); send(.rightMouseUp, tile)
        expectAppMenu("right-click after a click opens the menu")
        XCTAssertEqual(launched, 1, "right-click never launches the app")
        send(.leftMouseDown, tile, .control); send(.leftMouseUp, tile, .control)
        expectAppMenu("control-click opens the menu")
        XCTAssertEqual(launched, 1, "control-click never launches the app")

        // Press and hold, like the Mac Dock; the release afterwards launches nothing.
        send(.leftMouseDown, tile)
        spin(DockContextMenu.holdDelay + 0.3)
        expectAppMenu("holding the button opens the menu")
        send(.leftMouseUp, tile)
        XCTAssertEqual(launched, 1, "the held press does not also launch")
        send(.leftMouseDown, tile); send(.leftMouseUp, tile)
        XCTAssertEqual(launched, 2, "a later click still launches")
        XCTAssertTrue(shown.menus.isEmpty, "a quick click does not count as a hold")
        send(.rightMouseDown, tile); send(.rightMouseUp, tile)
        expectAppMenu("right-click still works after a hold")
        // Dragging away cancels the hold.
        send(.leftMouseDown, tile)
        send(.leftMouseDragged, CGPoint(x: tile.x + 12, y: tile.y))
        spin(DockContextMenu.holdDelay + 0.3)
        send(.leftMouseUp, CGPoint(x: tile.x + 12, y: tile.y))
        XCTAssertTrue(shown.menus.isEmpty, "a drag is not a hold")

        // The bar's own menu, from the plate's padding as well as between controls.
        let bar = ["Position on Screen", "Dock Settings…"]
        for point in [CGPoint(x: 20, y: host.bounds.midY), CGPoint(x: host.bounds.midX, y: host.bounds.maxY - 8), CGPoint(x: host.bounds.maxX - 100, y: host.bounds.midY)] {
            shown.menus = []
            let location = host.convert(point, to: nil)
            send(.rightMouseDown, location); send(.rightMouseUp, location)
            XCTAssertEqual(shown.menus.count, 1, "bar menu at \(point)")
            XCTAssertTrue(bar.allSatisfy { shown.menus.last?.contains($0) == true }, "bar menu at \(point): \(shown.menus)")
        }
        XCTAssertEqual(launched, 2)

        // Explicit AppKit descendants keep this guard independent of SwiftUI's SDK-specific
        // hosting tree. Native text controls must retain their own editing menus.
        let parent = try XCTUnwrap(host.superview)
        let container = NSView(frame: host.convert(NSRect(x: 10, y: 10, width: 100, height: 40), to: parent))
        let child = NSView(frame: container.bounds)
        parent.addSubview(container, positioned: .above, relativeTo: host)
        container.addSubview(child)
        let controlPoint = host.convert(CGPoint(x: 30, y: 25), to: nil)
        shown.menus = []
        let handled = panel.openMenu(at: controlPoint, in: host)
        XCTAssertEqual(handled, !shown.menus.isEmpty)
        child.removeFromSuperview()
        for control in [NSTextField(frame: container.bounds), NSTextView(frame: container.bounds)] as [NSView] {
            container.addSubview(control)
            shown.menus = []
            XCTAssertFalse(panel.openMenu(at: controlPoint, in: host), "native editing controls own their context menu")
            XCTAssertTrue(shown.menus.isEmpty)
            control.removeFromSuperview()
        }
        container.removeFromSuperview()
    }
}

/// The whole file tray in one row, so tray items can be tested without paging.
struct NotchTrayStrip: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    @ObservedObject var controller: NotchController
    var body: some View {
        HStack(spacing: 10) {
            ForEach(NotchTrayItem.items(model: model, kit: kit), id: \.self) { NotchTrayView(model: model, kit: kit, controller: controller, item: $0, previewURL: .constant(nil)) }
        }
    }
}

final class NotchPagingTests: XCTestCase {
    func testPacksItemsIntoSlides() {
        XCTAssertEqual(NotchPaging.pages([], available: 100, spacing: 10), [0..<0])
        XCTAssertEqual(NotchPaging.pages([40, 40, 40], available: 100, spacing: 10), [0..<2, 2..<3])
        XCTAssertEqual(NotchPaging.pages([45, 45], available: 100, spacing: 10), [0..<2])
        XCTAssertEqual(NotchPaging.pages([30, 150, 30], available: 100, spacing: 10), [0..<1, 1..<2, 2..<3], "an oversized item gets its own slide")
    }
}
