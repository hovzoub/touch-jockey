// Muted engine test for changing your mind mid-transition, and for what the transport promises:
//
//  1. Pausing the incoming deck before a handoff finishes leaves the outgoing deck playing.
//  2. Back to A right after a snapped Flick: the gains still agree with the lanes after the bar.
//  3. Two loads on one deck: the later choice wins, even when the earlier one finishes last.
//  4. Mixer → handoff with both faders down: the level carries over (no jump), then glides up.
//  5. A track that has played to its end reports so, and PLAY starts it again.
//  6. Next bar with SYNC off: the incoming deck keeps its own tempo.
//
// Generates its own click tracks (120 and 126 BPM), so it needs no music library.
// Run with scripts/interrupt_test.sh (builds first).
import AVFoundation
import Foundation
import TJCore

func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
var failures = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)\(detail.isEmpty ? "" : "  (\(detail))")")
}

// MARK: Click tracks

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tj-interrupt-\(getpid())")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }

/// A kick-like click on every beat (louder on the bar), `seconds` long, at `bpm`.
func clickTrack(_ name: String, bpm: Double, seconds: Double) -> URL {
    let url = dir.appendingPathComponent("\(name).caf")
    let sr = 44_100.0
    let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
    let file = try! AVAudioFile(forWriting: url, settings: fmt.settings)
    let n = AVAudioFrameCount(seconds * sr)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
    buf.frameLength = n
    let spb = 60 / bpm, lead = 0.5
    for i in 0..<Int(n) {
        let t = Double(i) / sr - lead
        var v = 0.0
        if t >= 0 {
            let k = Int(t / spb), dt = t - Double(k) * spb
            let amp = k % 4 == 0 ? 0.9 : 0.6
            v = amp * exp(-dt * 30) * sin(2 * .pi * 60 * dt)          // the kick
              + 0.15 * exp(-dt * 200) * sin(2 * .pi * 3_000 * dt)     // a tick on top
        }
        buf.floatChannelData![0][i] = Float(v); buf.floatChannelData![1][i] = Float(v)
    }
    try! file.write(from: buf)
    return url
}

let a120 = clickTrack("a120", bpm: 120, seconds: 150)
let b126 = clickTrack("b126", bpm: 126, seconds: 150)
let short = clickTrack("short120", bpm: 120, seconds: 14)
let long = clickTrack("long120", bpm: 120, seconds: 200)

let mix = MixEngine()
mix.engine.mainMixerNode.outputVolume = 0
try! mix.start()
let A = mix.decks[0], B = mix.decks[1]

func load(_ url: URL, _ deck: Int) {
    var done = false
    mix.load(url: url, into: deck) { r in
        if case .failure(let e) = r { print("load failed: \(e)"); exit(2) }
        done = true
    }
    while !done { wait(0.05) }
}
func tick(_ seconds: Double) {
    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds {
        mix.syncTick(interval: 1.0 / 30)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 30))
    }
}
/// Starts with A outgoing, playing from its cue point, everything else reset.
func freshStart() {
    mix.stopAll()
    mix.setLadder(SkillLadder())
    if mix.outgoing != 0 { mix.swapRoles() }
    mix.setSync(true)
    mix.play(deck: 0)
    tick(0.4)
}
/// Waits until the outgoing deck is `at` beats into a bar (0..<4), so a test lands mid-bar.
func waitForBarPosition(_ at: Double) {
    for _ in 0..<400 {
        if let b = mix.outgoingBeat(), abs(b.truncatingRemainder(dividingBy: 4) - at) < 0.1 { return }
        tick(0.01)
    }
}

load(a120, 0); load(b126, 1)
print("click tracks: A \(String(format: "%.2f", A.grid!.bpm)) BPM, B \(String(format: "%.2f", B.grid!.bpm)) BPM")

// MARK: 1. Pause the incoming deck before the handoff finishes

print("\n1. every lane on B, then pause B before the bar")
freshStart()
mix.play(deck: 1)                 // joins on A's next beat, synced
tick(0.8)
check("both decks play", A.isPlaying && B.isPlaying)
waitForBarPosition(1)
for b in Band.allCases { mix.setLane(b, 1) }   // the finish is now queued for the next bar
mix.pause(deck: 1)
tick(2.6)                         // past the bar (2 s at 120 BPM)
check("A still plays", A.isPlaying)
check("A is still the outgoing deck", mix.outgoing == 0)
check("lanes back on A", Band.allCases.allSatisfy { (mix.lanes[$0] ?? -1) == 0 },
      Band.allCases.map { String(format: "%.2f", mix.lanes[$0] ?? -1) }.joined(separator: " "))
