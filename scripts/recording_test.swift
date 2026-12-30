// Exercise the real render graph and decode the exported audio, with the hardware output muted.
import AVFoundation
import TJCore

func check(_ label: String, _ condition: Bool) {
    print(condition ? "ok  " : "FAIL", label)
    if !condition { exit(1) }
}
func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func until(_ label: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(12)
    while !condition() && Date() < deadline { wait(0.025) }
    check(label, condition())
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let folder = root.appendingPathComponent("Sets")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func tone(_ name: String, _ hz: Double) throws -> URL {
    let url = root.appendingPathComponent(name + ".caf")
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
    samples.frameLength = samples.frameCapacity
    for i in 0..<44100 {
        let phase = Double(i) * 2 * Double.pi / 44100
        let pulse = 0.2 * exp(-Double(i % 22050) / 500) * sin(70 * phase)
        for c in 0...1 {
            samples.floatChannelData![c][i] = Float(0.18 * sin((hz + Double(c) * 110) * phase) + pulse)
        }
    }
    for _ in 0..<24 { try file.write(from: samples) }
    return url
}

let mix = MixEngine()
let recorder = mix.recorder
mix.engine.mainMixerNode.outputVolume = 0
mix.startRecording(in: folder)
func failed() -> Bool { if case .failed = recorder.state { return true }; return false }
check("refuse a stopped engine", failed())
try mix.start()
let a = try tone("A", 440), b = try tone("B", 880)
mix.startRecording(in: a)
until("unwritable destination reports an error", failed)
check("engine kept running", mix.engine.isRunning)
var loaded = 0
for (i, url) in [a, b].enumerated() {
    mix.load(url: url, into: i) { result in
        if case .failure(let error) = result { print(error); exit(2) }
        loaded += 1
    }
}
until("loaded both synthetic decks") { loaded == 2 }
var ladder = SkillLadder()
ladder.set(.mixer)
mix.setLadder(ladder)
// Handoff starts all lanes on A. Switching to Mixer preserves that by killing B’s EQ.
for band in Band.allCases { mix.setEQ(deck: 1, band: band, 0.5) }
mix.setSync(false)
mix.setCue(deck: 1, true)
mix.setCueMix(0)
mix.setSpeakerVolume(0)
mix.setHeadphoneVolume(0)
mix.playAll()
mix.setVolume(deck: 0, 1)
mix.setVolume(deck: 1, 0)
mix.setCrossfader(0.5)
wait(0.65)
func start() {
    mix.startRecording(in: folder)
    until("recording started") {
        if failed() { print(recorder.state); exit(2) }
        if case .recording = recorder.state { return true }
        return false
    }
}
func saved() -> URL {
    until("finished saving") { recorder.state != .saving }
    guard case .saved(let url) = recorder.state else { print(recorder.state); exit(2) }
    return url
}
start()
mix.startRecording(in: a)
wait(1.5)
if case .recording(let seconds) = recorder.state {
    check("timer advances in captured frames", seconds >= 1)
} else { print(recorder.state); exit(2) }
mix.setVolume(deck: 1, 1)
mix.setVolume(deck: 0, 0)
wait(1.5)
recorder.stop()
recorder.stop()
let first = saved()
check("stopping recording leaves both decks playing", mix.decks.allSatisfy { $0.isPlaying })
let read = try AVAudioFile(forReading: first)
let audio = AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: AVAudioFrameCount(read.length))!
try read.read(into: audio)
let n = Int(audio.frameLength)
print("decoded", n, "frames")
check("stereo AAC at 44.1 kHz", read.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC &&
      read.processingFormat.channelCount == 2 && read.processingFormat.sampleRate == 44100)
check("approximately three seconds", (110250...165375).contains(n))
func level(_ channel: Int, _ center: Int, _ hz: Double) -> Double {
    var x = 0.0, y = 0.0
    for i in (center - 11025)..<(center + 11025) {
        let phase = Double(i) * 2 * Double.pi * hz / 44100
        let v = Double(audio.floatChannelData![channel][i])
        x += v * cos(phase)
        y += v * sin(phase)
    }
    return hypot(x, y) / 11025
}
for c in 0...1 {
    let firstHz = 440.0 + Double(c) * 110
    let secondHz = firstHz + 440
    let early = n / 4, late = 3 * n / 4
    check("channel \(c) captures A despite muted listening levels", level(c, early, firstHz) > 0.035)
    check("channel \(c) excludes B's private cue", level(c, early, secondHz) < 0.002)
    check("channel \(c) follows the faders to B", level(c, late, secondHz) > 0.035 && level(c, late, firstHz) < 0.002)
}
start()
wait(0.5)
mix.stopAll()
let second = saved()
check("Stop all saves a new file", first != second && FileManager.default.fileExists(atPath: first.path))
start()
wait(0.5)
recorder.finishBeforeQuit()
let third = saved()
let length = try AVAudioFile(forReading: third).length
check("quit drains the encoder", length > 0)
mix.startRecording(in: folder)
recorder.stop()
until("rapid stop cancels startup") { recorder.state == .idle }
let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
check("no partial files or overwrites", files.count == 3 && files.allSatisfy { !$0.hasPrefix(".") })
// Only exercise the default folder when the shell has isolated this process's home.
if CommandLine.arguments.count == 2 {
    let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
    let music = home.appendingPathComponent("Music")
    check("isolated Music folder", SetRecorder.folder.deletingLastPathComponent().resolvingSymlinksInPath().path == music.path)
    mix.startRecording()
    until("default recording started") { if case .recording = recorder.state { return true }; return false }
    wait(0.65)
    mix.setOutputs(speakers: nil, headphones: nil)
    let switched = saved()
    let reopened = try AVAudioFile(forReading: switched)
    check("output reconfiguration finishes the set", reopened.length > 0)
    try FileManager.default.copyItem(at: a, to: music.appendingPathComponent("Track.caf"))
    let tracks = LibraryStore().scan(root: music)
    check("Auto's library finds the track and skips the sets folder", tracks.count == 1 && tracks[0].path.hasSuffix("Track.caf"))
}
print("ALL PASSED")
