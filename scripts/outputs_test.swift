// Muted engine test for speakers + headphones: the cue sends, the cue mix, and the router that
// puts the speaker mix on channels 1–2 and the headphone mix on the headphones' channels.
//
// Run with scripts/outputs_test.sh. Uses generated tracks, a private aggregate and
// a muted master. On a laptop prefer built-in speakers and a separate stereo pair.
import AVFoundation
import CoreAudio
import os
import TJCore

setbuf(stdout, nil)
print("init")
// Hide just the headphone UID for deterministic disconnect/reconnect checks.
// Routing, rendering and device selection still use the real Core Audio devices.
var hiddenUID: String?
let mix = MixEngine(outputDevices: { AudioOutputs.devices().filter { $0.uid != hiddenUID } })
print("engine made")
mix.engine.mainMixerNode.outputVolume = 0
try! mix.start()
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
var failures = 0
func check(_ label: String, _ cond: Bool) { print(cond ? "  ok   \(label)" : "  FAIL \(label)"); if !cond { failures += 1 } }

let devices = AudioOutputs.devices().filter { $0.channels >= 2 && !$0.name.contains("Multi-Output") }
let useAirPlay = ProcessInfo.processInfo.environment["TJ_TEST_AIRPLAY"] == "1"
func isAirPlay(_ d: AudioOutputs.Device) -> Bool {
    var prop = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0, size: UInt32 = 4
    return AudioObjectGetPropertyData(d.id, &prop, 0, nil, &size, &value) == noErr && value == kAudioDeviceTransportTypeAirPlay
}
let builtIn = devices.first { $0.uid == "BuiltInSpeakerDevice" || $0.name.contains("MacBook") }
let main = useAirPlay ? devices.first(where: isAirPlay) : (builtIn ?? devices.first { $0.id == AudioOutputs.defaultOutput() })
guard let spk = main,
      let hp = devices.first(where: { $0.id != spk.id && $0.name.contains("AirPods") })
        ?? (useAirPlay ? nil : devices.first(where: { $0.id != spk.id })) else {
    print(useAirPlay ? "skip: AirPlay and AirPods required" : "skip: two stereo outputs required")
    exit(0)
}
if useAirPlay { print("Muted AirPlay and AirPods test") }
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
func fail(_ reason: String) -> Never {
    print("FAIL", reason)
    try? FileManager.default.removeItem(at: root)
    exit(1)
}
defer { try? FileManager.default.removeItem(at: root) }
func makeTracks(in folder: URL) throws -> [URL] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let rate = 22050
    let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
    let count = rate * 4
    return try ["First Light", "Night Bus"].enumerated().map { index, title in
        let url = folder.appendingPathComponent(title + ".wav")
        guard let loop = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channels = loop.floatChannelData else { throw BeatAnalyzer.Failure.unreadable }
        loop.frameLength = loop.frameCapacity
        let notes = index == 0 ? [110.0, 165, 220, 165] : [220.0, 330, 275, 330]
        for i in 0..<count {
            let beat = i / (rate / 2)
            let t = Double(i % (rate / 2)) / Double(rate)
            let kick = 0.38 * exp(-19 * t) * sin(2 * .pi * (55 * t + 2 * (1 - exp(-36 * t))))
            let bass = 0.14 * sin(2 * .pi * notes[beat % 4] * t) * exp(-7 * t)
            let hat = t < 0.25 ? 0 : 0.05 * sin(2 * .pi * 4650 * t) * exp(-50 * (t - 0.25))
            let sample = Float((kick + bass + hat) * min(1, (0.5 - t) * 200))
            channels[0][i] = sample
            channels[1][i] = sample
        }
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: settings)
            for _ in 0..<46 { try file.write(from: loop) }
        }
        return url
    }
}
let tracks = try makeTracks(in: root)
var loaded = 0
for (i, track) in tracks.enumerated() {
    mix.load(url: track, into: i) { result in
        if case .success = result { loaded += 1 }
    }
}
for _ in 0..<100 where loaded < 2 { wait(0.1) }
guard loaded == 2 else { fail("practice tracks did not load") }

