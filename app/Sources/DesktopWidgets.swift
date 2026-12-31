import AppKit
import AVKit
import ImageIO
import IOKit.ps
import SwiftUI
import UniformTypeIdentifiers

enum DesktopWidgetKind: String, Codable, CaseIterable, Identifiable {
    case calendar = "Calendar", photo = "Photo", video = "Video"
    case battery = "Battery", clock = "Clock", notes = "Notes", storage = "Storage"
    var id: Self { self }
    var isMedia: Bool { self == .photo || self == .video }
}

enum DesktopWidgetCorner: String, Codable, CaseIterable, Identifiable {
    case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right"
    var id: Self { self }

    func frame(in visible: CGRect) -> CGRect {
        let inset = visible.insetBy(dx: 22, dy: 22)
        let width = max(1, min(230, inset.width / 2 - 6))
        let height = max(1, min(184, inset.height / 2 - 6))
        let right = self == .topRight || self == .bottomRight
        let top = self == .topLeft || self == .topRight
        return CGRect(x: right ? inset.maxX - width : inset.minX, y: top ? inset.maxY - height : inset.minY, width: width, height: height)
    }
}

struct DesktopWidget: Identifiable, Codable, Equatable {
    enum Typeface: String, Codable, CaseIterable { case system = "System", rounded = "Rounded", serif = "Serif", mono = "Monospaced"
        var design: Font.Design {
            switch self {
            case .system: return .default
            case .rounded: return .rounded
            case .serif: return .serif
            case .mono: return .monospaced
            }
        }
    }
    enum Surface: String, Codable, CaseIterable { case system = "System", pearl = "Light", dark = "Dark"
        var appearance: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
    }
    var id = UUID()
    let kind: DesktopWidgetKind
    var corner: DesktopWidgetCorner
    var font: Typeface = .system
    var surface: Surface = .system
    var accent = "#3679E9"
    var mediaBookmark: Data?
    var fileName: String?
    var playsVideo = false
    // Optional fields preserve layouts saved by earlier versions.
    var position: Position?
    var size: Size?
    var title: String?
    var opacity: Double?
    var note: String?
    var clockTimeZone: String?
    var fitsMedia: Bool?

    struct Position: Codable, Equatable {
        var x: Double
        var y: Double
        var display: UInt32?
        static func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
    }

    enum Size: String, Codable, CaseIterable {
        case small = "Small", medium = "Medium", large = "Large"
        var dimensions: CGSize {
            switch self {
            case .small: return CGSize(width: 176, height: 152)
            case .medium: return CGSize(width: 230, height: 184)
            case .large: return CGSize(width: 320, height: 242)
            }
        }
    }

    private static func placementArea(_ visible: CGRect) -> CGRect {
        visible.insetBy(dx: min(22, visible.width / 8), dy: min(22, visible.height / 8))
    }

    func frame(in visible: CGRect) -> CGRect {
        guard position != nil || size != nil else { return corner.frame(in: visible) }
        let area = Self.placementArea(visible)
        let dimensions = (size ?? .medium).dimensions
        let width = min(dimensions.width, area.width)
        let height = min(dimensions.height, area.height)
        let right = corner == .topRight || corner == .bottomRight
        let top = corner == .topLeft || corner == .topRight
        let x = Position.unit(position?.x ?? (right ? 1 : 0))
        let y = Position.unit(position?.y ?? (top ? 1 : 0))
        return CGRect(x: area.minX + x * (area.width - width), y: area.minY + y * (area.height - height), width: width, height: height)
    }

    mutating func place(_ frame: CGRect, in visible: CGRect, display: UInt32?) {
        let area = Self.placementArea(visible)
        position = Position(x: Position.unit((frame.minX - area.minX) / max(1, area.width - frame.width)),
                            y: Position.unit((frame.minY - area.minY) / max(1, area.height - frame.height)), display: display)
    }

