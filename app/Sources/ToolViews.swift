import SwiftUI
import AppKit
import QuickLook
import UniformTypeIdentifiers
import EventKit

extension ToolKind {
    /// Widgets whose settings live on the Connections page rather than the general Settings window.
    var hasConnectionSettings: Bool { [.appleMusic, .spotify, .calendar, .googleCalendar, .reminders].contains(self) || StudioAIProvider(kind: self) != nil }
}

/// Work a widget view hands to the system or to a model's system-facing method: Finder, browser,
/// pasteboard, open and save panels, login items, app launches, and network or automation refreshes.
/// Views send these through `\.widgetEffects` so tests can observe them without touching the Mac.
enum WidgetEffect {
    case open(URL), reveal([URL]), copy(String), characterPalette
    case launch(DockModel, DockApp), searchApps(DockModel, String), exportProfiles(DockModel, matching: String? = nil), importProfiles(DockModel)
    case setLogin(Utilities, Bool), browse(Utilities, URL), chooseFolder(Utilities), screenshot(Utilities), pickColor(Utilities), loadReminders(Utilities), completeReminder(Utilities, EKReminder)
    case addFiles(Toolkit), fetchWeather(Toolkit), refreshGitHub(GitHubWidget), music(MusicPlayer, MusicCommand)
    @MainActor static func perform(_ effect: WidgetEffect) -> Bool {
        switch effect {
        case .open(let url): return NSWorkspace.shared.open(url)
        case .reveal(let urls): NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .copy(let text): NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        case .characterPalette: NSApp.orderFrontCharacterPalette(nil)
        case .launch(let model, let app): model.open(app)
        case .searchApps(let model, let query): model.showAppLauncher(query: query)
        case .exportProfiles(let model, let query): model.exportProfiles(matching: query)
        case .importProfiles(let model): model.importProfiles()
        case .setLogin(let utility, let enabled): utility.setLogin(enabled)
        case .browse(let utility, let folder): utility.loadFolder(folder)
        case .chooseFolder(let utility): utility.chooseFolder()
        case .screenshot(let utility): utility.screenshot()
        case .pickColor(let utility): utility.pickColor()
        case .loadReminders(let utility): utility.loadReminders()
        case .completeReminder(let utility, let reminder): utility.completeReminder(reminder)
        case .addFiles(let kit): kit.addFiles()
        case .fetchWeather(let kit): kit.fetchWeather()
        case .refreshGitHub(let github): github.refresh()
        case .music(let player, let command): player.refresh(command: command)
        }
        return true
    }
}
struct WidgetEffects {
    var handler: @MainActor (WidgetEffect) -> Bool
    @MainActor @discardableResult func callAsFunction(_ effect: WidgetEffect) -> Bool { handler(effect) }
}
private struct WidgetEffectsKey: EnvironmentKey { static let defaultValue = WidgetEffects(handler: WidgetEffect.perform) }
extension EnvironmentValues {
    var widgetEffects: WidgetEffects { get { self[WidgetEffectsKey.self] } set { self[WidgetEffectsKey.self] = newValue } }
}

struct ShelfShortcutRow: View {
    @ObservedObject var kit: Toolkit
    @Environment(\.widgetEffects) private var effects
    let key: String
    @Binding var previewURL: URL?
    var inNotch = false
    var removed: () -> Void = {}
    @State private var file: URL?
    @State private var checked = false
    @State private var icon: NSImage?
    @State private var failure: String?
    @State private var unavailableReason = "File unavailable"
    private var name: String { (file ?? kit.lastKnownShelfURL(key)).lastPathComponent }