/// Capture full stereo pairs. A stopped graph or missing channel must fail even
/// tests that expect silence, and must never lead to an out-of-bounds read.
func levels(_ seconds: Double) -> [Float] {
    let peaks = OSAllocatedUnfairLock(initialState: [Float]())
    let node = mix.routerNode
    node.installTap(onBus: 0, bufferSize: 2048, format: nil) { buf, _ in
        guard let data = buf.floatChannelData else { return }
        for c in 0..<Int(buf.format.channelCount) {
            var maximum: Float = 0
            for i in 0..<Int(buf.frameLength) { maximum = max(maximum, abs(data[c][i])) }
            let value = maximum
            peaks.withLock { values in
                if values.count <= c { values.append(value) }
                else { values[c] = max(values[c], value) }
            }
        }
    }
    wait(seconds)
    node.removeTap(onBus: 0)
    let values = peaks.withLock { $0 }
    guard values.count >= spk.channels + 2 && mix.engine.isRunning else {
        fail("incomplete output \(values)")
    }
    return values
}

print("\n1. Headphones join the speakers")
check("setOutputs succeeds", mix.setOutputs(speakers: spk.uid, headphones: hp.uid))
mix.engine.mainMixerNode.outputVolume = 0
check("headphones active", mix.hasHeadphones)
let ch = Int(mix.hardwareFormat.channelCount)
let h = spk.channels
guard mix.hasHeadphones, mix.speakers?.id == spk.id else { fail(mix.outputIssue ?? "wrong output") }
print("   output channels: \(ch), headphones from channel \(h + 1)")
check("four or more channels", ch >= 4)
wait(1.5)   // the device switch settles: the engine re-announces the hardware and gets wired again
check("still four channels all the way to the device", mix.engine.mainMixerNode.outputFormat(forBus: 0).channelCount >= 4
      && mix.engine.outputNode.inputFormat(forBus: 0).channelCount >= 4)

print("\nOutput timing with a muted test sound")
guard mix.engine.mainMixerNode.outputVolume == 0 else { fail("test master must be muted") }
let previousCue = mix.cueMix
mix.setCueMix(0)
func checkTiming(_ ms: Int) {
    mix.setOutputDelay(milliseconds: ms)
    let node = mix.routerNode
    let rate = node.outputFormat(forBus: 0).sampleRate
    let starts = OSAllocatedUnfairLock(initialState: [Int64?](repeating: nil, count: 4))
    let channels = [0, 1, h, h + 1]
    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buf, time in
        guard let data = buf.floatChannelData, time.isSampleTimeValid,
              buf.format.channelCount >= h + 2 else { return }
        for (i, c) in channels.enumerated() {
            if let j = (0..<Int(buf.frameLength)).first(where: { abs(data[c][$0]) > 0.001 }) {
                let frame = time.sampleTime + Int64(j)
                starts.withLock { start in
                    if start[i] == nil { start[i] = frame }
                }
            }
        }
    }
    mix.startTimingTest()
    check("preview starts without changing the cue mix", mix.testingTiming && mix.cueMix == 0)
    wait(0.7 + Double(abs(ms)) / 1000)
    node.removeTap(onBus: 0)
    mix.stopTimingTest()
    let frames = starts.withLock { $0.compactMap { $0 } }
    guard frames.count == 4 else { fail("missing preview channel \(frames)") }
    let offset = Int64((Double(ms) * rate / 1000).rounded())
    check("both sides offset \(ms) ms", frames[2] - frames[0] == offset && frames[3] - frames[1] == offset)
    check("test stops and leaves the selected route running", !mix.testingTiming && mix.engine.isRunning && mix.hasHeadphones)
}
checkTiming(250)
checkTiming(-44)
checkTiming(0)
checkTiming(1)
mix.startTimingTest()
mix.stopAll()
check("Stop all cancels the timing test", !mix.testingTiming)
mix.setHeadphoneVolume(0)
mix.startTimingTest()
check("test respects a muted pair", !mix.testingTiming)
mix.setHeadphoneVolume(1)
mix.setOutputDelay(milliseconds: Int.max)
check("delay clamped", mix.outputDelayMS == MixEngine.maximumDelayMS)
mix.setOutputDelay(milliseconds: 0)
mix.setCueMix(previousCue)

