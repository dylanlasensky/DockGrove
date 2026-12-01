import XCTest
import AppKit
@testable import DockGrove

/// Hiding and showing the Dock: the toggle model, persistence and the auto-hide reveal geometry.
@MainActor final class DockHidingTests: XCTestCase {
    func testOverlapProtectionDefaultsOnAndHonorsSavedChoice() {
        let model = makeSettingsModel(self)
        XCTAssertTrue(model.toolkit.hideOnOverlap, "New docks yield to other app windows by default")
        model.toolkit.hideOnOverlap = false
        XCTAssertFalse(DockModel(defaults: model.defaults).toolkit.hideOnOverlap, "An explicit always-visible choice survives relaunch")
        model.toolkit.hideOnOverlap = true
        XCTAssertTrue(DockModel(defaults: model.defaults).toolkit.hideOnOverlap)
    }

    func testToggleHidingPersistsAndRecoversASwitchedOffDock() {
        let model = makeSettingsModel(self)
        var refreshes = 0
        model.visibilityAction = { refreshes += 1 }
        model.toolkit.autoHide = false
        XCTAssertEqual(model.hidingMenuTitle, "Turn Hiding On")
        model.toggleHiding()
        XCTAssertTrue(model.toolkit.autoHide)
        XCTAssertTrue(model.defaults.bool(forKey: "autoHide"), "hiding persists")
        XCTAssertEqual(model.hidingMenuTitle, "Turn Hiding Off")
        XCTAssertTrue(DockModel(defaults: model.defaults).toolkit.autoHide, "hiding survives relaunch")
        model.toggleHiding()
        XCTAssertFalse(model.toolkit.autoHide)
        model.visible = false
        XCTAssertEqual(model.visibilityMenuTitle, "Show DockGrove")
        model.toolkit.autoHide = true
        model.toggleHiding()
        XCTAssertTrue(model.visible, "the shortcut brings back a switched-off Dock")
        XCTAssertFalse(model.toolkit.autoHide, "shown, not hidden")
        XCTAssertEqual(model.visibilityMenuTitle, "Hide DockGrove")
        XCTAssertEqual(refreshes, 3, "every toggle refreshes the live window")
    }

    func testShowSwitchNeverLeavesNoDockWhileReplacingAppleDock() {
        let model = makeSettingsModel(self)
        model.toolkit.autoHide = false
        model.setShown(false)
        XCTAssertFalse(model.visible, "an ordinary DockGrove can be switched off")
        XCTAssertFalse(model.defaults.object(forKey: "dockVisible") as? Bool ?? true, "visibility persists")
        model.setShown(true)
        XCTAssertTrue(model.visible)
        model.replacingDock = true
        model.setShown(false)
        XCTAssertTrue(model.visible, "replacing Apple's Dock keeps a Dock reachable")
        XCTAssertTrue(model.toolkit.autoHide, "it auto-hides instead")
    }

    func testRevealEdgeAndHoverRegion() {
        XCTAssertFalse(DockVisibility.revealsAtTop(edge: "Bottom", elevation: 0.9, replacing: false))
        XCTAssertTrue(DockVisibility.revealsAtTop(edge: "Top", elevation: 0, replacing: false))
        XCTAssertFalse(DockVisibility.revealsAtTop(edge: "Top", elevation: 0, replacing: true), "a replacement Dock is always at the bottom")
        XCTAssertFalse(DockVisibility.revealsAtTop(edge: "Floating", elevation: 0.3, replacing: false), "low floating docks reveal at the bottom")
        XCTAssertTrue(DockVisibility.revealsAtTop(edge: "Floating", elevation: 0.8, replacing: false), "high floating docks reveal at the top")

        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let floating = CGRect(x: 320, y: 300, width: 800, height: 100)
        let below = DockVisibility.hoverRegion(dock: floating, screen: screen, top: false)
        XCTAssertEqual(below, CGRect(x: 320, y: 0, width: 800, height: 400), "edge-to-dock corridor keeps it open")
        XCTAssertTrue(below.contains(CGPoint(x: 700, y: 150)))
        XCTAssertFalse(below.contains(CGPoint(x: 700, y: 450)))
        let above = DockVisibility.hoverRegion(dock: floating, screen: screen, top: true)
        XCTAssertEqual(above, CGRect(x: 320, y: 300, width: 800, height: 601))
        XCTAssertTrue(above.contains(CGPoint(x: 700, y: 900)), "the top pixel row counts")
        XCTAssertFalse(above.contains(CGPoint(x: 700, y: 250)))
    }

