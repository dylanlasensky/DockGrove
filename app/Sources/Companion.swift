import SwiftUI
import AppKit

struct CompanionState: Codable, Equatable {
    var name = "Cream cat"
    var choseName: Bool?
    var fullness = 75.0
    var energy = 80.0
    var joy = 70.0
    var resting = false
    var sessions = 0
    var lastUpdate = Date()
    mutating func advance(to now: Date) {
        // No punishment for time away: needs change only during brief active updates.
        let minutes = min(2, max(0, now.timeIntervalSince(lastUpdate) / 60))
        fullness = max(25, fullness - minutes * 0.2)
        energy = min(100, max(25, energy + minutes * (resting ? 3 : -0.15)))
        joy = min(100, max(35, joy))
        lastUpdate = now
    }
    mutating func feed() { fullness = min(100, fullness + 20); joy = min(100, joy + 5) }
    mutating func play() { guard !resting else { return }; joy = min(100, joy + 12); energy = max(25, energy - 5) }
    mutating func drink() { energy = min(100, energy + 3) }
    mutating func reward() { sessions += 1; joy = min(100, joy + 15); energy = min(100, energy + 5) }
    var level: Int { 1 + sessions / 3 }
    var mood: String { resting ? "Dreaming softly" : fullness < 45 ? "A little snack?" : energy < 45 ? "Ready for a nap" : "Happy to be here" }
}
@MainActor final class Companion: ObservableObject {
    @Published var animal: String { didSet { defaults.set(animal, forKey: "companionAnimal") } }
    static let animals = ["Miso", "Black cat", "Orange cat", "Golden dog", "Husky", "Dragon", "Cow", "Rabbit", "Fox"]
    static func displayName(_ animal: String) -> String {
        switch animal {
        case "Miso": return "Siamese cat"
        case "Black cat": return "Tuxedo cat"
        case "Golden dog": return "Golden retriever"
        default: return animal
        }
    }
    var displayName: String {
        let legacyDefault = state.name == "Miso" || state.name == "Cream cat"
        return (state.choseName ?? !legacyDefault) ? state.name : Self.displayName(animal)
    }
    @Published var state: CompanionState { didSet { save() } }
    @Published fileprivate var nameEditRequested = false
    @Published private(set) var playRequest = 0
    func play() { guard !state.resting else { return }; state.play(); playRequest &+= 1 }
    private let defaults: UserDefaults
    init(defaults: UserDefaults) {
        self.defaults = defaults
        let choice = defaults.string(forKey: "companionAnimal") ?? "Miso"
        animal = Self.animals.contains(choice) ? choice : "Miso"
        var restored = defaults.data(forKey: "companion").flatMap { try? JSONDecoder().decode(CompanionState.self, from: $0) } ?? CompanionState()
        restored.fullness = restored.fullness.isFinite ? min(100, max(25, restored.fullness)) : 75
        restored.energy = restored.energy.isFinite ? min(100, max(25, restored.energy)) : 80
        restored.joy = restored.joy.isFinite ? min(100, max(35, restored.joy)) : 70
        restored.sessions = min(1_000_000, max(0, restored.sessions)); restored.name = String(restored.name.prefix(24)); restored.lastUpdate = Date()
        state = restored
    }
    private func save() { if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: "companion") } }
    func tick() { state.advance(to: Date()) }
    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = state
        updated.name = String(trimmed.prefix(24))
        updated.choseName = true
        state = updated
    }
}