print("\n2. Speaker mix on 1–2 only; nothing cued → headphones carry only the speaker mix")
mix.seek(deck: 0, toBeat: 64)
mix.play(deck: 0)
mix.startTimingTest()
check("no timing test over live music", !mix.testingTiming && mix.decks[0].isPlaying)
mix.setCueMix(0)   // cue only
wait(0.5)
var p = levels(1.0)
print("   peaks:", p.map { String(format: "%.3f", $0) })
check("speakers playing", p.count >= 2 && p[0] > 0.01 && p[1] > 0.01)
check("headphones silent (cue only, nothing cued)", p.count > h + 1 && p[h] < 0.001 && p[h + 1] < 0.001)

print("\n3. Cue deck A → headphones")
mix.setCue(deck: 0, true)
wait(0.3)
p = levels(1.0)
print("   peaks:", p.map { String(format: "%.3f", $0) })
check("headphones carry deck A", p[h] > 0.01 && p[h + 1] > 0.01)

print("\n4. Cue B (stopped) only, cue mix at speaker side → headphones hear the speaker mix")
mix.setCue(deck: 0, false); mix.setCue(deck: 1, true); mix.setCueMix(1)
wait(0.3)
p = levels(1.0)
print("   program monitor peaks:", p)
check("headphones carry the speaker mix", p[h] > 0.01 && p[h + 1] > 0.01)
check("program monitor matches both speaker channels",
      abs(p[h] - p[0]) < 0.001 && abs(p[h + 1] - p[1]) < 0.001)
mix.setOutputDelay(milliseconds: 350)
wait(0.1)
mix.setHeadphoneVolume(0)
wait(0.06)
p = levels(0.16)
check("muting silences buffered headphones immediately", p[h] < 0.001 && p[h+1] < 0.001 && p[0] > 0.01)
mix.setOutputDelay(milliseconds: 0)
check("changing timing preserves live playback", mix.engine.isRunning && mix.decks[0].isPlaying)
mix.setSpeakerVolume(0.25)
mix.setHeadphoneVolume(0.5)
wait(0.3)
p = levels(0.9)
check("independent output gain on both channels",
      p[0] > 0.01 && p[1] > 0.01 && abs(p[h] - 2*p[0]) < 0.001 && abs(p[h+1] - 2*p[1]) < 0.001)
mix.setSpeakerVolume(0)
wait(0.25)
p = levels(0.8)
check("speaker mute preserves program in headphones", p[0] < 0.001 && p[1] < 0.001 && p[h] > 0.01 && p[h+1] > 0.01)
mix.setSpeakerVolume(1)
mix.setHeadphoneVolume(0)
wait(0.25)
p = levels(0.8)
check("headphone mute leaves speakers playing", p[h] < 0.001 && p[h+1] < 0.001 && p[0] > 0.01 && p[1] > 0.01)
mix.setHeadphoneVolume(1)
mix.setCueMix(0)
wait(0.3)
p = levels(1.0)
check("cue side: B is stopped, so silence", p[h] < 0.001 && p[h + 1] < 0.001)

