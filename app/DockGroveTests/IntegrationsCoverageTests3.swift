import XCTest
import SwiftUI
import AppKit
import EventKit
import CoreLocation
import WeatherKit
import MapKit
import Contacts
import ServiceManagement
import os
@testable import DockGrove

// MARK: - Utilities

@MainActor final class IntegrationsUtilitiesTests: XCTestCase {
    private func utilities() -> (Utilities, IntegrationsEventAccess) {
        let utility = Utilities(store: IntegrationsUI.defaults(self))
        let access = IntegrationsEventAccess()
        utility.reminderStore = access
        utility.chooseDirectory = { XCTFail("Unexpected folder panel"); return nil }
        utility.sampleColor = { _ in XCTFail("Unexpected color sampler") }
        utility.capture = { XCTFail("Unexpected capture"); return nil }
        utility.setLoginItem = { _ in XCTFail("Unexpected login item change") }
        utility.chime = {}
        return (utility, access)
    }

    func testBookmarksPreferencesAndWaterReminder() {
        for odd in ["://example.com", "/://example.com", "?://example.com", "#://example.com"] { XCTAssertNil(Bookmark.url(odd)) }
        XCTAssertNil(Bookmark.url("ftp://example.com"))
        XCTAssertEqual(Bookmark.url("example.com")?.absoluteString, "https://example.com")
        let (utility, _) = utilities()
        utility.zones = ["UTC"]; XCTAssertEqual(utility.store.stringArray(forKey: "worldClockZones"), ["UTC"])
        utility.waterGoal = 6; XCTAssertEqual(utility.store.integer(forKey: "waterGoal"), 6)
        var chimes = 0
        utility.chime = { chimes += 1 }
        utility.timer?.fire(); IntegrationsUI.spin(0.05)
        XCTAssertFalse(utility.waterDue)
        utility.waterReminder = true
        XCTAssertTrue(utility.store.bool(forKey: "waterReminder"))
        utility.nextDrink = Date().addingTimeInterval(-1)
        utility.timer?.fire()
        XCTAssertTrue(IntegrationsUI.wait { utility.waterDue })
        XCTAssertEqual(chimes, 1)
        XCTAssertGreaterThan(utility.nextDrink, Date())
        Utilities.playChime()
        _ = LoginService.status()
    }

    func testNewestFolderSortToleratesMissingFiles() throws {
        let folder = try IntegrationsUI.temporaryDirectory(self)
        let old = folder.appendingPathComponent("old.txt"), new = folder.appendingPathComponent("new.txt")
        try Data().write(to: old); try Data().write(to: new)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: old.path)
        let snapshot = FolderContents([old, folder.appendingPathComponent("gone-b"), new, folder.appendingPathComponent("gone-a")])
        XCTAssertEqual(snapshot.items(sort: "Newest", query: "").map(\.lastPathComponent), ["new.txt", "old.txt", "gone-a", "gone-b"])
    }

    func testFolderLoadKeepsCurrentSearchAndIgnoresAnOlderDirectoryFailure() async throws {
        let root = try IntegrationsUI.temporaryDirectory(self)
        let missing = root.appendingPathComponent("Missing", isDirectory: true)
        for name in ["Report 10.txt", "Report 2.txt", "Notes.txt", ".hidden"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        let (utility, _) = utilities()
        let read = utility.readFolder
        let started = expectation(description: "Directory scan started off the main thread")
        let release = DispatchSemaphore(value: 0)
        utility.readFolder = { directory in
            XCTAssertFalse(Thread.isMainThread)
            if directory == missing {
                started.fulfill()
                _ = release.wait(timeout: .now() + 5)
            }
            return try read(directory)
        }
        let slow = utility.loadFolder(missing)
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(utility.folderLoading)
        let current = utility.loadFolder(root)
        utility.folderQuery = "rEpOrT"
        await current.value
        release.signal()
        await slow.value
        XCTAssertEqual(utility.folder, root)
        XCTAssertNil(utility.folderError)
        XCTAssertFalse(utility.folderLoading)
        XCTAssertEqual(utility.sortedFolderItems.map(\.lastPathComponent), ["Report 2.txt", "Report 10.txt"])

        let added = root.appendingPathComponent("Report 20.txt")
        try Data().write(to: added)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3600)], ofItemAtPath: added.path)
        utility.folderSort = "Newest"
        XCTAssertFalse(utility.sortedFolderItems.contains(added), "Sorting only reads the loaded snapshot")
        await utility.loadFolder().value
        XCTAssertEqual(utility.folderQuery, "rEpOrT")
        XCTAssertEqual(utility.sortedFolderItems.first?.lastPathComponent, "Report 20.txt")
        utility.folderQuery = ""
        XCTAssertEqual(utility.sortedFolderItems.count, 4)
        utility.status = "An unrelated utility message"
        utility.readFolder = read
        await utility.loadFolder(missing).value
        XCTAssertTrue(utility.sortedFolderItems.isEmpty)
        XCTAssertNotNil(utility.folderError)
        XCTAssertEqual(utility.status, "An unrelated utility message")
        await utility.loadFolder(root).value
        XCTAssertNil(utility.folderError)
        XCTAssertEqual(utility.sortedFolderItems.count, 4)
    }

    func testRepeatedRefreshSharesThePendingDirectoryReadButRefreshesAgainAfterward() async throws {
        let folder = try IntegrationsUI.temporaryDirectory(self)
        let file = folder.appendingPathComponent("Notebook.txt")
        try Data().write(to: file)
        let (utility, _) = utilities()
        let read = utility.readFolder
        let count = OSAllocatedUnfairLock(initialState: 0)
        let started = expectation(description: "The first directory read is in progress")
        let release = DispatchSemaphore(value: 0)
        utility.readFolder = { directory in
            let first = count.withLock { reads in reads += 1; return reads == 1 }
            if first {
                started.fulfill()
                _ = release.wait(timeout: .now() + 5)
            }
            return try read(directory)
        }
        let first = utility.loadFolder(folder)
        await fulfillment(of: [started], timeout: 3)
        utility.folderQuery = "note"
        for _ in 0..<9 { XCTAssertEqual(utility.loadFolder(), first) }
        XCTAssertEqual(utility.folderQuery, "note")
        release.signal()
        await first.value
        XCTAssertEqual(count.withLock { $0 }, 1)
        XCTAssertEqual(utility.sortedFolderItems.map { $0.resolvingSymlinksInPath() }, [file.resolvingSymlinksInPath()])

        let added = folder.appendingPathComponent("Notes.txt")
        try Data().write(to: added)
        let next = utility.loadFolder()
        XCTAssertNotEqual(first, next)
        await next.value
        XCTAssertEqual(count.withLock { $0 }, 2)
        XCTAssertEqual(utility.folderQuery, "note")
        XCTAssertEqual(utility.sortedFolderItems.map { $0.resolvingSymlinksInPath() },
                       [file, added].map { $0.resolvingSymlinksInPath() })
    }

    func testFolderColorScreenshotAndLoginActions() async throws {
        let folder = try IntegrationsUI.temporaryDirectory(self)
        try Data().write(to: folder.appendingPathComponent("item.txt"))
        let (utility, _) = utilities()
        var asked = 0
        utility.chooseDirectory = { asked += 1; return nil }
        utility.chooseFolder()
        XCTAssertEqual(asked, 1)
        utility.chooseDirectory = { folder }
        utility.chooseFolder()
        let loaded = await IntegrationsUI.settle { !utility.folderLoading }
        XCTAssertTrue(loaded)
        XCTAssertEqual(utility.folder, folder); XCTAssertEqual(utility.sortedFolderItems.map(\.lastPathComponent), ["item.txt"])

        utility.sampleColor = { handler in handler(nil); handler(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) }
        utility.pickColor()
        let colored = await IntegrationsUI.settle { utility.colorHex == "#FF8000" }
        XCTAssertTrue(colored)

        for (code, prefix) in [(Int32(0), "Capture finished"), (nil, "Capture cancelled")] {
            utility.capture = { code }
            utility.screenshot()
            XCTAssertTrue(utility.busy)
            utility.screenshot() // Ignored while a capture is running.
            let captured = await IntegrationsUI.settle { !utility.busy }
            XCTAssertTrue(captured)
            XCTAssertTrue(utility.status?.hasPrefix(prefix) == true)
        }

        var requests: [Bool] = []
        var status = SMAppService.Status.enabled
        utility.setLoginItem = { requests.append($0) }
        utility.loginStatus = { status }
        utility.setLogin(true); XCTAssertTrue(utility.loginEnabled); XCTAssertNil(utility.status)
        status = .requiresApproval
        utility.setLogin(false); XCTAssertFalse(utility.loginEnabled); XCTAssertTrue(utility.status?.hasPrefix("Approve DockGrove") == true)
        XCTAssertEqual(requests, [true, false])
        utility.setLoginItem = { _ in throw CocoaError(.featureUnsupported) }
        utility.setLogin(true); XCTAssertTrue(utility.status?.hasPrefix("Could not change login startup") == true)
    }

    func testRemindersLoadAndComplete() {
        let (utility, access) = utilities()
        utility.reminders = [access.reminder("Old reading")]
        access.allowReminders = .success(false)
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { utility.remindersStatus == "Reminders permission was not granted." })
        XCTAssertTrue(utility.reminders.isEmpty)
        utility.reminders = [access.reminder("Old reading")]
        access.allowReminders = .failure(CocoaError(.featureUnsupported))
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { utility.remindersStatus.hasPrefix("Reminders are unavailable") })
        XCTAssertTrue(utility.reminders.isEmpty)
        access.allowReminders = .success(true)
        access.reminders = nil
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { utility.remindersStatus.hasPrefix("Reminders could not be loaded") })
        access.reminders = []
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { utility.remindersStatus == "No incomplete reminders." })
        access.reminders = [access.reminder("Water plants"), access.reminder(nil), access.reminder("Call")]
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { utility.reminders.count == 3 })
        XCTAssertEqual(utility.reminders.map { $0.title ?? "" }, ["", "Call", "Water plants"])

        let call = utility.reminders[1]
        utility.completeReminder(call)
        XCTAssertTrue(access.saved.first === call); XCTAssertTrue(call.isCompleted)
        XCTAssertFalse(utility.reminders.contains { $0 === call })
        utility.completeReminder(call)
        XCTAssertEqual(access.saved.count, 1, "Already completed reminders are not saved again")
        access.saveError = CocoaError(.fileWriteNoPermission)
        let plants = utility.reminders.last!
        utility.completeReminder(plants)
        XCTAssertFalse(plants.isCompleted); XCTAssertEqual(utility.remindersStatus, "Could not save this reminder. Refresh and try again.")
    }

    func testRemindersIgnoreLateReadsAndCompletedItems() {
        let (utility, access) = utilities()
        access.deferReminderResults = true
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { access.pendingReminderResults.count == 1 })
        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { access.pendingReminderResults.count == 2 })
        let old = access.reminder("Old"), current = access.reminder("Current"), completed = access.reminder("Done")
        completed.isCompleted = true
        access.pendingReminderResults[1]([current, completed])
        XCTAssertTrue(IntegrationsUI.wait { utility.reminders.count == 1 })
        access.pendingReminderResults[0]([old])
        IntegrationsUI.spin(0.05)
        XCTAssertTrue(utility.reminders.first === current, "An older refresh must not replace the latest reading")

        utility.loadReminders()
        XCTAssertTrue(IntegrationsUI.wait { access.pendingReminderResults.count == 3 })
        utility.completeReminder(current)
        access.pendingReminderResults[2]([old])
        IntegrationsUI.spin(0.05)
        XCTAssertTrue(utility.reminders.isEmpty, "A pre-save read must not restore obsolete items")
        XCTAssertEqual(utility.remindersStatus, "No incomplete reminders.")
    }

    func testRemindersIgnoreLateAuthorizationFailures() {
        for outcome: Result<Bool, Error> in [.success(false), .failure(CocoaError(.featureUnsupported))] {
            let (utility, access) = utilities()
            access.reminderAccessDelay = 200_000_000
            access.allowReminders = outcome
            utility.loadReminders()
            IntegrationsUI.spin(0.04)
            access.reminderAccessDelay = 0
            access.allowReminders = .success(true)
            access.reminders = [access.reminder("Current")]
            utility.loadReminders()
            XCTAssertTrue(IntegrationsUI.wait { utility.reminders.count == 1 })
            IntegrationsUI.spin(0.25)
            XCTAssertEqual(utility.reminders.first?.title, "Current")
            XCTAssertTrue(utility.remindersStatus.hasPrefix("Incomplete reminders"))
        }
    }
}

