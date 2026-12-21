// TrackStructure, AutoTransition, AutoBlend styles, the energy arc and loudness: how Auto reads a
// track's shape and plans a transition from it (no audio playback).
// Part 1 builds made-up waveforms with a known shape. Part 2 plans transitions between made-up
// shapes. Part 3 reads real tracks from ~/Music/serenity (Levels, Cola, HUGEL) if they're there.
// Run with scripts/structure_test.sh (builds first).
import Foundation
import TJCore

var failures = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)\(detail.isEmpty ? "" : "  (\(detail))")")
}

struct Seeded: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
}

/// A made-up track at 125 BPM, `bars` long, 200 values a second: a kick on every beat throughout,
/// the bassline from bar `bassIn` to `bassOut`, hats, pads in the mids, a vocal (mids moving on
/// their own) in `vocalBars`, a fade over the last `fade` bars, and `lead` seconds before beat 0.
/// The sound changes every 8 bars from `phraseBar` on (so phrase lines are there).
func synth(bars: Int, bassIn: Int, bassOut: Int, phraseBar: Int = 0, vocalBars: Range<Int> = 0..<0,
           fade: Int = 0, silence: Int = 0, seed: UInt64 = 1, boomyKick: Bool = false) -> (Waveform, BeatGrid) {
    let rate = 200.0, bpm = 125.0, spb = 60 / bpm, lead = 0.5
    let total = bars + silence
    let n = Int((lead + Double(total * 4) * spb) * rate) + 10
    var full = [Float](repeating: 0, count: n), low = full, mid = full, high = full
    var rng = Seeded(s: seed)
    var vocalLevel = 0.5
    for i in 0..<n {
        let t = Double(i) / rate - lead
        guard t >= 0 else { continue }
        let beat = t / spb, bar = Int(beat / 4), ph = beat - floor(beat)
        guard bar < bars else { continue }
        let fadeGain = fade > 0 && bar >= bars - fade ? max(0, Double(bars - bar) / Double(fade + 1)) * 0.5 : 1
        // Sections change on phrase lines: a little more or less in each 8-bar block.
        let block = bar >= phraseBar ? (bar - phraseBar) / 8 : -1
        let lift = block < 0 ? 0.85 : [1.0, 0.7, 1.0, 0.75, 1.0, 0.8][block % 6]
        var l = 0.8 * exp(-ph / 0.08)                              // kick
        // A long, booming kick: its tail holds the low band up for most of the beat, then dies.
        if boomyKick { l += 0.6 * max(0, 1 - pow(ph / 0.93, 8)) }
        if bar >= bassIn && bar < bassOut && ph > 0.3 { l += boomyKick ? 0.15 : 0.55 }  // bassline between kicks
        let hats = 0.3 + 0.4 * exp(-((beat * 2) - floor(beat * 2)) / 0.05)
        var m = 0.35 * lift + 0.05 * exp(-ph / 0.1)
        if vocalBars.contains(bar) {
            if i % 20 == 0 { vocalLevel = Double.random(in: 0.1...0.9, using: &rng) }   // syllables, off the beat
            m += 0.8 * vocalLevel
        }
        let f = 0.5 * l + 0.4 * m + 0.2 * hats * lift
        full[i] = Float(min(1, f * fadeGain)); low[i] = Float(min(1, l * fadeGain))
        mid[i] = Float(min(1, m * fadeGain)); high[i] = Float(min(1, hats * lift * fadeGain))
    }
    let grid = BeatGrid(bpm: bpm, firstBeat: lead, duration: Double(n) / rate, confidence: 1)
    return (Waveform(levelsFull: full, low: low, mid: mid, high: high, rate: rate), grid)
}