/// The AppKit view owns its simulation so SwiftUI redraws do not reset behavior.
struct CatPortrait: NSViewRepresentable {
    var resting: Bool
    var animal: String = "Miso"
    var accent: Color
    var playRequest = 0
    var playroom = false
    var sceneRequest: CompanionSceneRequest?
    var onSelectDestination: ((Double) -> Void)?
    func makeNSView(context: Context) -> CompanionStage { CompanionStage() }
    static func dismantleNSView(_ view: CompanionStage, coordinator: ()) {
        view.isPaused = true
        view.presentScene(nil)
    }
    func updateNSView(_ view: CompanionStage, context: Context) {
        view.animal = animal; view.resting = resting
        view.companionScene.playroom = playroom
        view.onSelectDestination = onSelectDestination
        view.receivePlay(playRequest)
        view.setAccessibilityLabel(Companion.displayName(animal) + (resting ? " sleeping" : " autonomous companion"))
        view.refreshScene()
        view.companionScene.receive(sceneRequest)
    }
}
/// Observe the companion directly so its selection and care state update even while
/// a floating panel is hosting a popover in a different run-loop mode.
struct LiveCompanionPortrait: View {
    @ObservedObject var pet: Companion
    var accent: Color
    var body: some View {
        CatPortrait(resting: pet.state.resting, animal: pet.animal, accent: accent, playRequest: pet.playRequest)
    }
}

/// Keep SpriteKit out of the button label so the native Dock always draws the live scene.
struct CompanionCareButton: View {
    @ObservedObject var pet: Companion
    let model: DockModel
    var style: WidgetShapeStyle = .rounded
    let open: () -> Void
    let showDetails: () -> Void

    var body: some View {
        Button(action: open) { Color.clear.contentShape(WidgetSilhouette(style: style)) }
            .buttonStyle(.plain)
            .help("Open companion playroom")
            .accessibilityLabel("\(pet.displayName), \(pet.state.mood). Open companion care.")
            .contextMenu { DockWidgetMenu(kind: .pet, model: model, showDetails: showDetails) }
    }
}

struct CompanionSpeciesPicker: View {
    @ObservedObject var pet: Companion
    var body: some View {
        Picker("Companion", selection: $pet.animal) {
            ForEach(Companion.animals, id: \.self) { animal in
                Label {
                    Text(Companion.displayName(animal))
                } icon: {
                    if let frame = CompanionDrawing.rig(animal)?.frames[8] {
                        Image(decorative: frame, scale: 2.5).interpolation(.none)
                    }
                }.tag(animal)
            }
        }.accessibilityLabel("Companion species")
    }
}

struct CompanionView: View {
    @ObservedObject var pet: Companion
    var accent: Color
    @State private var name = ""
    var body: some View {
        VStack(spacing: 14) {
            CatPortrait(resting: pet.state.resting, animal: pet.animal, accent: accent, playRequest: pet.playRequest).frame(width:250, height:180)
            CompanionSpeciesPicker(pet: pet)
            Text(pet.displayName).font(.title2.bold())
            Text(pet.state.mood).foregroundStyle(.secondary)
            HStack { Button("Feed") { pet.state.feed() }; Button("Play") { pet.play() }.disabled(pet.state.resting); Button(pet.state.resting ? "Wake up" : "Rest") { pet.state.resting.toggle() } }
            VStack(alignment: .leading) { meter("Fullness", pet.state.fullness); meter("Energy", pet.state.energy); meter("Joy", pet.state.joy) }
            Text("Level \(pet.state.level) · \(pet.state.sessions) completed focus sessions").font(.caption)
            HStack { TextField("Companion name", text: $name).textFieldStyle(.roundedBorder).onSubmit { pet.rename(name) }; Button("Rename") { pet.rename(name) }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) }
            Text("Finish a DockGrove focus session to earn a little joy. Your companion is safe while you’re away. No app or keyboard activity is tracked.").font(.caption).foregroundStyle(.secondary)
        }.onAppear { name = pet.displayName }
    }
    private func meter(_ name: String, _ value: Double) -> some View { HStack { Text(name).frame(width:65,alignment:.leading); ProgressView(value:value,total:100).tint(accent); Text("\(Int(value))").monospacedDigit().frame(width:28) }.font(.caption) }
}