// MARK: - Companion

@MainActor final class IntegrationsCompanionTests: XCTestCase {
    func testMoodsActionsAndArtwork() {
        var state = CompanionState()
        XCTAssertEqual(state.mood, "Happy to be here")
        state.energy = 30; XCTAssertEqual(state.mood, "Ready for a nap")
        state.fullness = 30; XCTAssertEqual(state.mood, "A little snack?")
        state.resting = true; XCTAssertEqual(state.mood, "Dreaming softly")

        let store = IntegrationsUI.defaults(self)
        let pet = Companion(defaults: store)
        pet.play(); XCTAssertEqual(pet.playRequest, 1)
        pet.state.resting = true
        pet.play(); XCTAssertEqual(pet.playRequest, 1)
        pet.tick()
        pet.rename("   "); XCTAssertEqual(pet.state.name, "Cream cat")
        pet.state.name = "Miso"; pet.state.sessions = 9
        pet.animal = "Miso"
        let legacy = Companion(defaults: store)
        XCTAssertEqual(legacy.animal, "Miso"); XCTAssertEqual(legacy.state.sessions, 9)
        XCTAssertEqual(legacy.displayName, "Siamese cat"); XCTAssertEqual(legacy.state.name, "Miso")
        XCTAssertEqual(Companion.displayName("Miso"), "Siamese cat")
        XCTAssertEqual(Companion.displayName("Fox"), "Fox")
        pet.state.sessions = 0
        pet.rename("  Pixel  "); XCTAssertEqual(pet.state.name, "Pixel")
        XCTAssertEqual(pet.displayName, "Pixel")
        store.set("Not an animal", forKey: "companionAnimal")
        XCTAssertEqual(Companion(defaults: store).animal, "Miso")
        XCTAssertEqual(CatPortrait(resting: false, accent: .blue).animal, "Miso")
        pet.state.reward(); XCTAssertEqual(pet.state.sessions, 1)
        pet.animal = "Fox"
        let restored = Companion(defaults: store)
        XCTAssertEqual(restored.animal, "Fox"); XCTAssertEqual(restored.state.sessions, 1)
    }