    /// Simulates the pointer moving to each edge and on to the dock, through the same pure
    /// functions the live timer uses, for Bottom, Top and Floating docks.
    func testAutoHideRevealsAtTheEdgeForEveryPosition() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cases: [(edge: String, elevation: Double, dock: CGRect, edgePoint: CGPoint, travel: CGPoint)] = [
            ("Bottom", 0, CGRect(x: 320, y: 0, width: 800, height: 100), CGPoint(x: 700, y: 1), CGPoint(x: 700, y: 60)),
            ("Top", 0, CGRect(x: 320, y: 775, width: 800, height: 100), CGPoint(x: 700, y: 899), CGPoint(x: 700, y: 820)),
            ("Floating", 0.3, CGRect(x: 320, y: 300, width: 800, height: 100), CGPoint(x: 700, y: 0), CGPoint(x: 700, y: 200)),
            ("Floating", 0.8, CGRect(x: 320, y: 600, width: 800, height: 100), CGPoint(x: 700, y: 900), CGPoint(x: 700, y: 800)),
        ]
        for item in cases {
            let top = DockVisibility.revealsAtTop(edge: item.edge, elevation: item.elevation, replacing: false)
            var policy = DockVisibility(), shown = false
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let middle = CGPoint(x: item.dock.midX, y: item.dock.midY)
            func tick(_ time: Double, _ point: CGPoint) -> Bool {
                shown = policy.visible(now: start.addingTimeInterval(time), enabled: true, suppressed: false, autoHide: true, overlapping: false,
                    pointerInside: shown && DockVisibility.hoverRegion(dock: item.dock, screen: screen, top: top).contains(point),
                    pointerAtEdge: DockVisibility.atEdge(point, screen: screen, dock: item.dock, top: top), interacting: false)
                return shown
            }
            let away = CGPoint(x: 100, y: 450)
            XCTAssertFalse(tick(0, away), "\(item.edge): hidden while the pointer is away")
            XCTAssertFalse(tick(0.1, middle), "\(item.edge): its hidden rectangle doesn't reveal it")
            XCTAssertFalse(tick(0.2, item.edgePoint), "\(item.edge): a brief touch of the edge doesn't")
            XCTAssertTrue(tick(0.5, item.edgePoint), "\(item.edge): resting at the edge reveals it")
            for step in 1...8 { XCTAssertTrue(tick(0.5 + Double(step) * 0.2, item.travel), "\(item.edge): stays open on the way to the dock") }
            XCTAssertTrue(tick(2.4, middle), "\(item.edge): stays open over the dock")
            XCTAssertTrue(tick(2.9, away), "\(item.edge): lingers briefly after leaving")
            XCTAssertFalse(tick(3.3, away), "\(item.edge): hides again after leaving")
        }
    }
}