check("A heard in full", Band.allCases.allSatisfy { abs(A.bandGain($0) - 1) < 0.001 })
check("no score for the dropped handoff", !mix.coach.active)

// MARK: 2. Back to A right after a snapped flick

print("\n2. flick LOW to B, then Back to A before it lands")
freshStart()
mix.play(deck: 1)
tick(0.8)
waitForBarPosition(1)
mix.flick(.low, to: 1)
mix.backToStable()
tick(2.6)
check("LOW lane on A", mix.lanes[.low] == 0)
check("LOW gains agree: A full, B silent", abs(A.bandGain(.low) - 1) < 0.001 && B.bandGain(.low) < 0.001,
      String(format: "A %.3f, B %.3f", A.bandGain(.low), B.bandGain(.low)))

// MARK: 3. Two loads on the same deck

print("\n3. a slow load, then a quick one, on deck B")
mix.stopAll()
load(short, 1)                    // analysed once, so the next load of it is quick
var results: [String] = []
mix.load(url: long, into: 1) { r in results.append("long " + (try? r.get()).map { _ in "loaded" }.debugDescription) }
mix.load(url: short, into: 1) { r in results.append("short " + (try? r.get()).map { _ in "loaded" }.debugDescription) }
let t3 = Date()
while results.count < 2, Date().timeIntervalSince(t3) < 30 { wait(0.05) }
check("both loads answered", results.count == 2, results.joined(separator: ", "))
check("deck B holds the later choice (14 s)", abs((B.grid?.duration ?? 0) - 14) < 0.5,
      String(format: "%.1f s", B.grid?.duration ?? 0))
load(b126, 1)

// MARK: 4. Mixer → handoff with both faders down

print("\n4. both faders down at the mixer level, then switch to handoff")
freshStart()
var mixer = SkillLadder(); mixer.set(.mixer)
mix.setLadder(mixer)
mix.play(deck: 1)
tick(0.8)
mix.setVolume(deck: 0, 0); mix.setVolume(deck: 1, 0)
let heardA = { A.outputGain * A.bandGain(.low) }, heardB = { B.outputGain * B.bandGain(.low) }
check("silent at the mixer", heardA() < 0.001 && heardB() < 0.001)
var handoff = SkillLadder(); handoff.set(.handoff)
mix.setLadder(handoff)
check("still silent right after the switch", heardA() < 0.001 && heardB() < 0.001,
      String(format: "A low %.3f, B low %.3f", heardA(), heardB()))
tick(0.5)
check("still quiet half a second on (a glide, not a jump)", heardA() < 0.5, String(format: "A low %.3f", heardA()))
tick(3)
check("up to full level after the glide", abs(heardA() - 1) < 0.001, String(format: "A low %.3f", heardA()))
// A partial fade: A alone at half fader (−12 dB) carries over at that level.
freshStart()
mix.setLadder(mixer)
mix.setVolume(deck: 0, 0.5)
let before = A.outputGain * A.bandGain(.mid)
mix.setLadder(handoff)
let after = A.outputGain * A.bandGain(.mid)
check("half fader carries over", abs(after - before) < 0.01, String(format: "%.3f → %.3f", before, after))

// MARK: 5. A track that plays to its end

print("\n5. play a short track to its end")
mix.stopAll()
load(short, 0)
if mix.outgoing != 0 { mix.swapRoles() }
let endBeat = A.grid!.beat(atSeconds: A.grid!.duration)
mix.seek(deck: 0, toBeat: endBeat - 1.5)
mix.play(deck: 0)
tick(2.5)
check("the engine knows it ended", A.hasEnded, String(format: "beat %.2f of %.2f", A.currentBeat() ?? -1, endBeat))
mix.play(deck: 0)
tick(0.3)
check("PLAY starts it again from the cue point", A.isPlaying && !A.hasEnded && (A.currentBeat() ?? 99) < 2,
      String(format: "beat %.2f", A.currentBeat() ?? -1))
mix.stopAll()
load(a120, 0)

// MARK: 6. Next bar with SYNC off

print("\n6. Next bar with SYNC off")
freshStart()
mix.setSync(false)
mix.cueIncoming(every: 4)
tick(2.5)
check("B plays", B.isPlaying)
check("B keeps its own tempo", abs((B.playingBPM ?? 0) - B.grid!.bpm) < 0.01,
      String(format: "%.2f BPM, natural %.2f", B.playingBPM ?? 0, B.grid!.bpm))
mix.setSync(true)

mix.stopAll()
print(failures == 0 ? "\nall passed" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
