// Muted engine test of the deck effects: the filter, the echo (and echo out), and the brake.
//
// Measures each deck's sound after its effects with a tap on `Deck.fxOut`'s output. Needs two
// tracks in ~/Music/serenity. Run with scripts/effects_test.sh (builds first).
import AVFoundation
import Foundation
import TJCore

let mix = MixEngine()
mix.engine.mainMixerNode.outputVolume = 0
try! mix.start()
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

let M = NSHomeDirectory() + "/Music/serenity/"
// The usual two tracks, or (the folder is only a cache of the music server) any two that are there.
var tracks = ["CamelPhat/Cola (2017)/CamelPhat - Cola - 01 - Cola.mp3",
              "HUGEL/Movin' to the Sun (2026)/HUGEL - Movin' to the Sun - 01 - Movin' to the Sun.mp3"].map { URL(fileURLWithPath: M + $0) }
if !tracks.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
    let all = FileManager.default.enumerator(at: URL(fileURLWithPath: M), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "mp3" } ?? []
    guard all.count >= 2 else { print("needs two tracks in ~/Music/serenity"); exit(2) }
    tracks = Array(all.prefix(2))
}
var loaded = 0
mix.load(url: tracks[0], into: 0) { r in
    if case .failure(let e) = r { print("load A failed: \(e)"); exit(2) }; loaded += 1 }
mix.load(url: tracks[1], into: 1) { r in
    if case .failure(let e) = r { print("load B failed: \(e)"); exit(2) }; loaded += 1 }
while loaded < 2 { wait(0.1) }

let A = mix.decks[0], B = mix.decks[1]
var failures = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)\(detail.isEmpty ? "" : "  (\(detail))")")
}

// RMS of deck A after its effects, over the last ~50 ms buffers.
final class Box { private var v: [Float] = []; private let l = NSLock()
    func withLock<R>(_ f: (inout [Float]) -> R) -> R { l.lock(); defer { l.unlock() }; return f(&v) } }
let level = Box()
A.effectsOutput.installTap(onBus: 0, bufferSize: 2048, format: nil) { buf, _ in
    guard let ch = buf.floatChannelData else { return }
    let n = Int(buf.frameLength); var sum: Float = 0
    for c in 0..<Int(buf.format.channelCount) { for k in 0..<n { sum += ch[c][k] * ch[c][k] } }
    let rms = sqrt(sum / Float(max(1, n * Int(buf.format.channelCount))))
    level.withLock { $0.append(rms); if $0.count > 400 { $0.removeFirst(200) } }
}
/// Average level over the next `s` seconds.
func measure(_ s: Double) -> Float {
    level.withLock { $0.removeAll() }
    wait(s)
    let v = level.withLock { $0 }
    return v.isEmpty ? 0 : v.reduce(0, +) / Float(v.count)
}
func db(_ x: Float, _ ref: Float) -> String { String(format: "%.1f dB", 20 * log10(max(x, 1e-9) / ref)) }

print("\n0. A fresh deck")
check("the echo is off and its send closed", !A.echoOn && A.echoSendGain == 0 && !B.echoOn && B.echoSendGain == 0,
      String(format: "send %.2f / %.2f", A.echoSendGain, B.echoSendGain))

print("\n1. Filter")
mix.seek(deck: 0, toBeat: 128)            // into the track, where it's full
mix.play(deck: 0)
wait(0.5)
let dry = measure(2)
check("deck A plays", A.isPlaying && dry > 0.01, String(format: "rms %.3f", dry))
mix.setFilter(deck: 0, 1)
let hp = measure(2)
check("high-pass at the top takes most of it away (< −6 dB)", hp < dry * 0.5, db(hp, dry))
mix.setFilter(deck: 0, -1)
let lp = measure(2)
check("low-pass at the bottom leaves less (< −3 dB)", lp < dry * 0.71, db(lp, dry))
mix.setFilter(deck: 0, 0.01)
check("near the centre it's bypassed", A.filterBypassed)
mix.setFilter(deck: 0, 0)
let back = measure(1.5)
check("centred, back to the dry level (±1.5 dB)", abs(20 * log10(back / dry)) < 1.5, db(back, dry))

