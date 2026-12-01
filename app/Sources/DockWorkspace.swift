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
    init(id: String, defaults: UserDefaults, index: Int, launchActivity: DockAppLaunchActivity? = nil) {
        self.id = id
        if defaults.object(forKey:"dockName") == nil {
            defaults.set("Dock \(index+2)",forKey:"dockName"); defaults.set(index == 0 ? "Top" : "Floating",forKey:"edge")
            defaults.set(["spotify","pet"],forKey:"widgets"); defaults.set([],forKey:"apps"); defaults.set(false,forKey:"showRunning"); defaults.set(false,forKey:"showUsageCard")
            defaults.set(0.35 + Double(index)*0.2,forKey:"elevation")
        }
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
    @Published var docks: [ExtraDock] = []
    let defaults: UserDefaults
    let prefix: String
    var configure: ((ExtraDock)->Void)?
    private let launchActivity: DockAppLaunchActivity
    init(defaults: UserDefaults, testing: Bool, launchActivity: DockAppLaunchActivity? = nil) {
        self.launchActivity = launchActivity ?? DockAppLaunchActivity()
        self.defaults = defaults; prefix = testing ? "DockGroveUITests.dock." : (LicenseConfiguration.commercial ? "com.wavedock.extra." : "com.wavedock.development.extra.")
    }
    func restore() {
        let ids = defaults.stringArray(forKey:"additionalDocks") ?? []
        var seen = Set<String>()
        for id in ids.prefix(3) where UUID(uuidString:id) != nil && seen.insert(id).inserted { append(id) }
    }
    func add() { guard docks.count < 3 else { return }; append(UUID().uuidString); persist() }
    private func append(_ id:String) { let dock = ExtraDock(id:id,defaults:UserDefaults(suiteName:prefix+id)!,index: docks.count, launchActivity: launchActivity); configure?(dock); docks.append(dock) }
    func remove(_ id:String) {
        guard let dock = docks.first(where:{$0.id == id}) else { return }
        dock.panel.orderOut(nil); dock.settings.orderOut(nil); dock.model.companionWindow?.close(); dock.model.toolkit.windows.overviewWindow?.close(); dock.model.toolkit.voiceMemo.stop()
        // Full widget controls retain their model through the hosting view. Dismantle
        // that view as well as closing its window so a removed dock cannot keep polling.
        dock.model.appPickerWindow?.makeFirstResponder(nil)
        dock.model.appPickerWindow?.close()
        dock.model.appPickerWindow?.contentView = nil
        dock.model.appPickerWindow = nil
        docks.removeAll { $0.id == id }; persist()
        // Retain scoped data so an accidental removal never deletes notes or recordings.
    }
    private func persist() { defaults.set(docks.map(\.id),forKey:"additionalDocks") }
}
struct DockWorkspaceView: View {
    @ObservedObject var workspace: DockWorkspace
    @ObservedObject var primary: DockModel
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text("A place for every part of your day.").font(.title2.bold())
            Text("Up to four independent docks. Each keeps its own apps, widgets, colors, display, position and page.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack { Label(primary.dockName,systemImage:"dock.rectangle"); Spacer(); Button("Customize") { primary.settingsAction?() } }
            ForEach(workspace.docks) { dock in DockWorkspaceRow(dock:dock,remove:{workspace.remove(dock.id)}) }
            Button("Add a Dock",action:workspace.add).disabled(workspace.docks.count >= 3)
            Text("Only the primary Dock can replace Apple’s Dock. Extra docks also hide in full screen and when your Mac sleeps. Removing a dock keeps its local data.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(24).frame(width:540)
    }
}
struct DockWorkspaceRow: View {
    let dock: ExtraDock
    @ObservedObject var model: DockModel
    let remove: ()->Void
    init(dock:ExtraDock,remove:@escaping ()->Void) { self.dock=dock; self.model=dock.model; self.remove=remove }
    var body: some View { HStack { TextField("Dock name",text:$model.dockName); Toggle("Show",isOn:Binding(get:{ model.visible },set:{ model.setShown($0) })).toggleStyle(.switch).accessibilityLabel(model.dockName.isEmpty ? "Show this Dock" : "Show " + model.dockName); Button("Customize",action:dock.showSettings); Button("Remove",action:remove) }.padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:12)) }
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
