import Foundation
import XCTest
@testable import DockGrove

@MainActor func runAppIndexTests() throws {
    let records = [
        AppSearchIndex.Record(path: "/Applications/Safari.app", name: "Safari", bundleIdentifier: "com.apple.Safari", modified: Date(timeIntervalSince1970: 1_700_000_000.25), aliases: ["browser", "web"]),
        AppSearchIndex.Record(path: "/Applications/Visual Studio Code.app", name: "Visual Studio Code", bundleIdentifier: "com.microsoft.VSCode", modified: nil, aliases: ["vscode", "code"]),
        AppSearchIndex.Record(path: "/Applications/Xcode.app", name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", modified: nil),
        AppSearchIndex.Record(path: "/Applications/Xcode-beta.app", name: "Xcode Beta", bundleIdentifier: nil, modified: nil),
        AppSearchIndex.Record(path: "/Users/test/Applications/Creme.app", name: "Crème \"Studio\"", bundleIdentifier: "test.creme", modified: nil, aliases: ["a, b"], lookups: ["cr": 2]),
    ]
    let index = AppSearchIndex(records)
    precondition(index.app(atPath: "/applications/xcode.app")?.id == "/Applications/Xcode.app" && index.app(atPath: "/Applications/Missing.app") == nil)
    precondition(index.app(bundleIdentifier: "COM.APPLE.SAFARI")?.id == "/Applications/Safari.app")
    precondition(index.apps(named: " Browser ").map(\.id) == ["/Applications/Safari.app"])
    precondition(index.search("code").map(\.id) == ["/Applications/Visual Studio Code.app", "/Applications/Xcode.app", "/Applications/Xcode-beta.app"])
    precondition(index.search("xcode").map(\.id) == ["/Applications/Xcode.app", "/Applications/Xcode-beta.app"])
    precondition(index.search("creme").map(\.id) == ["/Users/test/Applications/Creme.app"])
    precondition(index.search("users").isEmpty && index.search("users", includePaths: true).count == 1)
    precondition(index.search("  ").count == records.count && index.search("zzz").isEmpty)

    precondition(index.search("VS Code").first?.id == "/Applications/Visual Studio Code.app")
    precondition(index.search("vs-code").first?.id == "/Applications/Visual Studio Code.app")
    precondition(index.search("VS C").first?.id == "/Applications/Visual Studio Code.app")
    let commonApps = AppSearchIndex([
        .init(path: "/Applications/Google Chrome.app", name: "Google Chrome", bundleIdentifier: nil, modified: nil),
        .init(path: "/Applications/Messages.app", name: "Messages", bundleIdentifier: nil, modified: nil, aliases: ["iMessage", "SMS"])
    ])
    precondition(commonApps.search("GC").first?.id == "/Applications/Google Chrome.app")
    precondition(commonApps.search("Gor").isEmpty, "unrelated letter subsequences should not match")
    precondition(commonApps.search("SMS").first?.id == "/Applications/Messages.app")

    let outside = DockApp(url: URL(fileURLWithPath: "/Volumes/Custom Apps/External Studio.app"))
    precondition(commonApps.search("ES", includingPins: [outside], availableOnly: false).map(\.id) == [outside.id, "/Applications/Messages.app"])
    precondition(commonApps.search("exter", includingPins: [outside], availableOnly: false) == [outside])
    precondition(commonApps.search("ernal st", includingPins: [outside], availableOnly: false) == [outside])

    // Opening an app from a search teaches that query, and the learned lookup outranks name matches.
    precondition(index.search("x").first?.id == "/Applications/Xcode.app")
    var learned = index
    for _ in 0..<2 { learned = learned.recordingLaunch(of: index.apps[3], query: " X ")! }
    precondition(learned.search("x").first?.id == "/Applications/Xcode-beta.app" && learned.records[3].lookups == ["x": 2])
    precondition(learned.search("vs").first?.id == "/Applications/Visual Studio Code.app")
    precondition(index.recordingLaunch(of: index.apps[0], query: "   ") == nil)
    precondition(index.recordingLaunch(of: DockApp(url: URL(fileURLWithPath: "/Nope.app")), query: "n") == nil)
    var crowded = index
    for n in 0..<(AppSearchIndex.maxLookupsPerApp + 5) { crowded = crowded.recordingLaunch(of: index.apps[0], query: "q\(n)")! }
    precondition(crowded.records[0].lookups.count == AppSearchIndex.maxLookupsPerApp)

    // The YAML round-trips names, locations, aliases, lookups and awkward characters.
    let yaml = AppIndexYAML.encode(learned.records)
    precondition(yaml.contains("path: \"/Applications/Xcode-beta.app\"") && yaml.contains("aliases: [\"browser\", \"web\"]"))
    precondition(AppIndexYAML.decode(yaml) == learned.records)
    precondition(AppIndexYAML.decode("apps:\n  - name: \"Unterminated\n    path: /Apps/U.app\n").first?.name == "", "unterminated quotes read as empty")
    let handwritten = """
    apps:
      - name: Notes
        path: /System/Applications/Notes.app
        aliases: [memo, "quick note"]
        lookups:
          nt: 3
          bad: zero
    """
    let parsed = AppIndexYAML.decode(handwritten)
    precondition(parsed.count == 1 && parsed[0].name == "Notes" && parsed[0].aliases == ["memo", "quick note"] && parsed[0].lookups == ["nt": 3])

    // The store persists the YAML and only adds seed aliases to newly found apps.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("DockGroveIndex." + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let seed = root.appendingPathComponent("seed.yml")
    try Data("apps:\n  - name: \"Alpha\"\n    aliases: [\"first\"]\n".utf8).write(to: seed)
    let store = AppIndexStore(url: root.appendingPathComponent("AppIndex.yml"), seedURL: seed)
    precondition(store.load().isEmpty && store.seedAliases() == ["alpha": ["first"]])
    store.save(learned.records)
    precondition(store.load() == learned.records)
    store.save(index.records)

    let apps = root.appendingPathComponent("Apps")
    for name in ["Beta", "Alpha"] { try FileManager.default.createDirectory(at: apps.appendingPathComponent(name + ".app"), withIntermediateDirectories: true) }
    let first = Toolkit.applicationRecords([apps.path], seeds: store.seedAliases()).filter { $0.path.hasPrefix(apps.standardizedFileURL.path) }
    precondition(first.map(\.name) == ["Alpha", "Beta"] && first[0].aliases == ["first"] && first[1].aliases.isEmpty)
    var edited = first; edited[0].name = "Cached Alpha"; edited[0].aliases = ["mine"]; edited[0].lookups = ["al": 1]
    let second = Toolkit.applicationRecords([apps.path], cached: edited, seeds: store.seedAliases()).filter { $0.path.hasPrefix(apps.standardizedFileURL.path) }
    precondition(second.map(\.name) == ["Beta", "Cached Alpha"] && second[1].aliases == ["mine"] && second[1].lookups == ["al": 1])
    print("PASS: YAML app index lookups by path/bundle/name/alias, learned search ranking and cap, YAML round-trip and hand-edited files, seed aliases, incremental rescan")
}

@MainActor final class AppIndexPersistenceTests: XCTestCase {
    func testAppLabelPreservesTheFinderLocalizationAndOnlyDropsTheActualSuffix() {
        let url = URL(fileURLWithPath: "/Volumes/Offline/Name.app.app")
        XCTAssertEqual(DockApp.name(for: url, finderName: "Éditeur.app"), "Éditeur.app")
        XCTAssertEqual(DockApp.name(for: url, finderName: "Name.app"), "Name.app")
        XCTAssertEqual(DockApp.name(for: url, finderName: "Name.app.app"), "Name.app")
        XCTAssertEqual(DockApp.name(for: url, finderName: url.path), "Name.app")
        let mixed = URL(fileURLWithPath: "/Volumes/Offline/Lumen.APP Tools.App")
        XCTAssertEqual(DockApp.name(for: mixed, finderName: "Lumen.APP Tools.App.app"), "Lumen.APP Tools")
        let file = URL(fileURLWithPath: "/Volumes/Offline/Name.document")
        XCTAssertEqual(DockApp.name(for: file, finderName: file.lastPathComponent), "Name.document")
    }

    func testExternalAliasEditsAndLaunchesFromTwoDocksSurviveRefreshAndRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let apps = root.appendingPathComponent("Apps")
        let url = root.appendingPathComponent("AppIndex.yml")
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Postal.app"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func dock() -> Toolkit {
            let kit = Toolkit(store: defaults)
            kit.applicationRoots = [apps.path]
            kit.appIndexStore = AppIndexStore(url: url, seedURL: nil)
            return kit
        }
        func refresh(_ kit: Toolkit) async throws {
            kit.scanApplications(force: true)
            let deadline = ContinuousClock.now + .seconds(8)
            while kit.scanningApps && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(kit.scanningApps)
        }
        let first = dock(), second = dock()
        try await refresh(first)
        try await refresh(second)
        let app = try XCTUnwrap(first.appIndex.apps(named: "Postal").first)
        func editAliases(_ aliases: [String]) throws {
            var manual = first.appIndexStore.load()
            let index = try XCTUnwrap(manual.firstIndex { $0.path == app.id })
            manual[index].aliases = aliases
            try Data(AppIndexYAML.encode(manual).utf8).write(to: url, options: .atomic)
        }
        try editAliases(["post office"])
        try await refresh(first)
        XCTAssertEqual(first.appIndex.apps(named: "post office"), [app])
        try editAliases(["mailroom"])
        first.recordLaunch(app, query: "Shared")
        first.recordLaunch(app, query: "alpha")
        second.recordLaunch(app, query: " shared ")
        second.recordLaunch(app, query: "beta")
        let saved = try XCTUnwrap(second.appIndexStore.load().first { $0.path == app.id })
        XCTAssertEqual(saved.aliases, ["mailroom"])
        XCTAssertEqual(saved.lookups, ["shared": 2, "alpha": 1, "beta": 1])
        try await refresh(first)
        XCTAssertEqual(first.appIndex.apps(named: "mailroom"), [app])
        XCTAssertTrue(first.appIndex.apps(named: "post office").isEmpty)

        try editAliases([])
        second.recordLaunch(app, query: "beta")
        let restarted = dock()
        try await refresh(restarted)
        let latest = try XCTUnwrap(restarted.appIndex.record(atPath: app.id))
        XCTAssertEqual(latest.aliases, [])
        XCTAssertEqual(latest.lookups, ["shared": 2, "alpha": 1, "beta": 2])
        XCTAssertEqual(restarted.appIndex.search("alpha"), [app])
        XCTAssertTrue(restarted.appIndex.search("mailroom").isEmpty)
    }

    func testLearningMatchesFreshRankingAcrossAliasesTiesEvictionsAndPins() throws {
        let link = DockApp(url: URL(fileURLWithPath: "/Apps/Linked Studio.app"))
        let external = DockApp(url: URL(fileURLWithPath: "/Volumes/Offline/Résumé External.app"))
        var fullHistory = ["resume": 2, "discard": 1]
        for i in 0..<38 { fullHistory["history \(i)"] = 7 }
        let a = AppSearchIndex.Record(path: "/Apps/Alpha.app", name: "Alpha", aliases: ["résumé"], lookups: ["resume": 1])
        let b = AppSearchIndex.Record(path: "/Apps/Beta.app", name: "Beta Studio", lookups: fullHistory, linkedPaths: [link.id])
        let c = AppSearchIndex.Record(path: "/Apps/Gamma.app", name: "Gamma", lookups: ["resume": 1, "discard": 2])
        let d = AppSearchIndex.Record(path: "/Apps/Paper.app", name: "Résumé", aliases: ["résumé"])
        let original = AppSearchIndex([a, b, c, d])
        let pins = [link, external]
        func results(_ index: AppSearchIndex, _ query: String) -> [String] {
            index.search(query, includePaths: true, includingPins: pins, availableOnly: false).map(\.id)
        }
        var current = original
        for (app, query) in [(original.apps[0], " RÉSUMÉ "), (link, "Fresh"), (original.apps[2], "resume"), (link, "resume")] {
            let next = try XCTUnwrap(current.recordingLaunch(of: app, query: query))
            XCTAssertNotEqual(next.revision, current.revision)
            let rebuilt = AppSearchIndex(next.records)
            for term in ["résumé", "fresh", "discard", "linked studio", "history 0", "studio be", "offline", ""] {
                XCTAssertEqual(results(next, term), results(rebuilt, term), term)
            }
            if query == " RÉSUMÉ " {
                XCTAssertEqual(results(next, "resume"), [a.path, link.id, c.path, d.path, external.id], "Earlier catalog entry wins a tie")
            }
            current = next
        }
        XCTAssertEqual(results(original, "resume"), [link.id, a.path, c.path, d.path, external.id])
        XCTAssertEqual(results(current, "resume"), [link.id, a.path, c.path, d.path, external.id])
        XCTAssertEqual(results(current, "discard"), [c.path], "Evict only the chosen app from the old term")
        XCTAssertEqual(results(current, "fresh"), [link.id])
        let replaced = try XCTUnwrap(current.recordingLaunch(of: link, query: "new term"))
        XCTAssertTrue(results(replaced, "fresh").isEmpty, "Remove a learned query when its last app evicts it")
        XCTAssertEqual(results(replaced, "new term"), [link.id])
        XCTAssertEqual(current.record(atPath: link.id)?.lookups.count, AppSearchIndex.maxLookupsPerApp)
        XCTAssertEqual(original.record(atPath: link.id)?.lookups["discard"], 1)
        XCTAssertEqual(current.apps(named: "RÉSUMÉ").map(\.id), [a.path, d.path])
        XCTAssertNil(current.recordingLaunch(of: external, query: "fresh"))
        XCTAssertNil(current.recordingLaunch(of: link, query: " "))

        // Imported spellings can fold to the same key. Preserve the greatest effective score.
        var variant = a
        variant.lookups = ["résumé": 8, "resume": 1, "limit": .max]
        let variants = AppSearchIndex([b, variant])
        let learned = try XCTUnwrap(variants.recordingLaunch(of: variants.apps[1], query: "résumé"))
        XCTAssertEqual(results(learned, "resume"), results(AppSearchIndex(learned.records), "resume"))
        XCTAssertEqual(results(learned, "resume").first, a.path)
        let saturated = try XCTUnwrap(learned.recordingLaunch(of: variants.apps[1], query: "limit"))
        XCTAssertEqual(saturated.records, learned.records)
        XCTAssertNotEqual(saturated.revision, learned.revision)
    }

    func testPinnedLinkRetargetedBetweenScansUsesItsCurrentApplication() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let old = DockApp(url: apps.appendingPathComponent("Editor One.app"))
        let next = DockApp(url: apps.appendingPathComponent("Editor Two.app"))
        let outside = DockApp(url: root.appendingPathComponent("Custom/External.app"))
        let shortcut = DockApp(url: apps.appendingPathComponent("Current version.app"))
        for app in [old, next, outside] { try manager.createDirectory(at: app.url, withIntermediateDirectories: true) }
        try manager.createSymbolicLink(at: shortcut.url, withDestinationURL: old.url)
        let index = AppSearchIndex([.init(path: old.id, name: "Editor One", aliases: ["vintage"],
                                          lookups: ["current version": 4, "my classic": 2], linkedPaths: [shortcut.id]),
                                    .init(path: next.id, name: "Editor Two")])
        XCTAssertEqual(index.search("Current version", includingPins: [shortcut]), [shortcut])
        try manager.removeItem(at: shortcut.url)
        try manager.createSymbolicLink(at: shortcut.url, withDestinationURL: next.url)
        XCTAssertEqual(index.search("Editor One", includingPins: [shortcut]), [old])
        XCTAssertEqual(index.search("vintage", includingPins: [shortcut]), [old])
        XCTAssertEqual(index.search("Editor Two", includingPins: [shortcut]), [shortcut])
        XCTAssertEqual(index.search("Current version", includingPins: [shortcut]), [shortcut])
        XCTAssertEqual(index.search("current", includingPins: [shortcut]), [shortcut])
        XCTAssertEqual(index.search("Current version", includingPins: [next, shortcut]), [next])
        XCTAssertEqual(index.search("my classic", includingPins: [shortcut]), [old])
        XCTAssertEqual(index.name(of: shortcut), "Editor Two")
        let learned = try XCTUnwrap(index.recordingLaunch(of: shortcut, query: "my editor"))
        XCTAssertEqual(learned.search("my editor", includingPins: [shortcut]), [shortcut])
        XCTAssertEqual(learned.record(for: next)?.lookups["my editor"], 1)
        XCTAssertNil(learned.record(for: old)?.lookups["my editor"])
        let store = AppIndexStore(url: nil, seedURL: nil)
        store.save(learned.records)
        var scanned = index.records
        scanned[0].linkedPaths = []
        scanned[1].linkedPaths = [shortcut.id]
        let refreshed = AppSearchIndex(store.reconcile(scanned))
        XCTAssertEqual(refreshed.record(for: next)?.lookups, ["my editor": 1])
        XCTAssertEqual(refreshed.record(for: next)?.aliases, [])
        XCTAssertEqual(refreshed.search("vintage", includingPins: [shortcut]), [old])
        XCTAssertEqual(refreshed.search("Current version", includingPins: [shortcut]).first, shortcut)
        XCTAssertEqual(AppSearchIndex(store.load()).record(for: old)?.lookups, index.records[0].lookups)
        try manager.removeItem(at: shortcut.url)
        try manager.createSymbolicLink(at: shortcut.url, withDestinationURL: outside.url)
        XCTAssertEqual(index.search("Current version", includingPins: [shortcut]), [shortcut])
        XCTAssertEqual(index.search("Editor One", includingPins: [shortcut]), [old])
        XCTAssertEqual(index.name(of: shortcut), shortcut.name)
        XCTAssertNil(index.record(for: shortcut))
        XCTAssertNil(index.recordingLaunch(of: shortcut, query: "another editor"))
        let fresh = Toolkit.applicationRecords([apps.path], cached: store.load()).filter { $0.path.hasPrefix(apps.path) }
        let externalScan = AppSearchIndex(store.reconcile(fresh))
        XCTAssertEqual(externalScan.record(for: shortcut)?.lookups, [:])
        XCTAssertEqual(externalScan.record(for: shortcut)?.aliases, [])
        XCTAssertEqual(externalScan.search("Current version", includingPins: [shortcut]).first, shortcut)
        XCTAssertEqual(externalScan.search("vintage", includingPins: [shortcut]), [old])
    }

    func testScanReconcilesWithLatestLearningAndKeepsDistinctAppPaths() throws {
        let store = AppIndexStore(url: nil, seedURL: nil)
        let upper = AppSearchIndex.Record(path: "/Apps/Tool.app", name: "Studio", aliases: ["design"])
        let lower = AppSearchIndex.Record(path: "/Apps/tool.app", name: "Audio", aliases: ["mix"])
        let index = AppSearchIndex([upper, lower])
        XCTAssertEqual(index.record(atPath: upper.path), upper)
        XCTAssertEqual(index.record(atPath: lower.path), lower)
        XCTAssertNil(index.record(atPath: "/Apps/TOOL.app"))
        let app = try XCTUnwrap(index.app(atPath: upper.path))
        let ranked = try XCTUnwrap(index.recordingLaunch(of: app, query: "work"))
        XCTAssertEqual(ranked.records[0].lookups, ["work": 1])
        XCTAssertEqual(ranked.records[1].lookups, [:])
        store.recordLaunch(of: upper, query: " ")
        XCTAssertTrue(store.load().isEmpty)
        store.recordLaunch(of: upper, query: "work")
        let staleScan = [upper, lower]
        var latest = try XCTUnwrap(store.load().first)
        latest.aliases = ["draw"]
        latest.lookups["work"] = .max
        store.save([latest])
        store.recordLaunch(of: upper, query: "work")
        let committed = store.reconcile(staleScan)
        XCTAssertEqual(committed, [latest, lower])
        XCTAssertEqual(store.load(), committed)
    }

    func testUnreadableCatalogIsPreservedWhileInstalledAppsRemainAvailable() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yml")
        let original = Data([0x80, 0x81, 0xC0])
        try original.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = AppIndexStore(url: file)
        let app = AppSearchIndex.Record(path: "/Apps/Postal.app", name: "Postal")
        XCTAssertTrue(store.load().isEmpty)
        store.recordLaunch(of: app, query: "mail")
        XCTAssertEqual(store.reconcile([app]), [app])
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testDiscoverySkipsPrivateAppsInsideBothFrameworksAndOpaquePackages() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let framework = root.appendingPathComponent("BuildKit.framework")
        let package = root.appendingPathComponent("Preview.bundle")
        let editor = root.appendingPathComponent("Vendor/Editor.app")
        for app in [framework.appendingPathComponent("Versions/A/Resources/Build Helper.app"),
                    package.appendingPathComponent("Contents/Helpers/Preview Helper.app"), editor] {
            try files.createDirectory(at: app, withIntermediateDirectories: true)
        }

        // Foundation descends into frameworks, but automatically skips opaque packages.
        let directory = try framework.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        XCTAssertEqual(directory.isDirectory, true)
        XCTAssertEqual(directory.isSymbolicLink, false)
        XCTAssertEqual(directory.isPackage, false)
        XCTAssertEqual(try package.resourceValues(forKeys: [.isPackageKey]).isPackage, true)

        let paths = Toolkit.applicationRecords([root.path]).map(\.path).filter { $0.hasPrefix(root.path + "/") }
        XCTAssertEqual(paths, [editor.path], "Private helpers must stay out of search while neighboring apps remain discoverable")
    }

    func testVendorFoldersDiscoverAppsOnceAndKeepOldLinkedPinsAndSearchHistory() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let apps = root.appendingPathComponent("Applications")
        let vendor = apps.appendingPathComponent("Design Tools/Acme")
        let studio = vendor.appendingPathComponent("Studio.app")
        let shortcut = apps.appendingPathComponent("Painter.app")
        let external = root.appendingPathComponent("External/Lab.app")
        let externalLink = apps.appendingPathComponent("My Lab.app")
        defer { try? files.removeItem(at: root) }
        for url in [studio.appendingPathComponent("Contents/Helpers/Invisible.app"), external,
                    apps.appendingPathComponent("Suite.localized/Notes.app"),
                    apps.appendingPathComponent("Vendor.bundle/Contents/Private.app"),
                    apps.appendingPathComponent(".hidden/Secret.app")] {
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try files.createSymbolicLink(at: shortcut, withDestinationURL: studio)
        try files.createSymbolicLink(at: externalLink, withDestinationURL: external)
        try files.createSymbolicLink(at: vendor.appendingPathComponent("Loop"), withDestinationURL: apps)
        try Data("file".utf8).write(to: apps.appendingPathComponent("Fake.app"))
        let found = Toolkit.applicationRecords([apps.path, vendor.path]).filter { $0.path.hasPrefix(apps.path) }
        XCTAssertEqual(found.map(\.name), ["My Lab", "Notes", "Studio"])
        var original = try XCTUnwrap(found.first { $0.name == "Studio" })
        XCTAssertEqual(original.linkedPaths, [shortcut.path])

        let store = AppIndexStore(url: root.appendingPathComponent("AppIndex.yml"))
        original.linkedPaths = []
        original.aliases = ["draw"]
        original.lookups = ["art": 2]
        let oldLink = AppSearchIndex.Record(path: shortcut.path, name: "Painter", aliases: ["paint"], lookups: ["art": 3, "canvas": 1])
        store.save([original, oldLink])
        _ = store.reconcile(found)
        store.recordLaunch(of: oldLink, query: "art") // A different dock still holds the old link.
        let index = AppSearchIndex(store.reconcile(found))
        let primary = try XCTUnwrap(index.record(atPath: studio.path))
        XCTAssertEqual(primary.lookups, ["art": 6, "canvas": 1])
        XCTAssertEqual(primary.aliases, ["draw", "paint"])
        XCTAssertEqual(index.search("Painter").map(\.id), [studio.path])
        XCTAssertEqual(index.search("paint").map(\.id), [studio.path])
        let pinnedLink = DockApp(url: shortcut)
        XCTAssertEqual(index.search("Studio", includingPins: [pinnedLink]), [pinnedLink])
        XCTAssertEqual(index.search("Studio", includingPins: [pinnedLink], availableOnly: false), [pinnedLink])
        let installed = DockApp(url: studio)
        let savedCopies = [pinnedLink, installed]
        XCTAssertEqual(index.search("", includingPins: savedCopies).filter(savedCopies.contains), [pinnedLink])
        XCTAssertEqual(index.search("", includingPins: [installed, pinnedLink]).filter(savedCopies.contains), [installed])
        XCTAssertEqual(index.record(atPath: shortcut.path), primary)
        XCTAssertEqual(AppIndexYAML.decode(AppIndexYAML.encode(index.records)), index.records)

        // The real bundle moves outside Applications, but the user's installed link survives.
        let moved = root.appendingPathComponent("External/Studio.app")
        try files.moveItem(at: studio, to: moved)
        try files.removeItem(at: shortcut)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: moved)
        let rescanned = Toolkit.applicationRecords([apps.path], cached: index.records)
        store.recordLaunch(of: primary, query: "edit")
        let afterMove = AppSearchIndex(store.reconcile(rescanned))
        let relocated = try XCTUnwrap(afterMove.record(atPath: shortcut.path))
        XCTAssertEqual(relocated.path, shortcut.path)
        XCTAssertEqual(relocated.aliases, ["draw", "paint"])
        XCTAssertEqual(relocated.lookups, ["art": 6, "canvas": 1, "edit": 1])
        store.recordLaunch(of: primary, query: "edit") // A stale chooser selects the surviving link.
        let refreshed = AppSearchIndex(store.load())
        XCTAssertNil(refreshed.record(atPath: studio.path))
        XCTAssertEqual(refreshed.record(atPath: shortcut.path)?.lookups["edit"], 2)
    }
}
