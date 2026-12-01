import XCTest
import SwiftUI
import AppKit
@testable import DockGrove

/// Hosts a SwiftUI view in an offscreen borderless window and drives it with synthesized
/// AppKit events. SwiftUI places a `KeyViewProxy` NSView over every focusable control, which
/// gives each button, toggle and disclosure triangle a clickable frame.
@MainActor final class SettingsHarness {
    let window: NSWindow
    let host: NSView
    private var menuGuard: NSObjectProtocol?
    init<V: View>(_ view: V, width: CGFloat = 1080, height: CGFloat = 1400, keyWindow: Bool = false) {
        // A synthesized click that lands on a pop-up or menu button starts modal menu tracking,
        // which waits for a real mouse forever. Cancel any menu the moment it opens.
        menuGuard = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            (note.object as? NSMenu)?.cancelTrackingWithoutAnimation()
        }
        let frame = NSRect(x: -12000, y: -12000, width: width, height: height)
        window = NSWindow(contentRect: frame, styleMask: keyWindow ? [.titled, .resizable] : [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let rooted = view.environment(\.openURL, OpenURLAction { _ in .handled })
        let hosting = NSHostingView(rootView: rooted)
        hosting.sizingOptions = []
        host = hosting
        window.contentView = host
        window.setFrame(frame, display: false)
        host.setFrameSize(NSSize(width: width, height: height))
        if keyWindow { window.makeKeyAndOrderFront(nil) } else { window.orderFrontRegardless() }
        WidgetHost.enableAccessibility()
        settle(0.2)
    }
    func key(_ code: UInt16, _ characters: String, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
    func beginSettingsSearch() async throws -> NSTextView {
        window.makeKeyAndOrderFront(nil)
        // Match the live Settings presentation when a test host starts in the background.
        NSApp.activate(ignoringOtherApps: true)
        let deadline = Date().addingTimeInterval(3)
        while !window.isKeyWindow && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(window.isKeyWindow, "Settings must have keyboard focus before sending Command-K")
        XCTAssertTrue(window.performKeyEquivalent(with: try key(40, "k", in: window, modifiers: .command)))
        settle()
        let search = try XCTUnwrap(textFields().first { $0.placeholderString == "Search settings" })
        while search.currentEditor() == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return try XCTUnwrap(search.currentEditor() as? NSTextView,
            "Search should accept typing after Command-K. Key window: \(window.isKeyWindow), responder: \(String(describing: window.firstResponder))")
    }

    func submitSettingsSearch(_ phrase: String, expecting title: String) async throws {
        let editor = try await beginSettingsSearch()
        editor.insertText(phrase, replacementRange: editor.selectedRange())
        settle()
        XCTAssertNotNil(element(title))
        window.sendEvent(try key(36, "\r", in: window))
        settle(0.15)
    }

    func close() {
        if let menuGuard { NotificationCenter.default.removeObserver(menuGuard) }
        menuGuard = nil
        window.makeFirstResponder(nil); window.orderOut(nil); window.contentView = nil
    }

    /// Lets SwiftUI apply updates, then draws: key-view proxies move to new control frames
    /// only when the hosting view displays.
    func settle(_ seconds: TimeInterval = 0.05) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        host.layoutSubtreeIfNeeded()
        host.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    private func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
    func views<T: NSView>(_ type: T.Type) -> [T] { descendants(host).compactMap { $0 as? T } }

    /// Focusable control frames in window coordinates, in reading order.
    func controls() -> [CGRect] {
        window.recalculateKeyViewLoop()
        return descendants(host).filter { String(describing: Swift.type(of: $0)) == "KeyViewProxy" && !$0.isHidden }
            .map { $0.convert($0.bounds, to: nil) }
            .filter { $0.width > 0 && $0.height > 0 }
            .sorted { abs($0.maxY - $1.maxY) > 2 ? $0.maxY > $1.maxY : $0.minX < $1.minX }
    }

    func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
        window.sendEvent(event)
    }
    /// An AppKit control that tracks the mouse runs its own event loop inside mouseDown and
    /// would wait forever for a real mouse-up; a timer that also fires in the tracking run-loop
    /// mode hands it one. Controls that don't track return at once and get the normal mouse-up.
    func click(_ point: CGPoint) {
        var delivered = false
        let release = Timer(timeInterval: 0.05, repeats: false) { [window] _ in
            guard let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else { return }
            delivered = true
            NSApp.postEvent(up, atStart: true)
        }
        RunLoop.main.add(release, forMode: .common)
        send(.leftMouseDown, point)
        release.invalidate()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        if !delivered { send(.leftMouseUp, point) }
        settle(0.03)
    }
    func click(_ rect: CGRect) { click(CGPoint(x: rect.midX, y: rect.midY)) }
    /// Clicks every focusable control whose frame passes `filter`, re-reading frames after each click.
    /// Text fields are skipped: focusing one summons AutoFill, whose remote view outlives the window.
    func clickAll(from start: Int = 0, limit: Int = 400, filter: (CGRect) -> Bool = { _ in true }) {
        var index = start
        while index < limit {
            let fields = textFields().map { $0.convert($0.bounds, to: nil) }
            let frames = controls().filter { frame in filter(frame) && !fields.contains { $0.intersects(frame) } }
            guard index < frames.count else { return }
            click(frames[index]); index += 1
        }
    }
    /// Clicks a column of points; for controls without a key-view proxy, such as link buttons.
    func scan(x: CGFloat, from low: CGFloat, to high: CGFloat, step: CGFloat = 5) {
        var y = low
        while y <= high { click(CGPoint(x: x, y: y)); y += step }
    }
    func source(_ value: String) -> NativeStudioDragSource.SourceView? {
        views(NativeStudioDragSource.SourceView.self).first { $0.item?.value == value }
    }
    func drag(from start: CGPoint, to end: CGPoint, steps: Int = 4) {
        send(.leftMouseDown, start)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            send(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
        }
        send(.leftMouseUp, end); settle(0.02)
    }
    /// The context menu SwiftUI would show for a right click at `point` (window coordinates).
    func contextMenu(at point: CGPoint) -> NSMenu? {
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
        let local = host.convert(point, from: nil)
        return (host.hitTest(host.superview?.convert(local, from: host) ?? local) ?? host).menu(for: event)
    }
    /// Performs every item in a menu and its submenus, rebuilding the menu before each one.
    func performAllMenuItems(at point: CGPoint) {
        guard let menu = contextMenu(at: point) else { return }
        func paths(_ menu: NSMenu, _ prefix: [Int]) -> [[Int]] {
            menu.items.enumerated().flatMap { i, item -> [[Int]] in
                if let sub = item.submenu { return paths(sub, prefix + [i]) }
                return item.isSeparatorItem ? [] : [prefix + [i]]
            }
        }
        for path in paths(menu, []) {
            guard var current = contextMenu(at: point) else { continue }
            for i in path.dropLast() { guard current.items.indices.contains(i), let sub = current.items[i].submenu else { break }; current = sub }
            if let last = path.last, current.items.indices.contains(last) { current.performActionForItem(at: last) }
            settle(0.02)
        }
    }

    func element(_ label: String) -> NSObject? {
        Self.element(label, in: host)
    }

    static func element(_ label: String, in root: NSView) -> NSObject? {
        var match: NSObject?
        func walk(_ value: Any, _ depth: Int) {
            guard match == nil, depth < 40, let node = value as? NSObject else { return }
            if ["accessibilityLabel", "accessibilityTitle", "accessibilityIdentifier", "accessibilityValue"].contains(where: {
                DockHarness.get(node, $0) as? String == label
            }) { match = node; return }
            for child in (DockHarness.get(node, "accessibilityChildren") as? [Any]) ?? [] { walk(child, depth + 1) }
        }
        walk(root, 0)
        return match
    }
    func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let match = element(label) else { XCTFail("Missing control: \(label)", file: file, line: line); return }
        _ = match.perform(NSSelectorFromString("accessibilityPerformPress"))
        settle()
    }

