import AppKit
import SwiftUI
import Combine

enum DockGeometry {
    static func frame(size: CGSize, screen: CGRect, visible: CGRect, edge: String, alignment: Double, elevation: Double, replacing: Bool) -> CGRect {
        let width = min(size.width, screen.width - 20), height = min(size.height, visible.height - 20)
        let x = screen.minX + 10 + (screen.width - width - 20) * min(1,max(0,alignment))
        let bottom = replacing ? screen.minY : visible.minY
        let y: CGFloat
        if edge == "Top" { y = visible.maxY - height }
        else if edge == "Floating" { y = visible.minY + (visible.height-height) * min(1,max(0,elevation)) }
        else { y = bottom }
        return CGRect(x:x,y:y,width:width,height:height)
    }
    static func reserve(_ visible: CGRect, docks: [CGRect]) -> CGRect {
        var bottom = visible.minY, top = visible.maxY
        for dock in docks where dock.intersects(visible) {
            if abs(dock.minY-visible.minY) < 8 { bottom = max(bottom,dock.maxY) }
            if abs(dock.maxY-visible.maxY) < 8 { top = min(top,dock.minY) }
        }
        return CGRect(x:visible.minX,y:bottom,width:visible.width,height:max(100,top-bottom))
    }
}
@MainActor final class ExtraDock: Identifiable {
    let id: String
    let model: DockModel
    let panel: DockPanel
    let settings: NSWindow
    var visibility = DockVisibility()
    var subscriptions = Set<AnyCancellable>()
    init(id: String, defaults: UserDefaults, index: Int, defaultName: String, newStore: Bool, launchActivity: DockAppLaunchActivity? = nil) {
        self.id = id
        if newStore {
            defaults.set(index == 0 ? "Top" : "Floating",forKey:"edge")
            defaults.set(["spotify","pet"],forKey:"widgets"); defaults.set([],forKey:"apps"); defaults.set(false,forKey:"showRunning"); defaults.set(false,forKey:"showUsageCard")
            defaults.set(0.35 + Double(index)*0.2,forKey:"elevation")
        }
        if defaults.string(forKey: "dockName") == nil { defaults.set(defaultName, forKey: "dockName") }
        model = DockModel(defaults: defaults, launchActivity: launchActivity); model.isAdditionalDock = true
        panel = DockPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isFloatingPanel = true; panel.level = .floating; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenNone,.stationary,.ignoresCycle]
        panel.contentView = NSHostingView(rootView:DockView(model:model))
        settings = StudioWindow.make(for: model, visibleFrame: model.selectedScreen?.visibleFrame)
        model.settingsAction = { [weak self] in self?.showSettings() }
        model.closeSettingsAction = { [weak self] in self?.settings.orderOut(nil) }
    }
    func showSettings() { settings.title = model.dockName; DockSystemEffect.handler(.present(settings)) }
}
@MainActor final class DockWorkspace: ObservableObject {
    struct RemovedDock: Identifiable {
        let id: String
        let name: String
        let detail: String
    }

