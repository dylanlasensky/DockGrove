import XCTest
import SwiftUI
import AppKit
import EventKit
@testable import DockGrove

/// Hosts `ToolTile.contents` the way the notch and settings do, re-rendering when the models change.
struct WidgetsContentsHost: View {
    let kind: ToolKind
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    var body: some View { ToolTile(kind: kind, model: model, kit: kit).contents }
}

@MainActor final class WidgetsCoverageTilesTests: XCTestCase {
    var defaults: UserDefaults!
    var model: DockModel!
    var kit: Toolkit { model.toolkit }
    var log: WidgetEffectLog!
    var directory: URL!
    let finder = "/System/Library/CoreServices/Finder.app"
    let calculator = "/System/Applications/Calculator.app"

    override func setUp() async throws {
        defaults = widgetDefaults()
        defaults.set([String](), forKey: "apps")
        model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        log = WidgetEffectLog()
        directory = try widgetsTempDir("WidgetsTiles")
        model.toolkit.utilities.folder = directory
    }
    override func tearDown() async throws {
        kit.monitor.stop(); kit.claudeCodeUsage.stop(); kit.geminiUsage.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    func weather() -> WeatherSnapshot {
        let t = Measurement(value: 21, unit: UnitTemperature.celsius)
        let mark = directory.appendingPathComponent("mark.png")
        try? widgetsPNG().write(to: mark)
        return WeatherSnapshot(city: "Lisbon", temperature: t, apparentTemperature: t, condition: "Sunny", symbolName: "sun.max.fill", date: Date(), attributionURL: URL(string: "https://weatherkit.apple.com/legal")!, lightMarkURL: mark, darkMarkURL: mark)
    }
    func populate() {
        kit.tasks = [TaskItem(title: "Write tests"), TaskItem(title: "Ship", done: true)]
        kit.utilities.habits = [Habit(title: "Walk", completedDays: [Habit.day(Date())])]
        kit.note = "Remember the milk"
        kit.clipboardEnabled = true; kit.clipboard = ["copied text"]
    }
    func tile(_ kind: ToolKind) -> WidgetHost {
        WidgetHost(ToolTile(kind: kind, model: model, kit: kit).environment(\.widgetEffects, log.handler), width: 300, height: 200)
    }
    func contents(_ kind: ToolKind, height: CGFloat = 760) -> WidgetHost {
        WidgetHost(WidgetsContentsHost(kind: kind, model: model, kit: kit).environment(\.widgetEffects, log.handler), width: 380, height: height)
    }

    // MARK: Tile faces, captions, popover and context menu
    func testPlainTilesShowCaptionsForEveryKind() {
        populate()
        kit.richWidgets = false
        for kind in ToolKind.allCases {
            let host = tile(kind)
            XCTAssertFalse(host.find(kind.title).isEmpty, "\(kind): \(host.labels())")
        }
        kit.utilities.waterDue = true; kit.focusFinished = true
        kit.weatherSnapshot = weather(); kit.weatherText = "21°"
        for kind in [ToolKind.water, .focus, .weather] { _ = tile(kind) }
        let search = tile(.search)
        kit.query = "Calc"
        search.press(ToolKind.search.title)
        XCTAssertEqual(log.names.last, "searchApps:Calc", "App search opens the launcher with its query")
        kit.query = ""
        let weatherTile = tile(.weather)
        weatherTile.press(ToolKind.weather.title)
        weatherTile.pump(0.3)
        weatherTile.press(ToolKind.weather.title)
    }

    func testTaskMenuOpensTaskControlsWithSavedLayoutsPreviouslySelected() throws {
        let settings = SettingsHarness(SettingsView(model: model, section: .layouts, purchases: SettingsFakePurchaseStore(), terminate: { _ in })
            .environment(\.studioAccess, .fixed(tier: .full)), width: 960, height: 690)
        defer { settings.close() }
        XCTAssertNotNil(settings.textFields().first { $0.placeholderString == "Name this layout…" })
        var settingsOpened = 0
        model.settingsAction = { settingsOpened += 1; settings.window.orderFront(nil) }
        kit.widgetShapes["tasks"] = "square"
        let host = tile(.tasks)
        defer { host.close() }
        let label = try XCTUnwrap(host.label(prefix: ToolKind.tasks.title + ": "))
        let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        host.contextPick("Open Tasks", on: label)
        XCTAssertEqual(settingsOpened, 0, "A widget command must not reopen the previously selected Settings section")

        func taskField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == "Add a task…" { return field }
            return view.subviews.lazy.compactMap { taskField(in: $0) }.first
        }
        func taskPanel() -> NSWindow? {
            NSApp.windows.first { window in
                window.isVisible && !previous.contains(ObjectIdentifier(window)) && window.contentView.flatMap(taskField(in:)) != nil
            }
        }
        let deadline = Date().addingTimeInterval(1)
        while taskPanel() == nil, Date() < deadline { host.pump(0.02) }
        let panel = try XCTUnwrap(taskPanel(), "The Tasks command should show the actual task editor")
        host.contextPick("Open Tasks", on: label)
        host.pump(0.15)
        XCTAssertTrue(panel.isVisible, "Choosing Open Tasks again should keep the editor open")
        XCTAssertEqual(settingsOpened, 0)
        panel.orderOut(nil)
    }