print("1. Reading a track's shape (made-up tracks)")
let (w1, g1) = synth(bars: 160, bassIn: 16, bassOut: 144, fade: 0, silence: 4)
let s1 = TrackStructure(waveform: w1, grid: g1)
check("intro ends where the bassline arrives (bar 16 = beat 64)", s1.bassIn == 64 && s1.introEnd == 64, "bassIn \(s1.bassIn), introEnd \(s1.introEnd)")
check("outro starts where it leaves (bar 144 = beat 576)", s1.bassOut == 576 && s1.outroStart == 576, "bassOut \(s1.bassOut)")
check("music ends before the silence at the end of the file", s1.musicEnd == 640 && s1.totalBeats >= 652, "musicEnd \(s1.musicEnd), file \(s1.totalBeats)")
check("readable", s1.clear)
check("phrases from the first downbeat", s1.phraseOffset == 0, "offset \(s1.phraseOffset)")
// An extended mix's kick-only intro, with a kick whose tail fills most of the beat: the low band's
// average between the kicks looks like a bassline, but it dies away before the next kick.
let (wb, gb) = synth(bars: 160, bassIn: 16, bassOut: 144, boomyKick: true)
let sb = TrackStructure(waveform: wb, grid: gb)
check("a booming kick's tail isn't a bassline: intro still ends at beat 64", sb.bassIn == 64 && sb.introEnd == 64 && sb.outroStart == 576,
      "bassIn \(sb.bassIn), introEnd \(sb.introEnd), outro \(sb.outroStart)")
check("no vocal in an instrumental", s1.vocalShare(from: 0, to: s1.musicEnd) < 0.1, String(format: "%.2f", s1.vocalShare(from: 0, to: s1.musicEnd)))

let (w2, g2) = synth(bars: 160, bassIn: 18, bassOut: 146, phraseBar: 2, vocalBars: 50..<90, fade: 8)
let s2 = TrackStructure(waveform: w2, grid: g2)
check("phrases two bars in: offset 8 beats", s2.phraseOffset == 8, "offset \(s2.phraseOffset), confidence \(String(format: "%.2f", s2.phraseConfidence))")
check("intro snapped to that phrase line (beat 72)", s2.introEnd == 72, "introEnd \(s2.introEnd)")
check("a fade-out doesn't count as music", s2.musicEnd <= 640 - 8, "musicEnd \(s2.musicEnd)")
check("phrase line helpers follow the offset", s2.phraseLine(atOrBefore: 100) == 72 && s2.phraseLine(atOrAfter: 100) == 104 && s2.isPhraseLine(136))
let v2in = s2.vocalShare(from: 200, to: 360), v2out = s2.vocalShare(from: 400, to: 560)
check("vocal bars stand out (heuristic)", v2in > 0.6 && v2out < 0.2, String(format: "in the vocal %.2f, after %.2f", v2in, v2out))

let (w3, g3) = synth(bars: 100, bassIn: 0, bassOut: 100)
let s3 = TrackStructure(waveform: w3, grid: g3)
check("a radio edit: bass from bar 1, no intro or outro", s3.introEnd == 0 && s3.outroBeats <= 4, "intro \(s3.introEnd), outro \(s3.outroBeats)")
let (w4, g4) = synth(bars: 100, bassIn: 200, bassOut: 200)
check("no bassline at all: not readable", !TrackStructure(waveform: w4, grid: g4).clear)
check("energy: a groove scores above a kick-only track", s1.energy > TrackStructure(waveform: w4, grid: g4).energy,
      String(format: "%.2f vs %.2f", s1.energy, TrackStructure(waveform: w4, grid: g4).energy))

print("2. Blend styles (AutoBlend)")
let long = AutoBlend(entry: 256, span: 96, style: .long)
check("long: highs over the first two thirds, mids the last two, bass at the end",
      long.progress(.high, at: 320) == 1 && long.progress(.mid, at: 288) == 0 && long.bassSwapBeat == 352 && long.flicked == [.low])
let short = AutoBlend(entry: 256, span: 32, style: .short)
check("short: highs over the first half, mids over the second", short.progress(.high, at: 272) == 1 && short.progress(.mid, at: 272) == 0
      && short.progress(.mid, at: 288) == 1 && short.bassSwapBeat == 288)
