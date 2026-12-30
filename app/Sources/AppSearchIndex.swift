import Foundation

/// Installed-application catalog backed by `AppIndex.yml`. Each app carries its name, location,
/// alternative names, and lookups learned from the searches that led to it. Lookups resolve
/// through hash maps built once per catalog change, so exact names, aliases and learned queries
/// are found without scanning.
struct AppSearchIndex {
    /// Every rebuilt catalog invalidates views cached from its contents, even when its count is unchanged.
    private(set) var revision = UUID()
    struct Record: Equatable {
        var path: String
        var name: String
        var bundleIdentifier: String?
        var modified: Date?
        var aliases: [String] = []
        /// Folded query → number of launches that followed it.
        var lookups: [String: Int] = [:]
        /// Other installed links that open this same bundle.
        var linkedPaths: [String] = []
        /// Older catalogs need one check for labels that removed a literal ".app".
        var checkedFinderName = false

        fileprivate var searchNames: [String] {
            aliases + linkedPaths.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        }

        /// A shortcut can carry history when it is the surviving path to a moved app.
        /// A different installation that still has its own catalog row keeps its history.
        func canSupplyHistory(for newPath: String, installedPaths: Set<String>) -> Bool {
            path == newPath || !installedPaths.contains(path)
        }

        mutating func learn(_ term: String) {
            let count = lookups[term, default: 0]
            lookups[term] = count == .max ? count : count + 1
            trimLookups(keeping: term)
        }

        fileprivate mutating func trimLookups(keeping term: String? = nil) {
            let excess = lookups.count - AppSearchIndex.maxLookupsPerApp
            if excess > 0 {
                let weakest = lookups.filter { $0.key != term }.sorted {
                    $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
                }
                for lookup in weakest.prefix(excess) { lookups.removeValue(forKey: lookup.key) }
            }
        }
    }

    static let maxLookupsPerApp = 40
    static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private(set) var records: [Record]
    let apps: [DockApp]
    private let foldedNames: [String]
    private let foldedPaths: [String]
    private let foldedAliases: [[String]]
    private var byPath: [String: Int] = [:]
    private var byFoldedPath: [String: [Int]] = [:]
    private var byBundle: [String: Int] = [:]
    private var byTerm: [String: [Int]] = [:]
    private var abbreviations: [String: [Int]] = [:]
    private var learned: [String: [(index: Int, count: Int)]] = [:]

    private static func compact(_ term: String) -> String {
        term.filter { !$0.isWhitespace && $0 != "-" }
    }

    private static func nameAbbreviations(_ name: String) -> Set<String> {
        let words = name.split { $0.isWhitespace || $0 == "-" }
        var forms: Set<String> = [compact(name)]
        if words.count > 1, let last = words.last {
            forms.insert(String(words.compactMap(\.first)))
            forms.insert(String(words.dropLast().compactMap(\.first)) + last)
        }
        return forms
    }

    init(_ records: [Record] = []) {
        self.records = records
        apps = records.map { DockApp(url: URL(fileURLWithPath: $0.path)) }
        foldedNames = records.map { Self.fold($0.name) }
        foldedPaths = records.map { Self.fold($0.path) }
        foldedAliases = records.map { $0.searchNames.map(Self.fold).filter { !$0.isEmpty } }
        for (index, record) in records.enumerated() {
            for path in [record.path] + record.linkedPaths {
                if path == record.path || byPath[path] == nil { byPath[path] = index }
                let folded = Self.fold(path)
                if byFoldedPath[folded]?.last != index { byFoldedPath[folded, default: []].append(index) }
            }
            if let bundle = record.bundleIdentifier { byBundle[Self.fold(bundle)] = index }
            let terms = Set([foldedNames[index]] + foldedAliases[index])
            for term in terms { byTerm[term, default: []].append(index) }
            let shortForms = Self.nameAbbreviations(foldedNames[index]).union(foldedAliases[index].map(Self.compact))
            for form in shortForms where form.count > 1 { abbreviations[form, default: []].append(index) }
            for (query, count) in record.lookups where count > 0 { learned[Self.fold(query), default: []].append((index, count)) }
        }
        for key in learned.keys { learned[key]?.sort { $0.count > $1.count } }
    }