    var body: some View {
        HStack(spacing: inNotch ? 14 : 8) {
            Button(action: openFile) {
                HStack(spacing: 8) {
                    Group {
                        if let icon { Image(nsImage: icon).resizable() }
                        else { Image(systemName: "doc").resizable().scaledToFit() }
                    }.frame(width: inNotch ? 36 : 24, height: inNotch ? 36 : 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                        if let failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
                        else if checked && file == nil { Text(unavailableReason).font(.caption).foregroundStyle(.secondary) }
                        else if let file {
                            Text(file.deletingLastPathComponent().lastPathComponent)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(name)
                .accessibilityValue(failure ?? (file?.deletingLastPathComponent().path ?? unavailableReason))
                .help(file?.path ?? "Reconnect this shortcut with Locate")
                .focusable()
                .onKeyPress(keys: [.space, .return], phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    if press.key == .space { previewFile() } else { openFile() }
                    return .handled
                }
            if checked && file == nil {
                Button("Locate…", action: locate).help("Reconnect this shortcut")
                    .accessibilityLabel("Locate " + name)
            } else {
                if file != nil {
                    Button(action: previewFile) { Image(systemName: "eye") }
                        .help("Quick Look (Space)").accessibilityLabel("Quick Look " + name)
                }
                if !inNotch {
                    Button(action: revealFile) { Image(systemName: "folder") }.help("Reveal in Finder").accessibilityLabel("Reveal " + name + " in Finder")
                }
            }
            if !inNotch {
                Button(action: remove) { Image(systemName: "xmark") }.help("Remove shortcut").accessibilityLabel("Remove " + name + " from shelf")
            }
        }
        .onDrag(dragItem)
        .contextMenu {
            Button("Quick Look", action: previewFile).disabled(file == nil)
            Button("Reveal in Finder", action: revealFile).disabled(file == nil)
            if file != nil, let reference = kit.shelfReferences[key] {
                ShareLink(item: reference, preview: SharePreview(name)) { Label("Share file", systemImage: "square.and.arrow.up") }
            }
            if checked { Button(file == nil ? "Locate file…" : "Choose another item…", action: locate) }
            Button("Remove shortcut", action: remove)
        }
        .accessibilityAction(named: Text("Remove shortcut"), remove)
        .task(id: kit.shelfRelinkRevision) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await refresh() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in Task { await refresh() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in Task { await refresh() } }
    }

    private func refresh() async {
        let target = await kit.refreshShelfFile(key)
        let path = kit.lastKnownShelfURL(key).path
        let occupied = target == nil ? await Task.detached(priority: .utility) { FileManager.default.fileExists(atPath: path) }.value : false
        guard !Task.isCancelled else { return }
        if let target, target != file || icon == nil { icon = NSWorkspace.shared.icon(forFile: target.path) }
        if target == nil { icon = nil }
        if file != target { failure = nil }
        display(target, occupied: occupied)
    }

    private func display(_ target: URL?, occupied: Bool? = nil) {
        if target == nil {
            let fileAtLastLocation = occupied ?? FileManager.default.fileExists(atPath: kit.lastKnownShelfURL(key).path)
            unavailableReason = fileAtLastLocation ? "File changed. Locate it to reconnect." : "File unavailable"
        }
        file = target
        checked = true
    }

    func dragItem() -> NSItemProvider {
        guard let url = kit.shelfFile(at: key) else { return NSItemProvider() }
        return NSItemProvider(object: url as NSURL)
    }

    private func previewFile() {
        display(kit.shelfFile(at: key))
        failure = nil
        previewURL = file
    }

    private func openFile() {
        display(kit.shelfFile(at: key))
        failure = nil
        if let file, !effects(.open(file)) { failure = "Couldn’t open this item." }
    }

    private func revealFile() {
        display(kit.shelfFile(at: key))
        if let file { effects(.reveal([file])) }
        else { failure = nil }
    }

    private func locate() {
        guard let chosen = kit.chooseShelfReplacement(kit.lastKnownShelfURL(key)) else { return }
        if kit.reconnectShelfFile(key, to: chosen) {
            display(chosen)
            failure = nil
        } else { failure = "Choose an available item that isn’t already on the shelf." }
    }

    private func remove() {
        kit.removeShelfFiles([key])
        removed()
    }
}

struct ToolTile: View {
    let kind: ToolKind
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    @StateObject private var interaction = TileInteraction()
    @Environment(\.widgetEffects) private var effects
    var caption: String {
        switch kind {
        case .pet: return kit.pet.displayName
        case .github: return kit.github.snapshot?.run?.displayStatus ?? "GitHub"
        case .water: return kit.utilities.waterDue ? "Water break" : "\(kit.utilities.water)/\(kit.utilities.waterGoal) glasses"
        case .habits: return "\(kit.utilities.habits.filter { $0.completedDays.contains(Habit.day(Date())) }.count) done today"
        case .weather: return kit.canRefreshWeather || kit.weatherSnapshot != nil ? kit.weatherText : String(localized: "Unavailable")
        case .music: return "Music"
        case .focus: return kit.focusFinished ? "Complete" : kit.timerText
        case .tasks: return "\(kit.tasks.filter { !$0.done }.count) to do"
        case .files: return "\(kit.files.count) items"
        case .system: return kit.battery
        default: return kind.title
        }
    }
    var body: some View {
        Group {
            if kit.shape(for: kind) != .rounded {
                let style = kit.shape(for: kind)
                let face = ShapedWidgetFace(kind: kind, style: style, caption: caption, accent: model.color, pet: kit.pet,
                                            weatherAttribution: kind == .weather && kit.weatherSnapshot != nil)
                if kind == .pet {
                    face.accessibilityHidden(true).overlay {
                        CompanionCareButton(pet: kit.pet, model: model, style: style, open: open, showDetails: showDetails)
                    }
                } else {
                    Button(action: open) { face }
                        .buttonStyle(.plain).help(kind.title).accessibilityLabel(kind.title + ": " + caption)
                }
            } else if kit.richWidgets || kind == .pet {
                RichWidgetCard(kind: kind, model: model, kit: kit, open: open, showDetails: showDetails)
            } else {
                Button { open() } label: {
                    VStack(spacing: 5) {
                        Image(systemName: kind == .weather ? (kit.weatherSnapshot?.symbolName ?? kind.icon) : kind.icon).font(.system(size: 20, weight: .medium)).foregroundStyle(model.color)
                        Text(caption).font(.system(size: 10, weight: .medium)).lineLimit(1).monospacedDigit()
                        if kind == .weather, kit.weatherSnapshot != nil {
                            Label("Weather", systemImage: "apple.logo").font(.system(size: 8))
                        }
                    }.frame(width: 72, height: max(48, model.iconSize)).modifier(WidgetSurface(radius: 12))
                }.buttonStyle(.plain).help(kind.title)
            }
        }
        .contextMenu { DockWidgetMenu(kind: kind, model: model, showDetails: showDetails) }
        .onReceive(model.keyboard.open) { if $0 == kind.rawValue, kind != .pet { open() } }
        .popover(isPresented: $interaction.expanded, arrowEdge: model.effectiveEdge == "Top" ? .bottom : .top) {
            VStack(alignment: .leading, spacing: 15) {
                HStack { Label(kind.title, systemImage: kind.icon).font(.headline); Spacer(); BrandIcon().frame(width: 23, height: 23) }
                Divider()
                if kind == .system || kind == .audio {
                    PresentedWidgetDetails(interaction: interaction) { contents }
                } else {
                    contents
                }
            }.padding(22).frame(width: 350).preferredColorScheme(model.scheme)
        }
    }
    /// Text editing and play need a normal key window; the small Dock is only the pet's launcher.
    private func open() {
        if kind == .search { effects(.searchApps(model, kit.query)) }
        else if kind == .pet { model.showCompanionPlayroom() }
        else { interaction.expanded.toggle() }
    }
    private func showDetails() {
        if !interaction.expanded { open() }
    }

    var contents: some View {
        ToolTileContents(kind: kind, model: model, kit: kit, interaction: interaction).environment(\.connectionSettingsAction, { model.openConnectionSettings(kind) })
    }
}

/// Both the full tile and its primary accessible button present the same commands.
struct DockWidgetMenu: View {
    let kind: ToolKind
    @ObservedObject var model: DockModel
    let showDetails: () -> Void

    var body: some View {
        Menu("Widget shape") {
            ForEach(WidgetShapeStyle.allCases) { shape in
                Button(shape.title) { model.setWidgetShape(shape, for: kind) }
            }
        }
        if kind == .pet {
            Menu("Choose companion") {
                CompanionSpeciesPicker(pet: model.toolkit.pet).pickerStyle(.inline)
            }
        }
        if kind.hasConnectionSettings {
            Button("Connection Settings…") { model.openConnectionSettings(kind) }
        } else {
            Button(kind == .pet ? "Open Companion Playroom" : "Open " + kind.title, action: showDetails)
        }
        Divider()
        DockWidgetLayoutCommands(kind: kind, model: model)
    }
}

/// A widget's expanded contents; also hosted on its own by the notch and connection settings.
struct ToolTileContents: View {
    let kind: ToolKind
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    let interaction: TileInteraction
    @State private var shelfPreview: URL?
    @Environment(\.widgetEffects) private var effects
    var body: some View {
        switch kind {
        case .pet: CompanionView(pet: kit.pet, accent: model.color)
        case .claudeCodeUsage: LocalAIUsageView(widget: kit.claudeCodeUsage)
        case .geminiUsage: LocalAIUsageView(widget: kit.geminiUsage)
        case .calculator: CalculatorView()
        case .currency: CurrencyView(widget: kit.currency)
        case .voiceMemo: VoiceMemoView(memo: kit.voiceMemo)
        case .audio: AudioControlView(audio: kit.audio)
        case .appGroups: AppGroupsView(groups: kit.groups, model: model)
        case .webSearch: WebSearchView()
        case .windows: WindowManagerView(manager: kit.windows, model: model)
        case .googleCalendar: CalendarAgendaView(calendar: kit.googleCalendar)
        case .spotify: MusicPlayerView(player: kit.spotify).environment(\.connectionSettingsAction, { model.openConnectionSettings(.spotify) })
        case .appleMusic: MusicPlayerView(player: kit.appleMusic).environment(\.connectionSettingsAction, { model.openConnectionSettings(.appleMusic) })
        case .openaiUsage: AIUsageView(widget: kit.openaiUsage)
        case .anthropicUsage where kit.anthropicUsage.snapshot == nil && kit.claudeCodeUsage.report != nil: LocalAIUsageView(widget: kit.claudeCodeUsage)
        case .anthropicUsage: AIUsageView(widget: kit.anthropicUsage)
        case .cursorUsage: AIUsageView(widget: kit.cursorUsage)
        case .github: GitHubView(github: kit.github)
        case .bookmarks, .folders, .stopwatch, .water, .habits, .progress, .clocks, .converter, .capture, .colors, .controls, .reminders, .spacer, .separator:
            UtilityView(kind: kind, utility: kit.utilities)
        case .weather:
            if kit.canRefreshWeather {
                Text(kit.weatherText).font(.system(size: 40, weight: .light, design: .rounded))
                Text(kit.weatherDetail).font(.callout).foregroundStyle(.secondary)
                TextField("City name", text: $kit.weatherCity).textFieldStyle(.roundedBorder).onSubmit { effects(.fetchWeather(kit)) }
                Button(kit.weatherLoading ? "Loading…" : "Get weather") { effects(.fetchWeather(kit)) }
                    .disabled(kit.weatherLoading || kit.weatherCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("Your entered city is sent to Apple when you refresh. Your device location is not used.").font(.caption).foregroundStyle(.secondary)
                if let snapshot = kit.weatherSnapshot { WeatherAttributionView(snapshot: snapshot) }
            } else {
                Label(AppleWeatherClient.unavailableMessage, systemImage: "cloud")
                Text("Install a version of DockGrove with Apple Weather enabled to see forecasts.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .music:
            MusicPlayerView(player: kit.spotify).environment(\.connectionSettingsAction, { model.openConnectionSettings(.spotify) })
            Divider()
            MusicPlayerView(player: kit.appleMusic).environment(\.connectionSettingsAction, { model.openConnectionSettings(.appleMusic) })
        case .search:
            Button { effects(.searchApps(model, kit.query)) } label: { Label("Search Applications", systemImage: "magnifyingglass") }.buttonStyle(.bordered)
        case .notes:
            TextEditor(text: $kit.note).font(.body).frame(height: 230).padding(6).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            Text("Saved automatically on this Mac.").font(.caption).foregroundStyle(.secondary)
        case .tasks:
            HStack { TextField("Add a task…", text: $kit.draftTask).onSubmit { kit.addTask() }; Button("Add", action: kit.addTask) }
            ScrollView { VStack(alignment: .leading, spacing: 12) {
                ForEach(kit.tasks) { task in
                    HStack {
                        Button { if let i = kit.tasks.firstIndex(where: { $0.id == task.id }) { kit.tasks[i].done.toggle() } } label: { Image(systemName: task.done ? "checkmark.circle.fill" : "circle") }
                            .accessibilityLabel(task.done ? "Mark \(task.title) as incomplete" : "Mark \(task.title) as complete")
                            .buttonStyle(.plain).foregroundStyle(model.color)
                        Text(task.title).strikethrough(task.done).foregroundStyle(task.done ? .secondary : .primary)
                        Spacer()
                        Button { kit.tasks.removeAll { $0.id == task.id } } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Remove task \(task.title)").buttonStyle(.plain).help("Remove task")
                    }
                }
                if kit.tasks.isEmpty { Text("A little space for what comes next.").foregroundStyle(.secondary) }
            }}.frame(maxHeight: 240)
            Button("Clear completed") { kit.tasks.removeAll { $0.done } }.disabled(!kit.tasks.contains { $0.done })
        case .focus:
            Text(kit.timerText).font(.system(size: 54, weight: .light, design: .rounded)).monospacedDigit().frame(maxWidth: .infinity)
            if kit.focusFinished { Label("Session complete", systemImage: "checkmark.circle").foregroundStyle(model.color) }
            HStack { ForEach([5, 15, 25, 50], id: \.self) { minutes in Button("\(minutes)m") { kit.resetTimer(minutes) } } }
            HStack {
                Button(action: kit.toggleTimer) {
                    FontAwesomeLabel(kit.focusActionTitle, icon: kit.focusEnd == nil ? .play : .pause)
                }.buttonStyle(.bordered)
                Button("Reset") { kit.resetTimer(kit.focusDuration / 60) }
            }
            Text("Choose a short break or a focused session. A sound plays when time is up.").font(.caption).foregroundStyle(.secondary)
        case .files:
            Text("Drop files here to keep shortcuts handy.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(20).background(model.color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    guard model.canAccess(.files) else { return false }
                    return NotchFileIntake.receive(providers) { urls in
                        guard model.canAccess(.files) else { return }
                        for url in urls { kit.addFile(url) }
                    }
                }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(kit.files, id: \.self) { key in
                        ShelfShortcutRow(kit: kit, key: key, previewURL: $shelfPreview)
                    }
                }
            }.frame(maxHeight: 230).quickLookPreview($shelfPreview)
            HStack {
                Button("Add files…") { effects(.addFiles(kit)) }
                Button("Downloads") { effects(.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))) }
                if let undo = kit.shelfUndoTitle { Button(undo, action: kit.undoShelfRemoval) }
            }
            Text("Removing a shortcut leaves the original file in place.").font(.caption).foregroundStyle(.secondary)
        case .system: SystemDetailView(kit: kit)
        case .calendar: CalendarAgendaView(calendar: kit.calendar)
        case .clipboard:
            Toggle("Capture copied text", isOn: $kit.clipboardEnabled)
            Text("Opt-in, memory only, up to 20 entries. Marked password-manager copies are skipped. Turn off capture for other sensitive text.").font(.caption).foregroundStyle(.secondary)
            ScrollView { VStack(spacing: 8) { ForEach(kit.clipboard, id: \.self) { text in
                Button { effects(.copy(text)) } label: { Text(text).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).padding(8) }.buttonStyle(.bordered)
            } }}.frame(maxHeight: 250)
            Button("Clear history", action: kit.clearClipboardHistory)
        }
    }
}

struct WorkspaceSettings: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    @State private var displays: [StudioChoice]
    private let connectedDisplays: @MainActor () -> [StudioChoice]

    init(model: DockModel, kit: Toolkit, connectedDisplays: @escaping @MainActor () -> [StudioChoice] = {
        NSScreen.screens.map { StudioChoice(value: DockModel.displayID($0), title: $0.localizedName, icon: "display") }
    }) {
        self.model = model
        self.kit = kit
        self.connectedDisplays = connectedDisplays
        _displays = State(initialValue: connectedDisplays())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Display & visibility", systemImage: "display").font(.headline)
            if let index = model.selectedDisplayIndex(in: displays, identifiedBy: \.value) {
                let selectedID = displays[index].value
                StudioChoiceControl(title: "Display", selection: Binding(get: { selectedID }, set: selectDisplay), options: displays)
            } else {
                LabeledContent("Display", value: "No displays connected")
            }
            Toggle("Automatically hide and show the Dock", isOn: $kit.autoHide)
            Toggle("Hide when windows overlap", isOn: $kit.hideOnOverlap)
            Toggle("Include unpinned running apps", isOn: $kit.showRunning)
            Button("Saved layouts…") { model.openStudioSection(.layouts) }
            Divider()
            LoginSettings(utility: kit.utilities)

        }.padding(18).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                displays = connectedDisplays()
            }
    }

    private func selectDisplay(_ id: String) {
        let connected = connectedDisplays()
        displays = connected
        guard let index = connected.firstIndex(where: { $0.value == id }) else { return }
        model.screenID = id
        kit.screenIndex = index
    }
}