/// Editing takes place in a regular key window, never in the Dock's nonactivating panel.
/// The same window is reused so another click cannot discard an unfinished name edit.
extension DockModel {
    func updateCompanionAccent() {
        guard let host = companionWindow?.contentView as? NSHostingView<CompanionPlayroomView> else { return }
        if host.rootView.accent != color { host.rootView.accent = color }
    }

    func showCompanionPlayroom(editName: Bool = false) {
        guard canAccess(.pet) else { settingsAction?(); return }
        if editName { toolkit.pet.nameEditRequested = true }
        if let companionWindow {
            DockSystemEffect.handler(.present(companionWindow))
            return
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Companion Playroom"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = CGSize(width: 560, height: 320)
        let host = NSHostingView(rootView: CompanionPlayroomView(pet: toolkit.pet, accent: color,
            fullscreen: { [weak window] in window?.toggleFullScreen(nil) }))
        // AppKit fits the window to the selected display; the room adapts inside that viewport.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        companionWindow = window
        window.appearance = windowAppearance
        window.center()
        if let visibleFrame = selectedScreen?.visibleFrame {
            let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
            window.fit(in: visibleFrame, minimum: minimum, centered: true)
        }
        DockSystemEffect.handler(.present(window))
    }
}

/// Positions are expressed in the same walkable lane as the SpriteKit character.
enum CompanionRoomStation: String, CaseIterable {
    case bed = "Bed", food = "Food", water = "Water", toy = "Toy"

    var destination: Double {
        switch self {
        case .bed: return 0.12
        case .food: return 0.44
        case .water: return 0.66
        case .toy: return 0.88
        }
    }

    var label: String {
        switch self {
        case .bed: return "Pet bed"
        case .food: return "Food bowl"
        case .water: return "Water bowl"
        case .toy: return "Ribbon ball"
        }
    }

    func width(in size: CGSize) -> CGFloat {
        switch self {
        case .bed: return min(194, size.width * 0.23, size.height * 0.44)
        case .food, .water: return min(74, size.width * 0.09, size.height * 0.18)
        case .toy: return min(55, size.width * 0.07, size.height * 0.14)
        }
    }
}

struct CompanionBallToss: Equatable {
    let from: Double
    let to: Double

    init(from: Double) {
        self.from = from
        to = from > 0.5 ? 0.30 : 0.84
    }

    func point(progress: Double, lane: CompanionSceneGeometry, floorY: CGFloat, height: CGFloat) -> CGPoint {
        let t = min(1, max(0, progress))
        let x = lane.x(at: from + (to - from) * t)
        let lift = min(95, height * 0.24) * 4 * t * (1 - t)
        return CGPoint(x: x, y: floorY - lift)
    }
}

struct CompanionPlayroomView: View {
    @ObservedObject var pet: Companion
    var accent: Color
    var fullscreen: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDetails = false
    @State private var feedback = ""
    @State private var request: CompanionSceneRequest?
    @State private var nextDestination = 0.76
    @State private var toss: CompanionBallToss?
    @FocusState private var focusedStation: CompanionRoomStation?

    var body: some View {
        GeometryReader { viewport in contents(in: viewport.size) }
            .background(Color(nsColor: .windowBackgroundColor))
            .onAppear { restoreRestingPlace() }
            .onChange(of: pet.nameEditRequested, initial: true) { _, requested in
                if requested { showingDetails = true }
            }
            .onChange(of: pet.animal) { _, _ in
                toss = nil
                restoreRestingPlace()
                feedback = "Make yourself at home, \(pet.displayName)."
            }
    }

