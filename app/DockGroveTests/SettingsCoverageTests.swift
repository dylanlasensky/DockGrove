import XCTest
import SwiftUI
import AppKit
import UniformTypeIdentifiers
@testable import DockGrove

@MainActor final class SettingsCoverageTests: XCTestCase {
    private lazy var store = SettingsFakePurchaseStore()
    private var log: [String] = []

    private func settings(_ model: DockModel, _ section: StudioSection, access: StudioAccess = .fixed(tier: .full), width: CGFloat = 1080, height: CGFloat = 3000) -> SettingsHarness {
        model.closeSettingsAction = { [unowned self] in self.log.append("close") }
        model.manageDocksAction = { [unowned self] in self.log.append("manage") }
        model.changeDockAction = { [unowned self] in self.log.append("dock:\($0)") }
        model.restoreAppleDockAction = { [unowned self] in self.log.append("restore") }
        model.visibilityAction = { [unowned self] in self.log.append("visibility") }
        model.settingsAction = { [unowned self] in self.log.append("settings") }
        let view = SettingsView(model: model, section: section, purchases: store, terminate: { [unowned self] _ in self.log.append("quit") })
            .environment(\.studioAccess, access)
        return SettingsHarness(view, width: width, height: height)
    }
    private func tempApp(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsCoverage." + UUID().uuidString)
        let app = folder.appendingPathComponent(name + ".app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return app
    }

    func testSettingsFitSmallDisplaysAndKeepLibrarySearchReachable() throws {
        let model = makeSettingsModel(self)
        for screen in [NSRect(x: -1024, y: 24, width: 1024, height: 640),
                       NSRect(x: 40, y: 0, width: 800, height: 600),
                       NSRect(x: 0, y: 0, width: 1440, height: 900)] {
            let window = StudioWindow.make(for: model, showQuickStart: true, visibleFrame: screen)
            window.layoutIfNeeded()
            let available = screen.insetBy(dx: 16, dy: 16)
            XCTAssertTrue(available.contains(window.frame), "Settings extends beyond \(screen)")
            XCTAssertEqual(window.frame.midX, available.midX, accuracy: 1)
            XCTAssertEqual(window.frame.midY, available.midY, accuracy: 1)
            if screen.width >= 1440 { XCTAssertEqual(window.contentView?.frame.size, NSSize(width: 1080, height: 780)) }
            window.close()
        }
        model.isAdditionalDock = true
        let secondary = StudioWindow.make(for: model, visibleFrame: nil)
        XCTAssertEqual(secondary.title, model.dockName)
        secondary.close()
        let harness = settings(model, .library, width: 735, height: 475)
        defer { harness.close() }
        let tabs = try XCTUnwrap(harness.segments().first { $0.label(forSegment: 0) == "Widgets" })
        harness.select(1, in: tabs)
        let search = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Find an app" })
        XCTAssertGreaterThanOrEqual(search.bounds.width, 100, "Keep enough space to read an app search")
        XCTAssertTrue(harness.host.bounds.contains(search.convert(search.bounds, to: harness.host)))
        harness.type("Safari", into: search)
        XCTAssertEqual(search.stringValue, "Safari")
        XCTAssertNotNil(harness.element("Browse for an app"))
        harness.press("Quick start guide")
        XCTAssertNotNil(harness.element("Browse widgets"))
    }

    func testLibraryAndAppearanceControlsFitAtCompactAndRegularWidths() throws {
        let app = try tempApp("Spruce")
        for size in [NSSize(width: 735, height: 475), NSSize(width: 1024, height: 640)] {
            let model = makeSettingsModel(self)
            model.toolkit.appIndexStore = AppIndexStore(url: nil)
            model.toolkit.applicationRoots = [app.deletingLastPathComponent().path]
            let harness = settings(model, .library, width: size.width, height: size.height)
            defer { harness.close() }
            func frame(_ name: String) throws -> CGRect {
                let element = try XCTUnwrap(harness.element(name), name)
                let screen = try XCTUnwrap(DockHarness.get(element, "accessibilityFrame") as? NSValue, name).rectValue
                return harness.window.convertFromScreen(screen)
            }
            func show(_ name: String, sidebar: Bool = false) throws -> CGRect {
                let scroll = try XCTUnwrap(harness.views(NSScrollView.self).first {
                    $0.bounds.height > 100 && ($0.convert($0.bounds, to: harness.host).midX < 200) == sidebar
                })
                let document = try XCTUnwrap(scroll.documentView)
                document.scrollToVisible(document.convert(try frame(name), from: nil))
                harness.settle()
                let bounds = try frame(name)
                XCTAssertFalse(bounds.isEmpty, name)
                XCTAssertTrue(harness.host.bounds.contains(harness.host.convert(bounds, from: nil)), name)
                XCTAssertTrue(scroll.contentView.bounds.contains(scroll.contentView.convert(bounds, from: nil)), name)
                return bounds
            }
            func click(_ name: String, sidebar: Bool = false) throws {
                let rect = try show(name, sidebar: sidebar)
                harness.click(CGPoint(x: rect.midX, y: rect.midY))
            }
            let widgetSearch = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Search widgets or tasks" })
            harness.type("pomodoro", into: widgetSearch)
            try click("Focus, add to Dock")
            XCTAssertTrue(model.toolkit.enabled.contains("focus"))
            let tabs = try XCTUnwrap(harness.segments().first { $0.label(forSegment: 0) == "Widgets" })
            harness.select(1, in: tabs)
            let search = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Find an app" })
            XCTAssertGreaterThanOrEqual(search.bounds.width, 125)
            let browse = try show("Browse for an app")
            let searchRect = search.convert(search.bounds, to: nil)
            if size.width == 735 { XCTAssertLessThan(browse.maxY, searchRect.minY) }
            else { XCTAssertEqual(browse.midY, searchRect.midY, accuracy: 2) }
            _ = try show("Refresh installed apps")
            harness.type("Spruce", into: search)
            let scanDeadline = Date().addingTimeInterval(5)
            while model.toolkit.scanningApps && Date() < scanDeadline { harness.settle() }
            XCTAssertFalse(model.toolkit.scanningApps)
            try click("Add Spruce to Dock")
            XCTAssertEqual(model.apps, [DockApp(url: app)])

            try click("Appearance", sidebar: true)
            let first = try show("Automatic")
            let last = try show("Pearl")
            if size.width == 735 { XCTAssertLessThan(last.maxY, first.minY) }
            else { XCTAssertEqual(last.midY, first.midY, accuracy: 1) }
            try click("Pearl")
            XCTAssertEqual(model.theme, "Pearl")
            try click("White accent")
            XCTAssertEqual(model.accent, "White")
            _ = try show("Custom color")
            try click("Quick start guide", sidebar: true)
            XCTAssertNotNil(harness.element("Browse widgets"))
        }
    }

    func testQuickStartCanBeSkippedAndReopenedAtMinimumSize() throws {
        let model = makeSettingsModel(self)
        let originalApps = model.apps.map(\.id), originalWidgets = model.toolkit.enabled
        let harness = settings(model, .library, height: 690)
        defer { harness.close() }
        harness.press("Quick start guide")
        harness.press("Skip guide")
        harness.press("Quick start guide")
        harness.press("Add Projects widgets")
        XCTAssertEqual(model.toolkit.enabled, ["files", "notes", "calculator"])
        harness.press("Undo")
        XCTAssertEqual(model.toolkit.enabled, originalWidgets)
        harness.press("Browse widgets")
        XCTAssertTrue(harness.textFields().contains { $0.placeholderString == "Search widgets or tasks" })
        model.openStudioSection(.layouts)
        harness.settle()
        XCTAssertTrue(harness.textFields().contains { $0.placeholderString == "Name this layout…" })
        harness.press("Quick start guide")
        let first = try tempApp("Alpha"), second = try tempApp("Beta"), external = try tempApp("Outside")
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = [first.deletingLastPathComponent().path, second.deletingLastPathComponent().path]
        harness.press("Choose apps…")
        let deadline = Date().addingTimeInterval(5)
        while model.toolkit.scanningApps && Date() < deadline { harness.settle() }
        XCTAssertEqual(try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Find an app" }).stringValue, "")
        XCTAssertEqual(model.apps.map(\.id), originalApps)
        harness.press("Add Alpha to Dock")
        harness.press("Add Beta to Dock")
        XCTAssertEqual(model.apps, [DockApp(url: first), DockApp(url: second)])
        XCTAssertFalse(log.contains("close"), "Choosing several apps keeps the gallery open")
        model.chooseApplicationFile = { _ in nil }
        harness.press("Browse for an app")
        XCTAssertEqual(model.apps.count, 2)
        model.chooseApplicationFile = { _ in external }
        harness.press("Browse for an app")
        XCTAssertEqual(model.apps.last, DockApp(url: external))
        harness.press("Browse for an app")
        XCTAssertEqual(model.apps.count, 3)
        XCTAssertEqual(model.systemError, "That application is already in the Dock.")
        harness.press("In my Dock")
        harness.type("Alpha", into: harness.textFields()[0])
        model.openStudioSection(.library)
        harness.settle()
        XCTAssertEqual(try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Search widgets or tasks" }).stringValue, "")
        XCTAssertNotNil(harness.element("library.category.All"))
        XCTAssertEqual(model.toolkit.enabled, originalWidgets)
        XCTAssertEqual(Companion.displayName("Black cat"), "Tuxedo cat")
        XCTAssertEqual(Companion.displayName("Golden dog"), "Golden retriever")
        XCTAssertEqual(Companion.displayName("Miso"), "Siamese cat")
        XCTAssertEqual(Companion.displayName("Fox"), "Fox")
    }

    func testFirstRunGuideOpensTheNamedLibraryAndAcceptsTyping() throws {
        let domain = "DockGrove.FreshGuide." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = DockModel(defaults: defaults, purchasesEnabled: false)
        widgetsIsolate(model)
        let app = try tempApp("Preview App")
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = [app.deletingLastPathComponent().path]
        let initial = model.studioEntries.map(\.id)
        let view = SettingsView(model: model, section: .library, purchases: store, terminate: { _ in }, showQuickStart: true)
            .environment(\.studioAccess, .fixed(tier: .full))
        let harness = SettingsHarness(view, width: 960, height: 690, keyWindow: true)
        defer { harness.close() }
        let tabs = try XCTUnwrap(harness.segments().first { $0.label(forSegment: 0) == "Widgets" })
        harness.select(1, in: tabs)
        let apps = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Find an app" })
        harness.type("Old search", into: apps)
        harness.press("In my Dock")
        harness.press("Browse widgets")
        func typeInDestination(_ placeholder: String, text: String) throws {
            harness.settle(0.15)
            let field = try XCTUnwrap(harness.textFields().first { $0.placeholderString == placeholder })
            XCTAssertEqual(field.stringValue, "")
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView,
                "Expected to type into \(placeholder), key=\(harness.window.isKeyWindow) responder=\(String(describing: harness.window.firstResponder))")
            XCTAssertTrue(harness.window.firstResponder === editor)
            editor.insertText(text, replacementRange: editor.selectedRange())
            harness.settle()
            XCTAssertEqual(field.stringValue, text)
        }
        try typeInDestination("Search widgets or tasks", text: "timer")
        XCTAssertNotNil(harness.element("library.category.All"))
        harness.press("Quick start guide")
        harness.press("Choose apps…")
        try typeInDestination("Find an app", text: "Preview")
        XCTAssertEqual(model.studioEntries.map(\.id), initial, "Browsing leaves the factory layout intact")
    }

    func testQuickStartReturnsFromBrowsingAndKeepsOnlyItsOwnUndo() async throws {
        let domain = "DockGrove.GuideReturn." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = DockModel(defaults: defaults, purchasesEnabled: false)
        widgetsIsolate(model)
        var closeCount = 0
        model.closeSettingsAction = { closeCount += 1 }
        let app = DockApp(url: try tempApp("Paper Kite"))
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = [app.url.deletingLastPathComponent().path]
        let initialWidgets = model.toolkit.enabled
        let studio = SettingsHarness(SettingsView(model: model, section: .library, purchases: store,
            terminate: { _ in }, showQuickStart: true).environment(\.studioAccess, .fixed(tier: .full)),
            width: 720, height: 440, keyWindow: true)
        defer { studio.close() }
        func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(condition(), "The expected control did not become ready", file: file, line: line)
        }
        func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try studio.key(code, text, in: studio.window, modifiers: modifiers)
            if code != 53 || !studio.window.performKeyEquivalent(with: event) { studio.window.sendEvent(event) }
            studio.settle()
        }
        func searchField(_ placeholder: String) -> NSTextField? {
            studio.textFields().first { $0.placeholderString == placeholder }
        }
        func focusedButton(_ title: String) -> Bool {
            guard let button = studio.element(title),
                  let focused = DockHarness.get(NSApp, "accessibilityFocusedUIElement") as? NSObject else { return false }
            return focused.isEqual(button)
        }
        NSApp.activate(ignoringOtherApps: true)
        studio.window.makeKeyAndOrderFront(nil)
        try await waitFor { studio.window.isKeyWindow }

        studio.press("Add Projects widgets")
        XCTAssertNotNil(studio.element("Undo"))
        studio.press("Browse widgets")
        try await waitFor { searchField("Search widgets or tasks")?.currentEditor() != nil }
        let editor = try XCTUnwrap(searchField("Search widgets or tasks")?.currentEditor() as? NSTextView)
        editor.insertText("timer", replacementRange: editor.selectedRange())
        XCTAssertNotNil(studio.element("Done"), "A user who has finished browsing can close Settings directly")
        _ = try await studio.beginSettingsSearch()
        try key(53, "\u{1b}")
        XCTAssertNotNil(studio.element("Back to guide"), "Backing out of a nested search returns to the catalog first")
        XCTAssertEqual(searchField("Search widgets or tasks")?.stringValue, "timer")
        try key(53, "\u{1b}")
        XCTAssertNotNil(studio.element("Undo"))
        XCTAssertEqual(closeCount, 0)
        // A keyboard user can revisit the same catalog without tabbing through the sidebar.
        try await waitFor { focusedButton("Browse widgets") }
        try key(49, " ", modifiers: .shift)
        XCTAssertNotNil(studio.element("Undo"), "Only an unmodified activation key opens the focused catalog")
        try key(49, " ")
        try await waitFor { searchField("Search widgets or tasks")?.currentEditor() != nil && studio.element("Back to guide") != nil }
        studio.press("Back to guide")
        studio.press("Undo")
        XCTAssertEqual(model.toolkit.enabled, initialWidgets)

        studio.press("Add Projects widgets")
        studio.press("Choose apps…")
        try await waitFor { studio.element("Add Paper Kite to Dock") != nil }
        studio.press("Add Paper Kite to Dock")
        studio.press("Back to guide")
        XCTAssertNil(studio.element("Undo"), "The guide cannot undo a later app change")
        XCTAssertTrue(model.apps.contains(app))
        try await waitFor { focusedButton("Choose apps…") }
        try key(36, "\r")
        try await waitFor { searchField("Find an app")?.currentEditor() != nil }
        studio.press("Done")
        XCTAssertEqual(closeCount, 1)
        model.openStudioSection(.layouts)
        studio.settle()
        XCTAssertNil(studio.element("Back to guide"))
        try key(53, "\u{1b}")
        XCTAssertEqual(closeCount, 2)
    }

