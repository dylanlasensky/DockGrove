import Foundation

enum ToolKind: String, CaseIterable, Identifiable {
    case pet, claudeCodeUsage, geminiUsage
    case calculator, currency, voiceMemo, audio, appGroups, webSearch
    case search, focus, notes, tasks, files, system, calendar, clipboard, weather, music
    case bookmarks, folders, stopwatch, water, habits, progress, clocks, converter, capture, colors, controls, reminders, spacer, separator, github
    case windows, googleCalendar, spotify, appleMusic, openaiUsage, anthropicUsage, cursorUsage
    var id: String { rawValue }
    var title: String { switch self {
    case .pet: return "Companion"
    case .claudeCodeUsage: return "Claude Code limits"; case .geminiUsage: return "Gemini CLI usage"
    case .calculator: return "Calculator"; case .currency: return "Currency"; case .voiceMemo: return "Voice memo"; case .audio: return "Audio"; case .appGroups: return "App groups"; case .webSearch: return "Web search"
    case .windows: return "Windows"; case .googleCalendar: return "Google Calendar"; case .spotify: return "Spotify"; case .appleMusic: return "Apple Music"; case .openaiUsage: return "OpenAI API usage"; case .anthropicUsage: return "Claude API usage"; case .cursorUsage: return "Cursor team usage"
    case .github: return "GitHub"; case .bookmarks: return "Bookmarks"; case .folders: return "Folders & Downloads"; case .stopwatch: return "Stopwatch"
    case .water: return "Drink water"; case .habits: return "Habits"; case .progress: return "Time progress"; case .clocks: return "World clocks"
    case .converter: return "Converter"; case .capture: return "Screenshot"; case .colors: return "Color picker"; case .controls: return "Quick controls"
    case .reminders: return "Reminders"; case .spacer: return "Space"; case .separator: return "Separator"
    case .weather: return "Weather"; case .music: return "Music"; case .search: return "App search"; case .focus: return "Focus"; case .notes: return "Quick note"; case .tasks: return "Tasks"
    case .files: return "File shelf"; case .system: return "System"; case .calendar: return "Calendar"; case .clipboard: return "Clipboard"
    } }
    var icon: String { switch self {
    case .pet: return "cat"
    case .claudeCodeUsage: return "sparkles"; case .geminiUsage: return "diamond"
    case .calculator: return "equal"; case .currency: return "dollarsign.arrow.circlepath"; case .voiceMemo: return "waveform"; case .audio: return "speaker.wave.2"; case .appGroups: return "square.grid.2x2"; case .webSearch: return "globe"
    case .windows: return "rectangle.split.2x2"; case .googleCalendar: return "calendar.badge.clock"; case .spotify: return "music.note.list"; case .appleMusic: return "music.note"; case .openaiUsage, .anthropicUsage, .cursorUsage: return "chart.bar"
    case .github: return "chevron.left.forwardslash.chevron.right"; case .bookmarks: return "bookmark"; case .folders: return "folder"; case .stopwatch: return "stopwatch"
    case .water: return "drop"; case .habits: return "checkmark.seal"; case .progress: return "chart.pie"; case .clocks: return "globe"
    case .converter: return "arrow.left.arrow.right"; case .capture: return "camera.viewfinder"; case .colors: return "eyedropper"; case .controls: return "switch.2"
    case .reminders: return "list.bullet"; case .spacer: return "space"; case .separator: return "line.diagonal"
    case .weather: return "cloud.sun"; case .music: return "music.note"; case .search: return "magnifyingglass"; case .focus: return "timer"; case .notes: return "note.text"; case .tasks: return "checklist"
    case .files: return "tray.full"; case .system: return "gauge.with.dots.needle.50percent"; case .calendar: return "calendar"; case .clipboard: return "doc.on.clipboard"
    } }
}
extension ToolKind {
    var requiredAccess: AccessTier {
        switch self {
        case .search, .focus, .tasks, .spacer, .separator: return .free
        case .pet, .claudeCodeUsage, .geminiUsage, .openaiUsage, .anthropicUsage, .cursorUsage, .github: return .full
        case .calculator, .currency, .voiceMemo, .audio, .appGroups, .webSearch,
             .notes, .files, .system, .calendar, .clipboard, .weather, .music,
             .bookmarks, .folders, .stopwatch, .water, .habits, .progress, .clocks,
             .converter, .capture, .colors, .controls, .reminders,
             .windows, .googleCalendar, .spotify, .appleMusic: return .plus
        }
    }
}