let shortV = AutoBlend(entry: 256, span: 32, style: .short, midsWithBass: true)
check("short, mids with the bass: MID is flicked, not slid", shortV.progress(.mid, at: 280) == nil && Set(shortV.flicked) == [.mid, .low])
let cut = AutoBlend(entry: 288, span: 96, style: .echoCut)
check("echo cut: no span, everything flicked on the entry", cut.span == 0 && Set(cut.flicked) == Set(Band.allCases) && cut.bassSwapBeat == 288 && cut.flickAt == 287.25)
check("the old long blend is unchanged", AutoBlend(entry: 256, trackEnd: 400) == AutoBlend(entry: 256, span: 96, style: .long))

print("3. Planning a transition (AutoTransition)")
// Old: s1 (music ends 640, outro from 576). New: s1-like with a 64-beat intro.
var t = AutoTransition.plan(out: s1, fileEnd: s1.totalBeats, inc: s1, earliest: 100, keyClash: false)
check("long blend, bass swap on the last phrase line two bars before the music ends", t.style == .long && t.swapBeat == 608, "\(t.style.rawValue), swap \(t.swapBeat)")
check("the new bassline lands on the swap: cue + span = its intro end", t.cue + t.blend.span == s1.introEnd && t.entry == 608 - t.blend.span,
      "cue \(t.cue), span \(t.blend.span), entry \(t.entry)")
check("two phrases when the intro is two phrases long", t.blend.span == 64)
let longIntro = synth(bars: 160, bassIn: 32, bassOut: 144)
let sL = TrackStructure(waveform: longIntro.0, grid: longIntro.1)
t = AutoTransition.plan(out: s1, fileEnd: s1.totalBeats, inc: sL, earliest: 100, keyClash: false)
check("a long intro: three phrases, cued into the intro", t.blend.span == 96 && t.cue == 128 - 96, "span \(t.blend.span), cue \(t.cue)")
t = AutoTransition.plan(out: s1, fileEnd: s1.totalBeats, inc: s1, earliest: 560, keyClash: false)
check("little room left: one phrase", t.style == .short && t.blend.span == 32 && t.entry == 576, "\(t.style.rawValue) from \(t.entry)")
t = AutoTransition.plan(out: s1, fileEnd: s1.totalBeats, inc: s1, earliest: 100, keyClash: true)
check("clashing keys: echo cut on the swap line, new track one phrase before its bass", t.style == .echoCut && t.entry == 608 && t.cue == 32, "\(t.style.rawValue) at \(t.entry), cue \(t.cue)")
t = AutoTransition.plan(out: s3, fileEnd: s3.totalBeats, inc: s3, earliest: 100, keyClash: false)
check("two radio edits: echo cut", t.style == .echoCut, t.reason)
// A radio edit whose phrases start six bars in (beat 24), bass from bar 1: it's cued to its own
// phrase line, so its phrases meet the old track's on the entry and the swap.
let offsetEdit = synth(bars: 120, bassIn: 0, bassOut: 118, phraseBar: 6)
let sO = TrackStructure(waveform: offsetEdit.0, grid: offsetEdit.1)
t = AutoTransition.plan(out: s1, fileEnd: s1.totalBeats, inc: sO, earliest: 100, keyClash: false)
check("no intro, phrases from beat 24: cued to beat 24, on its phrase lines at the entry and the swap",
      sO.phraseOffset == 24 && t.cue == 24 && sO.isPhraseLine(t.cue + t.blend.span), "offset \(sO.phraseOffset), \(t.style.rawValue), cue \(t.cue), span \(t.blend.span)")