struct StudioSavedLayouts: View {
    @ObservedObject var model: DockModel
    @ObservedObject var kit: Toolkit
    @Environment(\.widgetEffects) private var effects
    private enum Change {
        case removed(DockProfile, Int, String)
        case updated(DockProfile, String)
    }
    @State private var change: Change?
    @State private var resolvingName: String?
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private func save() {
        let name = kit.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.saveProfile() {
            resolvingName = name.isEmpty ? nil : DockProfile.nameKey(name)
            if !name.isEmpty { query = name }
        } else if !query.isEmpty {
            query = name
        }
    }

    private func applySearchMatch() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let matches = DockProfile.rows(for: kit.profiles, matching: query)
        if matches.count == 1 { model.applyProfile(matches[0].profile) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                TextField("Name this layout…", text: $kit.profileName)
                    .textFieldStyle(.roundedBorder).onSubmit(save)
                    .onChange(of: kit.profileName) { _, name in
                        if DockProfile.nameKey(name) != resolvingName { resolvingName = nil }
                    }
                if resolvingName == nil {
                    Button("Save layout", action: save)
                        .disabled(kit.profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Save a copy") { model.saveProfile(asCopy: true) }
                    Button("Cancel") { resolvingName = nil }
                }
            }
            if resolvingName != nil {
                Text("That name is already in use. Update the matching layout below, save a numbered copy, or enter a different name.")
                    .font(.callout)
            }
            switch change {
            case let .removed(profile, index, title):
                HStack {
                    Text("Removed “\(title)”").font(.callout)
                    Button("Undo removal") {
                        kit.profiles.insert(profile, at: min(index, kit.profiles.count))
                        change = nil
                    }
                }
            case let .updated(previous, title):
                HStack {
                    Text("Updated “\(title)”").font(.callout)
                    Button("Undo update") {
                        if let index = kit.profiles.firstIndex(where: { $0.id == previous.id }) {
                            kit.profiles[index] = previous
                        }
                        change = nil
                    }
                }
            case nil: EmptyView()
            }
            HStack {
                Button("Undo layout change") { model.undoStudioLayout() }.disabled(model.studioHistory.isEmpty)
                if model.layoutUndoManager.canRedo {
                    Button("Redo layout change") { model.redoStudioLayout() }
                }
            }
            HStack {
                Button("Import layouts…") { effects(.importProfiles(model)) }
                Button("Export layouts…") { effects(.exportProfiles(model)) }.disabled(kit.profiles.isEmpty)
            }
            if let message = model.layoutTransferMessage { Text(message).font(.callout).foregroundStyle(.secondary) }
            if kit.profiles.isEmpty {
                Text("Save your current apps, widgets, and appearance to switch back to them later.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !kit.profiles.isEmpty || !query.isEmpty {
                let rows = DockProfile.rows(for: kit.profiles, matching: query)
                HStack {
                    Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .keyboardShortcut("f", modifiers: .command)
                        .accessibilityLabel("Focus saved layout search").help("Find a saved layout (⌘F)")
                    TextField("Filter saved layouts", text: $query)
                        .textFieldStyle(.plain).focused($searchFocused)
                        .accessibilityHint("Search by name, theme, color, or app count. Press Return to apply a single match.")
                        .onSubmit(applySearchMatch)
                        .onExitCommand { query = "" }
                    if !query.isEmpty {
                        Button { query = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Clear layout search").help("Clear search")
                    }
                }
                .padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                if rows.isEmpty && !kit.profiles.isEmpty {
                    Text("No matching layouts").foregroundStyle(.secondary)
                }
                if !rows.isEmpty && rows.count < kit.profiles.count {
                    Button(rows.count == 1 ? "Export 1 matching layout…" : "Export \(rows.count) matching layouts…") {
                        effects(.exportProfiles(model, matching: query))
                    }.buttonStyle(.link)
                }
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(rows) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Label(row.title, systemImage: "rectangle.3.group").font(.body.weight(.medium))
                                Text(row.profile.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if resolvingName == DockProfile.nameKey(row.profile.name) {
                                Button("Update") {
                                    if let previous = model.updateProfile(row.id) { change = .updated(previous, row.title) }
                                }.accessibilityLabel("Update " + row.title)
                            }
                            Button("Apply") { model.applyProfile(row.profile) }.accessibilityLabel("Apply " + row.title)
                            Button("Remove") {
                                if let index = kit.profiles.firstIndex(where: { $0.id == row.id }) {
                                    change = .removed(kit.profiles.remove(at: index), index, row.title)
                                }
                            }.accessibilityLabel("Remove " + row.title)
                        }
                        Divider()
                    }
                }
            }
        }
    }
}

struct LoginSettings: View {
    @ObservedObject var utility: Utilities
    @Environment(\.widgetEffects) private var effects
    var body: some View {
        VStack(alignment: .leading) {
            Toggle("Open DockGrove at login", isOn: Binding(get: { utility.loginEnabled }, set: { effects(.setLogin(utility, $0)) }))
            if let message = utility.status { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
