// Muted engine test for an Auto handoff (the app's AutoDJ): the incoming track planned four
// phrases before the outgoing one ends, lanes moved by `AutoBlend` (a short span, to keep the
// test quick), the bass flicked onto a downbeat, and the handoff finishing by itself.
//
// Needs two tracks in ~/Music/serenity. Run with scripts/auto_test.sh (builds first).
import Foundation
import TJCore

let mix = MixEngine()
mix.engine.mainMixerNode.outputVolume = 0
try! mix.start()
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

let M = NSHomeDirectory() + "/Music/serenity/"
var loaded = 0
mix.load(url: URL(fileURLWithPath: M + "HUGEL/Movin' to the Sun (2026)/HUGEL - Movin' to the Sun - 01 - Movin' to the Sun.mp3"), into: 0) { r in
    if case .failure(let e) = r { print("load A failed: \(e)"); exit(2) }; loaded += 1 }
mix.load(url: URL(fileURLWithPath: M + "CamelPhat/Cola (2017)/CamelPhat - Cola - 01 - Cola.mp3"), into: 1) { r in
    if case .failure(let e) = r { print("load B failed: \(e)"); exit(2) }; loaded += 1 }
while loaded < 2 { wait(0.1) }

var failures = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)\(detail.isEmpty ? "" : "  (\(detail))")")
}
func tick(_ seconds: Double) {
    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds {
        mix.syncTick(interval: 1.0 / 30)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 30))
    }
}

print("AutoBlend schedule")
let full = AutoBlend(entry: 256, trackEnd: 400)
check("three phrases when there's room", full.span == 96)
check("highs start at the entry, done two thirds in", full.progress(.high, at: 256) == 0 && full.progress(.high, at: 320) == 1)
check("mids start a third in, done at the end", full.progress(.mid, at: 288) == 0 && full.progress(.mid, at: 352) == 1)
check("bass swaps on the downbeat where the mids arrive", full.bassSwapBeat == 352 && full.progress(.mid, at: 352) == 1)
check("mids nearly over when the bass is flicked", full.progress(.mid, at: full.flickAt)! > 0.95)
let late = AutoBlend(entry: 256, trackEnd: 300)
check("shorter when the old track is nearly over", late.span == 36, "span \(late.span)")
check("never under four bars", AutoBlend(entry: 256, trackEnd: 262).span == 16)

print("an Auto handoff, muted")
let A = mix.decks[0], end = A.grid!.beat(atSeconds: A.grid!.duration)
let entry = mix.suggestedEntry!
check("planned four phrases before the end, on a phrase line",
      entry == floor((end - 128) / 32) * 32, String(format: "entry %.0f, end %.1f", entry, end))
mix.seek(deck: 0, toBeat: entry - 6)
mix.play(deck: 0)
mix.planIncoming(atBeat: entry)
check("the plan holds", mix.plannedEntry == entry)

// A short blend, so the test takes seconds: the same moves as Auto, scaled down.
let plan = AutoBlend(entry: entry, trackEnd: end, maxSpan: 24)
var flicked = false, flickLanded: Double?, finishedAt: Double?
let t0 = Date()
while Date().timeIntervalSince(t0) < 40, finishedAt == nil {
    tick(1.0 / 30)
    guard let ob = mix.outgoing == 0 ? A.currentBeat() : nil else {
        if mix.outgoing == 1 { finishedAt = mix.decks[1].currentBeat() }
        continue
    }
    if mix.decks[1].isPlaying, ob >= plan.entry {
        for band in [Band.high, .mid] { mix.setLane(band, plan.progress(band, at: ob)!) }
        if !flicked, ob >= plan.flickAt { mix.flick(.low, to: 1); flicked = true }
    }
    // The lane catches up as the bar is heard, so compare with the heard beat, not the render position.
    if flickLanded == nil, (mix.lanes[.low] ?? 0) > 0.5 { flickLanded = A.heardBeat() ?? ob }
}
check("the incoming track started on the plan", mix.incomingStartBeat == nil || mix.incomingStartBeat == entry)
if let f = flickLanded {
    check("the bass swapped on the downbeat", abs(f - plan.bassSwapBeat) < 0.25,
          String(format: "landed at beat %.2f, bar line %.0f", f, plan.bassSwapBeat))
} else { check("the bass swapped", false) }
check("the handoff finished by itself: B is the outgoing deck", mix.outgoing == 1 && !A.isPlaying && mix.decks[1].isPlaying)
check("all lanes on B", Band.allCases.allSatisfy { (mix.lanes[$0] ?? 0) == 1 })

