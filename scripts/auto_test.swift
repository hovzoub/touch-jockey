// Muted engine test for an Auto handoff (the app's AutoDJ): the incoming track planned four
// phrases before the outgoing one ends, lanes moved by `AutoBlend` (a short span, to keep the
// test quick), the bass flicked onto a downbeat, and the handoff finishing by itself.
//
// scripts/verify.sh supplies generated tracks. Standalone runs can still use the original music.
import Foundation
import TJCore

let mix = MixEngine()
mix.engine.mainMixerNode.outputVolume = 0
try mix.start()
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

let fixtures = ProcessInfo.processInfo.environment["TJ_TEST_AUDIO"].map { URL(fileURLWithPath: $0) }
let M = NSHomeDirectory() + "/Music/serenity/"
var loaded = 0
let trackA = fixtures?.appendingPathComponent("long.wav")
    ?? URL(fileURLWithPath: M + "HUGEL/Movin' to the Sun (2026)/HUGEL - Movin' to the Sun - 01 - Movin' to the Sun.mp3")
mix.load(url: trackA, into: 0) { r in
    if case .failure(let e) = r { print("load A failed: \(e)"); exit(2) }; loaded += 1 }
let trackB = fixtures?.appendingPathComponent("second.wav")
    ?? URL(fileURLWithPath: M + "CamelPhat/Cola (2017)/CamelPhat - Cola - 01 - Cola.mp3")
mix.load(url: trackB, into: 1) { r in
    if case .failure(let e) = r { print("load B failed: \(e)"); exit(2) }; loaded += 1 }
let deadline = Date().addingTimeInterval(30)
while loaded < 2 && Date() < deadline { wait(0.1) }
guard loaded == 2 else { print("Timed out loading the test decks"); exit(2) }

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

mix.stopAll()
print(failures == 0 ? "\nall ok" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