    @Published private(set) var docks: [ExtraDock] = []
    @Published private(set) var removedDocks: [RemovedDock] = []
    private var dockOrder: [String] = []
    var hasRoom: Bool { docks.count < 3 }
    let defaults: UserDefaults
    let prefix: String
    var configure: ((ExtraDock)->Void)?
    private let launchActivity: DockAppLaunchActivity
    init(defaults: UserDefaults, testing: Bool, launchActivity: DockAppLaunchActivity? = nil) {
        self.launchActivity = launchActivity ?? DockAppLaunchActivity()
        self.defaults = defaults; prefix = testing ? "DockGroveUITests.dock." : (LicenseConfiguration.commercial ? "com.wavedock.extra." : "com.wavedock.development.extra.")
    }
    func restore() {
        let active = defaults.stringArray(forKey: "additionalDocks") ?? []
        var seen = Set<String>()
        dockOrder = ((defaults.stringArray(forKey: "additionalDockOrder") ?? []) + active).filter {
            UUID(uuidString: $0) != nil && seen.insert($0).inserted
        }
        for id in active where hasRoom && dockOrder.contains(id) && !docks.contains(where: { $0.id == id }) {
            insert(id, at: docks.count)
        }
        readRemovedDocks()
    }
    func add() {
        guard hasRoom else { return }
        let id = UUID().uuidString
        dockOrder.append(id)
        insert(id, at: docks.count)
        persist()
    }
    func restoreRemovedDock(_ id: String) {
        guard hasRoom, removedDocks.contains(where: { $0.id == id }), let position = dockOrder.firstIndex(of: id) else { return }
        let preceding = Set(dockOrder[..<position])
        insert(id, at: docks.filter { preceding.contains($0.id) }.count)
        persist()
    }
    private func insert(_ id: String, at index: Int) {
        let existingNames = docks.map { $0.model.dockName } + removedDocks.map(\.name) + [defaults.string(forKey: "dockName") ?? ""]
        let names = Set(existingNames.map(DockProfile.nameKey))
        var number = index + 2
        while names.contains(DockProfile.nameKey("Dock \(number)")) { number += 1 }
        let domain = prefix + id
        let store = UserDefaults(suiteName: domain)!
        let defaultName = removedDocks.first { $0.id == id }?.name ?? "Dock \(number)"
        let saved = store.persistentDomain(forName: domain) ?? [:]
        let dock = ExtraDock(id: id, defaults: store, index: index, defaultName: defaultName,
                             newStore: saved.isEmpty, launchActivity: launchActivity)
        configure?(dock)
        docks.insert(dock, at: index)
    }
    func remove(_ id:String) {
        guard let dock = docks.first(where:{$0.id == id}) else { return }
        AppsLauncher.shared.close(ownedBy: dock.model)
        AppsStackPopover.shared.close(ownedBy: dock.model)
        dock.panel.orderOut(nil); dock.settings.orderOut(nil); dock.model.companionWindow?.close(); dock.model.toolkit.windows.overviewWindow?.close(); dock.model.toolkit.voiceMemo.stop()
        // Full widget controls retain their model through the hosting view. Dismantle
        // that view as well as closing its window so a removed dock cannot keep polling.
        dock.model.appPickerWindow?.makeFirstResponder(nil)
        dock.model.appPickerWindow?.close()
        dock.model.appPickerWindow?.contentView = nil
        dock.model.appPickerWindow = nil
        docks.removeAll { $0.id == id }; persist()
    }
    private func readRemovedDocks() {
        let active = Set(docks.map(\.id))
        removedDocks = dockOrder.enumerated().compactMap { index, id in
            guard !active.contains(id), let saved = defaults.persistentDomain(forName: prefix + id), !saved.isEmpty else { return nil }
            let name = (saved["dockName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let edge = saved["edge"] as? String ?? "Bottom"
            return RemovedDock(id: id, name: name.isEmpty ? "Untitled Dock" : name, detail: "\(edge), #\(index + 1)")
        }
    }
    func restoreLabel(for dock: RemovedDock) -> String {
        let duplicate = removedDocks.contains { $0.id != dock.id && $0.name.localizedCaseInsensitiveCompare(dock.name) == .orderedSame }
        return duplicate ? "\(dock.name) (\(dock.detail))" : dock.name
    }
    private func persist() {
        // Keep the existing active IDs authoritative, including for older versions.
        defaults.set(dockOrder, forKey: "additionalDockOrder")
        defaults.set(docks.map(\.id), forKey: "additionalDocks")
        readRemovedDocks()
    }
}
struct DockWorkspaceView: View {
    @ObservedObject var workspace: DockWorkspace
    @ObservedObject var primary: DockModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Each Dock keeps its own apps, widgets, appearance and display.").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(primary.dockName, systemImage: "dock.rectangle")
                        Spacer()
                        Button("Customize") { primary.settingsAction?() }
                    }.padding(12)
                    ForEach(workspace.docks) { dock in DockWorkspaceRow(dock: dock, remove: { workspace.remove(dock.id) }) }
                }
            }
            HStack {
                Button("Add a Dock", action: workspace.add).disabled(!workspace.hasRoom)
                if workspace.removedDocks.count == 1, let dock = workspace.removedDocks.first {
                    Button("Restore \(dock.name)") { workspace.restoreRemovedDock(dock.id) }
                        .lineLimit(1).disabled(!workspace.hasRoom)
                } else if !workspace.removedDocks.isEmpty {
                    RestoreDockMenu(workspace: workspace).fixedSize()
                }
            }
            Text(workspace.hasRoom ? "Removing a Dock saves its layout and widget data here for later."
                 : "All four Docks are in use. Remove one to make room.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20)
    }
}
private struct RestoreDockMenu: NSViewRepresentable {
    @ObservedObject var workspace: DockWorkspace