t = AutoTransition.plan(out: s1, fileEnd: s1.totalBeats, inc: s1, earliest: 620, keyClash: false)
check("too late for a phrase line: echo cut on the next bar", t.style == .echoCut && t.entry == 620, "at \(t.entry)")
let vocalOut = synth(bars: 160, bassIn: 16, bassOut: 144, vocalBars: 100..<160)
let vocalIn = synth(bars: 160, bassIn: 16, bassOut: 144, vocalBars: 0..<40, seed: 9)
let sVo = TrackStructure(waveform: vocalOut.0, grid: vocalOut.1), sVi = TrackStructure(waveform: vocalIn.0, grid: vocalIn.1)
t = AutoTransition.plan(out: sVo, fileEnd: sVo.totalBeats, inc: sVi, earliest: 100, keyClash: false)
check("two vocals over each other: one phrase, mids with the bass", t.style == .short && t.blend.midsWithBass && t.cue + 32 == sVi.introEnd, t.reason)
t = AutoTransition.plan(out: sVo, fileEnd: sVo.totalBeats, inc: s1, earliest: 100, keyClash: false)
check("one vocal only: a normal blend", t.style == .long && !t.blend.midsWithBass)
// Skip: a four-bar blend from the old track's next 4-bar line, the new bass on the swap.
t = AutoTransition.soon(out: s1, inc: s1, earliest: 101, keyClash: false)
check("skip: four bars from the next 4-bar line, new bassline on the swap",
      t.style == .short && t.entry == 112 && t.blend.span == 16 && t.swapBeat == 128 && t.cue + 16 == s1.introEnd,
      "\(t.style.rawValue) from \(t.entry), span \(t.blend.span), cue \(t.cue)")
t = AutoTransition.soon(out: s1, inc: s1, earliest: 101, keyClash: true)
check("skip, clashing keys: echo cut on the next bar", t.style == .echoCut && t.entry == 104 && t.cue == 32, "\(t.style.rawValue) at \(t.entry), cue \(t.cue)")
t = AutoTransition.soon(out: s1, inc: sO, earliest: 101, keyClash: false)
check("skip, new track without an intro: echo cut on the next bar", t.style == .echoCut && t.entry == 104, t.reason)
t = AutoTransition.soon(out: nil, inc: nil, earliest: 101, keyClash: false)
check("skip, no shape at all: four bars from bar 1", t.style == .short && t.entry == 112 && t.cue == 0)
t = AutoTransition.plan(out: nil, fileEnd: 700, inc: nil, earliest: 100, keyClash: false)
check("no shape at all: the old plan (four phrases before the file ends, from bar 1)",
      t.entry == floor((700 - 128) / 32) * 32 && t.cue == 0 && t.style == .long && !t.fromStructure, "entry \(t.entry)")

print("4. Energy arc and level matching")
let steady = AutoArc.steady.target(start: 0.5, current: 0.6, step: 3, drift: 1)
check("steady stays near what's playing", abs(steady.energy - 0.6) <= 0.05 && !steady.rising)
let b0 = AutoArc.build.target(start: 0.4, current: 0.4, step: 0), b8 = AutoArc.build.target(start: 0.4, current: 0.4, step: 8)
check("build asks for a little more every track", b0.energy > 0.4 && b0.rising && b8.energy > b0.energy, String(format: "%.2f, then %.2f", b0.energy, b8.energy))
check("build never asks for a leap", AutoArc.build.target(start: 0.2, current: 0.3, step: 20).energy <= 0.4 + 1e-9
      && AutoArc.build.target(start: 0.5, current: 0.78, step: 3).energy <= 0.8)
let waves = (0..<8).map { AutoArc.waves.target(start: 0.5, current: 0.5, step: $0).energy }
check("up and down rises and falls", (waves.max()! - waves.min()!) > 0.2 && waves.max()! <= 0.66)
check("level match: a quieter track is brought up", Loudness.matchingTrim(playing: -9, playingTrim: 0, incoming: -12) == 3)
check("level match: never more than ±6 dB", Loudness.matchingTrim(playing: -6, playingTrim: 2, incoming: -20) == 6
      && Loudness.matchingTrim(playing: -20, playingTrim: 0, incoming: -6) == -6)