    func testShapedAndRichTilesOpenAndMenu() {
        populate()
        kit.richWidgets = true
        kit.enabled = ["focus", "tasks", "notes"]
        let rich = tile(.tasks)
        let open = rich.elements().filter { WidgetHost.role($0) == "AXButton" }
        XCTAssertFalse(open.isEmpty)
        if let first = open.first { _ = WidgetHost.axBool(first, "accessibilityPerformPress"); rich.pump(0.3); _ = WidgetHost.axBool(first, "accessibilityPerformPress"); rich.pump() }
        let richSearch = tile(.search)
        if let first = richSearch.elements().first(where: { WidgetHost.role($0) == "AXButton" }) { _ = WidgetHost.axBool(first, "accessibilityPerformPress"); richSearch.pump(0.2) }
        XCTAssertEqual(log.names.last, "searchApps:")

        kit.edge = "Top"
        for (kind, shape) in [(ToolKind.tasks, "circle"), (.search, "pill"), (.weather, "square"), (.github, "square"), (.water, "circle")] {
            kit.widgetShapes[kind.rawValue] = shape
            kit.weatherSnapshot = kind == .weather ? weather() : nil
            let host = tile(kind)
            let label = host.label(prefix: kind.title + ": ")
            XCTAssertNotNil(label, "\(kind): \(host.labels())")
            guard let label else { continue }
            host.press(label); host.pump(0.2); host.press(label)
        }
        kit.widgetShapes["tasks"] = "circle"
        let host = tile(.tasks)
        let label = ToolKind.tasks.title + ": " + "1 to do"
        host.contextPick("Move later", on: label)
        XCTAssertEqual(kit.enabled, ["focus", "notes", "tasks"])
        host.contextPick("Move earlier", on: label)
        XCTAssertEqual(kit.enabled, ["focus", "tasks", "notes"])
        host.contextPick("Square", on: label)
        XCTAssertEqual(kit.widgetShapes["tasks"], "square")
        // Widgets that use a service open that service’s own connection settings.
        var settings = 0
        model.settingsAction = { settings += 1 }
        XCTAssertTrue(ToolKind.spotify.hasConnectionSettings); XCTAssertTrue(ToolKind.claudeCodeUsage.hasConnectionSettings); XCTAssertFalse(ToolKind.tasks.hasConnectionSettings)
        host.contextPick("Remove from Dock", on: label)
        XCTAssertFalse(kit.enabled.contains("tasks"))
        kit.widgetShapes["spotify"] = "square"
        let spotify = tile(.spotify)
        if let spotifyLabel = spotify.label(prefix: ToolKind.spotify.title + ": ") {
            spotify.contextPick("Connection Settings…", on: spotifyLabel)
            XCTAssertEqual(model.connectionSettingsKind, .spotify)
            XCTAssertEqual(settings, 1)
        } else { XCTFail("No Spotify tile: \(spotify.labels())") }
    }

    // MARK: Popover contents per kind
    func testContentsRenderEveryKind() {
        populate()
        kit.weatherSnapshot = weather()
        for kind in ToolKind.allCases where ![.system, .windows, .audio, .spacer, .separator].contains(kind) {
            let host = contents(kind)
            XCTAssertGreaterThan(host.elements().count, 1, "\(kind)")
        }
        // Views with live system readers render once, without interaction.
        for kind in [ToolKind.system, .audio, .windows, .spacer, .separator] { _ = contents(kind) }
    }