    func testLivePortraitTracksSelectionAndRestWithoutRecreation() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        let harness = SettingsHarness(LiveCompanionPortrait(pet: pet, accent: .blue), width: 166, height: 64)
        defer { harness.close() }
        let stage = try XCTUnwrap(harness.views(CompanionStage.self).first)
        pet.animal = "Dragon"
        harness.settle()
        XCTAssertEqual(stage.animal, "Dragon")
        pet.state.resting = true
        harness.settle()
        XCTAssertTrue(stage.resting)
        pet.animal = "Black cat"
        harness.settle()
        XCTAssertEqual(stage.animal, "Black cat")
        XCTAssertTrue(stage === harness.views(CompanionStage.self).first)
    }

    func testCompanionViewStatesAndActions() {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        IntegrationsUI.render(CompanionView(pet: pet, accent: .orange))
        pet.state.resting = true
        IntegrationsUI.render(CompanionView(pet: pet, accent: .orange), dark: true)
        pet.state.resting = false
        let view = CompanionView(pet: pet, accent: .orange)
        let fullness = pet.state.fullness
        IntegrationsUI.press(IntegrationsUI.body(view), "Feed"); XCTAssertGreaterThan(pet.state.fullness, fullness)
        IntegrationsUI.press(IntegrationsUI.body(view), "Play"); XCTAssertEqual(pet.playRequest, 1)
        IntegrationsUI.press(IntegrationsUI.body(view), "Rest"); XCTAssertTrue(pet.state.resting)
        IntegrationsUI.press(IntegrationsUI.body(CompanionView(pet: pet, accent: .orange)), "Wake up"); XCTAssertFalse(pet.state.resting)
        IntegrationsUI.press(IntegrationsUI.body(view), "Rename"); XCTAssertEqual(pet.state.name, "Cream cat")
        IntegrationsUI.appear(IntegrationsUI.body(view))
    }

    func testCompactCompanionNameCommitsOnReturn() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        let harness = SettingsHarness(CompanionView(pet: pet, accent: .blue), width: 350, height: 650)
        defer { harness.close() }
        harness.window.styleMask.insert(.titled)
        let field = try XCTUnwrap(harness.views(NSTextField.self).first { $0.isEditable })
        XCTAssertTrue(harness.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("  Sunny  ", replacementRange: editor.selectedRange())
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: harness.window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        editor.keyDown(with: enter)
        harness.settle()
        XCTAssertEqual(pet.state.name, "Sunny", "Return must save the typed name without a mouse click")
    }

    func testPlayroomAccessibilityExploreSpeciesChangeAndFullscreenButton() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        pet.rename("Pixel")
        var fullscreenRequests = 0
        let harness = DockHarness(CompanionPlayroomView(pet: pet, accent: .blue, fullscreen: { fullscreenRequests += 1 })
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false }, size: CGSize(width: 980, height: 660))
        defer { harness.close() }
        func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
        let stage = try XCTUnwrap(descendants(harness.host).compactMap { $0 as? CompanionStage }.first)
        stage.reduceMotionPreference = { false }; stage.refreshScene()
        harness.act("Explore the room")
        XCTAssertEqual(stage.companionScene.motion.activity, .walk)
        XCTAssertNotEqual(stage.companionScene.motion.destination, 0.5)
        pet.animal = "Rabbit"
        harness.spin()
        XCTAssertEqual(stage.animal, "Rabbit")
        XCTAssertEqual(pet.state.name, "Pixel", "Switching species must preserve the custom name")
        // AppKit exposes a static text's content as AXValue on some SDKs, rather
        // than AXLabel. Inspect the identified feedback element's spoken text.
        func feedbackText() -> String {
            harness.nodes().filter { DockHarness.get($0, "accessibilityIdentifier") as? String == "companion-feedback" }
                .flatMap { node in ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { DockHarness.get(node, $0) as? String } }
                .joined(separator: " ")
        }
        XCTAssertTrue(IntegrationsUI.wait(1) { feedbackText().contains("Make yourself at home, Pixel.") },
                      "The species-change feedback must be accessible. Observed: \(feedbackText())")
        harness.press("Toggle playroom full screen")
        XCTAssertEqual(fullscreenRequests, 1)
    }

    func testPlayroomNeedsHaveNamedLiveAccessibilityValues() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        let harness = DockHarness(CompanionPlayroomView(pet: pet, accent: .blue), size: CGSize(width: 760, height: 520))
        defer { harness.close() }
        func readNeeds() throws -> [String: Double] {
            let indicators = harness.nodes().filter { DockHarness.get($0, "accessibilityRole") as? String == "AXProgressIndicator" }
            var readings: [String: Double] = [:]
            for indicator in indicators {
                let names = ["accessibilityLabel", "accessibilityTitle"].compactMap { DockHarness.get(indicator, $0) as? String }
                let name = try XCTUnwrap(names.first { !$0.isEmpty }, "Every care indicator must identify the need it measures")
                let amount = try XCTUnwrap(DockHarness.get(indicator, "accessibilityValue") as? NSNumber)
                XCTAssertNil(readings.updateValue(amount.doubleValue, forKey: name), "Each need has one indicator")
            }
            return readings
        }
        XCTAssertTrue(try readNeeds().isEmpty)
        harness.press("Details")
        XCTAssertEqual(try readNeeds(), ["Fullness": 0.75, "Energy": 0.80, "Joy": 0.70])
        let separateText = harness.nodes().filter { DockHarness.get($0, "accessibilityRole") as? String == "AXStaticText" }
            .compactMap { DockHarness.get($0, "accessibilityValue") as? String }
        XCTAssertTrue(Set(separateText).isDisjoint(with: ["Fullness", "Energy", "Joy", "75", "80", "70"]))
        harness.press("Feed")
        XCTAssertEqual(try readNeeds(), ["Fullness": 0.95, "Energy": 0.80, "Joy": 0.75])
        harness.press("Water")
        harness.press("Play")
        XCTAssertEqual(try readNeeds(), ["Fullness": 0.95, "Energy": 0.78, "Joy": 0.87])
        harness.press("Details")
        XCTAssertTrue(try readNeeds().isEmpty)
    }

    func testRibbonBallArcStartsAndLandsAtItsVisibleStations() {
        let lane = CompanionSceneGeometry(spriteSize: CGSize(width: 130, height: 90), travel: 560, floor: 45, muzzleReach: 0)
        let toss = CompanionBallToss(from: 0.88)
        let start = toss.point(progress: 0, lane: lane, floorY: 250, height: 300)
        let high = toss.point(progress: 0.5, lane: lane, floorY: 250, height: 300)
        let end = toss.point(progress: 1, lane: lane, floorY: 250, height: 300)
        XCTAssertEqual(start.x, lane.x(at: 0.88))
        XCTAssertEqual(end.x, lane.x(at: toss.to), accuracy: 0.001)
        XCTAssertEqual(start.y, end.y)
        XCTAssertLessThan(high.y, start.y)
        XCTAssertGreaterThan(high.x, end.x)
        XCTAssertLessThan(high.x, start.x)
    }

    func testUnrenamedCompanionsShowTheirSpeciesAndChosenNamesSurvive() {
        let store = IntegrationsUI.defaults(self)
        let pet = Companion(defaults: store)
        pet.animal = "Fox"
        XCTAssertEqual(pet.displayName, "Fox")
        pet.state.name = "Miso"
        XCTAssertEqual(Companion(defaults: store).displayName, "Fox", "Legacy factory names follow the selected species")
        pet.rename("Cream cat")
        pet.animal = "Dragon"
        XCTAssertEqual(Companion(defaults: store).displayName, "Cream cat", "An intentionally chosen name survives a species change")
        pet.rename("Moon")
        XCTAssertEqual(Companion(defaults: store).displayName, "Moon")
    }

    func testFurnitureActionsReachTheIllustratedStations() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        let harness = DockHarness(CompanionPlayroomView(pet: pet, accent: .blue), size: CGSize(width: 760, height: 520))
        defer { harness.close() }
        harness.press("Details")
        let furniture = try CompanionRoomStation.allCases.map { try XCTUnwrap(harness.frame($0.label), $0.label) }
        for (index, station) in CompanionRoomStation.allCases.enumerated() {
            XCTAssertNotNil(NSImage(named: "Companion-" + station.rawValue))
            XCTAssertGreaterThanOrEqual(furniture[index].width, 43)
            XCTAssertGreaterThanOrEqual(furniture[index].height, 43)
            for other in furniture.dropFirst(index + 1) { XCTAssertFalse(furniture[index].intersects(other)) }
        }
        XCTAssertNotNil(NSImage(named: "Companion-Cottage"))
        let energy = pet.state.energy, fullness = pet.state.fullness
        harness.click(try XCTUnwrap(harness.center("Water bowl")))
        XCTAssertEqual(pet.state.energy, min(100, energy + 3), "Clicking the illustrated bowl reaches the action above the SpriteKit stage")
        harness.press("Food bowl")
        XCTAssertGreaterThan(pet.state.fullness, fullness)
        let oldSpot = try XCTUnwrap(harness.center("Ribbon ball"))
        harness.press("Ribbon ball")
        XCTAssertEqual(pet.playRequest, 1)
        let newSpot = try XCTUnwrap(harness.center("Ribbon ball"))
        XCTAssertLessThan(newSpot.x, oldSpot.x, "The ball moves to its actual play destination")
        harness.press("Ribbon ball")
        XCTAssertGreaterThan(try XCTUnwrap(harness.center("Ribbon ball")).x, newSpot.x)
        harness.press("Pet bed")
        XCTAssertTrue(pet.state.resting)
        harness.press("Pet bed")
        XCTAssertFalse(pet.state.resting)
    }

    func testPlayTossesTheVisibleRibbonBallWithEitherMotionPreference() throws {
        for reduceMotion in [false, true] {
            let pet = Companion(defaults: IntegrationsUI.defaults(self))
            let view = CompanionPlayroomView(pet: pet, accent: .blue)
                .transformEnvironment(\.self) { $0._accessibilityReduceMotion = reduceMotion }
            let harness = DockHarness(view, size: CGSize(width: 760, height: 520))
            defer { harness.close() }
            // The display link advances SwiftUI's illustrated ball only while the window is onscreen.
            harness.window.center()
            harness.window.orderFrontRegardless()
            harness.spin(0.2)

            func artwork(at point: CGPoint) throws -> Data {
                let sample = NSRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20)
                let rect = harness.host.convert(sample, from: nil)
                let bitmap = try XCTUnwrap(harness.host.bitmapImageRepForCachingDisplay(in: rect))
                harness.host.cacheDisplay(in: rect, to: bitmap)
                return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            }
            let start = try XCTUnwrap(harness.center("Ribbon ball"))
            let initialArtwork = try artwork(at: start)
            harness.press("Play")
            XCTAssertEqual(pet.playRequest, 1)
            let landing = try XCTUnwrap(harness.center("Ribbon ball"))
            XCTAssertLessThan(landing.x, start.x)
            let expected = reduceMotion ? "enjoyed playing with you" : "is chasing the ribbon ball"
            let feedback = harness.nodes().first { DockHarness.get($0, "accessibilityIdentifier") as? String == "companion-feedback" }
            let spoken = try XCTUnwrap(feedback)
            XCTAssertTrue(["accessibilityValue", "accessibilityLabel", "accessibilityTitle"].contains {
                (DockHarness.get(spoken, $0) as? String)?.contains(expected) == true
            })
            harness.spin(reduceMotion ? 0.06 : 0.7)
            XCTAssertNotEqual(try artwork(at: start), initialArtwork, "The illustrated ball must leave its old spot")
            let landedArtwork = try artwork(at: landing)
            harness.click(landing)
            XCTAssertEqual(pet.playRequest, 2, "Clicking the landed ball tosses it back")
            harness.spin(reduceMotion ? 0.06 : 0.7)
            XCTAssertNotEqual(try artwork(at: landing), landedArtwork)
            let firstToss = CompanionBallToss(from: CompanionRoomStation.toy.destination)
            let returnToss = CompanionBallToss(from: firstToss.to)
            let pointsPerUnit = (start.x - landing.x) / (firstToss.from - firstToss.to)
            XCTAssertEqual(try XCTUnwrap(harness.center("Ribbon ball")).x,
                           landing.x + (returnToss.to - returnToss.from) * pointsPerUnit, accuracy: 1)
        }
    }

    func testPlayroomUsesReusableKeyWindowAndPreservesPet() throws {
        let defaults = IntegrationsUI.defaults(self)
        let model = DockModel(defaults: defaults)
        model.toolkit.pet.rename("Dracarys")
        model.toolkit.pet.animal = "Dragon"
        model.theme = "Pearl"
        let state = model.toolkit.pet.state
        let originalHandler = DockSystemEffect.handler
        var presentations: [NSWindow] = []
        DockSystemEffect.handler = { if case .present(let window) = $0 { presentations.append(window) } }
        defer { DockSystemEffect.handler = originalHandler; model.companionWindow?.close() }
        model.showCompanionPlayroom()
        let window = try XCTUnwrap(model.companionWindow)
        XCTAssertEqual(window.appearance?.name, .aqua)
        let screen = try XCTUnwrap(model.selectedScreen)
        XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
        XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertFalse(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertEqual(window.contentMinSize, CGSize(width: 560, height: 320))
        model.showCompanionPlayroom()
        let host = try XCTUnwrap(window.contentView as? NSHostingView<CompanionPlayroomView>)
        model.theme = "Graphite"
        model.accent = "Blue"
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertEqual(host.rootView.accent, model.color)
        model.theme = "System"
        XCTAssertNil(window.appearance)
        model.showCompanionPlayroom()
        XCTAssertEqual(presentations.count, 3)
        XCTAssertTrue(presentations.allSatisfy { $0 === window })
        XCTAssertEqual(model.toolkit.pet.state, state)
        XCTAssertEqual(model.toolkit.pet.animal, "Dragon")
    }

    func testNameEditorKeepsTypingThroughPetUpdatesAndReopens() throws {
        // SettingsHarness normally runs after DockHarness enables SwiftUI's AX tree.
        // This regression must also work when it is the first or only selected test.
        _ = NSApp.perform(Selector(("setAccessibilityEnhancedUserInterface:")), with: NSNumber(value: true))
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        let harness = SettingsHarness(CompanionDetailsView(pet: pet, accent: .blue), width: 240, height: 470)
        defer { harness.close() }
        harness.window.styleMask.insert(.titled)
        let field = try XCTUnwrap(harness.views(NSTextField.self).first { $0.isEditable })
        XCTAssertTrue(harness.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("  Luna  ", replacementRange: editor.selectedRange())
        pet.tick()
        harness.settle()
        XCTAssertEqual(editor.string, "  Luna  ", "A care-state update must not reset an in-progress name")
        harness.window.makeFirstResponder(nil)
        harness.press("companion-rename")
        XCTAssertEqual(pet.state.name, "Luna")
        XCTAssertEqual(field.stringValue, "Luna")
        XCTAssertTrue(harness.window.makeFirstResponder(field))
        let reopened = try XCTUnwrap(field.currentEditor() as? NSTextView)
        reopened.selectAll(nil)
        reopened.insertText("Pixel", replacementRange: reopened.selectedRange())
        harness.window.makeFirstResponder(nil)
        harness.press("companion-rename")
        XCTAssertEqual(pet.state.name, "Pixel")
    }

    func testPlayroomActionsAndRestingInput() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        let harness = SettingsHarness(CompanionPlayroomView(pet: pet, accent: .blue)
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false }, width: 980, height: 660)
        defer { harness.close() }
        let stage = try XCTUnwrap(harness.views(CompanionStage.self).first)
        stage.reduceMotionPreference = { false }
        stage.lowPowerPreference = { false }
        stage.refreshScene()
        XCTAssertFalse(stage.companionScene.reducedMotion)
        XCTAssertEqual(stage.preferredFramesPerSecond, 60)
        XCTAssertTrue(stage.companionScene.playroom)
        XCTAssertNotNil(stage.onSelectDestination)
        XCTAssertTrue(stage.acceptsFirstMouse(for: nil))
        XCTAssertLessThanOrEqual(stage.companionScene.sprite.size.height, 191)
        let geometry = try XCTUnwrap(CompanionSpriteScene.geometry(for: pet.animal, size: stage.bounds.size, playroom: true))
        let click = stage.convert(NSPoint(x: geometry.x(at: 0.75), y: stage.bounds.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: click, modifierFlags: [], timestamp: 0,
            windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        stage.mouseDown(with: event)
        harness.settle()
        XCTAssertEqual(stage.companionScene.motion.destination, 0.75, accuracy: 0.0001)
        let fullness = pet.state.fullness
        harness.press("Feed")
        XCTAssertGreaterThan(pet.state.fullness, fullness)
        harness.press("Play")
        XCTAssertEqual(pet.playRequest, 1)
        harness.press("Rest")
        XCTAssertTrue(pet.state.resting)
        let sleepingDestination = stage.companionScene.motion.destination
        stage.onSelectDestination?(0.3)
        harness.settle()
        XCTAssertEqual(stage.companionScene.motion.destination, sleepingDestination)
        harness.press("Wake up")
        XCTAssertFalse(pet.state.resting)

        stage.reduceMotionPreference = { true }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertTrue(stage.companionScene.reducedMotion)
        XCTAssertEqual(stage.preferredFramesPerSecond, 1)
        stage.onSelectDestination?(0.84)
        harness.settle()
        XCTAssertEqual(stage.companionScene.motion.x, 0.84, accuracy: 0.01)
        XCTAssertEqual(stage.companionScene.motion.activity, .look)
        let playCount = pet.playRequest
        harness.press("Play")
        XCTAssertEqual(pet.playRequest, playCount + 1, "Care actions still work with Reduce Motion enabled")
        XCTAssertEqual(stage.companionScene.motion.activity, .play)
        let firstToss = CompanionBallToss(from: CompanionRoomStation.toy.destination)
        XCTAssertEqual(stage.companionScene.motion.x, CompanionBallToss(from: firstToss.to).to)
        harness.press("Details")
        XCTAssertTrue(harness.views(NSTextField.self).contains { $0.isEditable })
    }

    func testCareStationsAndBedWorkInMotionAndReducedMotion() throws {
        let scene = CompanionSpriteScene(size: CGSize(width: 620, height: 320))
        scene.playroom = true
        let lane = try XCTUnwrap(CompanionSpriteScene.geometry(for: scene.animal, size: scene.size, playroom: true))
        func checkStation(_ activity: CompanionMotion.Activity, _ station: Double, line: UInt = #line) {
            let muzzle = activity == .feed || activity == .sip ? lane.muzzleReach * scene.motion.facing : 0
            XCTAssertEqual(lane.x(at: scene.motion.x) + muzzle, lane.x(at: station), accuracy: 0.01, line: line)
        }
        for (activity, destination) in [(CompanionMotion.Activity.feed, 0.44), (.sip, 0.66), (.groom, 0.37), (.play, 0.77), (.sleep, 0.17)] {
            scene.resting = activity == .sleep
            scene.advance(0)
            let request = CompanionSceneRequest(destination: destination, arrival: activity)
            scene.receive(request)
            XCTAssertEqual(scene.motion.activity, .walk)
            for _ in 0..<2400 {
                scene.advance(1.0 / 60)
                if scene.motion.activity != .walk { break }
            }
            XCTAssertEqual(scene.motion.activity, activity)
            checkStation(activity, destination)
            if scene.resting {
                for _ in 0..<180 { scene.advance(1.0 / 60) }
                XCTAssertEqual(scene.frameIndex, 14)
            }
        }
        scene.resting = false
        scene.advance(0)
        XCTAssertEqual(scene.motion.activity, .stretch)
        scene.reducedMotion = true
        scene.advance(0)
        for (activity, destination) in [(CompanionMotion.Activity.sip, 0.3), (.feed, 0.7), (.groom, 0.45), (.play, 0.24), (.sleep, 0.12)] {
            scene.resting = activity == .sleep
            let request = CompanionSceneRequest(destination: destination, arrival: activity)
            scene.receive(request)
            scene.advance(0)
            XCTAssertEqual(scene.motion.activity, activity)
            checkStation(activity, destination)
            let position = scene.sprite.position
            let frame = scene.frameIndex
            let mesh = scene.sprite.warpGeometry
            scene.receive(request); scene.advance(1)
            XCTAssertEqual(scene.sprite.position, position)
            XCTAssertEqual(scene.frameIndex, frame)
            XCTAssertTrue(scene.sprite.warpGeometry === mesh, "A static bowl pose must remain still")
        }
        scene.resting = false; scene.advance(0)
        XCTAssertEqual(scene.motion.activity, .idle)
        scene.reducedMotion = false
        scene.receive(CompanionSceneRequest(destination: 0.83, arrival: .feed))
        scene.advance(0.05)
        scene.reducedMotion = true; scene.advance(0)
        XCTAssertEqual(scene.motion.activity, .feed)
        checkStation(.feed, 0.83)
        scene.reducedMotion = false
        scene.resting = true; scene.advance(0)
        scene.receive(CompanionSceneRequest(destination: 0.12, arrival: .sleep))
        scene.advance(0.1)
        scene.resting = false; scene.advance(0)
        XCTAssertEqual(scene.motion.activity, .stretch, "Wake cancels an unfinished trip to bed")
        scene.receive(CompanionSceneRequest(destination: 0.44, arrival: .feed))
        scene.advance(0.1)
        scene.receive(CompanionSceneRequest(destination: 0.66, arrival: .sip))
        scene.advance(0.1)
        scene.receive(CompanionSceneRequest(destination: 0.88, arrival: .play))
        for _ in 0..<600 {
            scene.advance(1.0 / 60)
            if scene.motion.activity != .walk { break }
        }
        XCTAssertEqual(scene.motion.activity, .play)
        XCTAssertEqual(scene.motion.x, 0.88)
    }

    func testReducedMotionBowlAlignmentAndImmediateFloorPlacement() throws {
        for animal in Companion.animals {
            for (activity, station) in [(CompanionMotion.Activity.feed, 0.44), (.sip, 0.66)] {
                let scene = CompanionSpriteScene(size: CGSize(width: 712, height: 310))
                scene.animal = animal; scene.playroom = true; scene.reducedMotion = true
                scene.receive(CompanionSceneRequest(destination: station, arrival: activity))
                for size in [CGSize(width: 452, height: 310), CGSize(width: 1200, height: 620)] {
                    scene.size = size
                    let lane = try XCTUnwrap(CompanionSpriteScene.geometry(for: animal, size: size, playroom: true))
                    XCTAssertEqual(scene.motion.activity, activity)
                    XCTAssertEqual(scene.sprite.position.x + lane.muzzleReach * scene.motion.facing,
                                   lane.x(at: station), accuracy: 0.01,
                                   "\(animal) must stay at its \(activity.rawValue) bowl during a resize")
                }
                scene.receive(CompanionSceneRequest(destination: 0.25))
                XCTAssertEqual(scene.motion.x, 0.25, accuracy: 0.01)
                XCTAssertEqual(scene.motion.activity, .look)
            }
        }
    }

    func testReducedMotionExplorationSurvivesDetailsWithoutRepeatingCare() throws {
        for (label, activity, station) in [("Food bowl", CompanionMotion.Activity.feed, 0.44), ("Water bowl", .sip, 0.66)] {
            let pet = Companion(defaults: IntegrationsUI.defaults(self))
            pet.animal = "Orange cat"
            let view = CompanionPlayroomView(pet: pet, accent: .blue)
                .transformEnvironment(\.self) { $0._accessibilityReduceMotion = true }
            let harness = DockHarness(view, size: CGSize(width: 760, height: 520))
            defer { harness.close() }
            func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
            let stage = try XCTUnwrap(descendants(harness.host).compactMap { $0 as? CompanionStage }.first)
            stage.reduceMotionPreference = { true }; stage.refreshScene()
            harness.press(label)
            let caredFor = pet.state
            let lane = try XCTUnwrap(CompanionSpriteScene.geometry(for: pet.animal, size: stage.bounds.size, playroom: true))
            XCTAssertEqual(stage.companionScene.motion.activity, activity)
            XCTAssertEqual(stage.companionScene.sprite.position.x + lane.muzzleReach * stage.companionScene.motion.facing,
                           lane.x(at: station), accuracy: 0.01)
            let floor = stage.convert(NSPoint(x: stage.bounds.midX, y: stage.bounds.maxY - 20), to: nil)
            harness.click(floor)
            harness.act("Explore the room")
            XCTAssertEqual(pet.state, caredFor, "Exploration must not add another meal or drink")
            let destination = stage.companionScene.motion.x
            XCTAssertEqual(destination, 0.24, accuracy: 0.01)
            for _ in 0..<2 {
                harness.press("Details")
                XCTAssertEqual(stage.companionScene.motion.activity, .look)
                XCTAssertEqual(stage.companionScene.motion.x, destination, accuracy: 0.01,
                               "Opening and closing Details preserves the chosen spot")
            }
        }
    }

    func testEveryMuzzleMeetsBothBowlsAfterResizingOrChangingSides() throws {
        for animal in Companion.animals {
            let scene = CompanionSpriteScene(size: CGSize(width: 380, height: 280))
            scene.animal = animal; scene.playroom = true; scene.reducedMotion = true
            for start in [0.12, 0.88] {
                for (position, activity) in [(0.44, CompanionMotion.Activity.feed), (0.66, .sip)] {
                    scene.receive(CompanionSceneRequest(destination: start, arrival: .play))
                    scene.receive(CompanionSceneRequest(destination: position, arrival: activity))
                    for width in [380.0, 980, 380] {
                        scene.size.width = width; scene.advance(0)
                        let lane = try XCTUnwrap(CompanionSpriteScene.geometry(for: animal, size: scene.size, playroom: true))
                        XCTAssertEqual(lane.x(at: scene.motion.x) + scene.motion.facing * lane.muzzleReach, lane.x(at: position), accuracy: 0.01)
                        XCTAssertEqual(scene.motion.facing, activity == .feed ? 1 : -1)
                        let center = lane.x(at: scene.motion.x)
                        let otherBowl = lane.x(at: activity == .feed ? 0.66 : 0.44)
                        let otherRadius = CompanionRoomStation.food.width(in: scene.size) / 2
                        XCTAssertGreaterThan(abs(center - otherBowl), lane.spriteSize.width / 2 + otherRadius)
                        XCTAssertTrue((0.12...0.88).contains(scene.motion.x))
                    }
                }
            }
        }
    }

    func testGesturesUseDistinctPosesWhileFeetStayGrounded() {
        for animal in Companion.animals {
            var motion = CompanionMotion()
            func pose(_ activity: CompanionMotion.Activity, at time: Double) -> CompanionDrawing.Pose {
                motion.activity = activity; motion.weights = [activity: 1]; motion.elapsed = time; motion.total = time
                return CompanionDrawing.pose(animal: animal, motion: motion, reducedMotion: false)
            }
            let chew = pose(.feed, at: 0.4)
            let crouch = ["Miso", "Black cat", "Orange cat", "Dragon", "Cow", "Husky"].contains(animal) ? 13 : 12
            XCTAssertEqual(CompanionDrawing.frameIndex(animal: animal, motion: motion), crouch)
            XCTAssertEqual(CompanionDrawing.frameIndex(animal: animal, motion: motion, reducedMotion: true), crouch)
            let sip = pose(.sip, at: 0.4)
            XCTAssertEqual(CompanionDrawing.frameIndex(animal: animal, motion: motion), crouch)
            let groom = pose(.groom, at: 0.4)
            let paw = CompanionDrawing.frameIndex(animal: animal, motion: motion)
            XCTAssertNotEqual(chew.head, sip.head)
            XCTAssertNotEqual(sip.head, groom.head)
            XCTAssertEqual(chew.lift, 0); XCTAssertEqual(sip.lift, 0)
            if animal != "Dragon" { XCTAssertEqual(paw, 11) }
            XCTAssertEqual(CompanionDrawing.frameIndex(animal: animal, motion: motion, reducedMotion: true), 11)
            let idle = pose(.idle, at: 0.7)
            if animal == "Dragon" { XCTAssertGreaterThan(idle.lift, 0) } else { XCTAssertEqual(idle.lift, 0) }
            let reduced = CompanionDrawing.pose(animal: animal, motion: motion, reducedMotion: true)
            XCTAssertEqual(reduced.head, 0); XCTAssertEqual(reduced.lift, 0); XCTAssertEqual(reduced.height, 1)
        }
        let scene = CompanionSpriteScene(size: CGSize(width: 320, height: 210))
        scene.receive(CompanionSceneRequest(destination: 0.5, arrival: .sip))
        for _ in 0..<60 { scene.advance(1.0 / 60) }
        XCTAssertNotNil(scene.sprite.warpGeometry)
        scene.reducedMotion = true; scene.advance(0)
        let still = scene.sprite.warpGeometry
        scene.advance(1)
        XCTAssertTrue(scene.sprite.warpGeometry === still)
        XCTAssertEqual(scene.motion.activity, .sip)
    }

    func testRoomDestinationsArriveSmoothlyAndRespectRestAndReduceMotion() {
        var motion = CompanionMotion(seed: 10)
        motion.move(to: 0.8, then: .play)
        var reached = false
        for _ in 0..<900 {
            let before = motion.x
            motion.advance(1.0 / 60, animal: "Orange cat", resting: false)
            XCTAssertLessThan(abs(motion.x - before), 0.007, "Even a care request accelerates into its walk")
            if motion.activity == .play { reached = true; break }
        }
        XCTAssertTrue(reached)
        XCTAssertEqual(motion.x, 0.8, accuracy: 0.005)
        motion.move(to: -100)
        XCTAssertEqual(motion.destination, 0.12)
        motion.move(to: 100)
        XCTAssertEqual(motion.destination, 0.88)
        let beforeInvalid = motion
        motion.move(to: .nan)
        XCTAssertEqual(motion, beforeInvalid)
        motion.advance(0.01, animal: "Orange cat", resting: true)
        let resting = motion
        motion.move(to: 0.3)
        XCTAssertEqual(motion, resting)

        let scene = CompanionSpriteScene(size: CGSize(width: 800, height: 400))
        scene.playroom = true
        scene.advance(0)
        let command = CompanionSceneRequest(destination: 0.8)
        scene.receive(command)
        scene.advance(0.1)
        let moving = scene.motion
        scene.receive(command)
        XCTAssertEqual(scene.motion, moving, "A SwiftUI refresh must not restart the same command")
        scene.reducedMotion = true
        scene.advance(0)
        let distanceWalked = scene.motion.travelDistance
        scene.receive(CompanionSceneRequest(destination: 0.2))
        XCTAssertEqual(scene.motion.x, 0.2, accuracy: 0.01)
        XCTAssertEqual(scene.motion.activity, .look)
        XCTAssertEqual(scene.motion.travelDistance, distanceWalked, "Reduced motion places the sprite without walking")
        XCTAssertEqual(scene.destination(at: -100), 0.12)
        XCTAssertEqual(scene.destination(at: 1000), 0.88)
        for width in [380.0, 800, 2400] {
            let size = CGSize(width: width, height: 600)
            let geometry = CompanionSpriteScene.geometry(for: "Dragon", size: size, playroom: true)!
            scene.size = size; scene.animal = "Dragon"; scene.advance(0)
            XCTAssertEqual(scene.sprite.position.x, geometry.x(at: scene.motion.x), accuracy: 0.001)
            for destination in [0.12, 0.5, 0.88] {
                XCTAssertEqual(scene.destination(at: geometry.x(at: destination)), destination, accuracy: 0.001,
                               "Click, toy and pet coordinates must agree at every room size")
            }
        }
    }

    func testPlayroomStaysInsideWindowWithAndWithoutDetails() throws {
        let pet = Companion(defaults: IntegrationsUI.defaults(self))
        for size in [CGSize(width: 760, height: 520), CGSize(width: 980, height: 660), CGSize(width: 1600, height: 900)] {
            let harness = SettingsHarness(CompanionPlayroomView(pet: pet, accent: .blue), width: size.width, height: size.height)
            defer { harness.close() }
            let stage = try XCTUnwrap(harness.views(CompanionStage.self).first)
            func stageBounds() -> CGRect { stage.convert(stage.bounds, to: harness.host) }
            XCTAssertEqual(stageBounds().minX, 24, accuracy: 1)
            XCTAssertEqual(stageBounds().maxX, size.width - 24, accuracy: 1,
                           "The decorative floor must not expand the SpriteKit room beyond the window")
            XCTAssertTrue(harness.host.bounds.insetBy(dx: 23, dy: 23).contains(stageBounds()))
            XCTAssertEqual(stage.companionScene.size.width, stage.bounds.width, accuracy: 1)
            harness.press("Details")
            let nameField = try XCTUnwrap(harness.views(NSTextField.self).first { $0.isEditable })
            let fieldBounds = nameField.convert(nameField.bounds, to: harness.host)
            XCTAssertLessThan(stageBounds().maxX, fieldBounds.minX, "The room must not overlap the name inspector")
            XCTAssertTrue(harness.host.bounds.insetBy(dx: 23, dy: 23).contains(stageBounds()))
            XCTAssertEqual(stage.companionScene.size.width, stage.bounds.width, accuracy: 1)
        }
    }

    func testCompactPlayroomFitsItsDisplayAndKeepsTheNameEditorWhenResized() async throws {
        let model = DockModel(defaults: IntegrationsUI.defaults(self))
        widgetsIsolate(model)
        let pet = model.toolkit.pet
        pet.rename(String(repeating: "W", count: 24))
        let previous = DockSystemEffect.handler
        DockSystemEffect.handler = { _ in }
        defer { DockSystemEffect.handler = previous; model.companionWindow?.close() }
        model.showCompanionPlayroom()
        let window = try XCTUnwrap(model.companionWindow)
        let host = try XCTUnwrap(window.contentView)
        let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
        WidgetHost.enableAccessibility()
        func fit(_ size: CGSize) async throws -> CGRect {
            let desktop = CGRect(origin: CGPoint(x: -12000, y: -12000), size: size)
            window.setContentSize(CGSize(width: 980, height: 660))
            window.fit(in: desktop, minimum: minimum, centered: true)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(desktop.insetBy(dx: 15, dy: 15).contains(window.frame),
                          "Window \(window.frame) must fit in the simulated desktop \(desktop)")
            return window.convertToScreen(window.contentLayoutRect)
        }
        func element(_ label: String) throws -> NSObject {
            try XCTUnwrap(SettingsHarness.element(label, in: host), label)
        }
        func visibleButton(_ label: String, in viewport: CGRect) throws -> CGRect {
            let button = try element(label)
            let rect = try XCTUnwrap((DockHarness.get(button, "accessibilityFrame") as? NSValue)?.rectValue)
            XCTAssertGreaterThan(rect.width, 0, label)
            XCTAssertGreaterThan(rect.height, 0, label)
            XCTAssertTrue(viewport.contains(rect), "\(label) falls outside the playroom at \(viewport.size)")
            return rect
        }
        func press(_ label: String) throws {
            _ = try element(label).perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        let controls = ["Details", "Toggle playroom full screen", "Feed", "Water", "Play", "Rest"]
        for size in [CGSize(width: 720, height: 480), CGSize(width: 640, height: 440)] {
            let viewport = try await fit(size)
            for label in controls { _ = try visibleButton(label, in: viewport) }
            try press("Details")
            try await Task.sleep(for: .milliseconds(70))
            let field = try visibleButton("companion-name", in: viewport)
            let stage = try XCTUnwrap(descendants(host).compactMap { $0 as? CompanionStage }.first)
            XCTAssertFalse(stage.acceptsFirstResponder, "The animated canvas has no keyboard actions")
            let room = window.convertToScreen(stage.convert(stage.bounds, to: nil))
            XCTAssertTrue(viewport.contains(room))
            XCTAssertLessThan(room.maxX, field.minX)
            XCTAssertGreaterThan(room.width, viewport.width / 2)
            XCTAssertGreaterThan(room.height, 160)
            for label in controls + ["Food bowl", "Water bowl", "Pet bed", "Ribbon ball"] {
                _ = try visibleButton(label, in: viewport)
            }
            try press("Details")
            try await Task.sleep(for: .milliseconds(70))
        }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.showCompanionPlayroom(editName: true)
        let deadline = ContinuousClock.now + .seconds(3)
        while !(window.firstResponder is NSTextView) && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Cloud paws", replacementRange: editor.selectedRange())
        // AppKit constrains an ordered key window to a connected screen. Resize the editor
        // here; the hidden-window checks above already exercised both simulated displays.
        for size in [CGSize(width: 980, height: 660), CGSize(width: 608, height: 376)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(70))
        }
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "Cloud paws")
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(pet.displayName, "Cloud paws")
    }

    func testPlayroomWalkingSpeedAndWingClockAreIndependentOfRoomWidth() throws {
        for (animal, bodyLengthsPerSecond) in [("Orange cat", 0.21), ("Cow", 0.15), ("Rabbit", 0.30), ("Dragon", 0.21)] {
            var wingTimes: [Double] = []
            for width in [380.0, 980, 2400] {
                let scene = CompanionSpriteScene(size: CGSize(width: width, height: 600))
                scene.animal = animal; scene.playroom = true
                scene.receive(CompanionSceneRequest(destination: 0.88))
                for _ in 0..<60 { scene.advance(1.0 / 60) }
                let geometry = try XCTUnwrap(CompanionSpriteScene.geometry(for: animal, size: scene.size, playroom: true))
                let measured = scene.motion.velocity * geometry.travel / geometry.spriteSize.width
                XCTAssertEqual(measured, bodyLengthsPerSecond, accuracy: 0.002,
                               "\(animal) must not run faster in a full-screen room")
                wingTimes.append(scene.motion.flightPhase)
                let frame = scene.frameIndex
                scene.size.width = 3000
                scene.advance(0)
                XCTAssertEqual(scene.frameIndex, frame, "Resizing must not skip walking poses")
                let resized = try XCTUnwrap(CompanionSpriteScene.geometry(for: animal, size: scene.size, playroom: true))
                XCTAssertEqual(scene.motion.velocity * resized.travel / resized.spriteSize.width, measured, accuracy: 0.0001)
                XCTAssertEqual(scene.motion.total, 1, accuracy: 0.0001, "Movement scaling must not slow the animation clock")
            }
            XCTAssertEqual(wingTimes[0], wingTimes[1], accuracy: 0.0001)
            XCTAssertEqual(wingTimes[1], wingTimes[2], accuracy: 0.0001)
        }

        let largeRoom = CompanionSpriteScene(size: CGSize(width: 3000, height: 600))
        largeRoom.animal = "Orange cat"; largeRoom.playroom = true
        largeRoom.receive(CompanionSceneRequest(destination: 0.12))
        for _ in 0..<1260 { largeRoom.advance(1.0 / 60) }
        XCTAssertEqual(largeRoom.motion.activity, .walk, "Finish an unhurried exploration past the ordinary activity timeout")
        for _ in 0..<2400 {
            largeRoom.advance(1.0 / 60)
            if largeRoom.motion.activity != .walk { break }
        }
        XCTAssertEqual(largeRoom.motion.x, 0.12, accuracy: 0.005)
        largeRoom.receive(CompanionSceneRequest(destination: 0.88, arrival: .play))
        var arrived = false
        for _ in 0..<720 {
            largeRoom.advance(1.0 / 60)
            if largeRoom.motion.activity == .play { arrived = true; break }
        }
        XCTAssertTrue(arrived, "A care request should reach the toy even in an ultrawide room")
        XCTAssertEqual(largeRoom.motion.x, 0.88, accuracy: 0.005)
    }

    func testDrawingFromAssetDirectoryAndContexts() throws {
        let folder = try IntegrationsUI.temporaryDirectory(self)
        defer { CompanionDrawing.assetDirectory = nil }
        func png(_ name: String) -> Data {
            let image = NSImage(named: "Companion-" + name + "-pixel")!
            return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        }
        try png("fox").write(to: folder.appendingPathComponent("fox-pixel.png"))
        let catalog = folder.appendingPathComponent("Companion-cow-pixel.imageset")
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        try png("cow").write(to: catalog.appendingPathComponent("cow-pixel.png"))
        CompanionDrawing.assetDirectory = folder
        XCTAssertEqual(CompanionDrawing.rig("Fox")?.frames.count, 16)
        XCTAssertEqual(CompanionDrawing.rig("Cow")?.frames.count, 16)
        XCTAssertNil(CompanionDrawing.rig("Rabbit"))
        CompanionDrawing.assetDirectory = nil

        var motion = CompanionMotion()
        XCTAssertTrue((0..<16).contains(CompanionDrawing.frameIndex(animal: "Unknown", motion: motion)))
        motion.velocity = 0.01
        XCTAssertTrue((0..<8).contains(CompanionDrawing.frameIndex(animal: "Fox", motion: motion)))

        CompanionDrawing.draw(animal: "Fox", motion: motion, in: CGRect(x: 0, y: 0, width: 200, height: 120))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        for (animal, facing, reduced) in [("Rabbit", 1.0, false), ("Cow", -1.0, true), ("Fox", 1.0, false), ("Unknown", 1.0, false)] {
            motion.facing = facing
            CompanionDrawing.draw(animal: animal, motion: motion, in: CGRect(x: 0, y: 0, width: 200, height: 120), reducedMotion: reduced)
        }
    }

    func testSpriteSceneClock() {
        let missing = CompanionSpriteScene(size: CGSize(width: 800, height: 400))
        missing.animal = "Unavailable animal"
        missing.playroom = true
        missing.advance(0.1)
        XCTAssertTrue(missing.sprite.isHidden, "Missing artwork must leave an empty room without crashing")
        XCTAssertTrue(missing.motion.x.isFinite)
        missing.animal = "Fox"
        missing.advance(0.1)
        XCTAssertFalse(missing.sprite.isHidden, "Selecting available artwork must recover the same scene")
        let scene = CompanionSpriteScene(size: CGSize(width: 250, height: 180))
        scene.update(10)
        scene.update(10.5)
        scene.animal = "Dragon"
        var prior = scene.frameIndex
        for _ in 0..<120 {
            scene.advance(1.0 / 60)
            XCTAssertLessThanOrEqual((scene.frameIndex - prior + 8) % 8, 1)
            prior = scene.frameIndex
        }
        scene.reducedMotion = true
        scene.advance(0)
        let still = scene.sprite.position
        scene.advance(1)
        XCTAssertEqual(scene.sprite.position, still)
        XCTAssertEqual(scene.sprite.yScale, 1)
        scene.resetClock()
        scene.update(11)
        XCTAssertTrue((0..<16).contains(scene.frameIndex))
    }

    func testSpriteStageVisibilityAndInput() {
        let stage = CompanionStage(frame: NSRect(x: 0, y: 0, width: 250, height: 180))
        stage.animal = "Fox"; stage.resting = true
        XCTAssertEqual(stage.animal, "Fox"); XCTAssertTrue(stage.resting)
        XCTAssertNil(stage.hitTest(NSPoint(x: 10, y: 10)))
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 250, height: 180), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = stage
        window.orderFront(nil)
        stage.isHidden = true
        XCTAssertTrue(stage.isPaused)
        stage.isHidden = false
        for name in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didUnhideNotification] { NotificationCenter.default.post(name: name, object: window) }
        // A briefly visible, transparent window exercises the unpaused path.
        window.alphaValue = 0.01
        window.setFrameOrigin(NSPoint(x: 0, y: 0))
        window.orderFrontRegardless()
        IntegrationsUI.wait(1) { window.occlusionState.contains(.visible) }
        stage.refreshScene()
        window.level = .floating
        stage.refreshScene()
        XCTAssertFalse(stage.isPaused, "A visible floating Dock must animate")
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertTrue(stage.isPaused, "A retained playroom must stop rendering as soon as it closes")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertFalse(stage.isPaused, "Reopening the retained window resumes its companion")
        window.orderOut(nil)
        stage.refreshScene()
        XCTAssertTrue(stage.isPaused, "A hidden Dock must stop rendering")
        window.contentView = nil
    }

    func testCompanionRespondsToLowPowerReduceMotionAndWindowOrdering() {
        let stage = CompanionStage(frame: NSRect(x: 0, y: 0, width: 166, height: 64))
        var lowPower = false, reducedMotion = false, reads = 0
        stage.lowPowerPreference = { reads += 1; return lowPower }
        stage.reduceMotionPreference = { reducedMotion }
        let window = NSPanel(contentRect: stage.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let onscreen = NSScreen.main?.visibleFrame.origin ?? .zero
        window.setFrameOrigin(onscreen)
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.level = .floating
        window.contentView = stage
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFrontRegardless()
        IntegrationsUI.wait(1) { !stage.isPaused }
        XCTAssertFalse(stage.isPaused)
        window.setFrameOrigin(NSPoint(x: -18000, y: -18000))
        IntegrationsUI.wait(1) { stage.isPaused }
        XCTAssertTrue(stage.isPaused, "A floating window entirely outside the displays is invisible")
        window.setFrameOrigin(onscreen)
        IntegrationsUI.wait(1) { !stage.isPaused }
        XCTAssertFalse(stage.isPaused)
        XCTAssertEqual(stage.preferredFramesPerSecond, 60)

        lowPower = true
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertEqual(stage.preferredFramesPerSecond, 30)
        let unrelated = NSWindow(), previousReads = reads
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: unrelated)
        XCTAssertEqual(reads, previousReads, "Other windows need no companion refresh")

        reducedMotion = true
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertEqual(stage.preferredFramesPerSecond, 1)
        stage.companionScene.receive(.init(destination: 0.66, arrival: .sip))
        let still = stage.companionScene.motion
        stage.receivePlay(1)
        stage.receivePlay(2)
        stage.companionScene.update(100)
        XCTAssertEqual(stage.companionScene.motion, still)
        XCTAssertEqual(still.activity, .sip)
        lowPower = false
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertEqual(stage.preferredFramesPerSecond, 1)
        reducedMotion = false
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertEqual(stage.preferredFramesPerSecond, 60)

        window.orderOut(nil)
        IntegrationsUI.wait(1) { stage.isPaused }
        XCTAssertTrue(stage.isPaused, "An ordered-out floating Dock must stop without a manual refresh")
        window.orderFrontRegardless()
        IntegrationsUI.wait(1) { !stage.isPaused }
        XCTAssertFalse(stage.isPaused)
    }

    func testCompanionsReachCareStationsAtBothFrameRates() {
        let stations: [(Double, CompanionMotion.Activity)] = [(0.66, .sip), (0.88, .play), (0.44, .feed), (0.12, .sleep)]
        for animal in CompanionDrawing.names.keys.sorted() {
            func arrivalTimes(at rate: Int) -> [Double] {
                let scene = CompanionSpriteScene(size: CGSize(width: 560, height: 245))
                scene.animal = animal
                scene.playroom = true
                return stations.map { destination, action in
                    scene.receive(.init(destination: destination, arrival: action))
                    var frames = 0, walkingFrames = Set<Int>()
                    while scene.motion.activity != action && frames < rate * 12 {
                        scene.advance(1 / Double(rate))
                        if scene.motion.activity == .walk { walkingFrames.insert(scene.frameIndex) }
                        frames += 1
                    }
                    XCTAssertEqual(scene.motion.activity, action, "\(animal) at \(rate) fps")
                    XCTAssertFalse(scene.sprite.isHidden)
                    if action == .feed || action == .sip { XCTAssertGreaterThan(walkingFrames.count, 2) }
                    return Double(frames) / Double(rate)
                }
            }
            for (normal, lowPower) in zip(arrivalTimes(at: 60), arrivalTimes(at: 30)) {
                XCTAssertEqual(normal, lowPower, accuracy: 0.10, "\(animal) care should run on elapsed time")
            }
        }
    }
}