    func textFields() -> [NSTextField] { views(NSTextField.self).filter { $0.isEditable } }
    /// Edits a field the way AppKit reports typing to SwiftUI, without making it first
    /// responder (which would summon password AutoFill for secure fields).
    func type(_ text: String, into field: NSTextField, submit: Bool = false) {
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field, userInfo: ["NSFieldEditor": NSTextView()])
        settle(0.02)
        if submit, let action = field.action { NSApp.sendAction(action, to: field.target, from: field); settle(0.02) }
    }
    func segments() -> [NSSegmentedControl] { views(NSSegmentedControl.self) }
    func select(_ index: Int, in control: NSSegmentedControl) {
        control.selectedSegment = index
        if let action = control.action { NSApp.sendAction(action, to: control.target, from: control) }
        settle(0.02)
    }
}

/// A DockModel backed by its own UserDefaults suite, removed when the test ends.
@MainActor func makeSettingsModel(_ test: XCTestCase, purchasesEnabled: Bool = false, configure: (UserDefaults) -> Void = { _ in }) -> DockModel {
    let name = "SettingsCoverage." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.set([], forKey: "apps"); defaults.set([], forKey: "widgets")
    defaults.set(false, forKey: "showRunning"); defaults.set(false, forKey: "showClock"); defaults.set(false, forKey: "showUsageCard")
    configure(defaults)
    test.addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    let model = DockModel(defaults: defaults, purchasesEnabled: purchasesEnabled)
    // Live launches, panels, pasteboard, network and music scripting all fail or no-op, so a
    // stray click (control positions vary with fonts and display scale) can never block on a
    // modal panel or touch the real system. Tests that exercise one of these replace it.
    widgetsIsolate(model)
    model.fetchUsage = { _ in throw UsageError.service }
    return model
}

extension StudioAccess {
    static func fixed(features: Bool = true, tier: AccessTier, purchases: Bool = true) -> StudioAccess {
        StudioAccess(purchasesEnabled: purchases, canUseFeatures: { _ in features }, canAccess: { _, kind in features && tier >= kind.requiredAccess }, canAccessAI: { _ in features && tier == .full })
    }
}

/// A purchase store with fixed state. It never talks to StoreKit.
@MainActor final class SettingsFakePurchaseStore: PurchaseStore {
    @Published var tier: AccessTier = .free
    @Published var hasLoadedEntitlements = true
    @Published var loadingProducts = false
    @Published var busy = false
    @Published var message: String?
    @Published var prices: [AccessTier: String] = [:]
    private(set) var calls: [String] = []
    var hasAllProducts: Bool { prices.count == AccessTier.productIDs.count }
    func displayPrice(for tier: AccessTier) -> String? { prices[tier] }
    func load() async { calls.append("load") }
    func loadProducts() async { calls.append("loadProducts") }
    func purchase(_ requested: AccessTier) async { calls.append("purchase:" + requested.title) }
    func restore() async { calls.append("restore") }
}