    func testSearchContents() {
        kit.query = "Calc"
        let host = contents(.search)
        host.press("Search Applications")
        XCTAssertEqual(log.names, ["searchApps:Calc"], "hosted contents hand off to the launcher")
    }

    func testTasksFocusNotesContents() {
        populate()
        let tasks = contents(.tasks)
        tasks.submit("Plan")
        kit.draftTask = "Review"; tasks.pump()
        tasks.press("Add")
        XCTAssertEqual(kit.tasks.map(\.title), ["Write tests", "Ship", "Plan", "Review"])
        tasks.press("Mark Plan as complete")
        XCTAssertEqual(kit.tasks.filter(\.done).map(\.title), ["Ship", "Plan"])
        tasks.press("Mark Ship as incomplete")
        XCTAssertEqual(kit.tasks.filter(\.done).map(\.title), ["Plan"])
        tasks.press("Remove task Review")
        XCTAssertEqual(kit.tasks.map(\.title), ["Write tests", "Ship", "Plan"])
        tasks.press("Clear completed")
        XCTAssertEqual(kit.tasks.map(\.title), ["Write tests", "Ship"])
        kit.tasks = []; tasks.pump()
        XCTAssertTrue(tasks.has("A little space for what comes next."))

        kit.focusFinished = true
        let focus = contents(.focus)
        XCTAssertTrue(focus.has("Session complete"))
        for minutes in [5, 15, 25, 50] { focus.press("\(minutes)m") }
        XCTAssertEqual(kit.seconds, 50 * 60)
        focus.press("Start"); XCTAssertNotNil(kit.focusEnd)
        XCTAssertTrue(focus.has("Pause"), "\(focus.labels())")
        focus.press("Pause"); XCTAssertNil(kit.focusEnd)
        XCTAssertTrue(focus.has("Resume"))
        focus.press("Reset"); XCTAssertEqual(kit.seconds, 50 * 60)
        _ = contents(.notes)
        let reminders = contents(.reminders)
        reminders.press("Connection settings")
        XCTAssertEqual(model.connectionSettingsKind, .reminders)
    }

