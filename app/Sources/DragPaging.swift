import SwiftUI
import AppKit

/// A stationary pointer can turn several pages, but never runs past either end.
struct DragPageDwell {
    static let delay: TimeInterval = 0.55
    private(set) var direction = 0
    private var entered: TimeInterval = 0
    mutating func reset() { direction = 0; entered = 0 }
    mutating func update(direction next: Int, page: Int, count: Int, now: TimeInterval) -> Int? {
        let valid = next == -1 && page > 0 || next == 1 && page + 1 < count
        guard valid else { reset(); return nil }
        guard direction == next else { direction = next; entered = now; return nil }
        guard now - entered >= Self.delay else { return nil }
        entered = now
        return page + next
    }
}

/// This view marks the visible plate inside its panel. It receives only scroll events
/// the window already owns, so transparent margins and other windows keep their input.
struct DockPageScrollSurface: NSViewRepresentable {
    let turnPage: (Int) -> Bool

    func makeNSView(context: Context) -> DockPageScrollView { DockPageScrollView() }
    func updateNSView(_ view: DockPageScrollView, context: Context) { view.turnPage = turnPage }
}

final class DockPageScrollView: NSView {
    var turnPage: ((Int) -> Bool)?
    private var travel: CGPoint?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelGesture()
        (window as? DockPanel)?.pageScrollSurface = self
    }
    func cancelGesture() { travel = nil }

    func handle(_ event: NSEvent) -> Bool {
        let physicalPhases: NSEvent.Phase = [.began, .changed, .ended]
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty, !event.phase.contains(.cancelled),
              !event.phase.intersection(physicalPhases).isEmpty,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              let window, window.isVisible, !window.ignoresMouseEvents else {
            cancelGesture()
            return false
        }
        let point = convert(event.locationInWindow, from: nil)
        guard NSBezierPath(roundedRect: bounds, xRadius: 27, yRadius: 27).contains(point) else {
            cancelGesture()
            return false
        }
        if event.phase.contains(.began) { travel = .zero }
        guard var distance = travel else { return false }
        distance.x += event.scrollingDeltaX
        distance.y += event.scrollingDeltaY
        // Once clearly vertical, the rest of this gesture belongs to ordinary scrolling.
        if abs(distance.y) >= 12 && abs(distance.y) > abs(distance.x) {
            cancelGesture()
            return false
        }
        guard event.phase.contains(.ended) else { travel = distance; return false }
        cancelGesture()
        guard abs(distance.x) >= 40, abs(distance.x) > 1.5 * abs(distance.y) else { return false }
        // AppKit's deltas already reflect the user's scrolling direction preference.
        return turnPage?(distance.x < 0 ? 1 : -1) == true
    }
}