// MARK: Tempo after a handoff: no stacking

print("tempo after the handoff")
let B = mix.decks[1], ratio = A.grid!.bpm / B.grid!.bpm
check("the new outgoing deck plays at the clean synced tempo (the phase lock's correction dropped)",
      abs(Double(B.playRate) - ratio) < 1e-5, String(format: "rate %.5f, ratio %.5f", B.playRate, ratio))
mix.glideTempo(deck: 1, toRate: 1, overBeats: 8)
check("a glide is under way, to its own tempo", mix.glideTarget(deck: 1) == 1)
var steps: [Float] = [B.playRate]
let g0 = Date()
while Date().timeIntervalSince(g0) < 8, mix.glideTarget(deck: 1) != nil { tick(1.0 / 30); steps.append(B.playRate) }
let biggest = zip(steps, steps.dropFirst()).map { abs($1 - $0) }.max() ?? 1
check("it glides back to its own tempo over the beats asked", B.playRate == 1 && Date().timeIntervalSince(g0) > 3,
      String(format: "%.1f s, %.2f BPM", Date().timeIntervalSince(g0), B.playingBPM ?? 0))
check("in steps too small to hear (under 0.1% each)", biggest < 0.001, String(format: "largest step %.5f", biggest))
mix.glideTempo(deck: 1, toRate: 1.02, overBeats: 8)
tick(0.5)
mix.seek(deck: 0, toBeat: 0)
mix.play(deck: 0)   // a blend: the glide must hold, or the synced deck would follow it around
tick(0.3)
let held = B.playRate
tick(1.0)
check("the glide holds while the other deck plays", B.playRate == held && mix.glideTarget(deck: 1) == 1.02, String(format: "rate %.4f", B.playRate))
mix.stop(deck: 0)
tick(1.0)
check("and carries on when it plays alone again", B.playRate > held, String(format: "%.4f → %.4f", held, B.playRate))
mix.cancelTempoGlide()

// MARK: Level trim

print("level trim")
let before = B.bandGain(.mid)
mix.setTrim(deck: 1, dB: -6)
check("a -6 dB trim halves the deck's band gains", abs(B.bandGain(.mid) / before - 0.501) < 0.01, String(format: "%.3f → %.3f", before, B.bandGain(.mid)))
check("and reads back", abs(mix.trimDB(deck: 1) + 6) < 0.01)
mix.setTrim(deck: 1, dB: 0)

// MARK: Echo cut

print("an echo cut, muted")
let ob0 = B.currentBeat()!
let S = ceil(ob0 / 4) * 4 + 8
mix.seek(deck: 0, toBeat: 32)
mix.setTrim(deck: 0, dB: 3)
mix.planIncoming(atBeat: S, notBefore: ob0 + 2)
check("planned on a bar line, not a 32-beat phrase line", mix.plannedEntry == S, "plan \(String(describing: mix.plannedEntry)), wanted \(S)")
let cutPlan = AutoBlend(entry: S, span: 0, style: .echoCut)
var cutDone = false, echoSeen = false
let c0 = Date()
while Date().timeIntervalSince(c0) < 20, mix.outgoing == 1 {
    tick(1.0 / 30)
    guard let ob = B.currentBeat() else { continue }
    if !cutDone, A.isPlaying, ob >= cutPlan.flickAt {
        for band in cutPlan.flicked { mix.flick(band, to: 0) }
        mix.echoOut(deck: 1, every: 4)
        echoSeen = B.echoSendGain > 0
        cutDone = true
    }
}
tick(0.3)
check("the echo came on for the old track's last beat", echoSeen)
check("the new track took over: A is the outgoing deck, B stopped", mix.outgoing == 0 && A.isPlaying && !B.isPlaying)
check("the old track stopped on the cut's bar line", abs((B.pausedBeat ?? 0) - S) < 1.01, String(format: "paused at %.2f, bar %.0f", B.pausedBeat ?? -1, S))
check("every lane on A", Band.allCases.allSatisfy { (mix.lanes[$0] ?? 1) == 0 })
check("A kept its trim through the swap", abs(mix.trimDB(deck: 0) - 3) < 0.01)
var reloaded = false
mix.load(url: URL(fileURLWithPath: M + "CamelPhat/Cola (2017)/CamelPhat - Cola - 01 - Cola.mp3"), into: 0) { _ in reloaded = true }
while !reloaded { wait(0.1) }
check("loading a track puts the trim back to 0 dB", abs(mix.trimDB(deck: 0)) < 0.01)

