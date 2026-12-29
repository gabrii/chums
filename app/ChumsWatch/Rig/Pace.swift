import Foundation

// When the watch spends battery and when it rests, as plain rules over time: no sensors and no screen in here, so
// tools/test-pace.mjs runs them on the Mac. Every time is in seconds, on whatever clock the caller uses.

/// Is the watch held and facing you, or put down? Held: it moves a little all the time (your hand is never still) and
/// its screen faces up toward you. It's quick to say held and slow to let go: a glance away isn't putting it down.
struct HeldSense {
    /// At least this long between two changes of mind.
    static let settle = 3.0
    private(set) var held: Bool?
    private var facing = false, turnedAt = -1e9, movedAt = -1e9, changedAt = -1e9

    /// One motion sample: rotation rate in rad/s, the watch's own acceleration in g, gravity's z (−1: screen up).
    mutating func sample(rotation: Double, accel: Double, gravityZ: Double, at now: Double) -> Bool {
        if rotation > 0.06 || accel > 0.03 { movedAt = now }
        // two limits, and between them it stays as it was: one limit for each question made both answers true in
        // between, and the watch changed its mind on every sample
        if !facing && gravityZ < -0.45 { facing = true; turnedAt = now }
        if facing && gravityZ > -0.3 { facing = false; turnedAt = now }
        let moving = now - movedAt < 12, since = now - turnedAt
        let want = held == true ? moving && (facing || since < 4) : moving && facing && since > 0.5
        guard let was = held else { held = want; return want }
        if want != was && now - changedAt >= Self.settle { held = want; changedAt = now }
        return held == true
    }
    /// The screen woke: decide afresh.
    mutating func woke() { held = nil; changedAt = -1e9 }
}

/// How often to read the motion sensor: 50 times a second while the watch is being moved about or played with, 10 when
/// it's only held or lying still. A shake or a throw starts slower than a tenth of a second, so it's still caught.
struct MotionPace {
    static let quick = 1.0 / 50, slow = 1.0 / 10
    private(set) var interval = quick
    private var quickUntil = -1e9
    /// The new interval when it changes, else nil. `busy`: a finger or a game on the screen needs it quick.
    mutating func sample(rotation: Double, accel: Double, busy: Bool, at now: Double) -> Double? {
        if quickUntil < 0 || busy || rotation > 0.5 || accel > 0.12 { quickUntil = now + 2 }
        let want = now < quickUntil ? Self.quick : Self.slow
        guard want != interval else { return nil }
        interval = want
        return want
    }
    mutating func reset() { self = MotionPace() }
}

/// When something that waits for your answer may knock (and tap your wrist): for the first half minute, then not for a
/// while, and the same again every 10 minutes until it's answered. The characters knock every 3.2 s while they may.
struct Nag {
    static let burst = 30.0, again = 600.0
    private(set) var asks: String?
    private var since = 0.0
    /// What waits for you now (a question's words, an approval's id), or nil. A new one starts over; the same one, seen
    /// again, doesn't.
    mutating func waits(for what: String?, at now: Double) {
        guard what != asks else { return }
        asks = what; since = now
    }
    /// It's in one of its half minutes. With nothing named (a preview, the demo) it always is.
    func knocks(at now: Double) -> Bool { asks == nil || (now - since).truncatingRemainder(dividingBy: Self.again) < Self.burst }
}

/// How long one frame stays on the watch's screen, in seconds; nil: the screen's own rate (60 a second). Drawing is
/// most of what the app costs while the screen is on, so it draws only as often as what's on it needs.
enum DrawPace {
    static let rest = 1.0 / 10, calm = 1.0 / 20, moving = 1.0 / 30
    /// `playing`: you're touching it, turning the crown or shaking it. `calm`: nothing in it moves fast. `resting`: it's
    /// idle, asleep or waiting for you.
    static func interval(playing: Bool, calm: Bool, resting: Bool) -> Double? {
        playing ? nil : !calm ? moving : resting ? rest : Self.calm
    }
    /// A frame's time in steps of 1/30 s at most: the characters' springs are made for that, and one long step would
    /// make them jump or run slow. Longer than a quarter second is a pause (the screen was off), not a frame: one step,
    /// which the rig cuts short.
    static func steps(_ dt: Double) -> (count: Int, dt: Double) {
        guard dt > 1.0 / 30, dt <= 0.25 else { return (1, dt) }
        let n = Int((dt * 30 - 0.001).rounded(.up))
        return (n, dt / Double(n))
    }
}

/// How many lines the watch may send to the hub's event log: 30 at once, then one every 10 s. Each is a request over
/// the network, so whatever goes wrong in the app, its log never costs the battery.
struct EventBudget {
    static let burst = 30.0, every = 10.0
    private var left = burst, at: Double?, skipped = 0
    /// nil: don't send this one. Else how many were left out since the last one sent.
    mutating func take(at now: Double) -> Int? {
        left = min(Self.burst, left + max(0, now - (at ?? now)) / Self.every); at = now
        guard left >= 1 else { skipped += 1; return nil }
        left -= 1
        defer { skipped = 0 }
        return skipped
    }
}