    private func contents(in size: CGSize) -> some View {
        let compact = size.width < 712 || size.height < 472
        let spacing: CGFloat = compact ? 10 : 20
        return VStack(spacing: spacing) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pet.displayName).font(.system(size: compact ? 21 : 25, weight: .semibold, design: .rounded))
                        .lineLimit(compact ? 1 : nil).help(pet.displayName)
                    Text(pet.state.mood).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: { showingDetails.toggle() }) { Label("Details", systemImage: "slider.horizontal.3") }
                    .accessibilityIdentifier("companion-details")
                Button(action: fullscreen) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("Enter or leave full screen").accessibilityLabel("Toggle playroom full screen")
            }
            HStack(alignment: .top, spacing: spacing) {
                room
                if showingDetails {
                    CompanionDetailsView(pet: pet, accent: accent, compact: compact)
                        .frame(width: compact ? min(208, size.width * 0.30) : 240)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: compact ? 6 : 12) {
                Text(feedback.isEmpty ? "Choose something in the room." : feedback).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("companion-feedback").accessibilityAddTraits(.updatesFrequently)
                HStack(spacing: 12) {
                    Button(action: feed) { Label("Feed", systemImage: "carrot.fill") }
                        .disabled(pet.state.resting)
                    Button(action: drink) { Label("Water", systemImage: "drop.fill") }
                        .disabled(pet.state.resting)
                    Button(action: play) { Label("Play", systemImage: "tennisball.fill") }
                        .disabled(pet.state.resting)
                    Button(action: rest) { Label(pet.state.resting ? "Wake up" : "Rest", systemImage: pet.state.resting ? "sun.max" : "moon.zzz") }
                }.buttonStyle(.bordered).controlSize(.large)
            }
        }.padding(compact ? 14 : 24)
    }

    private var room: some View {
        GeometryReader { geometry in
            let lane = CompanionSpriteScene.geometry(for: pet.animal, size: geometry.size, playroom: true)
            ZStack(alignment: .bottom) {
                Image("Companion-Cottage").resizable().interpolation(.none).scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    .accessibilityHidden(true)
                if let lane { furnishing(.bed, in: geometry.size, lane: lane).allowsHitTesting(false) }
                CatPortrait(resting: pet.state.resting, animal: pet.animal, accent: accent,
                            playRequest: pet.playRequest, playroom: true, sceneRequest: request,
                            onSelectDestination: explore)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                if let lane {
                    ForEach([CompanionRoomStation.food, .water, .toy], id: \.self) { station in
                        furnishing(station, in: geometry.size, lane: lane).allowsHitTesting(false)
                    }
                    ForEach(CompanionRoomStation.allCases, id: \.self) { station in
                        let width = station.width(in: geometry.size)
                        Button { visit(station) } label: {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(focusedStation == station ? Color.white : .clear, lineWidth: 3)
                                .shadow(color: .black, radius: focusedStation == station ? 2 : 0)
                                .frame(width: max(44, width), height: max(44, width * 0.72))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($focusedStation, equals: station)
                        .accessibilityLabel(station.label)
                        .help(station == .bed && pet.state.resting ? "Wake up" : station.label)
                        .disabled(station != .bed && pet.state.resting)
                        .position(stationPoint(station, size: geometry.size, lane: lane))
                    }
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(accent.opacity(0.10)))
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: Text("Explore the room")) { explore(nextSpot()) }
        }
    }
    private func stationPoint(_ station: CompanionRoomStation, size: CGSize, lane: CompanionSceneGeometry) -> CGPoint {
        let width = station.width(in: size)
        if station == .toy {
            return CGPoint(x: lane.x(at: toss?.to ?? station.destination), y: size.height - max(24, lane.floor * 0.46))
        }
        return CGPoint(x: lane.x(at: station.destination), y: size.height - lane.floor - width * 0.29 + 6)
    }

    @ViewBuilder private func furnishing(_ station: CompanionRoomStation, in size: CGSize, lane: CompanionSceneGeometry) -> some View {
        let width = station.width(in: size)
        let point = stationPoint(station, size: size, lane: lane)
        let artwork = Image("Companion-" + station.rawValue).resizable().interpolation(.none).scaledToFit()
            .frame(width: width, height: width * 0.72).accessibilityHidden(true)
        if station == .toy, !reduceMotion {
            let arc = toss
            artwork.keyframeAnimator(initialValue: 1.0, trigger: arc) { ball, progress in
                let location = arc?.point(progress: progress, lane: lane, floorY: point.y, height: size.height) ?? point
                ball.position(location)
            } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(1, duration: 0.55)
            }
        } else {
            artwork.position(point)
        }
    }

    private func visit(_ station: CompanionRoomStation) {
        switch station {
        case .bed: rest()
        case .food: feed()
        case .water: drink()
        case .toy: play()
        }
    }

    private func restoreRestingPlace() {
        request = pet.state.resting ? CompanionSceneRequest(destination: CompanionRoomStation.bed.destination, arrival: .sleep) : nil
    }
    private func nextSpot() -> Double {
        nextDestination = nextDestination < 0.5 ? 0.76 : 0.24
        return nextDestination
    }
    private func explore(_ destination: Double) {
        guard !pet.state.resting else { feedback = "\(pet.displayName) is resting. Wake them to explore."; return }
        if reduceMotion {
            // Keep the care request available if SwiftUI recreates the stage.
            feedback = "\(pet.displayName) is happy here."
            return
        }
        request = CompanionSceneRequest(destination: destination)
        feedback = "\(pet.displayName) is exploring."
    }
    private func feed() {
        pet.state.feed()
        request = CompanionSceneRequest(destination: CompanionRoomStation.food.destination, arrival: .feed)
        feedback = "A little snack for \(pet.displayName)."
    }
    private func drink() {
        pet.state.drink()
        request = CompanionSceneRequest(destination: CompanionRoomStation.water.destination, arrival: .sip)
        feedback = "Fresh water for \(pet.displayName)."
    }
    private func play() {
        pet.play()
        let next = CompanionBallToss(from: toss?.to ?? CompanionRoomStation.toy.destination)
        toss = next
        request = CompanionSceneRequest(destination: next.to, arrival: .play)
        feedback = reduceMotion ? "\(pet.displayName) enjoyed playing with you." : "\(pet.displayName) is chasing the ribbon ball."
    }
    private func rest() {
        pet.state.resting.toggle()
        restoreRestingPlace()
        feedback = pet.state.resting ? "Sweet dreams, \(pet.displayName)." : "Good morning, \(pet.displayName)."
    }
}