    var mediaURL: URL? {
        guard let mediaBookmark else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: mediaBookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

/// Desktop widgets belong to the Mac, independently of each Dock's layout.
@MainActor final class DesktopWidgetStore: ObservableObject {
    static let shared = DesktopWidgetStore(defaults: .standard)
    private static let key = "desktopWidgets"
    private let defaults: UserDefaults
    @Published var editing = false
    @Published var widgets: [DesktopWidget] {
        didSet {
            if let data = try? JSONEncoder().encode(widgets) { defaults.set(data, forKey: Self.key) }
        }
    }
    init(defaults: UserDefaults) {
        self.defaults = defaults
        widgets = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([DesktopWidget].self, from: $0) } ?? []
    }
    var nextCorner: DesktopWidgetCorner? { DesktopWidgetCorner.allCases.first { corner in !widgets.contains { $0.position == nil && $0.corner == corner } } }
    func add(_ kind: DesktopWidgetKind) {
        let freeCorner = nextCorner
        var widget = DesktopWidget(kind: kind, corner: freeCorner ?? .topLeft)
        if freeCorner == nil {
            let offset = Double((widgets.count - 4) % 9) * 0.065
            widget.position = .init(x: 0.20 + offset, y: 0.15 + offset, display: nil)
        }
        widgets.append(widget)
    }
}

extension NSScreen {
    var desktopWidgetDisplay: UInt32? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}

final class DesktopWidgetPanel: NSPanel {
    var positionChanged: ((CGRect, NSScreen) -> Void)?
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown, let positionChanged else { super.sendEvent(event); return }
        performDrag(with: event)
        if let screen { positionChanged(frame, screen) }
    }
}

@MainActor final class DesktopWidgetWindows {
    var moveWidget: ((UUID, CGRect, NSScreen) -> Void)?
    private struct Entry {
        let panel: DesktopWidgetPanel
        var widget: DesktopWidget
    }
    private var entries: [UUID: Entry] = [:]

    func update(_ widgets: [DesktopWidget], on screen: NSScreen?, editing: Bool = false) {
        let requested = Set(widgets.map(\.id))
        for id in entries.keys.filter({ screen == nil || !requested.contains($0) }) {
            entries.removeValue(forKey: id)?.panel.close()
        }
        guard let screen else { return }
        for widget in widgets {
            let display = widget.position?.display.flatMap { id in NSScreen.screens.first { $0.desktopWidgetDisplay == id } } ?? screen
            let frame = widget.frame(in: display.visibleFrame)
            if var entry = entries[widget.id] {
                if entry.widget != widget {
                    entry.panel.contentView = hosting(widget)
                    entry.widget = widget
                    entries[widget.id] = entry
                }
                configure(entry.panel, id: widget.id, editing: editing)
                entry.panel.setFrame(frame, display: true)
            } else {
                let panel = DesktopWidgetPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
                panel.isReleasedWhenClosed = false
                panel.identifier = NSUserInterfaceItemIdentifier("DockGrove.desktop.\(widget.id)")
                configure(panel, id: widget.id, editing: editing)
                panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
                panel.hidesOnDeactivate = false
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.contentView = hosting(widget)
                entries[widget.id] = Entry(panel: panel, widget: widget)
                panel.orderFrontRegardless()
            }
        }
    }

    private func configure(_ panel: DesktopWidgetPanel, id: UUID, editing: Bool) {
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + (editing ? 1 : -1))
        panel.ignoresMouseEvents = !editing
        panel.positionChanged = editing ? { [weak self] frame, screen in self?.moveWidget?(id, frame, screen) } : nil
    }

    private func hosting(_ widget: DesktopWidget) -> NSView {
        let view = NSHostingView(rootView: DesktopWidgetCard(widget: widget, desktop: true))
        view.sizingOptions = []
        return view
    }
}