    var count: Int { records.count }
    func name(of app: DockApp) -> String {
        if byPath[app.id] != nil { return record(for: app)?.name ?? app.name }
        return record(atPath: app.id)?.name ?? app.name
    }
    private func index(atPath path: String) -> Int? {
        if let exact = byPath[path] { return exact }
        guard let matches = byFoldedPath[Self.fold(path)], matches.count == 1 else { return nil }
        return matches[0]
    }
    func record(atPath path: String) -> Record? { index(atPath: path).map { records[$0] } }
    private func installationIndex(of app: DockApp, matchLegacySpelling: Bool = false) -> Int? {
        let path = app.id
        let cached = byPath[path]
        if let cached, records[cached].path == path { return cached }
        let installation = DockApp.installationPath(app.url)
        if installation != path { return byPath[installation] }
        return matchLegacySpelling ? index(atPath: path) : cached
    }
    func record(for app: DockApp) -> Record? {
        installationIndex(of: app, matchLegacySpelling: true).map { records[$0] }
    }
    func app(atPath path: String) -> DockApp? { index(atPath: path).map { apps[$0] } }
    func app(bundleIdentifier: String) -> DockApp? { byBundle[Self.fold(bundleIdentifier)].map { apps[$0] } }
    /// Apps whose name or any alias equals `term`.
    func apps(named term: String) -> [DockApp] { (byTerm[Self.fold(term)] ?? []).map { apps[$0] } }

    /// Learned queries precede exact names, aliases and abbreviations, then prefixes and
    /// substring matches. Explicit pins can live outside the scanned folders. The Library
    /// can also include a disconnected drive's pins so the user can remove them.
    func search(_ query: String, includePaths: Bool = false, includingPins pins: [DockApp] = [], availableOnly: Bool = true) -> [DockApp] {
        let folded = Self.fold(query)
        var displayed = apps
        var represented = Set<Int>()
        var shortcutNames: [Int: [String]] = [:]
        var exactLinkedPins: [Int] = []
        var redirected: [Int: Set<String>] = [:]
        var external: [DockApp] = []
        for pin in pins {
            let path = pin.id
            let current = installationIndex(of: pin)
            if let former = byPath[path], former != current {
                redirected[former, default: []].insert(path)
            }
            if let index = current {
                if isExactLinkedPin(pin, record: records[index], query: folded) { exactLinkedPins.append(index) }
                if records[index].path != path, byPath[path] != index {
                    shortcutNames[index, default: []].append(Self.fold(pin.name))
                }
                guard represented.insert(index).inserted else { continue }
                // Show the user's actual pin so the Library can remove it even when it is a link.
                if records[index].path != path {
                    displayed[index] = pin
                }
            } else if !availableOnly || pin.isAvailable { external.append(pin) }
        }
        guard !folded.isEmpty else { return displayed + external }
        // Finder can redirect a link between scans. Only its former app needs corrected
        // search terms. Keep independently configured aliases that happen to share its name.
        var revisedTerms: [Int: [String]] = [:]
        var revisedAbbreviations: [Int: Set<String>] = [:]
        for (index, paths) in redirected {
            var record = records[index]
            record.linkedPaths.removeAll(where: paths.contains)
            let aliases = record.searchNames.map(Self.fold)
            revisedTerms[index] = [foldedNames[index]] + aliases
            revisedAbbreviations[index] = Self.nameAbbreviations(foldedNames[index]).union(aliases.map(Self.compact))
        }
        let compact = Self.compact(folded)
        var seen = Set<Int>(), ranked: [DockApp] = []
        func take(_ index: Int) { if seen.insert(index).inserted { ranked.append(displayed[index]) } }
        func takeExact(_ term: String) {
            for index in byTerm[term] ?? [] where revisedTerms[index]?.contains(term) != false { take(index) }
        }
        exactLinkedPins.forEach(take)
        for match in learned[folded] ?? [] {
            // A lookup learned under an old shortcut's actual name should follow the shortcut.
            if let revised = revisedAbbreviations[match.index], !revised.contains(compact),
               abbreviations[compact]?.contains(match.index) == true { continue }
            take(match.index)
        }
        takeExact(folded)
        if compact != folded { takeExact(compact) }
        for index in abbreviations[compact] ?? [] where revisedAbbreviations[index]?.contains(compact) != false { take(index) }
        for index in shortcutNames.keys.sorted() {
            if shortcutNames[index]!.contains(where: { $0 == folded || (compact.count > 1 && Self.nameAbbreviations($0).contains(compact)) }) {
                take(index)
            }
        }

        let words: [Substring] = folded.split(whereSeparator: \.isWhitespace).sorted { $0.count > $1.count }
        // A partial word can stand for each word of a name, in either order. Try the
        // longer prefixes first so a short prefix doesn't claim the only specific match.
        func matchesWords(in names: [String]) -> Bool {
            guard words.count > 1 else { return false }
            return names.contains { name in
                var parts: [Substring] = name.split { !$0.isLetter && !$0.isNumber }
                for word in words {
                    guard let position = parts.firstIndex(where: { $0.hasPrefix(word) }) else { return false }
                    parts.remove(at: position)
                }
                return true
            }
        }
        var partialWords: [DockApp] = []
        var pinnedPrefixes: [DockApp] = [], pinnedSubstrings: [DockApp] = []
        for pin in external {
            let name = Self.fold(pin.name)
            if name == folded || (compact.count > 1 && Self.nameAbbreviations(name).contains(compact)) { ranked.append(pin) }
            else if name.hasPrefix(folded) { pinnedPrefixes.append(pin) }
            else if name.contains(folded) { pinnedSubstrings.append(pin) }
            else if matchesWords(in: [name]) { partialWords.append(pin) }
        }
        var others: [DockApp] = []
        for index in records.indices where !seen.contains(index) {
            var terms = revisedTerms[index] ?? ([foldedNames[index]] + foldedAliases[index])
            if let shortcuts = shortcutNames[index] { terms.append(contentsOf: shortcuts) }
            if terms.contains(where: { $0.hasPrefix(folded) }) { take(index) }
            else if terms.contains(where: { $0.contains(folded) }) || (includePaths && foldedPaths[index].contains(folded)) { others.append(displayed[index]) }
            else if matchesWords(in: terms) { partialWords.append(displayed[index]) }
        }
        return ranked + pinnedPrefixes + others + pinnedSubstrings + partialWords
    }

