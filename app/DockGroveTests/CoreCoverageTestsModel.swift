import XCTest
import AppKit
import WeatherKit
import SwiftUI
@testable import DockGrove

private struct ModelTestError: Error {}

private final class ModelRunningApplication: NSRunningApplication {
    var appURL: URL?
    var pid: pid_t = 900_001
    var fakeActive = false
    var fakeHidden = false
    var policy: NSApplication.ActivationPolicy = .regular
    override var bundleURL: URL? { appURL }
    override var processIdentifier: pid_t { pid }
    override var isActive: Bool { fakeActive }
    override var isHidden: Bool { fakeHidden }
    override var activationPolicy: NSApplication.ActivationPolicy { policy }
}

/// Grants StoreKit tiers to `PurchaseManager.shared` through its injectable store.
@MainActor private func grant(_ productIDs: Set<String>) async {
    let manager = PurchaseManager.shared
    manager.store = StoreKitClient(
        updates: { AsyncStream { $0.finish() } },
        latest: { id in productIDs.contains(id) ? PurchaseTransaction(productID: id, nonConsumable: true, revoked: false, upgraded: false, finish: {}) : nil },
        products: { _ in [] },
        sync: {})
    await manager.refreshEntitlements()
}

@MainActor private func resetPurchases() async {
    await grant([])
    PurchaseManager.shared.store = .live
}

@MainActor private func settle(_ seconds: Double = 0.15) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
}

@MainActor private func waitUntil(_ condition: () -> Bool, timeout: Double = 5) async {
    let end = Date().addingTimeInterval(timeout)
    while !condition() && Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
}

private let fullAccess: Set<String> = [AccessTier.full.productID!]
private let plusAccess: Set<String> = [AccessTier.plus.productID!]

private func usageResponse() throws -> UsageResponse {
    let json = #"{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":10}},"other":{"limitId":"other"}}}"#
    return try JSONDecoder().decode(UsageResponse.self, from: Data(json.utf8))
}

@MainActor final class CoreCoverageTestsModel: XCTestCase {
    private var directory: URL!

