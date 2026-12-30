import XCTest
import SwiftUI
@testable import DockGrove

/// Covers the Applications stack tile, its Dock-anchored stack popover and the floating app chooser
/// (used by + and Replace app…) without touching the real desktop: apps come from a temporary
/// folder, launching and Finder effects are recorded, and no panel is ever brought on screen.
@MainActor final class ApplicationsStackTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []
    private var effects: [DockSystemEffect] = []
    private var launched: [URL] = []
    private let originalHandler = DockSystemEffect.handler
    private let originalPresent = AppsLauncher.shared.present
    private let originalStackPresent = AppsStackPopover.shared.present
    private let originalPresentOptions = AppsLauncher.shared.presentOptions

    override func setUp() {
        super.setUp()
        DockSystemEffect.handler = { [unowned self] in self.effects.append($0) }
        AppsLauncher.shared.present = { _ in }
        AppsStackPopover.shared.present = { _ in }
    }

    override func tearDown() {
        AppsLauncher.shared.close()
        AppsStackPopover.shared.close()
        AppsStackPopover.shared.dismissalGrace = 0.35
        DockSystemEffect.handler = originalHandler
        AppsLauncher.shared.present = originalPresent
        AppsLauncher.shared.presentOptions = originalPresentOptions
        AppsStackPopover.shared.present = originalStackPresent
        suites.forEach { UserDefaults().removePersistentDomain(forName: $0) }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    /// A model whose catalog is `count` fake bundles plus Finder, scanned and ready.
    /// Sample 00-09 declare the Utilities category and 10-19 Games; the rest declare none.
    private func model(apps count: Int, scan: Bool = true) -> DockModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppsStack-" + UUID().uuidString)
        folders.append(folder)
        for index in 0..<count {
            let contents = folder.appendingPathComponent(String(format: "Sample %02d.app/Contents", index))
            try! FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var plist: [String: Any] = ["CFBundleIdentifier": "test.sample.\(index)", "CFBundleName": String(format: "Sample %02d", index)]
            if index < 10 { plist["LSApplicationCategoryType"] = "public.app-category.utilities" }
            else if index < 20 { plist["LSApplicationCategoryType"] = "public.app-category.games" }
            try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        }
        let suite = "ApplicationsStackTests." + UUID().uuidString
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set([], forKey: "apps"); defaults.set(false, forKey: "showRunning")
        let model = DockModel(defaults: defaults)
        model.openApplication = { [unowned self] url, completion in self.launched.append(url); completion(nil) }
        model.fetchUsage = { _ in throw UsageError.service }
        model.toolkit.applicationRoots = [folder.path]
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        guard scan else { return model }
        model.toolkit.scanApplications(force: true)
        let deadline = Date().addingTimeInterval(10)
        while model.toolkit.appIndex.records.filter({ $0.path.hasPrefix(folder.path) }).count < count || model.toolkit.scanningApps, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertFalse(model.toolkit.scanningApps, "scan should finish")
        return model
    }

    private func waitForScan(in kit: Toolkit) async {
        let finished = expectation(description: "Application discovery has published the reconciled catalog")
        let observation = kit.$scanningApps.first(where: { !$0 }).sink { _ in finished.fulfill() }
        await fulfillment(of: [finished], timeout: 30)
        observation.cancel()
        XCTAssertFalse(kit.scanningApps)
    }

    private func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code)!
    }

    func testTileTogglesStackPopoverAndOffersFolderActions() {
        let model = model(apps: 3)
        model.showApplicationsStack = true
        let harness = DockHarness(ApplicationsStackTile(model: model), size: CGSize(width: 90, height: 90))
        defer { harness.close() }
        let point = CGPoint(x: 45, y: 50)
        harness.hover(point, entering: true)
        harness.hover(CGPoint(x: 300, y: 300), entering: false)
        harness.press("Applications")
        XCTAssertNotNil(AppsStackPopover.shared.panel, "pressing the tile opens the stack popover")
        XCTAssertNil(AppsLauncher.shared.panel, "the stack never takes over the screen")
        XCTAssertLessThan(AppsStackPopover.shared.panel?.frame.width ?? .infinity, 900, "the stack is a popover, not a full-screen panel")
        harness.press("Applications")
        XCTAssertNil(AppsStackPopover.shared.panel, "pressing it again closes the stack")
        let open = "Open \u{201C}Applications\u{201D}"
        XCTAssertEqual(harness.menuTitles(at: point), ["Sort by", "Display as", "View content as", "", "Options", "", open, "", "Refresh Applications"])
        func submenu(_ title: String) -> [String] {
            let menu = harness.menuItem([title], at: point)?.submenu
            menu?.update()
            return menu?.items.map(\.title) ?? []
        }
        XCTAssertEqual(submenu("Sort by"), ["Name", "Date Added", "Date Modified", "Date Created", "Kind"])
        XCTAssertEqual(submenu("Display as"), ["Folder", "Stack"])
        XCTAssertEqual(submenu("View content as"), ["Fan", "Grid", "List", "Automatic"])
        XCTAssertEqual(submenu("Options"), ["Remove from Dock", "Show in Finder"])

        // Each choice is a checkmark, persisted as stackSort / stackDisplay / applicationsStackStyle.
        XCTAssertEqual(harness.menuItem(["Sort by", "Name"], at: point)?.state, .on)
        harness.choose(["Sort by", "Date Modified"], inMenuAt: point)
        XCTAssertEqual(model.stackSort, .dateModified)
        XCTAssertEqual(model.defaults.string(forKey: "stackSort"), "Date Modified")
        XCTAssertEqual(harness.menuItem(["Sort by", "Date Modified"], at: point)?.state, .on)
        XCTAssertEqual(harness.menuItem(["Sort by", "Name"], at: point)?.state, .off)
        harness.choose(["View content as", "Grid"], inMenuAt: point)
        XCTAssertEqual(model.applicationsStackStyle, .grid)
        XCTAssertEqual(model.defaults.string(forKey: DockModel.applicationsStackStyleKey), "grid")
        XCTAssertEqual(harness.menuItem(["View content as", "Grid"], at: point)?.state, .on)
        XCTAssertEqual(harness.menuItem(["Display as", "Folder"], at: point)?.state, .on)
        harness.choose(["Display as", "Stack"], inMenuAt: point)
        XCTAssertEqual(model.stackDisplay, .stack)
        XCTAssertEqual(model.defaults.string(forKey: "stackDisplay"), "Stack")
        harness.spin(0.1)
        XCTAssertEqual(model.stackPreview(count: 3).count, 3, "Stack piles up the first apps")
        XCTAssertEqual(model.stackPreview(count: 3), model.stackPreview(count: 3), "cached")
        let reloaded = DockModel(defaults: model.defaults)
        XCTAssertEqual(reloaded.stackSort, .dateModified); XCTAssertEqual(reloaded.applicationsStackStyle, .grid); XCTAssertEqual(reloaded.stackDisplay, .stack)
        harness.choose(["Display as", "Folder"], inMenuAt: point)
        harness.choose(["Sort by", "Name"], inMenuAt: point)
        harness.choose(["View content as", "Automatic"], inMenuAt: point)

        harness.choose(["Options", "Show in Finder"], inMenuAt: point)
        if case .reveal(let urls)? = effects.last { XCTAssertEqual(urls.map(\.path), ["/Applications"]) } else { XCTFail("Finder reveal should go through effects") }
        harness.choose(open, inMenuAt: point)
        if case .open(let url)? = effects.last { XCTAssertEqual(url.path, "/Applications") } else { XCTFail("folder should open through effects") }
        let before = model.toolkit.appIndex.count
        let extra = URL(fileURLWithPath: model.toolkit.applicationRoots[0]).appendingPathComponent("Added Later.app/Contents")
        try? FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        harness.choose("Refresh Applications", inMenuAt: point)
        let deadline = Date().addingTimeInterval(10)
        while model.toolkit.appIndex.count == before, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertEqual(model.toolkit.appIndex.count, before + 1, "refresh rescans and finds the new app")
        harness.choose(["Options", "Remove from Dock"], inMenuAt: point)
        XCTAssertFalse(model.showApplicationsStack)
        model.theme = "Graphite"
        XCTAssertEqual(model.studioHistory.count, 1)
        XCTAssertNotNil(model.studioHistory.last?.id)
        model.undoStudioLayout()
        XCTAssertTrue(model.showApplicationsStack)
        XCTAssertEqual(model.theme, "Graphite")
    }

    func testStackSortOrders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("StackSort-" + UUID().uuidString)
        folders.append(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func make(_ name: String, modified: TimeInterval, created: TimeInterval) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified), .creationDate: Date(timeIntervalSince1970: created)], ofItemAtPath: url.path)
            return url
        }
        // Creation dates stay at or before modification dates, as the file system requires.
        let b = try make("b.txt", modified: 300, created: 10), a = try make("a.png", modified: 100, created: 50), c = try make("c.txt", modified: 200, created: 150)
        let d = try make("d.txt", modified: 200, created: 150)
        let urls = [c, a, d, b].map { URL(fileURLWithPath: $0.path) }
        func names(_ order: StackSortOrder) -> [String] { order.sorted(urls).map(\.lastPathComponent) }
        XCTAssertEqual(names(.name), ["a.png", "b.txt", "c.txt", "d.txt"])
        XCTAssertEqual(names(.dateModified), ["b.txt", "c.txt", "d.txt", "a.png"], "newest first, names break ties")
        XCTAssertEqual(names(.dateCreated), ["c.txt", "d.txt", "a.png", "b.txt"])
        XCTAssertEqual(names(.dateAdded).count, 4)
        let kinds = names(.kind)
        XCTAssertTrue(kinds.first == "a.png" || kinds.last == "a.png", "kinds group together: \(kinds)")
        XCTAssertEqual(kinds.filter { $0.hasSuffix(".txt") }, ["b.txt", "c.txt", "d.txt"], "names break ties within a kind")
        XCTAssertEqual(StackSortOrder.allCases.map(\.id), StackSortOrder.allCases.map(\.title))
        XCTAssertEqual(StackDisplayStyle.allCases.map(\.id), ["Folder", "Stack"])
        XCTAssertEqual(StackViewStyle.allCases.map(\.title), ["Fan", "Grid", "List", "Automatic"])
        let missing = folder.appendingPathComponent("missing")
        for order in StackSortOrder.allCases {
            XCTAssertEqual(Set(order.sorted([missing, a])), [missing, a], "unreadable items still sort: \(order)")
        }
        XCTAssertEqual(StackSortOrder.dateModified.sorted([missing, a]), [a, missing], "unreadable dates sort last")
    }

    func testStackPreviewRefreshesWhenMiddleApplicationChanges() throws {
        let model = model(apps: 3)
        model.stackSort = .name
        let before = model.toolkit.applications
        let middle = try XCTUnwrap(before.firstIndex { $0.name == "Sample 00" })
        XCTAssertGreaterThan(middle, 0)
        XCTAssertLessThan(middle, before.count - 1)
        let previous = model.stackPreview(count: 3)
        XCTAssertTrue(previous.contains(before[middle]))

        let folder = URL(fileURLWithPath: model.toolkit.applicationRoots[0])
        let replacement = folder.appendingPathComponent("Sample 00 Replaced.app")
        try FileManager.default.createDirectory(at: replacement.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        var updated = before
        updated[middle] = DockApp(url: replacement)
        model.toolkit.applications = updated
        XCTAssertEqual(updated.count, before.count)
        XCTAssertEqual(updated.first, before.first)
        XCTAssertEqual(updated.last, before.last)
        let refreshed = model.stackPreview(count: 3)
        XCTAssertTrue(refreshed.contains(updated[middle]))
        XCTAssertFalse(refreshed.contains(before[middle]), "Equal-sized catalogs must not retain an obsolete stack icon")

        let harness = DockHarness(ApplicationsStackTile(model: model)
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = true }, size: CGSize(width: 90, height: 90))
        defer { harness.close() }
        harness.hover(CGPoint(x: 45, y: 50), entering: true)
        harness.hover(CGPoint(x: 200, y: 200), entering: false)
    }

    func testLauncherWindowOpensClosesOnResignAndEscape() {
        let model = model(apps: 2)
        let launcher = AppsLauncher.shared
        launcher.close() // closing when nothing is open is a no-op
        launcher.show(model: model)
        let first = launcher.panel
        XCTAssertNotNil(first)
        XCTAssertTrue(first?.canBecomeKey ?? false, "the borderless chooser must take keyboard input")
        XCTAssertFalse(first?.hasShadow ?? true, "no shadow is cut from the still-empty window")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: first)
        XCTAssertNil(launcher.panel, "losing key status dismisses the chooser")
        launcher.toggle(model: model)
        let second = launcher.panel
        XCTAssertNotNil(second)
        second?.cancelOperation(nil)
        XCTAssertNil(launcher.panel, "Esc dismisses the chooser")
        let deadline = Date().addingTimeInterval(5) // the fade-out completion orders the panel out
        while second?.contentView != nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertFalse(second?.isVisible ?? true)
        XCTAssertNil(second?.contentView)
    }

    func testWindowShadowWaitsForTheEntranceToFinish() {
        let launcher = AppsLauncher.shared
        launcher.show(model: model(apps: 2))
        let panel = launcher.panel
        XCTAssertEqual(panel?.hasShadow, false)
        let deadline = Date().addingTimeInterval(5)
        while panel?.hasShadow == false, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(panel?.hasShadow, true, "the shadow is computed once both glass pieces are drawn")
    }

    func testOnlyTheGlassPiecesTakeClicks() {
        let size = AppsLauncher.panelSize, barBottom = AppsLauncher.barSize.height
        for point in [CGPoint(x: size.width / 2, y: barBottom / 2), CGPoint(x: 170, y: barBottom / 2), CGPoint(x: 660, y: barBottom / 2),
                      CGPoint(x: size.width / 2, y: 300), CGPoint(x: 1, y: 300), CGPoint(x: size.width / 2, y: size.height - 1)] {
            XCTAssertTrue(AppsLauncher.hits(point, in: size), "\(point) is on the glass")
        }
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: size.width - 1, y: 40), CGPoint(x: 80, y: 40), // beside the capsule
                      CGPoint(x: 164, y: 2), // the capsule's own corner
                      CGPoint(x: size.width / 2, y: barBottom + 5), // the gap
                      CGPoint(x: 2, y: barBottom + AppsLauncher.barGap + 2), CGPoint(x: size.width - 2, y: size.height - 2)] { // panel corners
            XCTAssertFalse(AppsLauncher.hits(point, in: size), "\(point) is transparent")
        }
    }

    func testClicksBesideTheGlassDismissLikeClickingOutside() {
        let launcher = AppsLauncher.shared, model = model(apps: 2)
        func click(_ type: NSEvent.EventType, x: CGFloat, topY: CGFloat, on panel: NSPanel) {
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: panel.frame.height - topY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        launcher.show(model: model)
        guard let panel = launcher.panel else { return XCTFail("no panel") }
        click(.leftMouseUp, x: 2, topY: 2, on: panel)
        XCTAssertNotNil(launcher.panel, "only a press dismisses")
        click(.rightMouseDown, x: AppsLauncher.pieces(in: panel.frame.size).bar.minX + 10, topY: 40, on: panel)
        XCTAssertNotNil(launcher.panel, "a click on the capsule stays open")
        click(.leftMouseDown, x: panel.frame.width / 2, topY: AppsLauncher.barSize.height + 5, on: panel)
        XCTAssertNil(launcher.panel, "a click in the gap closes")

        launcher.show(model: model)
        guard let reopened = launcher.panel else { return XCTFail("no panel") }
        click(.rightMouseDown, x: 2, topY: 2, on: reopened)
        XCTAssertNil(launcher.panel, "as does a right click in a corner")
    }

    func testLauncherToleratesScreensDisconnectingBeforePresentation() throws {
        let outside = NSPoint(x: -100000, y: -100000)
        XCTAssertNil(AppsLauncher.visibleFrame(at: outside, screens: [], main: nil))
        let screen = try XCTUnwrap(NSScreen.screens.first)
        XCTAssertEqual(AppsLauncher.visibleFrame(at: NSPoint(x: screen.frame.midX, y: screen.frame.midY), screens: [screen], main: nil), screen.visibleFrame)
        XCTAssertEqual(AppsLauncher.visibleFrame(at: outside, screens: [], main: screen), screen.visibleFrame)
        XCTAssertEqual(AppsLauncher.visibleFrame(at: outside, screens: [screen], main: nil), screen.visibleFrame)
        let launcher = AppsLauncher.shared
        launcher.close()
        launcher.show(model: model(apps: 1), visibleFrame: nil)
        XCTAssertNil(launcher.panel)
    }

    func testReducedMotionShowsTheLauncherWithoutWaitingForAnAnimation() {
        XCTAssertEqual(AppsLauncherView.entranceScale(shown: false, reduceMotion: false), 0.96)
        XCTAssertEqual(AppsLauncherView.entranceScale(shown: true, reduceMotion: false), 1)
        XCTAssertEqual(AppsLauncherView.entranceScale(shown: false, reduceMotion: true), 1)
        XCTAssertEqual(PressScaleStyle.scale(pressed: true, reduceMotion: true), 1)
        XCTAssertEqual(PressScaleStyle.scale(pressed: true, reduceMotion: false), 0.94)
        XCTAssertEqual(PressScaleStyle.scale(pressed: false, reduceMotion: false), 1)
        XCTAssertNil(AppsLauncherView.entrance(reduceMotion: true))
        XCTAssertNotNil(AppsLauncherView.entrance(reduceMotion: false))

        let model = model(apps: 1)
        var entered = 0
        let view = AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState(), close: {}, entered: { entered += 1 })
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = true }
        let harness = DockHarness(view, size: AppsLauncher.panelSize)
        defer { harness.close() }
        harness.spin(0.5)
        XCTAssertEqual(entered, 1, "showing immediately must still finish the chooser setup")
    }

    func testAppChoicePanelsShowAndDismissImmediatelyWithReducedMotion() {
        let panel = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = NSView()
        var presentations = 0
        panel.showAppChoices(duration: 10, reduceMotion: true) { shown in
            presentations += 1
            XCTAssertTrue(shown === panel)
            XCTAssertEqual(shown.alphaValue, 1)
        }
        panel.dismissAppChoices(duration: 10, reduceMotion: true)
        XCTAssertEqual(presentations, 1)
        XCTAssertNil(panel.contentView)
    }

    func testAppChoicePanelsFinishTheirAnimatedPresentationAndDismissal() async throws {
        // The hosted Window Server can cover every test window. Supply its
        // visibility report while exercising the real panel animator and callbacks.
        final class UnoccludedPanel: NSPanel {
            override var occlusionState: NSWindow.OcclusionState { .visible }
        }
        let panel = UnoccludedPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 80),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let content = NSView()
        panel.contentView = content
        panel.showAppChoices(duration: 0.02, reduceMotion: false) { shown in
            XCTAssertEqual(shown.alphaValue, 0)
            shown.orderFront(nil)
        }
        for _ in 0..<100 where panel.alphaValue < 0.99 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.01)
        panel.dismissAppChoices(duration: 0.02, reduceMotion: false)
        XCTAssertTrue(panel.contentView === content, "The panel keeps its contents through the fade")
        for _ in 0..<100 where panel.contentView != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView)
        XCTAssertEqual(panel.alphaValue, 0, accuracy: 0.01, "The native animator completed its fade")
    }

    func testDismissedAppChoicesReleaseTheirHiddenContentsImmediately() {
        let frame = NSRect(x: -20_000, y: -20_000, width: 200, height: 100)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = NSView()
        panel.orderBack(nil)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.occlusionState.contains(.visible))
        panel.dismissAppChoices(duration: 10, reduceMotion: false)
        XCTAssertNil(panel.contentView, "An offscreen stack has nothing to fade")

        panel.contentView = NSView()
        XCTAssertFalse(panel.isVisible)
        panel.dismissAppChoices(duration: 10, reduceMotion: false)
        XCTAssertNil(panel.contentView, "The chooser hidden for Finder's file picker can finish immediately")
    }

    /// Reduce Transparency and Increase Contrast, offscreen: opaque plates, a full border and a clear gap.
    /// DockPlate takes its non-glass path here, so this says nothing about real Liquid Glass.
    func testPlatesStayOpaqueAndOutlinedForAccessibilitySettings() throws {
        let model = model(apps: 0)
        let size = AppsLauncher.panelSize, results = AppsLauncher.pieces(in: size).results
        let view = AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState()) {}
            .transformEnvironment(\.self) { $0._accessibilityReduceTransparency = true; $0._colorSchemeContrast = .increased }
        let harness = DockHarness(view, size: size)
        defer { harness.close() }
        harness.spin(0.6)
        let bitmap = try XCTUnwrap(harness.host.bitmapImageRepForCachingDisplay(in: harness.host.bounds))
        harness.host.cacheDisplay(in: harness.host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        func color(_ x: CGFloat, _ y: CGFloat) -> NSColor { bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))!.usingColorSpace(.sRGB)! }
        XCTAssertEqual(color(size.width / 2, 40).alphaComponent, 1, accuracy: 0.01, "the capsule is opaque")
        XCTAssertEqual(color(100, results.midY).alphaComponent, 1, accuracy: 0.01, "and so is the panel")
        XCTAssertEqual(color(size.width / 2, 85).alphaComponent, 0, accuracy: 0.01, "the gap stays clear")
        XCTAssertEqual(color(1, 1).alphaComponent, 0, accuracy: 0.01, "and so do the corners")
        let fill = color(100, results.midY), edge = color(0.75, results.midY)
        XCTAssertGreaterThan(abs(fill.redComponent - edge.redComponent), 0.4, "the raised-contrast border is not cut off at the window edge")
    }

    func testPanelFloatsInTheUpperMiddleAndRemembersLayout() {
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 944)
        let frame = AppsLauncher.frame(in: visible)
        XCTAssertEqual(frame.size, AppsLauncher.panelSize, "a fixed, sensible size rather than the whole screen")
        XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
        XCTAssertGreaterThan(frame.midY, visible.midY, "sits above centre, like Spotlight")
        let small = AppsLauncher.frame(in: NSRect(x: 100, y: 50, width: 600, height: 400))
        XCTAssertEqual(small.size, CGSize(width: 552, height: 352), "shrinks to fit small screens")
        XCTAssertEqual(small.maxY, 426)

        let model = model(apps: 1)
        let launcher = AppsLauncher.shared
        launcher.show(model: model)
        XCTAssertLessThan(launcher.panel?.frame.width ?? .infinity, (launcher.panel?.screen ?? NSScreen.main)?.frame.width ?? 0)
        launcher.chooser.layout = .list
        launcher.close()
        XCTAssertEqual(model.defaults.string(forKey: "appsChooserLayout"), "list")
        launcher.chooser.category = .games
        launcher.show(model: model, query: "Sam")
        XCTAssertEqual(launcher.chooser.layout, .list, "the view choice persists between openings")
        XCTAssertEqual(launcher.chooser.query, "Sam")
        XCTAssertNil(launcher.chooser.category, "each opening starts on All")
        launcher.chooser.layout = .icons
    }

    func testSmallScreensKeepBothPiecesUsable() throws {
        XCTAssertEqual(AppsChooserState.columns(fitting: AppsLauncher.panelSize.width), 7)
        XCTAssertEqual(AppsChooserState.columns(fitting: 552), 6)
        XCTAssertEqual(AppsChooserState.columns(fitting: 452), 5)
        XCTAssertEqual(AppsChooserState.columns(fitting: 60), 1)

        let narrow = AppsLauncher.frame(in: NSRect(x: 0, y: 0, width: 500, height: 360))
        XCTAssertEqual(narrow.size, CGSize(width: 452, height: 312))
        let squeezed = AppsLauncher.pieces(in: narrow.size)
        XCTAssertEqual(squeezed.bar, CGRect(x: 0, y: 0, width: 452, height: 80), "the capsule narrows to the window")
        XCTAssertEqual(squeezed.results.height, 221)

        // The real view at a short, narrow size matches the geometry that decides which clicks dismiss.
        let size = AppsLauncher.frame(in: NSRect(x: 0, y: 0, width: 600, height: 400)).size
        let pieces = AppsLauncher.pieces(in: size)
        XCTAssertEqual(pieces.bar, CGRect(x: 17, y: 0, width: 518, height: 80))
        let model = model(apps: 8)
        let state = AppsChooserState()
        state.columns = AppsChooserState.columns(fitting: size.width)
        let harness = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: state) {}, size: size)
        defer { harness.close() }
        harness.spin(0.5)
        let results = try XCTUnwrap(harness.frame("Applications")), button = try XCTUnwrap(harness.frame("View and category options"))
        XCTAssertEqual(results.width, pieces.results.width, accuracy: 1)
        XCTAssertEqual(results.height, pieces.results.height, accuracy: 1)
        XCTAssertEqual(results.minY, 0, accuracy: 1, "the panel ends at the bottom of the window")
        XCTAssertEqual(button.midY, size.height - pieces.bar.midY, accuracy: 1, "the capsule stays at the top")
        XCTAssertLessThan(button.maxX, pieces.bar.maxX, "with its menu button inside it")

        let first = try XCTUnwrap(harness.frame("Sample 00")), second = try XCTUnwrap(harness.frame("Sample 01")), wrapped = try XCTUnwrap(harness.frame("Sample 05"))
        XCTAssertLessThanOrEqual(first.maxX, second.minX + 1, "cells do not overlap")
        XCTAssertLessThan(wrapped.maxY, first.minY + 1, "the seventh app wraps to a second row of six")
        state.count = 20
        XCTAssertTrue(state.handleKey(key(125)))
        XCTAssertEqual(state.selection, 6, "Down moves by the visible row")
    }

    func testFinderNamesSurviveScanningSavedHistoryAndAppSelection() throws {
        let model = model(apps: 1)
        let root = URL(fileURLWithPath: try XCTUnwrap(model.toolkit.applicationRoots.first))
        let bundle = root.appendingPathComponent("Spruce.app Studio.app")
        let fixtures = [(bundle, "Spruce.app Studio"), (root.appendingPathComponent("Name.app.app"), "Name.app"),
                        (root.appendingPathComponent("Lumen.APP Tools.App"), "Lumen.APP Tools")]
        for (index, fixture) in fixtures.enumerated() {
            let contents = fixture.0.appendingPathComponent("Contents")
            let executable = contents.appendingPathComponent("MacOS/Fixture")
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            let info = ["CFBundleIdentifier": "test.finderName.\(index)", "CFBundleName": fixture.1, "CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            XCTAssertEqual(DockApp(url: fixture.0).name, fixture.1, "Finder reported \(FileManager.default.displayName(atPath: fixture.0.path))")
        }

        let store = AppIndexStore(url: root.appendingPathComponent("Names.yml"))
        model.toolkit.appIndexStore = store
        var cached = Toolkit.applicationRecords([root.path])
        for (url, expected) in fixtures {
            let index = try XCTUnwrap(cached.firstIndex { $0.path == url.path })
            XCTAssertEqual(cached[index].name, expected)
            cached[index].name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        // A catalog created before the one-time Finder label check has no marker for any app.
        for index in cached.indices { cached[index].checkedFinderName = false }
        let studio = try XCTUnwrap(cached.firstIndex { $0.path == bundle.path })
        cached[studio].aliases = ["design tools"]
        cached[studio].lookups = ["daily work": 4]
        let custom = try XCTUnwrap(cached.firstIndex { $0.name == "Sample 00" })
        cached[custom].name = "Personal label"
        store.save(cached)

        model.toolkit.scanApplications(force: true)
        let state = AppsChooserState()
        var closed = 0
        let harness = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: state, mode: .add) { closed += 1 }, size: AppsLauncher.panelSize)
        defer { harness.close() }
        let deadline = Date().addingTimeInterval(6)
        while model.toolkit.scanningApps && Date() < deadline { harness.spin(0.02) }
        XCTAssertFalse(model.toolkit.scanningApps)
        for (url, expected) in fixtures {
            XCTAssertEqual(model.toolkit.appIndex.record(atPath: url.path)?.name, expected)
        }
        let saved = AppSearchIndex(store.load())
        XCTAssertEqual(saved.record(atPath: bundle.path)?.name, "Spruce.app Studio")
        XCTAssertEqual(saved.record(atPath: bundle.path)?.checkedFinderName, true)
        XCTAssertEqual(saved.record(atPath: bundle.path)?.aliases, ["design tools"])
        XCTAssertEqual(saved.record(atPath: bundle.path)?.lookups, ["daily work": 4])
        XCTAssertEqual(saved.record(atPath: cached[custom].path)?.name, "Personal label")
        for term in ["design tools", "daily work", "Spruce.app Studio"] {
            harness.enter(term)
            harness.spin(0.12)
            XCTAssertEqual(state.results(in: model.toolkit.appIndex).map(\.id), [bundle.path], term)
            XCTAssertTrue(harness.has("Spruce.app Studio"))
        }
        harness.press("Spruce.app Studio")
        XCTAssertEqual(model.apps.map(\.id), [bundle.path])
        XCTAssertEqual(model.apps.map(\.name), ["Spruce.app Studio"])
        XCTAssertEqual(closed, 1)
    }

    func testChooserKeepsTheKeyboardChoiceWhenARefreshReordersMatches() throws {
        let model = model(apps: 3)
        let kit = model.toolkit, state = AppsChooserState()
        let host = DockHarness(AppsLauncherView(model: model, kit: kit, state: state) {}, size: AppsLauncher.panelSize)
        defer { host.close() }
        func isSelected(_ name: String) throws -> Bool {
            let button = try XCTUnwrap(host.node(name))
            guard button.responds(to: NSSelectorFromString("isAccessibilitySelected")) else { return false }
            return try XCTUnwrap(button.value(forKey: "accessibilitySelected") as? NSNumber).boolValue
        }
        host.enter("Sample")
        let selected = try XCTUnwrap(kit.appIndex.search("Sample 01").first)
        XCTAssertTrue(state.handleKey(key(125)))
        host.spin()
        XCTAssertTrue(try isSelected("Sample 01"))

        // A scanner refresh can reorder results without changing their count.
        let moved = try XCTUnwrap(kit.appIndex.search("Sample 02").first)
        let earlier = moved.url.deletingLastPathComponent().appendingPathComponent("Sample 00A.app")
        try FileManager.default.moveItem(at: moved.url, to: earlier)
        kit.scanApplications(force: true)
        let deadline = Date().addingTimeInterval(5)
        while kit.scanningApps, Date() < deadline { host.spin(0.02) }
        host.spin()
        XCTAssertFalse(kit.scanningApps)
        XCTAssertEqual(state.count, 3)
        XCTAssertEqual(state.results(in: kit.appIndex).map(\.name), ["Sample 00", "Sample 00A", "Sample 01"])
        XCTAssertTrue(try isSelected("Sample 01"), "Assistive technology keeps the user's selected app")
        XCTAssertFalse(try isSelected("Sample 00A"))
        let field = try XCTUnwrap(host.textFields().first)
        NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field)
        XCTAssertEqual(launched.last?.path, selected.url.path, "Return opens the app that was highlighted before refresh")
        host.spin()
        host.click(try XCTUnwrap(host.center("Sample 01")))
        XCTAssertEqual(launched.map(\.path), [selected.url.path, selected.url.path])

        host.enter("Sample 00")
        XCTAssertEqual(state.selection, 0, "A new search starts at its top result")
        XCTAssertTrue(state.handleKey(key(125)))
        kit.applications = [try XCTUnwrap(kit.appIndex.search("Sample 00").first)]
        host.spin()
        XCTAssertEqual(state.count, 1)
        XCTAssertEqual(state.selection, 0, "If the chosen app disappears keep the selection in bounds")
        kit.applications = []
        host.spin()
        XCTAssertEqual(state.count, 0)
        XCTAssertEqual(state.selection, 0)
        model.apps = [DockApp(url: earlier)]
        host.spin()
        XCTAssertEqual(state.count, 1, "An available pin outside the current catalog still appears")
        try FileManager.default.removeItem(at: earlier)
        model.objectWillChange.send()
        host.spin()
        XCTAssertEqual(state.count, 0, "A disconnected pin is removed even when the catalog revision stays the same")
    }

    func testLauncherHoverHighlightsThePointedAppAndClearsOnExit() throws {
        let model = model(apps: 3)
        model.theme = "Graphite"
        let state = AppsChooserState()
        state.layout = .list
        let view = AppsLauncherView(model: model, kit: model.toolkit, state: state, close: {})
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = true }
            .environment(\.colorScheme, .light)
        let harness = DockHarness(view, size: AppsLauncher.panelSize)
        defer { harness.close() }
        // Match the launcher's real window level so another ordinary window cannot occlude
        // the tracking regions. Keep the hardware cursor clear of the row being sampled.
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let x = NSEvent.mouseLocation.x < screen.midX ? screen.maxX - harness.window.frame.width : screen.minX
        harness.window.setFrameOrigin(CGPoint(x: x, y: screen.minY + 16))
        harness.window.level = .popUpMenu
        harness.window.appearance = NSAppearance(named: .aqua)
        harness.window.acceptsMouseMovedEvents = true
        harness.window.orderFrontRegardless()
        XCTAssertFalse(harness.window.canBecomeKey)
        XCTAssertTrue(widgetsWait { harness.window.occlusionState.contains(.visible) })
        let frame = try XCTUnwrap(harness.frame("Sample 01"))
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let outside = CGPoint(x: center.x, y: 8)
        XCTAssertFalse(frame.contains(outside))
        let rect = harness.host.convert(CGRect(x: center.x, y: center.y, width: 3, height: 3), from: nil)
        XCTAssertTrue(harness.host.bounds.contains(rect))
        func rowBrightness() -> CGFloat? {
            harness.host.displayIfNeeded()
            guard let bitmap = harness.host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            harness.host.cacheDisplay(in: rect, to: bitmap)
            return bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
                .usingColorSpace(.deviceRGB)?.brightnessComponent
        }
        harness.hover(outside, entering: false)
        let initial = try XCTUnwrap(rowBrightness())
        harness.hover(center, entering: true)
        XCTAssertTrue(widgetsWait { rowBrightness().map { $0 < initial - 0.02 } == true },
                      "A pointer must darken the light row background (before \(initial), after \(String(describing: rowBrightness())))")
        harness.hover(outside, entering: false)
        XCTAssertTrue(widgetsWait { rowBrightness().map { abs($0 - initial) < 0.005 } == true },
                      "The row must return to its original brightness after the pointer leaves")
        XCTAssertTrue(launched.isEmpty)
    }

    func testChooserSearchesFiltersAndLaunches() {
        let model = model(apps: 40) // 41 with Finder
        let state = AppsChooserState()
        var closed = 0
        let view = AppsLauncherView(model: model, kit: model.toolkit, state: state) { closed += 1 }
        let harness = DockHarness(view, size: AppsLauncher.panelSize)
        defer { harness.close() }
        harness.spin(0.4)
        XCTAssertEqual(state.count, 41)
        XCTAssertTrue(harness.has("Applications"), "launch mode names the results panel Applications")
        let index = model.toolkit.appIndex
        XCTAssertEqual(state.results(in: index).map { index.name(of: $0) }.prefix(2), ["Finder", "Sample 00"], "an empty search lists apps by name")

        XCTAssertTrue(harness.has("View and category options"), "\(harness.labels())")

        // Search filters at once; the arrow keys move the selection and Return picks it.
        harness.enter("sam 02")
        harness.spin(0.15)
        XCTAssertEqual(state.results(in: index).map { index.name(of: $0) }, ["Sample 02"])
        harness.enter("Sample 0")
        harness.spin(0.3)
        XCTAssertEqual(state.count, 10)
        XCTAssertTrue(harness.has("Clear search"))
        XCTAssertFalse(state.handleKey(key(124)), "Typing a search keeps horizontal arrows available to edit its text")
        XCTAssertFalse(state.handleKey(key(126, flags: .shift)), "Text selection stays with the field editor")
        XCTAssertTrue(state.handleKey(key(125)))
        XCTAssertEqual(state.selection, 1)
        harness.spin(0.2)
        let field = harness.textFields()[0]
        if let action = field.action { NSApp.sendAction(action, to: field.target, from: field) }
        harness.spin()
        XCTAssertEqual(launched.last?.lastPathComponent, "Sample 01.app")
        XCTAssertEqual(closed, 1)
        harness.press("Clear search")
        harness.enter("zzzz-no-such-app")
        harness.spin(0.3)
        XCTAssertEqual(state.count, 0)
        XCTAssertEqual(state.selection, 0)
        if let action = field.action { NSApp.sendAction(action, to: field.target, from: field) }
        XCTAssertEqual(closed, 1, "Return with no match does nothing")
        harness.enter("")
        harness.spin(0.3)

        // Icon clicks and shortcut menus launch and pin the selected app.
        guard let icon = harness.center("Sample 01") else { return XCTFail("icon missing: \(harness.labels())") }
        harness.press("Sample 01")
        XCTAssertEqual(launched.last?.lastPathComponent, "Sample 01.app")
        XCTAssertEqual(harness.menuTitles(at: icon), ["Open", "Keep in Dock", "Show in Finder"])
        harness.choose("Open", inMenuAt: icon)
        XCTAssertEqual(launched.count, 3)
        harness.choose("Keep in Dock", inMenuAt: icon)
        XCTAssertTrue(model.apps.contains { $0.url.lastPathComponent == "Sample 01.app" })
        harness.choose("Show in Finder", inMenuAt: icon)
        if case .reveal(let urls)? = effects.last { XCTAssertEqual(urls.first?.lastPathComponent, "Sample 01.app") } else { XCTFail("reveal should go through effects") }

        // The list shows the same apps one per row and scrolls to keep the selection visible.
        state.layout = .list
        harness.spin(0.2)
        XCTAssertTrue(harness.has("Sample 02"), "\(harness.labels())")
        state.selection = 35
        harness.spin(0.3)
        state.layout = .icons
    }

    /// Presses the labelled "…" button as an assistive client would and returns the menu it pops.
    private func openOptions(_ harness: DockHarness) -> NSMenu? {
        var opened: NSMenu?
        AppsLauncher.shared.presentOptions = { menu, button in
            opened = menu
            XCTAssertNotNil(button.window, "the menu anchors to the on-screen button")
        }
        harness.press("View and category options")
        return opened
    }

    private func choose(_ title: String, from harness: DockHarness) {
        guard let menu = openOptions(harness), let index = menu.items.firstIndex(where: { $0.title == title }) else { return XCTFail("no menu item \(title)") }
        menu.performActionForItem(at: index)
        harness.spin(0.2)
    }

    func testOptionsMenuChangesTheViewAndCategory() {
        let model = model(apps: 25) // Utilities, Games, and uncategorized
        let state = AppsChooserState()
        state.reset(query: "", defaults: model.defaults)
        let harness = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: state) {}, size: AppsLauncher.panelSize)
        defer { harness.close() }
        harness.spin(0.4)

        let menu = openOptions(harness)
        let titles = menu?.items.map(\.title) ?? []
        XCTAssertEqual(Array(titles.prefix(4)), ["View as Icons", "View as List", "", "All Categories"])
        XCTAssertTrue(["Utilities", "Games", "Other"].allSatisfy(titles.contains), "\(titles)")
        XCTAssertFalse(titles.contains("Social"), "only categories that have apps")
        XCTAssertEqual(menu?.items.filter { $0.state == .on }.map(\.title), ["View as Icons", "All Categories"])
        XCTAssertNotNil(menu?.items.first?.image)
        XCTAssertTrue(menu?.items[2].isSeparatorItem ?? false, "view and category choices are separate groups")

        choose("View as List", from: harness)
        XCTAssertEqual(state.layout, .list)
        XCTAssertEqual(model.defaults.string(forKey: "appsChooserLayout"), "list")
        choose("Games", from: harness)
        XCTAssertEqual(state.category, .games)
        XCTAssertEqual(state.count, 10)
        XCTAssertEqual(openOptions(harness)?.items.filter { $0.state == .on }.map(\.title), ["View as List", "Games"])

        state.selection = 3
        choose("All Categories", from: harness)
        XCTAssertNil(state.category)
        XCTAssertEqual(state.selection, 0, "changing the category restarts the selection")
        choose("View as Icons", from: harness)
        XCTAssertEqual(state.layout, .icons)
        choose("Refresh Applications", from: harness)
        var refreshed = false
        let emptyMenu = state.optionsMenu(apps: []) { refreshed = true }
        XCTAssertEqual(emptyMenu.items.map(\.title), ["View as Icons", "View as List", "", "All Categories", "", "Refresh Applications"])
        emptyMenu.performActionForItem(at: emptyMenu.indexOfItem(withTitle: "Refresh Applications"))
        XCTAssertTrue(refreshed)
    }

    func testArrowKeysMoveTheSelectionByIconAndRow() {
        let launcher = AppsLauncher.shared
        launcher.show(model: model(apps: 2))
        let state = launcher.chooser
        state.count = 20
        launcher.panel?.keyDown(with: key(124)) // right
        XCTAssertEqual(state.selection, 1)
        launcher.panel?.keyDown(with: key(125)) // down one row of seven
        XCTAssertEqual(state.selection, 1 + state.columns)
        launcher.panel?.keyDown(with: key(126)) // up
        XCTAssertEqual(state.selection, 1)
        launcher.panel?.keyDown(with: key(123)) // left
        XCTAssertEqual(state.selection, 0)
        launcher.panel?.keyDown(with: key(123))
        XCTAssertEqual(state.selection, 0, "the selection stops at the first app")
        state.selection = 18
        state.move(7)
        XCTAssertEqual(state.selection, 19, "and at the last")
        launcher.panel?.keyDown(with: key(0)) // other keys pass through to AppKit
        XCTAssertEqual(state.selection, 19)
        state.layout = .list
        XCTAssertFalse(state.handleKey(key(124)), "left and right stay with the search text in the list")
        XCTAssertTrue(state.handleKey(key(126)))
        XCTAssertEqual(state.selection, 18, "up moves one row in the list")
        state.count = 0
        state.move(1)
        XCTAssertEqual(state.selection, 18, "an empty result list leaves the selection alone")
        state.layout = .icons
    }

    func testCategoriesFollowTheBundleCategoryType() {
        let app = "/Applications/A.app"
        let cases: [(String?, String, AppCategory)] = [
            ("public.app-category.productivity", app, .productivity),
            ("public.app-category.finance", app, .productivity),
            ("public.app-category.photography", app, .creativity),
            ("public.app-category.developer-tools", app, .developer),
            ("public.app-category.utilities", app, .utilities),
            ("public.app-category.social-networking", app, .social),
            ("public.app-category.entertainment", app, .entertainment),
            ("public.app-category.news", app, .reading),
            ("public.app-category.education", app, .education),
            ("public.app-category.games", app, .games),
            ("public.app-category.puzzle-games", app, .games),
            ("public.app-category.healthcare-fitness", app, .health),
            ("public.app-category.travel", app, .other),
            (nil, "/System/Applications/Utilities/Terminal.app", .utilities),
            (nil, app, .other),
        ]
        for (type, path, expected) in cases { XCTAssertEqual(AppCategory(categoryType: type, path: path), expected, type ?? path) }
    }

    func testPlusAndReplaceOpenTheLauncherInTheirModes() {
        let model = model(apps: 2)
        let launcher = AppsLauncher.shared
        model.systemError = "stale"
        model.addApps()
        let first = launcher.panel
        XCTAssertNotNil(first, "+ opens the Applications chooser")
        XCTAssertNil(model.systemError)
        let sample = model.toolkit.appIndex.search("Sample 00")[0]
        model.showAppPicker(replacing: sample) // reopening while open swaps in a fresh panel
        XCTAssertNotNil(launcher.panel)
        XCTAssertFalse(launcher.panel === first)
        XCTAssertEqual(launcher.mode, .replace(sample))
        launcher.closeEditing()
        XCTAssertNil(launcher.panel, "losing the licence closes a replace launcher")
        model.showAppLauncher(query: "Sample")
        XCTAssertFalse(launcher.chooser.searchIsEmpty, "a widget query pre-fills the search")
        launcher.closeEditing()
        XCTAssertNotNil(launcher.panel, "a plain launch launcher stays open without a licence")
        launcher.close()
        XCTAssertEqual(launcher.mode, .launch)
        XCTAssertEqual(AppsLauncher.Mode.launch.title, nil)
        XCTAssertEqual(AppsLauncher.Mode.replace(sample).title, "Replace " + sample.name)
    }

    /// AppKit exposes static text through AXValue. Buttons generally use AXLabel.
    private func showsText(_ text: String, in harness: DockHarness) -> Bool {
        harness.nodes().contains { node in
            ["accessibilityValue", "accessibilityLabel", "accessibilityTitle"].contains { DockHarness.get(node, $0) as? String == text }
        }
    }

    func testAddModePinsOnceAndCloses() {
        let model = model(apps: 3)
        var closed = 0
        let harness = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState(), mode: .add) { closed += 1 }, size: AppsLauncher.panelSize)
        defer { harness.close() }
        harness.spin(0.4)
        XCTAssertTrue(harness.has("Add an app to the Dock"), "\(harness.labels())")
        harness.press("Sample 01")
        XCTAssertEqual(model.apps.map(\.url.lastPathComponent), ["Sample 01.app"])
        XCTAssertEqual(closed, 1)
        XCTAssertTrue(launched.isEmpty, "adding never launches")
        harness.spin(0.2)
        harness.press("Sample 01")
        XCTAssertEqual(model.apps.count, 1, "an app already in the Dock is not added again")
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(model.systemError, "That application is already in the Dock.")
        harness.enter("Sample 01")
        harness.spin(0.2)
        XCTAssertNil(model.systemError)
        let pinnedField = harness.textFields()[0]
        if let action = pinnedField.action { NSApp.sendAction(action, to: pinnedField.target, from: pinnedField) }
        harness.spin()
        XCTAssertEqual(model.systemError, "That application is already in the Dock.")
        XCTAssertTrue(showsText("That application is already in the Dock.", in: harness), "Return exposes the same visible status as clicking a pinned result")
        XCTAssertEqual(closed, 1)
        // Return adds the selected (top) match; a vanished bundle reports the error inline and stays open.
        harness.enter("Sample 02")
        harness.spin(0.3)
        let field = harness.textFields()[0]
        if let action = field.action { NSApp.sendAction(action, to: field.target, from: field) }
        XCTAssertEqual(model.apps.count, 2)
        XCTAssertEqual(closed, 2)
        try? FileManager.default.removeItem(at: model.toolkit.appIndex.search("Sample 00")[0].url)
        harness.enter("Sample 00")
        harness.spin(0.3)
        if let action = field.action { NSApp.sendAction(action, to: field.target, from: field) }
        harness.spin(0.2)
        XCTAssertEqual(closed, 2)
        XCTAssertEqual(model.systemError, "This application is no longer installed.")
    }

    func testReplaceModeSwapsTheTile() {
        let model = model(apps: 3)
        let index = model.toolkit.appIndex
        let old = index.search("Sample 00")[0], new = index.search("Sample 01")[0]
        model.apps = [old]
        model.systemError = "Problem" // renders the inline error in the header
        var closed = 0
        let harness = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState(), mode: .replace(old)) { closed += 1 }, size: AppsLauncher.panelSize)
        defer { harness.close() }
        harness.spin(0.4)
        XCTAssertTrue(harness.has("Replace " + old.name), "\(harness.labels())")
        harness.press("Sample 00") // already in the Dock: rejected, chooser stays open
        XCTAssertEqual(closed, 0)
        XCTAssertEqual(model.systemError, "That application is already in the Dock.")
        harness.press("Sample 01")
        XCTAssertEqual(model.apps, [new])
        XCTAssertEqual(closed, 1)
    }

    func testBrowseForAppAddsAndReplacesOutsideSearchRoots() throws {
        let model = model(apps: 2)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CustomApps-" + UUID().uuidString)
        folders.append(folder)
        let external = DockApp(url: folder.appendingPathComponent("Studio Tool.app"))
        try FileManager.default.createDirectory(at: external.url, withIntermediateDirectories: true)
        let ordinaryFile = folder.appendingPathComponent("Plain Text.app")
        try Data("hello".utf8).write(to: ordinaryFile)
        let disconnected = DockApp(url: folder.appendingPathComponent("Unmounted.app"))
        let paths = [ordinaryFile, disconnected.url, external.url].map(\.path)
        XCTAssertEqual(DockApp.savedApps(paths), [disconnected, external])
        let scanned = Toolkit.applicationRecords([folder.path]).map(\.path)
        XCTAssertFalse(scanned.contains(ordinaryFile.standardizedFileURL.path))
        XCTAssertTrue(scanned.contains(external.id))
        XCTAssertFalse(model.placeStudioItem(DockStudioItem(kind: .app, value: ordinaryFile.standardizedFileURL.path)))
        var answer: URL?
        model.chooseApplicationFile = { _ in answer }
        let state = AppsChooserState()
        var closed = 0
        let add = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: state, mode: .add) { closed += 1 }, size: AppsLauncher.panelSize)
        defer { add.close() }
        add.enter("Studio Tool")
        add.spin(0.3)
        XCTAssertEqual(state.count, 0)
        XCTAssertTrue(showsText("No Results", in: add))
        add.press("Browse for an app…")
        XCTAssertEqual(closed, 0)
        XCTAssertEqual(state.query, "Studio Tool", "Cancel keeps the search")
        answer = ordinaryFile
        add.press("Browse for an app…")
        XCTAssertTrue(model.apps.isEmpty)
        answer = external.url
        add.press("Browse for an app…")
        XCTAssertEqual(model.apps, [external])
        XCTAssertEqual(closed, 1)
        let index = model.toolkit.appIndex
        XCTAssertEqual(state.results(in: index, pins: [external, disconnected]), [external])
        XCTAssertEqual(index.search("ST", includingPins: [external], availableOnly: true), [external])
        XCTAssertTrue(index.search("SxT", includingPins: [external], availableOnly: true).isEmpty)
        let old = try XCTUnwrap(index.search("Sample 00").first)
        model.apps = [old]
        let replace = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState(), mode: .replace(old)) { closed += 1 }, size: AppsLauncher.panelSize)
        defer { replace.close() }
        replace.press("Browse for an app…")
        XCTAssertEqual(model.apps, [external])
        XCTAssertEqual(closed, 2)
        model.undoStudioLayout()
        XCTAssertEqual(model.apps, [old])
        XCTAssertTrue(launched.isEmpty)
    }

    func testFilePickerKeepsTheChooserOnCancelAndIgnoresStaleSelection() {
        let launcher = AppsLauncher.shared, model = model(apps: 1)
        var presentations = 0
        launcher.present = { _ in presentations += 1 }
        launcher.show(model: model, mode: .add, query: "Sample")
        let originalPanel = launcher.panel
        model.chooseApplicationFile = { _ in
            launcher.dismissForFocusChange()
            XCTAssertTrue(launcher.panel === originalPanel, "Finder taking focus must preserve the chooser")
            launcher.browseForApplication(model: model) { _ in XCTFail("Nested picker should not run") }
            return nil
        }
        launcher.browseForApplication(model: model) { _ in XCTFail("Cancel should not choose an app") }
        XCTAssertEqual(presentations, 2)
        XCTAssertEqual(launcher.chooser.query, "Sample")
        model.chooseApplicationFile = { _ in
            launcher.closeEditing()
            return model.toolkit.appIndex.search("Sample 00").first?.url
        }
        launcher.browseForApplication(model: model) { _ in XCTFail("A closed or replaced chooser must ignore a stale selection") }
        XCTAssertNil(launcher.panel)
        launcher.show(model: model)
        launcher.dismissForFocusChange()
        XCTAssertNil(launcher.panel, "Normal focus loss still dismisses the launcher")
    }

    func testRemovingAnExtraDockClosesOnlyItsOwnAppChoices() throws {
        let suite = "ApplicationsStackTests." + UUID().uuidString
        suites.append(suite)
        let workspace = DockWorkspace(defaults: UserDefaults(suiteName: suite)!, testing: true)
        workspace.configure = { dock in
            dock.model.toolkit.applicationRoots = []
            dock.model.toolkit.appIndexStore = AppIndexStore(url: nil, seedURL: nil)
        }
        for _ in 0..<3 { workspace.add() }
        suites.append(contentsOf: workspace.docks.map { workspace.prefix + $0.id })
        let launcherDock = workspace.docks[0], stackDock = workspace.docks[1], other = workspace.docks[2]
        let launcher = AppsLauncher.shared, stack = AppsStackPopover.shared
        let frame = CGRect(x: -4000, y: 0, width: 1100, height: 740)
        var presentations = 0
        launcher.present = { _ in presentations += 1 }
        launcher.show(model: launcherDock.model, mode: .add, query: "Studio", visibleFrame: frame)
        stack.show(model: stackDock.model, anchor: CGRect(origin: frame.origin, size: .zero), visible: frame)
        let launcherPanel = try XCTUnwrap(launcher.panel), stackPanel = try XCTUnwrap(stack.panel)

        workspace.remove(other.id)
        XCTAssertTrue(launcher.panel === launcherPanel)
        XCTAssertEqual(launcher.chooser.query, "Studio")
        XCTAssertTrue(stack.panel === stackPanel)
        XCTAssertNotNil(launcherPanel.contentView)
        XCTAssertNotNil(stackPanel.contentView)

        // Finder can finish after the Dock which opened Add App has gone away.
        let savedApps = launcherDock.model.apps
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        folders.append(directory)
        let choice = directory.appendingPathComponent("Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: choice, withIntermediateDirectories: true)
        launcherDock.model.chooseApplicationFile = { _ in
            workspace.remove(launcherDock.id)
            return choice
        }
        launcher.browseForApplication(model: launcherDock.model) { app in
            XCTFail("A removed Dock must ignore the outstanding Finder selection")
            launcherDock.model.pin(app)
        }
        XCTAssertEqual(launcherDock.model.apps, savedApps)
        XCTAssertNil(launcher.panel)
        XCTAssertNil(launcherPanel.contentView)
        XCTAssertEqual(presentations, 1)
        XCTAssertTrue(stack.panel === stackPanel)
        let replacement = model(apps: 0, scan: false)
        launcher.show(model: replacement, visibleFrame: frame)
        let replacementPanel = try XCTUnwrap(launcher.panel)
        workspace.remove(stackDock.id)
        XCTAssertNil(stack.panel)
        XCTAssertNil(stackPanel.contentView)
        XCTAssertTrue(launcher.panel === replacementPanel)
        XCTAssertNotNil(replacementPanel.contentView)
    }

    func testExistingLayoutDoesNotGainApplicationsStack() {
        let model = model(apps: 0)
        model.defaults.set([], forKey: "apps")
        model.defaults.removeObject(forKey: "showApplicationsStack")
        XCTAssertFalse(DockModel(defaults: model.defaults, purchasesEnabled: false).showApplicationsStack)
        model.defaults.removeObject(forKey: "apps")
        XCTAssertTrue(DockModel(defaults: model.defaults, purchasesEnabled: false).showApplicationsStack)
    }

    func testStackLeadsTheDockWhenEnabled() {
        let model = model(apps: 0)
        model.showApplicationsStack = true
        XCTAssertEqual(model.dockEntries.first?.id, DockEntry.applicationsID)
        XCTAssertEqual(model.defaults.object(forKey: "showApplicationsStack") as? Bool, true)
        model.showApplicationsStack = false
        XCTAssertEqual(model.dockEntries.map(\.id), model.orderedEntries.map(\.id))
    }

    func testEmptyCatalogShowsPlaceholder() {
        let model = model(apps: 0)
        model.toolkit.applicationRoots = []
        let state = AppsChooserState()
        let harness = DockHarness(AppsLauncherView(model: model, kit: model.toolkit, state: state) {}, size: AppsLauncher.panelSize)
        defer { harness.close() }
        harness.enter("nothing matches this")
        harness.spin(0.3)
        XCTAssertEqual(state.count, 0)
        harness.enter("")
        state.category = .games
        harness.spin(0.3)
        XCTAssertEqual(state.count, 0, "a category with no apps is empty without any search")
    }

    func testIndexEdgeCasesAndYAMLParsing() {
        let records = [
            AppSearchIndex.Record(path: "/Apps/One.app", name: "One", bundleIdentifier: "test.one", modified: nil, aliases: [], lookups: ["ed": 2, "editor": 5]),
            AppSearchIndex.Record(path: "/Apps/Two.app", name: "Two", bundleIdentifier: nil, modified: nil, aliases: [], lookups: ["ed": 7]),
        ]
        let index = AppSearchIndex(records)
        XCTAssertEqual(index.search("ed").first?.id, "/Apps/Two.app", "the most-launched learned match ranks first")
        let stranger = DockApp(url: URL(fileURLWithPath: "/Elsewhere/Stranger.app"))
        XCTAssertEqual(index.name(of: stranger), stranger.name, "apps outside the index fall back to their bundle name")
        XCTAssertTrue(index.apps(named: "nothing-by-this-name").isEmpty)

        // Lookups are written most-launched first.
        let yaml = AppIndexYAML.encode(records)
        XCTAssertLessThan(yaml.range(of: "\"editor\": 5")!.lowerBound, yaml.range(of: "\"ed\": 2")!.lowerBound)
        XCTAssertEqual(AppIndexYAML.decode(yaml), records)

        // Hand-edited files: bare and quoted list items, a single bare alias, and unterminated quotes.
        let edited = AppIndexYAML.decode("""
        apps:
          - name: Bare
            path: /Apps/Bare.app
            aliases: [first, "second", third]
            links: [/Apps/Alias.app, "/Apps/Alias, Two.app"]
          - name: Single
            path: /Apps/Single.app
            aliases: solo
          - name: Empty
            path: /Apps/Empty.app
            aliases:
          - name: "Broken
            path: /Apps/Broken.app
            aliases: ["unterminated]
        """)
        XCTAssertEqual(edited.map(\.aliases), [["first", "second", "third"], ["solo"], [], ["\"unterminated"]])
        XCTAssertEqual(edited.first?.linkedPaths, ["/Apps/Alias.app", "/Apps/Alias, Two.app"])
        XCTAssertEqual(edited.last?.name, "", "an unterminated quoted scalar reads as empty")
    }

    func testAppSearchMatchesPartialWordsAfterLiteralAndLearnedResults() {
        let index = AppSearchIndex([
            .init(path: "/Apps/Visual Studio Code.app", name: "Visual Studio Code", bundleIdentifier: nil, modified: nil),
            .init(path: "/Apps/Transfers.app", name: "Transfers", bundleIdentifier: nil, modified: nil, aliases: ["Google Drive"]),
            .init(path: "/Apps/Shortcut.app", name: "Shortcut", bundleIdentifier: nil, modified: nil, aliases: ["vis cod"]),
            .init(path: "/Apps/Favorite.app", name: "Favorite", bundleIdentifier: nil, modified: nil, lookups: ["vis cod": 3])
        ])
        XCTAssertEqual(index.search("vis cod").map(\.name), ["Favorite", "Shortcut", "Visual Studio Code"])
        XCTAssertEqual(index.search("CODE   vIs").map(\.name), ["Visual Studio Code"])
        XCTAssertEqual(index.search("driv goo").map(\.name), ["Transfers"])
        XCTAssertTrue(index.search("studio drive").isEmpty)
        XCTAssertTrue(index.search("vi vis").isEmpty, "two prefixes cannot reuse one word")
        let external = DockApp(url: URL(fileURLWithPath: "/Volumes/Travel/Pixel Café Studio.app"))
        XCTAssertEqual(index.search("cafe pix", includingPins: [external], availableOnly: false), [external])
        XCTAssertTrue(index.search("cafe pix", includingPins: [external], availableOnly: true).isEmpty)
    }

    func testIncompleteQuotedIndexFieldsDoNotSwallowFollowingRecords() {
        // A lone opening quote takes the zero-character recovery path. A trailing
        // escape and malformed lookup key must also leave the next app intact.
        let parsed = AppIndexYAML.decode(#"""
        apps:
          - name: "
            path: /Apps/Incomplete.app
            aliases: ["]
            lookups:
              "unfinished: 7
          - name: "Trailing\
            path: /Apps/Trailing.app
          - name: "Valid"
            path: /Apps/Valid.app
            aliases: ["line\nbreak", "quoted\"name", "back\\slash"]
        """#)
        XCTAssertEqual(parsed.map(\.path), ["/Apps/Incomplete.app", "/Apps/Trailing.app", "/Apps/Valid.app"])
        XCTAssertEqual(parsed.map(\.name), ["", "", "Valid"])
        XCTAssertEqual(parsed.first?.aliases, ["\""])
        XCTAssertTrue(parsed.first?.lookups.isEmpty == true)
        XCTAssertEqual(parsed.last?.aliases, ["line\nbreak", "quoted\"name", "back\\slash"])
    }

    func testIndexStoreRecoversValidAppsAfterTruncatedQuotedFields() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppIndexRecovery-" + UUID().uuidString)
        folders.append(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("AppIndex.yml")
        let damaged = #"""
        apps:
          - name: "Unfinished\
            path: /Apps/BadName.app
          - name: "Missing path"
            path: "
          - name: "Valid"
            path: "/Apps/Valid.app"
            aliases: ["line\nbreak", "back\\slash"]
        """#
        try Data(damaged.utf8).write(to: url)
        let store = AppIndexStore(url: url, seedURL: nil)
        let expected = [AppSearchIndex.Record(path: "/Apps/Valid.app", name: "Valid", bundleIdentifier: nil, modified: nil, aliases: ["line\nbreak", "back\\slash"])]
        XCTAssertEqual(store.load(), expected, "incomplete records must not hide later launchable apps")
        store.save(store.load())
        XCTAssertEqual(AppIndexYAML.decode(try String(contentsOf: url, encoding: .utf8)), expected)
        XCTAssertEqual(AppIndexStore(url: url, seedURL: nil).load(), expected, "saving recovery must preserve escaped aliases across restart")
    }

    // MARK: Stack popover

    private var visible: CGRect { CGRect(x: 0, y: 0, width: 1440, height: 875) }
    private var content: CGSize { CGSize(width: 500, height: 300) }
    private var bottomTile: CGRect { CGRect(x: 700, y: 10, width: 64, height: 64) }

    func testPlacementRisesFromBottomDockAndDropsFromTopDock() {
        let bottom = StackPopoverLayout.place(content: content, anchor: bottomTile, visible: visible, edge: "Bottom")
        XCTAssertTrue(bottom.opensUpward)
        XCTAssertEqual(bottom.frame, CGRect(x: 482, y: 76, width: 500, height: 300 + StackPopoverLayout.arrowHeight))
        XCTAssertEqual(bottom.arrowX, 250, "the arrow points at the tile's centre")

        let topTile = CGRect(x: 700, y: 800, width: 64, height: 64)
        let top = StackPopoverLayout.place(content: content, anchor: topTile, visible: visible, edge: "Top")
        XCTAssertFalse(top.opensUpward)
        XCTAssertEqual(top.frame.maxY, topTile.minY - StackPopoverLayout.gap, "a top Dock's stack hangs below the tile")
        XCTAssertEqual(top.frame.height, 300 + StackPopoverLayout.arrowHeight)
    }

    func testFloatingDockOpensTowardTheRoomierSide() {
        let middle = StackPopoverLayout.place(content: content, anchor: CGRect(x: 700, y: 400, width: 64, height: 64), visible: visible, edge: "Floating")
        XCTAssertTrue(middle.opensUpward, "floating docks prefer opening upward when it fits")
        let high = StackPopoverLayout.place(content: content, anchor: CGRect(x: 700, y: 700, width: 64, height: 64), visible: visible, edge: "Floating")
        XCTAssertFalse(high.opensUpward, "near the top there is more room below")
        XCTAssertEqual(high.frame.maxY, 698)
        let unknown = StackPopoverLayout.place(content: content, anchor: bottomTile, visible: visible, edge: "Left")
        XCTAssertTrue(unknown.opensUpward, "unrecognised edges behave like the bottom Dock")
    }

    func testPlacementClampsToTheScreenAndKeepsTheArrowOnTheTile() {
        let left = StackPopoverLayout.place(content: content, anchor: CGRect(x: 5, y: 10, width: 64, height: 64), visible: visible, edge: "Bottom")
        XCTAssertEqual(left.frame.minX, StackPopoverLayout.margin)
        XCTAssertEqual(left.arrowX, 30, "the arrow stays on the tile, out of the rounded corner")
        let corner = StackPopoverLayout.place(content: content, anchor: CGRect(x: -40, y: 10, width: 64, height: 64), visible: visible, edge: "Bottom")
        XCTAssertEqual(corner.arrowX, StackPopoverLayout.cornerRadius + StackPopoverLayout.arrowWidth / 2, "the arrow never slides into the rounded corner")
        let right = StackPopoverLayout.place(content: content, anchor: CGRect(x: 1400, y: 10, width: 64, height: 64), visible: visible, edge: "Bottom")
        XCTAssertEqual(right.frame.maxX, visible.maxX - StackPopoverLayout.margin)
        XCTAssertEqual(right.arrowX, 500 - StackPopoverLayout.cornerRadius - StackPopoverLayout.arrowWidth / 2)
        let tall = StackPopoverLayout.place(content: CGSize(width: 3000, height: 2000), anchor: bottomTile, visible: visible, edge: "Bottom")
        XCTAssertEqual(tall.frame.maxY, visible.maxY - StackPopoverLayout.margin, "a tall grid shrinks to the screen and scrolls")
        XCTAssertEqual(tall.frame.width, visible.width - StackPopoverLayout.margin * 2)
        let second = CGRect(x: 1440, y: -200, width: 1920, height: 1055)
        let other = StackPopoverLayout.place(content: content, anchor: CGRect(x: 1450, y: -190, width: 64, height: 64), visible: second, edge: "Bottom")
        XCTAssertEqual(other.frame.minX, second.minX + StackPopoverLayout.margin, "clamping uses the tile's own display")
        XCTAssertTrue(second.contains(other.frame))
    }

    func testStylesResolveLikeTheDock() {
        XCTAssertEqual(StackViewStyle.automatic.resolved(itemCount: 5, opensUpward: true), .fan)
        XCTAssertEqual(StackViewStyle.automatic.resolved(itemCount: 200, opensUpward: true), .grid)
        XCTAssertEqual(StackViewStyle.automatic.resolved(itemCount: 5, opensUpward: false), .grid)
        XCTAssertEqual(StackViewStyle.fan.resolved(itemCount: 5, opensUpward: false), .list, "Fan only rises from the Dock")
        XCTAssertEqual(StackViewStyle.list.resolved(itemCount: 5, opensUpward: true), .list)
        XCTAssertEqual(StackViewStyle.allCases.map(\.title), ["Fan", "Grid", "List", "Automatic"])
        XCTAssertEqual(StackPopoverLayout.gridColumns(count: 1), 3)
        XCTAssertEqual(StackPopoverLayout.gridColumns(count: 20), 5)
        XCTAssertEqual(StackPopoverLayout.gridColumns(count: 400), 7)
        let grid = StackPopoverLayout.contentSize(style: .grid, count: 400)
        XCTAssertEqual(grid.height, 5 * StackPopoverLayout.gridCell.height + 32 + StackPopoverLayout.footer, "large grids cap their height and scroll")
        XCTAssertEqual(StackPopoverLayout.contentSize(style: .automatic, count: 400), grid)
        XCTAssertEqual(StackPopoverLayout.contentSize(style: .list, count: 3).width, StackPopoverLayout.listWidth)
        XCTAssertGreaterThan(StackPopoverLayout.contentSize(style: .fan, count: 30).height, StackPopoverLayout.contentSize(style: .fan, count: 3).height)
        let shape = StackCalloutShape(arrowOnBottom: true, arrowX: 100).path(in: CGRect(x: 0, y: 0, width: 200, height: 120))
        XCTAssertTrue(shape.contains(CGPoint(x: 100, y: 116)), "the arrow reaches toward the tile")
        XCTAssertFalse(shape.contains(CGPoint(x: 20, y: 116)))
        XCTAssertTrue(StackCalloutShape(arrowOnBottom: false, arrowX: 100).path(in: CGRect(x: 0, y: 0, width: 200, height: 120)).contains(CGPoint(x: 100, y: 4)))
    }

    func testFirstOpenStackShowsDiscoveredAppsWithoutReopeningAndKeepsKeyboardSelection() async throws {
        let model = model(apps: StackPopoverLayout.fanLimit + 2, scan: false)
        let kit = model.toolkit
        let stack = AppsStackPopover.shared
        var presentations = 0
        stack.present = { _ in presentations += 1 }

        XCTAssertTrue(kit.appIndex.records.isEmpty)
        stack.show(model: model, anchor: bottomTile, visible: visible)
        let panel = try XCTUnwrap(stack.panel)
        let host = try XCTUnwrap(panel.contentView)
        await waitForScan(in: kit)
        XCTAssertTrue(stack.panel === panel)
        XCTAssertTrue(panel.contentView === host)
        XCTAssertEqual(presentations, 1)
        XCTAssertEqual(stack.style, .grid)
        XCTAssertNotNil(stack.navigator.names.firstIndex(of: "Sample 00"))
        XCTAssertTrue(stack.navigator.handleKey(typed("s", code: 1, at: 10)))
        let originalIndex = try XCTUnwrap(stack.navigator.selection)
        let selected = stack.apps[originalIndex]
        XCTAssertEqual(selected.name, "Sample 00")
        kit.recordLaunch(selected, query: "sample")
        XCTAssertEqual(stack.navigator.selection, originalIndex, "Search history alone does not move a stack selection")

        let root = URL(fileURLWithPath: try XCTUnwrap(kit.applicationRoots.first))
        let newApp = root.appendingPathComponent("Aardvark.app")
        try FileManager.default.createDirectory(at: newApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        sendClickToAnotherWindow()
        XCTAssertTrue(stack.panel === panel, "An unpresented fixture should not observe other windows' clicks")
        kit.scanApplications(force: true)
        await waitForScan(in: kit)
        XCTAssertNotNil(kit.appIndex.record(atPath: newApp.path), "The second scan must discover the new bundle")
        XCTAssertEqual(stack.apps.first, DockApp(url: newApp))
        let movedIndex = try XCTUnwrap(stack.navigator.selection)
        XCTAssertGreaterThan(movedIndex, originalIndex)
        XCTAssertEqual(stack.apps[movedIndex], selected)
        XCTAssertTrue(stack.navigator.handleKey(typed("a", code: 0, at: 10.1)))
        XCTAssertEqual(stack.navigator.selection, movedIndex, "An in-flight refresh should preserve the typed prefix")
        XCTAssertTrue(panel.contentView === host)
        XCTAssertEqual(presentations, 1)
        try XCTUnwrap(panel as? AppsStackPopover.Panel).keyDown(with: key(36))
        XCTAssertEqual(launched, [selected.url])
        XCTAssertNil(stack.panel)

        let lastContents = stack.apps
        kit.applications = []
        XCTAssertEqual(stack.apps, lastContents, "Closing the stack detaches it from later catalog changes")
    }

    func testRemovedStackSelectionCannotLaunchTheNextAppAtItsOldIndex() throws {
        let model = model(apps: 3)
        let root = URL(fileURLWithPath: try XCTUnwrap(model.toolkit.applicationRoots.first))
        let original = DockApp(url: root.appendingPathComponent("Sample 01.app"))
        let duplicate = DockApp(url: root.appendingPathComponent("Vendor/Sample 01.app"))
        try FileManager.default.createDirectory(at: duplicate.url, withIntermediateDirectories: true)
        model.toolkit.applications.append(duplicate)
        let stack = AppsStackPopover.shared
        stack.show(model: model, anchor: bottomTile, visible: visible)
        let panel = try XCTUnwrap(stack.panel as? AppsStackPopover.Panel)
        XCTAssertEqual(stack.navigator.names.filter { $0 == "Sample 01" }.count, 2)
        let index = try XCTUnwrap(stack.apps.firstIndex(of: original))
        stack.navigator.selection = index
        model.toolkit.applications.removeAll { $0 == original }
        XCTAssertFalse(stack.apps.contains(original))
        XCTAssertTrue(stack.apps.contains(duplicate))
        XCTAssertNil(stack.navigator.selection)
        panel.keyDown(with: key(36))
        XCTAssertTrue(launched.isEmpty)
        XCTAssertTrue(stack.panel === panel)
        stack.navigator.move(1)
        let chosen = try XCTUnwrap(stack.apps.first)
        panel.keyDown(with: key(36))
        XCTAssertEqual(launched, [chosen.url])
    }

    func testFanKeepsNamesAndIconsInsideThePanelAtEitherScreenEdge() throws {
        let model = model(apps: 20)
        let root = URL(fileURLWithPath: try XCTUnwrap(model.toolkit.applicationRoots.first))
        let longName = "Sample 03 Audio Workstation and Session Organizer"
        let longApp = DockApp(url: root.appendingPathComponent(longName + ".app"))
        try FileManager.default.createDirectory(at: longApp.url, withIntermediateDirectories: true)
        model.toolkit.applications.append(longApp)
        model.applicationsStackStyle = .fan
        let stack = AppsStackPopover.shared
        let display = CGRect(x: 0, y: 0, width: 1440, height: 1000)
        for tileX in [6.0, display.midX - 32, display.maxX - 70] {
            stack.show(model: model, anchor: CGRect(x: tileX, y: 24, width: 64, height: 64), visible: display)
            let panel = try XCTUnwrap(stack.panel)
            let host = try XCTUnwrap(panel.contentView)
            panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            let harness = DockHarness(view: host, size: panel.frame.size, window: panel)
            defer { stack.close(); harness.close() }

            XCTAssertEqual(stack.navigator.names.count, StackPopoverLayout.fanLimit)
            XCTAssertTrue(stack.navigator.names.contains(longName))
            for name in stack.navigator.names + ["Open in Finder"] {
                let frame = try XCTUnwrap(harness.frame(name))
                XCTAssertGreaterThanOrEqual(frame.minX, -1, "\(name) near \(tileX)")
                XCTAssertLessThanOrEqual(frame.maxX, panel.frame.width + 1, "\(name) near \(tileX)")
                XCTAssertGreaterThanOrEqual(frame.minY, -1, "\(name) near \(tileX)")
                XCTAssertLessThanOrEqual(frame.maxY, panel.frame.height + 1, "\(name) near \(tileX)")
                XCTAssertGreaterThan(frame.width, 66, "The row includes its icon and label")
            }
            let firstApp = try XCTUnwrap(stack.apps.first)
            harness.press(firstApp.name)
            XCTAssertEqual(launched.last, firstApp.url)
        }
    }

    func testGridUsesOnlyFullColumnsAtNarrowWidthsAndNavigatesToTheRowBelow() async throws {
        let count = 55
        let model = model(apps: count, scan: false)
        let kit = model.toolkit
        kit.scanApplications(force: true)
        await waitForScan(in: kit)
        let names = kit.appIndex.records.map(\.name).filter { $0.hasPrefix("Sample ") }
        XCTAssertEqual(names, (0..<count).map { String(format: "Sample %02d", $0) })
        model.applicationsStackStyle = .grid
        let stack = AppsStackPopover.shared
        for (width, expectedColumns) in [(640.0, 6), (735.0, 7)] {
            let display = CGRect(x: 0, y: 0, width: width, height: 500)
            stack.show(model: model, anchor: CGRect(x: 250, y: 12, width: 64, height: 64), visible: display)
            let panel = try XCTUnwrap(stack.panel as? AppsStackPopover.Panel)
            let host = try XCTUnwrap(panel.contentView)
            panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            let harness = DockHarness(view: host, size: panel.frame.size, window: panel)
            defer { stack.close(); harness.close() }

            XCTAssertEqual(stack.navigator.columns, expectedColumns)
            let names = stack.navigator.names
            let first = try XCTUnwrap(harness.frame(names[0]))
            let last = try XCTUnwrap(harness.frame(names[expectedColumns - 1]))
            let below = try XCTUnwrap(harness.frame(names[expectedColumns]))
            XCTAssertGreaterThanOrEqual(first.minX, 0)
            XCTAssertLessThanOrEqual(last.maxX, panel.frame.width)
            XCTAssertEqual(below.midX, first.midX, accuracy: 1)
            XCTAssertLessThan(below.midY, first.midY)
            panel.keyDown(with: key(125))
            panel.keyDown(with: key(125))
            XCTAssertEqual(stack.navigator.selection, expectedColumns)
            let target = stack.apps[expectedColumns]
            panel.keyDown(with: key(36))
            XCTAssertEqual(launched.last, target.url)
        }
    }

    func testShortDisplayFanKeepsTheFinderButtonAndKeyboardTargetsInsideThePanel() throws {
        let model = model(apps: 20)
        model.applicationsStackStyle = .fan
        let stack = AppsStackPopover.shared
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        stack.show(model: model, anchor: CGRect(x: 360, y: 24, width: 64, height: 64), visible: screen)
        let panel = try XCTUnwrap(stack.panel as? AppsStackPopover.Panel)
        let host = try XCTUnwrap(panel.contentView)
        XCTAssertTrue(screen.contains(panel.frame))
        XCTAssertEqual(stack.style, .fan)
        let shown = stack.navigator.names.count
        XCTAssertGreaterThan(shown, 0)
        XCTAssertLessThan(shown, StackPopoverLayout.fanLimit)
        panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        let harness = DockHarness(view: host, size: panel.frame.size, window: panel)
        defer { harness.close() }
        for name in [try XCTUnwrap(stack.navigator.names.last), "Open in Finder"] {
            let item = try XCTUnwrap(harness.frame(name), name)
            XCTAssertGreaterThan(item.midY, 0, name)
            XCTAssertLessThan(item.midY, panel.frame.height, name)
        }
        XCTAssertFalse(harness.has(stack.apps[shown].name))
        for _ in 0..<20 { panel.keyDown(with: key(126)) }
        XCTAssertEqual(stack.navigator.selection, shown - 1)
        let accessibleApp = stack.apps[shown - 1]
        panel.keyDown(with: key(36))
        XCTAssertEqual(launched, [accessibleApp.url])
    }

    func testStackPopoverAnchorsToTheDockEdgeAndPicksItsStyle() {
        let model = model(apps: 3)
        let stack = AppsStackPopover.shared
        stack.show(model: model, anchor: bottomTile, visible: visible)
        XCTAssertEqual(stack.style, .fan, "Automatic fans a small stack above a bottom Dock")
        XCTAssertEqual(stack.panel?.frame, stack.placement?.frame)
        XCTAssertTrue(stack.placement?.opensUpward ?? false)
        XCTAssertTrue(stack.panel?.canBecomeKey ?? false, "the stack takes keyboard input")
        XCTAssertEqual(stack.apps.map(\.name), stack.apps.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending })

        model.toolkit.edge = "Top"
        model.applicationsStackStyle = .fan
        stack.show(model: model, anchor: CGRect(x: 700, y: 800, width: 64, height: 64), visible: visible)
        XCTAssertFalse(stack.placement?.opensUpward ?? true)
        XCTAssertEqual(stack.style, .list, "a top Dock cannot fan, so it lists")
        XCTAssertLessThanOrEqual(stack.panel?.frame.maxY ?? .infinity, 798)

        model.replacingDock = true // replacing the system Dock always lays out at the bottom
        model.applicationsStackStyle = .grid
        stack.show(model: model, anchor: bottomTile, visible: visible)
        XCTAssertTrue(stack.placement?.opensUpward ?? false)
        XCTAssertEqual(stack.style, .grid)
        XCTAssertEqual(stack.navigator.columns, 3)
        model.replacingDock = false
        model.toolkit.edge = "Bottom"
        stack.close()
        XCTAssertNil(stack.panel)
    }

    func testStackClosesOnEscapeClickOutsideAndResign() {
        let model = model(apps: 2)
        let stack = AppsStackPopover.shared
        stack.present = { panel in
            panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            panel.orderFrontRegardless()
        }
        stack.close() // no-op when closed
        stack.dismiss()
        stack.show(model: model, anchor: bottomTile, visible: visible)
        let first = stack.panel
        first?.cancelOperation(nil)
        XCTAssertNil(stack.panel, "Esc closes the stack")

        stack.show(model: model, anchor: bottomTile, visible: visible)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: stack.panel)
        XCTAssertNil(stack.panel, "losing focus closes the stack")
        stack.toggle(model: model, anchor: bottomTile)
        XCTAssertNil(stack.panel, "the tile click that dismissed the stack does not reopen it")
        stack.dismissalGrace = 0
        stack.toggle(model: model, anchor: bottomTile)
        XCTAssertNotNil(stack.panel)

        // A click in another of DockGrove's windows dismisses it through the local monitor.
        sendClickToAnotherWindow()
        XCTAssertNil(stack.panel, "clicking outside closes the stack")
        let deadline = Date().addingTimeInterval(5)
        while first?.contentView != nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertNil(first?.contentView)
    }

    private func sendClickToAnotherWindow() {
        let other = DockHarness(Color.clear, size: CGSize(width: 50, height: 50))
        defer { other.close() }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { // through NSApp so local monitors see it
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: other.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    private func typed(_ text: String, code: UInt16, at timestamp: TimeInterval = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: timestamp, windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    func testKeyboardSelectionReachesAccessibilityInEachStackStyle() throws {
        let model = model(apps: 3)
        let stack = AppsStackPopover.shared
        for style in [StackViewStyle.fan, .grid, .list] {
            model.applicationsStackStyle = style
            stack.show(model: model, anchor: bottomTile, visible: visible)
            let panel = try XCTUnwrap(stack.panel as? AppsStackPopover.Panel)
            let host = try XCTUnwrap(panel.contentView)
            panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            let harness = DockHarness(view: host, size: panel.frame.size, window: panel)
            defer { stack.close(); harness.close() }
            func selected(_ index: Int) throws -> Bool {
                let node = try XCTUnwrap(harness.node(stack.navigator.names[index]))
                let value = node.responds(to: NSSelectorFromString("isAccessibilitySelected"))
                    ? node.value(forKey: "accessibilitySelected") as? NSNumber : nil
                return try XCTUnwrap(value).boolValue
            }

            XCTAssertFalse(try selected(0))
            panel.keyDown(with: key(124))
            harness.spin()
            XCTAssertTrue(try selected(0), style.title)
            XCTAssertFalse(try selected(1))
            panel.keyDown(with: key(124))
            harness.spin()
            XCTAssertFalse(try selected(0))
            XCTAssertTrue(try selected(1), style.title)
            let target = stack.apps[1]
            panel.keyDown(with: key(36))
            XCTAssertEqual(launched.last, target.url)
        }
    }

    func testStackSelectsTypedNameAndStartsFreshAfterNavigationOrPause() {
        let nav = StackNavigator()
        nav.reset(names: ["Dictionary", "Discord", "Image Capture", "Safari", "Éditeur"], columns: 1)
        for (offset, letter) in ["d", "i", "s"].enumerated() {
            XCTAssertTrue(nav.handleKey(typed(letter, code: 0, at: 1 + Double(offset) * 0.12)))
        }
        XCTAssertEqual(nav.selection, 1)
        XCTAssertFalse(nav.handleKey(key(125, flags: .control)))
        XCTAssertEqual(nav.selection, 1)
        XCTAssertTrue(nav.handleKey(typed("s", code: 1, at: 3)))
        XCTAssertEqual(nav.selection, 3)
        nav.move(-1)
        XCTAssertTrue(nav.handleKey(typed("e", code: 14, at: 3.1)))
        XCTAssertEqual(nav.selection, 4)
        nav.reset(names: ["Espresso"], columns: 1)
        XCTAssertTrue(nav.handleKey(typed("Ｅ", code: 14, at: 3.2)))
        XCTAssertEqual(nav.selection, 0)
    }

    func testFanKeyboardSelectionStaysOnVisibleApplications() {
        let model = model(apps: StackPopoverLayout.fanLimit + 3)
        model.applicationsStackStyle = .fan
        let stack = AppsStackPopover.shared
        stack.show(model: model, anchor: bottomTile, visible: visible)
        XCTAssertEqual(stack.style, .fan)
        XCTAssertGreaterThan(stack.apps.count, StackPopoverLayout.fanLimit)
        XCTAssertEqual(stack.navigator.names.count, StackPopoverLayout.fanLimit)
        for _ in stack.apps { stack.panel?.keyDown(with: key(126)) }
        XCTAssertEqual(stack.navigator.selection, StackPopoverLayout.fanLimit - 1)
        stack.panel?.keyDown(with: key(36))
        XCTAssertEqual(launched.last, stack.apps[StackPopoverLayout.fanLimit - 1].url)
    }

    func testKeyboardNavigatesAndLaunches() {
        let model = model(apps: 4)
        model.applicationsStackStyle = .grid
        let stack = AppsStackPopover.shared
        stack.show(model: model, anchor: bottomTile, visible: visible)
        let nav = stack.navigator, count = stack.apps.count // 4 samples + Finder
        XCTAssertEqual(count, 5)
        XCTAssertNil(nav.selection)
        stack.panel?.keyDown(with: key(124))
        XCTAssertEqual(nav.selection, 0, "the first arrow selects the first item")
        stack.panel?.keyDown(with: key(125))
        XCTAssertEqual(nav.selection, 3, "Down moves a row in the grid")
        stack.panel?.keyDown(with: key(125))
        XCTAssertEqual(nav.selection, count - 1, "movement clamps to the last item")
        stack.panel?.keyDown(with: key(126))
        stack.panel?.keyDown(with: key(123))
        XCTAssertEqual(nav.selection, 0)
        XCTAssertTrue(nav.handleKey(typed("s", code: 1)), "typing jumps to a matching name")
        XCTAssertTrue(nav.names[nav.selection!].lowercased().hasPrefix("s"))
        XCTAssertFalse(nav.handleKey(typed("§", code: 10)))
        XCTAssertFalse(nav.handleKey(typed("q", code: 12)), "no app starts with q")
        for (offset, character) in "Sample 02".enumerated() {
            stack.panel?.keyDown(with: typed(String(character), code: 0, at: 2 + Double(offset) * 0.1))
        }
        XCTAssertEqual(nav.selection, nav.names.firstIndex(of: "Sample 02"))
        stack.panel?.keyDown(with: key(36))
        XCTAssertEqual(launched.last?.lastPathComponent, "Sample 02.app", "Return launches the selection")
        XCTAssertNil(stack.panel, "launching closes the stack")

        let fan = StackNavigator()
        fan.reset(names: ["A", "B", "C"], columns: -1)
        fan.move(-1); XCTAssertEqual(fan.selection, 2, "the first backwards move starts from the end")
        _ = fan.handleKey(key(126)); XCTAssertEqual(fan.selection, 2, "Up climbs the fan, clamped")
        _ = fan.handleKey(key(125)); XCTAssertEqual(fan.selection, 1)
        XCTAssertTrue(fan.handleKey(key(36)), "Return is consumed")
        StackNavigator().move(1) // empty stacks ignore movement
    }

    func testStackViewsLaunchAndOpenInFinder() {
        let model = model(apps: 3)
        let items = AppsStackPopover.contents(of: model.toolkit.appIndex)
        let byKind = AppsStackPopover.contents(of: model.toolkit.appIndex, sort: .kind)
        XCTAssertEqual(Set(byKind.map(\.app.url)), Set(items.map(\.app.url)), "Sort by reorders the stack without dropping apps")
        XCTAssertEqual(byKind.map(\.app.url), StackSortOrder.kind.sorted(items.map(\.app.url)), "the stack follows the Sort by choice")
        for style in [StackViewStyle.grid, .list, .fan] {
            let size = StackPopoverLayout.contentSize(style: style, count: items.count)
            let placement = StackPopoverLayout.place(content: size, anchor: bottomTile, visible: visible, edge: "Bottom")
            var opened: [DockApp] = [], finder = 0
            let navigator = StackNavigator()
            navigator.selection = 1
            let view = AppsStackView(model: model, kit: model.toolkit, navigator: navigator, style: style, placement: placement, items: items,
                                     launch: { opened.append($0) }, openInFinder: { finder += 1 })
            let harness = DockHarness(view, size: placement.frame.size)
            defer { harness.close() }
            harness.spin(0.2)
            XCTAssertTrue(harness.has("Open in Finder"), "\(style): \(harness.labels())")
            harness.press("Sample 01")
            XCTAssertEqual(opened.last?.url.lastPathComponent, "Sample 01.app", "\(style)")
            harness.press("Open in Finder")
            XCTAssertEqual(finder, 1, "\(style)")
            navigator.selection = 2
            harness.spin(0.1)
            guard let icon = harness.center("Sample 00") else { XCTFail("\(style): Sample 00 missing: \(harness.labels())"); continue }
            harness.hover(icon, entering: true)
            harness.hover(icon, entering: false)
            XCTAssertEqual(harness.menuTitles(at: icon), ["Open", "Show in Finder"], "\(style)")
            harness.choose("Show in Finder", inMenuAt: icon)
            if case .reveal(let urls)? = effects.last { XCTAssertEqual(urls.first?.lastPathComponent, "Sample 00.app") } else { XCTFail("reveal should go through effects") }
            harness.choose("Open", inMenuAt: icon)
            XCTAssertEqual(opened.last?.url.lastPathComponent, "Sample 00.app", "\(style)")
        }
        // An empty catalog shows a placeholder and still offers Open in Finder.
        let empty = StackPopoverLayout.place(content: StackPopoverLayout.contentSize(style: .grid, count: 0), anchor: bottomTile, visible: visible, edge: "Bottom")
        let harness = DockHarness(AppsStackView(model: model, kit: model.toolkit, navigator: StackNavigator(), style: .grid, placement: empty, items: [], launch: { _ in }, openInFinder: {}), size: empty.frame.size)
        defer { harness.close() }
        harness.spin(0.2)
        XCTAssertTrue(harness.has("Open in Finder"))
        XCTAssertEqual(harness.labels(), ["Applications stack", "Open in Finder"], "no app buttons in an empty stack")
    }

    func testOpenInFinderAndLaunchFromTheController() throws {
        let model = model(apps: 1)
        let stack = AppsStackPopover.shared
        func hostedPanel() throws -> DockHarness {
            let panel = try XCTUnwrap(stack.panel)
            let host = try XCTUnwrap(panel.contentView)
            panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            return DockHarness(view: host, size: panel.frame.size, window: panel)
        }
        stack.show(model: model, anchor: bottomTile, visible: visible)
        let folder = try hostedPanel()
        folder.press("Open in Finder")
        folder.close()
        XCTAssertNil(stack.panel)
        if case .open(let url)? = effects.last { XCTAssertEqual(url.path, "/Applications") } else { XCTFail("Open in Finder goes through effects") }
        stack.show(model: model, anchor: bottomTile, visible: visible)
        stack.navigator.activate(99) // out of range: ignored
        XCTAssertNotNil(stack.panel)
        let picker = try hostedPanel()
        picker.press("Sample 00")
        picker.close()
        XCTAssertNil(stack.panel)
        XCTAssertEqual(launched.map(\.lastPathComponent), ["Sample 00.app"])
    }
}
