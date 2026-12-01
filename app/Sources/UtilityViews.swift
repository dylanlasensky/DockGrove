import SwiftUI
import AppKit

struct UtilityView: View {
    @Environment(\.locale) private var locale
    @Environment(\.connectionSetupAllowed) private var setupAllowed
    @Environment(\.widgetEffects) private var effects
    let kind: ToolKind
    @ObservedObject var utility: Utilities
    @State private var title = ""
    @State private var address = ""
    @State private var zone = "America/Los_Angeles"
    @State private var amount = "1"
    private struct ConverterUnits {
        var category: UnitConversion.Category = .length
        var from = "m"
        var to = "ft"
        mutating func reverse() { swap(&from, &to) }
    }
    @State private var units = ConverterUnits()
    private var converterCategory: Binding<UnitConversion.Category> {
        Binding(get: { units.category }, set: { category in
            guard category != units.category else { return }
            let choices = UnitConversion.units(category)
            units = ConverterUnits(category: category, from: choices[0], to: choices[1])
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
            if let status = kind == .folders ? utility.folderError : utility.status { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
    @ViewBuilder private var content: some View {
        switch kind {
        case .bookmarks:
            TextField("Bookmark name", text: $title)
            TextField("https://example.com", text: $address)
            Button("Add bookmark") { if utility.addBookmark(title: title, address: address) { title = ""; address = "" } }.disabled(address.isEmpty)
            ScrollView { VStack(alignment: .leading) { ForEach(utility.bookmarks) { item in
                HStack {
                    if let url = Bookmark.url(item.address) { Link(item.title, destination: url).lineLimit(1) }
                    Spacer()
                    Button("Remove") { utility.bookmarks.removeAll { $0.id == item.id } }
                        .accessibilityLabel("Remove bookmark \(item.title)")
                }.padding(.vertical, 4)
            } }}.frame(maxHeight: 250)
        case .folders:
            HStack {
                Button("Up") { utility.loadFolder(utility.folder.deletingLastPathComponent()) }
                Text(utility.folder.path).lineLimit(2).font(.caption).textSelection(.enabled)
                if utility.folderLoading { ProgressView().controlSize(.small).accessibilityLabel("Loading folder") }
            }
            TextField("Search this folder", text: $utility.folderQuery)
            Picker("Sort", selection: $utility.folderSort) { Text("Name").tag("Name"); Text("Newest").tag("Newest") }.pickerStyle(.segmented)
            ScrollView { LazyVStack(alignment: .leading) { ForEach(utility.sortedFolderItems, id: \.path) { url in
                Button {
                    utility.openFolderItem(url) { effects(.open($0)) }
                } label: {
                    HStack { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24); Text(url.lastPathComponent).lineLimit(1); Spacer() }
                }.buttonStyle(.plain).padding(4)
                    .onDrag { NSItemProvider(object: url as NSURL) }
                    .contextMenu { Button("Show in Finder") { effects(.reveal([url])) } }
            } }}.frame(height: 230)
                .overlay {
                    if utility.folderHasNoResults {
                        if utility.folderQuery.isEmpty {
                            Text("No visible items in this folder.").foregroundStyle(.secondary)
                        } else {
                            VStack {
                                Text("No matching items.").foregroundStyle(.secondary)
                                Button("Clear search") { utility.folderQuery = "" }
                            }
                        }
                    }
                }
                .onAppear { utility.loadFolder() }
            HStack { Button("Choose…") { effects(.chooseFolder(utility)) }; Button("Downloads") { effects(.browse(utility, FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))) }; Button("Refresh") { utility.loadFolder() } }
        case .stopwatch:
            TimelineView(.animation(minimumInterval: 0.1, paused: utility.stopwatchStart == nil)) { context in
                Text(Utilities.stopwatchText(utility.elapsed(at: context.date))).font(.system(size: 42, weight: .light, design: .monospaced))
            }
            HStack {
                Button(utility.stopwatchStart == nil ? "Start" : "Pause") { utility.toggleStopwatch() }
                Button("Lap") { utility.laps.append(utility.elapsed(at: Date())) }.disabled(utility.stopwatchStart == nil)
                Button("Reset", action: utility.resetStopwatch)
            }
            ScrollView { VStack { ForEach(Array(utility.laps.enumerated()), id: \.offset) { index, time in HStack { Text("Lap \(index + 1)"); Spacer(); Text(Utilities.stopwatchText(time)).monospacedDigit() } } }}.frame(maxHeight: 180)
        case .water:
            Text("\(utility.water) / \(utility.waterGoal) glasses today").font(.title2)
            ProgressView(value: min(Double(utility.water), Double(utility.waterGoal)), total: Double(utility.waterGoal))
            HStack { Button("−1") { utility.drink(-1) }; Button("Drank a glass") { utility.drink(1) } }
            Stepper("Daily goal: \(utility.waterGoal)", value: $utility.waterGoal, in: 1...30)
            Toggle("Hourly reminder while DockGrove is open", isOn: $utility.waterReminder)
            if utility.waterDue { Label("Time for a water break", systemImage: "drop.fill").foregroundStyle(.cyan) }
            Text("Choose your own goal. Count resets at local midnight.").font(.caption).foregroundStyle(.secondary)
        case .habits:
            HStack {
                TextField("New habit", text: $title).onSubmit(addHabit)
                Button("Add", action: addHabit).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ScrollView { VStack(alignment: .leading, spacing: 12) { ForEach(utility.habits) { habit in
                HStack {
                    let doneToday = habit.completedDays.contains(Habit.day(Date()))
                    Button { if let i = utility.habits.firstIndex(where: { $0.id == habit.id }) { utility.habits[i].toggle(at: Date()) } } label: { Image(systemName: doneToday ? "checkmark.circle.fill" : "circle") }
                        .accessibilityLabel(doneToday ? "Mark \(habit.title) as incomplete today" : "Mark \(habit.title) as complete today")
                    VStack(alignment: .leading) {
                        Text(habit.title)
                        Text(habit.completedDays.count == 1 ? "1 recorded day" : "\(habit.completedDays.count) recorded days")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { utility.habits.removeAll { $0.id == habit.id } }
                        .accessibilityLabel("Remove habit \(habit.title)")
                }
            } }}.frame(maxHeight: 250)
        case .progress:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(["Day", "Month", "Year"], id: \.self) { label in
                        let component: Calendar.Component = label == "Day" ? .day : label == "Month" ? .month : .year
                        if let interval = Calendar.current.dateInterval(of: component, for: context.date) {
                            let progress = context.date.timeIntervalSince(interval.start) / interval.duration
                            HStack { Text(label); Spacer(); Text("\(Int(progress * 100))%").monospacedDigit() }
                            ProgressView(value: progress)
                        }
                    }
                }
            }
        case .clocks:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 14) { ForEach(utility.zones, id: \.self) { id in
                    let name = id.replacingOccurrences(of: "_", with: " ")
                    HStack {
                        VStack(alignment: .leading) {
                            Text(name)
                            Text(worldClockLabel(for: context.date, in: id, locale: locale)).font(.title3).monospacedDigit()
                        }
                        Spacer()
                        Button("Remove") { utility.zones.removeAll { $0 == id } }
                            .accessibilityLabel("Remove clock \(name)")
                    }
                } }
            }
            Picker("Time zone", selection: $zone) { ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) } }
            Button("Add clock") { if !utility.zones.contains(zone) { utility.zones.append(zone) } }.disabled(utility.zones.contains(zone))
        case .converter:
            Picker("Category", selection: converterCategory) { ForEach(UnitConversion.Category.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            TextField("Amount", text: $amount)
            HStack {
                Picker("From", selection: $units.from) { ForEach(UnitConversion.units(units.category), id: \.self) { Text($0).tag($0) } }
                Button { units.reverse() } label: { Image(systemName: "arrow.left.arrow.right") }.accessibilityLabel("Swap units")
                Picker("To", selection: $units.to) { ForEach(UnitConversion.units(units.category), id: \.self) { Text($0).tag($0) } }
            }
            if let value = localizedAmount(amount, locale: locale), let result = UnitConversion.convert(value, from: units.from, to: units.to, category: units.category) {
                Text(result.formatted(.number.locale(locale).precision(.significantDigits(1...10))) + " " + units.to).font(.title).textSelection(.enabled)
            } else { Text("Enter a valid number.").foregroundStyle(.secondary) }
            Text("Offline unit conversions. KB uses 1,000 bytes; KiB uses 1,024.").font(.caption).foregroundStyle(.secondary)
        case .capture:
            Button("Capture selection to clipboard") { effects(.screenshot(utility)) }.disabled(utility.busy)
            Button("Open macOS Screenshot toolbar") { launch("/System/Applications/Utilities/Screenshot.app") }
            Text("The macOS toolbar also offers window capture, full screen capture, recording, timers, and save locations.").font(.caption).foregroundStyle(.secondary)
        case .colors:
            Text(utility.colorHex).font(.system(size: 32, design: .monospaced)).textSelection(.enabled)
            HStack { Button("Pick from screen") { effects(.pickColor(utility)) }; Button("Copy hex") { effects(.copy(utility.colorHex)) } }
        case .controls:
            Button("Mission Control") { launch("/System/Applications/Mission Control.app") }
            Button("Emoji & Symbols") { effects(.characterPalette) }
            Button("Sound settings") { openSettings("com.apple.Sound-Settings.extension") }
            Button("Display settings") { openSettings("com.apple.Displays-Settings.extension") }
            Button("Wi-Fi settings") { openSettings("com.apple.wifi-settings-extension") }
            Button("Bluetooth settings") { openSettings("com.apple.BluetoothSettings") }
            Button("Desktop & Dock settings") { openSettings("com.apple.Desktop-Settings.extension") }
            Button("Open Trash") { effects(.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))) }
        case .reminders:
            Text(utility.remindersStatus).font(.caption).foregroundStyle(.secondary)
            ScrollView { VStack(alignment: .leading, spacing: 12) { ForEach(utility.reminders, id: \.calendarItemIdentifier) { reminder in
                HStack { Button { effects(.completeReminder(utility, reminder)) } label: { Image(systemName: "circle") }.accessibilityLabel("Mark complete").help("Mark complete in Apple Reminders"); Text(reminder.title ?? "Untitled") }
            } }}.frame(maxHeight: 250)
            if setupAllowed { Button("Allow / refresh Reminders access") { effects(.loadReminders(utility)) } }
            else { ConnectionSettingsButton() }
        default: EmptyView()
        }
    }
    private func addHabit() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        utility.habits.append(Habit(title: name))
        title = ""
    }
    private func launch(_ path: String) { if !effects(.open(URL(fileURLWithPath: path))) { utility.status = "This system app is unavailable on this Mac." } }
    private func openSettings(_ pane: String) { if let url = URL(string: "x-apple.systempreferences:" + pane) { effects(.open(url)) } }
}

func worldClockLabel(for date: Date, in identifier: String, locale: Locale) -> String {
    guard let zone = TimeZone(identifier: identifier) else {
        return String(localized: "Unknown time zone", locale: locale)
    }
    let style = Date.FormatStyle(locale: locale, timeZone: zone).weekday(.abbreviated).hour().minute().second()
    return date.formatted(style)
}