    func testUnchangedTilePlacementsPreserveHistoryAndSavedOrder() throws {
        let model = model()
        let first = try makeApp("First"), second = try makeApp("Second")
        model.apps = [first, second]
        model.toolkit.enabled = ["tasks", "focus"]
        model.showClock = false; model.showUsageCard = false
        let tasks = DockStudioItem(kind: .widget, value: "tasks")
        let focus = DockStudioItem(kind: .widget, value: "focus")
        model.entryOrder = []

        XCTAssertTrue(model.placeStudioItem(tasks, before: "focus"))
        XCTAssertTrue(model.placeStudioItem(focus))
        XCTAssertFalse(model.placeStudioItem(focus, before: "focus"))
        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .app, value: first.id), before: "app:" + second.id))
        model.reorder(first.id, before: second)
        model.remove(try makeApp("Unpinned"))
        model.pin(first)
        XCTAssertTrue(model.studioHistory.isEmpty)
        XCTAssertTrue(model.entryOrder.isEmpty, "An unchanged drop must not materialize fixed or hidden positions")

        var shaped = tasks
        shaped.shape = WidgetShapeStyle.circle.rawValue
        XCTAssertTrue(model.placeStudioItem(shaped, before: "focus"))
        XCTAssertEqual(model.toolkit.shape(for: .tasks), .circle)
        XCTAssertEqual(model.studioHistory.count, 1)
        XCTAssertTrue(model.placeStudioItem(shaped, before: "focus"))
        XCTAssertEqual(model.studioHistory.count, 1)
        XCTAssertTrue(model.entryOrder.isEmpty)
        XCTAssertTrue(model.placeStudioItem(focus, before: "tasks"))
        XCTAssertEqual(model.studioHistory.count, 2)
        model.undoStudioLayout()
        XCTAssertEqual(model.toolkit.enabled, ["tasks", "focus"])
        model.undoStudioLayout()
        XCTAssertEqual(model.toolkit.shape(for: .tasks), .rounded)
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CoreModel." + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        await resetPurchases()
        try? FileManager.default.removeItem(at: directory)
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "CoreModel." + UUID().uuidString)! }

    private func makeApp(_ name: String, in folder: URL? = nil) throws -> DockApp {
        let url = (folder ?? directory).appendingPathComponent(name + ".app")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return DockApp(url: url)
    }

    private func model(_ store: UserDefaults? = nil, purchases: Bool = true) -> DockModel {
        let model = DockModel(defaults: store ?? defaults(), purchasesEnabled: purchases)
        model.fetchUsage = { _ in throw ModelTestError() }
        model.openApplication = { _, _ in XCTFail("Unexpected app launch") }
        model.chooseExportURL = { _ in nil }
        model.chooseImportURL = { nil }
        return model
    }

    // MARK: DockModel

    func testPersistedSettingsAndConnectionActions() {
        let store = defaults()
        let model = model(store, purchases: false)
        XCTAssertTrue(model.canAccessAI, "Without StoreKit every feature is available")
        XCTAssertTrue(model.toolkit.canAccess(.clipboard))
        model.usageEnabled = true; model.customCLI = "/bin/codex"; model.selectedBucket = "other"
        model.visible = false; model.dockName = String(repeating: "n", count: 50)
        model.snappingEnabled = true; model.snapRequiresOption = false; model.screenID = "screen"
        XCTAssertTrue(store.bool(forKey: "usageEnabled"))
        XCTAssertEqual(store.string(forKey: "customCLI"), "/bin/codex")
        XCTAssertEqual(store.string(forKey: "selectedBucket"), "other")
        XCTAssertEqual(store.object(forKey: "dockVisible") as? Bool, false)
        XCTAssertEqual(store.string(forKey: "dockName")?.count, 40)
        XCTAssertTrue(store.bool(forKey: "snappingEnabled"))
        XCTAssertEqual(store.object(forKey: "snapRequiresOption") as? Bool, false)
        XCTAssertEqual(model.screenID, "screen")
        var opened = 0
        model.settingsAction = { opened += 1 }
        model.openCodexConnection()
        XCTAssertTrue(model.codexConnectionSelected)
        model.openConnectionSettings(.search)
        XCTAssertFalse(model.codexConnectionSelected)
        XCTAssertEqual(model.connectionSettingsKind, .search)
        XCTAssertEqual(opened, 2)
        XCTAssertGreaterThan(model.toolbarWidth(screenWidth: 1000, widths: []), 0)
        XCTAssertNil(model.activeBucket)
    }

    func testInitFallbacksStoredAppsAndObservers() async throws {
        let app = try makeApp("Stored")
        let store = defaults()
        store.set(Data(), forKey: "accent")
        store.set(true, forKey: "usageEnabled")
        store.set([app.id, directory.appendingPathComponent("Missing.app").path], forKey: "apps")
        let model = model(store)
        XCTAssertEqual(model.accent, "White")
        XCTAssertEqual(model.apps.map(\.id), [app.id, directory.appendingPathComponent("Missing.app").path])
        XCTAssertNil(model.usage)

        var changes = 0
        let observation = model.objectWillChange.sink { changes += 1 }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        LicenseManager.shared.objectWillChange.send()
        await settle()
        XCTAssertGreaterThan(changes, 0)
        observation.cancel()

        // The 300 s timer refreshes only when usage is enabled.
        model.usageEnabled = false
        model.timer?.fire(); await settle(0.05)
        XCTAssertFalse(model.fetching)
    }

    func testSavedPinsPreserveValidUnusualFilenames() throws {
        let app = try makeApp("Valid\nName")
        let store = defaults()
        store.set([app.id], forKey: "apps")
        XCTAssertEqual(model(store, purchases: false).apps, [app])
        try FileManager.default.removeItem(at: app.url)
        let dock = model(store, purchases: false)
        XCTAssertEqual(dock.apps, [app])
        dock.applyProfile(DockProfile(name: "Saved", apps: [app.id], widgets: [], accent: "Blue", size: 48))
        XCTAssertEqual(dock.apps, [app])
        XCTAssertEqual(store.stringArray(forKey: "apps"), [app.id])
    }

    func testVolumeChangesRefreshUnavailablePinsWithoutChangingLayout() async throws {
        let store = defaults()
        let app = DockApp(url: directory.appendingPathComponent("Removable.app"))
        store.set([app.id], forKey: "apps")
        let dock = model(store, purchases: false)
        var changes = 0
        let observation = dock.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        XCTAssertFalse(app.isAvailable)
        for notification in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            if notification == NSWorkspace.didMountNotification {
                try FileManager.default.createDirectory(at: app.url, withIntermediateDirectories: true)
            } else if notification == NSWorkspace.didUnmountNotification {
                try FileManager.default.removeItem(at: app.url)
            }
            let before = changes
            NSWorkspace.shared.notificationCenter.post(name: notification, object: nil)
            await waitUntil { changes > before }
            XCTAssertGreaterThan(changes, before)
            XCTAssertEqual(app.isAvailable, notification == NSWorkspace.didMountNotification)
            XCTAssertEqual(dock.apps, [app])
            XCTAssertEqual(store.stringArray(forKey: "apps"), [app.id])
        }
    }

    func testUnavailablePinsSurviveProfilesEditsAndRestart() throws {
        let a = try makeApp("Present"), replacement = try makeApp("Replacement")
        let missing = DockApp(url: directory.appendingPathComponent("Disconnected.app"))
        let store = defaults()
        let dock = model(store, purchases: false)
        var profile = DockProfile(name: "Saved", apps: [a.id, missing.id, missing.id, "relative.app", "https://example.com/Fake.app", "/bin/ls", "/bad\0.app"], widgets: ["search"], accent: "Blue", size: 48)
        profile.entryOrder = ["app:" + missing.id, "app:" + a.id]
        dock.applyProfile(profile)
        XCTAssertEqual(dock.apps, [a, missing])
        XCTAssertFalse(missing.isAvailable)
        XCTAssertTrue(a.isAvailable)
        dock.persistApps()
        let restarted = model(store, purchases: false)
        XCTAssertEqual(restarted.apps, [a, missing])
        XCTAssertEqual(restarted.entryOrder, profile.entryOrder)
        XCTAssertEqual(restarted.toolkit.enabled, ["search"])
        XCTAssertTrue(restarted.chooseApp(replacement, replacing: missing))
        XCTAssertEqual(restarted.apps, [a, replacement])
        XCTAssertEqual(restarted.entryOrder.first, "app:" + replacement.id)
        restarted.undoStudioLayout()
        XCTAssertEqual(restarted.apps, [a, missing])
        XCTAssertEqual(restarted.entryOrder, profile.entryOrder)
        restarted.remove(a)
        XCTAssertEqual(model(store, purchases: false).apps, [missing])
        restarted.remove(missing)
        XCTAssertTrue(model(store, purchases: false).apps.isEmpty)
    }

    func testPurchaseChangesRefreshAndClearUsage() async throws {
        let model = model()
        model.usageEnabled = true
        let response = try usageResponse()
        model.fetchUsage = { _ in response }
        await grant(fullAccess)
        await waitUntil { model.usage != nil }
        XCTAssertNotNil(model.usage)
        XCTAssertEqual(model.activeBucket?.limitId, "codex")
        model.selectedBucket = "missing"
        XCTAssertNotNil(model.activeBucket)

        // The periodic timer refreshes enabled usage.
        model.refreshed = nil
        model.timer?.fire()
        await waitUntil { model.refreshed != nil }
        XCTAssertNotNil(model.refreshed)

        await grant([])
        await waitUntil { model.usage == nil }
        XCTAssertNil(model.usage)
    }

    func testRefreshUsageOutcomes() async throws {
        let model = model()
        model.refreshUsage()
        XCTAssertFalse(model.fetching, "Locked tiers never fetch")
        await grant(fullAccess)

        model.fetchUsage = { _ in throw UsageError.missingCLI }
        model.refreshUsage()
        model.refreshUsage() // Ignored while fetching.
        await waitUntil { !model.fetching }
        XCTAssertEqual(model.usageError, UsageError.missingCLI.localizedDescription)

        model.fetchUsage = { _ in throw ModelTestError() }
        model.refreshUsage()
        await waitUntil { !model.fetching }
        XCTAssertEqual(model.usageError, "Could not read usage. Check your Codex connection in Settings.")

        // A superseded request is discarded.
        let gate = DispatchSemaphore(value: 0)
        let response = try usageResponse()
        model.fetchUsage = { _ in gate.wait(); return response }
        model.refreshUsage()
        model.fetchUsage = { _ in response }
        model.reloadSignedInUsage()
        await waitUntil { model.usage != nil }
        gate.signal()
        await settle()
        XCTAssertNotNil(model.usage)
        XCTAssertNil(model.usageError)

        // Losing access while a fetch is in flight drops the result.
        model.usage = nil
        model.fetchUsage = { _ in gate.wait(); return response }
        model.refreshUsage()
        await grant([])
        gate.signal()
        await waitUntil { !model.fetching }
        XCTAssertNil(model.usage)
    }

    func testUndoAcrossLauncherLibraryAndLiveDragKeepsEachChangeSeparate() throws {
        let model = model(purchases: false)
        let base = try makeApp("Base"), first = try makeApp("First"), second = try makeApp("Second")
        model.apps = [base]
        model.toolkit.enabled = []
        XCTAssertTrue(model.chooseApp(first, replacing: nil))
        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .app, value: second.id)))
        XCTAssertEqual(model.apps, [base, first, second])
        let firstTwoChanges = model.studioHistory.map(\.id)
        XCTAssertEqual(Set(firstTwoChanges).count, 2)

        model.iconSize = 56
        model.undoStudioLayout()
        XCTAssertEqual(model.apps, [base, first])
        XCTAssertEqual(model.iconSize, 56, "Undoing a pin preserves other settings")
        XCTAssertTrue(model.placeStudioItem(DockStudioItem(kind: .widget, value: ToolKind.notes.rawValue)))
        XCTAssertNotEqual(model.studioHistory.last?.id, firstTwoChanges[0])
        let order = model.entryOrder
        model.moveEntry("notes", onto: "app:" + base.id)
        XCTAssertNotEqual(model.entryOrder, order)
        model.undoStudioLayout()
        XCTAssertEqual(model.entryOrder, order)
        model.undoStudioLayout()
        XCTAssertEqual(model.toolkit.enabled, [])
        XCTAssertEqual(model.apps, [base, first])
        model.undoStudioLayout()
        XCTAssertEqual(model.apps, [base])
        XCTAssertTrue(model.studioHistory.isEmpty)
    }

    func testAppEditingOpeningAndPicker() async throws {
        let model = model()
        let a = try makeApp("Alpha"), b = try makeApp("Beta"), c = try makeApp("Gamma")
        model.apps = [a, b]
        var launched: [URL] = []
        model.openApplication = { url, completion in launched.append(url); completion(nil) }
        model.open(a)
        XCTAssertEqual(launched, [a.url])

        model.move(a, by: 1)
        XCTAssertEqual(model.apps, [b, a])
        model.move(a, by: 5)
        XCTAssertEqual(model.apps, [b, a])

        model.pin(c)
        XCTAssertEqual(model.apps, [b, a, c])
        model.dropApp(c.id, onto: b)
        XCTAssertEqual(model.apps, [c, b, a])
        model.dropApp(c.id, onto: c)
        XCTAssertEqual(model.apps, [c, b, a])

        let present = AppsLauncher.shared.present
        AppsLauncher.shared.present = { _ in }
        defer { AppsLauncher.shared.close(); AppsLauncher.shared.present = present }
        model.addApps()
        XCTAssertNotNil(AppsLauncher.shared.panel, "+ opens the Applications launcher")
    }

    func testProfilesSaveApplyExportImport() throws {
        let model = model()
        let a = try makeApp("Alpha"), b = try makeApp("Beta")
        model.apps = [a, b]
        model.toolkit.profileName = "  Work  "
        model.saveProfile()
        XCTAssertEqual(model.toolkit.profiles.last?.apps, [a.id, b.id])

        var profile = DockProfile(name: "P", apps: [b.id, b.id, a.id, directory.appendingPathComponent("Gone.app").path, "/bin/ls"], widgets: ["search", "search", "bogus"], accent: "Blue", size: 99)
        profile.edge = "Top"
        model.applyProfile(profile)
        XCTAssertEqual(model.apps.map(\.id), [b.id, a.id, directory.appendingPathComponent("Gone.app").path])
        XCTAssertEqual(model.toolkit.enabled, ["search"])
        XCTAssertEqual(model.iconSize, 64)

        // Export: success, then a destination that cannot be written.
        let export = directory.appendingPathComponent("layouts.json")
        model.exportProfiles() // Cancelled chooser.
        model.chooseExportURL = { _ in export }
        model.exportProfiles()
        XCTAssertTrue(FileManager.default.fileExists(atPath: export.path))
        XCTAssertEqual(model.layoutTransferMessage, "Exported to layouts.json.")
        model.chooseExportURL = { _ in self.directory.appendingPathComponent("missing/layouts.json") }
        model.exportProfiles()
        XCTAssertEqual(model.layoutTransferMessage, "Could not export layouts. Choose a writable folder and try again.")

        // Import: valid export, then a file that is not a layout list.
        model.systemError = nil
        let before = model.toolkit.profiles.count
        model.importProfiles() // Cancelled chooser.
        model.chooseImportURL = { export }
        model.importProfiles()
        XCTAssertEqual(model.toolkit.profiles.count, before * 2)
        XCTAssertEqual(model.layoutTransferMessage, "Imported 1 layout.")
        XCTAssertEqual(Set(model.toolkit.profiles.map(\.id)).count, before * 2)
        let invalid = directory.appendingPathComponent("invalid.json")
        try Data("{}".utf8).write(to: invalid)
        model.chooseImportURL = { invalid }
        model.importProfiles()
        XCTAssertEqual(model.layoutTransferMessage, "This file is not a valid DockGrove layout export.")
    }

    func testLayoutBackupsRoundTripLargeAndNumerousLayouts() throws {
        let dock = model(purchases: false)
        let backup = directory.appendingPathComponent("many-layouts.json")
        dock.chooseExportURL = { _ in backup }
        dock.chooseImportURL = { backup }
        let apps = (0..<120).map { "/Applications/Creative Tools/Studio Collection/Developer and Design Utilities/Project Utility \($0).app" }
        let layouts = (1...101).map { DockProfile(name: "Layout \($0)", apps: apps, widgets: ["focus"], accent: "#EC4A63", size: 48) }
        dock.toolkit.profiles = layouts
        dock.exportProfiles()
        XCTAssertGreaterThan(try Data(contentsOf: backup).count, 1_000_000)
        let existing = DockProfile(name: "Already on this Mac", apps: [], widgets: [], accent: "Blue", size: 48)
        dock.toolkit.profiles = [existing]
        dock.importProfiles()
        XCTAssertEqual(dock.layoutTransferMessage, "Imported 101 layouts.")
        XCTAssertEqual(dock.toolkit.profiles.first?.id, existing.id)
        let restored = Array(dock.toolkit.profiles.dropFirst())
        XCTAssertEqual(restored.map(\.name), layouts.map(\.name))
        XCTAssertEqual(restored.map(\.apps), layouts.map(\.apps))
        XCTAssertEqual(Set(restored.map(\.id)).count, 101)
    }

    func testRejectedLayoutTransfersPreserveCurrentLayoutsAndExistingBackup() throws {
        let dock = model(purchases: false)
        let url = directory.appendingPathComponent("layouts.json")
        dock.chooseExportURL = { _ in url }
        dock.chooseImportURL = { url }
        let original = DockProfile(name: "Original", apps: [], widgets: ["focus"], accent: "Mint", size: 48)
        let oversized = DockProfile(name: "Large", apps: [String(repeating: "x", count: DockProfile.maximumBackupBytes)], widgets: [], accent: "Blue", size: 48)
        let tooMany = Array(repeating: original, count: DockProfile.maximumBackupCount + 1)
        let previous = Data("Previous backup".utf8)
        try previous.write(to: url)
        for (layouts, reason) in [([oversized], "16 MiB"), (tooMany, "5,000")] {
            dock.toolkit.profiles = layouts
            dock.exportProfiles()
            XCTAssertTrue(dock.layoutTransferMessage?.contains(reason) == true)
            XCTAssertEqual(try Data(contentsOf: url), previous)
            try JSONEncoder().encode(layouts).write(to: url)
            dock.toolkit.profiles = [original]
            dock.importProfiles()
            XCTAssertTrue(dock.layoutTransferMessage?.contains(reason) == true)
            XCTAssertEqual(dock.toolkit.profiles.map(\.id), [original.id])
            try previous.write(to: url)
        }
        dock.importProfiles()
        XCTAssertEqual(dock.layoutTransferMessage, "This file is not a valid DockGrove layout export.")
        XCTAssertEqual(dock.toolkit.profiles.map(\.id), [original.id])
        try FileManager.default.removeItem(at: url)
        dock.importProfiles()
        XCTAssertEqual(dock.layoutTransferMessage, "Could not read this backup. Choose an accessible DockGrove layout file.")
        XCTAssertEqual(dock.toolkit.profiles.map(\.id), [original.id])

        let travel = DockProfile(name: "Travel", apps: [], widgets: ["calendar"], accent: "White", size: 48)
        dock.toolkit.profiles = tooMany + [travel]
        dock.exportProfiles(matching: "travel")
        let selected = try JSONDecoder().decode([DockProfile].self, from: Data(contentsOf: url))
        XCTAssertEqual(selected.map(\.id), [travel.id])
        XCTAssertEqual(dock.toolkit.profiles.count, tooMany.count + 1)
    }

    func testCustomAccentSurvivesNamedSwatchesAndRestart() {
        let store = defaults()
        store.set("#EC4A63", forKey: "accent")
        let first = model(store, purchases: false)
        XCTAssertEqual(first.lastCustomAccent, "#EC4A63")
        first.accent = "Mint"
        first.accent = "Coastal Seafoam"
        let reopened = model(store, purchases: false)
        XCTAssertEqual(reopened.accent, "Coastal Seafoam")
        XCTAssertEqual(reopened.lastCustomAccent, "#EC4A63")
        reopened.accent = "#1485B8"
        reopened.accent = "White"
        XCTAssertEqual(reopened.lastCustomAccent, "#1485B8")
    }

    func testProfileNamesAndExplicitUpdatesKeepOrderAndIdentity() throws {
        let dock = model(purchases: false)
        let kit = dock.toolkit
        kit.profileName = "  "
        XCTAssertFalse(dock.saveProfile())
        for name in [" Study ", "Study (2)", "Other"] {
            kit.profileName = name
            XCTAssertTrue(dock.saveProfile())
        }
        let old = kit.profiles
        kit.profileName = "  STUDY\n"
        XCTAssertFalse(dock.saveProfile())
        XCTAssertEqual(kit.profiles.map(\.id), old.map(\.id))
        XCTAssertNil(dock.updateProfile(old[2].id))
        XCTAssertNil(dock.updateProfile(UUID()))
        XCTAssertTrue(dock.saveProfile(asCopy: true))
        XCTAssertEqual(kit.profiles.map(\.name), ["Study", "Study (2)", "Other", "STUDY (3)"])
        dock.accent = "#EC4A63"
        kit.profileName = "sTuDy"
        let previous = try XCTUnwrap(dock.updateProfile(old[0].id))
        XCTAssertEqual(previous.accent, old[0].accent)
        XCTAssertEqual(kit.profiles[0].accent, "#EC4A63")
        XCTAssertEqual(kit.profiles[0].name, "Study")
        XCTAssertEqual(kit.profiles.prefix(3).map(\.id), old.map(\.id))
        XCTAssertTrue(kit.profileName.isEmpty)
    }

    func testStarterSetsPreserveExistingItemsAndUndoAsOneChange() {
        let dock = model(purchases: false)
        dock.toolkit.enabled = ["calculator", "focus", "tasks"]
        let order = ["calculator", "clock", "tasks", "focus"]
        dock.entryOrder = order
        let apps = dock.apps
        XCTAssertTrue(dock.addStarterSet(.study).isEmpty)
        XCTAssertTrue(dock.studioHistory.isEmpty)
        XCTAssertEqual(dock.addStarterSet(.projects), [.files, .notes])
        XCTAssertEqual(dock.toolkit.enabled, ["calculator", "focus", "tasks", "files", "notes"])
        XCTAssertTrue(dock.addStarterSet(.projects).isEmpty)
        XCTAssertEqual(dock.studioHistory.count, 1)
        dock.undoStudioLayout()
        XCTAssertEqual(dock.toolkit.enabled, ["calculator", "focus", "tasks"])
        XCTAssertEqual(dock.entryOrder, order)
        XCTAssertEqual(dock.apps, apps)
        let freeDock = model(purchases: true)
        XCTAssertTrue(freeDock.addStarterSet(.downtime).isEmpty)
        XCTAssertTrue(freeDock.studioHistory.isEmpty)
    }

    func testRedoLayoutPreservesScopeAndBranchesOnlyAfterANewEdit() throws {
        let dock = model(purchases: false)
        dock.apps = []
        dock.toolkit.enabled = []
        dock.entryOrder = []
        dock.showApplicationsStack = true
        dock.redoStudioLayout()
        let first = try makeApp("Paint")
        XCTAssertTrue(dock.placeStudioItem(.init(kind: .app, value: first.id)))
        let pinEdit = dock.studioHistory.last?.id
        dock.setApplicationsStackShown(false)
        XCTAssertEqual(dock.addStarterSet(.study), [.focus, .tasks])
        dock.undoStudioLayout()
        dock.undoStudioLayout()
        dock.undoStudioLayout()
        XCTAssertTrue(dock.apps.isEmpty && dock.toolkit.enabled.isEmpty && dock.showApplicationsStack)
        XCTAssertFalse(dock.layoutUndoManager.canUndo)
        dock.theme = "Pearl"
        dock.setApplicationsStackShown(true)
        XCTAssertTrue(dock.layoutUndoManager.canRedo, "A no-op keeps the redo branch")
        dock.redoStudioLayout()
        XCTAssertEqual(dock.apps, [first])
        XCTAssertEqual(dock.studioHistory.last?.id, pinEdit)
        dock.redoStudioLayout()
        dock.redoStudioLayout()
        XCTAssertFalse(dock.showApplicationsStack)
        XCTAssertEqual(dock.toolkit.enabled, ["focus", "tasks"])
        XCTAssertEqual(dock.theme, "Pearl")
        XCTAssertFalse(dock.layoutUndoManager.canRedo)
        dock.undoStudioLayout()
        XCTAssertEqual(dock.addStarterSet(.projects), [.files, .notes, .calculator])
        XCTAssertFalse(dock.layoutUndoManager.canRedo, "A different edit starts a new branch")
        dock.redoStudioLayout()
        XCTAssertFalse(dock.toolkit.enabled.contains("tasks"))
        for _ in 0..<35 { dock.setApplicationsStackShown(!dock.showApplicationsStack) }
        XCTAssertEqual(dock.studioHistory.count, 30)
        for _ in 0..<30 { dock.undoStudioLayout() }
        XCTAssertTrue(dock.studioHistory.isEmpty)
        XCTAssertFalse(dock.layoutUndoManager.canUndo)
        for _ in 0..<30 { dock.redoStudioLayout() }
        XCTAssertEqual(dock.studioHistory.count, 30)
        XCTAssertFalse(dock.layoutUndoManager.canRedo)
    }

    func testSettingsEditMenuKeepsTypingSeparateFromLayoutHistory() throws {
        let dock = model(purchases: false)
        dock.showApplicationsStack = true
        let window = StudioWindow.make(for: dock, visibleFrame: nil)
        defer { window.close() }
        dock.setApplicationsStackShown(false)
        let undo = Selector(("undo:")), redo = Selector(("redo:"))
        let undoItem = NSMenuItem(title: "Undo", action: undo, keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: redo, keyEquivalent: "z")
        XCTAssertTrue(window.validateMenuItem(undoItem))
        XCTAssertEqual(undoItem.title, dock.layoutUndoManager.undoMenuItemTitle)
        XCTAssertTrue(NSApp.sendAction(undo, to: window, from: nil))
        XCTAssertTrue(dock.showApplicationsStack)
        XCTAssertTrue(window.validateMenuItem(redoItem))
        XCTAssertEqual(redoItem.title, dock.layoutUndoManager.redoMenuItemTitle)
        XCTAssertTrue(NSApp.sendAction(redo, to: window, from: nil))
        XCTAssertFalse(dock.showApplicationsStack)

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.allowsUndo = true
        XCTAssertFalse(window.undoManager === dock.layoutUndoManager)
        editor.insertText("Fox", replacementRange: NSRange(location: 0, length: 0))
        editor.breakUndoCoalescing()
        XCTAssertTrue(NSApp.sendAction(undo, to: window, from: nil))
        XCTAssertEqual(editor.string, "")
        XCTAssertFalse(dock.showApplicationsStack)
        XCTAssertTrue(NSApp.sendAction(redo, to: window, from: nil))
        XCTAssertEqual(editor.string, "Fox")
        let other = NSTextField(frame: NSRect(x: 0, y: 40, width: 160, height: 24))
        window.contentView?.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(other))
        let nextEditor = try XCTUnwrap(other.currentEditor() as? NSTextView)
        nextEditor.allowsUndo = true
        nextEditor.insertText("Cat", replacementRange: nextEditor.selectedRange())
        nextEditor.breakUndoCoalescing()
        XCTAssertTrue(window.validateMenuItem(undoItem))
        XCTAssertTrue(NSApp.sendAction(undo, to: window, from: nil))
        XCTAssertEqual(nextEditor.string, "")
        XCTAssertFalse(window.validateMenuItem(undoItem))
        _ = NSApp.sendAction(undo, to: window, from: nil)
        XCTAssertEqual(field.stringValue, "Fox")
        XCTAssertFalse(dock.showApplicationsStack, "Undo in an empty text history must leave the Dock alone")
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(window.validateMenuItem(undoItem))
        XCTAssertTrue(NSApp.sendAction(undo, to: window, from: nil))
        XCTAssertTrue(dock.showApplicationsStack)
    }

    func testSettingsUsesNativeValidationForOrdinaryWindowCommands() {
        let window = StudioWindow.make(for: model(purchases: false), visibleFrame: nil)
        defer { window.close() }
        let minimize = NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        XCTAssertTrue(window.validateMenuItem(minimize))
        window.styleMask.remove(.miniaturizable)
        XCTAssertFalse(window.validateMenuItem(minimize))
        XCTAssertEqual(minimize.title, "Minimize")
    }

    func testSettingsDisablesLayoutHistoryInATextViewWithoutUndo() {
        let dock = model(purchases: false)
        let window = StudioWindow.make(for: dock, visibleFrame: nil)
        defer { window.close() }
        dock.showApplicationsStack = true
        dock.setApplicationsStackShown(false)
        XCTAssertTrue(dock.layoutUndoManager.canUndo)

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 60))
        text.allowsUndo = false
        window.contentView = text
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertNil(text.undoManager)
        let undo = NSMenuItem(title: "Undo previous action", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo previous action", action: Selector(("redo:")), keyEquivalent: "z")
        XCTAssertFalse(window.validateMenuItem(undo))
        XCTAssertEqual(undo.title, "Undo")
        XCTAssertTrue(NSApp.sendAction(undo.action!, to: window, from: undo))
        XCTAssertFalse(dock.showApplicationsStack)

        dock.undoStudioLayout()
        XCTAssertTrue(dock.layoutUndoManager.canRedo)
        XCTAssertFalse(window.validateMenuItem(redo))
        XCTAssertEqual(redo.title, "Redo")
        XCTAssertTrue(NSApp.sendAction(redo.action!, to: window, from: redo))
        XCTAssertTrue(dock.showApplicationsStack)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(window.validateMenuItem(redo))
    }

    func testApplyingAnEquivalentProfilePreservesRedoAndAutomaticAppearance() throws {
        let dock = model()
        dock.theme = "Automatic"
        dock.accent = "#7A98B6"
        dock.toolkit.edge = "Floating"
        dock.replacingDock = true
        let pin = try makeApp("Portfolio")
        var legacy = DockProfile(name: "Imported", apps: [pin.id, pin.id], widgets: ["focus", "unknown", "focus"], accent: dock.accent, size: 99)
        legacy.edge = "Top"
        legacy.widgetShapes = ["unknown": "square"]
        legacy.widthFraction = .infinity
        var appearanceUpdates = 0
        let token = dock.$theme.dropFirst().sink { _ in appearanceUpdates += 1 }
        defer { token.cancel() }
        dock.applyProfile(legacy)
        XCTAssertEqual(dock.apps, [pin])
        XCTAssertEqual(dock.toolkit.enabled, ["focus"])
        XCTAssertEqual(dock.iconSize, 64)
        XCTAssertEqual(dock.toolbarHeight, 92)
        XCTAssertTrue(dock.fitToolbarToContent)
        XCTAssertEqual(dock.toolkit.edge, "Floating")
        XCTAssertEqual(dock.theme, "Automatic")
        XCTAssertEqual(appearanceUpdates, 0)

        let another = try makeApp("Studio")
        XCTAssertTrue(dock.chooseApp(another, replacing: nil))
        dock.undoStudioLayout()
        let history = dock.studioHistory.map(\.id)
        XCTAssertTrue(dock.layoutUndoManager.canRedo)
        dock.applyProfile(legacy)
        XCTAssertEqual(dock.studioHistory.map(\.id), history)
        XCTAssertTrue(dock.layoutUndoManager.canRedo)
        dock.redoStudioLayout()
        XCTAssertEqual(dock.apps, [pin, another])
        dock.undoStudioLayout()

        legacy.theme = "Glass"
        dock.applyProfile(legacy)
        XCTAssertEqual(dock.theme, "Glass")
        XCTAssertEqual(appearanceUpdates, 1)
        XCTAssertFalse(dock.layoutUndoManager.canRedo)
        dock.undoStudioLayout()
        XCTAssertEqual(dock.theme, "Automatic")
        XCTAssertEqual(dock.lastCustomAccent, "#7A98B6")
        dock.redoStudioLayout()
        XCTAssertEqual(dock.theme, "Glass")
    }

    func testSwitchingSavedLayoutsRestoresAndUndoesBuiltInsAndStyle() throws {
        let dock = model(purchases: false)
        dock.toolkit.profileName = "Morning"
        dock.showClock = true
        dock.entryOrder = ["add", "clock"]
        dock.showUsageCard = true
        dock.showApplicationsStack = true
        dock.theme = "Pearl"
        dock.saveProfile()
        let saved = try XCTUnwrap(dock.toolkit.profiles.last)
        let roundTrip = try JSONDecoder().decode(DockProfile.self, from: JSONEncoder().encode(saved))
        dock.showClock = false
        dock.showUsageCard = false
        dock.showApplicationsStack = false
        dock.theme = "Glass"
        dock.toolkit.edge = "Top"
        dock.applyProfile(roundTrip)
        XCTAssertTrue(dock.showClock && dock.showUsageCard && dock.showApplicationsStack)
        XCTAssertEqual(dock.theme, "Pearl")
        dock.undoStudioLayout()
        XCTAssertFalse(dock.showClock || dock.showUsageCard || dock.showApplicationsStack)
        XCTAssertEqual(dock.theme, "Glass")
        XCTAssertEqual(dock.toolkit.edge, "Top")
        dock.showClock = true
        let legacy = try JSONDecoder().decode(DockProfile.self, from: Data(#"{"name":"Old desk","id":"D7D0EA71-B2EB-4FC1-929E-AF48D34FD0A1","apps":[],"widgets":[],"accent":"Blue","size":48}"#.utf8))
        dock.applyProfile(legacy)
        XCTAssertTrue(dock.entryOrder.isEmpty)
        XCTAssertTrue(dock.showClock)
        XCTAssertFalse(dock.showUsageCard || dock.showApplicationsStack)
    }

    // MARK: Toolkit

    func testToolkitSettingsLockingAndWidgets() async throws {
        let store = defaults()
        let kit = Toolkit(store: store, purchasesEnabled: true)
        kit.autoHide = true; kit.hideOnOverlap = true; kit.screenIndex = 2; kit.clipboardEnabled = true
        XCTAssertTrue(store.bool(forKey: "autoHide"))
        XCTAssertTrue(store.bool(forKey: "hideOnOverlap"))
        XCTAssertEqual(store.integer(forKey: "screenIndex"), 2)

        var changes = 0
        let observation = kit.objectWillChange.sink { changes += 1 }
        kit.pet.objectWillChange.send()
        await settle(0.05)
        XCTAssertGreaterThan(changes, 0)
        observation.cancel()

        XCTAssertFalse(kit.canAccess(.clipboard))
        kit.clipboard = ["x"]
        kit.stopLockedWidgets()
        XCTAssertTrue(kit.clipboard.isEmpty)

        kit.enabled = ["claudeCodeUsage"]
        kit.startEnabledUsage()
        XCTAssertNil(kit.claudeCodeUsage.timer, "Saved premium widgets must not start on the free tier")
        await grant(fullAccess)
        kit.startEnabledUsage()
        XCTAssertNotNil(kit.claudeCodeUsage.timer)
        kit.claudeCodeUsage.stop()

        kit.toggle(.search, false)
        XCTAssertFalse(kit.enabled.contains("search"))

        var chosen = [URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/a"), URL(string: "https://example.com")!]
        kit.chooseFiles = { chosen }
        kit.addFiles()
        XCTAssertEqual(kit.files, ["/tmp/a"])
        chosen = []
        kit.addFiles()
        XCTAssertEqual(kit.files, ["/tmp/a"])
    }

    func testSystemSamplingFollowsAccessEvenWhenAnOldPanelRemainsMounted() async throws {
        let store = defaults()
        store.set(["system"], forKey: "widgets")
        let dock = model(store)
        let kit = dock.toolkit
        let reader = UUID()
        defer { kit.endSystemReading(reader); kit.monitor.stop() }
        XCTAssertFalse(kit.canAccess(.system))
        XCTAssertNil(kit.monitor.timer)
        kit.beginSystemReading(reader, showing: .details)
        XCTAssertNil(kit.monitor.timer)
        XCTAssertTrue(kit.memory.isEmpty && kit.storage.isEmpty)
        await grant(plusAccess)
        await waitUntil { kit.monitor.timer != nil }
        XCTAssertNotNil(kit.monitor.timer)
        XCTAssertFalse(kit.memory.isEmpty)
        kit.monitor.available = true
        kit.monitor.history = [65]
        await grant([])
        await waitUntil { kit.monitor.timer == nil }
        XCTAssertNil(kit.monitor.timer)
        XCTAssertFalse(kit.monitor.available)
        XCTAssertTrue(kit.monitor.history.isEmpty, "Reopening cannot present an old reading as current")
        kit.beginSystemReading(reader, showing: .details)
        kit.enabled.append("tasks")
        XCTAssertNil(kit.monitor.timer, "A late appearance cannot restart a locked System panel")
    }

    func testIdleToolkitNeedsFourTimerEventsPerMinute() async throws {
        var elapsed: TimeInterval = 0
        let start = Date()
        let kit = Toolkit(store: defaults(), purchasesEnabled: true, uptime: { elapsed }, focusClock: { start.addingTimeInterval(elapsed) })
        let timer = try XCTUnwrap(kit.tick)
        XCTAssertNil(kit.github.timer)
        XCTAssertNil(kit.openaiUsage.timer)
        XCTAssertNil(kit.anthropicUsage.timer)
        XCTAssertNil(kit.cursorUsage.timer)
        var drinkReminders = 0
        kit.utilities.chime = { drinkReminders += 1 }
        kit.utilities.waterReminder = true
        kit.utilities.nextDrink = .distantPast
        var events = 0, careUpdates = 0
        let observation = kit.pet.$state.dropFirst().sink { _ in careUpdates += 1 }
        defer { observation.cancel(); timer.invalidate() }
        while elapsed + timer.timeInterval <= 60 {
            elapsed += timer.timeInterval
            events += 1
            timer.fire()
            await settle(0.002)
        }
        XCTAssertEqual(careUpdates, 4, "Companion care still advances every 15 seconds")
        XCTAssertEqual(drinkReminders, 1)
        XCTAssertTrue(kit.utilities.waterDue)
        XCTAssertEqual(timer.timeInterval, 15)
        XCTAssertEqual(events, 4)
        XCTAssertGreaterThanOrEqual(timer.tolerance, 1)
    }

    func testToolkitMaintainsCareDeadlinesAcrossFocusChangesAndLateDelivery() throws {
        var elapsed: TimeInterval = 0
        let start = Date()
        let kit = Toolkit(store: defaults(), uptime: { elapsed }, focusClock: { start.addingTimeInterval(elapsed) })
        var careTimes: [TimeInterval] = []
        let observation = kit.pet.$state.dropFirst().sink { _ in careTimes.append(elapsed) }
        defer { observation.cancel(); kit.tick?.invalidate() }
        func checkFirstFire(in delay: TimeInterval, after change: () -> Void) throws {
            let earliest = Date(timeIntervalSinceNow: delay)
            change()
            let latest = Date(timeIntervalSinceNow: delay)
            let fireDate = try XCTUnwrap(kit.tick).fireDate
            XCTAssertGreaterThanOrEqual(fireDate.timeIntervalSince(earliest), -0.002)
            XCTAssertLessThanOrEqual(fireDate.timeIntervalSince(latest), 0.002)
        }
        let idle = try XCTUnwrap(kit.tick)
        elapsed = 14.75
        try checkFirstFire(in: 0.25, after: kit.toggleTimer)
        let active = try XCTUnwrap(kit.tick)
        XCTAssertFalse(idle.isValid)
        XCTAssertEqual(active.timeInterval, 1)
        elapsed = 15
        active.fire()
        elapsed = 16
        active.fire()
        XCTAssertEqual(kit.seconds, 1_499)
        elapsed = 18
        try checkFirstFire(in: 12, after: kit.toggleTimer)
        let paused = try XCTUnwrap(kit.tick)
        XCTAssertFalse(active.isValid)
        XCTAssertEqual(paused.timeInterval, 15)
        elapsed = 25
        kit.toggleTimer()
        elapsed = 27
        try checkFirstFire(in: 3) { kit.resetTimer(5) }
        elapsed = 30.2
        kit.tick?.fire()
        elapsed = 105.4
        kit.tick?.fire()
        kit.tick?.fire()
        XCTAssertEqual(careTimes, [15, 30.2, 105.4], "A delayed wake performs one care update")
        elapsed = 106
        kit.toggleTimer()
        elapsed = 107
        try checkFirstFire(in: 13, after: kit.toggleTimer)
        elapsed = 121
        try checkFirstFire(in: 0, after: kit.toggleTimer)
    }

    func testClipboardCadenceFollowsPermissionAndIgnoresCopiesMadeWhileLocked() async throws {
        let store = defaults()
        let dock = model(store)
        let kit = dock.toolkit
        let board = NSPasteboard(name: .init("AdaptiveTimer." + UUID().uuidString))
        defer { board.releaseGlobally() }
        kit.pasteboard = board
        kit.clipboardEnabled = true
        XCTAssertEqual(kit.tick?.timeInterval, 15)
        board.clearContents(); board.setString("Before access", forType: .string)
        await grant(plusAccess)
        await waitUntil { kit.tick?.timeInterval == 1 }
        let active = try XCTUnwrap(kit.tick)
        XCTAssertEqual(active.timeInterval, 1)
        active.fire()
        XCTAssertTrue(kit.clipboard.isEmpty)
        board.clearContents(); board.setString("Captured", forType: .string)
        active.fire()
        XCTAssertEqual(kit.clipboard, ["Captured"])
        kit.toggleTimer()
        XCTAssertTrue(kit.tick === active, "Focus and the clipboard share a single fast timer")
        await grant([])
        await waitUntil { kit.clipboard.isEmpty }
        XCTAssertTrue(kit.clipboard.isEmpty)
        XCTAssertTrue(kit.tick === active, "Focus keeps its one-second cadence after a clipboard downgrade")
        kit.toggleTimer()
        XCTAssertEqual(kit.tick?.timeInterval, 15)
        XCTAssertFalse(active.isValid)
        board.clearContents(); board.setString("While locked", forType: .string)
        await grant(plusAccess)
        await waitUntil { kit.tick?.timeInterval == 1 }
        kit.tick?.fire()
        XCTAssertTrue(kit.clipboard.isEmpty)
        kit.clipboardEnabled = false
        XCTAssertEqual(kit.tick?.timeInterval, 15)
        kit.clipboardEnabled = true
        let reopened = Toolkit(store: store, purchasesEnabled: true)
        XCTAssertFalse(reopened.clipboardEnabled, "Capture requires consent again after relaunch")
        XCTAssertEqual(reopened.tick?.timeInterval, 15)
    }

    func testClearHistoryDiscardsPendingCopiesAndPreservesThePasteboard() async {
        await grant(plusAccess)
        let model = DockModel(defaults: defaults(), purchasesEnabled: true)
        widgetsIsolate(model)
        let kit = model.toolkit
        let board = kit.pasteboard
        defer { board.releaseGlobally() }
        func copy(_ text: String) {
            board.clearContents()
            XCTAssertTrue(board.setString(text, forType: .string))
        }
        let copyEffect = WidgetEffects { effect in
            guard case .copy(let text) = effect else { return false }
            copy(text)
            return true
        }
        kit.clipboardEnabled = true
        kit.tick?.invalidate() // Advance past each user action deterministically.
        copy("First entry")
        kit.tickNow()
        copy("Second entry")
        kit.tickNow()
        XCTAssertEqual(kit.clipboard, ["Second entry", "First entry"])

        let panel = WidgetHost(WidgetsContentsHost(kind: .clipboard, model: model, kit: kit)
            .environment(\.widgetEffects, copyEffect))
        defer { panel.close() }
        panel.press("First entry")
        let copied = board.changeCount
        panel.press("Clear history")
        XCTAssertTrue(kit.clipboard.isEmpty)
        kit.tickNow()
        XCTAssertTrue(kit.clipboard.isEmpty, "A copy made before Clear history must stay cleared")
        XCTAssertEqual(board.changeCount, copied)
        XCTAssertEqual(board.string(forType: .string), "First entry")
        XCTAssertTrue(kit.clipboardEnabled)
        panel.press("Clear history")
        kit.tickNow()
        XCTAssertTrue(kit.clipboard.isEmpty)

        copy("First entry") // An intentional later copy of the same text belongs in the list.
        kit.tickNow()
        XCTAssertEqual(kit.clipboard, ["First entry"])
        copy("Third entry")
        kit.tickNow()
        XCTAssertEqual(kit.clipboard, ["Third entry", "First entry"])
        kit.clipboardEnabled = false
        copy("Copied while paused")
        let paused = board.changeCount
        panel.press("Clear history")
        kit.tickNow()
        XCTAssertTrue(kit.clipboard.isEmpty)
        XCTAssertFalse(kit.clipboardEnabled)
        XCTAssertEqual(board.changeCount, paused)
        XCTAssertEqual(board.string(forType: .string), "Copied while paused")
        kit.clipboardEnabled = true
        kit.tickNow()
        XCTAssertTrue(kit.clipboard.isEmpty)
    }

    func testToolkitTickTimerAndClipboard() async throws {
        let kit = Toolkit(store: defaults(), purchasesEnabled: true)
        kit.focusEnd = Date().addingTimeInterval(-1)
        kit.tickNow()
        XCTAssertTrue(kit.focusFinished)
        XCTAssertNil(kit.focusEnd)
        for _ in 0..<15 { kit.tickNow() }
        kit.tick?.fire(); await settle(0.05)

        await grant(plusAccess)
        let board = NSPasteboard(name: NSPasteboard.Name("CoreModel." + UUID().uuidString))
        defer { board.releaseGlobally() }
        kit.pasteboard = board
        kit.clipboardEnabled = true
        board.clearContents(); board.setString("first", forType: .string)
        kit.tickNow()
        board.clearContents(); board.setString("second", forType: .string)
        kit.tickNow()
        board.clearContents(); board.setString("first", forType: .string)
        kit.tickNow()
        XCTAssertEqual(kit.clipboard, ["first", "second"])
        board.clearContents()
        board.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], owner: nil)
        board.setString("secret", forType: .string)
        kit.tickNow()
        XCTAssertEqual(kit.clipboard, ["first", "second"])
    }

    func testFocusRestoresRunningAndPausedSessionsAndCreditsAnElapsedSessionOnce() throws {
        let store = defaults()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func reopen() -> Toolkit { Toolkit(store: store, focusClock: { now }) }
        var kit = reopen()
        kit.resetTimer(5)
        kit.toggleTimer()
        now.addTimeInterval(45.4)
        kit = reopen()
        XCTAssertEqual(kit.seconds, 255)
        XCTAssertEqual(kit.tick?.timeInterval, 1)
        XCTAssertEqual(kit.focusActionTitle, "Pause")

        now.addTimeInterval(61)
        kit.toggleTimer() // Pause before the next one-second UI tick.
        XCTAssertEqual(kit.seconds, 194)
        now.addTimeInterval(120)
        kit = reopen()
        XCTAssertEqual(kit.seconds, 194)
        XCTAssertEqual(kit.tick?.timeInterval, 15)
        XCTAssertEqual(kit.focusActionTitle, "Resume")
        let count = kit.pet.state.sessions
        kit.toggleTimer()
        now.addTimeInterval(195)
        kit = reopen()
        XCTAssertTrue(kit.focusFinished)
        XCTAssertEqual(kit.tick?.timeInterval, 15)
        XCTAssertEqual(kit.pet.state.sessions, count + 1)
        kit = reopen()
        kit.tickNow()
        XCTAssertEqual(kit.pet.state.sessions, count + 1)
        kit.toggleTimer()
        XCTAssertEqual(kit.seconds, 300, "Repeat uses the selected duration")
        now.addTimeInterval(300)
        kit.toggleTimer()
        XCTAssertTrue(kit.focusFinished)
        XCTAssertNil(kit.focusEnd, "Pausing at the deadline cannot restart the session")

        store.set(Data(#"{"duration":-1,"remaining":5,"paused":false,"finished":false}"#.utf8), forKey: "focusSession")
        kit = reopen()
        XCTAssertNil(kit.focusEnd)
        XCTAssertEqual(kit.seconds, 1_500)
        XCTAssertEqual(kit.focusActionTitle, "Start")
    }

    func testShelfFollowsMovesAndSeparatesAReplacementAtTheOldName() async throws {
        let store = defaults()
        let kit = Toolkit(store: store)
        let original = directory.appendingPathComponent("Sketch.txt")
        let moved = directory.appendingPathComponent("Drawing.txt")
        try Data("first".utf8).write(to: original)
        let volumeWithoutUUID = try XCTUnwrap(ShelfFileReference.Identity(at: original, volumeUUID: { _ in nil }))
        let attributes = try FileManager.default.attributesOfItem(atPath: original.path)
        XCTAssertEqual(volumeWithoutUUID.volume, (attributes[.systemNumber] as? NSNumber)?.stringValue)
        kit.addFile(original)
        try FileManager.default.moveItem(at: original, to: moved)
        try Data("new".utf8).write(to: original)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(kit.shelfFile(at: original.path)), encoding: .utf8), "first")
        kit.addFile(original)
        XCTAssertEqual(kit.files.map { URL(fileURLWithPath: $0).lastPathComponent }, ["Drawing.txt", "Sketch.txt"])
        let reopened = Toolkit(store: store)
        let movedKey = try XCTUnwrap(reopened.files.first)
        let refreshed = await reopened.refreshShelfFile(movedKey)
        XCTAssertEqual(refreshed?.resolvingSymlinksInPath(), moved.resolvingSymlinksInPath())
        let editor = try FileHandle(forWritingTo: moved)
        try editor.write(contentsOf: Data("saved edit".utf8))
        try editor.close()
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(reopened.shelfFile(at: movedKey)), encoding: .utf8), "saved edit")
        _ = await reopened.refreshShelfFile(movedKey)
        let afterEditing = directory.appendingPathComponent("Edited drawing.txt")
        try FileManager.default.moveItem(at: moved, to: afterEditing)
        try Data("different file".utf8).write(to: moved)
        let tracked = await reopened.refreshShelfFile(movedKey)
        XCTAssertEqual(tracked?.resolvingSymlinksInPath(), afterEditing.resolvingSymlinksInPath())
        reopened.removeShelfFiles([afterEditing.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: afterEditing.path))
    }

    func testShelfRecognizesCoordinatedDocumentSavesAndUpgradesOlderShortcuts() async throws {
        let store = defaults()
        let document = directory.appendingPathComponent("Tracked.txt")
        let draft = directory.appendingPathComponent("Save in progress.txt")
        try Data("draft".utf8).write(to: document)
        XCTAssertEqual(chflags(document.path, UInt32(UF_TRACKED)), 0)
        let reference = try XCTUnwrap(ShelfFileReference(url: document))
        let stamp = try XCTUnwrap(reference.documentStamp)
        var oldRecord = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reference)) as? [String: Any])
        oldRecord.removeValue(forKey: "documentStamp")
        store.set([document.path], forKey: "shelfFiles")
        store.set(try JSONSerialization.data(withJSONObject: [document.path: oldRecord]), forKey: "shelfReferences")
        let kit = Toolkit(store: store)
        XCTAssertNil(kit.shelfReferences[document.path]?.documentStamp)
        _ = await kit.refreshShelfFile(document.path)
        XCTAssertEqual(kit.shelfReferences[document.path]?.documentStamp, stamp)

        try Data("saved by the editor".utf8).write(to: draft)
        _ = try FileManager.default.replaceItemAt(document, withItemAt: draft)
        let replacement = try XCTUnwrap(ShelfFileReference(url: document))
        XCTAssertNotEqual(replacement.identity, reference.identity)
        XCTAssertEqual(replacement.documentStamp, stamp)
        let saved = try XCTUnwrap(kit.shelfFile(at: document.path))
        XCTAssertEqual(try Data(contentsOf: saved), Data("saved by the editor".utf8))
        XCTAssertEqual(saved.path, document.path)
        _ = await kit.refreshShelfFile(document.path)
        XCTAssertEqual(kit.files, [document.path])
        XCTAssertEqual(Toolkit(store: store).shelfReferences[document.path]?.identity, replacement.identity)
        let moved = directory.appendingPathComponent("Final.txt")
        try FileManager.default.moveItem(at: document, to: moved)
        XCTAssertEqual(kit.shelfFile(at: document.path)?.standardizedFileURL, moved.standardizedFileURL)
    }

    func testShelfRequiresReselectionForAmbiguousSameNameReplacements() async throws {
        for atomicSave in [false, true] {
            let store = defaults()
            let kit = Toolkit(store: store)
            let document = directory.appendingPathComponent(atomicSave ? "Atomic.txt" : "Deleted.txt")
            let other = directory.appendingPathComponent("Keep-" + document.lastPathComponent)
            try Data("original".utf8).write(to: document)
            try Data("keep".utf8).write(to: other)
            XCTAssertEqual(chflags(document.path, UInt32(UF_TRACKED)), 0)
            kit.addFile(document)
            kit.addFile(other)
            let original = try XCTUnwrap(kit.shelfReferences[document.path])
            var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
            record.removeValue(forKey: "identity")
            let bookmarkOnly = try JSONDecoder().decode(ShelfFileReference.self, from: JSONSerialization.data(withJSONObject: record))
            XCTAssertEqual(bookmarkOnly.resolve()?.standardizedFileURL, document.standardizedFileURL)
            if atomicSave {
                try Data("new contents".utf8).write(to: document, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: document)
                try Data("different document".utf8).write(to: document)
            }
            let newFile = try XCTUnwrap(ShelfFileReference(url: document))
            XCTAssertNotEqual(original.identity, newFile.identity)
            XCTAssertNotEqual(original.documentStamp, newFile.documentStamp)
            XCTAssertNil(bookmarkOnly.resolve(), "A stale bookmark alone cannot identify a new file at the former name")
            XCTAssertNil(kit.shelfFile(at: document.path))
            let unavailable = await kit.refreshShelfFile(document.path)
            XCTAssertNil(unavailable)
            let reopened = Toolkit(store: store)
            XCTAssertNil(reopened.shelfFile(at: document.path))
            XCTAssertEqual(reopened.shelfReferences[document.path], original)
            XCTAssertTrue(reopened.reconnectShelfFile(document.path, to: document))
            XCTAssertEqual(reopened.shelfReferences[document.path]?.identity, newFile.identity)
            XCTAssertEqual(reopened.files, [document.path, other.path])
            XCTAssertEqual(Toolkit(store: store).shelfFile(at: document.path)?.path, document.path)
        }
    }

    func testShelfSharesTheOriginalEvenWhenFinderReusesItsOldName() async throws {
        let original = directory.appendingPathComponent("To share.txt")
        let moved = directory.appendingPathComponent("Renamed for sharing.txt")
        try Data("chosen document".utf8).write(to: original)
        let store = defaults()
        let kit = Toolkit(store: store)
        kit.addFile(original)
        let reference = try XCTUnwrap(kit.shelfReferences[original.path])
        func exportedURL(_ reference: ShelfFileReference) async throws -> URL {
            let provider = NSItemProvider()
            provider.register(reference)
            return try await withCheckedThrowingContinuation { done in
                _ = provider.loadTransferable(type: URL.self) { done.resume(with: $0) }
            }
        }
        try FileManager.default.moveItem(at: original, to: moved)
        try Data("unrelated document".utf8).write(to: original)
        let shared = try await exportedURL(reference)
        XCTAssertEqual(try String(contentsOf: shared, encoding: .utf8), "chosen document")
        try FileManager.default.removeItem(at: moved)
        let unavailable = await kit.refreshShelfFile(original.path)
        XCTAssertNil(unavailable)
        let refreshed = try XCTUnwrap(Toolkit(store: store).shelfReferences[original.path])
        for snapshot in [reference, refreshed] {
            do {
                _ = try await exportedURL(snapshot)
                XCTFail("Refreshing a shortcut or handing it to Share must not send an unrelated replacement")
            } catch { XCTAssertTrue(FileManager.default.fileExists(atPath: original.path)) }
        }
    }

    func testUndoShelfRemovalPreservesLaterAdditionsAndRestoresTracking() throws {
        let kit = Toolkit(store: defaults())
        let urls = ["A", "B", "C"].map { directory.appendingPathComponent($0) }
        for url in urls { try Data(url.lastPathComponent.utf8).write(to: url) }
        kit.addFile(urls[0]); kit.addFile(urls[1])
        kit.removeShelfFiles(Set(kit.files))
        XCTAssertEqual(kit.shelfUndoTitle, "Undo clear")
        kit.addFile(urls[2])
        kit.undoShelfRemoval()
        XCTAssertEqual(kit.files, urls.map(\.path))
        XCTAssertNil(kit.shelfUndoTitle)
        kit.removeShelfFiles([urls[1].path])
        XCTAssertEqual(kit.shelfUndoTitle, "Undo removal")
        let moved = directory.appendingPathComponent("Renamed")
        try FileManager.default.moveItem(at: urls[1], to: moved)
        kit.addFile(moved)
        kit.undoShelfRemoval()
        XCTAssertEqual(kit.files.count, 3, "An explicitly re-added file is never duplicated")
        XCTAssertFalse(kit.files.contains(urls[1].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    func testLegacyAndMissingShelfShortcutsReconnectWithoutLosingOrder() async throws {
        let store = defaults()
        let missing = directory.appendingPathComponent("Missing.txt")
        let existing = directory.appendingPathComponent("Existing.txt")
        let located = directory.appendingPathComponent("Located.txt")
        try Data("original".utf8).write(to: existing)
        try Data("restored".utf8).write(to: located)
        store.set([missing.path, existing.path], forKey: "shelfFiles")
        let kit = Toolkit(store: store)
        XCTAssertEqual(kit.shelfFile(at: existing.path)?.path, existing.path)
        XCTAssertNil(kit.shelfFile(at: missing.path))
        XCTAssertFalse(kit.reconnectShelfFile(missing.path, to: existing), "An unmounted legacy row already owns this path")
        XCTAssertEqual(kit.files, [missing.path, existing.path])
        let absent = await kit.refreshShelfFile(missing.path)
        XCTAssertNil(absent)
        let found = await kit.refreshShelfFile(existing.path)
        XCTAssertEqual(found?.path, existing.path)
        XCTAssertFalse(kit.reconnectShelfFile(missing.path, to: existing))
        XCTAssertFalse(kit.reconnectShelfFile(missing.path, to: missing))
        XCTAssertEqual(kit.files, [missing.path, existing.path])
        XCTAssertTrue(kit.reconnectShelfFile(missing.path, to: located))
        XCTAssertEqual(Toolkit(store: store).files, [located.path, existing.path])
        XCTAssertEqual(kit.lastKnownShelfURL(located.path).path, located.path)
    }

    func testToolkitApplicationScanAndWeather() async throws {
        let kit = Toolkit(store: defaults(), purchasesEnabled: true)
        let other = directory.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try makeApp("beta"); _ = try makeApp("Alpha"); _ = try makeApp("Beta", in: other)
        kit.applicationRoots = [directory.path, directory.appendingPathComponent("absent").path]
        kit.appIndexStore = AppIndexStore(url: nil)
        kit.scanApplications(now: 10)
        kit.scanApplications(force: true, now: 10) // Coalesces while scanning.
        await waitUntil { !kit.scanningApps }
        XCTAssertEqual(kit.applications.map(\.url.lastPathComponent).prefix(4), ["Alpha.app", "Beta.app", "beta.app", "Finder.app"])
        let added = try makeApp("NewArrival")
        kit.scanApplications(now: 11)
        XCTAssertFalse(kit.scanningApps, "Reopening a picker should reuse a recent catalog")
        XCTAssertNil(kit.appIndex.app(atPath: added.id))
        kit.scanApplications(force: true, now: 12)
        await waitUntil { !kit.scanningApps }
        XCTAssertNotNil(kit.appIndex.app(atPath: added.id), "Explicit Refresh discovers a just-installed app immediately")
        try FileManager.default.removeItem(at: added.url)
        kit.scanApplications(now: 28)
        await waitUntil { !kit.scanningApps }
        XCTAssertNil(kit.appIndex.app(atPath: added.id), "Normal browsing reconciles removals after the short reuse interval")
        XCTAssertEqual(kit.applications.count, 4)

        let snapshot = WeatherSnapshot(city: "Paris", temperature: .init(value: 20, unit: .celsius), apparentTemperature: .init(value: 19, unit: .celsius), condition: "Clear", symbolName: "sun.max", date: Date(), attributionURL: URL(string: "https://example.com")!, lightMarkURL: URL(string: "https://example.com/l")!, darkMarkURL: URL(string: "https://example.com/d")!)
        kit.weatherFetch = { _ in snapshot }
        kit.weatherLocale = Locale(identifier: "en_US")
        kit.weatherCity = "Paris"
        kit.fetchWeather()
        await waitUntil { kit.weatherSnapshot != nil }
        XCTAssertEqual(kit.weatherText, "68°F")
        kit.weatherLocale = Locale(identifier: "en_GB")
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        await waitUntil { kit.weatherText == "20°C" }
        XCTAssertTrue(kit.weatherDetail.contains("Feels like 19°C"))
        kit.weatherSnapshot = nil
        await kit.loadWeather()
        XCTAssertNotNil(kit.weatherSnapshot)
    }

    // MARK: Remaining model and toolkit surface

    func testModelAppearanceGeometryAndOrdering() throws {
        let store = defaults()
        let model = model(store)
        model.showClock = false; model.theme = "Pearl"; model.widthFraction = 0.5; model.notchEnabled = true
        model.notchWidth = -10; model.alignment = 0.2; model.elevation = 0.3; model.albumColors = false; model.showUsageCard = false
        XCTAssertEqual(store.object(forKey: "notchWidth") as? Double, model.notchWidth)
        XCTAssertEqual(store.string(forKey: "theme"), "Pearl")
        _ = model.color
        model.accent = "Blue"; _ = model.color
        model.theme = "Glass"; _ = model.color
        XCTAssertEqual(model.scheme, .dark)
        XCTAssertGreaterThan(model.dockHeight, model.barHeight)
        XCTAssertGreaterThan(model.barHeight, model.tileHeight)
        XCTAssertGreaterThan(model.toolbarWidth(screenWidth: 1200, widths: [100, 200]), 0)
        model.fitToolbarToContent = false
        XCTAssertGreaterThan(model.toolbarWidth(screenWidth: 1200, widths: [100]), 0)
        XCTAssertEqual(model.screenID, "")
        if let screen = NSScreen.screens.first {
            XCTAssertFalse(DockModel.displayID(screen).isEmpty)
            model.screenID = DockModel.displayID(screen)
            XCTAssertEqual(model.selectedScreen, screen)
        }
        model.screenID = "unknown"
        XCTAssertEqual(model.selectedScreen == nil, NSScreen.screens.isEmpty)

        let a = try makeApp("Alpha"), b = try makeApp("Beta"), c = try makeApp("Gamma")
        model.apps = [a, b, c]
        XCTAssertEqual(a.name, "Alpha")
        XCTAssertGreaterThan(a.icon.size.width, 0)
        XCTAssertNil(model.runningApplication(a))
        model.toolkit.enabled = ["search", "bogus"]
        model.entryOrder = ["removed-entry"]
        model.moveEntry("app:" + c.id, onto: "app:" + a.id)
        XCTAssertEqual(model.entryOrder.first, "removed-entry", "a temporarily unavailable tile retains its saved slot")
        XCTAssertEqual(model.orderedEntries.first?.id, "app:" + c.id)
        model.reorder(c.id, before: b)
        XCTAssertEqual(model.apps, [a, c, b])
        model.reorder(c.id, before: c)
        model.reorder(b.id, before: a)
        XCTAssertEqual(model.apps, [b, a, c])
        model.remove(a)
        XCTAssertEqual(model.apps, [b, c])
        model.undoStudioLayout()
        XCTAssertEqual(model.apps.count, 3)
    }

    func testLinkedAppPinsRecognizeTheirRunningWindowsAndAvoidDuplicateTiles() async throws {
        let first = try makeApp("Notes")
        let other = try makeApp("Notes", in: directory.appendingPathComponent("Other"))
        let link = directory.appendingPathComponent("Pinned Notes.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first.url)
        let pinned = DockApp(url: link)
        let firstProcess = ModelRunningApplication(), otherProcess = ModelRunningApplication()
        firstProcess.appURL = first.url
        otherProcess.appURL = other.url
        let saved = DockSystemEffect.runningApplications
        defer { DockSystemEffect.runningApplications = saved }
        DockSystemEffect.runningApplications = { [otherProcess, firstProcess, firstProcess] }
        let dock = model()
        dock.toolkit.showRunning = true
        dock.apps = [pinned]

        XCTAssertTrue(dock.runningApplication(pinned) === firstProcess)
        XCTAssertEqual(dock.runningApps, [other], "Another installation with the same name is a separate app")
        XCTAssertEqual(dock.orderedEntries.filter { $0.id == "app:" + pinned.id }.count, 1)
        XCTAssertFalse(dock.orderedEntries.contains { $0.id == "app:" + first.id })
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other.url)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        await waitUntil { dock.runningApplication(pinned) === otherProcess }
        XCTAssertTrue(dock.runningApplication(pinned) === otherProcess)
        XCTAssertEqual(dock.runningApps, [first])
        XCTAssertEqual(dock.apps, [pinned], "The saved pin keeps its original URL and position")
    }

    func testPinningAnApplicationThroughTwoPathsKeepsItsOriginalShortcutAndUndo() throws {
        let target = try makeApp("Editor")
        let secondInstall = try makeApp("Editor", in: directory.appendingPathComponent("Other"))
        let link = directory.appendingPathComponent("Work Editor.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target.url)
        let shortcut = DockApp(url: link)
        let dock = model()
        dock.apps = []
        dock.toolkit.showRunning = false
        XCTAssertEqual(dock.pinDroppedApplications([link, target.url, secondInstall.url]), shortcut)
        XCTAssertEqual(dock.apps, [shortcut, secondInstall])
        XCTAssertEqual(dock.defaults.stringArray(forKey: "apps"), [shortcut.id, secondInstall.id])
        XCTAssertEqual(DockApp.savedApps([shortcut.id, target.id, secondInstall.id]), [shortcut, secondInstall])
        let change = dock.studioHistory.last?.id
        XCTAssertEqual(dock.pinDroppedApplications([target.url]), shortcut, "Return the existing tile so it can be shown on its page")
        XCTAssertFalse(dock.chooseApp(target, replacing: secondInstall))
        let installedItem = DockStudioItem(kind: .app, value: target.id)
        XCTAssertTrue(dock.studioItemVisibility(installedItem).wrappedValue)
        XCTAssertFalse(dock.placeStudioItem(installedItem))
        XCTAssertFalse(dock.placeStudioItem(installedItem, before: "app:" + shortcut.id))
        XCTAssertEqual(dock.studioHistory.last?.id, change)
        XCTAssertEqual(dock.apps, [shortcut, secondInstall])
        dock.studioItemVisibility(installedItem).wrappedValue = false
        XCTAssertEqual(dock.apps, [secondInstall])
        dock.undoStudioLayout()
        XCTAssertEqual(dock.apps, [shortcut, secondInstall])
        let index = AppSearchIndex([.init(path: target.id, name: "Editor"), .init(path: secondInstall.id, name: "Editor")])
        XCTAssertEqual(index.record(for: shortcut)?.path, target.id)
        XCTAssertEqual(index.search("", includingPins: [shortcut, target, secondInstall]), [shortcut, secondInstall])
        for query in ["Work Editor", "WE", "Work", "ork E", "ed wo"] {
            XCTAssertEqual(index.search(query, includingPins: [shortcut]), [shortcut], query)
        }
        XCTAssertEqual(index.recordingLaunch(of: shortcut, query: "office")?.search("office"), [target])
        dock.undoStudioLayout()
        XCTAssertTrue(dock.apps.isEmpty)
    }

    func testGenuineFinderAliasesPinTheirApplicationAndIgnoreNonApplications() throws {
        let target = try makeApp("Paper")
        let second = try makeApp("Other")
        let note = directory.appendingPathComponent("note.txt")
        try Data("example".utf8).write(to: note)
        func alias(to url: URL, named name: String) throws -> URL {
            let path = directory.appendingPathComponent(name)
            let bookmark = try url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
            try URL.writeBookmarkData(bookmark, to: path)
            XCTAssertEqual(try path.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile, true)
            return path
        }
        let shortcut = try alias(to: target.url, named: "My notebook")
        let documentAlias = try alias(to: note, named: "My note.app")
        let dock = model()
        dock.apps = []
        dock.toolkit.showRunning = false
        dock.chooseApplicationFile = { _ in shortcut }
        let picked = try XCTUnwrap(dock.pickApplicationFile())
        XCTAssertEqual(picked, target, "The chooser should name the application being added")
        XCTAssertTrue(dock.chooseApp(picked, replacing: nil))
        XCTAssertEqual(dock.apps, [target])
        let change = dock.studioHistory.last?.id
        XCTAssertNil(dock.pinDroppedApplications([try XCTUnwrap(URL(string: "https://example.invalid/Paper.app"))]))
        XCTAssertFalse(dock.removeStudioItem(DockStudioItem(kind: .app, value: "Paper.app")))
        XCTAssertEqual(dock.pinDroppedApplications([note, documentAlias, shortcut]), target)
        XCTAssertFalse(dock.chooseApp(DockApp(url: shortcut), replacing: target))
        XCTAssertEqual(dock.studioHistory.last?.id, change)
        dock.undoStudioLayout()
        XCTAssertTrue(dock.apps.isEmpty)
        XCTAssertEqual(dock.pinDroppedApplications([shortcut, target.url, second.url]), target)
        XCTAssertEqual(dock.apps, [target, second])
        let aliasItem = DockStudioItem(kind: .app, value: shortcut.standardizedFileURL.path)
        XCTAssertTrue(dock.removeStudioItem(aliasItem))
        XCTAssertEqual(dock.apps, [second])
        XCTAssertTrue(dock.placeStudioItem(aliasItem, before: "app:" + second.id))
        XCTAssertEqual(dock.apps, [target, second])
        try FileManager.default.removeItem(at: target.url)
        let afterRemoval = dock.studioHistory.last?.id
        XCTAssertNil(dock.pinDroppedApplications([shortcut, documentAlias, note]))
        XCTAssertEqual(dock.studioHistory.last?.id, afterRemoval)
        let missingPin = DockStudioItem(kind: .app, value: target.id)
        XCTAssertTrue(dock.studioItemVisibility(missingPin).wrappedValue)
        XCTAssertTrue(dock.removeStudioItem(missingPin), "A user can still remove a disconnected pin")
        XCTAssertEqual(dock.apps, [second])
    }

    func testPinningRechecksARetargetedLinkWithoutMovingItsOriginalTile() throws {
        let first = try makeApp("Old")
        let second = try makeApp("New")
        let link = directory.appendingPathComponent("Current.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first.url)
        let pin = DockApp(url: link), dock = model()
        dock.apps = [pin]
        let linksFolder = directory.appendingPathComponent("Shortcuts")
        try FileManager.default.createDirectory(at: linksFolder, withIntermediateDirectories: true)
        let indexedLink = linksFolder.appendingPathComponent("Listed.app")
        try FileManager.default.createSymbolicLink(at: indexedLink, withDestinationURL: first.url)
        let scanned = AppSearchIndex(Toolkit.applicationRecords([linksFolder.path]))
        XCTAssertEqual(scanned.search("Listed", includingPins: [first]), [first])
        XCTAssertEqual(scanned.search("Old", includingPins: [first]), [first])
        XCTAssertEqual(dock.pinDroppedApplications([first.url]), pin)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second.url)
        XCTAssertEqual(dock.pinDroppedApplications([second.url]), pin)
        XCTAssertEqual(dock.pinDroppedApplications([first.url]), first)
        XCTAssertEqual(dock.apps, [pin, first])
        dock.undoStudioLayout()
        XCTAssertEqual(dock.apps, [pin])
    }

    func testLiveLaunchOfMissingApplicationReportsFailure() async {
        // Exercise the production callback without starting an app or showing a prompt.
        let error: Error? = await withCheckedContinuation { continuation in
            DockModel.launch(directory.appendingPathComponent("Missing.app")) { error in
                continuation.resume(returning: error)
            }
        }
        XCTAssertNotNil(error)
    }

    func testDockModifierClicksRevealHideAndKeepChooserLaunchesOrdinary() async throws {
        let model = model(), app = try makeApp("Modifiers")
        let running = ModelRunningApplication(); running.appURL = app.url; running.fakeActive = true
        let savedEffects = DockSystemEffect.handler, savedModifiers = DockSystemEffect.modifiers
        let savedRunning = DockSystemEffect.runningApplications
        defer { DockSystemEffect.handler = savedEffects; DockSystemEffect.modifiers = savedModifiers; DockSystemEffect.runningApplications = savedRunning }
        var effects: [DockSystemEffect] = [], launched: [URL] = []
        var modifiers: NSEvent.ModifierFlags = .command
        var runningApps: [NSRunningApplication] = [running]
        DockSystemEffect.handler = { effects.append($0) }
        DockSystemEffect.modifiers = { modifiers }
        DockSystemEffect.runningApplications = { runningApps }
        model.openApplication = { url, completion in launched.append(url); completion(nil) }

        model.activateFromDock(app)
        if case .reveal(let urls)? = effects.last { XCTAssertEqual(urls, [app.url]) } else { XCTFail("Command-click must reveal the application") }
        XCTAssertTrue(launched.isEmpty)
        effects.removeAll(); modifiers = .option
        model.activateFromDock(app)
        if case .setHidden(let target, let hidden)? = effects.last { XCTAssertTrue(target === running); XCTAssertTrue(hidden) } else { XCTFail("Option-click must hide the active application") }
        XCTAssertTrue(launched.isEmpty)

        effects.removeAll(); running.fakeActive = false
        model.activateFromDock(app)
        running.fakeHidden = true
        model.activateFromDock(app)
        runningApps = []
        model.activateFromDock(app)
        modifiers = []
        model.activateFromDock(app)
        modifiers = [.command, .option]
        model.open(app) // Search results and the Open menu do not inherit tile modifiers.
        await settle(0.05)
        XCTAssertEqual(launched, Array(repeating: app.url, count: 5))
        XCTAssertTrue(effects.isEmpty)
    }

    func testDockSoloLaunchHidesOthersOnlyAfterTheTargetIsActive() async throws {
        let model = model(), app = try makeApp("Solo")
        let target = ModelRunningApplication(); target.appURL = app.url; target.fakeActive = true
        let other = ModelRunningApplication(); other.pid = 900_002
        let hidden = ModelRunningApplication(); hidden.pid = 900_003; hidden.fakeHidden = true
        let accessory = ModelRunningApplication(); accessory.pid = 900_004; accessory.policy = .accessory
        let savedEffects = DockSystemEffect.handler, savedModifiers = DockSystemEffect.modifiers
        let savedRunning = DockSystemEffect.runningApplications
        defer { DockSystemEffect.handler = savedEffects; DockSystemEffect.modifiers = savedModifiers; DockSystemEffect.runningApplications = savedRunning }
        var effects: [DockSystemEffect] = []
        var runningApps: [NSRunningApplication] = [target, other, hidden, accessory]
        var complete: ((Error?) -> Void)?
        DockSystemEffect.handler = { effects.append($0) }
        DockSystemEffect.modifiers = { [.command, .option] }
        DockSystemEffect.runningApplications = { runningApps }
        model.openApplication = { url, completion in XCTAssertEqual(url, app.url); complete = completion }
        model.activateFromDock(app)
        XCTAssertTrue(effects.isEmpty, "do not hide any app while a launch is pending")
        complete?(nil)
        await waitUntil { !effects.isEmpty }
        XCTAssertEqual(effects.count, 1)
        if case .setHidden(let app, let hidden)? = effects.first { XCTAssertTrue(app === other); XCTAssertTrue(hidden) } else { XCTFail("only another visible regular app should be hidden") }

        effects.removeAll(); target.fakeActive = false
        model.activateFromDock(app); complete?(nil)
        await settle(0.05)
        XCTAssertTrue(effects.isEmpty, "a delayed completion must not hide the app the user switched to")
        target.fakeActive = true; target.fakeHidden = true
        model.activateFromDock(app); complete?(nil)
        await settle(0.05)
        XCTAssertTrue(effects.isEmpty)
        runningApps = [other]
        model.activateFromDock(app); complete?(nil)
        await settle(0.05)
        XCTAssertTrue(effects.isEmpty, "an app that quit during launch must not hide everything else")
    }

    func testTwoDocksShareColdLaunchAndHonorTheMostRecentFocusChoice() async throws {
        let primary = model()
        let second = DockModel(defaults: defaults(), purchasesEnabled: true, launchActivity: primary.launchActivity)
        let app = try makeApp("Starting")
        let linkedURL = directory.appendingPathComponent("Pinned Shortcut.app")
        try FileManager.default.createSymbolicLink(at: linkedURL, withDestinationURL: app.url)
        let shortcut = DockApp(url: linkedURL)
        let target = ModelRunningApplication()
        target.appURL = app.url
        target.fakeActive = true
        let other = ModelRunningApplication()
        other.pid = 900_002
        let savedEffects = DockSystemEffect.handler, savedModifiers = DockSystemEffect.modifiers
        let savedRunning = DockSystemEffect.runningApplications
        defer {
            DockSystemEffect.handler = savedEffects
            DockSystemEffect.modifiers = savedModifiers
            DockSystemEffect.runningApplications = savedRunning
        }
        var hidden: [pid_t] = []
        DockSystemEffect.handler = { if case .setHidden(let app, true) = $0 { hidden.append(app.processIdentifier) } }
        var running: [NSRunningApplication] = []
        DockSystemEffect.runningApplications = { running }
        DockSystemEffect.modifiers = { [.command, .option] }
        var callbacks: [(Error?) -> Void] = []
        primary.openApplication = { _, completion in callbacks.append(completion) }
        second.openApplication = { _, _ in XCTFail("A second Dock should share the same outstanding launch") }

        primary.activateFromDock(app)
        second.open(shortcut)
        running = [target, other]
        try XCTUnwrap(callbacks.first)(nil)
        await waitUntil { primary.launchActivity[app.id] == nil }
        XCTAssertTrue(hidden.isEmpty, "An ordinary click cancels a pending request to hide other apps")

        running = []
        primary.open(app)
        second.activateFromDock(shortcut)
        running = [target, other]
        XCTAssertEqual(callbacks.count, 2)
        try XCTUnwrap(callbacks.last)(nil)
        await waitUntil { hidden == [other.processIdentifier] }
        XCTAssertNil(second.launchActivity[app.id])
    }

    func testDockSoloLaunchFailureAndClosedDockLeaveOtherAppsVisible() async throws {
        var dock: DockModel? = model()
        let app = try makeApp("FailedSolo")
        let target = ModelRunningApplication(); target.appURL = app.url; target.fakeActive = true
        let other = ModelRunningApplication(); other.pid = 900_002
        let savedEffects = DockSystemEffect.handler, savedModifiers = DockSystemEffect.modifiers
        let savedRunning = DockSystemEffect.runningApplications
        defer { DockSystemEffect.handler = savedEffects; DockSystemEffect.modifiers = savedModifiers; DockSystemEffect.runningApplications = savedRunning }
        var effects: [DockSystemEffect] = [], reports: [String] = []
        var complete: ((Error?) -> Void)?
        DockSystemEffect.handler = { effects.append($0) }
        DockSystemEffect.modifiers = { [.command, .option] }
        DockSystemEffect.runningApplications = { [target, other] }
        dock?.openApplication = { _, completion in complete = completion }
        dock?.reportApplicationError = { reports.append($0) }
        dock?.activateFromDock(app)
        complete?(ModelTestError())
        await waitUntil { !reports.isEmpty }
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(reports.first?.contains("FailedSolo") == true)
        XCTAssertTrue(effects.isEmpty)

        dock?.activateFromDock(app)
        weak var released = dock
        dock = nil
        XCTAssertNil(released)
        complete?(nil)
        await settle(0.05)
        XCTAssertTrue(effects.isEmpty, "a late successful callback must not act for a closed Dock")
    }

    func testLaunchFailureExplainsRecoveryAndPreservesLayout() async throws {
        let model = model()
        let app = try makeApp("Unavailable")
        model.apps = [app]
        model.entryOrder = ["app:" + app.id]
        model.systemError = "An unrelated recovery message"
        var reports: [String] = []
        model.reportApplicationError = { message in
            XCTAssertTrue(Thread.isMainThread)
            reports.append(message)
        }
        model.openApplication = { _, completion in
            DispatchQueue.global().async { completion(ModelTestError()) }
        }
        model.open(app)
        await waitUntil { !reports.isEmpty }
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(reports[0].contains("Unavailable"))
        XCTAssertTrue(reports[0].contains("Finder"))
        XCTAssertTrue(reports[0].contains("app chooser"))
        XCTAssertEqual(model.apps, [app])
        XCTAssertEqual(model.entryOrder, ["app:" + app.id])
        XCTAssertEqual(model.systemError, "An unrelated recovery message")

        model.openApplication = { _, completion in completion(nil) }
        model.open(app)
        await settle(0.05)
        XCTAssertEqual(reports.count, 1, "successful launches do not show an error")
        XCTAssertEqual(model.systemError, "An unrelated recovery message")
    }

    func testLateLaunchFailureDoesNotKeepAClosedDockAlive() async throws {
        var dock: DockModel? = model()
        weak var released = dock
        var completion: ((Error?) -> Void)?
        var reports = 0
        dock?.openApplication = { _, callback in completion = callback }
        dock?.reportApplicationError = { _ in reports += 1 }
        dock?.open(try makeApp("Late"))
        dock = nil
        XCTAssertNil(released)
        completion?(ModelTestError())
        await settle(0.05)
        XCTAssertEqual(reports, 0)
    }

    func testLaunchFailureAlertCanBeDismissed() {
        var inspected = false
        RunLoop.main.perform(inModes: [.modalPanel]) {
            inspected = true
            let window = NSApp.modalWindow
            XCTAssertTrue(window?.isVisible == true, "failure feedback must be visible without Settings")
            func text(in view: NSView) -> [String] {
                (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap { text(in: $0) }
            }
            let labels = window?.contentView.map { text(in: $0) } ?? []
            XCTAssertTrue(labels.contains("Couldn’t open application"))
            XCTAssertTrue(labels.contains("The selected test application is unavailable."))
            NSApp.abortModal()
        }
        DockModel.showApplicationError("The selected test application is unavailable.")
        XCTAssertTrue(inspected)
        XCTAssertNil(NSApp.modalWindow)
    }

    func testLivePanelsReturnNothingWhenCancelled() {
        func cancelNextModal() {
            RunLoop.main.perform(inModes: [.modalPanel]) { NSApp.abortModal() }
        }
        cancelNextModal(); XCTAssertNil(DockModel.runSavePanel(suggestedName: "DockGrove-layouts.json"))
        cancelNextModal(); XCTAssertNil(DockModel.runOpenPanel())
        cancelNextModal(); XCTAssertEqual(Toolkit.runFilePanel(), [])
    }

    func testToolkitTimerTasksAndWidgetOrder() async {
        let store = defaults()
        store.set(Data("not json".utf8), forKey: "tasks")
        let dock = DockModel(defaults: store, purchasesEnabled: true)
        let kit = dock.toolkit
        XCTAssertTrue(kit.tasks.isEmpty)
        kit.note = "n"; kit.richWidgets = false; kit.showRunning = false
        kit.draftTask = "  Write  "; kit.addTask(); kit.addTask()
        XCTAssertEqual(kit.tasks.map(\.title), ["Write"])
        XCTAssertFalse(kit.tasks[0].done)
        XCTAssertEqual(kit.timerText, "25:00")
        kit.toggleTimer(); XCTAssertNotNil(kit.focusEnd)
        kit.toggleTimer(); XCTAssertNil(kit.focusEnd)
        kit.resetTimer(0); kit.toggleTimer(); XCTAssertEqual(kit.seconds, 1500)
        kit.resetTimer(5); XCTAssertEqual(kit.seconds, 300)

        kit.enabled = ["search", "focus"]
        kit.toggle(.clipboard, true) // Locked on the free tier.
        XCTAssertFalse(kit.enabled.contains("clipboard"))
        kit.toggle(.tasks, true); kit.toggle(.tasks, true)
        XCTAssertEqual(kit.enabled, ["search", "focus", "tasks"])
        XCTAssertTrue(dock.moveStudioEntry("search", by: 1))
        XCTAssertEqual(kit.enabled, ["focus", "search", "tasks"])
        XCTAssertFalse(dock.moveStudioEntry("search", by: 9))
        XCTAssertEqual(kit.enabled, ["focus", "search", "tasks"])

        // An empty clipboard change is ignored.
        await grant(plusAccess)
        let board = NSPasteboard(name: NSPasteboard.Name("CoreModel." + UUID().uuidString))
        defer { board.releaseGlobally() }
        kit.pasteboard = board
        kit.clipboardEnabled = true
        board.clearContents()
        kit.tickNow()
        board.clearContents(); board.setString("", forType: .string)
        kit.tickNow()
        XCTAssertTrue(kit.clipboard.isEmpty)
    }

    func testWeatherFailuresAndSupersededRequests() async {
        let kit = Toolkit(store: defaults())
        kit.weatherCity = "Nowhere"
        await kit.loadWeather { _ in throw WeatherLookupError.cityNotFound }
        XCTAssertEqual(kit.weatherDetail, "City not found. Try adding a state or country.")
        await kit.loadWeather { _ in throw WeatherError.permissionDenied }
        XCTAssertEqual(kit.weatherDetail, "Apple Weather isn’t available in this build.")
        await kit.loadWeather { _ in throw ModelTestError() }
        XCTAssertEqual(kit.weatherText, "Unavailable")
        XCTAssertTrue(kit.weatherDetail.hasPrefix("Could not load Apple Weather"))

        let snapshot = WeatherSnapshot(city: "Paris", temperature: .init(value: 20, unit: .celsius), apparentTemperature: .init(value: 19, unit: .celsius), condition: "Clear", symbolName: "sun.max", date: Date(), attributionURL: URL(string: "https://example.com")!, lightMarkURL: URL(string: "https://example.com/l")!, darkMarkURL: URL(string: "https://example.com/d")!)
        await kit.loadWeather { _ in kit.weatherCity = "Rome"; return snapshot }
        XCTAssertNil(kit.weatherSnapshot)
        await kit.loadWeather { _ in kit.weatherCity = "Oslo"; throw ModelTestError() }
        XCTAssertEqual(kit.weatherText, "Choose a city")
    }
}