    /// A Finder shortcut's own name opens its current destination even if that name was
    /// previously learned for the former one. Ordinary app searches keep their usual ranking.
    private func isExactLinkedPin(_ pin: DockApp, record: Record, query: String) -> Bool {
        guard !query.isEmpty, record.path != pin.id || !record.linkedPaths.isEmpty,
              Self.fold(pin.url.deletingPathExtension().lastPathComponent) == query else { return false }
        return record.path != pin.id || DockApp.installationPath(pin.url) != pin.id
    }

    /// The catalog after `app` was opened from a search for `query`, or nil when nothing should be learned.
    func recordingLaunch(of app: DockApp, query: String) -> AppSearchIndex? {
        let term = Self.learnedTerm(for: query)
        guard !term.isEmpty, let index = installationIndex(of: app, matchLegacySpelling: true) else { return nil }
        var updated = self
        updated.revision = UUID()
        updated.records[index].learn(term)
        let lookups = updated.records[index].lookups
        // Learning can evict older terms when an app reaches its history limit.
        var affected: Set<String> = [term]
        for old in records[index].lookups.keys where lookups[old] == nil { affected.insert(Self.fold(old)) }

        for query in affected {
            var hits = updated.learned[query] ?? []
            hits.removeAll { $0.index == index }
            // Older or imported records can contain several spellings that fold together.
            let scores = lookups.lazy.filter { $0.value > 0 && Self.fold($0.key) == query }.map(\.value)
            if let count = scores.max() {
                // A rebuilt index uses the catalog's order to break ties.
                let position = hits.firstIndex { $0.count < count || ($0.count == count && $0.index > index) } ?? hits.endIndex
                hits.insert((index, count), at: position)
            }
            updated.learned[query] = hits.isEmpty ? nil : hits
        }
        return updated
    }

    static func learnedTerm(for query: String) -> String { String(fold(query).prefix(40)) }
}

