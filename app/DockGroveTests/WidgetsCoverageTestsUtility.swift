import XCTest
import SwiftUI
import AppKit
import AVKit
import EventKit
import UniformTypeIdentifiers
@testable import DockGrove

final class WidgetsUntitledReminder: EKReminder {
    override var title: String! { get { nil } set {} }
}

@MainActor final class WidgetsCoverageUtilityTests: XCTestCase {
    var defaults: UserDefaults!
    var utility: Utilities!
    var log: WidgetEffectLog!
    var folder: URL!

    override func setUp() async throws {
        defaults = widgetDefaults()
        utility = Utilities(store: defaults)
        widgetsIsolate(utility)
        log = WidgetEffectLog()
        folder = try widgetsTempDir("WidgetsUtility")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Tool.app"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folder.appendingPathComponent("note.txt"))
        utility.folder = folder
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func view(_ kind: ToolKind, setup: Bool = true) -> WidgetHost {
        WidgetHost(UtilityView(kind: kind, utility: utility).environment(\.widgetEffects, log.handler).environment(\.connectionSetupAllowed, setup))
    }

    func testBookmarksAddValidateAndRemove() {
        let host = view(.bookmarks)
        host.press("Add bookmark")
        XCTAssertTrue(utility.bookmarks.isEmpty)
        host.type("Example", field: 0); host.type("ftp://nope", field: 1)
        host.press("Add bookmark")
        XCTAssertNotNil(utility.status)
        XCTAssertTrue(host.has(utility.status!))
        host.type("example.com", field: 1)
        host.press("Add bookmark")
        XCTAssertEqual(utility.bookmarks.map(\.title), ["Example"])
        utility.bookmarks.append(Bookmark(title: "Broken", address: "not a url"))
        host.pump()
        XCTAssertTrue(host.has("Example"))
        host.press("Remove", index: 1)
        host.press("Remove")
        XCTAssertTrue(utility.bookmarks.isEmpty)
    }

    func testFoldersNavigateOpenRevealAndChoose() async throws {
        let host = view(.folders)
        let ready = await IntegrationsUI.settle { !self.utility.folderLoading && !self.utility.sortedFolderItems.isEmpty }
        XCTAssertTrue(ready)
        host.pump()
        XCTAssertEqual(Set(utility.sortedFolderItems.map(\.lastPathComponent)), ["Nested", "Tool.app", "note.txt"])
        host.press("note.txt")
        XCTAssertEqual(log.names.last, "open:" + folder.appendingPathComponent("note.txt").absoluteString)
        host.press("Tool.app")
        XCTAssertTrue(log.names.last?.hasSuffix("Tool.app/") == true)
        host.contextPick("Show in Finder", on: "note.txt")
        XCTAssertTrue(log.names.contains("reveal:" + folder.appendingPathComponent("note.txt").path))
        host.press("Nested")
        XCTAssertEqual(utility.folder.lastPathComponent, "Nested")
        host.press("Up")
        XCTAssertEqual(utility.folder.standardizedFileURL.path, folder.standardizedFileURL.path)
        host.press("Newest")
        XCTAssertEqual(utility.folderSort, "Newest")
        host.press("Choose…"); host.press("Downloads"); host.press("Refresh")
        XCTAssertTrue(log.names.contains("chooseFolder"))
        XCTAssertTrue(log.names.contains { $0.hasPrefix("browse:") && $0.hasSuffix("/Downloads") })
    }

    func testTrashDropAcceptsFilesAndReportsPartialFailure() async throws {
        let a = folder.appendingPathComponent("note.txt")
        let b = folder.appendingPathComponent("Nested")
        let appTile = NSItemProvider()
        appTile.registerDataRepresentation(forTypeIdentifier: UTType.dockStudioItem.identifier, visibility: .all) { done in
            done(Data(), nil)
            return nil
        }
        let files = [a, b, a].map { NSItemProvider(object: $0 as NSURL) }
        let completed = expectation(description: "Trash receives the real file URLs once")
        XCTAssertFalse(DockTrashButton.receiveFiles([appTile] + files, recycle: { _, _ in XCTFail("A Dock tile cannot trash its source") }, report: { _ in XCTFail() }))
        XCTAssertTrue(DockTrashButton.receiveFiles(files, recycle: { urls, done in
            XCTAssertEqual(urls.map { $0.resolvingSymlinksInPath().path }, [a, b].map { $0.resolvingSymlinksInPath().path })
            done([a: URL(fileURLWithPath: "/mock-trash/note.txt")], nil)
        }, report: { message in
            XCTAssertEqual(message, "1 of 2 items remain in their original locations.")
            completed.fulfill()
        }))
        await fulfillment(of: [completed], timeout: 5)
    }

    func testTrashOpensTheFinderFolderAndReportsMissingOrDeniedFiles() async throws {
        let effects = DockSystemEffect.handler
        var opened: URL?
        DockSystemEffect.handler = { if case .open(let url) = $0 { opened = url } }
        defer { DockSystemEffect.handler = effects }
        let host = WidgetHost(DockTrashButton(accent: .blue))
        host.press("Trash")
        host.close()
        XCTAssertEqual(opened, FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true))

        let missing = folder.appendingPathComponent("Moved elsewhere.txt")
        let missingResult = expectation(description: "Missing file drop shows the unavailable message")
        XCTAssertTrue(DockTrashButton.receiveFiles([NSItemProvider(object: missing as NSURL)], recycle: { _, _ in
            XCTFail("Unavailable files must not be recycled")
        }, report: { message in
            XCTAssertEqual(message, "Those items are no longer available.")
            missingResult.fulfill()
        }))

        let existing = folder.appendingPathComponent("note.txt")
        let local = try XCTUnwrap(URL(string: "file://localhost" + existing.path))
        let remote = try XCTUnwrap(URL(string: "file://example.invalid" + existing.path))
        XCTAssertEqual(FileDropIntake.existingURLs([remote, local, existing]), [local.standardizedFileURL])
        let denied = CocoaError(.fileWriteNoPermission)
        let deniedResult = expectation(description: "Finder's error is shown to the user")
        XCTAssertTrue(DockTrashButton.receiveFiles([NSItemProvider(object: existing as NSURL)], recycle: { _, done in
            done([:], denied)
        }, report: { message in
            XCTAssertEqual(message, denied.localizedDescription)
            deniedResult.fulfill()
        }))
        await fulfillment(of: [missingResult, deniedResult], timeout: 5)
    }