struct CompanionDetailsView: View {
    @ObservedObject var pet: Companion
    var accent: Color
    var compact = false
    @State private var name = ""
    @FocusState private var editingName: Bool
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Make them yours").font(.headline)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Name").font(.caption).foregroundStyle(.secondary)
                    TextField("Companion name", text: $name).textFieldStyle(.roundedBorder)
                        .focused($editingName).onSubmit(rename)
                        .accessibilityIdentifier("companion-name")
                    Button("Rename", action: rename)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("companion-rename")
                }
                if compact {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Companion").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                        CompanionSpeciesPicker(pet: pet).labelsHidden()
                    }
                } else {
                    CompanionSpeciesPicker(pet: pet)
                }
                Divider()
                meter("Fullness", pet.state.fullness)
                meter("Energy", pet.state.energy)
                meter("Joy", pet.state.joy)
                Text("Level \(pet.state.level) · \(pet.state.sessions) focus sessions").font(.caption).foregroundStyle(.secondary)
                Text("Your companion is safe while you’re away. No keyboard or app activity is tracked.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(1)
        }.onAppear { name = pet.displayName }
            .onChange(of: pet.displayName) { _, newName in if !editingName { name = newName } }
            .task(id: pet.nameEditRequested) {
                if pet.nameEditRequested {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    editingName = true
                    pet.nameEditRequested = false
                }
            }
    }
    private func rename() { pet.rename(name); name = pet.displayName; editingName = false }
    private func meter(_ title: String, _ value: Double) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value))").monospacedDigit().foregroundStyle(.secondary)
            }.font(.caption).accessibilityHidden(true)
            ProgressView(value: value, total: 100)
                .tint(accent)
                .accessibilityLabel(Text(title))
        }
    }
}
