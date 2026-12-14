import Foundation
import TJCore

let mix = MixEngine()
mix.engine.mainMixerNode.outputVolume = 0
try mix.start()
let root = URL(fileURLWithPath: CommandLine.arguments[1])

func wait(_ seconds: Double) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        mix.syncTick(interval: 0.02)
    }
}

func check(_ condition: Bool, _ label: String) {
    guard condition else { print("FAIL", label); exit(1) }
    print("ok", label)
}

var completed = 0
func load(_ name: String, _ index: Int, cancelled: Bool = false) {
    mix.load(url: root.appendingPathComponent(name + ".wav"), into: index) { result in
        switch result {
        case .success where !cancelled: break
        case .failure(is CancellationError) where cancelled: break
        default: print("unexpected load result", result); exit(1)
        }
        completed += 1
    }
}
func awaitLoads(_ count: Int) {
    for _ in 0..<500 where completed < count { wait(0.02) }
    check(completed == count, "all load callbacks delivered")
}
let a = mix.decks[0], b = mix.decks[1]
load("long", 0, cancelled: true)
load("short", 0)
awaitLoads(2)
check(a.title == "short", "03 - latest request wins")
mix.play(deck: 0)
wait(0.4)
mix.flick(.low, to: 1)
mix.backToStable()
wait(2.2)
check(a.bandGain(.low) > 0.99 && b.bandGain(.low) < 0.01 && mix.lanes[.low] == 0,
      "02 - reset cancels scheduled audio and lane movement")
mix.stopAll()
mix.seek(deck: 0, toBeat: 100)
mix.play(deck: 0)
check(a.isPlaying, "short track started")
wait(1.4)
check(!a.isPlaying && a.currentBeat() == nil, "06 - ended deck stops")
load("long", 0)
load("second", 1)
awaitLoads(4)
mix.setSync(false)
mix.play(deck: 0)
wait(0.5)
mix.cueIncoming(every: 4)
check(b.isPlaying && abs((b.playingBPM ?? 0) - 126) < 0.1, "07 - timed launch respects SYNC off")
mix.setSync(true)
mix.parkForPractice()
let cue = a.cueBeat
mix.stopAll()
check(cue > 0 && a.cueBeat == cue && a.parkedBeat == 0, "08 - rewind preserves cue")
var reports = 0
mix.onHandoffReport = { _ in reports += 1 }
for _ in 0..<2 {
    let out = mix.outgoing, inc = mix.incoming
    mix.playAll()
    wait(0.5)
    for band in Band.allCases { mix.setLane(band, mix.laneEnd(forDeck: inc)) }
    mix.pause(deck: inc)
    wait(2.2)
    check(mix.outgoing == out && mix.decks[out].isPlaying && !mix.decks[inc].isPlaying &&
          Band.allCases.allSatisfy { mix.decks[out].bandGain($0) > 0.99 } && reports == 0,
          "01 - interrupted transition keeps deck \(out) audible without scoring")
    mix.stopAll()
    mix.swapRoles()
}
mix.playAll()
wait(0.5)
mix.setLevel(.mixer)
mix.setVolume(deck: 0, 0)
mix.setVolume(deck: 1, 0)
mix.setLevel(.handoff)
check(mix.decks.allSatisfy { d in Band.allCases.allSatisfy { d.outputGain * d.bandGain($0) == 0 } },
      "04 - mode change preserves mute")
mix.stopAll()