extension ToolKind {
    /// What the widget does, plus words someone might use before they know its name.
    var libraryDetails: (summary: String, aliases: String) {
        switch self {
        case .pet: return ("Care for a little animal while you work.", "pet black white tuxedo orange tabby cream siamese cat kitten golden retriever dog husky fox dragon cow rabbit play feed companion")
        case .claudeCodeUsage: return ("Check the limits on your Claude Code session.", "anthropic ai quota reset remaining terminal")
        case .geminiUsage: return ("Check usage from your local Gemini CLI.", "google ai quota terminal tokens")
        case .calculator: return ("Work out a calculation without switching apps.", "calculate math maths multiply divide arithmetic")
        case .currency: return ("Convert money using exchange rates.", "exchange dollars euros usd eur pounds")
        case .voiceMemo: return ("Record and play short audio notes.", "microphone mic recording sound voice memos")
        case .audio: return ("Switch speakers or adjust the output volume.", "headphones sound audio device")
        case .appGroups: return ("Launch a set of apps together.", "open applications workspace group startup")
        case .webSearch: return ("Search the web in your browser.", "internet online site engine google")
        case .search: return ("Find and launch installed applications.", "open app launcher spotlight")
        case .focus: return ("Start a countdown for focused work.", "set timer pomodoro study session concentrate")
        case .notes: return ("Jot down a thought and keep it handy.", "write sticky note notepad memo text")
        case .tasks: return ("Make a checklist and tick off finished tasks.", "to do todo list check boxes")
        case .files: return ("Keep shortcuts to files you use often.", "documents pin drag drop shelf")
        case .system: return ("Check CPU, memory and battery usage.", "monitor performance ram processor activity charge network")
        case .calendar: return ("See upcoming events from Apple Calendar.", "next meetings appointments schedule agenda ical")
        case .clipboard: return ("Find text you copied earlier.", "copy paste history clips")
        case .weather: return ("Check the weather in a city.", "forecast temperature conditions rain sunny")
        case .music: return ("Control Spotify and Apple Music in one place.", "play pause song media now playing track skip")
        case .bookmarks: return ("Save and open your favorite websites.", "links urls browser bookmarks favorites")
        case .folders: return ("Browse Downloads or a folder of your choice.", "directory finder files recent")
        case .stopwatch: return ("Measure elapsed time and record laps.", "stop watch lap timer track seconds")
        case .water: return ("Count glasses of water toward a daily goal.", "track hydration hydrate drinking reminder")
        case .habits: return ("Check off your daily routines.", "habit streak tracker tracking")
        case .progress: return ("See how much of the day or year has passed.", "time progress month year")
        case .clocks: return ("Compare the time in different cities.", "world clock time zone zones timezone international")
        case .converter: return ("Convert quantities between units.", "unit conversion distance length weight temperature miles kilometers")
        case .capture: return ("Take a screenshot of your Mac.", "screen capture picture image snip")
        case .colors: return ("Sample a screen color and copy its hex code.", "eyedropper color picker colour palette")
        case .controls: return ("Open Mac controls and settings.", "mission control wifi wi fi bluetooth display sound emoji trash")
        case .reminders: return ("View and complete items from Apple Reminders.", "to do todo tasks list check")
        case .spacer: return ("Add space between items on the Dock.", "gap blank padding layout spacing")
        case .separator: return ("Divide Dock items with a vertical line.", "divider group split layout")
        case .github: return ("Check repository issues, pull requests and builds.", "git workflow actions ci status repo prs")
        case .windows: return ("Move or resize an app window on a display.", "arrange organize tile snap screens minimize layout")
        case .googleCalendar: return ("View upcoming events from a Google calendar.", "next meetings appointments schedule agenda")
        case .spotify: return ("See the current Spotify song and control playback.", "music media now playing track pause skip")
        case .appleMusic: return ("See the current Apple Music song and control playback.", "media now playing track pause skip itunes")
        case .openaiUsage: return ("Check input and output tokens for your OpenAI organization.", "ai token totals admin input output")
        case .anthropicUsage: return ("Check input and output tokens for your Claude organization.", "anthropic ai token totals admin input output")
        case .cursorUsage: return ("Check your team's Cursor usage.", "ai editor requests agent team activity")
        }
    }
}

