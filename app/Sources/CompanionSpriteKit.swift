import AppKit
import SpriteKit

struct CompanionSceneRequest: Equatable {
    let id: UUID
    var destination: Double
    var arrival: CompanionMotion.Activity
    init(destination: Double, arrival: CompanionMotion.Activity = .look) {
        id = UUID()
        self.destination = destination
        self.arrival = arrival
    }
}

struct CompanionSceneGeometry {
    let spriteSize: CGSize
    let travel: CGFloat
    let floor: CGFloat
    let muzzleReach: CGFloat
    func x(at destination: Double) -> CGFloat { 4 + travel * destination + spriteSize.width / 2 }
    func approach(_ station: Double, for activity: CompanionMotion.Activity) -> (x: Double, facing: Double) {
        let reach = muzzleReach / max(1, travel)
        // The food bowl is left of the water. Approach from the outside so the
        // body and tail leave the neighboring bowl clear at either station.
        let preferred = activity == .feed ? 1.0 : -1.0
        return (min(0.88, max(0.12, station - preferred * reach)), preferred)
    }
}

/// Textures are decoded once and shared between the Dock and Settings previews.
final class CompanionSpriteScene: SKScene {
    private static var textureCache: [String: [SKTexture]] = [:]
    private struct Bend: Hashable { let head: Int; let tail: Int }
    private static var bends: [Bend: SKWarpGeometryGrid] = [:]
    private var lastBend: Bend?
    // Use a handful of mesh vertices to bend the intact illustration. The
    // bottom vertices never move, so feet remain planted without part seams.
    private static func grid(for bend: Bend) -> SKWarpGeometryGrid {
        if let cached = bends[bend] { return cached }
        let columns = 5, rows = 6
        var positions: [SIMD2<Float>] = []
        for row in 0...rows {
            let y = Float(row) / Float(rows)
            let upperBody = max(0, (y - 0.2) / 0.8)
            // A monotone curve keeps adjacent mesh rows ordered even at the
            // deepest bow. This prevents folded pixels around the jaw or paws.
            let neck = y / (y + 0.4)
            for column in 0...columns {
                let x = Float(column) / Float(columns)
                let nose = min(1, max(0, (x - 0.48) / 0.38))
                let tail = max(0, 1 - x / 0.34)
                let curve = (Float(bend.tail) * tail * upperBody - Float(bend.head) * nose * neck) / 64
                positions.append(SIMD2(x, min(1, max(0, y + curve))))
            }
        }
        let grid = SKWarpGeometryGrid(columns: columns, rows: rows, destinationPositions: positions)
        bends[bend] = grid
        return grid
    }
    let sprite = SKSpriteNode()
    private(set) var motion = CompanionMotion()
    private(set) var frameIndex = 8
    var animal = "Miso" {
        didSet {
            guard animal != oldValue else { return }
            motion = CompanionMotion(seed: Self.seed(animal))
            bowl = nil; walkCycle = 0; lastTime = nil
            refreshGeometry()
            advance(0)
        }
    }
    var resting = false { didSet { if resting != oldValue { advance(0) } } }
    var reducedMotion = false { didSet { if reducedMotion != oldValue { resetClock(); advance(0) } } }
    var playroom = false {
        didSet { if playroom != oldValue { refreshGeometry(); renderPose() } }
    }
    private var geometry: CompanionSceneGeometry?
    private var lastTime: TimeInterval?
    private var lastPlayRequest: Int?
    private var lastSceneRequest: UUID?
    private var bowl: CompanionSceneRequest?
    private var walkCycle = 0.0
    static func seed(_ name: String) -> UInt64 { name.utf8.reduce(1469598103934665603) { ($0 ^ UInt64($1)) &* 1099511628211 } }
    static func textures(for animal: String) -> [SKTexture] {
        if let cached = textureCache[animal] { return cached }
        guard let atlas = CompanionDrawing.rig(animal) else { return [] }
        let textures = atlas.frames.map { image -> SKTexture in
            let texture = SKTexture(cgImage: image)
            texture.filteringMode = .nearest
            return texture
        }
        textureCache[animal] = textures
        return textures
    }
    static func geometry(for animal: String, size: CGSize, playroom: Bool) -> CompanionSceneGeometry? {
        guard let atlas = CompanionDrawing.rig(animal) else { return nil }
        // The water station sits at 0.66 and the lane ends at 0.88. At narrow
        // sizes leave enough space for the companion to stand outside its bowl.
        let outsideWidth = floor(max(0, size.width - 8) * 0.22 / (0.22 + atlas.muzzleReach))
        let availableWidth = playroom ? min(220, size.width * 0.42, outsideWidth) : size.width * 0.66
        let availableHeight = playroom ? min(190, size.height * 0.65) : size.height * 0.82
        let scale = min(availableWidth / atlas.sharedBounds.width, availableHeight / atlas.sharedBounds.height)
        let spriteSize = CGSize(width: (atlas.sharedBounds.width * scale).rounded(), height: (atlas.sharedBounds.height * scale).rounded())
        return CompanionSceneGeometry(spriteSize: spriteSize, travel: max(0, size.width - spriteSize.width - 8), floor: max(5, size.height * (playroom ? 0.20 : 0.07)), muzzleReach: atlas.muzzleReach * spriteSize.width)
    }
    override init(size: CGSize) {
        super.init(size: size)
        backgroundColor = .clear
        scaleMode = .resizeFill
        sprite.anchorPoint = CGPoint(x: 0.5, y: 0)
        addChild(sprite)
        refreshGeometry()
        renderPose()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didChangeSize(_ oldSize: CGSize) {
        refreshGeometry()
        renderPose()
    }
    private func refreshGeometry() {
        geometry = Self.geometry(for: animal, size: size, playroom: playroom)
        if let bowl, let geometry {
            let approach = geometry.approach(bowl.destination, for: bowl.arrival)
            motion.alignStation(at: approach.x, facing: approach.facing)
        }
    }
    func resetClock() { lastTime = nil }
    func receivePlay(_ request: Int) {
        defer { lastPlayRequest = request }
        if let lastPlayRequest, request != lastPlayRequest, !resting, !reducedMotion { motion.play() }
    }
    func receive(_ request: CompanionSceneRequest?) {
        guard let request, request.id != lastSceneRequest else { return }
        lastSceneRequest = request.id
        guard request.destination.isFinite, !resting || request.arrival == .sleep else { return }
        // Ignoring exploration must also preserve the bowl used to align a static
        // care pose when Details or a window resize changes the room geometry.
        guard !reducedMotion || request.arrival != .look else { return }
        bowl = request.arrival == .feed || request.arrival == .sip ? request : nil
        let approach = bowl.flatMap { _ in geometry?.approach(request.destination, for: request.arrival) }
        let destination = approach?.x ?? request.destination
        if reducedMotion {
            motion.place(at: destination, doing: request.arrival, facing: approach?.facing)
            renderPose()
        } else {
            motion.move(to: destination, then: request.arrival, facingAtStation: approach?.facing)
        }
    }
    override func update(_ currentTime: TimeInterval) {
        guard !reducedMotion else { return }
        let delta = lastTime.map { currentTime - $0 } ?? 0
        lastTime = currentTime
        advance(delta)
    }
    func advance(_ delta: TimeInterval) {
        let movementScale = playroom ? geometry.map { Double($0.spriteSize.width / max(1, $0.travel)) * 1.5 } ?? 1 : 1
        let before = motion.travelDistance
        motion.advance(delta, animal: animal, resting: resting, reducedMotion: reducedMotion, movementScale: movementScale)
        if let bowl, motion.activity != .walk && motion.activity != bowl.arrival { self.bowl = nil }
        if let geometry {
            let stride = CompanionDrawing.stride(for: animal)
            // Integrate distance at the current size, instead of rescaling all prior
            // travel on resize and jumping to an unrelated walking frame.
            walkCycle += (motion.travelDistance - before) * geometry.travel / max(1, geometry.spriteSize.width * stride)
        }
        renderPose()
    }
    private func renderPose() {
        let textures = Self.textures(for: animal)
        guard textures.count == 16, let geometry else { sprite.isHidden = true; return }
        sprite.isHidden = false
        frameIndex = CompanionDrawing.frameIndex(animal: animal, motion: motion, reducedMotion: reducedMotion, walkCycle: walkCycle)
        let texture = textures[frameIndex]
        if sprite.texture !== texture { sprite.texture = texture }
        sprite.xScale = motion.facing < 0 ? -1 : 1
        let pose = CompanionDrawing.pose(animal: animal, motion: motion, reducedMotion: reducedMotion)
        sprite.size = CGSize(width: geometry.spriteSize.width, height: geometry.spriteSize.height * pose.height)
        let bend = Bend(head: Int((pose.head * 64).rounded()), tail: Int((pose.tail * 64).rounded()))
        if bend != lastBend {
            sprite.warpGeometry = bend.head == 0 && bend.tail == 0 ? nil : Self.grid(for: bend)
            lastBend = bend
        }
        let clearance = max(0, size.height - geometry.floor - sprite.size.height - 1)
        sprite.position = CGPoint(x: geometry.x(at: motion.x), y: geometry.floor + min(clearance, pose.lift * geometry.spriteSize.height))
    }

    func destination(at x: CGFloat) -> Double {
        let travel = max(1, size.width - sprite.size.width - 8)
        return Double(min(0.88, max(0.12, (x - 4 - sprite.size.width / 2) / travel)))
    }
}

/// SpriteKit owns the display loop and GPU rendering; AppKit owns visibility.
final class CompanionStage: SKView {
    let companionScene = CompanionSpriteScene(size: CGSize(width: 250, height: 180))
    var animal: String { get { companionScene.animal } set { companionScene.animal = newValue } }
    var resting: Bool { get { companionScene.resting } set { companionScene.resting = newValue } }
    var onSelectDestination: ((Double) -> Void)?
    /// Reads the live Mac preference; tests supply both values without changing OS settings.
    var reduceMotionPreference: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var lowPowerPreference: () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    private var observers: [NSObjectProtocol] = []
    private var visibleObservation: NSKeyValueObservation?
    override init(frame: NSRect) {
        super.init(frame: frame)
        allowsTransparency = true
        ignoresSiblingOrder = true
        preferredFramesPerSecond = 60
        presentScene(companionScene)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshScene() })
        observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in self?.refreshScene() })
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshVisibility() })
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification, NSWindow.didMoveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let window = self.window, note.object as? NSWindow === window else { return }
                self.refreshVisibility()
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, note.object as? NSWindow === self.window else { return }
            self.companionScene.resetClock()
            self.isPaused = true
        })
        isPaused = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Floating panels can order out without an occlusion notification.
        visibleObservation = window?.observe(\.isVisible) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshVisibility() }
        }
        refreshScene()
    }
    override func viewDidHide() { super.viewDidHide(); refreshVisibility() }
    override func viewDidUnhide() { super.viewDidUnhide(); refreshVisibility() }
    override func layout() {
        super.layout()
        if companionScene.size != bounds.size { companionScene.size = bounds.size }
        refreshVisibility()
    }
    // The canvas takes pointer destinations; its SwiftUI controls handle keyboard input.
    override var acceptsFirstResponder: Bool { false }
    // The Dock stays decorative; only the dedicated room captures clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { onSelectDestination == nil ? nil : super.hitTest(point) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { onSelectDestination != nil }
    override func mouseDown(with event: NSEvent) {
        onSelectDestination?(companionScene.destination(at: convert(event.locationInWindow, from: nil).x))
    }
    func receivePlay(_ request: Int) { companionScene.receivePlay(request) }
    func refreshScene() {
        companionScene.reducedMotion = reduceMotionPreference()
        let rate = companionScene.reducedMotion ? 1 : (lowPowerPreference() ? 30 : 60)
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
        refreshVisibility()
    }
    private func refreshVisibility() {
        // Floating Dock panels can remain visibly on screen while AppKit omits the
        // occlusion flag. Their own visibility is the authoritative hide signal.
        let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.screen != nil && ($0.level > .normal || $0.occlusionState.contains(.visible)) } ?? false
        let pause = !visible || NSApplication.shared.isHidden || isHiddenOrHasHiddenAncestor
        if pause != isPaused { companionScene.resetClock(); isPaused = pause }
    }
}
