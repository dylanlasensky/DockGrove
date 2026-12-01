import XCTest
import SwiftUI
import AppKit
@testable import DockGrove

/// Drives the Studio's reusable controls and the Dock preview directly, outside the settings window.
@MainActor final class SettingsCoverageTestsControls: XCTestCase {
    private final class Box { var value: Double; var begins = 0; init(_ value: Double) { self.value = value } }
    private struct ChoiceHost: View {
        @State var selection: String
        let options: [StudioChoice]
        var body: some View { StudioChoiceControl(title: "Pick", selection: $selection, options: options) }
    }

    private func tempApp(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsCoverage." + UUID().uuidString)
        let app = folder.appendingPathComponent(name + ".app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return app
    }
    private func widget(_ kind: ToolKind) -> DockStudioItem { DockStudioItem(kind: .widget, value: kind.rawValue) }
    /// Controls other than text fields, which also carry key-view proxies.
    private func buttons(_ harness: SettingsHarness) -> (CGRect) -> Bool {
        { frame in !harness.textFields().contains { $0.convert($0.bounds, to: nil).intersects(frame) } }
    }

    func testNumberControlStepsDragsAndBounds() {
        XCTAssertEqual(StudioNumberControl.bounded(.nan, range: 0...1, step: 0.1), 0)
        XCTAssertEqual(StudioNumberControl.bounded(5, range: 0...1, step: 0.1), 1)
        XCTAssertEqual(StudioNumberControl.bounded(0.42, range: 0...1, step: 0.1), 0.4, accuracy: 0.0001)
        let box = Box(0.5)
        let plain = Box(10)
        let view = VStack {
            StudioNumberControl(title: "Width", value: Binding(get: { box.value }, set: { box.value = $0 }), range: 0...1, step: 0.1, scale: 100, unit: "%", onBegin: { box.begins += 1 })
            StudioNumberControl(title: "Size", value: Binding(get: { plain.value }, set: { plain.value = $0 }), range: 0...20, step: 2, unit: "pt")
        }.padding()
        let harness = SettingsHarness(view, width: 420, height: 200)
        defer { harness.close() }
        let controls = harness.controls()
        XCTAssertEqual(controls.count, 4)
        harness.click(controls[0])
        XCTAssertEqual(box.value, 0.4, accuracy: 0.0001)
        harness.click(controls[1])
        XCTAssertEqual(box.value, 0.5, accuracy: 0.0001)
        XCTAssertEqual(box.begins, 2)
        harness.click(controls[2]); harness.click(controls[3])
        XCTAssertEqual(plain.value, 10)
        let badge = CGPoint(x: (controls[0].maxX + controls[1].minX) / 2, y: controls[0].midY)
        harness.drag(from: badge, to: CGPoint(x: badge.x + 40, y: badge.y), steps: 6)
        XCTAssertEqual(box.value, 1, accuracy: 0.0001)
        XCTAssertEqual(box.begins, 3)
        harness.drag(from: badge, to: CGPoint(x: badge.x + 20, y: badge.y), steps: 4)
        XCTAssertEqual(box.begins, 3, "Scrubbing farther past the limit changes nothing")
    }

    func testChoiceControlExpandsSearchesSelectsAndCollapses() {
        let many = (0..<8).map { StudioChoice(value: "v\($0)", title: "Choice \($0)") }
        XCTAssertEqual(many[0].icon, "circle.grid.2x2")
        XCTAssertEqual(many[0].id, "v0")
        let harness = SettingsHarness(ChoiceHost(selection: "unknown", options: many).padding(), width: 640, height: 500)
        defer { harness.close() }
        harness.click(harness.controls()[0])
        XCTAssertEqual(harness.textFields().count, 1)
        harness.type("zzz", into: harness.textFields()[0])
        harness.type("Choice", into: harness.textFields()[0])
        harness.type("", into: harness.textFields()[0])
        harness.clickAll(from: 1, filter: buttons(harness)) // every option, then Collapse
        harness.settle(0.4)
        XCTAssertTrue(harness.textFields().isEmpty)
        harness.click(harness.controls()[0])
        harness.settle(0.4)
        harness.click(harness.controls()[0])
        harness.settle(0.4)
        XCTAssertTrue(harness.textFields().isEmpty)

        let few = [StudioChoice(value: "a", title: "Alpha", icon: "star"), StudioChoice(value: "b", title: "Beta")]
        let small = SettingsHarness(ChoiceHost(selection: "a", options: few).padding(), width: 640, height: 300)
        defer { small.close() }
        small.click(small.controls()[0])
        small.clickAll(from: 1, filter: buttons(small))
    }

    func testToolbarSizePresetsResetAndFit() {
        let model = makeSettingsModel(self)
        let harness = SettingsHarness(StudioToolbarSize(model: model).padding(), width: 760, height: 600)
        defer { harness.close() }
        harness.clickAll()
        XCTAssertFalse(model.studioHistory.isEmpty)
        XCTAssertEqual(model.widthFraction, 1)
    }

    func testRepeatingTheCurrentToolbarSizeKeepsItsUndoStep() {
        let model = makeSettingsModel(self)
        let harness = SettingsHarness(StudioToolbarSize(model: model).padding(), width: 760, height: 600)
        defer { harness.close() }
        harness.press("Reset size")
        let resetHistory = model.studioHistory.count
        harness.press("Reset size")
        XCTAssertEqual(model.studioHistory.count, resetHistory)
        harness.press("Balanced toolbar size")
        let balancedHistory = model.studioHistory.count
        XCTAssertEqual(balancedHistory, resetHistory + 1)
        harness.press("Balanced toolbar size")
        model.setDockLength(0.8501, beforeChange: model.rememberStudioLayout)
        XCTAssertEqual(model.studioHistory.count, balancedHistory)
        model.undoStudioLayout()
        XCTAssertTrue(model.fitToolbarToContent)
        model.setDockLength(1, beforeChange: model.rememberStudioLayout)
        XCTAssertFalse(model.fitToolbarToContent, "Choosing an explicit length changes how a fitted Dock sizes")
        XCTAssertEqual(model.studioHistory.count, resetHistory + 1)
    }

    // Host the real reusable slider at a fixed size. SwiftUI no longer exposes sliders
    // as KeyViewProxy views on every OS; the explicit fixture keeps mouse input portable.
    func testDockLengthSliderTurnsOffFitAndAppliesLive() throws {
        let model = makeSettingsModel(self)
        XCTAssertTrue(model.fitToolbarToContent)
        model.widthFraction = 1
        let widths: [CGFloat] = [68, 68, 68]
        let fitted = model.toolbarWidth(screenWidth: 1440, widths: widths)
        let harness = SettingsHarness(DockLengthSlider(model: model, onBegin: { model.rememberStudioLayout() }).frame(width: 600, height: 80), width: 600, height: 80)
        defer { harness.close() }
        let frame = CGRect(x: 40, y: 18, width: 520, height: 20)
        harness.click(CGPoint(x: frame.minX + frame.width * 0.75, y: frame.midY))
        XCTAssertFalse(model.fitToolbarToContent)
        XCTAssertLessThan(model.widthFraction, 0.95)
        XCTAssertGreaterThan(model.widthFraction, 0.6)
        XCTAssertFalse(model.studioHistory.isEmpty)
        XCTAssertGreaterThan(model.toolbarWidth(screenWidth: 1440, widths: widths), fitted)
        model.undoStudioLayout()
        XCTAssertTrue(model.fitToolbarToContent)
        XCTAssertEqual(model.widthFraction, 1)
    }

    func testDockLengthSliderForAdditionalDock() throws {
        let model = makeSettingsModel(self)
        model.isAdditionalDock = true
        let harness = SettingsHarness(DockLengthSlider(model: model).frame(width: 600, height: 80), width: 600, height: 80)
        defer { harness.close() }
        let frame = CGRect(x: 40, y: 18, width: 520, height: 20)
        harness.click(CGPoint(x: frame.minX + 3, y: frame.midY))
        XCTAssertFalse(model.fitToolbarToContent)
        XCTAssertLessThan(model.widthFraction, 0.45)
    }

    func testPositionPickerPublishesOnlyDeliberateChangesToTheCompanionEdge() throws {
        let model = makeSettingsModel(self)
        model.toolkit.edge = "Left"
        var writes: [String] = []
        let observation = model.toolkit.$edge.dropFirst().sink { writes.append($0) }
        defer { observation.cancel() }
        let host = SettingsHarness(StudioAppearance(model: model, pane: .position), width: 800, height: 850)
        defer { host.close() }
        func edge() throws -> NSSegmentedControl {
            try XCTUnwrap(host.segments().first { $0.label(forSegment: 0) == "Bottom" })
        }

        let control = try edge()
        XCTAssertEqual(control.selectedSegment, -1, "An unrecognized saved edge has no matching segment")
        XCTAssertEqual(model.toolkit.edge, "Left", "Opening Appearance should preserve an unrecognized preference")
        XCTAssertEqual(writes, [])
        control.selectedSegment = 1
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
        host.settle()
        XCTAssertEqual(try edge().selectedSegment, 1)
        XCTAssertEqual(writes, ["Top"], "Choosing an available edge repairs the preference")
        writes.removeAll()
        control.selectedSegment = 2
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
        XCTAssertEqual(writes, ["Floating"], "A deliberate choice should be persisted by the native action")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
        XCTAssertEqual(writes, ["Floating"], "Re-selecting the current edge should leave the saved preference alone")
        host.settle()
        model.replacingDock = true
        host.settle()
        XCTAssertEqual(try edge().selectedSegment, 0)
        model.replacingDock = false
        host.settle()
        XCTAssertEqual(try edge().selectedSegment, 2)
        XCTAssertEqual(writes, ["Floating"], "Reflecting replacement and restoration should only read the preference")
        let top = try edge()
        XCTAssertEqual(top.accessibilityLabel(), "Edge")
        let middleSegment = CGPoint(x: top.bounds.midX, y: top.bounds.midY)
        host.click(top.convert(middleSegment, to: nil))
        XCTAssertEqual(writes, ["Floating", "Top"])
    }

    func testAppearanceEveryControl() throws {
        let model = makeSettingsModel(self)
        model.isAdditionalDock = true
        model.theme = "System"
        var visibilityChanges = 0
        model.visibilityAction = { visibilityChanges += 1 }
        let harness = SettingsHarness(StudioAppearance(model: model).padding(), width: 800, height: 850)
        defer { harness.close() }
        let panes = try XCTUnwrap(harness.segments().first)
        XCTAssertEqual((0..<panes.segmentCount).map { panes.label(forSegment: $0) ?? "" }, ["Theme & Color", "Size & Position", "Widgets"])
        XCTAssertEqual(panes.selectedSegment, 0)
        harness.press("Graphite")
        XCTAssertEqual(model.theme, "Graphite")
        XCTAssertFalse(harness.views(NSColorWell.self).isEmpty)
        XCTAssertTrue(harness.textFields().isEmpty)

        harness.select(1, in: panes)
        XCTAssertTrue(harness.views(NSColorWell.self).isEmpty)
        let name = try XCTUnwrap(harness.textFields().first { $0.placeholderString == "Dock name" })
        harness.type("Side Dock", into: name)
        XCTAssertEqual(model.dockName, "Side Dock")
        harness.press("Compact toolbar size")
        XCTAssertEqual(model.iconSize, 40)
        let edge = try XCTUnwrap(harness.segments().first { $0.label(forSegment: 0) == "Bottom" })
        harness.select(2, in: edge)
        XCTAssertEqual(model.toolkit.edge, "Floating")
        let elevation = model.elevation
        harness.press("Increase vertical position")
        XCTAssertGreaterThan(model.elevation, elevation)
        harness.select(0, in: edge)
        XCTAssertEqual(model.toolkit.edge, "Bottom")
        harness.press("Automatically hide and show the Dock")
        XCTAssertTrue(model.toolkit.autoHide)
        XCTAssertEqual(visibilityChanges, 1)

        harness.select(2, in: panes)
        let rich = model.toolkit.richWidgets
        let albumColors = model.albumColors
        harness.press("Rich widget cards")
        harness.press("Use album colors in music widgets")
        XCTAssertNotEqual(model.toolkit.richWidgets, rich)
        XCTAssertNotEqual(model.albumColors, albumColors)
        harness.select(0, in: panes)
        XCTAssertFalse(harness.views(NSColorWell.self).isEmpty)
        XCTAssertEqual(model.theme, "Graphite", "switching tasks preserves the chosen theme")
    }

    func testPrimaryAppearanceNotchPane() throws {
        let model = makeSettingsModel(self)
        let harness = SettingsHarness(StudioAppearance(model: model).padding(), width: 800, height: 850)
        defer { harness.close() }
        let panes = try XCTUnwrap(harness.segments().first)
        XCTAssertEqual(panes.label(forSegment: panes.segmentCount - 1), "Notch")
        harness.select(3, in: panes)
        harness.press("Wide")
        XCTAssertEqual(model.notchWidth, 1000)
        harness.select(0, in: panes)
        XCTAssertFalse(harness.views(NSColorWell.self).isEmpty)
    }

    func testWidgetShapesSelectAWidgetAndShape() {
        let model = makeSettingsModel(self)
        let harness = SettingsHarness(StudioWidgetShapes(model: model).padding(), width: 900, height: 900)
        defer { harness.close() }
        harness.click(harness.controls()[0])
        harness.settle(0.3)
        harness.type("Weather", into: harness.textFields()[0])
        harness.settle(0.4) // let the filtered list re-layout before reading control frames
        harness.click(harness.controls().filter(buttons(harness))[1]) // the only match, Weather
        harness.settle(0.3)
        harness.click(harness.controls()[0]) // collapse
        harness.settle(0.4)
        harness.clickAll(from: 1)
        XCTAssertNotEqual(model.toolkit.shape(for: .weather), .rounded)
    }

    func testColorPacksGroupsColorsAndPacks() {
        let model = makeSettingsModel(self)
        model.accent = "#1485B8"
        let harness = SettingsHarness(StudioColorPacks(model: model).padding(), width: 900, height: 1600)
        defer { harness.close() }
        harness.press("Nature")
        XCTAssertNotNil(harness.element("Coastal Ocean accent"))
        harness.press("Orchard color pack, Fresh fruit and garden greens")
        XCTAssertEqual(model.accent, "#1485B8", "Browsing packs should only reveal their swatches")
        harness.press("Orchard Peach accent")
        XCTAssertEqual(model.accent, "Orchard Peach")
        harness.press("Soft")
        XCTAssertEqual(model.accent, "Orchard Peach")
        XCTAssertNotNil(harness.element("Dusk Violet accent"))
        harness.press("Use custom accent #1485B8")
        XCTAssertEqual(model.accent, "#1485B8")
        harness.press("All")
        if let well = harness.views(NSColorWell.self).first {
            well.color = .systemRed
            if let action = well.action { NSApp.sendAction(action, to: well.target, from: well) }
            harness.settle()
            XCTAssertEqual(model.accent, AccentPalette.hex(.init(nsColor: .systemRed)))
        } else {
            XCTFail("The system color well should remain available")
        }
    }

    func testBehaviorTogglesAndAccountSettings() {
        var log: [String] = []
        let model = makeSettingsModel(self)
        model.isAdditionalDock = true
        model.systemError = "Activate DockGrove first."
        model.visibilityAction = { log.append("visibility") }
        model.settingsAction = { log.append("settings") }
        model.changeDockAction = { log.append("dock:\($0)") }
        let full = SettingsHarness(StudioBehavior(model: model).environment(\.studioAccess, .fixed(tier: .full)).padding(), width: 900, height: 2400)
        // Only DockGrove's own toggles (top panel) and Account settings (last panel); the
        // workspace and snapping controls belong to other screens.
        let stackShown = model.showApplicationsStack
        for index in 0..<4 { full.click(full.controls()[index]) }
        XCTAssertNotEqual(model.showApplicationsStack, stackShown)
        XCTAssertTrue(model.showClock)
        XCTAssertTrue(model.showUsageCard)
        XCTAssertEqual(log, ["visibility"])
        full.click(full.controls().last!)
        XCTAssertTrue(model.codexConnectionSelected)
        XCTAssertEqual(log.last, "settings")
        full.close()

        model.isAdditionalDock = false
        let main = SettingsHarness(StudioBehavior(model: model).environment(\.studioAccess, .fixed(tier: .free)).padding(), width: 900, height: 2400)
        defer { main.close() }
        // Without AI access the usage toggle is disabled and has no proxy: stack, clock, Dock, Show.
        main.click(main.controls()[2])
        XCTAssertEqual(log.last, "dock:true")
    }

    func testRestoreAppleDockButtonStates() {
        var restores = 0
        let model = makeSettingsModel(self)
        model.restoreAppleDockAction = { restores += 1 }
        let harness = SettingsHarness(StudioBehavior(model: model).environment(\.studioAccess, .fixed(tier: .free)).padding(), width: 900, height: 2400)
        defer { harness.close() }
        // A disabled SwiftUI button has no key-view proxy, so the focusable count tracks the enabled state.
        let idle = harness.controls().count
        XCTAssertFalse(model.canRestoreAppleDock)
        model.appleDockModified = true
        harness.settle(0.1)
        XCTAssertEqual(harness.controls().count, idle + 1, "saved originals enable the button")
        // Order: stack, clock, use-as-Dock switch, Restore Apple Dock…
        harness.click(harness.controls()[3])
        XCTAssertEqual(restores, 1)
        model.appleDockModified = false; model.replacingDock = true
        harness.settle(0.1)
        XCTAssertEqual(harness.controls().count, idle + 1, "replacing the Dock enables the button")
        model.replacingDock = false
        harness.settle(0.1)
        XCTAssertEqual(harness.controls().count, idle)
    }

    func testEntryPreviewsForEveryEntry() throws {
        let model = makeSettingsModel(self)
        let app = try tempApp("Alpha")
        let kinds = ToolKind.allCases
        let entries: [DockEntry] = [.app(DockApp(url: app)), .add, .usage, .clock] + kinds.map { .tool($0) }
        model.setWidgetShape(.circle, for: .weather)
        let grid = { VStack(spacing: 2) { ForEach(entries.indices, id: \.self) { StudioEntryPreview(entry: entries[$0], model: model) } } }
        let rich = SettingsHarness(grid(), width: 400, height: 1200)
        rich.close()
        model.toolkit.richWidgets = false
        let simple = SettingsHarness(grid(), width: 400, height: 1200)
        simple.close()
        XCTAssertEqual(entries.count, kinds.count + 4)
    }

    func testArrangeSelectedTileAcrossPagesWithoutDragging() {
        let model = makeSettingsModel(self)
        model.toolkit.enabled = ["focus", "notes", "tasks"]
        model.fitToolbarToContent = false
        model.widthFraction = 0.35
        let harness = SettingsHarness(DockStudioPreview(model: model), width: 700, height: 300)
        defer { harness.close() }
        harness.press("Focus, Dock preview tile")
        harness.press("Move later")
        XCTAssertEqual(model.studioEntries.map(\.id), ["notes", "focus", "tasks"])
        // Following selection to page two keeps the moved tile available.
        harness.press("Focus, Dock preview tile")
        harness.press("Move earlier")
        XCTAssertEqual(model.studioEntries.map(\.id), ["focus", "notes", "tasks"])
        harness.press("Remove Focus from Dock")
        XCTAssertEqual(model.studioEntries.map(\.id), ["notes", "tasks"])
        harness.press("Undo layout")
        XCTAssertEqual(model.studioEntries.map(\.id), ["focus", "notes", "tasks"])
    }

    func testDockPreviewPagesUndoMenusAndDrops() throws {
        let model = makeSettingsModel(self)
        let app = try tempApp("Alpha")
        model.fitToolbarToContent = false
        model.widthFraction = 0.35
        for kind in [ToolKind.focus, .notes, .weather, .calculator, .tasks, .clipboard] { XCTAssertTrue(model.placeStudioItem(widget(kind))) }
        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .app, value: app.standardizedFileURL.path)))
        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .clock, value: "clock")))
        let harness = SettingsHarness(DockStudioPreview(model: model).padding(), width: 700, height: 400)
        defer { harness.close() }
        // A disabled chevron has no proxy: Previous appears once past the first page.
        let chevron = { (height: CGFloat) in harness.controls().first { abs($0.height - height) < 1 } }
        guard let next = chevron(40) else { return XCTFail("\(harness.controls())") }
        harness.click(next)
        guard let previous = chevron(64) else { return XCTFail("\(harness.controls())") }
        harness.click(previous)

        // Context menu on the first tile (a widget, so it offers shapes).
        let before = model.studioEntries.count
        harness.performAllMenuItems(at: CGPoint(x: previous.maxX + 30, y: previous.midY))
        XCTAssertLessThan(model.studioEntries.count, before, "The last menu item removes the tile")

        for _ in 0..<8 { if let next = chevron(40) { harness.click(next) } }
        if let previous = chevron(64) { harness.click(previous) }
        for _ in 0..<8 { if let next = chevron(40) { harness.click(next) } }
        // Fewer tiles: fewer pages, so the current page is clamped.
        while !model.studioHistory.isEmpty { model.undoStudioLayout() }
        model.toolkit.enabled = ["focus"]; model.apps = []; model.showClock = false
        harness.settle(0.1)
        model.rememberStudioLayout()
        model.toolkit.enabled = []
        harness.settle()
        let undo = harness.controls().max { $0.maxY < $1.maxY }!
        harness.click(undo)
        XCTAssertTrue(model.studioHistory.isEmpty)
        XCTAssertEqual(model.toolkit.enabled, ["focus"])
        harness.press("Redo layout")
        XCTAssertEqual(model.toolkit.enabled, [])
        harness.press("Undo layout")
        XCTAssertEqual(model.toolkit.enabled, ["focus"])
        XCTAssertTrue(model.placeStudioItem(widget(.notes)))
        XCTAssertTrue(model.placeStudioItem(widget(.weather)))

        let tile = StudioDraggableTile(entry: .tool(.notes), nextID: "weather", model: model, selectedID: .constant(nil))
        XCTAssertFalse(tile.drop([], at: 0))
        XCTAssertTrue(tile.drop([widget(.focus)], at: 0))
        XCTAssertEqual(model.studioEntries.map(\.id).firstIndex(of: "focus"), model.studioEntries.map(\.id).firstIndex(of: "notes").map { $0 - 1 })
        XCTAssertTrue(tile.drop([widget(.focus)], at: 1000))
    }
}