print("\n2. Echo")
mix.setEchoBeats(deck: 0, 1)
mix.setEcho(deck: 0, true)
wait(0.3)
let beat = 60 / (A.playingBPM ?? 120)
check("repeat time is one beat at the playing tempo", abs(A.echoTime - beat) < 0.005,
      String(format: "%.3f s vs %.3f s", A.echoTime, beat))
mix.setEchoBeats(deck: 0, 0.5)
check("½ beat halves it", abs(A.echoTime - beat / 2) < 0.005)
mix.setEcho(deck: 0, false)
check("off: the send is closed", A.echoSendGain == 0 && !A.echoOn)

print("\n3. Echo out")
mix.setEchoBeats(deck: 0, 1)
let beforeOut = A.currentBeat() ?? 0
mix.echoOut(deck: 0)
check("echo comes on at once", A.echoOn && A.echoingOut)
wait(beat + 0.4)
check("the track stops within a beat", !A.isPlaying && !A.echoingOut,
      String(format: "paused at beat %.2f, pressed at %.2f", A.pausedBeat ?? -1, beforeOut))
// The player runs ahead of what's heard by the time-stretcher's delay; the stop is aimed at the heard beat.
let heardStop = (A.pausedBeat ?? 0) - A.soundDelay * Double(A.playRate) / (A.grid?.secondsPerBeat ?? 0.5)
check("it stopped on a beat as heard (±0.1)", abs(heardStop - heardStop.rounded()) < 0.1, String(format: "heard beat %.2f", heardStop))
let tail = measure(1.0)
check("the echoes ring on after it stops", tail > dry * 0.05, db(tail, dry))
wait(6)
let later = measure(1.0)
check("… and fade away", later < tail * 0.2, db(later, dry))

print("\n3b. A new track during an echo out")
mix.resetEffects()
mix.play(deck: 0)
wait(1)
mix.echoOut(deck: 0)
var reloaded = false
mix.load(url: tracks[0], into: 0) { _ in reloaded = true }
while !reloaded { wait(0.05) }
check("the echo out is dropped and the send follows the button", !A.echoingOut && !A.echoOn && A.echoSendGain == 0)
mix.seek(deck: 0, toBeat: 128)
mix.play(deck: 0)
wait(beat + 0.4)
check("the new track isn't stopped by it", A.isPlaying)
mix.stop(deck: 0)

print("\n4. Brake")
mix.resetEffects()
mix.play(deck: 0)
wait(1)
let r0 = A.playRate, bpm0 = A.playingBPM ?? 0
let from = A.currentBeat() ?? 0
mix.brake(deck: 0)
wait(0.3)
check("slowing: rate and pitch fall", A.braking && A.playRate < r0 && A.playPitch < 0,
      String(format: "rate %.2f, pitch %.0f cents", A.playRate, A.playPitch))
check("the tempo shown stays put while braking", A.playingBPM == bpm0)
wait(2 * beat)
check("stopped after two beats", !A.isPlaying && !A.braking)
let moved = (A.pausedBeat ?? 0) - from
check("it coasted about one beat (an even slow-down over two)", moved > 0.6 && moved < 1.6, String(format: "%.2f beats", moved))
check("rate, pitch and level restored", A.playRate == r0 && A.playPitch == 0 && A.sourceGain == 1)

print("\n5. Ending a track while the other plays")
mix.stopAll()
mix.play(deck: 0)
wait(0.5)
mix.cueIncoming(every: 4)
wait(4 * beat + 0.6)
check("both playing, A outgoing", A.isPlaying && B.isPlaying && mix.outgoing == 0)
mix.brake(deck: 0)
wait(2 * beat + 0.4)
check("brake on the outgoing deck: B is the master and gets every lane",
      !A.isPlaying && B.isPlaying && mix.outgoing == 1 && Band.allCases.allSatisfy { mix.lanes[$0] == 1 })
mix.stopAll()

print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
