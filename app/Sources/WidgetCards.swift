import SwiftUI
import AppKit
import EventKit

struct CalendarDockFace: View {
    @ObservedObject var calendar: CalendarWidget
    let title: String
    let color: Color

    var body: some View {
        let event = calendar.events.first
        let now = Date()
        let inProgress = event.map { $0.startDate <= now && now < $0.endDate } ?? false
        let date = inProgress ? now : (event?.startDate ?? now)
        HStack(spacing: 10) {
            VStack(spacing: 0) {
                Text(date, format: .dateTime.day()).font(.system(size: 24, weight: .semibold))
                Text(date, format: .dateTime.month(.abbreviated)).font(.system(size: 9, weight: .medium)).foregroundStyle(color)
            }
            .frame(width: 34)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).month(.wide).day()))
            VStack(alignment: .leading, spacing: 4) {
                if let event {
                    let name = event.title ?? ""
                    Text(name.isEmpty ? "Untitled event" : name)
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(event.isAllDay ? "All day" : inProgress ? "In progress" : event.startDate.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(calendar.agendaStatus == .emptyWeek ? "Nothing upcoming" : title)
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(calendar.loading ? "Checking calendars…" : calendar.agendaStatus.copy.card)
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

private struct SystemUsageCard: View {
    @ObservedObject var monitor: SystemMonitor
    let kit: Toolkit
    let color: Color
    @State private var readerID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("CPU", systemImage: "cpu").font(.system(size: 9, weight: .semibold))
                    .tracking(0.5).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(monitor.available ? "\(Int(monitor.cpu))%" : "—")
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            Sparkline(values: monitor.history, color: color).frame(height: 26)
        }.onAppear {
            kit.beginSystemReading(readerID, showing: .chart)
        }.onDisappear {
            kit.endSystemReading(readerID)
        }
    }
}

struct RichWidgetCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetEffects) private var effects
    let kind: ToolKind
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    let open: () -> Void
    let showDetails: () -> Void

    init(kind: ToolKind, model: DockModel, kit: Toolkit, open: @escaping () -> Void, showDetails: (() -> Void)? = nil) {
        self.kind = kind
        self.model = model
        self.kit = kit
        self.open = open
        self.showDetails = showDetails ?? open
    }

    var body: some View {
        Group {
            if kind == .pet {
                // Keep the live SpriteKit view outside Button's cached label rendering.
                summary.accessibilityHidden(true).overlay {
                    CompanionCareButton(pet: kit.pet, model: model, open: open, showDetails: showDetails)
                }
            } else {
                HStack(spacing: 8) {
                    Button(action: open) { summary.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
                        .contextMenu { DockWidgetMenu(kind: kind, model: model, showDetails: showDetails) }
                    controls
                }
            }
        }.padding(.horizontal, kind == .pet ? 4 : 12).padding(.vertical, kind == .pet ? 2 : 9).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if model.albumColors && [.spotify,.appleMusic,.music].contains(kind), let player=musicPlayer, player.artwork != nil { RoundedRectangle(cornerRadius:18).fill(LinearGradient(colors:[player.artworkTint,Color(white:0.07)],startPoint:.topLeading,endPoint:.bottomTrailing)) } }
            .foregroundStyle(model.albumColors && musicPlayer?.artwork != nil ? Color.white : Color.primary)
            .environment(\.colorScheme, model.albumColors && musicPlayer?.artwork != nil ? .dark : scheme)
            .modifier(WidgetSurface()).help(kind.title).accessibilityElement(children: .contain)
    }
    var musicPlayer: MusicPlayer? { [.spotify,.music].contains(kind) ? kit.spotify : kind == .appleMusic ? kit.appleMusic : nil }
    @ViewBuilder var summary: some View {
        switch kind {
        case .pet:
            LiveCompanionPortrait(pet: kit.pet, accent: model.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("\(kit.pet.displayName), \(kit.pet.state.mood). Open companion care.")

        case .focus:
            VStack(alignment: .leading, spacing: 3) {
                eyebrow(kit.focusFinished ? "SESSION COMPLETE" : "FOCUS", icon: "timer")
                Text(kit.timerText).font(.system(size: 27, weight: .medium)).monospacedDigit()
            }
        case .stopwatch:
            TimelineView(.animation(minimumInterval: 0.1, paused: kit.utilities.stopwatchStart == nil)) { context in
                VStack(alignment: .leading, spacing: 3) {
                    eyebrow("STOPWATCH", icon: "stopwatch")
                    Text(Utilities.stopwatchText(kit.utilities.elapsed(at: context.date)))
                        .font(.system(size: 23, weight: .medium)).monospacedDigit()
                }
            }
        case .system:
            SystemUsageCard(monitor: kit.monitor, kit: kit, color: model.color)
        case .water:
            HStack(spacing: 10) { RingMetric(value: Double(kit.utilities.water) / Double(kit.utilities.waterGoal), label: "\(kit.utilities.water)", color: model.color).frame(width: 47, height: 47)
                VStack(alignment: .leading, spacing: 4) { Text("Stay hydrated").font(.system(size: 12, weight: .semibold)); Text(kit.utilities.waterDue ? "Time for a glass" : "\(kit.utilities.waterGoal) glasses today").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
        case .tasks:
            VStack(alignment: .leading, spacing: 4) {
                let tasks = Array(kit.tasks.filter { !$0.done }.prefix(3))
                if tasks.isEmpty { eyebrow("TASKS", icon: "checklist"); Text("A clear day ahead").font(.system(size: 12, weight: .medium)) }
                else { ForEach(tasks) { task in HStack(spacing: 6) { Circle().stroke(model.color, lineWidth: 1.2).frame(width: 7, height: 7); Text(task.title).font(.system(size: 11, weight: .medium)).lineLimit(1) } } }
            }
        case .notes:
            HStack(spacing: 9) { glyph("note.text"); VStack(alignment: .leading, spacing: 4) { Text("Quick note").font(.system(size: 12, weight: .semibold)); Text(kit.note.isEmpty ? "A thought worth keeping" : kit.note).font(.system(size: 10)).lineLimit(2).foregroundStyle(.secondary) } }
        case .spotify, .appleMusic, .music:
            let player = kind == .appleMusic ? kit.appleMusic : kit.spotify
            HStack(spacing: 9) { MusicArtworkView(player:player); VStack(alignment: .leading, spacing: 4) {
                Text(player.track?.title ?? player.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(player.track.map { $0.artist.isEmpty ? ($0.playing ? "Playing" : "Paused") : $0.artist } ?? "Connect your music").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            } }
        case .calendar, .googleCalendar:
            CalendarDockFace(calendar: kind == .googleCalendar ? kit.googleCalendar : kit.calendar,
                             title: kind.title, color: model.color)
        case .weather:
            if kit.canRefreshWeather || kit.weatherSnapshot != nil {
                HStack { VStack(alignment: .leading, spacing: 2) { Text(kit.weatherText == "Choose a city" ? "—°" : kit.weatherText).font(.system(size: 28, weight: .medium)); Text(kit.weatherSnapshot?.city ?? (kit.weatherCity.isEmpty ? "Choose a city" : kit.weatherCity)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1); if kit.weatherSnapshot != nil { Label("Weather", systemImage: "apple.logo").font(.system(size: 8)).foregroundStyle(.secondary) } }; Spacer(); Image(systemName: kit.weatherSnapshot?.symbolName ?? "cloud.sun.fill").symbolRenderingMode(.hierarchical).foregroundStyle(model.color).font(.system(size: 27)) }
            } else {
                Label("Unavailable", systemImage: "cloud").font(.caption).accessibilityLabel(AppleWeatherClient.unavailableMessage)
            }
        case .progress:
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let interval = Calendar.current.dateInterval(of: .month, for: context.date)!
                let fraction = context.date.timeIntervalSince(interval.start) / interval.duration
                VStack(alignment: .leading, spacing: 7) { HStack { Text(context.date, format: .dateTime.month(.wide)).font(.system(size: 11, weight: .medium)); Spacer(); Text("\(Int(fraction * 100))%").font(.system(size: 10)).foregroundStyle(.secondary) }; HStack(spacing: 3) { ForEach(0..<20) { i in Capsule().fill(Double(i) / 20 < fraction ? model.color : .white.opacity(0.1)) } }.frame(height: 17) }
            }
        case .appGroups:
            let paths = Array((kit.groups.groups.first?.paths ?? model.apps.map(\.id)).prefix(4))
            HStack(spacing: 8) {
                LazyVGrid(columns: [GridItem(.fixed(23)), GridItem(.fixed(23))], spacing: 3) { ForEach(paths, id: \.self) { path in Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 23, height: 23) } }
                VStack(alignment: .leading, spacing: 3) { Text(kit.groups.groups.first?.name ?? "App groups").font(.system(size: 12, weight: .semibold)).lineLimit(1); Text("Your apps, together").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
            }
        case .github:
            VStack(alignment: .leading, spacing: 4) { eyebrow("GITHUB", icon: kind.icon); Text(kit.github.snapshot?.run?.displayStatus ?? "Repository activity").font(.system(size: 12, weight: .medium)).lineLimit(1) }
        case .claudeCodeUsage, .geminiUsage:
            let widget = kind == .claudeCodeUsage ? kit.claudeCodeUsage : kit.geminiUsage
            VStack(alignment: .leading, spacing: 3) {
                eyebrow(widget.provider.title.uppercased(), icon: kind.icon)
                if let report = widget.report {
                    if widget.provider == .claude { claudeLimits(report) } else {
                        Text(report.totalTokens.formatted() + " tokens").font(.system(size: 17, weight: .medium)).lineLimit(1)
                        Text(report.stale(at: Date()) ? "Older report" : "Latest imported session").font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else { Text("Connect local usage").font(.system(size: 12, weight: .medium)).lineLimit(1) }
            }.onAppear { widget.start() }
        case .anthropicUsage where kit.anthropicUsage.snapshot == nil && kit.claudeCodeUsage.report != nil:
            // Without an Admin API key, the Claude card shows the plan's live limits instead of a setup prompt.
            VStack(alignment: .leading, spacing: 3) {
                eyebrow("CLAUDE", icon: kind.icon)
                if let report = kit.claudeCodeUsage.report { claudeLimits(report) }
            }.onAppear { kit.claudeCodeUsage.start(); kit.anthropicUsage.start() }
        case .openaiUsage, .anthropicUsage, .cursorUsage:
            let widget = kind == .openaiUsage ? kit.openaiUsage : kind == .anthropicUsage ? kit.anthropicUsage : kit.cursorUsage
            VStack(alignment: .leading, spacing: 4) { eyebrow(kind == .openaiUsage ? "OPENAI API" : kind == .anthropicUsage ? "CLAUDE API" : "CURSOR TEAM", icon: "chart.bar.xaxis")
                Text(widget.snapshot?.totals.first.map { $0.formatted() } ?? "Connect usage").font(.system(size: widget.snapshot == nil ? 12 : 22, weight: .medium)).lineLimit(1)
            }.onAppear { widget.start() }
        case .currency:
            VStack(alignment: .leading, spacing: 4) { eyebrow(kit.currency.base + " → " + kit.currency.quote, icon: "arrow.left.arrow.right"); Text(kit.currency.converted.map { $0.formatted(.number.precision(.fractionLength(2))) } ?? "Daily exchange rates").font(.system(size: kit.currency.report == nil ? 12 : 23, weight: .medium)).lineLimit(1) }
        case .voiceMemo:
            HStack { glyph(kit.voiceMemo.recording ? "waveform" : "mic"); VStack(alignment: .leading, spacing: 4) { Text(kit.voiceMemo.recording ? "Recording" : "Voice memo").font(.system(size: 12, weight: .semibold)); Text(kit.voiceMemo.recording ? String(format: "%02d:%02d", Int(kit.voiceMemo.elapsed) / 60, Int(kit.voiceMemo.elapsed) % 60) : "Keep a thought").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) } }
        default:
            HStack(spacing: 10) { glyph(kind.icon); VStack(alignment: .leading, spacing: 4) { Text(kind.title).font(.system(size: 12, weight: .semibold)).lineLimit(1); Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) } }
        }
    }
    @ViewBuilder private var controls: some View {
        switch kind {
        case .focus: transport(kit.focusEnd == nil ? "play.fill" : "pause.fill", label: kit.focusActionTitle + " focus", action: kit.toggleTimer)
        case .stopwatch: transport(kit.utilities.stopwatchStart == nil ? "play.fill" : "pause.fill", label: "Start or pause stopwatch") { kit.utilities.toggleStopwatch() }
        case .water: transport("plus", label: "Log a glass of water") { kit.utilities.drink(1) }
        case .spotify, .appleMusic, .music:
            let player = kind == .appleMusic ? kit.appleMusic : kit.spotify
            if player.connected {
                let playback = player.playbackCommand
                transport(playback == .pause ? "pause.fill" : "play.fill", label: playback == .pause ? "Pause music" : "Play music") {
                    effects(.music(player, playback))
                }.disabled(player.requestedCommand != nil)
            }
        default: EmptyView()
        }
    }
    private var subtitle: String {
        switch kind { case .files: return "\(kit.files.count) saved shortcuts"; case .folders: return "Files at your fingertips"; case .search: return "Find an application"; case .webSearch: return "Find something new"; case .windows: return "Window layouts"; case .converter: return "Length, weight & more"; case .calculator: return "Everyday arithmetic"; case .audio: return "Volume & output"; case .bookmarks: return "\(kit.utilities.bookmarks.count) saved links"; case .clipboard: return kit.clipboardEnabled ? "\(kit.clipboard.count) recent copies" : "Private, until enabled"; case .clocks: return "Across time zones"; default: return "Open " + kind.title.lowercased() }
    }
    /// One row per limit window — 5-hour, weekly and each model — each with its own bar.
    /// The 5-hour row stays as "—" while Claude Code reports no session window, so the layout is stable.
    @ViewBuilder private func claudeLimits(_ report: LocalAIReport) -> some View {
        let windows = report.activeWindows(at: Date())
        let session = windows.first { $0.shortName == "5h" }, rest = windows.filter { $0.shortName != "5h" }
        VStack(alignment: .leading, spacing: 2) {
            limitRow("5h", session?.used)
            ForEach(Array(rest.prefix(2).enumerated()), id: \.offset) { _, window in limitRow(window.shortName, window.used) }
            if report.stale(at: Date()) { Text("Older report").font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
    private func limitRow(_ name: String, _ used: Double?) -> some View {
        HStack(spacing: 5) {
            Text(name).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).frame(width: 34, alignment: .leading)
            ProgressView(value: used ?? 0, total: 100).tint((used ?? 0) >= 80 ? .orange : model.color).controlSize(.mini).opacity(used == nil ? 0.35 : 1)
            Text(used.map { "\(Int($0.rounded()))%" } ?? "—").font(.system(size: 9, weight: .semibold)).monospacedDigit().lineLimit(1).frame(width: 28, alignment: .trailing)
        }
    }
    private func eyebrow(_ title: String, icon: String) -> some View { Label(title, systemImage: icon).font(.system(size: 9, weight: .semibold)).tracking(0.5).foregroundStyle(.secondary).lineLimit(1) }
    private func glyph(_ name: String) -> some View { Image(systemName: name).font(.system(size: 22, weight: .regular)).foregroundStyle(model.color).frame(width: 28) }
    private func transport(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).frame(width: 30, height: 30).background(.white.opacity(0.1), in: Circle()) }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