@MainActor func runBehaviorTests() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var policy = DockVisibility()
    func check(_ expected: Bool, _ time: Double = 0, enabled: Bool = true, suppressed: Bool = false,
               auto: Bool = false, overlap: Bool = false, inside: Bool = false, edge: Bool = false, interacting: Bool = false) {
        let actual = policy.visible(now: now.addingTimeInterval(time), enabled: enabled, suppressed: suppressed,
            autoHide: auto, overlapping: overlap, pointerInside: inside, pointerAtEdge: edge, interacting: interacting)
        precondition(actual == expected, "Visibility mismatch at \(time)")
    }
    check(true); check(false, suppressed: true, interacting: true)
    check(false, auto: true, inside: true) // A hidden rectangle cannot reveal itself.
    check(false, 1, auto: true, edge: true)
    check(true, 1.3, auto: true, edge: true)
    check(true, 1.5, auto: true, inside: true)
    check(false, 2.3, auto: true)
    check(true, 3, auto: true, interacting: true)
    check(false, 3.1, enabled: false, interacting: true)
    check(false, 4, overlap: true)
    check(false, 5, overlap: true, edge: true)
    check(true, 5.3, overlap: true, edge: true)
    check(false, 5.4, suppressed: true, edge: true)
    check(true, 6)
    let screen = CGRect(x: -1440, y: -900, width: 1440, height: 900)
    let dock = CGRect(x: -1200, y: -900, width: 800, height: 100)
    precondition(DockVisibility.atEdge(CGPoint(x: -1000, y: -899), screen: screen, dock: dock, top: false))
    precondition(!DockVisibility.atEdge(CGPoint(x: -1000, y: -850), screen: screen, dock: dock, top: false))
    precondition(!DockVisibility.atEdge(CGPoint(x: -200, y: -899), screen: screen, dock: dock, top: false))
    precondition(DockVisibility.coversScreen(screen, screen))
    precondition(!DockVisibility.coversScreen(CGRect(x: -1440, y: -875, width: 1440, height: 875), screen))
    print("PASS: fullscreen/session suppression, physical edge dwell, hide delay, overlap, negative display coordinates")

    precondition(GitHubClient.normalized("https://github.com/dylanlasensky/DockGrove.git") == "dylanlasensky/DockGrove")
    for invalid in ["owner/repo/extra", "../repo", "owner/repo?token=secret", "https://evil.test/repo", "owner/", "owner/.."] { precondition(GitHubClient.normalized(invalid) == nil) }
    let queued = try JSONDecoder().decode(RepositoryRun.self, from: Data(#"{"id":1,"name":"Build","status":"queued","conclusion":null,"html_url":"https://github.com/a/b/actions/runs/1"}"#.utf8))
    precondition(queued.displayStatus == "queued")
    precondition(GitHubClient.safeURL("https://evil.test/run") == nil)
    precondition(GitHubClient.safeURL("https://github.com/a/b") != nil)
    print("PASS: GitHub repository validation, safe links, queued build status")
    let domain = FileManager.default.temporaryDirectory.appendingPathComponent("DockGrovePreferenceProbe-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: domain.appendingPathExtension("plist")) }
    for (raw, expected) in [("0", false), ("1", true), ("false", false), ("true", true)] {
        let value = try SystemDock.cliValue(DockPreference(type: "boolean", value: raw))
        let (code, _) = try SystemDock.run("/usr/bin/defaults", ["write", domain.path, "probe", "-bool", value])
        precondition(code == 0, "Real defaults boolean write failed")
        let (_, data) = try SystemDock.run("/usr/bin/defaults", ["export", domain.path, "-"])
        let object = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        precondition(object["probe"] as? Bool == expected)
    }
    print("PASS: real macOS defaults command accepts restored boolean representations")
    let suite = "DockGroveBehaviorTests." + UUID().uuidString
    let store = UserDefaults(suiteName: suite)!
    defer { store.removePersistentDomain(forName: suite) }
    var preferences: [String: DockPreference] = ["autohide": DockPreference(type: "boolean", value: "false"), "autohide-delay": DockPreference(type: "float", value: "0.75")]
    let original = preferences
    var restarts = 0, fail = false
    let manager = DockRestoration(store: store, read: { preferences[$0] }, write: { key, value in
        if fail { throw UsageError.service }; preferences[key] = value
    }, restart: { restarts += 1 })
    try manager.hide(); precondition(preferences["autohide-delay"]?.value == "86400")
    try manager.hide() // Must not replace the original journal with the hidden settings.
    try manager.restore(); precondition(preferences == original && restarts == 3)
    try manager.restore(); precondition(restarts == 3)
    preferences = [:]; try manager.hide(); try manager.restore(); precondition(preferences.isEmpty)
    preferences = original; try manager.hide(); fail = true
    do { try manager.restore(); preconditionFailure("Failed restore must throw") } catch { }
    precondition(store.data(forKey: DockRestoration.key) != nil)
    fail = false; try manager.restore(); precondition(preferences == original)
    fail = true
    do { try manager.hide(); preconditionFailure("Failed write must throw") } catch { }
    precondition(store.data(forKey: DockRestoration.key) != nil)
    fail = false; try manager.restore(); precondition(preferences == original)
    print("PASS: replacement journal, repeated enable, exact restore, absent keys, failed writes, crash recovery")

    let github = GitHubWidget(store: store)
    let summary = try JSONDecoder().decode(RepositorySummary.self, from: Data(#"{"full_name":"owner/repo","html_url":"https://github.com/owner/repo","stargazers_count":1,"forks_count":2,"open_issues_count":3,"description":null}"#.utf8))
    github.snapshot = GitHubSnapshot(repository: summary, issues: [], run: queued, activityWarning: nil)
    let unchanged = github.repository; github.repository = unchanged
    precondition(github.snapshot != nil, "Committing an unchanged text field must preserve the reading")
    github.repository = "other/repo"; precondition(github.snapshot == nil)
    print("PASS: GitHub reading survives unchanged text-field commits; changed repo clears stale data")
    let layout = DockModel(defaults: store)
    let kit = layout.toolkit, utility = kit.utilities
    kit.note = "Saved note"; kit.draftTask = "  Task  "; kit.addTask(); kit.draftTask = "   "; kit.addTask()
    precondition(kit.tasks.count == 1 && kit.tasks[0].title == "Task")
    kit.tasks[0].done = true
    kit.addFile(URL(fileURLWithPath: "/tmp/test")); kit.addFile(URL(fileURLWithPath: "/tmp/test")); kit.addFile(URL(string: "https://example.com")!)
    precondition(kit.files == ["/tmp/test"])
    for kind in ToolKind.allCases { kit.toggle(kind, true); kit.toggle(kind, true) }
    precondition(kit.enabled.count == ToolKind.allCases.count)
    let separatorIndex = kit.enabled.firstIndex(of: "separator")!
    precondition(layout.moveStudioEntry("separator", by: -1))
    precondition(kit.enabled[separatorIndex - 1] == "separator")
    kit.resetTimer(5); precondition(kit.seconds == 300)
    kit.toggleTimer(); precondition(kit.focusEnd != nil); kit.toggleTimer(); precondition(kit.focusEnd == nil)
    kit.focusEnd = Date().addingTimeInterval(-1); kit.tickNow(); precondition(kit.focusFinished && kit.seconds == 0)
    let restored = Toolkit(store: store)
    precondition(restored.note == "Saved note" && restored.tasks[0].done && restored.files == kit.files && restored.enabled == kit.enabled)
    precondition(!restored.clipboardEnabled && restored.clipboard.isEmpty)
    print("PASS: notes, tasks, shelf deduplication, widget ordering, persistence, focus completion, clipboard opt-in")

    precondition(Bookmark.url("example.com")?.absoluteString == "https://example.com")
    precondition(Bookmark.url("javascript://evil") == nil && Bookmark.url("file:///tmp/test") == nil)
    precondition(Bookmark.url("https://user:password@example.com") == nil)
    precondition(utility.addBookmark(title: "Example", address: "https://example.com"))
    utility.habits = [Habit(title: "Read")]; utility.habits[0].toggle(at: now); utility.habits[0].toggle(at: now)
    precondition(utility.habits[0].completedDays.isEmpty)
    utility.habits[0].toggle(at: now)
    utility.drink(2); precondition(utility.water == 2); utility.drink(-9); precondition(utility.water == 0)
    utility.drink(1); utility.refreshDay(now: Date().addingTimeInterval(86400 * 2)); precondition(utility.water == 0)
    utility.toggleStopwatch(now: now); precondition(utility.elapsed(at: now.addingTimeInterval(5)) == 5)
    utility.toggleStopwatch(now: now.addingTimeInterval(5)); precondition(utility.elapsed(at: now.addingTimeInterval(10)) == 5)
    utility.toggleStopwatch(now: now.addingTimeInterval(10)); precondition(utility.elapsed(at: now.addingTimeInterval(13)) == 8)
    utility.resetStopwatch(); precondition(utility.elapsed(at: now) == 0 && utility.laps.isEmpty)
    precondition(abs(UnitConversion.convert(1, from: "mi", to: "km", category: .length)! - 1.609344) < 0.000001)
    precondition(abs(UnitConversion.convert(32, from: "°F", to: "°C", category: .temperature)!) < 0.000001)
    precondition(abs(UnitConversion.convert(0, from: "°C", to: "K", category: .temperature)! - 273.15) < 0.000001)
    precondition(UnitConversion.convert(1, from: "GiB", to: "MiB", category: .data) == 1024)
    precondition(UnitConversion.convert(1, from: "kg", to: "m", category: .mass) == nil)
    precondition(UnitConversion.convert(.infinity, from: "kg", to: "g", category: .mass) == nil)
    for category in UnitConversion.Category.allCases { for unit in UnitConversion.units(category) {
        precondition(abs(UnitConversion.convert(42, from: unit, to: unit, category: category)! - 42) < 0.000001)
    } }
    let again = Utilities(store: store)
    precondition(again.bookmarks == utility.bookmarks && again.habits[0].completedDays.count == 1)
    precondition(again.zones.allSatisfy { TimeZone(identifier: $0) != nil })
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data().write(to: dir.appendingPathComponent("Beta.txt")); try Data().write(to: dir.appendingPathComponent("Alpha.txt"))
    await utility.loadFolder(dir).value; precondition(utility.sortedFolderItems.map(\.lastPathComponent) == ["Alpha.txt", "Beta.txt"])
    utility.folderQuery = "beta"; precondition(utility.sortedFolderItems.count == 1)
    await utility.loadFolder(dir.appendingPathComponent("missing")).value; precondition(utility.sortedFolderItems.isEmpty && utility.folderError != nil)
    print("PASS: bookmarks, habit toggles, day rollover, stopwatch pause/resume, unit conversions, folder search/error state, world zones")
}