print("\n5. A cued deck is heard in the headphones even when silent in the speakers")
mix.setLane(.low, 1); mix.setLane(.mid, 1); mix.setLane(.high, 1)   // all lanes to B: A silent in the speakers
mix.setCue(deck: 1, false); mix.setCue(deck: 0, true)
wait(0.4)
p = levels(1.0)
print("   peaks:", p.map { String(format: "%.3f", $0) })
check("speakers: A gone", p[0] < 0.01)
check("headphones: A there", p[h] > 0.01 && p[h + 1] > 0.01)

print("\n6. Saved headphones return without disturbing a playing deck")
mix.stopAll()
mix.setSpeakerVolume(0.25)
mix.setHeadphoneVolume(0.5)
mix.setCueMix(1)
func loseHeadphones() {
    hiddenUID = hp.uid
    NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: mix.engine)
    wait(0.7)
    check("headphone loss leaves the requested speakers active",
          !mix.hasHeadphones && mix.speakers == spk && mix.engine.isRunning && mix.outputIssue != nil)
}
func awaitReturn() {
    for _ in 0..<65 where !mix.hasHeadphones { wait(0.1) }
    guard mix.headphones?.uid == hp.uid && mix.engine.isRunning && mix.outputIssue == nil else {
        fail("saved headphones did not reconnect automatically")
    }
    check("saved levels and cue state survived", mix.speakerVolume == 0.25 && mix.headphoneVolume == 0.5
          && mix.cueMix == 1 && mix.cue == [true, false])
}
loseHeadphones()
hiddenUID = nil
let testDeck = mix.outgoing
mix.play(deck: testDeck)
wait(1.7)
check("return waits for an idle graph", !mix.hasHeadphones && mix.decks[testDeck].isPlaying
      && mix.engine.isRunning && mix.outputIssue?.contains("Pause") == true)
mix.pause(deck: testDeck)
awaitReturn()
mix.play(deck: testDeck)
wait(0.5)
p = levels(1.0)
check("reconnected monitor uses the saved gains", p[0] > 0.01 && abs(p[h] - 2*p[0]) < 0.001
      && p[1] > 0.01 && abs(p[h+1] - 2*p[1]) < 0.001)
mix.stopAll()
mix.setOutputDelay(milliseconds: 75)
loseHeadphones()
check("no timing offset on a single output", mix.outputDelayMS == 0 && !mix.canAdjustDelay)
hiddenUID = nil
awaitReturn()
check("idle reconnect restored the selected outputs", mix.speakers == spk && mix.hasHeadphones)
loseHeadphones()
check("explicit None cancels recovery", mix.setOutputs(speakers: spk.uid, headphones: nil))
hiddenUID = nil
wait(1.4)
check("late device arrival cannot override None", !mix.hasHeadphones && mix.outputIssue == nil)

print("\n7. Back to the default output")
check("setOutputs back to default", mix.setOutputs(speakers: nil, headphones: nil))
check("no headphones", !mix.hasHeadphones)
wait(0.6)
check("default route stays running", mix.engine.isRunning && mix.speakers?.id == AudioOutputs.defaultOutput())

print("\n8. A device switch pauses where the music was heard, not where it was rendered")
wait(2.5)   // step 6's switch settles first (that pauses the decks too)
mix.seek(deck: 0, toBeat: 64)
mix.play(deck: 0)
wait(3)
let lat = mix.outputLatency, spb = mix.decks[0].grid?.secondsPerBeat ?? 0.5
let rendered = mix.decks[0].currentBeat() ?? -1
mix.setOutputs(speakers: nil, headphones: nil)
mix.engine.mainMixerNode.outputVolume = 0
let paused = mix.decks[0].pausedBeat ?? -1
print(String(format: "   output latency %.3f s; rendered beat %.2f, paused at %.2f", lat, rendered, paused))
check("output latency measured", lat > 0.001)
check("paused the output latency behind the render (±0.1 beat)", rendered > 64 && abs(paused - (rendered - lat / spb)) < 0.1)
mix.stopAll()

print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
if failures != 0 { fail("routing checks failed") }