/// Reads and writes the small YAML subset used by `AppIndex.yml` and the bundled `AppAliases.yml`.
enum AppIndexYAML {
    static func encode(_ records: [AppSearchIndex.Record]) -> String {
        var lines = ["# DockGrove application index.",
                     "# Add alternative names under aliases; lookups are learned from the searches you open apps with.",
                     "version: 1", "apps:"]
        for record in records {
            lines.append("  - name: " + quote(record.name))
            lines.append("    path: " + quote(record.path))
            if record.checkedFinderName { lines.append("    checkedFinderName: true") }
            if let bundle = record.bundleIdentifier { lines.append("    bundle: " + quote(bundle)) }
            if let modified = record.modified { lines.append("    modified: \(modified.timeIntervalSince1970)") }
            lines.append("    aliases: [" + record.aliases.map(quote).joined(separator: ", ") + "]")
            if !record.linkedPaths.isEmpty { lines.append("    links: [" + record.linkedPaths.map(quote).joined(separator: ", ") + "]") }
            if record.lookups.isEmpty { lines.append("    lookups: {}") }
            else {
                lines.append("    lookups:")
                for (query, count) in record.lookups.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }) {
                    lines.append("      " + quote(query) + ": \(count)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Entries without a path are kept so alias seeds can be matched by bundle identifier or name.
    static func decode(_ text: String) -> [AppSearchIndex.Record] {
        var records: [AppSearchIndex.Record] = []
        var current: AppSearchIndex.Record?
        var inLookups = false
        for raw in text.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let indent = raw.prefix { $0 == " " }.count
            var body = trimmed
            if trimmed.hasPrefix("- ") {
                if let current { records.append(current) }
                current = AppSearchIndex.Record(path: "", name: "", bundleIdentifier: nil, modified: nil)
                inLookups = false
                body = String(trimmed.dropFirst(2))
            } else if current == nil || indent < 4 {
                continue
            }
            guard let (key, value) = pair(body) else { continue }
            if inLookups && indent >= 6 && !trimmed.hasPrefix("- ") {
                if let count = Int(value), count > 0 { current?.lookups[AppSearchIndex.fold(key)] = count }
                continue
            }
            inLookups = false
            switch key {
            case "name": current?.name = scalar(value)
            case "path": current?.path = scalar(value)
            case "checkedFinderName": current?.checkedFinderName = value == "true"
            case "bundle": current?.bundleIdentifier = scalar(value)
            case "modified": current?.modified = Double(value).map(Date.init(timeIntervalSince1970:))
            case "aliases": current?.aliases = list(value)
            case "links": current?.linkedPaths = list(value)
            case "lookups": inLookups = value.isEmpty
            default: break
            }
        }
        if let current { records.append(current) }
        return records
    }

    private static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\""
    }
    /// Splits `key: value`, where the key may be quoted.
    private static func pair(_ text: String) -> (String, String)? {
        if text.hasPrefix("\"") {
            guard let (key, rest) = quoted(text), rest.hasPrefix(":") else { return nil }
            return (key, rest.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        guard let colon = text.firstIndex(of: ":") else { return nil }
        return (String(text[..<colon]).trimmingCharacters(in: .whitespaces), text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }
    /// Reads one double-quoted string from the start of `text`, returning it and the remainder.
    private static func quoted(_ text: String) -> (String, Substring)? {
        var result = "", escaped = false, index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let character = text[index]
            if escaped { result.append(character == "n" ? "\n" : character); escaped = false }
            else if character == "\\" { escaped = true }
            else if character == "\"" { return (result, text[text.index(after: index)...]) }
            else { result.append(character) }
            index = text.index(after: index)
        }
        return nil
    }
    private static func scalar(_ value: String) -> String {
        value.hasPrefix("\"") ? quoted(value)?.0 ?? "" : value
    }
    private static func list(_ value: String) -> [String] {
        guard value.hasPrefix("["), value.hasSuffix("]") else { return value.isEmpty ? [] : [scalar(value)] }
        var items: [String] = []
        let separator: (Character) -> Bool = { $0 == " " || $0 == "," }
        var rest = Substring(value.dropFirst().dropLast()).drop(while: separator)
        while !rest.isEmpty {
            let (item, remainder) = listItem(rest)
            items.append(item)
            rest = remainder.drop(while: separator)
        }
        return items
    }

    private static func listItem(_ text: Substring) -> (String, Substring) {
        if text.hasPrefix("\""), let item = quoted(String(text)) { return item }
        let end = text.firstIndex(of: ",") ?? text.endIndex
        return (text[..<end].trimmingCharacters(in: .whitespaces), text[end...])
    }
}

/// Owns `AppIndex.yml` in Application Support. Writes go through one serial queue so learned
/// lookups saved in quick succession land in order.
final class AppIndexStore: @unchecked Sendable {
    /// Tests keep the catalog in memory so they never write to the real Application Support folder.
    static let shared = AppIndexStore(url: TestEnvironment.isXCTest ? nil : BrandStorage.supportDirectory.appendingPathComponent("AppIndex.yml"))
    private let url: URL?
    private let seedURL: URL?
    private static let queue = DispatchQueue(label: "DockGrove.AppIndexStore", qos: .utility)
    private var memory = ""

    /// Pass `nil` to keep the file in memory, for tests.
    init(url: URL?, seedURL: URL? = Bundle.main.url(forResource: "AppAliases", withExtension: "yml")) {
        self.url = url; self.seedURL = seedURL
    }

    func load() -> [AppSearchIndex.Record] {
        Self.queue.sync { read() ?? [] }
    }

    /// A new catalog starts empty. An existing file that can't be read must survive until its
    /// owner can reopen it; a launch should never replace it with a partial catalog.
    private func read() -> [AppSearchIndex.Record]? {
        let text: String
        if let url {
            do {
                text = try String(contentsOf: url, encoding: .utf8)
            } catch CocoaError.fileReadNoSuchFile {
                return []
            } catch {
                return nil
            }
        } else { text = memory }
        return AppIndexYAML.decode(text).filter { !$0.path.isEmpty && !$0.name.isEmpty }
    }

    func save(_ records: [AppSearchIndex.Record]) { Self.queue.sync { write(records) } }

    /// A scan owns the installed paths and bundle metadata. The user and all docks share the
    /// aliases and usage counts in the file, which may have changed since the scan began.
    func reconcile(_ scanned: [AppSearchIndex.Record]) -> [AppSearchIndex.Record] {
        Self.queue.sync {
            guard let latest = read() else { return scanned }
            let scannedPaths = Set(scanned.map(\.path))
            var byPath: [String: AppSearchIndex.Record] = [:]
            for record in latest {
                byPath[record.path] = record
                for link in record.linkedPaths where byPath[link] == nil { byPath[link] = record }
            }
            let records = scanned.map { found in
                // Older catalogs could index an application and its symbolic link separately.
                // Fold those actual saved histories together once when the paths are consolidated.
                var seen = Set<String>()
                let saved = ([found.path] + found.linkedPaths).compactMap { byPath[$0] }.filter { owner in
                    // A redirected link must not copy a still-installed app's aliases or history.
                    owner.canSupplyHistory(for: found.path, installedPaths: scannedPaths) && seen.insert(owner.path).inserted
                }
                guard let first = saved.first else { return found }
                var merged = found
                merged.aliases = first.aliases
                merged.lookups = first.lookups
                for other in saved.dropFirst() {
                    for alias in other.aliases where !merged.aliases.contains(alias) { merged.aliases.append(alias) }
                    for (term, count) in other.lookups {
                        let old = merged.lookups[term, default: 0]
                        merged.lookups[term] = count > Int.max - old ? .max : old + count
                    }
                }
                if saved.count > 1 { merged.trimLookups() }
                return merged
            }
            if records != latest { write(records) }
            return records
        }
    }

    /// Persist one selection against the latest file, preserving changes made by other docks or
    /// a text editor. The caller can immediately rank the selection in its in-memory catalog.
    func recordLaunch(of app: AppSearchIndex.Record, query: String) {
        let term = AppSearchIndex.learnedTerm(for: query)
        guard !term.isEmpty else { return }
        Self.queue.async {
            guard var records = self.read() else { return }
            let index = records.firstIndex { $0.path == app.path } ?? records.firstIndex { saved in
                saved.linkedPaths.contains(app.path) || app.linkedPaths.contains(saved.path)
            }
            if let index {
                records[index].learn(term)
            } else {
                var added = app
                added.learn(term)
                records.append(added)
            }
            self.write(records)
        }
    }

    /// Starter aliases from the bundled seed, keyed by folded bundle identifier and folded name.
    func seedAliases() -> [String: [String]] {
        guard let seedURL, let text = try? String(contentsOf: seedURL, encoding: .utf8) else { return [:] }
        var aliases: [String: [String]] = [:]
        for record in AppIndexYAML.decode(text) where !record.aliases.isEmpty {
            if let bundle = record.bundleIdentifier { aliases[AppSearchIndex.fold(bundle)] = record.aliases }
            if !record.name.isEmpty { aliases[AppSearchIndex.fold(record.name)] = record.aliases }
        }
        return aliases
    }

    private func write(_ records: [AppSearchIndex.Record]) {
        let text = AppIndexYAML.encode(records)
        guard let url else { memory = text; return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}