check("level match: the playing track's own trim counts", Loudness.matchingTrim(playing: -10, playingTrim: -2, incoming: -10) == -2)

print("5. Real tracks (read only)")
let M = NSHomeDirectory() + "/Music/serenity/"
let real: [(String, String)] = [
    ("Levels (original)", "Avicii/Levels (2011)/Avicii - Levels - 02 - Levels (original version).mp3"),
    ("Cola", "CamelPhat/Cola (2017)/CamelPhat - Cola - 01 - Cola.mp3"),
    ("Movin' to the Sun (extended)", "HUGEL/Movin' to the Sun (2026)/HUGEL - Movin' to the Sun - 02 - Movin' to the Sun (Extended Mix).mp3"),
]
var shapes: [String: (TrackStructure, BeatGrid, URL)] = [:]
for (name, rel) in real {
    let url = URL(fileURLWithPath: M + rel)
    guard FileManager.default.fileExists(atPath: url.path), let a = try? AnalysisCache.analysis(for: url) else {
        print("  skip \(name): not on this Mac"); continue
    }
    let s = TrackStructure(waveform: a.waveform, grid: a.grid)
    shapes[name] = (s, a.grid, url)
    print(String(format: "  %@: %.1f BPM, phrase +%.0f (%.2f), intro %.0f, outro from %.0f, music ends %.0f of %.0f, energy %.2f, vocal %.0f%%%@",
                 name, a.grid.bpm, s.phraseOffset, s.phraseConfidence, s.introEnd, s.outroStart, s.musicEnd, s.totalBeats, s.energy,
                 s.vocalShare(from: 0, to: s.musicEnd) * 100, s.clear ? "" : ", unclear"))
}
if let (s, g, _) = shapes["Levels (original)"] {
    check("Levels: 126 BPM, the bassline in at bar 17 (beat 64)", abs(g.bpm - 126) < 0.1 && s.introEnd == 64, "intro \(s.introEnd)")
}
if let (s, _, _) = shapes["Movin' to the Sun (extended)"] {
    check("an extended mix: two phrases of intro and of outro", s.introEnd == 64 && s.outroBeats == 64, "intro \(s.introEnd), outro \(s.outroBeats)")
}
if let (a, ga, _) = shapes["Levels (original)"], let (b, _, _) = shapes["Movin' to the Sun (extended)"] {
    let t = AutoTransition.plan(out: a, fileEnd: ga.beat(atSeconds: ga.duration), inc: b, earliest: 200, keyClash: false)
    print("  Levels → Movin' to the Sun: \(t.style.rawValue) from beat \(t.entry), cue \(t.cue), swap \(t.swapBeat): \(t.reason)")
    check("the plan ends before Levels' music does, on a phrase line", t.swapBeat <= a.musicEnd - 8 && a.isPhraseLine(t.entry))
}
if let (s, g, url) = shapes["Levels (original)"] {
    let t0 = Date()
    let l = Loudness.measure(url: url, grid: g, structure: s)
    let ms = Date().timeIntervalSince(t0) * 1000
    check("loudness measured quickly", l != nil && ms < 2000, String(format: "%.1f dBFS in %.0f ms", l ?? .nan, ms))
    let inst = URL(fileURLWithPath: M + "Avicii/Levels (2011)/Avicii - Levels - 04 - Levels (instrumental version).mp3")
    if let ai = try? AnalysisCache.analysis(for: inst), let li = Loudness.measure(url: inst, grid: ai.grid, structure: TrackStructure(waveform: ai.waveform, grid: ai.grid)), let l {
        check("Levels and its instrumental measure within 2 dB", abs(li - l) < 2, String(format: "%.1f vs %.1f dBFS", l, li))
    } else { print("  skip Levels' instrumental: not on this Mac") }
}

print(failures == 0 ? "\nall ok" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