// MARK: - Codex usage

final class IntegrationsCodexUsageTests: XCTestCase {
    func testLimitPresentation() throws {
        XCTAssertEqual(LimitWindow(usedPercent: 1, windowDurationMins: 90, resetsAt: nil).title, "90 min")
        XCTAssertEqual(LimitWindow(usedPercent: 1, windowDurationMins: nil, resetsAt: nil).resetDescription, "Reset time unavailable")
        XCTAssertEqual(LimitWindow(usedPercent: 1, windowDurationMins: nil, resetsAt: 1).resetDescription, "Awaiting reset refresh")
        XCTAssertTrue(LimitWindow(usedPercent: 1, windowDurationMins: nil, resetsAt: Date().addingTimeInterval(7200).timeIntervalSince1970).resetDescription.hasPrefix("Resets "))
        XCTAssertEqual(LimitBucket(limitId: nil, limitName: "Named", primary: nil, secondary: nil, planType: nil).title, "Named")
        XCTAssertEqual(LimitBucket(limitId: "codex", limitName: nil, primary: nil, secondary: nil, planType: nil).title, "Codex")
        XCTAssertEqual(LimitBucket(limitId: "other", limitName: nil, primary: nil, secondary: nil, planType: nil).title, "other")
        XCTAssertEqual(LimitBucket(limitId: nil, limitName: nil, primary: nil, secondary: nil, planType: nil).title, "Plan usage")
        let sorted = try JSONDecoder().decode(UsageResponse.self, from: Data(#"{"rateLimitsByLimitId":{"b":{},"codex":{},"a":{},"c":{}}}"#.utf8))
        XCTAssertEqual(sorted.buckets.map(\.0), ["codex", "a", "b", "c"])
        let single = try JSONDecoder().decode(UsageResponse.self, from: Data(#"{"rateLimits":{}}"#.utf8))
        XCTAssertEqual(single.buckets.map(\.0), ["default"])
        XCTAssertTrue(try JSONDecoder().decode(UsageResponse.self, from: Data("{}".utf8)).buckets.isEmpty)
        for error in [UsageError.missingCLI, .timeout, .disconnected, .service, .noWindows] { XCTAssertFalse(error.errorDescription!.isEmpty) }
    }

    func testAppServerFailureModes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DockGroveIntegrations." + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func codex(_ mode: String) throws -> String {
            let path = folder.appendingPathComponent("codex-" + mode).path
            try FileManager.default.copyItem(atPath: try Fixtures.path("CodexFixture"), toPath: path)
            return path
        }
        let buckets = try UsageClient.fetch(custom: try codex("buckets"))
        XCTAssertEqual(buckets.buckets.map(\.0), ["codex", "alpha", "beta", "zeta"])
        for (mode, expected) in [("exit", UsageError.disconnected), ("error", .service), ("nowindows", .noWindows), ("flood", .service)] {
            XCTAssertThrowsError(try UsageClient.fetch(custom: try codex(mode))) { error in
                XCTAssertEqual((error as? UsageError).map { "\($0)" }, "\(expected)", mode)
            }
        }
        XCTAssertThrowsError(try UsageClient.fetch(custom: try codex("hang"), timeout: 0.3)) { XCTAssertEqual(($0 as? UsageError).map { "\($0)" }, "timeout") }
        Thread.sleep(forTimeInterval: 1.3) // Lets the delayed SIGKILL check run.
    }
}

// MARK: - Weather

@MainActor final class IntegrationsWeatherTests: XCTestCase {
    private let reading = WeatherReading(temperature: Measurement(value: 20, unit: .celsius), apparentTemperature: Measurement(value: 19, unit: .celsius),
                                         condition: "Clear", symbolName: "sun.max", date: Date(timeIntervalSince1970: 1_800_000_000),
                                         attributionURL: URL(string: "https://weatherkit.apple.com/legal")!, lightMarkURL: URL(string: "https://example.com/light.png")!, darkMarkURL: URL(string: "https://example.com/dark.png")!)

    private func place(_ address: [String: String]) -> CLPlacemark {
        let postal = CNMutablePostalAddress()
        postal.city = address["city"] ?? ""; postal.state = address["state"] ?? ""; postal.country = address["country"] ?? ""
        return MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 37.3, longitude: -122.0), postalAddress: postal)
    }

