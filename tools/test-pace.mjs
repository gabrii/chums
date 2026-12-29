// The watch's battery rules (app/ChumsWatch/Rig/Pace.swift), compiled for the Mac and run on made-up time: held or put
// down, how often the motion sensor is read, when a question may tap your wrist, how often the screen draws, and how
// many lines go to the event log. Needs Xcode's swiftc.
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'chums-pace-'))
fs.writeFileSync(path.join(dir, 'main.swift'), `
import Foundation
var failed = 0
func ok(_ good: Bool, _ what: String) { print((good ? "ok   " : "FAIL ") + what); if !good { failed += 1 } }

/// Plays samples through HeldSense at 50 a second and counts its changes of mind.
struct Held {
    var sense = HeldSense(), t = 1000.0, last: Bool?, changes = 0
    mutating func play(_ seconds: Double, z: (Double) -> Double, moving: Bool = true) {
        for i in 0..<Int(seconds * 50) {
            t += 0.02
            let h = sense.sample(rotation: moving ? 0.1 : 0, accel: 0, gravityZ: z(Double(i) * 0.02), at: t)
            if let l = last, l != h { changes += 1 }
            last = h
        }
    }
}
var h = Held()
h.play(2, z: { _ in -0.8 }); ok(h.last == true, "facing you and moving: held within 2 s")
h.play(60, z: { _ in -0.38 }); ok(h.last == true && h.changes <= 1, "a minute at the tilt between the two limits: still held, no flapping (\\(h.changes) changes)")
h = Held(); h.play(2, z: { _ in -0.8 }); let before = h.changes
h.play(60, z: { -0.375 + 0.2 * sin($0 * 20) }); ok(h.changes - before <= 20, "a minute shaking across both limits: at most one change per 3 s (\\(h.changes - before))")
h = Held(); h.play(2, z: { _ in -0.8 })
h.play(3, z: { _ in 0 }); ok(h.last == true, "3 s turned away: still held")
h.play(2, z: { _ in 0 }); ok(h.last == false, "5 s turned away: put down")
h.play(4, z: { _ in -0.8 }); ok(h.last == true, "facing you again: held")
h.play(11, z: { _ in -0.8 }, moving: false); ok(h.last == true, "11 s without moving: held")
h.play(3, z: { _ in -0.8 }, moving: false); ok(h.last == false, "14 s without moving, as on a table: put down")
h.sense.woke(); h.last = nil; h.play(1, z: { _ in -0.8 }); ok(h.last == true, "after the screen wakes, held is decided at once")

var m = MotionPace(), t = 5000.0, reads = 0
func rest(_ s: Double) { let end = t + s; while t < end { t += m.interval; reads += 1; _ = m.sample(rotation: 0.1, accel: 0.02, busy: false, at: t) } }
rest(10); ok(m.interval == MotionPace.slow, "only held: 10 reads a second")
reads = 0; rest(60); ok(reads <= 601, "a minute held: \\(reads) reads, not 3000")
t += m.interval; ok(m.sample(rotation: 0, accel: 0.5, busy: false, at: t) == MotionPace.quick, "moved quickly: 50 a second from the next read")
rest(3); ok(m.interval == MotionPace.slow, "still again for 3 s: back to 10")
t += 1; ok(m.sample(rotation: 0, accel: 0, busy: true, at: t) == MotionPace.quick, "a finger on the screen: 50")

/// The knocks a character makes (every 3.2 s while it may), as seconds since the question.
func knocks(_ n: Nag, from: Double, _ seconds: Double) -> [Double] {
    var out: [Double] = [], s = 0.0, next = 0.0
    while s < seconds { if n.knocks(at: from + s) { if s >= next { out.append(s); next = s + 3.2 } }; s += 0.1 }
    return out
}
var n = Nag(); n.waits(for: "main or dev?", at: 0)
let k = knocks(n, from: 0, 3600)
ok(k.filter { $0 < 600 }.count == 10 && k.filter { $0 < 600 }.allSatisfy { $0 < 30 }, "a question: 10 taps in its first 30 s, then none until 10 minutes")
ok(k.count == 60, "an hour unanswered: 60 taps (\\(k.count)), not 1125")
ok(k.contains { $0 >= 600 && $0 < 601 }, "it starts again at 10 minutes")
n.waits(for: "main or dev?", at: 100); ok(!n.knocks(at: 101), "the same question seen again doesn't start over")
n.waits(for: "ship it?", at: 200); ok(n.knocks(at: 201), "a new question does")
n.waits(for: nil, at: 210); n.waits(for: "ship it?", at: 300); ok(n.knocks(at: 301), "the same words after an answer are a new question")

ok(DrawPace.interval(playing: false, calm: true, resting: true) == 0.1, "at rest: 10 frames a second")
ok(DrawPace.interval(playing: false, calm: true, resting: false) == 0.05, "calm at work: 20")
ok(DrawPace.interval(playing: false, calm: false, resting: true) == 1.0 / 30, "something moving: 30")
ok(DrawPace.interval(playing: true, calm: true, resting: true) == nil, "played with: the screen's own rate")
for dt in [1.0 / 60, 1.0 / 30, 0.05, 0.1, 0.2] {
    let s = DrawPace.steps(dt)
    ok(abs(Double(s.count) * s.dt - dt) < 1e-9 && s.dt <= 1.0 / 30 + 1e-4, "a frame of \\(Int((dt * 1000).rounded())) ms: \\(s.count) steps, no time lost")
}
ok(DrawPace.steps(5).count == 1, "after 5 s with the screen off: one step")

var b = EventBudget(), sent = 0, skipped = 0
for i in 0..<9400 { if let left = b.take(at: Double(i) / 9400 * 60) { sent += 1; skipped += left } }
ok(sent <= 36, "9,400 lines in a minute: \\(sent) sent")
if let left = b.take(at: 100) { ok(skipped + left == 9400 - sent, "the next one says how many were left out") } else { ok(false, "a line goes out after a quiet spell") }
exit(failed == 0 ? 0 : 1)
`)
let code = 0
try {
  const bin = path.join(dir, 'pace')
  execFileSync('xcrun', ['swiftc', '-o', bin, path.join(ROOT, 'app/ChumsWatch/Rig/Pace.swift'), path.join(dir, 'main.swift')], { stdio: 'inherit' })
  execFileSync(bin, { stdio: 'inherit' })
  console.log('\nall passed')
} catch { console.log('\nfailed'); code = 1 }
fs.rmSync(dir, { recursive: true, force: true })
process.exit(code)