    final class Coordinator: NSObject {
        weak var workspace: DockWorkspace?
        @MainActor @objc func restore(_ item: NSMenuItem) {
            if let id = item.representedObject as? String { workspace?.restoreRemovedDock(id) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.setAccessibilityLabel("Restore a Dock")
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.workspace = workspace
        let menu = NSMenu()
        menu.addItem(withTitle: "Restore a Dock", action: nil, keyEquivalent: "")
        for dock in workspace.removedDocks {
            let item = menu.addItem(withTitle: workspace.restoreLabel(for: dock), action: #selector(Coordinator.restore(_:)), keyEquivalent: "")
            item.target = context.coordinator
            item.representedObject = dock.id
        }
        button.menu = menu
        button.isEnabled = workspace.hasRoom
    }
}
struct DockWorkspaceRow: View {
    let dock: ExtraDock
    @ObservedObject var model: DockModel
    let remove: ()->Void
    init(dock:ExtraDock,remove:@escaping ()->Void) { self.dock=dock; self.model=dock.model; self.remove=remove }
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                TextField("Dock name", text: $model.dockName)
                Text([model.effectiveEdge, model.selectedScreen?.localizedName].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Show", isOn: Binding(get: { model.visible }, set: { model.setShown($0) }))
                .toggleStyle(.switch).fixedSize()
                .accessibilityLabel(model.dockName.isEmpty ? "Show this Dock" : "Show " + model.dockName)
            Button("Customize", action: dock.showSettings)
            Button("Remove", action: remove)
        }
        .controlSize(.small).padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}
extension DockModel {
    var edgeSelection: Binding<String> {
        Binding(get: { self.effectiveEdge }, set: { edge in
            guard !self.replacingDock, self.toolkit.edge != edge else { return }
            self.toolkit.edge = edge
        })
    }
}

/// Only a control action writes the preference. Reflecting replacement mode just selects a segment.
struct DockEdgeSegments: NSViewRepresentable {
    static let edges = ["Bottom", "Top", "Floating"]
    @Binding var selection: String
    @Environment(\.isEnabled) private var isEnabled

    final class Coordinator: NSObject {
        var selection: Binding<String>
        init(_ selection: Binding<String>) { self.selection = selection }

        @objc func choose(_ control: NSSegmentedControl) {
            guard control.isEnabled, DockEdgeSegments.edges.indices.contains(control.selectedSegment) else { return }
            selection.wrappedValue = DockEdgeSegments.edges[control.selectedSegment]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: Self.edges, trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.choose(_:)))
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel("Edge")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.isEnabled = isEnabled
        control.selectedSegment = Self.edges.firstIndex(of: selection) ?? -1
    }
}

struct DockAppearanceSettings: View {
    @ObservedObject var model: DockModel
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            TextField("Dock name",text:$model.dockName).textFieldStyle(.roundedBorder)
            Picker("Appearance",selection:$model.theme) { ForEach(["Automatic","Glass","Graphite","Pearl","System"],id:\.self) { Text($0) } }
            DockLengthSlider(model:model)
            HStack { Text("Horizontal position"); Slider(value:$model.alignment,in:0...1) }
            Picker("Position",selection:model.edgeSelection) { Text("Bottom").tag("Bottom"); Text("Top").tag("Top"); Text("Floating").tag("Floating") }.disabled(model.replacingDock)
            if model.effectiveEdge == "Floating" { HStack { Text("Floating height"); Slider(value:$model.elevation,in:0...1) }; Text("When hidden, move to the nearer top or bottom screen edge to reveal this dock.").font(.caption).foregroundStyle(.secondary) }
            Button("Reset position") { model.alignment=0.5; model.elevation=0.5; model.widthFraction=1; model.toolkit.edge=model.isAdditionalDock ? "Top" : "Bottom" }
            Toggle("Show Codex usage tile", isOn: model.studioItemVisibility(DockStudioItem(kind: .usage))).disabled(!model.canAccessAI)
            Toggle("Use album colors in music widgets",isOn:$model.albumColors)
            Button("Manage all docks…") { model.manageDocksAction?() }
        }
    }
}