    func testFetchNamesPlacesAndRejectsMissingCities() async throws {
        let reading = reading
        let snapshot = try await AppleWeatherClient.fetch(city: "cupertino", enabled: true, geocode: { _ in [self.place(["city": "Cupertino", "state": "CA", "country": "United States"])] }, current: { _ in reading })
        XCTAssertEqual(snapshot.city, "Cupertino, CA, United States")
        XCTAssertEqual(snapshot.condition, "Clear"); XCTAssertEqual(snapshot.darkMarkURL.lastPathComponent, "dark.png")
        let deduplicated = try await AppleWeatherClient.fetch(city: "x", enabled: true, geocode: { _ in [self.place(["city": "Singapore", "state": "Singapore", "country": "Singapore"])] }, current: { _ in reading })
        XCTAssertEqual(deduplicated.city, "Singapore")
        let unnamed = try await AppleWeatherClient.fetch(city: "typed city", enabled: true, geocode: { _ in [self.place([:])] }, current: { _ in reading })
        XCTAssertFalse(unnamed.city.isEmpty)
        do { _ = try await AppleWeatherClient.fetch(city: "nowhere", enabled: true, geocode: { _ in [] }, current: { _ in reading }); XCTFail("Missing city accepted") }
        catch { XCTAssertTrue(error is WeatherLookupError) }

        do { _ = try await AppleWeatherClient.fetch(city: "nowhere", enabled: true, geocode: { _ in throw CLError(.geocodeFoundNoResult) }, current: { _ in reading }); XCTFail("Geocoder missing city accepted") }
        catch { XCTAssertTrue(error is WeatherLookupError) }
    }

