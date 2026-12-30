import AppKit
import AVKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum DesktopWidgetKind: String, Codable, CaseIterable, Identifiable {
    case calendar = "Calendar", photo = "Photo", video = "Video"
    var id: Self { self }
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
    @Published var widgets: [DesktopWidget] {
        didSet {
            if let data = try? JSONEncoder().encode(widgets) { defaults.set(data, forKey: Self.key) }
        }
    }
    init(defaults: UserDefaults) {
        self.defaults = defaults
        widgets = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([DesktopWidget].self, from: $0) } ?? []
    }
    var nextCorner: DesktopWidgetCorner? { DesktopWidgetCorner.allCases.first { corner in !widgets.contains { $0.corner == corner } } }
    func add(_ kind: DesktopWidgetKind) {
        guard let corner = nextCorner else { return }
        widgets.append(DesktopWidget(kind: kind, corner: corner))
    }
}

@MainActor final class DesktopWidgetWindows {
    private struct Entry {
        let panel: NSPanel
        var widget: DesktopWidget
    }
    private var entries: [UUID: Entry] = [:]

    func update(_ widgets: [DesktopWidget], on screen: NSScreen?) {
        let requested = Set(widgets.map(\.id))
        for id in entries.keys.filter({ screen == nil || !requested.contains($0) }) {
            entries.removeValue(forKey: id)?.panel.close()
        }
        guard let screen else { return }
        for widget in widgets {
            let frame = widget.corner.frame(in: screen.visibleFrame)
            if var entry = entries[widget.id] {
                if entry.widget != widget {
                    entry.panel.contentView = hosting(widget)
                    entry.widget = widget
                    entries[widget.id] = entry
                }
                entry.panel.setFrame(frame, display: true)
            } else {
                let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
                panel.isReleasedWhenClosed = false
                panel.identifier = NSUserInterfaceItemIdentifier("DockGrove.desktop.\(widget.id)")
                panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
                panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
                panel.hidesOnDeactivate = false
                panel.ignoresMouseEvents = true
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.contentView = hosting(widget)
                entries[widget.id] = Entry(panel: panel, widget: widget)
                panel.orderFrontRegardless()
            }
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Menu("Add desktop widget") {
                    ForEach(DesktopWidgetKind.allCases) { kind in
                        Button(kind.rawValue) { store.add(kind) }
                    }
                }
                .disabled(store.nextCorner == nil)
                Button("Browse Dock widgets", action: openDockWidgets)
            }
            Text(store.nextCorner == nil ? "All four corners are in use. Remove a widget to make room." :
                "Desktop widgets sit behind your apps on your main display. Use Show Desktop to see them.")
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
    }

    private func controls(_ widget: Binding<DesktopWidget>) -> some View {
        let item = widget.wrappedValue
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Position", selection: widget.corner) {
                ForEach(DesktopWidgetCorner.allCases) { corner in
                    Text(corner.rawValue).tag(corner)
                        .disabled(store.widgets.contains { $0.id != item.id && $0.corner == corner })
                }
            }
            if item.kind == .calendar {
                Picker("Font", selection: widget.font) {
                    ForEach(DesktopWidget.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Background", selection: widget.surface) {
                    ForEach(DesktopWidget.Surface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                ColorPicker("Highlight color", selection: Binding(get: { desktopAccent(item.accent) },
                    set: { if let color = NSColor($0).usingColorSpace(.sRGB) {
                        widget.wrappedValue.accent = String(format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
                    } }), supportsOpacity: false)
            } else {
                Button(item.kind == .photo ? "Choose photo…" : "Choose video…") { chooseMedia(widget) }
                if let name = item.fileName { Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                if item.kind == .video { Toggle("Loop silently on desktop", isOn: widget.playsVideo).disabled(item.mediaBookmark == nil) }
            }
            Button("Remove \(item.kind.rawValue)", role: .destructive) { store.widgets.removeAll { $0.id == item.id } }
        }
    }

    private func chooseMedia(_ widget: Binding<DesktopWidget>) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = widget.wrappedValue.kind == .photo ? [.image] : [.movie, .video]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            widget.wrappedValue.mediaBookmark = bookmark
            widget.wrappedValue.fileName = url.lastPathComponent
            failure = nil
        } catch {
            failure = "Couldn’t add this file. Choose an available local photo or video."
        }
    }
}

private func desktopAccent(_ hex: String) -> Color {
    guard let number = UInt32(hex.dropFirst(), radix: 16) else { return .blue }
    return Color(red: Double(number >> 16 & 255) / 255, green: Double(number >> 8 & 255) / 255, blue: Double(number & 255) / 255)
}

struct DesktopWidgetCard: View {
    let widget: DesktopWidget
    var desktop = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorScheme) private var systemScheme
    @State private var artwork: NSImage?
    @State private var loading = false

    var body: some View {
        Group {
            if widget.kind == .calendar {
                TimelineView(.everyMinute) { context in calendar(for: context.date) }
            } else {
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    if let artwork {
                        GeometryReader { proxy in
                            Image(nsImage: artwork).resizable().scaledToFill()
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
                        DesktopVideo(url: url).id(url)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((widget.surface.appearance ?? systemScheme) == .dark ? Color(white: 0.13) : Color(white: 0.97))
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

    private func calendar(for date: Date) -> some View {
        let calendar = Calendar.autoupdatingCurrent
        let month = calendar.dateInterval(of: .month, for: date)?.start ?? date
        let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let days = calendar.range(of: .day, in: .month, for: date)?.count ?? 0
        let today = calendar.component(.day, from: date)
        return VStack(alignment: .leading, spacing: 6) {
            Text(date, format: .dateTime.month(.wide).year()).font(.system(size: 17, weight: .semibold, design: widget.font.design))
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
                        .background(day == today ? desktopAccent(widget.accent).opacity(0.42) : .clear, in: Capsule())
                        .fontWeight(day == today ? .bold : .regular)
                        .accessibilityHidden(!inMonth)
                }
            }.font(.system(size: 11, design: widget.font.design))
        }.padding(13)
    }
}

private struct DesktopVideo: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> Playback { Playback(url: url) }
    func updateNSView(_ nsView: Playback, context: Context) {}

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