struct StudioLibraryWidget: Identifiable {
    let entry: DockEntry
    let category: String
    let summary: String
    private let titleKey: String
    private let searchText: String
    var id: String { entry.id }

    private init(_ entry: DockEntry, category: String, details: (summary: String, aliases: String)) {
        self.entry = entry
        self.category = category
        summary = details.summary
        titleKey = AppSearchIndex.fold(entry.title)
        searchText = AppSearchIndex.fold([entry.title, category, summary, details.aliases].joined(separator: " "))
    }

    static let all: [Self] = {
        let clock = Self(.clock, category: "Everyday", details: ("See the local time and today's date.", "clock hours minutes weekday digital"))
        let usage = Self(.usage, category: "Developer", details: ("See your Codex limits and when they reset.", "chatgpt chat gpt openai ai usage quota remaining weekly session"))
        let tools = ToolKind.allCases.map { Self(.tool($0), category: $0.studioCategory, details: $0.libraryDetails) }
        return ([clock, usage] + tools).sorted { $0.entry.title.localizedStandardCompare($1.entry.title) == .orderedAscending }
    }()

    /// Titles come first. Ties keep the gallery's alphabetical order.
    static func search(_ query: String, category: String) -> [Self] {
        let candidates = all.filter { category == "All" || $0.category == category }
        let phrase = AppSearchIndex.fold(query)
        guard !phrase.isEmpty else { return candidates }
        let words = phrase.split { !$0.isLetter && !$0.isNumber }
        guard !words.isEmpty else { return [] }
        let connectors: Set<Substring> = ["a", "an", "and", "for", "in", "my", "of", "on", "the", "to", "with"]
        let keywords = words.filter { !connectors.contains($0) }
        let terms = keywords.isEmpty ? words : keywords
        var exact: [Self] = [], titles: [Self] = [], related: [Self] = []
        for widget in candidates {
            if widget.titleKey == phrase { exact.append(widget) }
            else if widget.titleKey.contains(phrase) { titles.append(widget) }
            else if terms.allSatisfy({ widget.searchText.contains($0) }) { related.append(widget) }
        }
        return exact + titles + related
    }

    @MainActor static func gallery(query: String, category: String, dockOnly: Bool, model: DockModel, access: StudioAccess) -> [Self] {
        let matches = search(query, category: category)
        if dockOnly {
            return matches.filter { $0.pinned(in: model) && $0.available(in: model, access: access) }
        }
        guard category == "All", AppSearchIndex.fold(query).isEmpty else { return matches }
        // Give first-time visitors a timer, local clock and companion to try, with useful
        // alternatives at other access levels. The rest of the library stays alphabetical.
        let suggestions = [ToolKind.focus.rawValue, "clock", ToolKind.pet.rawValue, ToolKind.calendar.rawValue, ToolKind.tasks.rawValue]
        let featured = suggestions.compactMap { id in
            matches.first { $0.id == id && $0.available(in: model, access: access) }
        }.prefix(3)
        let shown = Set(featured.map(\.id))
        return featured + matches.filter { !shown.contains($0.id) }
    }

    @MainActor func available(in model: DockModel, access: StudioAccess) -> Bool {
        if case .tool(let kind) = entry { return access.canAccess(model, kind) }
        if case .usage = entry { return access.canAccessAI(model) }
        return access.canUseFeatures(model)
    }
    @MainActor func pinned(in model: DockModel) -> Bool {
        if case .tool(let kind) = entry { return model.toolkit.enabled.contains(kind.rawValue) }
        if case .usage = entry { return model.showUsageCard }
        return model.showClock
    }
}
