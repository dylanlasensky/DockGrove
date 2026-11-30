import SwiftUI
import AppKit
import SpriteKit
import ScreenCaptureKit

/// Capture only this test's own window. WindowServer preserves SwiftUI layers in
/// front of the Metal scene, including the food bowl when a pet walks behind it.
@MainActor private func captureOwnWindow(_ window: NSWindow) async throws -> NSBitmapImageRep {
    let windowID = CGWindowID(window.windowNumber)
    let unavailable = NSError(domain: "DockGrove.NativePreview", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "The native preview window could not be captured"])
    if #available(macOS 14.4, *) {
        let allowed = try await SCShareableContent.currentProcess
        guard let own = allowed.windows.first(where: { $0.windowID == windowID }) else { throw unavailable }
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.width = Int((window.frame.width * window.backingScaleFactor).rounded())
        configuration.height = Int((window.frame.height * window.backingScaleFactor).rounded())
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return NSBitmapImageRep(cgImage: image)
    }
    // Sonoma 14.0–14.3 predates the current-process filter.
    guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, windowID, [.boundsIgnoreFraming, .bestResolution]) else { throw unavailable }
    return NSBitmapImageRep(cgImage: image)
}

/// AppKit's bitmap capture omits Metal layers. Put the scene's current illustrated pose
/// into exactly the rectangle the live stage displays, without capturing the user's screen.
@MainActor private func captureCompanions(in host: NSView, bitmap: NSBitmapImageRep) throws -> Int {
    func stages(in view: NSView) -> [CompanionStage] {
        if let stage = view as? CompanionStage { return [stage] }
        return view.subviews.flatMap(stages)
    }
    func hasPixels(_ image: CGImage) -> Bool {
        var sample = [UInt8](repeating: 0, count: 24 * 24 * 4)
        return sample.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 24, height: 24, bitsPerComponent: 8,
                                          bytesPerRow: 24 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24))
            return stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 20 }
        }
    }
    var drawn = 0
    for stage in stages(in: host) where !stage.isHiddenOrHasHiddenAncestor {
        let scene = stage.companionScene, sprite = scene.sprite
        guard !sprite.isHidden, !sprite.frame.isEmpty else { continue }
        let stageBounds = host.convert(stage.bounds, from: stage)
        guard stageBounds.intersects(host.bounds), let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { continue }
        let renderer = SKView(frame: stage.bounds)
        let rendered = renderer.texture(from: scene)?.cgImage()
        let image: CGImage
        let mirrored: Bool
        let bounds: CGRect
        if let rendered, hasPixels(rendered) {
            image = rendered
            bounds = stageBounds // The rendered scene includes the space around the animal.
            mirrored = false
        } else if let rig = CompanionDrawing.rig(scene.animal), rig.frames.indices.contains(scene.frameIndex) {
            image = rig.frames[scene.frameIndex]
            let frame = sprite.frame
            let first = host.convert(stage.convert(frame.origin, from: scene), from: stage)
            let second = host.convert(stage.convert(CGPoint(x: frame.maxX, y: frame.maxY), from: scene), from: stage)
            bounds = CGRect(x: min(first.x, second.x), y: min(first.y, second.y), width: abs(second.x - first.x), height: abs(second.y - first.y))
            mirrored = sprite.xScale < 0
        } else {
            throw NSError(domain: "DockGrove.NativePreview", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing companion artwork for " + scene.animal])
        }
        context.saveGState()
        // NSGraphicsContext already scales Retina bitmap reps. Start in device pixels before
        // applying the host's point-to-pixel conversion, or the animal lands twice as far away.
        context.concatenate(context.ctm.inverted())
        context.scaleBy(x: CGFloat(bitmap.pixelsWide) / host.bounds.width, y: CGFloat(bitmap.pixelsHigh) / host.bounds.height)
        context.translateBy(x: bounds.midX, y: host.isFlipped ? host.bounds.height - bounds.midY : bounds.midY)
        if mirrored { context.scaleBy(x: -1, y: 1) }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -bounds.width / 2, y: -bounds.height / 2, width: bounds.width, height: bounds.height))
        context.restoreGState()
        drawn += 1
    }
    return drawn
}