struct DesktopWidgetSettings: View {
    @ObservedObject var store: DesktopWidgetStore
    let openDockWidgets: () -> Void
    @State private var failure: String?
    var selectFile: (String, [UTType]) -> URL? = SystemPicker.chooseFile(message:allowedContentTypes:)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Menu("Add desktop widget") {
                    ForEach(DesktopWidgetKind.allCases) { kind in
                        Button(kind.rawValue) { store.add(kind) }
                    }
                }
                .accessibilityLabel("Add desktop widget")
                Button(store.editing ? "Done arranging" : "Arrange on desktop") { store.editing.toggle() }
                    .disabled(store.widgets.isEmpty)
                Button("Browse Dock widgets", action: openDockWidgets)
            }
            Text(store.editing ? "Reveal the desktop and drag widgets where you want them. Click Done arranging to lock them." :
                "Use Arrange on desktop to move widgets. Drag them between connected displays.")
                .foregroundStyle(.secondary)
            ForEach($store.widgets) { $widget in
                GroupBox(widget.kind.rawValue) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            DesktopWidgetCard(widget: widget).frame(width: 230, height: 184)
                            controls($widget).frame(minWidth: 190, alignment: .leading)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            DesktopWidgetCard(widget: widget).frame(width: 230, height: 184)
                            controls($widget)
                        }
                    }.padding(6)
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { store.editing = false }
    }

    private func controls(_ widget: Binding<DesktopWidget>) -> some View {
        let item = widget.wrappedValue
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Custom title", text: preference(widget.title, default: ""))
            Picker("Size", selection: preference(widget.size, default: .medium)) {
                ForEach(DesktopWidget.Size.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityLabel("Size")
            Picker("Position", selection: Binding(get: { item.corner }, set: {
                widget.wrappedValue.corner = $0
                widget.wrappedValue.position = nil
            })) {
                ForEach(DesktopWidgetCorner.allCases) { corner in Text(corner.rawValue).tag(corner) }
            }
            .accessibilityLabel("Position")
            if item.position != nil {
                Button("Return to selected corner") { widget.wrappedValue.position = nil }
            }
            Picker("Font", selection: widget.font) {
                ForEach(DesktopWidget.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Background", selection: widget.surface) {
                ForEach(DesktopWidget.Surface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            ColorPicker("Highlight color", selection: Binding(get: { AccentPalette.color(item.accent) },
                set: { widget.wrappedValue.accent = AccentPalette.hex($0) }), supportsOpacity: false)
            Slider(value: preference(widget.opacity, default: 1), in: 0.4...1) {
                Text("Background opacity")
            }
            .accessibilityLabel("Background opacity")
            if item.kind.isMedia {
                Button(item.kind == .photo ? "Choose photo…" : "Choose video…") { chooseMedia(widget) }
                if let name = item.fileName { Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                Toggle(item.kind == .video ? "Fit entire video" : "Fit entire image",
                       isOn: preference(widget.fitsMedia, default: false))
                if item.kind == .video { Toggle("Loop silently on desktop", isOn: widget.playsVideo).disabled(item.mediaBookmark == nil) }
            }
            if item.kind == .notes {
                TextField("Note", text: preference(widget.note, default: ""), axis: .vertical)
                    .lineLimit(2...5)
            }
            if item.kind == .clock {
                Picker("Time zone", selection: preference(widget.clockTimeZone, default: "")) {
                    Text("Local time").tag("")
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
                }
                .accessibilityLabel("Time zone")
            }
            Button("Remove \(item.kind.rawValue)", role: .destructive) { store.widgets.removeAll { $0.id == item.id } }
        }
    }

    private func preference<Value>(_ field: Binding<Value?>, default value: Value) -> Binding<Value> {
        Binding(get: { field.wrappedValue ?? value }, set: { field.wrappedValue = $0 })
    }

    private func chooseMedia(_ widget: Binding<DesktopWidget>) {
        let isPhoto = widget.wrappedValue.kind == .photo
        guard let url = selectFile(isPhoto ? "Choose a photo for your desktop" : "Choose a video for your desktop",
                                   isPhoto ? [.image] : [.movie, .video]) else { return }
        do {
            guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            _ = try url.checkResourceIsReachable()
            let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            widget.wrappedValue.mediaBookmark = bookmark
            widget.wrappedValue.fileName = url.lastPathComponent
            failure = nil
        } catch {
            failure = "Couldn’t add this file. Choose an available local photo or video."
        }
    }
}

struct DesktopWidgetCard: View {
    struct BatteryReading {
        let percent: Int
        let charging: Bool
        let onAC: Bool
    }
    let widget: DesktopWidget
    var desktop = false
    var readBattery: () -> BatteryReading? = Self.batteryReading
    var readAvailableStorage: () -> Int? = Self.availableStorage
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorScheme) private var systemScheme
    @State private var artwork: NSImage?
    @State private var loading = false

    var body: some View {
        Group {
            if widget.kind == .calendar {
                TimelineView(.everyMinute) { context in calendar(for: context.date) }
            } else if widget.kind.isMedia {
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    if let artwork {
                        GeometryReader { proxy in
                            Image(nsImage: artwork).resizable().aspectRatio(contentMode: widget.fitsMedia == true ? .fit : .fill)
                                .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                                .accessibilityLabel(widget.fileName ?? widget.kind.rawValue)
                        }
                    } else if loading {
                        ProgressView().accessibilityLabel("Loading preview")
                    } else {
                        Label(widget.mediaBookmark == nil ? "Choose a \(widget.kind.rawValue.lowercased())" : "Media unavailable",
                              systemImage: widget.kind == .photo ? "photo" : "film").font(.callout).foregroundStyle(.secondary)
                    }
                    if desktop && widget.kind == .video && widget.playsVideo && !reducedMotion, let url = widget.mediaURL {
                        DesktopVideo(url: url, fitsMedia: widget.fitsMedia == true).id(url)
                    }
                }
            } else {
                TimelineView(.everyMinute) { context in information(for: context.date) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(((widget.surface.appearance ?? systemScheme) == .dark ? Color(white: 0.13) : Color(white: 0.97))
            .opacity(max(0.4, DesktopWidget.Position.unit(widget.opacity ?? 1))))
        .overlay(alignment: .topLeading) {
            if widget.kind.isMedia, let title = widget.title, !title.isEmpty {
                Text(title).font(.system(.caption, design: widget.font.design)).foregroundStyle(AccentPalette.color(widget.accent))
                    .lineLimit(1).padding(7).background(.regularMaterial, in: Capsule()).padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.14), lineWidth: 1) }
        .environment(\.colorScheme, widget.surface.appearance ?? systemScheme)
        .task(id: widget.mediaBookmark) {
            artwork = nil
            loading = false
            guard let url = widget.mediaURL else { return }
            loading = true
            let kind = widget.kind
            let loaded: CGImage? = await Task.detached(priority: .utility) {
                if kind == .video {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.maximumSize = CGSize(width: 600, height: 600)
                    generator.appliesPreferredTrackTransform = true
                    return try? await generator.image(at: .zero).image
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 600
                ] as CFDictionary)
            }.value
            guard !Task.isCancelled else { return }
            if let loaded { artwork = NSImage(cgImage: loaded, size: .zero) }
            loading = false
        }
    }

    @ViewBuilder private func information(for date: Date) -> some View {
        let accent = AccentPalette.color(widget.accent)
        VStack(alignment: .leading, spacing: 9) {
            Text(widget.title.flatMap { $0.isEmpty ? nil : $0 } ?? widget.kind.rawValue)
                .font(.system(.headline, design: widget.font.design)).foregroundStyle(accent).lineLimit(1)
            switch widget.kind {
            case .battery:
                if let battery = readBattery() {
                    Label(battery.charging ? "Charging" : battery.onAC ? "Power adapter" : "Battery power",
                          systemImage: battery.charging || battery.onAC ? "bolt.fill" : "battery.75percent")
                        .font(.caption)
                    Text("\(battery.percent)%").font(.system(.largeTitle, design: widget.font.design)).monospacedDigit()
                    ProgressView(value: Double(battery.percent), total: 100).tint(accent)
                        .accessibilityLabel("Battery charge")
                } else {
                    Label("No internal battery", systemImage: "powerplug").font(.callout)
                }
            case .clock:
                let zone = TimeZone(identifier: widget.clockTimeZone ?? "") ?? .autoupdatingCurrent
                Text(date, format: Date.FormatStyle(timeZone: zone).hour().minute())
                    .font(.system(.largeTitle, design: widget.font.design)).monospacedDigit().minimumScaleFactor(0.5)
                Text(date, format: Date.FormatStyle(timeZone: zone).weekday().month().day()).font(.caption)
            case .notes:
                Text(widget.note.flatMap { $0.isEmpty ? nil : $0 } ?? "Add a note in Widget Settings")
                    .font(.system(.callout, design: widget.font.design)).lineLimit(6)
            case .storage:
                if let free = readAvailableStorage() {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))
                        .font(.system(.title, design: widget.font.design)).minimumScaleFactor(0.5)
                    Text("Available on this disk").font(.caption)
                } else {
                    Text("Storage unavailable").font(.caption)
                }
            default: EmptyView()
            }
        }.foregroundStyle(.primary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(14)
    }

    private static func availableStorage() -> Int? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
    }

    private static func batteryReading() -> BatteryReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = values[kIOPSCurrentCapacityKey] as? Int, let maximum = values[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0 else { continue }
            let percent = Int((DesktopWidget.Position.unit(Double(current) / Double(maximum)) * 100).rounded())
            return BatteryReading(percent: percent, charging: values[kIOPSIsChargingKey] as? Bool == true,
                                  onAC: values[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    private func calendar(for date: Date) -> some View {
        let calendar = Calendar.autoupdatingCurrent
        let month = calendar.dateInterval(of: .month, for: date)?.start ?? date
        let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let days = calendar.range(of: .day, in: .month, for: date)?.count ?? 0
        let today = calendar.component(.day, from: date)
        return VStack(alignment: .leading, spacing: 6) {
            Text(widget.title.flatMap { $0.isEmpty ? nil : $0 } ?? date.formatted(.dateTime.month(.wide).year())).font(.system(size: 17, weight: .semibold, design: widget.font.design))
                .lineLimit(1).minimumScaleFactor(0.7)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 2) {
                ForEach(0..<7) { column in
                    Text(symbols[(calendar.firstWeekday - 1 + column) % 7]).foregroundStyle(.secondary)
                }
                ForEach(0..<42) { cell in
                    let day = cell - offset + 1
                    let inMonth = day >= 1 && day <= days
                    Text(inMonth ? "\(day)" : " ")
                        .frame(maxWidth: .infinity, minHeight: 16)
                        .background(day == today ? AccentPalette.color(widget.accent).opacity(0.42) : .clear, in: Capsule())
                        .fontWeight(day == today ? .bold : .regular)
                        .accessibilityHidden(!inMonth)
                }
            }.font(.system(size: 11, design: widget.font.design))
        }.padding(13)
    }
}

private struct DesktopVideo: NSViewRepresentable {
    let url: URL
    let fitsMedia: Bool
    func makeNSView(context: Context) -> Playback { Playback(url: url) }
    func updateNSView(_ nsView: Playback, context: Context) {
        (nsView.layer as? AVPlayerLayer)?.videoGravity = fitsMedia ? .resizeAspect : .resizeAspectFill
    }

    final class Playback: NSView {
        private let player = AVQueuePlayer()
        private var loop: AVPlayerLooper?
        private var observers: [NSObjectProtocol] = []
        init(url: URL) {
            super.init(frame: .zero)
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            self.layer = layer
            wantsLayer = true
            player.isMuted = true
            loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            if let window {
                let observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updatePlayback() }
                }
                observers.append(observer)
            }
            updatePlayback()
        }
        private func updatePlayback() {
            if window?.occlusionState.contains(.visible) == true { player.play() } else { player.pause() }
        }
        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