    func testShelfShowsARecoverableMissingShortcutAndOpensTheLocatedItem() throws {
        let missing = directory.appendingPathComponent("Draft.txt")
        let chosen = directory.appendingPathComponent("Current draft.txt")
        try Data("saved".utf8).write(to: chosen)
        kit.files = [missing.path]
        var selection: URL?
        kit.chooseShelfReplacement = { lastLocation in
            XCTAssertEqual(lastLocation.standardizedFileURL, missing.standardizedFileURL)
            return selection
        }
        let host = contents(.files)
        host.pump()
        XCTAssertTrue(host.has("Locate Draft.txt"))
        host.press("Locate Draft.txt")
        XCTAssertEqual(kit.files, [missing.path], "Cancelling keeps the old shortcut")
        selection = chosen
        host.press("Locate Draft.txt")
        XCTAssertEqual(kit.files, [chosen.path])
        host.press("Current draft.txt")
        XCTAssertTrue(log.names.contains("open:" + chosen.absoluteString))
        host.press("Remove Current draft.txt from shelf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: chosen.path))
        host.press("Undo removal")
        XCTAssertEqual(kit.files, [chosen.path])
        let corrected = directory.appendingPathComponent("Intended draft.txt")
        try Data("the intended file".utf8).write(to: corrected)
        let neighbor = directory.appendingPathComponent("Second shortcut.txt")
        try Data("second".utf8).write(to: neighbor)
        kit.addFile(neighbor)
        kit.chooseShelfReplacement = { current in
            XCTAssertEqual(current.standardizedFileURL, chosen.standardizedFileURL)
            return corrected
        }
        XCTAssertTrue(widgetsWait { host.has("Quick Look Current draft.txt") })
        XCTAssertTrue(host.contextPick("Choose another item…", on: "Current draft.txt"))
        XCTAssertEqual(kit.files, [corrected.path, neighbor.path])
        host.press("Intended draft.txt")
        XCTAssertTrue(log.names.contains("open:" + corrected.absoluteString))
    }

    func testFilesContents() throws {
        let file = directory.appendingPathComponent("report.txt"); try Data("x".utf8).write(to: file)
        let dropped = directory.appendingPathComponent("dropped.txt"); try Data("y".utf8).write(to: dropped)
        kit.files = [file.path]
        let host = contents(.files)
        host.press("report.txt")
        host.press("Reveal report.txt in Finder")
        host.press("Add files…"); host.press("Downloads")
        XCTAssertTrue(model.canAccess(.files))
        let dropPoint = try XCTUnwrap(host.center(of: "Drop files here to keep shortcuts handy."))
        XCTAssertTrue(host.drop([dropped], at: dropPoint))
        // An existing /private/var URL from Finder can be published as /var by Foundation.
        // Assert the actual item the user can open and remove.
        let target = dropped.standardizedFileURL
        XCTAssertTrue(widgetsWait { kit.files.contains { URL(fileURLWithPath: $0).standardizedFileURL == target } })
        host.press("dropped.txt")
        guard case .open(let opened)? = log.effects.last else { return XCTFail("The dropped shortcut must open its file") }
        XCTAssertEqual(opened.standardizedFileURL, target)
        host.press("Remove dropped.txt from shelf")
        XCTAssertEqual(kit.files, [file.path])
        XCTAssertEqual(try Data(contentsOf: dropped), Data("y".utf8))
        host.press("Remove report.txt from shelf")
        XCTAssertFalse(kit.files.contains(file.path))
        XCTAssertEqual(Array(log.names.prefix(4)), ["open:" + file.absoluteString, "reveal:" + file.path, "addFiles", "open:" + FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").absoluteString])
    }

    func testQuickLookUsesTheCurrentShelfFileWithoutOpeningIt() throws {
        struct Rows: View {
            @ObservedObject var kit: Toolkit
            @Binding var previewURL: URL?
            let inNotch: Bool
            var body: some View {
                VStack {
                    ForEach(kit.files, id: \.self) { key in
                        ShelfShortcutRow(kit: kit, key: key, previewURL: $previewURL, inNotch: inNotch)
                    }
                }
            }
        }
        for inNotch in [false, true] {
            let folder = directory.appendingPathComponent(inNotch ? "Notch" : "Dock", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let original = folder.appendingPathComponent("A draft.txt")
            let renamed = folder.appendingPathComponent("Final draft.txt")
            try Data("A disposable preview.".utf8).write(to: original)
            kit.addFile(original)
            let key = try XCTUnwrap(kit.files.first)
            var preview: URL?
            let selection = Binding<URL?>(get: { preview }, set: { preview = $0 })
            let row = ShelfShortcutRow(kit: kit, key: key, previewURL: selection, inNotch: inNotch)
            let host = WidgetHost(Rows(kit: kit, previewURL: selection, inNotch: inNotch)
                .environment(\.widgetEffects, log.handler), width: 310, height: 84)
            defer { host.close() }
            XCTAssertTrue(widgetsWait { host.has("Quick Look A draft.txt") })
            try FileManager.default.moveItem(at: original, to: renamed)
            host.press("Quick Look A draft.txt")
            XCTAssertEqual(preview?.standardizedFileURL, renamed.standardizedFileURL)
            XCTAssertTrue(log.effects.isEmpty, "Quick Look should not launch the original file's app")
            XCTAssertEqual(kit.files, [key])
            XCTAssertTrue(row.dragItem().canLoadObject(ofClass: NSURL.self))
            preview = nil // Quick Look clears the binding when its panel closes.
            try FileManager.default.moveItem(at: renamed, to: original)
            host.press("Quick Look Final draft.txt")
            XCTAssertEqual(preview?.standardizedFileURL, original.standardizedFileURL)
            let movedOut = folder.appendingPathComponent("unavailable.txt")
            try FileManager.default.removeItem(at: original)
            host.press("Quick Look A draft.txt")
            XCTAssertNil(preview, "Do not present an old URL if the file was removed")
            XCTAssertTrue(widgetsWait { host.has("Locate A draft.txt") })
            XCTAssertTrue(row.dragItem().registeredTypeIdentifiers.isEmpty)
            try Data("Reconnected preview.".utf8).write(to: movedOut)
            kit.chooseShelfReplacement = { _ in movedOut }
            host.press("Locate A draft.txt")
            XCTAssertTrue(widgetsWait { host.has("Quick Look unavailable.txt") })
            host.press("Quick Look unavailable.txt")
            XCTAssertEqual(preview?.standardizedFileURL, movedOut.standardizedFileURL)
            try Data("A different file at the same path.".utf8).write(to: movedOut, options: .atomic)
            if inNotch {
                host.press("Quick Look unavailable.txt")
                XCTAssertNil(preview)
            } else {
                host.press("Reveal unavailable.txt in Finder")
            }
            XCTAssertTrue(host.has("File changed. Locate it to reconnect."))
            host.press("unavailable.txt")
            XCTAssertTrue(log.effects.isEmpty, "Neither opening nor revealing should hand off the new file")
            kit.chooseShelfReplacement = { lastLocation in
                XCTAssertEqual(lastLocation.standardizedFileURL, movedOut.standardizedFileURL)
                return lastLocation
            }
            host.press("Locate unavailable.txt")
            XCTAssertTrue(widgetsWait { host.has("Quick Look unavailable.txt") })
            host.press("Quick Look unavailable.txt")
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(preview)), Data("A different file at the same path.".utf8))
            kit.files = []
        }
    }

    func testFocusedFilePreviewsWithSpaceAndOpensWithReturn() throws {
        let document = directory.appendingPathComponent("Keyboard.txt")
        try Data("Preview by keyboard.".utf8).write(to: document)
        kit.addFile(document)
        var preview: URL?
        let selection = Binding<URL?>(get: { preview }, set: { preview = $0 })
        let row = ShelfShortcutRow(kit: kit, key: kit.files[0], previewURL: selection)
            .environment(\.widgetEffects, log.handler)
        let view = NSHostingView(rootView: row)
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 310, height: 84),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        window.recalculateKeyViewLoop()
        window.makeFirstResponder(view)
        window.selectNextKeyView(nil)
        func send(_ code: UInt16, _ character: String, modifiers: NSEvent.ModifierFlags = []) throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        try send(49, " ", modifiers: .shift)
        XCTAssertNil(preview)
        try send(49, " ")
        XCTAssertEqual(preview?.standardizedFileURL, document.standardizedFileURL)
        XCTAssertTrue(log.effects.isEmpty)
        preview = nil
        try send(36, "\r")
        XCTAssertNil(preview)
        guard case .open(let url)? = log.effects.last else { return XCTFail("Return should open the focused file") }
        XCTAssertEqual(url.standardizedFileURL, document.standardizedFileURL)
    }

    func testVisibleShelfRefreshesAfterFinderChangesAndOffersOnlyAvailableDrags() throws {
        let file = directory.appendingPathComponent("Reconnected.txt")
        kit.files = [file.path]
        let row = ShelfShortcutRow(kit: kit, key: file.path, previewURL: .constant(nil))
        let host = contents(.files)
        XCTAssertTrue(widgetsWait { host.has("Locate Reconnected.txt") })
        XCTAssertTrue(row.dragItem().registeredTypeIdentifiers.isEmpty)

        try Data("available".utf8).write(to: file)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        XCTAssertTrue(widgetsWait { host.has("Reveal Reconnected.txt in Finder") })
        XCTAssertTrue(row.dragItem().canLoadObject(ofClass: NSURL.self))

        try FileManager.default.removeItem(at: file)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        XCTAssertTrue(widgetsWait { host.has("Locate Reconnected.txt") })
        try Data("available again".utf8).write(to: file)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(widgetsWait { host.has("File changed. Locate it to reconnect.") })
        XCTAssertTrue(row.dragItem().registeredTypeIdentifiers.isEmpty)
        kit.chooseShelfReplacement = { $0 }
        host.press("Locate Reconnected.txt")
        XCTAssertTrue(widgetsWait { host.has("Reveal Reconnected.txt in Finder") })
    }

    func testWeatherControlsReflectTheAvailableProvider() {
        kit.weatherFetch = nil
        kit.weatherCity = "Cupertino"
        let controls = WidgetHost(ToolTileContents(kind: .weather, model: model, kit: kit, interaction: TileInteraction()))
        defer { controls.close() }
        XCTAssertEqual(controls.has("Get weather"), AppleWeatherClient.hasEntitlement)
        XCTAssertEqual(controls.has(AppleWeatherClient.unavailableMessage), !AppleWeatherClient.hasEntitlement)
        XCTAssertEqual(controls.has("Install a version of DockGrove with Apple Weather enabled to see forecasts."), !AppleWeatherClient.hasEntitlement)
        XCTAssertFalse(kit.weatherLoading)
        let compact = WidgetHost(RichWidgetCard(kind: .weather, model: model, kit: kit, open: {}), width: 180, height: 85)
        defer { compact.close() }
        if !AppleWeatherClient.hasEntitlement {
            XCTAssertTrue(compact.has(AppleWeatherClient.unavailableMessage))
            XCTAssertEqual(ToolTile(kind: .weather, model: model, kit: kit).caption, "Unavailable")
        }
    }

    func testNativeGalleryDrawsItsOfflineSampleForecast() {
        kit.weatherFetch = nil
        prepareNativeGalleryWeather(kit)
        XCTAssertNil(kit.weatherFetch)
        XCTAssertEqual(kit.weatherSnapshot?.temperature, Measurement(value: 26, unit: UnitTemperature.celsius))
        let sample = card(.weather)
        XCTAssertTrue(sample.contains("26°C"), sample.labels().description)
        XCTAssertTrue(sample.contains("Sample forecast"))
        XCTAssertFalse(sample.has(AppleWeatherClient.unavailableMessage))
        sample.close()

        kit.weatherCity = ""
        XCTAssertNil(kit.weatherSnapshot)
        let ordinary = card(.weather)
        defer { ordinary.close() }
        XCTAssertFalse(ordinary.contains("Sample forecast"))
        XCTAssertEqual(ordinary.has(AppleWeatherClient.unavailableMessage), !AppleWeatherClient.hasEntitlement)
    }

    func testClipboardAndWeatherContents() {
        populate()
        let clip = contents(.clipboard)
        clip.press("copied text")
        clip.press("Clear history")
        XCTAssertTrue(kit.clipboard.isEmpty)
        XCTAssertEqual(log.names, ["copy:copied text"])
        let weather = contents(.weather)
        weather.submit("Porto")
        weather.press("Get weather")
        XCTAssertEqual(Array(log.names.suffix(2)), ["fetchWeather", "fetchWeather"])
        kit.weatherLoading = true; weather.pump()
        XCTAssertTrue(weather.has("Loading…"))
    }

    // MARK: Rich cards
    func card(_ kind: ToolKind, scheme: ColorScheme = .light) -> WidgetHost {
        WidgetHost(RichWidgetCard(kind: kind, model: model, kit: kit, open: {}).environment(\.widgetEffects, log.handler), width: 236, height: 80, scheme: scheme)
    }
    func event(_ title: String, allDay: Bool) -> EKEvent {
        let event = EKEvent(eventStore: EKEventStore())
        event.title = title; event.startDate = Date().addingTimeInterval(3600); event.endDate = Date().addingTimeInterval(7200); event.isAllDay = allDay
        return event
    }
    func testCalendarCardDatesFutureAndOngoingEvents() throws {
        func spokenButton(in host: WidgetHost, containing title: String) throws -> String {
            let buttons = host.elements().filter { WidgetHost.role($0) == "AXButton" }
            let names = buttons.flatMap { button in
                [WidgetHost.ax(button, "accessibilityLabel") as String?,
                 WidgetHost.ax(button, "accessibilityTitle") as String?].compactMap { $0 }
            }
            return try XCTUnwrap(names.first { $0.contains(title) }, "Calendar buttons: \(host.labels())")
        }
        let access = IntegrationsEventAccess()
        let fixture = access.calendar("Test calendar")
        let today = Date()
        let later = Calendar.current.date(byAdding: .day, value: 4, to: today)!
        let timed = access.event("Design review", start: later, calendar: fixture)
        kit.calendar.events = [timed]
        let panel = card(.calendar)
        let spokenDate = Date.FormatStyle().weekday(.wide).month(.wide).day()
        let upcoming = try spokenButton(in: panel, containing: "Design review")
        XCTAssertTrue(upcoming.contains(later.formatted(spokenDate)), upcoming)
        XCTAssertTrue(upcoming.contains(later.formatted(date: .omitted, time: .shortened)), upcoming)
        XCTAssertFalse(upcoming.contains(today.formatted(spokenDate)), upcoming)

        let ongoing = access.event(nil, start: today.addingTimeInterval(-1800), calendar: fixture)
        kit.calendar.events = [ongoing]
        panel.pump()
        let current = try spokenButton(in: panel, containing: "Untitled event")
        XCTAssertTrue(current.contains("In progress"), current)
        XCTAssertTrue(current.contains(today.formatted(spokenDate)), current)
        XCTAssertFalse(current.contains(later.formatted(spokenDate)), current)
        XCTAssertFalse(panel.contains("Design review"))
        let holiday = access.event("Holiday", start: later, allDay: true, calendar: fixture)
        kit.googleCalendar.events = [holiday]
        let google = card(.googleCalendar)
        let allDay = try spokenButton(in: google, containing: "Holiday")
        XCTAssertTrue(allDay.contains("All day"), allDay)
        XCTAssertTrue(allDay.contains(holiday.startDate.formatted(spokenDate)), allDay)
    }

    func testCalendarCardDistinguishesAnEmptyWeekFromSetupAndRevokedAccess() {
        let access = IntegrationsEventAccess()
        let widget = CalendarWidget(store: defaults, access: access)
        let panel = WidgetHost(CalendarDockFace(calendar: widget, title: "Calendar", color: .blue))
        XCTAssertTrue(panel.has("Connect your calendars"))
        widget.connect()
        XCTAssertTrue(IntegrationsUI.wait { !widget.loading })
        panel.pump()
        XCTAssertTrue(panel.has("Add a calendar account"))
        XCTAssertFalse(panel.has("Nothing upcoming"))

        access.calendars = [access.calendar("Work")]
        widget.refreshIfAuthorized()
        panel.pump()
        XCTAssertTrue(panel.has("Nothing upcoming"))
        XCTAssertTrue(panel.has("Next seven days"))
        widget.selected = ["calendar-no-longer-available"]
        panel.pump()
        XCTAssertTrue(panel.has("Choose another calendar"))
        XCTAssertFalse(panel.has("Nothing upcoming"))

        access.authorized = false
        widget.refreshIfAuthorized()
        panel.pump()
        XCTAssertTrue(panel.has("Reconnect your calendar"))
        XCTAssertFalse(panel.has("Nothing upcoming"))
    }
    func testClaudeCardsShowEveryLimitWindow() {
        let soon = Date().addingTimeInterval(600)
        XCTAssertEqual(["5-hour window", "Weekly · all models", "Weekly · Fable", "Other"].map { LocalAIWindow(name: $0, used: 1, resets: nil).shortName }, ["5h", "Week", "Fable", "Other"])
        kit.anthropicUsage.snapshot = nil
        kit.claudeCodeUsage.report = LocalAIReport(provider: "claude", observed: Date(), windows: [LocalAIWindow(name: "5-hour window", used: 90, resets: soon), LocalAIWindow(name: "Weekly · all models", used: 30, resets: soon), LocalAIWindow(name: "Weekly · Fable", used: 14, resets: soon)], models: [], sessionCost: nil)
        for kind: ToolKind in [.claudeCodeUsage, .anthropicUsage] { _ = card(kind) }
        // Without an Admin API key the Claude API detail is the plan's limits too.
        let detail = SettingsHarness(ToolTileContents(kind: .anthropicUsage, model: model, kit: kit, interaction: TileInteraction()), width: 400, height: 500)
        detail.close()
        // No session window reported, and an older report.
        kit.claudeCodeUsage.report = LocalAIReport(provider: "claude", observed: Date().addingTimeInterval(-4000), windows: [LocalAIWindow(name: "Weekly · all models", used: 30, resets: soon)], models: [], sessionCost: nil)
        _ = card(.anthropicUsage)
        kit.claudeCodeUsage.stop()
    }
    func testRichCardsEveryKindEmpty() {
        kit.clipboardEnabled = false
        for kind in ToolKind.allCases { _ = card(kind) }
        for kind in ToolKind.allCases { _ = card(kind, scheme: .dark) }
    }
    func testRichCardsPopulatedAndControls() throws {
        populate()
        kit.focusFinished = true
        kit.utilities.waterDue = true
        kit.weatherSnapshot = weather(); kit.weatherText = "21°"
        kit.monitor.available = true; kit.monitor.cpu = 42; kit.monitor.history = [1, 5, 3]
        let calendarEvents = [event("Standup", allDay: false)]
        kit.calendar.events = calendarEvents; kit.calendar.connected = true
        kit.googleCalendar.events = [event("Holiday", allDay: true)]
        kit.groups.groups = [AppGroup(name: "Work", paths: [finder])]
        let snapshot = try widgetsGitHubSnapshot(run: true, warning: nil)
        kit.github.snapshot = snapshot
        kit.claudeCodeUsage.report = LocalAIReport(provider: "claude", observed: Date(), windows: [LocalAIWindow(name: "5h", used: 25, resets: Date().addingTimeInterval(600))], models: [], sessionCost: nil)
        kit.geminiUsage.report = LocalAIReport(provider: "gemini", observed: Date().addingTimeInterval(-4000), windows: [], models: [LocalAIModel(name: "g", total: 1200, input: 1000, output: 200, cached: 0, requests: 2)], sessionCost: nil)
        kit.openaiUsage.snapshot = AIUsageSnapshot(totals: [12345], start: Date(), end: Date())
        kit.currency.report = ExchangeRate(date: "2026-10-30", base: "USD", quote: "EUR", rate: 0.9)
        kit.voiceMemo.recording = true; kit.voiceMemo.elapsed = 75
        kit.spotify.track = TrackSnapshot(title: "Song", artist: "", playing: true)
        kit.spotify.connected = true
        kit.spotify.artwork = NSImage(data: widgetsPNG())
        kit.appleMusic.track = TrackSnapshot(title: "Tune", artist: "", playing: false)
        kit.appleMusic.connected = true
        for kind in ToolKind.allCases { _ = card(kind) }
        // Claude report without an active window, and fresh Gemini report.
        kit.claudeCodeUsage.report = LocalAIReport(provider: "claude", observed: Date().addingTimeInterval(-4000), windows: [], models: [], sessionCost: nil)
        kit.geminiUsage.report = LocalAIReport(provider: "gemini", observed: Date(), windows: [], models: [], sessionCost: nil)
        _ = card(.claudeCodeUsage); _ = card(.geminiUsage)
        kit.claudeCodeUsage.report = LocalAIReport(provider: "claude", observed: Date().addingTimeInterval(-4000), windows: [LocalAIWindow(name: "Weekly · Fable", used: 85, resets: nil, resetText: "soon")], models: [], sessionCost: nil)
        _ = card(.claudeCodeUsage)
        kit.claudeCodeUsage.report = LocalAIReport(provider: "claude", observed: Date(), windows: [], models: [], sessionCost: nil)
        _ = card(.claudeCodeUsage)
        kit.calendar.events = []; _ = card(.calendar)
        kit.calendar.connected = false; _ = card(.calendar)
        kit.weatherSnapshot = nil; kit.weatherCity = "Oslo"; _ = card(.weather)
        kit.weatherCity = ""; _ = card(.weather)
        kit.appleMusic.track = TrackSnapshot(title: "Tune", artist: "Band", playing: true); _ = card(.appleMusic)
        kit.spotify.track = TrackSnapshot(title: "Song", artist: "", playing: false); _ = card(.music)
        model.albumColors = false; _ = card(.spotify)
        kit.groups.groups = []; model.apps = [DockApp(url: URL(fileURLWithPath: finder))]; _ = card(.appGroups)

        kit.spotify.connected = true; kit.appleMusic.connected = true
        kit.appleMusic.track = TrackSnapshot(title: "Tune", artist: "Band", playing: true)
        let music = card(.spotify)
        music.press("Play music")
        let apple = card(.appleMusic)
        apple.press("Pause music")
        XCTAssertEqual(log.names, ["music:play", "music:pause"])
        kit.focusEnd = nil
        let focus = card(.focus)
        focus.press("Start focus"); XCTAssertNotNil(kit.focusEnd)
        focus.press("Pause focus"); XCTAssertNil(kit.focusEnd)
        let stopwatch = card(.stopwatch)
        stopwatch.press("Start or pause stopwatch"); XCTAssertNotNil(kit.utilities.stopwatchStart)
        stopwatch.press("Start or pause stopwatch"); XCTAssertNil(kit.utilities.stopwatchStart)
        let water = card(.water)
        water.press("Log a glass of water"); XCTAssertEqual(kit.utilities.water, 1)
    }
}
