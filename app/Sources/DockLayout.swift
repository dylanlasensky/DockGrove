import AppKit
import Combine

/// A page contains whole tiles only. Navigation and Settings are outside the page.
struct DockPageLayout {
    static let gap: CGFloat = 10
    static let chrome: CGFloat = 252 // padding, paging, window shelf, Trash and Settings
    static func pages(widths: [CGFloat], available: CGFloat) -> [[Int]] {
        guard !widths.isEmpty else { return [[]] }
        let capacity = max(1, available)
        var result: [[Int]] = [], page: [Int] = [], used: CGFloat = 0
        for (i, width) in widths.enumerated() {
            let needed = width + (page.isEmpty ? 0 : gap)
            if !page.isEmpty && used + needed > capacity { result.append(page); page = []; used = 0 }
            used += width + (page.isEmpty ? 0 : gap); page.append(i)
        }
        if !page.isEmpty { result.append(page) }
        return result
    }
    static func bodyWidth(screenWidth: CGFloat, naturalWidth: CGFloat) -> CGFloat {
        max(1, min(screenWidth - 44, naturalWidth + chrome))
    }
}

enum DockEntry: Identifiable {
    case app(DockApp), add, usage, tool(ToolKind), clock, applications
    var id: String {
        switch self { case .app(let a): return "app:" + a.id; case .add: return "add"; case .usage: return "usage"; case .tool(let k): return k.rawValue; case .clock: return "clock"; case .applications: return DockEntry.applicationsID }
    }
    var title: String {
        switch self { case .app(let a): return a.name; case .add: return "Add to Dock"; case .usage: return "Codex usage"; case .tool(let k): return k.title; case .clock: return "Clock"; case .applications: return "Applications" }
    }
    func width(iconSize: Double, rich: Bool = true, shapes: [String: String] = [:], tileHeight: Double? = nil) -> CGFloat {
        switch self { case .app, .applications: return iconSize + 8; case .add: return 28; case .usage: return rich ? 202 : 177; case .clock: return rich ? 136 : 100
        case .tool(let kind):
            if kind == .separator { return 1 }; if kind == .spacer { return 24 }
            if let shape = WidgetShapeStyle(rawValue: shapes[kind.rawValue] ?? ""), let width = shape.width(height: tileHeight ?? max(64, iconSize + 20)) { return width }; if !rich { return 72 }
            switch kind { case .spotify, .appleMusic, .music, .calendar, .googleCalendar: return 236
            case .tasks, .notes: return 208
            case .focus, .stopwatch: return 170
            case .system, .progress, .appGroups, .water: return 184
            default: return 174 } }
    }
}

/// Per-Dock, short-lived keyboard session. Tile identifiers keep selection stable when a
/// running app disappears or a resize moves its tile onto a different page.
@MainActor final class DockKeyboardNavigation: ObservableObject {
    static let windows = "dock:windows", trash = "dock:trash", settings = "dock:settings", activation = "dock:activation"
    @Published private(set) var selection: String?
    @Published private(set) var reorderFeedback: String?
    private(set) var active = false
    let open = PassthroughSubject<String, Never>()
    private var pages = [[String]]()
    private var controls = [String]()
    private var currentPage = 0
    private var pending: (id: String, action: () -> Void)?

    func layout(pages: [[String]], currentPage: Int, unlocked: Bool) {
        self.pages = pages
        self.currentPage = currentPage
        controls = unlocked ? [Self.windows, Self.trash, Self.settings] : [Self.activation, Self.settings]
        if active, !ordered.contains(where: { $0 == selection }) { selectInitial() }
    }

    private var ordered: [String] { pages.flatMap { $0 } + controls }

    func begin() {
        active = true
        selectInitial()
    }

    private func selectInitial() {
        pending = nil
        reorderFeedback = nil
        if pages.indices.contains(currentPage), let first = pages[currentPage].first { selection = first }
        else { selection = ordered.first }
    }

    func move(_ offset: Int) {
        let items = ordered
        guard pending == nil, let selection, let i = items.firstIndex(of: selection) else { return }
        reorderFeedback = nil
        self.selection = items[(i + offset + items.count) % items.count]
    }

    func reorderSelection(earlier: Bool, in model: DockModel) -> String? {
        guard active, pending == nil, let selection, model.canUseFeatures else { return nil }
        let items = model.studioEntries
        let feedback: String
        if let index = items.firstIndex(where: { $0.id == selection }) {
            let title = items[index].title
            let offset = earlier ? -1 : 1
            if model.moveStudioEntry(selection, by: offset) {
                feedback = "\(title), position \(index + offset + 1) of \(items.count) pinned items."
            } else if items.count == 1 {
                feedback = "\(title) is the only pinned item."
            } else {
                feedback = earlier ? "\(title) is already the first pinned item." : "\(title) is already the last pinned item."
            }
        } else {
            feedback = selection.hasPrefix("app:") ? "Pin this app to move it with the keyboard." : "This Dock control stays in place."
        }
        reorderFeedback = feedback
        return feedback
    }

    func end() {
        pending = nil
        reorderFeedback = nil
        active = false
        selection = nil
    }

    /// A second key can arrive before SwiftUI has mounted the page selected by the first.
    func activate(_ id: String, mounted: Bool, action: @escaping () -> Void) {
        if mounted { action() }
        else { pending = (id, action) }
    }

    func tileAppeared(_ id: String) {
        guard pending?.id == id else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let pending, pending.id == id else { return }
            self.pending = nil
            pending.action()
        }
    }
}

/// A Dock stack's "Sort by" choice, as the Mac Dock offers it for folders. Persisted as `DockModel.stackSort`.
enum StackSortOrder: String, CaseIterable, Identifiable {
    case name = "Name", dateAdded = "Date Added", dateModified = "Date Modified", dateCreated = "Date Created", kind = "Kind"
    var id: String { rawValue }
    var title: String { rawValue }
    /// Names sort A–Z; dates sort newest first; Kind groups by type description, then by name.
    func sorted(_ urls: [URL]) -> [URL] {
        // Each item's sort keys are read once, not on every comparison.
        let keyed = urls.map { (url: $0, kind: kind(of: $0), date: date(of: $0)) }
        return keyed.sorted { a, b in
            if a.kind != b.kind { return a.kind.localizedStandardCompare(b.kind) == .orderedAscending }
            if a.date != b.date { return a.date > b.date }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }.map(\.url)
    }
    private func kind(of url: URL) -> String {
        guard self == .kind else { return "" }
        return (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? ""
    }
    private func date(of url: URL) -> Date {
        let values: URLResourceValues?
        switch self {
        case .name, .kind: return .distantPast
        case .dateAdded: values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey])
        case .dateCreated: values = try? url.resourceValues(forKeys: [.creationDateKey])
        case .dateModified: values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        }
        return (self == .dateAdded ? values?.addedToDirectoryDate : self == .dateCreated ? values?.creationDate : values?.contentModificationDate) ?? .distantPast
    }
}

/// A Dock stack's "Display as" choice: the folder's own icon, or its first items piled up. Persisted as `DockModel.stackDisplay`.
enum StackDisplayStyle: String, CaseIterable, Identifiable {
    case folder = "Folder", stack = "Stack"
    var id: String { rawValue }
    var title: String { rawValue }
}

