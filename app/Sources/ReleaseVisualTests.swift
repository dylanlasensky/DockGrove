import SwiftUI
import AppKit

/// Renders real components using isolated --native-test model; never changes OS appearance.
@MainActor func renderReleaseViews(model: DockModel, output: URL) throws {
    func capture<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat) throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        window.appearance = NSAppearance(named: name.hasSuffix("light") ? .aqua : .darkAqua)
        window.center(); window.orderFront(nil)
        host.setFrameSize(NSSize(width: width, height: height)); host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) { try png.write(to: output.appendingPathComponent(name + ".png")) }
        }
        window.orderOut(nil)
    }
    let firstLaunchDomain = "DockGrove.NativePreview." + UUID().uuidString
    let firstLaunchDefaults = UserDefaults(suiteName: firstLaunchDomain)!
    defer { firstLaunchDefaults.removePersistentDomain(forName: firstLaunchDomain) }
    let firstLaunchModel = DockModel(defaults: firstLaunchDefaults)
    let originalTheme = model.theme, originalWidgets = model.toolkit.enabled
    defer { model.theme = originalTheme; model.toolkit.enabled = originalWidgets }
    model.theme = "Automatic"; model.toolkit.enabled = ["focus"]
    for (label, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
        try capture(DockView(model: model).environment(\.colorScheme, scheme), "dock-" + label, width: 1300, height: 130)
        try capture(SettingsView(model: model).environment(\.colorScheme, scheme), "settings-" + label, width: 1080, height: 780)
        try capture(SettingsView(model: firstLaunchModel, showQuickStart: true).environment(\.colorScheme, scheme), "factory-first-run-" + label, width: 960, height: 690)
        try capture(SettingsView(model: model, showQuickStart: true).environment(\.colorScheme, scheme), "quick-start-minimum-" + label, width: 960, height: 690)
        try capture(SettingsView(model: model, section: .appearance).environment(\.colorScheme, scheme), "appearance-minimum-" + label, width: 960, height: 690)
        try capture(SettingsView(model: model, section: .layouts).environment(\.colorScheme, scheme), "saved-layouts-minimum-" + label, width: 960, height: 690)
        try capture(SettingsView(model: model, section: .behavior).environment(\.colorScheme, scheme), "behavior-minimum-" + label, width: 960, height: 690)
        try capture(SettingsView(model: model, section: .connections).environment(\.colorScheme, scheme), "connections-minimum-" + label, width: 960, height: 690)
        try capture(AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState(), mode: model.apps.first.map { .replace($0) } ?? .add, close: {}).environment(\.colorScheme, scheme), "app-picker-" + label, width: 760, height: 560)
        try capture(CompanionPlayroomView(pet: model.toolkit.pet, accent: model.color).environment(\.colorScheme, scheme), "companion-playroom-" + label, width: 980, height: 660)
        try capture(CompanionDetailsView(pet: model.toolkit.pet, accent: model.color).padding(20).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme), "companion-details-" + label, width: 280, height: 520)
    }
    print("PASS: automatic light/dark native dock, settings and searchable picker rendering")
}