// MARK: A planned transition, end to end (what AutoDJ does, without the app)

print("a planned transition between real tracks, muted")
var loadedB = false
mix.load(url: URL(fileURLWithPath: M + "HUGEL/Movin' to the Sun (2026)/HUGEL - Movin' to the Sun - 02 - Movin' to the Sun (Extended Mix).mp3"), into: 1) { r in
    if case .failure(let e) = r { print("load failed: \(e)"); exit(2) }; loadedB = true }
while !loadedB { wait(0.1) }
let P = mix.decks[0], N = mix.decks[1]
let sP = TrackStructure(waveform: P.waveform!, grid: P.grid!), sN = TrackStructure(waveform: N.waveform!, grid: N.grid!)
let fileEnd = P.grid!.beat(atSeconds: P.grid!.duration)
let tp = AutoTransition.plan(out: sP, fileEnd: fileEnd, inc: sN, earliest: 100, keyClash: false)
print("  plan: \(tp.style.rawValue) from beat \(tp.entry), new track from its beat \(tp.cue), swap \(tp.swapBeat). \(tp.reason)")
check("the plan sits on the playing track's phrase lines, before its music ends",
      sP.isPhraseLine(tp.entry) && tp.swapBeat <= sP.musicEnd - 8)
mix.seek(deck: 1, toBeat: tp.cue)
mix.seek(deck: 0, toBeat: tp.entry - 6)
mix.play(deck: 0)
tick(0.2)
mix.planIncoming(atBeat: tp.entry, notBefore: (P.currentBeat() ?? 0) + 2)
check("the engine takes the plan", mix.plannedEntry == tp.entry)
let pb = tp.blend, toB = mix.laneEnd(forDeck: 1)
var pFlicked = false, bassAt: Double?, newFrom: Double?
let p0 = Date()
while Date().timeIntervalSince(p0) < pb.span * 0.6 + 20, mix.outgoing == 0 {
    tick(1.0 / 30)
    guard let ob = P.currentBeat() else { continue }
    if N.isPlaying, newFrom == nil { newFrom = N.startedFromBeat }
    if N.isPlaying, ob >= pb.entry {
        for band in Band.allCases { if let p = pb.progress(band, at: ob) { mix.setLane(band, p * toB + (1 - p) * (1 - toB)) } }
    }
    if N.isPlaying, !pFlicked, ob >= pb.flickAt { for band in pb.flicked { mix.flick(band, to: toB) }; pFlicked = true }
    if bassAt == nil, abs((mix.lanes[.low] ?? 0) - toB) < 0.5 { bassAt = P.heardBeat() ?? ob }
}
check("the new track started from its cue", newFrom == tp.cue, "from \(String(describing: newFrom))")
if let b = bassAt { check("the bass swapped on the planned line", abs(b - pb.bassSwapBeat) < 0.25, String(format: "%.2f vs %.0f", b, pb.bassSwapBeat)) }
else { check("the bass swapped", false) }
check("the handoff finished: the new track plays on its own", mix.outgoing == 1 && N.isPlaying && !P.isPlaying)

// A start scheduled a phrase ahead lands on the beat, with the new track running at another rate.
// (In the app, without `Deck.play` scaling the lead by the rate it came in a quarter of a beat early
// per 1% of tempo difference; this muted engine doesn't show that, so it was measured in the app.)
print("a start a phrase ahead, at another tempo")
mix.seek(deck: 0, toBeat: 0)
// Cued just after a phrase line, so it starts the best part of a phrase later.
let w0 = Date()
while Date().timeIntervalSince(w0) < 20, let b = mix.decks[1].currentBeat(), (b.truncatingRemainder(dividingBy: 32) < 1 || b.truncatingRemainder(dividingBy: 32) > 3) { tick(1.0 / 30) }
let cuedFrom = mix.decks[1].currentBeat() ?? 0
mix.cueIncoming(every: 32)
let cueAt = mix.incomingStartBeat ?? 0
var startErr: Double?
let q0 = Date()
while Date().timeIntervalSince(q0) < 20, startErr == nil {
    tick(1.0 / 30)
    if let b = mix.decks[1].currentBeat(), b > cueAt + 0.3, mix.decks[0].isPlaying { startErr = mix.phaseError }
}
check("on the beat when it starts", startErr.map { abs($0) < 0.05 } ?? false,
      String(format: "%.3f beats out at a rate of %.4f, %.1f beats after the cue", startErr ?? .nan, mix.decks[0].playRate, cueAt - cuedFrom))

mix.stopAll()
print(failures == 0 ? "\nall ok" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