/// Renders real components using isolated --native-test model; never changes OS appearance.
@MainActor func renderReleaseViews(model: DockModel, output: URL) async throws {
    func control(_ label: String, in node: NSObject) -> NSObject? {
        for key in ["accessibilityLabel", "accessibilityTitle"] {
            let selector = NSSelectorFromString(key)
            if node.responds(to: selector), node.perform(selector)?.takeUnretainedValue() as? String == label { return node }
        }
        let children = NSSelectorFromString("accessibilityChildren")
        if node.responds(to: children), let items = node.perform(children)?.takeUnretainedValue() as? [NSObject] {
            for item in items { if let match = control(label, in: item) { return match } }
        }
        return nil
    }
    func prepare<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat, pressing labels: [String]) throws -> (NSHostingView<V>, NSWindow) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        window.appearance = NSAppearance(named: name.hasSuffix("light") ? .aqua : .darkAqua)
        window.center(); window.orderFront(nil)
        host.setFrameSize(NSSize(width: width, height: height)); host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        for label in labels {
            let press = NSSelectorFromString("accessibilityPerformPress")
            guard let button = control(label, in: host), button.responds(to: press) else {
                window.close()
                throw NSError(domain: "DockGrove.NativePreview", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing preview control “\(label)” in \(name)"])
            }
            _ = button.perform(press)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }
    func capture<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat, pressing labels: [String] = [], requiresCompanion: Bool = false) throws {
        let (host, window) = try prepare(view, name, width: width, height: height, pressing: labels)
        defer { window.close() }
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let companions = try captureCompanions(in: host, bitmap: bitmap)
            if requiresCompanion, companions == 0 {
                throw NSError(domain: "DockGrove.NativePreview", code: 3, userInfo: [NSLocalizedDescriptionKey: "No visible companion rendered in " + name])
            }
            if let png = bitmap.representation(using: .png, properties: [:]) { try png.write(to: output.appendingPathComponent(name + ".png")) }
        }
    }
    func captureRoom<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat, pressing labels: [String] = []) async throws {
        let (_, window) = try prepare(view, name, width: width, height: height, pressing: labels)
        defer { window.close() }
        let bitmap = try await captureOwnWindow(window)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DockGrove.NativePreview", code: 5, userInfo: [NSLocalizedDescriptionKey: "Unable to encode " + name])
        }
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }
    let firstLaunchDomain = "DockGrove.NativePreview." + UUID().uuidString
    let firstLaunchDefaults = UserDefaults(suiteName: firstLaunchDomain)!
    defer { firstLaunchDefaults.removePersistentDomain(forName: firstLaunchDomain) }
    let firstLaunchModel = DockModel(defaults: firstLaunchDefaults)
    let layoutDomain = "DockGrove.LayoutPreview." + UUID().uuidString
    let layoutDefaults = UserDefaults(suiteName: layoutDomain)!
    defer { layoutDefaults.removePersistentDomain(forName: layoutDomain) }
    let layoutModel = DockModel(defaults: layoutDefaults, purchasesEnabled: false)
    layoutModel.toolkit.profiles = [
        DockProfile(name: "Study", apps: [], widgets: ["focus"], accent: "#EC4A63", size: 48, theme: "Graphite"),
        DockProfile(name: "Study", apps: ["/Applications/Notes.app"], widgets: ["notes"], accent: "#1485B8", size: 48, theme: "Pearl")
    ]
    layoutModel.toolkit.profileName = "Study"
    let homePet = layoutModel.toolkit.pet
    homePet.animal = "Black cat"
    layoutModel.accent = "#1485B8"
    layoutModel.accent = "Blue"
    for key in ["AXEnhancedUserInterface", "AXManualAccessibility"] {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: key))
    }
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
        try capture(SettingsView(model: layoutModel, section: .layouts).environment(\.colorScheme, scheme), "saved-layouts-conflict-" + label, width: 960, height: 690, pressing: ["Save layout"])
        try capture(SettingsView(model: layoutModel, section: .appearance).environment(\.colorScheme, scheme), "custom-color-minimum-" + label, width: 960, height: 690, pressing: ["Nature"])
        try capture(SettingsView(model: model, section: .behavior).environment(\.colorScheme, scheme), "behavior-minimum-" + label, width: 960, height: 690)
        try capture(SettingsView(model: model, section: .connections).environment(\.colorScheme, scheme), "connections-minimum-" + label, width: 960, height: 690)
        try capture(AppsLauncherView(model: model, kit: model.toolkit, state: AppsChooserState(), mode: model.apps.first.map { .replace($0) } ?? .add, close: {}).environment(\.colorScheme, scheme), "app-picker-" + label, width: 760, height: 560)
        try await captureRoom(CompanionPlayroomView(pet: homePet, accent: .blue).environment(\.colorScheme, scheme), "companion-playroom-" + label, width: 980, height: 660)
        try await captureRoom(CompanionPlayroomView(pet: homePet, accent: .blue).environment(\.colorScheme, scheme), "companion-playroom-minimum-details-" + label, width: 760, height: 520, pressing: ["Details"])
        try capture(CompanionDetailsView(pet: model.toolkit.pet, accent: model.color).padding(20).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme), "companion-details-" + label, width: 280, height: 520)
    }
    // The website's desktop illustration uses an actual Dock with disposable sample content.
    firstLaunchModel.apps = ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app",
                             "/System/Applications/Messages.app", "/System/Applications/Music.app",
                             "/System/Applications/System Settings.app"].map { DockApp(url: URL(fileURLWithPath: $0)) }
    firstLaunchModel.toolkit.showRunning = false
    firstLaunchModel.showApplicationsStack = false
    firstLaunchModel.showClock = false
    firstLaunchModel.showUsageCard = true
    firstLaunchModel.toolkit.enabled = ["pet"]
    firstLaunchModel.toolkit.pet.animal = "Dragon"
    firstLaunchModel.widthFraction = 1
    firstLaunchModel.fitToolbarToContent = true
    firstLaunchModel.iconSize = 42
    firstLaunchModel.theme = "Graphite"
    try capture(DockView(model: firstLaunchModel).environment(\.colorScheme, .dark), "website-dock-dark", width: 1300, height: 130, requiresCompanion: true)
    firstLaunchModel.keyboard.begin()
    try capture(DockView(model: firstLaunchModel).environment(\.colorScheme, .dark), "keyboard-dock-dark", width: 1300, height: 130, requiresCompanion: true)
    firstLaunchModel.keyboard.end()
    print("PASS: automatic light/dark native dock, settings and searchable picker rendering")
}
