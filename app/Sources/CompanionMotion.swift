import Foundation

/// Continuous simulation: activity changes set targets; pose weights, heading and
/// velocity ease toward those targets. Whole-body pixel poses follow distance-driven gait phase.
struct CompanionMotion: Equatable {
    enum Activity: String, CaseIterable { case idle, walk, look, groom, play, jump, sleep, stretch, feed, sip }
    var x = 0.5
    var destination = 0.5
    var facing = 1.0
    var heading = 0.0
    var activity: Activity = .idle
    var previousActivity: Activity = .idle
    var elapsed = 0.0
    var duration = 3.0
    var travelDistance = 0.0
    var velocity = 0.0
    var gait = 0.0
    var total = 0.0
    var flightPhase = 0.0
    var jumpHeight = 0.0
    var weights: [Activity:Double] = [.idle:1]
    private var randomState: UInt64
    private var wasResting = false
    private var arrivalActivity: Activity?
    private var arrivalFacing: Double?
    private var stillActivity: Activity?
    private var previousMovementScale = 1.0
    init(seed: UInt64 = 7919) { randomState = seed == 0 ? 7919 : seed }
    mutating func random() -> Double {
        randomState = randomState &* 6364136223846793005 &+ 1442695040888963407
        return Double(randomState >> 11) / 9007199254740992
    }
    func weight(_ activity: Activity) -> Double { weights[activity] ?? 0 }
    mutating func advance(_ delta: Double, animal: String, resting: Bool, reducedMotion: Bool = false, visible: Bool = true, movementScale: Double = 1) {
        guard visible else { return }
        let scale = movementScale.isFinite && movementScale > 0 ? movementScale : 1
        // Room coordinates are normalized. Keep speed relative to the animal's body
        // when the room resizes, without stretching idle, breathing or wing time.
        velocity *= scale / previousMovementScale
        previousMovementScale = scale
        let dt=min(0.1,max(0,delta.isFinite ? delta : 0))
        if reducedMotion {
            if let arrivalActivity, arrivalActivity != .look {
                place(at: destination, doing: arrivalActivity, facing: arrivalFacing)
            }
            if wasResting && !resting { stillActivity = nil }
            activity = resting ? .sleep : stillActivity ?? .idle
            weights = [activity: 1]; wasResting = resting; jumpHeight = 0; velocity = 0; arrivalActivity = nil
            return
        }
        if resting && !wasResting && arrivalActivity != .sleep { arrivalActivity=nil;transition(.sleep,duration:20) }
        if !resting && wasResting { arrivalActivity=nil;transition(.stretch,duration:2.4) }
        wasResting=resting;total+=dt;elapsed+=dt
        let response=1-exp(-dt*(activity == .sleep || weight(.sleep)>0.12 ? 2.8:7))
        for kind in Activity.allCases { weights[kind]=weight(kind)+((activity==kind ? 1.0:0)-weight(kind))*response }
        let jumpTarget = activity == .jump ? max(0, sin(min(1, elapsed / max(0.1, duration)) * Double.pi))
            : activity == .play ? max(0, sin(elapsed * Double.pi * 1.4)) * 0.65 : 0
        jumpHeight += (jumpTarget-jumpHeight)*(1-exp(-dt*10))
        let targetHeading=facing>0 ? 0.0:Double.pi
        heading += (targetHeading-heading)*(1-exp(-dt*9))
        let distance=destination-x
        let stroll = (animal == "Cow" ? 0.10 : animal == "Rabbit" ? 0.20 : 0.14) * scale
        let visiting = arrivalActivity != nil && arrivalActivity != .look
        let speed = visiting ? min(stroll * 7.5, max(stroll * 2.6, abs(distance) / 2.3)) : stroll
        let travelDirection = distance >= 0 ? 1.0 : -1.0
        // Travel facing the destination, then turn at low speed for a short
        // final placement. A companion across the room needn't walk backwards.
        let liningUp = arrivalActivity != nil && abs(distance) < 0.08 * scale
        let desiredFacing = liningUp ? arrivalFacing ?? travelDirection : travelDirection
        let walking = activity == .walk && (!resting || arrivalActivity == .sleep)
        // Brake before reversing; never squash the entire animal through a turn.
        let reversing=walking && desiredFacing != facing
        if reversing && abs(velocity)<0.002 * scale {facing=desiredFacing}
        let brakingDistance = max(0.055 * scale, speed / 4)
        let targetVelocity=walking && desiredFacing==facing ? travelDirection*speed*min(1,abs(distance)/brakingDistance)*weight(.walk):0
        let responseRate = walking && abs(targetVelocity) < abs(velocity) ? 16.0 : 8.0
        velocity += (targetVelocity-velocity)*(1-exp(-dt*responseRate))
        if abs(velocity)<0.00005 * scale {velocity=0}
        let priorX=x
        x += velocity * dt
        if walking && abs(destination - x)<0.003 * scale && abs(velocity)<0.005 * scale && (arrivalFacing == nil || arrivalFacing == facing) {
            x = destination
            velocity = 0
            let arrival = arrivalActivity ?? .look
            arrivalActivity = nil
            transition(arrival,duration:1.3+random()*2.5)
            if arrival == .feed || arrival == .sip || arrival == .play || arrival == .groom { stillActivity = arrival }
        }
        let stride=animal=="Cow" ? 0.10:animal=="Rabbit" ? 0.12:0.096
        // Integrate wing phase: multiplying total time by a changing speed skips poses.
        flightPhase += dt * (6 + min(1, abs(velocity) / speed) * 3)
        travelDistance += abs(x-priorX)
        gait += abs(x-priorX)/(stride * scale)*2 * .pi
        x=min(0.88,max(0.12,x))
        // A spacious room can take longer than 20 seconds to cross. Finish walking
        // to the requested snack/toy before choosing an unrelated idle activity.
        if !resting && activity != .walk && elapsed>=duration { choose(animal) }
    }
    private mutating func transition(_ next:Activity,duration:Double) {
        stillActivity = nil
        if next != .walk { arrivalFacing = nil }
        previousActivity=activity;activity=next;elapsed=0;self.duration=duration
    }
    private mutating func choose(_ animal:String) {
        arrivalActivity = nil
        let roll=random()
        let next:Activity
        if roll<0.36 { next = .walk }
        else if roll<0.52 { next = .idle }
        else if roll<0.64 { next = .look }
        else if roll<0.75 { next = animal=="Cow" ? .look:.groom }
        else if roll<0.84 { next = .stretch }
        else if roll<0.88 { next = .play }
        else if roll<0.94 { next = animal=="Cow" ? .play:.jump }
        else { next = .sleep }
        transition(next,duration:next == .sleep ? 7+random()*11:2+random()*4)
        if next == .walk {
            destination=0.12+random()*0.76
            if abs(destination-x)<0.18 { destination=x<0.5 ? 0.83:0.17 }
            duration=20
        }
    }
    mutating func play() { if !wasResting { arrivalActivity=nil;transition(.play,duration:3.2) } }
    /// A room click sets a destination; normal acceleration and braking still own the movement.
    mutating func move(to destination: Double, then activity: Activity = .look, facingAtStation: Double? = nil) {
        guard (!wasResting || activity == .sleep), destination.isFinite else { return }
        self.destination = min(0.88, max(0.12, destination))
        arrivalActivity = activity
        arrivalFacing = facingAtStation
        transition(.walk, duration: 20)
    }
    /// Room resizing can move a bowl relative to a body-width lane. Keep the
    /// current phase and choose the closest feasible side of the same bowl.
    mutating func alignStation(at destination: Double, facing: Double) {
        self.destination = destination
        arrivalFacing = facing
        if activity != .walk { x = destination; self.facing = facing }
    }
    /// With Reduce Motion, care still reaches the chosen station in a single update.
    mutating func place(at destination: Double, doing activity: Activity, facing: Double? = nil) {
        guard destination.isFinite else { return }
        x = min(0.88, max(0.12, destination)); self.destination = x
        arrivalActivity = nil
        if let facing { self.facing = facing }
        velocity = 0; jumpHeight = 0; weights = [activity: 1]
        transition(activity, duration: 3)
        stillActivity = activity
    }
    var jump:Double { jumpHeight }
    var sleeping:Bool { activity == .sleep }
}