    func testAppleWeatherChecksTheSignedCapabilityBeforeSharingTheCity() async throws {
        let reading = reading
        let geocode = AppleWeatherClient.geocode, current = AppleWeatherClient.current
        defer { AppleWeatherClient.geocode = geocode; AppleWeatherClient.current = current }
        var cities: [String] = [], forecasts = 0
        AppleWeatherClient.geocode = { city in
            cities.append(city)
            return [self.place(["city": "Cupertino", "state": "CA"])]
        }
        AppleWeatherClient.current = { _ in forecasts += 1; return reading }
        let suite = "WeatherCapabilityTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kit = Toolkit(store: defaults)
        kit.weatherCity = "  Cupertino  "
        XCTAssertEqual(kit.canRefreshWeather, AppleWeatherClient.hasEntitlement)
        await kit.loadWeather()
        if AppleWeatherClient.hasEntitlement {
            XCTAssertEqual(cities, ["Cupertino"])
            XCTAssertEqual(forecasts, 1)
            XCTAssertEqual(kit.weatherSnapshot?.city, "Cupertino, CA")
        } else {
            XCTAssertEqual(cities, [])
            XCTAssertEqual(forecasts, 0)
            XCTAssertEqual(kit.weatherText, "Unavailable")
            XCTAssertEqual(kit.weatherDetail, AppleWeatherClient.unavailableMessage)
        }
        XCTAssertFalse(kit.weatherLoading)

        cities = []; forecasts = 0
        do {
            _ = try await AppleWeatherClient.fetch(city: "Cupertino", enabled: false)
            XCTFail("An unavailable Apple Weather build must stop before geocoding")
        } catch WeatherError.permissionDenied {}
        XCTAssertTrue(cities.isEmpty)
        XCTAssertEqual(forecasts, 0)

        // A configured provider can still return data with no Apple Weather entitlement.
        kit.weatherFetch = { try await AppleWeatherClient.fetch(city: $0, enabled: true) }
        XCTAssertTrue(kit.canRefreshWeather)
        await kit.loadWeather()
        XCTAssertEqual(cities, ["Cupertino"])
        XCTAssertEqual(forecasts, 1)
        XCTAssertEqual(kit.weatherSnapshot?.city, "Cupertino, CA")
    }
}