    func testDesktopMediaLoadsLocalPhotoAndVideoPreviews() async throws {
        let photo = folder.appendingPathComponent("Fixture photo.png")
        try widgetsPNG().write(to: photo)
        let video = folder.appendingPathComponent("Fixture video.mp4")
        let videoFixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "companion-room", withExtension: "mp4"))
        try FileManager.default.copyItem(at: videoFixture, to: video)
        for (kind, url) in [(DesktopWidgetKind.photo, photo), (.video, video)] {
            var widget = DesktopWidget(kind: kind, corner: .topLeft)
            widget.fileName = kind == .video ? url.lastPathComponent : nil
            widget.title = kind == .video ? "My video" : nil
            widget.mediaBookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            XCTAssertEqual(widget.mediaURL?.standardizedFileURL.path, url.standardizedFileURL.path)
            let host = WidgetHost(DesktopWidgetCard(widget: widget), width: 230, height: 184)
            let label = widget.fileName ?? kind.rawValue
            let ready = await IntegrationsUI.settle { host.contains(label) }
            XCTAssertTrue(ready, "Local \(kind.rawValue) artwork should be displayed. \(host.labels())")
            if kind == .video { XCTAssertTrue(host.has("My video")) }
            XCTAssertFalse(host.has("Media unavailable"))
            host.close()
        }

        let unreadable = folder.appendingPathComponent("Corrupt photo.png")
        try Data("Invalid image data".utf8).write(to: unreadable)
        var widget = DesktopWidget(kind: .photo, corner: .topLeft)
        widget.mediaBookmark = try unreadable.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let badPreview = WidgetHost(DesktopWidgetCard(widget: widget), width: 230, height: 184)
        defer { badPreview.close() }
        let unavailable = await IntegrationsUI.settle { badPreview.has("Media unavailable") }
        XCTAssertTrue(unavailable)
    }

    func testDesktopVideoIsMutedAndStopsWhenItsCardCloses() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "companion-room", withExtension: "mp4"))
        var widget = DesktopWidget(kind: .video, corner: .topLeft)
        widget.mediaBookmark = try file.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        widget.playsVideo = true
        let host = WidgetHost(DesktopWidgetCard(widget: widget, desktop: true)
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false }, width: 230, height: 184)
        defer { host.close() }

        func playerLayer(in view: NSView) -> AVPlayerLayer? {
            (view.layer as? AVPlayerLayer) ?? view.subviews.lazy.compactMap { playerLayer(in: $0) }.first
        }
        let layer = try XCTUnwrap(playerLayer(in: host.host))
        let player = try XCTUnwrap(layer.player)
        XCTAssertTrue(player.isMuted)
        XCTAssertEqual(layer.videoGravity, .resizeAspectFill)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: host.window)
        host.close()
        XCTAssertEqual(player.rate, 0)

        let reducedMotionHost = WidgetHost(DesktopWidgetCard(widget: widget, desktop: true)
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = true }, width: 230, height: 184)
        defer { reducedMotionHost.close() }
        XCTAssertNil(playerLayer(in: reducedMotionHost.host))
    }

    func testDesktopInformationCardsRenderTheirSavedContent() throws {
        let cases: [(DesktopWidgetKind, String)] = [(.battery, "Laptop power"), (.clock, "New York"), (.notes, "Today"), (.storage, "Mac storage")]
        for (kind, title) in cases {
            var widget = DesktopWidget(kind: kind, corner: .topLeft)
            widget.title = title
            widget.note = "Finish the desktop layout"
            widget.clockTimeZone = "America/New_York"
            widget.surface = .dark
            widget.opacity = 0.8
            let restored = try JSONDecoder().decode(DesktopWidget.self, from: JSONEncoder().encode(widget))
            XCTAssertEqual(restored, widget)
            let host = WidgetHost(DesktopWidgetCard(widget: restored), width: 230, height: 184)
            XCTAssertTrue(host.has(title), host.labels().joined(separator: "\n"))
            if kind == .notes { XCTAssertTrue(host.has("Finish the desktop layout")) }
            host.close()
        }
    }

    func testDesktopPowerAndStorageReportUnavailableAndPluggedInStates() {
        let battery = DesktopWidget(kind: .battery, corner: .topLeft)
        for (reading, label) in [(DesktopWidgetCard.BatteryReading?.none, "No internal battery"),
                                 (.init(percent: 36, charging: false, onAC: false), "Battery power"),
                                 (.init(percent: 75, charging: true, onAC: true), "Charging"),
                                 (.init(percent: 100, charging: false, onAC: true), "Power adapter")] {
            let host = WidgetHost(DesktopWidgetCard(widget: battery, readBattery: { reading }), width: 230, height: 184)
            XCTAssertTrue(host.has(label), host.labels().joined(separator: "\n"))
            host.close()
        }
        let storage = DesktopWidget(kind: .storage, corner: .topRight)
        let host = WidgetHost(DesktopWidgetCard(widget: storage, readAvailableStorage: { nil }), width: 230, height: 184)
        defer { host.close() }
        XCTAssertTrue(host.has("Storage unavailable"))
    }

    func testDesktopCalendarTitleAndDefaultNoteAndClockContent() {
        let cases: [(DesktopWidgetKind, String)] = [(.calendar, "Work calendar"), (.notes, "Add a note in Widget Settings"),
                                                   (.clock, "Clock"), (.countdown, "Choose a target date")]
        for (kind, expected) in cases {
            var widget = DesktopWidget(kind: kind, corner: .topLeft)
            if kind == .calendar { widget.title = expected }
            let host = WidgetHost(DesktopWidgetCard(widget: widget), width: 230, height: 184)
            XCTAssertTrue(host.has(expected), host.labels().joined(separator: "\n"))
            host.close()
        }
    }

    func testFolderSearchStaysResponsiveDuringAnInitialScan() async throws {
        let started = expectation(description: "The private folder is being read")
        let release = DispatchSemaphore(value: 0)
        let read = utility.readFolder
        utility.readFolder = { directory in
            started.fulfill()
            _ = release.wait(timeout: .now() + 5)
            return try read(directory)
        }
        let panel = view(.folders)
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(utility.folderLoading)
        XCTAssertTrue(panel.has("Loading folder"))
        panel.type("note")
        XCTAssertEqual(utility.folderQuery, "note")
        panel.press("Refresh")
        panel.press("Refresh")
        XCTAssertTrue(utility.folderLoading)
        XCTAssertEqual(utility.folderQuery, "note")
        release.signal()
        let loaded = await IntegrationsUI.settle { !self.utility.folderLoading }
        XCTAssertTrue(loaded)
        panel.pump()
        XCTAssertEqual(utility.sortedFolderItems.map(\.lastPathComponent), ["note.txt"])
        panel.press("note.txt")
        XCTAssertEqual(log.names.last, "open:" + folder.appendingPathComponent("note.txt").absoluteString)

        utility.readFolder = read
        await utility.loadFolder(folder.appendingPathComponent("Unavailable")).value
        panel.pump()
        XCTAssertTrue(panel.has(try XCTUnwrap(utility.folderError)))
        XCTAssertFalse(panel.has("Loading folder"))
    }

    func testStopwatchKeepsTenthsWithinTheCurrentMinute() {
        XCTAssertEqual(Utilities.stopwatchText(59.99), "00:59.9")
        XCTAssertEqual(Utilities.stopwatchText(60.00), "01:00.0")
        XCTAssertEqual(Utilities.stopwatchText(3600.125), "60:00.1")
    }

    func testStopwatchStartLapPauseReset() {
        let host = view(.stopwatch)
        host.press("Start")
        XCTAssertNotNil(utility.stopwatchStart)
        host.press("Lap"); host.press("Lap")
        XCTAssertEqual(utility.laps.count, 2)
        XCTAssertTrue(host.has("Lap 2"))
        host.press("Pause")
        XCTAssertNil(utility.stopwatchStart)
        host.press("Reset")
        XCTAssertTrue(utility.laps.isEmpty)
    }

    func testWaterDrinkAndReminder() {
        utility.waterDue = true
        let host = view(.water)
        XCTAssertTrue(host.has("Time for a water break"))
        host.press("Drank a glass"); host.press("Drank a glass"); host.press("−1")
        XCTAssertEqual(utility.water, 1)
        XCTAssertFalse(utility.waterDue)
    }

    func testHabitsAddToggleRemove() {
        let host = view(.habits)
        host.press("Add")
        XCTAssertTrue(utility.habits.isEmpty)
        host.type("Stretch"); host.press("Add")
        XCTAssertEqual(utility.habits.map(\.title), ["Stretch"])
        host.press("Mark done today")
        XCTAssertEqual(utility.habits[0].completedDays.count, 1)
        XCTAssertTrue(host.has("1 recorded days"))
        host.press("Remove")
        XCTAssertTrue(utility.habits.isEmpty)
    }

    func testProgressClocksAndDefault() {
        let progress = view(.progress)
        XCTAssertTrue(progress.has("Day") && progress.has("Year"))
        let clocks = view(.clocks)
        XCTAssertTrue(clocks.has("America/New York"))
        clocks.press("Add clock")
        XCTAssertTrue(utility.zones.contains("America/Los_Angeles"))
        clocks.press("Remove")
        XCTAssertFalse(utility.zones.contains("America/New_York"))
        clocks.choose("Europe/Paris", in: "America/Los_Angeles")
        clocks.press("Add clock")
        XCTAssertTrue(utility.zones.contains("Europe/Paris"))
        utility.status = "Status line"
        let empty = view(.pet)
        XCTAssertTrue(empty.has("Status line"))
    }

    func testUnitConverterUsesTheMacsNumberFormat() {
        let french = Locale(identifier: "fr_FR")
        let host = WidgetHost(UtilityView(kind: .converter, utility: utility).environment(\.locale, french))
        host.type("2,5")
        XCTAssertTrue(host.contains("8,202099738 ft"), "\(host.labels())")
        XCTAssertEqual(localizedAmount("١٫٥", locale: Locale(identifier: "ar_EG")), 1.5)
        XCTAssertEqual(localizedAmount(" 1,234.50 ", locale: Locale(identifier: "en_US")), 1234.5)
        XCTAssertEqual(localizedAmount("-1.25", locale: french), -1.25)
        for invalid in ["", "1,2,3", "12 km", "NaN", "1e309"] {
            XCTAssertNil(localizedAmount(invalid, locale: french), invalid)
        }
    }

    func testUnitConversionKeepsRepresentableLargeValues() throws {
        XCTAssertEqual(UnitConversion.convert(1e308, from: "°F", to: "°F", category: .temperature), 1e308)
        let celsius = try XCTUnwrap(UnitConversion.convert(1e308, from: "°F", to: "°C", category: .temperature))
        XCTAssertEqual(celsius / 1e308, 5.0 / 9, accuracy: 1e-12)
        let miles = try XCTUnwrap(UnitConversion.convert(1e307, from: "km", to: "mi", category: .length))
        XCTAssertEqual(miles / 1e307, 1000 / 1609.344, accuracy: 1e-12)
        XCTAssertNil(UnitConversion.convert(Double.greatestFiniteMagnitude, from: "°C", to: "°F", category: .temperature))
    }

    func testConverterCategorySwapAndInvalid() {
        let host = view(.converter)
        func expect(_ value: Double, _ unit: String, line: UInt = #line) {
            let formatted = value.formatted(.number.precision(.significantDigits(1...10))) + " " + unit
            XCTAssertTrue(host.has(formatted), "Missing conversion \(formatted)", line: line)
        }
        expect(3.280839895, "ft")
        host.press("Swap units")
        expect(0.3048, "m")
        host.choose("Temperature", in: "Length")
        expect(33.8, "°F")
        host.choose("K", in: "°F")
        expect(274.15, "K")
        host.choose("Temperature", in: "Temperature")
        expect(274.15, "K")
        host.choose("Data", in: "Temperature")
        expect(0.001, "KB")
        host.choose("Mass", in: "Data")
        expect(1000, "g")
        host.choose("Length", in: "Mass")
        expect(0.001, "km")
        host.type("warm")
        XCTAssertTrue(host.has("Enter a valid number."))
        host.type("2")
        expect(0.002, "km")
    }

    func testCaptureColorsAndControls() {
        let capture = view(.capture)
        capture.press("Capture selection to clipboard")
        log.openResult = false
        capture.press("Open macOS Screenshot toolbar")
        XCTAssertEqual(utility.status, "This system app is unavailable on this Mac.")
        log.openResult = true
        utility.status = nil
        capture.press("Open macOS Screenshot toolbar")
        XCTAssertNil(utility.status)
        let colors = view(.colors)
        colors.press("Pick from screen"); colors.press("Copy hex")
        let controls = view(.controls)
        for title in ["Mission Control", "Emoji & Symbols", "Sound settings", "Display settings", "Wi-Fi settings", "Bluetooth settings", "Desktop & Dock settings", "Open Trash"] { controls.press(title) }
        XCTAssertTrue(log.names.contains("screenshot"))
        XCTAssertTrue(log.names.contains("pickColor"))
        XCTAssertTrue(log.names.contains("copy:#FFFFFF"))
        XCTAssertTrue(log.names.contains("palette"))
        XCTAssertTrue(log.names.contains("open:x-apple.systempreferences:com.apple.BluetoothSettings"))
        XCTAssertEqual(log.names.filter { $0.hasPrefix("open:") }.count, 9)
    }

    func testRemindersCompleteRefreshAndSettingsLink() {
        let reminder = EKReminder(eventStore: EKEventStore())
        reminder.title = "Call"
        let untitled = EKReminder(eventStore: EKEventStore())
        object_setClass(untitled, WidgetsUntitledReminder.self) // a reminder whose title reads nil
        utility.reminders = [reminder, untitled]
        let host = view(.reminders)
        XCTAssertTrue(host.has("Call"), "\(host.labels())")
        host.press("Mark complete in Apple Reminders")
        host.press("Allow / refresh Reminders access")
        XCTAssertEqual(log.names, ["completeReminder", "loadReminders"])
        let locked = view(.reminders, setup: false)
        XCTAssertFalse(locked.has("Allow / refresh Reminders access"))
    }

    func testImportedBlankLayoutNamesHaveDistinctReadableActions() {
        let blank = DockProfile(name: "  ", apps: [], widgets: [], accent: "White", size: 48)
        var other = blank
        other.id = UUID()
        other.name = "Untitled layout"
        let rows = DockProfile.rows(for: [blank, other])
        XCTAssertEqual(rows.map(\.title), ["Untitled layout · 1 of 2", "Untitled layout · 2 of 2"])
        XCTAssertEqual(rows.map(\.id), [blank.id, other.id])
        XCTAssertEqual(rows[0].profile.name, "  ", "The backup preserves its original data")
    }

    func testFindsAndAppliesADistantSavedLayoutFromTheKeyboard() throws {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        let kit = model.toolkit
        var imported = (1...120).map { DockProfile(name: "Session \($0)", apps: [], widgets: [], accent: "White", size: 48) }
        let target = DockProfile(name: "Résumé studio", apps: [], widgets: ["focus"], accent: "#135579", size: 42, theme: "Pearl")
        imported.append(target)
        let url = folder.appendingPathComponent("layouts.json")
        try JSONEncoder().encode(imported).write(to: url)
        model.chooseImportURL = { url }
        model.importProfiles()
        let ids = kit.profiles.map(\.id)
        let view = SettingsHarness(ScrollView { StudioSavedLayouts(model: model, kit: kit) }, width: 480, height: 530, keyWindow: true)
        defer { view.close() }
        let field = try XCTUnwrap(view.textFields().first { $0.placeholderString == "Filter saved layouts" },
                                  "Imported \(kit.profiles.count) layouts; available fields: \(view.textFields().compactMap(\.placeholderString)), content height: \(view.views(NSScrollView.self).first?.documentView?.frame.height ?? 0)")
        XCTAssertTrue(view.window.performKeyEquivalent(with: try view.key(3, "f", in: view.window, modifiers: .command)))
        view.settle()
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("STU resume", replacementRange: editor.selectedRange())
        view.settle()
        XCTAssertNotNil(view.element("Apply Résumé studio"))
        XCTAssertNil(view.element("Apply Session 120"))
        view.window.sendEvent(try view.key(36, "\r", in: view.window))
        view.settle()
        XCTAssertEqual(model.accent, target.accent)
        XCTAssertEqual(kit.enabled, ["focus"])
        XCTAssertEqual(kit.profiles.map(\.id), ids)
        view.press("Undo layout change")
        XCTAssertNotEqual(model.accent, target.accent)
        XCTAssertTrue(view.window.performKeyEquivalent(with: try view.key(3, "f", in: view.window, modifiers: .command)))
        view.settle()
        view.window.sendEvent(try view.key(53, "\u{1b}", in: view.window))
        view.settle()
        XCTAssertEqual(field.stringValue, "", "Escape clears the filter without applying a layout")
        XCTAssertNotNil(view.element("Apply Session 1"))
    }

    func testSavedLayoutReturnUsesTheCurrentTextAndCollectionBeforeAnotherRender() throws {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        let alpha = DockProfile(name: "Alpha desk", apps: [], widgets: [], accent: "#AD3609", size: 44)
        let beta = DockProfile(name: "Beta desk", apps: [], widgets: [], accent: "#0D9980", size: 50)
        model.toolkit.profiles = [alpha, beta]
        let view = SettingsHarness(StudioSavedLayouts(model: model, kit: model.toolkit), width: 590, height: 420, keyWindow: true)
        defer { view.close() }
        let field = try XCTUnwrap(view.textFields().first { $0.placeholderString == "Filter saved layouts" })
        func edit(_ text: String, in editor: NSTextView) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        func begin(_ query: String) throws -> NSTextView {
            XCTAssertTrue(view.window.performKeyEquivalent(with: try view.key(3, "f", in: view.window, modifiers: .command)))
            view.settle()
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            edit(query, in: editor)
            view.settle()
            return editor
        }
        func submitImmediately() throws {
            view.window.sendEvent(try view.key(36, "\r", in: view.window))
            view.settle()
        }

        let singular = try begin("alpha")
        edit("beta", in: singular)
        try submitImmediately()
        XCTAssertEqual(model.accent, beta.accent, "The same-turn Return should apply the new sole match")

        let untouchedAccent = "#334455"
        model.accent = untouchedAccent
        let ambiguous = try begin("alpha")
        edit("desk", in: ambiguous)
        try submitImmediately()
        XCTAssertEqual(model.accent, untouchedAccent, "Broadening the query to two matches must never apply the previous match")

        model.accent = untouchedAccent
        _ = try begin("alpha")
        model.toolkit.profiles.removeAll { $0.id == alpha.id }
        try submitImmediately()
        XCTAssertEqual(model.accent, untouchedAccent, "A layout removed before Return cannot be applied")
    }

    func testExportingMatchingLayoutsKeepsOtherLayoutsOutOfTheBackup() throws {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        let first = DockProfile(name: "Study", apps: ["/Volumes/Lab/Notes.app"], widgets: ["note"], accent: "Blue", size: 48)
        let second = DockProfile(name: "study", apps: [], widgets: ["focus"], accent: "Mint", size: 48)
        let other = DockProfile(name: "Personal", apps: ["/Volumes/Personal/Diary.app"], widgets: [], accent: "White", size: 48)
        model.toolkit.profiles = [first, other, second]
        let backup = folder.appendingPathComponent("selected.json")
        var suggestedNames: [String] = []
        model.chooseExportURL = { suggestedNames.append($0); return backup }
        let exportOnly = WidgetEffects { effect in
            guard case let .exportProfiles(target, query) = effect else {
                XCTFail("The backup control requested an unexpected system action")
                return false
            }
            XCTAssertTrue(target === model)
            target.exportProfiles(matching: query)
            return true
        }
        let view = WidgetHost(StudioSavedLayouts(model: model, kit: model.toolkit)
            .environment(\.widgetEffects, exportOnly), width: 450, height: 740)
        defer { view.close() }
        XCTAssertFalse(view.has("Export 2 matching layouts…"))
        view.type("study", field: 1)
        view.press("Export 2 matching layouts…")
        func saved() throws -> [DockProfile] { try JSONDecoder().decode([DockProfile].self, from: Data(contentsOf: backup)) }
        XCTAssertEqual(try saved().map(\.id), [first.id, second.id])
        XCTAssertEqual(model.layoutTransferMessage, "Exported 2 matching layouts to selected.json.")
        XCTAssertEqual(try saved().first?.apps, first.apps)
        view.type("mint", field: 1)
        view.press("Export 1 matching layout…")
        XCTAssertEqual(try saved().map(\.id), [second.id])
        XCTAssertEqual(model.layoutTransferMessage, "Exported 1 matching layout to selected.json.")
        view.press("Export layouts…")
        XCTAssertEqual(try saved().map(\.id), [first.id, other.id, second.id])
        view.type("missing", field: 1)
        XCTAssertTrue(view.has("No matching layouts"))
        XCTAssertFalse(view.has("Export 1 matching layout…"))
        model.exportProfiles(matching: "missing")
        model.exportProfiles(matching: "  ")
        XCTAssertEqual(suggestedNames, ["DockGrove-matching-layouts.json", "DockGrove-matching-layouts.json", "DockGrove-layouts.json"])
        XCTAssertEqual(try saved().map(\.id), model.toolkit.profiles.map(\.id))
    }

    func testSavedLayoutFiltersKeepDuplicateOrdinalsAndSaveUndoActionsReachable() {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        let kit = model.toolkit
        let blank = DockProfile(name: "  ", apps: [], widgets: [], accent: "White", size: 48)
        let first = DockProfile(name: "Study", apps: [], widgets: [], accent: "#FE2020", size: 48, theme: "Pearl")
        let second = DockProfile(name: "STUDY", apps: [], widgets: [], accent: "#155597", size: 48, theme: "Graphite")
        kit.profiles = [blank, first, second]
        let saved = WidgetHost(StudioSavedLayouts(model: model, kit: kit), width: 620, height: 860)
        let before = model.accent

        saved.submit("missing", field: 1)
        XCTAssertTrue(saved.has("No matching layouts"))
        XCTAssertEqual(model.accent, before)
        saved.press("Clear layout search")
        saved.submit("study", field: 1)
        XCTAssertEqual(model.accent, before, "Return cannot choose between identically named layouts")
        saved.type("graph STUD", field: 1)
        XCTAssertTrue(saved.has("Apply STUDY · 2 of 2"))
        XCTAssertFalse(saved.has("Apply Study · 1 of 2"))
        saved.press("Apply STUDY · 2 of 2")
        XCTAssertEqual(model.accent, second.accent)
        saved.type("untitled", field: 1)
        saved.press("Remove Untitled layout")
        XCTAssertTrue(saved.has("Removed “Untitled layout”"))
        saved.press("Undo removal")
        XCTAssertEqual(kit.profiles.map(\.id), [blank.id, first.id, second.id])
        saved.submit("study")
        XCTAssertTrue(saved.has("Update Study · 1 of 2"), "A Save conflict must reveal its matching layouts even under another filter")
        saved.press("Update Study · 1 of 2")
        XCTAssertTrue(saved.has("Updated “Study · 1 of 2”"))
        saved.press("Undo update")
        XCTAssertEqual(kit.profiles[1].accent, first.accent)
        saved.submit("A new arrangement")
        XCTAssertTrue(saved.has("Apply A new arrangement"))
        XCTAssertEqual(kit.profiles.last?.name, "A new arrangement")
        kit.profiles = []
        saved.pump()
        XCTAssertTrue(saved.has("Save your current apps, widgets, and appearance to switch back to them later."))
        saved.press("Clear layout search")
        XCTAssertFalse(saved.has("Focus saved layout search"))
    }

    func testImportedLayoutsWithMatchingNamesStayIndividuallySelectable() throws {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        let kit = model.toolkit
        let study = DockProfile(name: "Study", apps: [], widgets: ["focus"], accent: "#EC4A63", size: 48, theme: "Pearl")
        var second = study
        second.name = " study "
        second.accent = "#1485B8"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode([study, second]).write(to: url)
        model.chooseImportURL = { url }
        model.importProfiles()
        let ids = kit.profiles.map(\.id)
        XCTAssertEqual(Set(ids).count, 2)
        let saved = WidgetHost(StudioSavedLayouts(model: model, kit: kit), width: 680, height: 800)
        XCTAssertTrue(saved.has("Pearl · #EC4A63 · 0 apps"))
        saved.press("Apply Study · 1 of 2")
        XCTAssertEqual(model.accent, "#EC4A63")
        saved.press("Apply study · 2 of 2")
        XCTAssertEqual(model.accent, "#1485B8")
        saved.press("Undo layout change")
        XCTAssertEqual(model.accent, "#EC4A63")
        saved.press("Redo layout change")
        XCTAssertEqual(model.accent, "#1485B8")
        saved.press("Undo layout change")
        XCTAssertEqual(model.accent, "#EC4A63")

        saved.submit("STUDY")
        XCTAssertTrue(saved.has("Save a copy"))
        saved.press("Cancel")
        XCTAssertFalse(saved.has("Save a copy"))
        saved.press("Save layout")
        saved.press("Update study · 2 of 2")
        XCTAssertEqual(kit.profiles.map(\.id), ids)
        XCTAssertEqual(kit.profiles.map(\.accent), ["#EC4A63", "#EC4A63"])
        saved.press("Undo update")
        XCTAssertEqual(kit.profiles.map(\.accent), ["#EC4A63", "#1485B8"])
        saved.press("Remove Study · 1 of 2")
        XCTAssertEqual(kit.profiles.map(\.id), [ids[1]])
        XCTAssertTrue(saved.has("Apply study"))
        saved.press("Undo removal")
        XCTAssertEqual(kit.profiles.map(\.id), ids)
        saved.submit("Study")
        saved.press("Save a copy")
        XCTAssertEqual(kit.profiles.map(\.name), ["Study", " study ", "Study (2)"])
        XCTAssertTrue(saved.has("Apply Study (2)"))
    }

    func testDisplaySettingShowsTheDockFallbackWhenTheSavedMonitorIsDisconnected() throws {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        model.screenID = UUID().uuidString
        model.toolkit.screenIndex = NSScreen.screens.count + 3
        let fallback = try XCTUnwrap(model.selectedScreen)
        let host = WidgetHost(WorkspaceSettings(model: model, kit: model.toolkit), width: 500, height: 400)
        defer { host.close() }
        XCTAssertTrue(host.has("Display: " + fallback.localizedName), "Settings should name the display actually hosting the Dock. Received \(host.labels())")
    }

    func testOpenDisplayPickerTracksReorderDisconnectAndReconnectPerDock() {
        let builtIn = StudioChoice(value: "display-A", title: "Built-in test display", icon: "display")
        let studio = StudioChoice(value: "display-B", title: "Studio test display", icon: "display")
        var connected = [builtIn, studio]
        let primary = DockModel(defaults: defaults)
        let dock = DockModel(defaults: widgetDefaults())
        widgetsIsolate(primary)
        widgetsIsolate(dock)
        dock.isAdditionalDock = true
        primary.toolkit.screenIndex = 1
        XCTAssertEqual(primary.selectedDisplayIndex(in: connected) { _ in
            XCTFail("The default index-based preference should not resolve hardware identifiers during Dock visibility checks.")
            return ""
        }, 1)
        primary.screenID = builtIn.value
        dock.screenID = studio.value
        dock.toolkit.screenIndex = 1
        let host = WidgetHost(WorkspaceSettings(model: dock, kit: dock.toolkit, connectedDisplays: { connected }), width: 600, height: 540)
        defer { host.close() }

        func updateDisplays(_ screens: [StudioChoice]) {
            connected = screens
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
            host.pump()
        }

        XCTAssertTrue(host.has("Display: " + studio.title))
        updateDisplays([studio, builtIn])
        XCTAssertTrue(host.has("Display: " + studio.title))
        XCTAssertEqual(dock.toolkit.screenIndex, 1)
        updateDisplays([builtIn])
        XCTAssertTrue(host.has("Display: " + builtIn.title))
        XCTAssertEqual(dock.screenID, studio.value)
        updateDisplays([])
        XCTAssertTrue(host.has("No displays connected"), "\(host.labels())")
        updateDisplays([builtIn, studio])
        XCTAssertTrue(host.has("Display: " + studio.title))
        host.press("Display: " + studio.title)
        host.press(builtIn.title, index: 0)
        XCTAssertEqual(dock.screenID, builtIn.value)
        XCTAssertEqual(dock.toolkit.screenIndex, 0)

        // A display can vanish between opening the choices and clicking its card.
        connected = [builtIn]
        host.press(studio.title, index: 0)
        XCTAssertEqual(dock.screenID, builtIn.value)
        XCTAssertTrue(host.has("Display: " + builtIn.title))
        updateDisplays([studio, builtIn])
        host.press(studio.title, index: 0)
        XCTAssertEqual(dock.screenID, studio.value)
        XCTAssertEqual(dock.toolkit.screenIndex, 0)
        XCTAssertEqual(primary.screenID, builtIn.value)
    }

    func testLoginAndWorkspaceSettings() {
        let model = DockModel(defaults: defaults)
        widgetsIsolate(model)
        let kit = model.toolkit
        utility = kit.utilities
        kit.utilities.status = "Login note"
        kit.profiles = [DockProfile(name: "Desk", apps: [], widgets: ["focus"], accent: "White", size: 48)]
        let host = WidgetHost(WorkspaceSettings(model: model, kit: kit).environment(\.widgetEffects, log.handler), width: 600, height: 900)
        XCTAssertTrue(host.has("Login note"))
        host.press("Open DockGrove at login")
        XCTAssertTrue(log.names.contains { $0.hasPrefix("login:") })
        var requestedSection: StudioSection?
        let route = model.studioSectionRequests.sink { requestedSection = $0 }
        defer { route.cancel() }
        host.press("Saved layouts…")
        XCTAssertEqual(requestedSection, .layouts)
        model.layoutTransferMessage = "Imported 1 layout."
        let saved = WidgetHost(StudioSavedLayouts(model: model, kit: kit).environment(\.widgetEffects, log.handler), width: 600, height: 900)
        XCTAssertTrue(saved.has("Imported 1 layout."))
        saved.press("Export layouts…"); saved.press("Import layouts…")
        XCTAssertTrue(log.names.contains("export") && log.names.contains("import"))
        saved.type("Studio")
        saved.press("Save layout")
        XCTAssertEqual(kit.profiles.map(\.name), ["Desk", "Studio"])
        let initialWidgets = kit.enabled
        saved.press("Apply Desk")
        XCTAssertEqual(kit.enabled, ["focus"])
        saved.press("Undo layout change")
        XCTAssertEqual(kit.enabled, initialWidgets)
        saved.press("Remove Desk")
        XCTAssertEqual(kit.profiles.map(\.name), ["Studio"])
        saved.press("Undo removal")
        XCTAssertEqual(kit.profiles.map(\.name), ["Desk", "Studio"])
        saved.submit("Keyboard layout")
        XCTAssertEqual(kit.profiles.map(\.name), ["Desk", "Studio", "Keyboard layout"])
        if let screen = NSScreen.screens.first {
            host.press("Display: " + screen.localizedName)
            host.press(screen.localizedName, index: 0)
            XCTAssertEqual(kit.screenIndex, 0)
            XCTAssertEqual(model.screenID, DockModel.displayID(screen))
        }
    }
}