    func testFindSettingOpensExactPaneAndCanSearchWidgetLibrary() throws {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library, width: 960, height: 690)
        defer { harness.close() }
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: harness.window.windowNumber, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        XCTAssertTrue(harness.window.performKeyEquivalent(with: key))
        harness.settle()
        func searchField() throws -> NSTextField {
            try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Search settings" })
        }
        harness.type("change my dock width", into: try searchField(), submit: true)
        let picker = try XCTUnwrap(harness.segments().first { $0.label(forSegment: 0) == "Theme & Color" })
        XCTAssertEqual(picker.label(forSegment: picker.selectedSegment), "Size & Position")
        harness.press("Find a setting")
        harness.type("pomodoro", into: try searchField())
        harness.press("Search widgets for “pomodoro”")
        let librarySearch = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Search widgets or tasks" })
        XCTAssertEqual(librarySearch.stringValue, "pomodoro")
        harness.press("Focus, add to Dock")
        XCTAssertEqual(model.toolkit.enabled, ["focus"])
        harness.press("Find a setting")
        harness.press("Back")
        XCTAssertEqual(librarySearch.stringValue, "pomodoro", "Backing out should preserve the user’s previous search")
        harness.press("Find a setting")
        harness.type("no-such-setting-unique", into: try searchField(), submit: true)
        harness.press("Clear settings search")
        XCTAssertEqual(try searchField().stringValue, "")
        harness.type("snap windows", into: try searchField())
        harness.press("Window snapping")
        harness.settle(0.2)
        XCTAssertTrue(harness.views(NSScrollView.self).contains { $0.contentView.bounds.minY > 0 })
        harness.press("Find a setting")
        harness.press("Back")
        XCTAssertFalse(log.contains("close"))
        harness.press("Find a setting")
        harness.type("rearrange", into: try searchField(), submit: true)
        harness.press("Focus, Dock preview tile")
        harness.press("Remove Focus from Dock")
        XCTAssertTrue(model.toolkit.enabled.isEmpty)
        harness.press("Undo layout")
        XCTAssertEqual(model.toolkit.enabled, ["focus"])
        harness.press("Find a setting")
        harness.type("add apps", into: try searchField(), submit: true)
        XCTAssertNotNil(harness.textFields().first { $0.placeholderString == "Find an app" })
        XCTAssertNotNil(harness.element("Browse for an app"))
        var openedDocks = 0
        model.manageDocksAction = { openedDocks += 1 }
        harness.press("Find a setting")
        harness.type("add a second dock", into: try searchField(), submit: true)
        XCTAssertEqual(openedDocks, 1)
        XCTAssertTrue(model.apps.isEmpty, "Opening the Dock manager does not pin or change anything")
    }

    func testReturnFindsTheManagerAndOffersThePreviouslyRemovedDock() async throws {
        let model = makeSettingsModel(self)
        let workspace = DockWorkspace(defaults: model.defaults, testing: true)
        workspace.add()
        let archived = try XCTUnwrap(workspace.docks.first)
        defer { UserDefaults().removePersistentDomain(forName: workspace.prefix + archived.id) }
        archived.model.dockName = "School"
        workspace.remove(archived.id)
        model.toolkit.applicationRoots = []
        model.toolkit.appIndexStore = AppIndexStore(url: nil, seedURL: nil)
        var manager: SettingsHarness?
        model.manageDocksAction = {
            manager = SettingsHarness(DockWorkspaceView(workspace: workspace, primary: model), width: 540, height: 420)
        }
        defer { model.manageDocksAction = nil; manager?.close() }

        let view = SettingsView(model: model, section: .library, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let studio = SettingsHarness(view, width: 735, height: 520, keyWindow: true)
        defer { studio.close() }
        try await studio.submitSettingsSearch("recover deleted Dock", expecting: "Manage docks")
        let recovery = try XCTUnwrap(manager)
        XCTAssertTrue(workspace.docks.isEmpty, "Searching leaves the restore decision to the user")
        recovery.press("Restore School")
        XCTAssertEqual(workspace.docks.map(\.id), [archived.id])
        XCTAssertEqual(workspace.docks.first?.model.dockName, "School")
    }

    func testSettingsSearchChoosesResultsWithoutLeavingTheField() async throws {
        let model = makeSettingsModel(self)
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = []
        var closed = false
        model.closeSettingsAction = { closed = true }
        let view = SettingsView(model: model, section: .layouts, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let studio = SettingsHarness(view, width: 735, height: 520, keyWindow: true)
        defer { studio.close() }

        let search = try await studio.beginSettingsSearch()
        search.insertText("color", replacementRange: search.selectedRange())
        studio.settle()
        XCTAssertNotNil(studio.element("Theme & color"))
        XCTAssertNotNil(studio.element("Widget shapes"))
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        XCTAssertTrue(studio.window.firstResponder === search)
        studio.window.sendEvent(try studio.key(36, "\r", in: studio.window))
        studio.settle()
        let pane = try XCTUnwrap(studio.segments().first { $0.label(forSegment: 0) == "Theme & Color" })
        XCTAssertEqual(pane.label(forSegment: pane.selectedSegment), "Widgets")

        let reopened = try await studio.beginSettingsSearch()
        reopened.insertText("color", replacementRange: reopened.selectedRange())
        studio.settle()
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        studio.window.sendEvent(try studio.key(126, "\u{f700}", in: studio.window))
        studio.window.sendEvent(try studio.key(126, "\u{f700}", in: studio.window))
        reopened.setMarkedText("color", selectedRange: NSRange(location: 5, length: 0),
                               replacementRange: NSRange(location: 0, length: 5))
        XCTAssertTrue(reopened.hasMarkedText())
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        reopened.unmarkText()
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window, modifiers: .shift))
        studio.window.sendEvent(try studio.key(36, "\r", in: studio.window))
        studio.settle()
        let theme = try XCTUnwrap(studio.segments().first { $0.label(forSegment: 0) == "Theme & Color" })
        XCTAssertEqual(theme.label(forSegment: theme.selectedSegment), "Theme & Color")

        let dismissed = try await studio.beginSettingsSearch()
        dismissed.insertText("no-result-4721", replacementRange: dismissed.selectedRange())
        studio.settle()
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        studio.window.sendEvent(try studio.key(36, "\r", in: studio.window))
        XCTAssertNotNil(studio.textFields().first { $0.placeholderString == "Search settings" })
        studio.window.sendEvent(try studio.key(53, "\u{1b}", in: studio.window))
        studio.settle()
        XCTAssertFalse(studio.textFields().contains { $0.placeholderString == "Search settings" })
        XCTAssertFalse(closed)
        XCTAssertEqual(theme.label(forSegment: theme.selectedSegment), "Theme & Color")
    }

    func testSettingsSearchScrollsSelectionAndRestartsAtTheBestMatchWhenEditing() async throws {
        let model = makeSettingsModel(self)
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = []
        let view = SettingsView(model: model, section: .layouts, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let studio = SettingsHarness(view, width: 735, height: 520, keyWindow: true)
        defer { studio.close() }
        let editor = try await studio.beginSettingsSearch()
        func isSelected(_ title: String) throws -> Bool {
            WidgetHost.axBool(try XCTUnwrap(studio.element(title)), "isAccessibilitySelected")
        }
        let matches = StudioSettingsTask.matches("", primary: true, activated: true)
        for _ in matches.dropFirst() {
            studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        }
        studio.settle()
        XCTAssertTrue(try isSelected("License & access"))
        XCTAssertTrue(studio.views(NSScrollView.self).contains { $0.contentView.bounds.minY > 0 })
        XCTAssertTrue(studio.window.firstResponder === editor)

        editor.insertText("color", replacementRange: editor.selectedRange())
        studio.settle()
        XCTAssertTrue(try isSelected("Theme & color"))
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        studio.settle()
        XCTAssertTrue(try isSelected("Widget shapes"))
        editor.insertText("COLOR", replacementRange: NSRange(location: 0, length: 5))
        studio.settle()
        XCTAssertTrue(try isSelected("Theme & color"))
    }

    func testSettingsSearchKeepsTheChosenDestinationWhenAppsRefresh() async throws {
        let model = makeSettingsModel(self)
        let first = DockApp(url: try tempApp("Focus Planner"))
        let second = DockApp(url: try tempApp("Focus Clock"))
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = [first.url.deletingLastPathComponent().path]
        let view = SettingsView(model: model, section: .layouts, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let studio = SettingsHarness(view, width: 735, height: 520, keyWindow: true)
        defer { studio.close() }
        func scan(_ roots: [URL]) async throws {
            model.toolkit.applicationRoots = roots.map { $0.deletingLastPathComponent().path }
            model.toolkit.scanApplications(force: true)
            let deadline = ContinuousClock.now + .seconds(8)
            while model.toolkit.scanningApps && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.toolkit.scanningApps)
            studio.settle()
        }

        let editor = try await studio.beginSettingsSearch()
        editor.insertText("focus", replacementRange: editor.selectedRange())
        try await scan([first.url])
        XCTAssertNotNil(studio.element("Search widgets for “focus”"))
        XCTAssertNotNil(studio.element("Show Focus Planner in Apps"))
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        try await scan([first.url, second.url])
        XCTAssertNotNil(studio.element("Show apps matching “focus”"))
        XCTAssertTrue(studio.window.firstResponder === editor)
        studio.window.sendEvent(try studio.key(36, "\r", in: studio.window))
        studio.settle()
        let apps = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Find an app" })
        XCTAssertEqual(apps.stringValue, "focus")
        XCTAssertTrue(model.apps.isEmpty)

        let reopened = try await studio.beginSettingsSearch()
        reopened.insertText("focus", replacementRange: reopened.selectedRange())
        studio.settle()
        studio.window.sendEvent(try studio.key(125, "\u{f701}", in: studio.window))
        try await scan([])
        studio.window.sendEvent(try studio.key(36, "\r", in: studio.window))
        studio.settle()
        let widgets = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Search widgets or tasks" })
        XCTAssertEqual(widgets.stringValue, "focus")
    }

    func testSettingsSearchFindsNamedAppsBeforeOpeningTheLibrary() async throws {
        let model = makeSettingsModel(self)
        let app = DockApp(url: try tempApp("Spruce Editor"))
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.applicationRoots = [app.url.deletingLastPathComponent().path]
        let view = SettingsView(model: model, section: .appearance, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let studio = SettingsHarness(view, width: 735, height: 520, keyWindow: true)
        defer { studio.close() }
        func field(_ placeholder: String) throws -> NSTextField {
            try XCTUnwrap(studio.textFields().first { $0.placeholderString == placeholder })
        }
        try await studio.submitSettingsSearch("pin Spruce Editor to my Dock", expecting: "Find “Spruce Editor” in Apps")
        XCTAssertEqual(try field("Find an app").stringValue, "Spruce Editor")
        XCTAssertTrue(model.apps.isEmpty)
        let deadline = Date().addingTimeInterval(5)
        while studio.element("Add Spruce Editor to Dock") == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        studio.press("Add Spruce Editor to Dock")
        XCTAssertEqual(model.apps, [app])
        studio.press("Find a setting")
        studio.type("unpin Spruce Editor", into: try field("Search settings"))
        studio.press("Find “Spruce Editor” in Apps")
        studio.press("Remove Spruce Editor from Dock")
        XCTAssertTrue(model.apps.isEmpty)
    }

    func testSettingsAppSearchKeepsLiteralNamesAliasesAndDisconnectedPins() throws {
        let first = DockApp(url: try tempApp("Pin It"))
        let second = DockApp(url: try tempApp("Spruce Editor"))
        let third = DockApp(url: try tempApp("Spruce Tools"))
        let index = AppSearchIndex([first, second, third].map { app in
            .init(path: app.id, name: app.name, bundleIdentifier: nil, modified: nil,
                  aliases: app == second ? ["writer"] : [])
        })
        let pin = DockApp(url: URL(fileURLWithPath: "/Volumes/Disconnected/Remote Tool.app"))
        func find(_ text: String) -> AppSearchIndex.SettingsAppMatch? { index.settingsMatch(text, includingPins: [pin]) }
        XCTAssertEqual(find("  Pin It ")?.query, "Pin It")
        XCTAssertEqual(find(" ADD writer TO THE DOCK ")?.first, second)
        XCTAssertEqual(find("remove Remote Tool from Dock")?.first, pin)
        XCTAssertEqual(find("Spruce")?.title, "Show apps matching “Spruce”")
        XCTAssertNil(find("pin to my dock"))
        XCTAssertNil(find("rename Spruce"))
        XCTAssertNil(find("  "))
        XCTAssertEqual(find("pin App On Another Drive")?.query, "App On Another Drive")
        XCTAssertNil(find("pin App On Another Drive")?.first)
    }

    func testFindAndRenameCompanionEntirelyFromTheKeyboard() async throws {
        let model = makeSettingsModel(self)
        let view = SettingsView(model: model, section: .layouts, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let settings = SettingsHarness(view, width: 960, height: 690, keyWindow: true)
        let present = DockSystemEffect.handler
        DockSystemEffect.handler = { effect in
            if case .present(let window) = effect {
                window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
                window.makeKeyAndOrderFront(nil)
            }
        }
        defer { DockSystemEffect.handler = present; model.companionWindow?.close(); settings.close() }

        func focusedName(in room: NSWindow) async throws -> NSTextView {
            let deadline = Date().addingTimeInterval(2)
            while !(room.firstResponder is NSTextView) && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            return try XCTUnwrap(room.firstResponder as? NSTextView, "The name field should accept typing when the playroom opens")
        }
        try await settings.submitSettingsSearch("rename my pet", expecting: "Rename companion")
        let room = try XCTUnwrap(model.companionWindow)
        let name = try await focusedName(in: room)
        XCTAssertEqual(name.string, model.toolkit.pet.displayName)
        XCTAssertEqual(name.selectedRange(), NSRange(location: 0, length: (name.string as NSString).length),
                       "Typing a replacement should start with the existing name selected")
        name.insertText("Luna", replacementRange: name.selectedRange())
        model.toolkit.pet.tick()
        model.theme = "Pearl"
        model.accent = "Blue"
        try await settings.submitSettingsSearch("change cat name", expecting: "Rename companion")
        XCTAssertTrue(model.companionWindow === room)
        let existing = try await focusedName(in: room)
        XCTAssertEqual(existing.string, "Luna", "Returning to the same window should preserve an unfinished draft")
        room.sendEvent(try settings.key(36, "\r", in: room))
        settings.settle()
        XCTAssertEqual(model.toolkit.pet.displayName, "Luna")
        XCTAssertEqual(Companion(defaults: model.defaults).displayName, "Luna")
        XCTAssertTrue(model.toolkit.enabled.isEmpty, "Looking up a companion should preserve the Dock layout")
    }

    func testFindArrangeDockItemsByNamingAppsOrWidgets() async throws {
        let model = makeSettingsModel(self) { $0.set(["focus", "notes"], forKey: "widgets") }
        let view = SettingsView(model: model, section: .appearance, purchases: store, terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full))
        let studio = SettingsHarness(view, width: 960, height: 690, keyWindow: true)
        defer { studio.close() }
        let order = model.studioEntries.map(\.id)
        try await studio.submitSettingsSearch("move my widgets", expecting: "Arrange Dock items")
        studio.press("Focus, Dock preview tile")
        studio.press("Move later")
        XCTAssertNotEqual(model.studioEntries.map(\.id), order)
        try await studio.submitSettingsSearch("reorder apps", expecting: "Arrange Dock items")
        studio.press("Undo layout")
        XCTAssertEqual(model.studioEntries.map(\.id), order)
    }

    func testFindSettingFiltersUnavailableDestinations() {
        for query in ["move widgets", "reorder apps", "sort my applications", "move an app"] {
            XCTAssertEqual(StudioSettingsTask.matches(query, primary: false, activated: true).map(\.title), ["Arrange Dock items"])
        }
        for query in ["open windows", "minimized windows", "restore a minimized window", "switch between windows"] {
            XCTAssertEqual(StudioSettingsTask.matches(query, primary: false, activated: true, companionAccess: false).map(\.title), ["Open and minimized windows"])
        }
        for query in ["move widgets", "open windows", "minimized windows"] {
            XCTAssertTrue(StudioSettingsTask.matches(query, primary: true, activated: false).isEmpty)
        }
        for query in ["widgets", "apps", "window", "windows", "restore", "pomodoro"] {
            let tasks = StudioSettingsTask.matches(query, primary: true, activated: true)
            XCTAssertFalse(tasks.contains { $0.command == .showWindows || $0.arrange }, query)
        }
        XCTAssertEqual(StudioSettingsTask.matches("pin apps", primary: true, activated: true).first?.title, "Choose apps")
        for query in ["manage docks", "add a dock", "create another dock", "rename my dock", "hide an extra dock"] {
            XCTAssertEqual(StudioSettingsTask.matches(query, primary: false, activated: true).first?.title, "Manage docks", query)
        }
        for query in ["restore removed Dock", "recover deleted Dock", "restore an extra dock", "recover my dock", "removed docks"] {
            XCTAssertEqual(StudioSettingsTask.matches(query, primary: true, activated: true).map(\.title), ["Manage docks"], query)
        }
        XCTAssertTrue(StudioSettingsTask.matches("recover deleted Dock", primary: true, activated: false).isEmpty)
        XCTAssertEqual(StudioSettingsTask.matches("restore Apple Dock", primary: true, activated: true).map(\.title), ["Dock visibility"])
        XCTAssertEqual(StudioSettingsTask.matches("restore saved layout", primary: true, activated: true).map(\.title), ["Saved layouts"])
        XCTAssertFalse(StudioSettingsTask.matches("remove app from my dock", primary: true, activated: true).contains { $0.command == .manageDocks })
        XCTAssertTrue(StudioSettingsTask.matches("manage docks", primary: true, activated: false).isEmpty)
        XCTAssertEqual(StudioSettingsTask.matches("snap windows", primary: true, activated: true).first?.title, "Window snapping")
        XCTAssertTrue(StudioSettingsTask.matches("rename pet", primary: true, activated: true, companionAccess: false).isEmpty)
        XCTAssertEqual(StudioSettingsTask.matches("how can I rename my cat", primary: false, activated: true).map(\.title), ["Rename companion"])
        XCTAssertEqual(StudioSettingsTask.matches("edit tuxedo cat name", primary: true, activated: true).map(\.title), ["Rename companion"])
        for animal in Companion.animals {
            XCTAssertEqual(StudioSettingsTask.matches("rename " + Companion.displayName(animal), primary: true, activated: true).map(\.title), ["Rename companion"])
        }
        XCTAssertEqual(StudioSettingsTask.matches("rename Mochi", primary: true, activated: true, companionName: "Mochi").map(\.title), ["Rename companion"])
        XCTAssertTrue(StudioSettingsTask.matches("Mochi", primary: true, activated: true, companionName: "Mochi").isEmpty)
        XCTAssertTrue(StudioSettingsTask.matches("pet", primary: true, activated: true).isEmpty, "A generic pet search should still take Return to the widget library")
        XCTAssertEqual(StudioSettingsTask.matches("dark mode", primary: true, activated: true).first?.title, "Theme & color")
        XCTAssertEqual(StudioSettingsTask.matches("log in", primary: true, activated: true).first?.title, "Display & login")
        XCTAssertTrue(StudioSettingsTask.matches("notch", primary: true, activated: true).isEmpty)
        XCTAssertTrue(StudioSettingsTask.matches("snap windows", primary: false, activated: true).isEmpty)
        XCTAssertEqual(StudioSettingsTask.matches("", primary: true, activated: false).map(\.section), [.purchases])
    }

    func testRenameSearchHonorsCompanionAccessAndPreservesPetWidgetSearch() throws {
        let model = makeSettingsModel(self)
        let studio = settings(model, .library, access: .fixed(tier: .plus))
        defer { studio.close() }
        studio.press("Find a setting")
        let search = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Search settings" })
        studio.type("rename my pet", into: search, submit: true)
        XCTAssertNil(studio.element("Rename companion"))
        XCTAssertNil(model.companionWindow)
        studio.type("pet", into: search, submit: true)
        let library = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Search widgets or tasks" })
        XCTAssertEqual(library.stringValue, "pet")
        XCTAssertNil(model.companionWindow)
    }

    func testSectionMetadata() {
        XCTAssertEqual(Set(StudioSection.allCases.map(\.icon)).count, StudioSection.allCases.count)
        XCTAssertEqual(Set(StudioSection.allCases.map(\.subtitle)).count, StudioSection.allCases.count)
        XCTAssertEqual(StudioSettingsTask.matches("desktop photo", primary: true, activated: true).first?.section, .widgets)
    }

    func testDesktopWidgetSettingsSaveStyleAndKeepCornersDistinct() throws {
        let suite = "DesktopWidgetsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DesktopWidgetStore(defaults: defaults)
        XCTAssertTrue(store.widgets.isEmpty)
        store.add(.calendar)
        store.add(.photo)
        store.add(.video)
        store.add(.calendar)
        store.add(.photo)
        XCTAssertEqual(store.widgets.map(\.kind), [.calendar, .photo, .video, .calendar, .photo])
        XCTAssertEqual(Set(store.widgets.prefix(4).map(\.corner)).count, 4)
        XCTAssertNotNil(store.widgets.last?.position)
        store.widgets.removeLast()
        store.widgets[0].font = .mono
        store.widgets[0].surface = .dark
        store.widgets[0].accent = "#A17CFF"
        let restored = DesktopWidgetStore(defaults: defaults)
        XCTAssertEqual(restored.widgets, store.widgets)
        let visible = CGRect(x: -800, y: 45, width: 800, height: 560)
        let frames = restored.widgets.map { $0.frame(in: visible) }
        for (index, frame) in frames.enumerated() {
            XCTAssertTrue(visible.contains(frame))
            XCTAssertFalse(frames.dropFirst(index + 1).contains { $0.intersects(frame) })
        }
        let host = SettingsHarness(DesktopWidgetSettings(store: restored, openDockWidgets: {}), width: 650, height: 800)
        defer { host.close() }
        XCTAssertNotNil(host.element("Browse Dock widgets"))
        XCTAssertNotNil(host.element("Remove Photo"))
        let well = try XCTUnwrap(host.views(NSColorWell.self).first)
        well.color = .systemRed
        if let action = well.action { NSApp.sendAction(action, to: well.target, from: well) }
        host.settle()
        XCTAssertEqual(restored.widgets[0].accent, AccentPalette.hex(Color(nsColor: .systemRed)))
        host.press("Remove Photo")
        XCTAssertEqual(restored.widgets.count, 3)
        XCTAssertEqual(restored.nextCorner, .topRight)
    }

    func testDesktopWidgetWindowsStayOnDesktopAndClose() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let controller = DesktopWidgetWindows()
        var widget = DesktopWidget(kind: .calendar, corner: .bottomRight)
        let id = NSUserInterfaceItemIdentifier("DockGrove.desktop.\(widget.id)")
        defer { controller.update([], on: nil) }
        controller.update([widget], on: screen)
        let panel = try XCTUnwrap(NSApp.windows.first { $0.identifier == id })
        XCTAssertEqual(panel.frame, widget.frame(in: screen.visibleFrame))
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.normal.rawValue)
        controller.update([widget], on: screen, editing: true)
        XCTAssertFalse(panel.ignoresMouseEvents)
        widget.corner = .topLeft
        controller.update([widget], on: screen)
        XCTAssertEqual(panel.frame, widget.frame(in: screen.visibleFrame))
        controller.update([], on: nil)
        XCTAssertFalse(panel.isVisible)
    }

    func testDesktopWidgetPositionPersistsAndClampsToSmallerDisplays() throws {
        let primary = CGRect(x: -1200, y: 30, width: 1200, height: 760)
        let resized = CGRect(x: 0, y: -480, width: 520, height: 470)
        let store = DesktopWidgetStore(defaults: widgetDefaults())
        store.add(.battery)
        store.add(.clock)
        store.add(.notes)
        store.add(.storage)
        var widget = try XCTUnwrap(store.widgets.first)
        widget.size = .large
        let size = widget.frame(in: primary).size
        let dropped = CGRect(origin: CGPoint(x: -650, y: 240), size: size)
        widget.place(dropped, in: primary, display: 42)
        XCTAssertEqual(widget.frame(in: primary), dropped)
        let restored = try JSONDecoder().decode(DesktopWidget.self, from: JSONEncoder().encode(widget))
        XCTAssertEqual(restored.position?.display, 42)
        XCTAssertTrue(resized.contains(restored.frame(in: resized)))
        widget.place(CGRect(origin: CGPoint(x: -2500, y: 2000), size: size), in: primary, display: nil)
        XCTAssertEqual(widget.position?.x, 0)
        XCTAssertEqual(widget.position?.y, 1)
    }

    func testDesktopWidgetSettingsAddAndSelectMedia() throws {
        let folder = try widgetsTempDir("DesktopMediaSettings")
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = folder.appendingPathComponent("Test Photo.png")
        try widgetsPNG().write(to: photo)
        let store = DesktopWidgetStore(defaults: widgetDefaults())
        store.add(.photo)
        var selection: URL?
        var fileTypes: [[UTType]] = []
        let view = DesktopWidgetSettings(store: store, openDockWidgets: {}, selectFile: { _, types in
            fileTypes.append(types)
            return selection
        })
        let host = WidgetHost(view, width: 680, height: 900)
        defer { host.close() }
        host.press("Choose photo…")
        XCTAssertNil(store.widgets.first?.mediaBookmark)

        selection = URL(string: "https://example.invalid/photo.png")
        host.press("Choose photo…")
        XCTAssertTrue(host.has("Couldn’t add this file. Choose an available local photo or video."))
        XCTAssertNil(store.widgets.first?.mediaBookmark)

        selection = photo
        host.press("Choose photo…")
        XCTAssertEqual(store.widgets.first?.mediaURL?.resolvingSymlinksInPath(), photo.resolvingSymlinksInPath())
        XCTAssertEqual(store.widgets.first?.fileName, photo.lastPathComponent)
        XCTAssertFalse(host.has("Couldn’t add this file. Choose an available local photo or video."))

        host.press("Add Video")
        XCTAssertEqual(store.widgets.map(\.kind), [.photo, .video])
        selection = nil
        host.press("Choose video…")
        XCTAssertEqual(fileTypes, [[.image], [.image], [.image], [.movie, .video]])
    }

    func testDesktopGalleryAddsDistinctWidgetsAndPersistsCustomDimensions() throws {
        let defaults = widgetDefaults()
        let store = DesktopWidgetStore(defaults: defaults)
        let host = WidgetHost(DesktopWidgetSettings(store: store, openDockWidgets: {}), width: 680, height: 1000)
        defer { host.close() }
        XCTAssertTrue(host.has("Widget gallery"))
        host.press("Add Battery")
        host.press("Add Storage")
        let area = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let initialSize = store.widgets[0].frame(in: area).size
        store.widgets[0].place(CGRect(origin: CGPoint(x: 170, y: 220), size: initialSize), in: area, display: 7)
        store.widgets[1].place(CGRect(origin: CGPoint(x: 790, y: 400), size: initialSize), in: area, display: 7)
        let battery = store.widgets[0].position
        store.widgets[1].customWidth = 290
        store.widgets[1].customHeight = 137
        let restored = DesktopWidgetStore(defaults: defaults)
        XCTAssertEqual(restored.widgets.map(\.kind), [.battery, .storage])
        XCTAssertEqual(restored.widgets.first?.position, battery)
        XCTAssertNotEqual(restored.widgets[0].position, restored.widgets[1].position)
        XCTAssertEqual(restored.widgets[1].frame(in: area).size, CGSize(width: 290, height: 137))
        XCTAssertEqual(DesktopWidget.Size.small.dimensions, CGSize(width: 155, height: 175))
        XCTAssertEqual(DesktopWidget.Size.medium.dimensions, CGSize(width: 330, height: 175))
    }

    func testDesktopCountdownSettingsShowTheSavedTargetDate() throws {
        let store = DesktopWidgetStore(defaults: widgetDefaults())
        store.add(.countdown)
        let target = Calendar.current.startOfDay(for: .now).addingTimeInterval(86_400 * 7)
        store.widgets[0].countdownDate = target
        let host = SettingsHarness(DesktopWidgetSettings(store: store, openDockWidgets: {}), width: 680, height: 620)
        defer { host.close() }
        let picker = try XCTUnwrap(host.views(NSDatePicker.self).first)
        XCTAssertEqual(picker.dateValue, target)
    }

    func testDesktopWidgetSettingsOpenTheDockWidgetLibrary() throws {
        let model = DockModel(defaults: widgetDefaults())
        let studio = settings(model, .widgets)
        defer { studio.close() }
        studio.press("Browse Dock widgets")
        XCTAssertNotNil(studio.textFields().first { $0.placeholderString == "Search widgets or tasks" })
    }

    func testDesktopWidgetArrangeAndStyleControlsPersistChanges() throws {
        let store = DesktopWidgetStore(defaults: widgetDefaults())
        store.add(.clock)
        store.widgets[0].position = .init(x: 0.4, y: 0.2, display: nil)
        let size = CGSize(width: 680, height: 620)
        let studio = SettingsHarness(DesktopWidgetSettings(store: store, openDockWidgets: {}), width: size.width, height: size.height)
        studio.press("Arrange on desktop")
        XCTAssertTrue(store.editing)
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let before = store.widgets[0].frame(in: screen.visibleFrame)
        let width = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Width" || $0.stringValue == "330" })
        studio.type("300", into: width, submit: true)
        let height = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Height" || $0.stringValue == "175" })
        studio.type("150", into: height, submit: true)
        let resized = store.widgets[0].frame(in: screen.visibleFrame)
        XCTAssertEqual(resized.size, CGSize(width: 300, height: 150))
        XCTAssertEqual(resized.minX, before.minX, accuracy: 0.01)
        XCTAssertEqual(resized.maxY, before.maxY, accuracy: 0.01)
        studio.press("Return to selected corner")
        XCTAssertNil(store.widgets[0].position)
        let title = try XCTUnwrap(studio.textFields().first { $0.placeholderString == "Custom title" })
        studio.type("World Clock", into: title)
        XCTAssertEqual(store.widgets[0].title, "World Clock")
        studio.press("Done arranging")
        XCTAssertFalse(store.editing)
        studio.close()

        let host = WidgetHost(DesktopWidgetSettings(store: store, openDockWidgets: {}), width: 680, height: 620)
        defer { host.close() }
        let popupRoles: Set<String> = ["AXPopUpButton", "AXMenuButton"]
        func choose(_ choice: String, field: String, current: String) {
            let label = host.find(field, roles: popupRoles).isEmpty ? current : field
            host.choose(choice, in: label, roles: popupRoles)
        }
        choose("Large", field: "Size", current: "Medium")
        XCTAssertEqual(store.widgets[0].size, .large)
        choose("Bottom right", field: "Position", current: "Top left")
        XCTAssertEqual(store.widgets[0].corner, .bottomRight)
        choose("America/New York", field: "Time zone", current: "Local time")
        XCTAssertEqual(store.widgets[0].clockTimeZone, "America/New_York")
    }

    func testDesktopNotesSettingsShowTheSavedNote() {
        let store = DesktopWidgetStore(defaults: widgetDefaults())
        store.add(.notes)
        store.widgets[0].title = "Desk notes"
        store.widgets[0].note = "Check the release"
        let host = WidgetHost(DesktopWidgetSettings(store: store, openDockWidgets: {}), width: 680, height: 620)
        defer { host.close() }
        XCTAssertTrue(host.has("Desk notes"))
        XCTAssertTrue(host.has("Check the release"))
        XCTAssertTrue(host.elements().contains {
            ["AXTextArea", "AXTextField"].contains(WidgetHost.role($0)) &&
                WidgetHost.text($0).contains(where: { $0 == "Note" || $0 == "Check the release" })
        }, host.labels().joined(separator: "\n"))
    }

    func testDesktopNoteEditorWritesToOnlyItsOwnWidget() throws {
        struct HostedNote: View {
            @ObservedObject var store: DesktopWidgetStore
            var body: some View {
                let widget = store.widgets[0]
                DesktopWidgetCard(widget: widget, desktop: true, onEditNote: { store.setNote($0, for: widget.id) })
            }
        }
        let defaults = widgetDefaults()
        let store = DesktopWidgetStore(defaults: defaults)
        store.add(.notes)
        store.add(.notes)
        let host = SettingsHarness(HostedNote(store: store), width: 330, height: 175)
        defer { host.close() }
        let editor = try XCTUnwrap(host.views(NSTextView.self).first)
        editor.insertText("Remember the release", replacementRange: NSRange(location: 0, length: 0))
        host.settle()
        let restored = DesktopWidgetStore(defaults: defaults)
        XCTAssertEqual(restored.widgets[0].note, "Remember the release")
        XCTAssertNil(restored.widgets[1].note)
        store.setNote("Edited in Settings", for: store.widgets[0].id)
        host.settle()
        XCTAssertEqual(editor.string, "Edited in Settings")
    }

    func testCompanionSampleRendersWithoutStartingAnAnimation() throws {
        let portrait = ImageRenderer(content: CompanionSamplePortrait().frame(width: 60, height: 54))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(portrait.cgImage))
        var visiblePixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                visiblePixels += 1
            }
        }
        XCTAssertGreaterThan(visiblePixels, 100)
        XCTAssertLessThan(visiblePixels, bitmap.pixelsWide * bitmap.pixelsHigh)

        let samples = SettingsHarness(VStack {
            WidgetShowcase(kind: .pet)
            ForEach([WidgetShapeStyle.square, .circle, .pill]) { style in
                ShapedWidgetFace(kind: .pet, style: style, caption: "Companion", accent: .orange)
            }
        }, width: 220, height: 340)
        defer { samples.close() }
        XCTAssertTrue(samples.views(CompanionStage.self).isEmpty)
        let model = makeSettingsModel(self)
        model.toolkit.richWidgets = false
        for style in WidgetShapeStyle.allCases {
            model.setWidgetShape(style, for: .pet)
            let width = style.width(height: 64) ?? 72
            let live = SettingsHarness(ToolTile(kind: .pet, model: model, kit: model.toolkit), width: width, height: 64)
            defer { live.close() }
            let stage = try XCTUnwrap(live.views(CompanionStage.self).first, style.title)
            model.toolkit.pet.animal = "Rabbit"
            live.settle()
            XCTAssertEqual(stage.animal, "Rabbit")
            XCTAssertGreaterThan(stage.bounds.width, width * 0.85, style.title)
            XCTAssertGreaterThan(stage.bounds.height, 52, style.title)
            model.toolkit.pet.animal = "Miso"
        }
    }

    func testSidebarActionsAndSectionSwitching() {
        let model = makeSettingsModel(self)
        let harness = settings(model, .connections, height: 1000)
        defer { harness.close() }
        // Link-style buttons have no key-view proxy; sweep the bottom of the sidebar.
        harness.scan(x: 60, from: 20, to: 200, step: 4)
        XCTAssertTrue(log.contains("manage") && log.contains("restore") && log.contains("quit"), "\(log)")
        let done = harness.controls().filter { $0.minX > 900 }.first!
        harness.click(done)
        XCTAssertEqual(log.last, "close")
        for section in StudioSection.allCases { harness.press(section.title(storeKit: true)) }
        model.codexConnectionSelected = true
        harness.settle()
        model.connectionSettingsKind = .calendar
        harness.settle()
    }

    func testLockedAndUnlicensedFallbacks() {
        let model = makeSettingsModel(self)
        model.isAdditionalDock = true
        for section in StudioSection.allCases {
            let harness = settings(model, section, access: .fixed(features: false, tier: .free, purchases: false), height: 900)
            if section != .purchases {
                // Each restricted section has a visible route to activation.
                harness.press("Open license settings")
            }
            harness.close()
        }
        let harness = settings(model, .library, access: .fixed(tier: .free, purchases: true), height: 900)
        store.tier = .plus
        harness.settle()
        harness.close()
    }

    func testLibraryCatalogUnderstandsTasksAndRanksNamesFirst() {
        func ids(_ term: String, category: String = "All") -> [String] {
            StudioLibraryWidget.search(term, category: category).map(\.id)
        }
        let all = ids("   ")
        XCTAssertEqual(Set(all), Set(ToolKind.allCases.map(\.rawValue) + ["clock", "usage"]))
        XCTAssertEqual(all.count, Set(all).count)
        XCTAssertTrue(StudioLibraryWidget.all.allSatisfy { !$0.summary.isEmpty })
        XCTAssertEqual(ids("  CÁLENdar  ").first, "calendar")
        XCTAssertEqual(ids("clock").first, "clock")
        XCTAssertTrue(ids("clock").contains("clocks"))
        XCTAssertEqual(ids("set a timer"), ["focus"])
        XCTAssertEqual(ids("memory CPU"), ["system"])
        XCTAssertEqual(ids("black cat"), ["pet"])
        XCTAssertEqual(ids("black cat", category: "Developer"), [])
        XCTAssertEqual(ids("dragon", category: "Companions"), ["pet"])
        XCTAssertEqual(ids("chat gpt"), ["usage"])
        XCTAssertEqual(ids("OpenAI API usage").first, "openaiUsage")
        XCTAssertEqual(ids("time zones"), ["clocks"])
        XCTAssertTrue(ids("play music").contains("spotify"))
        XCTAssertEqual(ids("..."), [])
        XCTAssertFalse(ids("a").isEmpty)
    }

    func testLibraryShowsRelevantAvailableWidgetsFirstOnlyWhenBrowsingAll() {
        let model = makeSettingsModel(self)
        func ids(_ tier: AccessTier, _ query: String = "", category: String = "All", dockOnly: Bool = false) -> [String] {
            StudioLibraryWidget.gallery(query: query, category: category, dockOnly: dockOnly, model: model, access: .fixed(tier: tier)).map(\.id)
        }
        for (tier, firstRow) in [(AccessTier.full, ["focus", "clock", "pet"]), (.plus, ["focus", "clock", "calendar"]), (.free, ["focus", "clock", "tasks"])] {
            let all = ids(tier)
            XCTAssertEqual(Array(all.prefix(3)), firstRow)
            XCTAssertEqual(Array(all.dropFirst(3)), StudioLibraryWidget.all.map(\.id).filter { !firstRow.contains($0) })
        }
        XCTAssertEqual(ids(.full, category: "Media"), StudioLibraryWidget.search("", category: "Media").map(\.id))
        XCTAssertEqual(ids(.free, "calendar").first, "calendar", "Explicit searches include matching locked widgets")
        model.toolkit.enabled = ["focus", "pet"]
        XCTAssertEqual(ids(.free, dockOnly: true), ["focus"])
    }

    func testLibraryWidgetsSearchCategoriesAndCards() {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library)
        defer { harness.close() }
        for category in ["Everyday", "Productivity", "Media", "Developer", "Companions", "All"] {
            harness.press("library.category." + category)
        }
        harness.type("zzzz-nothing", into: harness.textFields()[0])
        XCTAssertNil(harness.source("focus"))
        harness.press("Browse all widgets")
        XCTAssertEqual(harness.textFields()[0].stringValue, "")
        harness.type("set a timer", into: harness.textFields()[0])
        harness.source("focus")?.clicked?()
        XCTAssertFalse(model.toolkit.enabled.contains("focus"), "Browsing does not change the layout")
        harness.press("Focus, add to Dock")
        XCTAssertTrue(model.toolkit.enabled.contains("focus"), "\(model.toolkit.enabled)")
        harness.settle()
        harness.source("focus")?.clicked?()
        XCTAssertTrue(model.toolkit.enabled.contains("focus"), "Browsing cannot remove a widget")
        harness.press("In my Dock")
        harness.type("memory", into: harness.textFields()[0])
        harness.press("Clear search")
        XCTAssertEqual(harness.textFields()[0].stringValue, "")
        harness.type("memory", into: harness.textFields()[0])
        // Clearing text keeps In my Dock active, so this unpinned widget still has no result.
        harness.press("Browse all widgets")
        harness.type("set a timer", into: harness.textFields()[0])
        harness.press("In my Dock")
        model.setWidgetShape(.circle, for: .focus)
        harness.settle()
        harness.press("Focus, remove from Dock")
        XCTAssertFalse(model.toolkit.enabled.contains("focus"))
        harness.press("Browse all widgets")
        harness.type("memory", into: harness.textFields()[0])
        XCTAssertNotNil(harness.source("system"), "Reset restores the full gallery")
    }

    func testLibrarySearchFocusCommand() throws {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library)
        defer { harness.close() }
        let field = try XCTUnwrap(harness.textFields().first)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                                  windowNumber: harness.window.windowNumber, context: nil,
                                                  characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(harness.window.performKeyEquivalent(with: key))
        harness.settle()
        XCTAssertNotNil(field.currentEditor(), "Command-F focuses the editable search field")
    }

    func testLibraryBuiltInsUseNormalPlacementAndUndo() {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library)
        defer { harness.close() }
        harness.type("local time", into: harness.textFields()[0])
        harness.press("Clock, add to Dock")
        XCTAssertTrue(model.showClock)
        XCTAssertNil(harness.element("Set up Clock"))
        harness.press("Clock, remove from Dock")
        XCTAssertFalse(model.showClock)
        model.undoStudioLayout()
        XCTAssertTrue(model.showClock)
        harness.type("ChatGPT", into: harness.textFields()[0])
        harness.press("Codex usage, add to Dock")
        XCTAssertTrue(model.showUsageCard)
        harness.press("In my Dock")
        harness.press("Codex usage, remove from Dock")
        XCTAssertFalse(model.showUsageCard)
        harness.press("Browse all widgets")
        harness.type("openai", into: harness.textFields()[0])
        XCTAssertNotNil(harness.source("openaiUsage"), "The API widget remains distinct from Codex limits")
    }

    func testLibraryCodexCardHonorsPurchaseAccess() {
        let model = makeSettingsModel(self)
        model.showUsageCard = true
        let harness = settings(model, .library, access: .fixed(tier: .plus))
        defer { harness.close() }
        harness.type("Codex", into: harness.textFields()[0])
        XCTAssertFalse(harness.views(NativeStudioDragSource.SourceView.self).contains { $0.item?.kind == .usage })
        XCTAssertNil(harness.element("Set up Codex usage"), "a saved pin cannot open locked setup")
        harness.press("In my Dock")
        harness.press("Browse all widgets")
        harness.type("Codex", into: harness.textFields()[0])
        harness.press("Codex usage, view access options")
        XCTAssertEqual(store.calls.first, "load")
        XCTAssertTrue(model.showUsageCard, "A locked selection preserves saved layout data")
    }

    func testLockedWidgetCardOpensPurchases() {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library, access: .fixed(tier: .free))
        defer { harness.close() }
        harness.type("Weather", into: harness.textFields()[0])
        XCTAssertNil(harness.source("weather"), "Locked cards cannot be dragged")
        harness.press("Weather, view access options")
        harness.settle(0.1)
        XCTAssertEqual(store.calls.first, "load", "A locked card opens Purchases")
    }

    func testPinnedServiceSetupOpensTheSelectedProviderWithoutConnecting() throws {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library, width: 960, height: 690)
        defer { harness.close() }
        var presentations = 0
        model.settingsAction = { presentations += 1 }
        for (kind, control) in [(ToolKind.calendar, "setup.calendar.access"), (.reminders, "Allow / refresh Reminders access"), (.spotify, "Open Spotify")] {
            model.openStudioSection(.library)
            harness.settle()
            let field = try XCTUnwrap(harness.textFields().first)
            harness.type(kind.title, into: field)
            let beforeAdd = presentations
            XCTAssertNil(harness.element("Set up " + kind.title))
            harness.press(kind.title + ", add to Dock")
            XCTAssertEqual(presentations, beforeAdd, "pinning stays in the Library")
            harness.press("Set up " + kind.title)
            XCTAssertEqual(presentations, beforeAdd + 1)
            XCTAssertEqual(model.connectionSettingsKind, kind)
            XCTAssertNotNil(harness.element(control), "\(kind.title) should present the \(control) control")
        }
        XCTAssertFalse(model.toolkit.calendar.connected)
        XCTAssertFalse(model.toolkit.spotify.connected)
        XCTAssertTrue(model.toolkit.utilities.reminders.isEmpty)
    }

    func testPinnedCodexAndAPICardsOpenDistinctMethods() throws {
        let model = makeSettingsModel(self)
        let harness = settings(model, .library, width: 960, height: 690)
        defer { harness.close() }
        for (query, title, usesToken) in [("OpenAI API usage", ToolKind.openaiUsage.title, true), ("Codex", "Codex usage", false)] {
            model.openStudioSection(.library)
            harness.settle()
            harness.type(query, into: try XCTUnwrap(harness.textFields().first))
            harness.press(title + ", add to Dock")
            harness.press("Set up " + title)
            XCTAssertEqual(model.codexConnectionSelected, !usesToken)
            XCTAssertNotNil(harness.element("connection.openai"))
            XCTAssertEqual(harness.textFields().contains { $0.placeholderString == "Paste API token" }, usesToken)
        }
        XCTAssertFalse(model.codexSignIn.busy)
        XCTAssertFalse(model.toolkit.openaiUsage.busy)
    }

    func testPinnedMusicCardOffersEachPlayer() throws {
        let model = makeSettingsModel(self)
        model.toolkit.enabled = ["music"]
        let music = try XCTUnwrap(StudioLibraryWidget.all.first { $0.id == "music" })
        let host = WidgetHost(StudioWidgetCard(widget: music, model: model, openPurchases: { XCTFail("Music is accessible") })
            .environment(\.studioAccess, .fixed(tier: .plus)), width: 205, height: 205)
        defer { host.close() }
        for kind: ToolKind in [.spotify, .appleMusic] {
            let name = "Set up " + kind.title
            XCTAssertTrue(host.host.bounds.contains(try XCTUnwrap(host.center(of: name))), "the player is reachable at minimum card width")
            host.press(name)
            XCTAssertEqual(model.connectionSettingsKind, kind)
        }
        XCTAssertFalse(model.toolkit.spotify.connected)
        XCTAssertFalse(model.toolkit.appleMusic.connected)
    }

    func testLibraryAppsTogglePinning() throws {
        let model = makeSettingsModel(self)
        let first = try tempApp("Alpha"), second = try tempApp("Beta")
        model.toolkit.applicationRoots = [first, second].map { $0.deletingLastPathComponent().path }
        model.toolkit.appIndexStore = AppIndexStore(url: nil)
        model.toolkit.scanApplications()
        let deadline = Date().addingTimeInterval(5)
        while model.toolkit.scanningApps && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertFalse(model.toolkit.scanningApps)
        let harness = settings(model, .library)
        defer { harness.close() }
        harness.type("focus", into: harness.textFields()[0])
        harness.select(1, in: harness.segments()[0])
        harness.settle()
        XCTAssertEqual(harness.textFields()[0].stringValue, "")
        XCTAssertNotNil(harness.source(second.standardizedFileURL.path))
        try XCTUnwrap(harness.source(first.standardizedFileURL.path)).clicked?()
        XCTAssertTrue(model.apps.isEmpty)
        harness.press("Add Alpha to Dock")
        XCTAssertEqual(model.apps.map(\.id), [first.standardizedFileURL.path])
        harness.settle()
        try XCTUnwrap(harness.source(first.standardizedFileURL.path)).clicked?()
        XCTAssertEqual(model.apps.count, 1)
        harness.press("Remove Alpha from Dock")
        XCTAssertTrue(model.apps.isEmpty)
        harness.press("In my Dock")
        harness.press("Browse all apps")
        let custom = try tempApp("External Studio App")
        model.apps = [DockApp(url: custom), DockApp(url: second)]
        harness.settle()
        harness.type("External Studio", into: harness.textFields()[0])
        XCTAssertNotNil(harness.source(custom.standardizedFileURL.path), "The broad Apps search also includes custom pins")
        harness.press("Clear search")
        harness.press("In my Dock")
        harness.type("Beta", into: harness.textFields()[0])
        harness.press("Clear search")
        XCTAssertEqual(harness.textFields()[0].stringValue, "")
        harness.type("External Studio", into: harness.textFields()[0])
        XCTAssertNotNil(harness.source(custom.standardizedFileURL.path), "Pinned apps outside scanned locations stay manageable")
        harness.press("Remove External Studio App from Dock")
        harness.press("Browse all apps")
        harness.type("Beta", into: harness.textFields()[0])
        harness.type("nothing-matches", into: harness.textFields()[0])
        // Refresh scans only the temporary application root.
        harness.press("Refresh installed apps")
        harness.settle(0.3)
        harness.select(0, in: harness.segments()[0])
        XCTAssertEqual(harness.textFields()[0].stringValue, "focus")
        harness.select(1, in: harness.segments()[0])
        XCTAssertEqual(harness.textFields()[0].stringValue, "nothing-matches")
        model.studioSectionRequests.send(.library)
        harness.settle()
        XCTAssertEqual(harness.segments()[0].selectedSegment, 0)
        XCTAssertEqual(harness.textFields()[0].stringValue, "")
    }

    func testAppearanceControls() throws {
        let model = makeSettingsModel(self)
        model.isAdditionalDock = true
        let harness = settings(model, .appearance, height: 780)
        defer { harness.close() }
        let panes = try XCTUnwrap(harness.segments().first)
        harness.select(1, in: panes)
        let name = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Dock name" })
        harness.type("Studio Dock", into: name)
        XCTAssertEqual(model.dockName, "Studio Dock")
        let edge = try XCTUnwrap(harness.segments().first { $0.label(forSegment: 0) == "Bottom" })
        harness.select(2, in: edge)
        XCTAssertEqual(model.toolkit.edge, "Floating")
        harness.select(0, in: panes)
        let well = try XCTUnwrap(harness.views(NSColorWell.self).first)
        well.color = .systemRed
        if let action = well.action { NSApp.sendAction(action, to: well.target, from: well) }
        harness.settle()
        XCTAssertTrue(model.accent.hasPrefix("#"))
    }

    func testBehaviorRendersInSettings() {
        let model = makeSettingsModel(self)
        model.isAdditionalDock = true
        model.systemError = "Activate DockGrove first."
        let harness = settings(model, .behavior, height: 3000)
        defer { harness.close() }
        // Behavior's controls are driven directly in SettingsCoverageTestsControls; here it renders
        // inside the settings window.
        XCTAssertFalse(harness.controls().isEmpty)
    }
}
