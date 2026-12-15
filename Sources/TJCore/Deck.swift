import AVFoundation

/// The three frequency bands a handoff moves between decks.
public enum Band: String, CaseIterable, Codable {
    case low, mid, high
}

/// One track player: file → player → time-pitch (sync with key lock) → three band filters → deck output.
///
/// The bands are split in parallel with 24 dB/octave filters at 200 Hz and 2.5 kHz,
/// and each band has its own volume: the handoff lane's gain times the mixer's EQ gain.
/// The deck output's volume is the channel fader times the crossfader.
///
/// A **cue send** taps the track straight after the time-pitch, before the bands, lanes and
/// faders, so a deck sent to the headphones is heard there even while it's silent in the mix.
///
/// **Effects** sit after the deck's volume, so an echo keeps ringing after the fader closes or
/// the track stops: output → filter → `fxSplit` ⇉ (dry → `fxOut`) and (`echoSend` → echo → `fxOut`).
/// They are wired once with everything else and switched by parameters, never by re-wiring.
public final class Deck {
    public let name: String
    let player = AVAudioPlayerNode()
    let timePitch = AVAudioUnitTimePitch()
    let bandFilters: [Band: AVAudioUnitEQ]
    let bandGains: [Band: AVAudioMixerNode]
    let output = AVAudioMixerNode()
    /// The headphone cue send: 1 while the deck is cued, else 0.
    let cueSend = AVAudioMixerNode()
    /// A unity mixer right after the time-pitch, where the track splits to the bands and the cue send.
    /// (Splitting the time-pitch's own output to two paths makes it render twice per cycle, so the
    /// track would play at double speed.)
    let split = AVAudioMixerNode()
    /// The DJ filter: two 12 dB/octave filters in series (24 dB/octave), low-pass or high-pass.
    let fxFilter = AVAudioUnitEQ(numberOfBands: 2)
    /// Where the filtered sound splits into the dry path and the echo send.
    let fxSplit = AVAudioMixerNode()
    /// How much goes into the echo: 0 (off) or `echoSendLevel`. Turning it off lets the echoes ring out.
    let echoSend = AVAudioMixerNode()
    let echo = AVAudioUnitDelay()
    /// The dry sound plus the echoes, into the speaker mix.
    let fxOut = AVAudioMixerNode()

    /// Filter position, −1 (low-pass, only the bass left) … 0 (off) … 1 (high-pass, only the hats left).
    public internal(set) var filter: Double = 0
    /// The echo is taking in sound.
    public internal(set) var echoOn = false
    /// Echo repeat length in beats.
    public internal(set) var echoBeats: Double = 1
    /// An echo out is under way: the track stops on its next beat and the echoes ring out.
    public internal(set) var echoingOut = false
    /// A brake is under way: the track slows to a stop.
    public internal(set) var braking = false
    /// The time-pitch rate when the brake began, so the tempo shown and synced to stays put.
    var rateBeforeBrake: Float?
    /// Bumped to cancel a brake's timer, and the echo's feedback reset after an echo out.
    var brakeGeneration = 0
    var echoGeneration = 0
    /// A new track was loaded while the last one's echoes may still be going round: they're cut
    /// when it starts, unless the echo is on (see `play`).
    var echoTailFromLastTrack = false

    static let echoSendLevel: Float = 0.7
    static let echoFeedback: Float = 40
    static let echoOutFeedback: Float = 60
    /// Where the deck plays into: the speaker mix and the headphone cue bus (set by `MixEngine`).
    private weak var programBus: AVAudioMixerNode?
    private weak var cueBus: AVAudioMixerNode?
    private var busIndex: AVAudioNodeBus = 0

    public private(set) var file: AVAudioFile?
    public private(set) var title: String = ""
    public private(set) var artist: String = ""
    public private(set) var grid: BeatGrid?
    public private(set) var waveform: Waveform?
    /// Detected key, Camelot code (for example "8A").
    public private(set) var key: String?
    /// File frame where the currently scheduled segment starts.
    var segmentStartFrame: AVAudioFramePosition = 0
    public private(set) var isPlaying = false
    /// The beat the deck last started playing from (it may not be heard yet if the start is scheduled).
    public private(set) var startedFromBeat: Double = 0
    /// Where a paused deck resumes from (nil = from bar 1).
    public internal(set) var pausedBeat: Double?
    /// The cue point, as a beat index (0 = bar 1). CUE returns here.
    public internal(set) var cueBeat: Double = 0

    static let lowCrossover: Float = 200
    static let highCrossover: Float = 2500

    init(name: String) {
        self.name = name
        func eq(_ filters: [(AVAudioUnitEQFilterType, Float)]) -> AVAudioUnitEQ {
            let unit = AVAudioUnitEQ(numberOfBands: filters.count)
            for (i, (type, freq)) in filters.enumerated() {
                let band = unit.bands[i]
                band.filterType = type
                band.frequency = freq
                band.bypass = false
            }
            return unit
        }
        let lo = Deck.lowCrossover, hi = Deck.highCrossover
        bandFilters = [
            .low: eq([(.lowPass, lo), (.lowPass, lo)]),
            .mid: eq([(.highPass, lo), (.highPass, lo), (.lowPass, hi), (.lowPass, hi)]),
            .high: eq([(.highPass, hi), (.highPass, hi)]),
        ]
        bandGains = Dictionary(uniqueKeysWithValues: Band.allCases.map { ($0, AVAudioMixerNode()) })
        timePitch.pitch = 0   // key lock: tempo changes never change pitch
        cueSend.outputVolume = 0
        for b in fxFilter.bands { b.filterType = .lowPass; b.frequency = 20_000; b.bypass = true }
        echo.wetDryMix = 100          // the dry sound goes round it, so this is only the echoes
        echo.feedback = Deck.echoFeedback
        echo.lowPassCutoff = 7_000    // each repeat a little duller, like a tape echo
        echo.delayTime = 0.5
        echoSend.outputVolume = 0
    }

    func attach(to engine: AVAudioEngine, program: AVAudioMixerNode, cue: AVAudioMixerNode, bus: AVAudioNodeBus) {
        programBus = program; cueBus = cue; busIndex = bus
        engine.attach(player)
        engine.attach(timePitch)
        for b in Band.allCases {
            engine.attach(bandFilters[b]!)
            engine.attach(bandGains[b]!)
        }
        engine.attach(output)
        engine.attach(cueSend)
        engine.attach(split)
        for n in [fxFilter, fxSplit, echoSend, echo, fxOut] as [AVAudioNode] { engine.attach(n) }
    }

    /// The format of everything after the split, fixed so loading a track never re-wires it.
    static let chainFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    /// Wires the whole chain once: the source at the chain format, and the split onwards for good.
    func wire(in engine: AVAudioEngine) {
        connectSource(in: engine, format: Deck.chainFormat)
        let format = Deck.chainFormat
        let points = Band.allCases.map { AVAudioConnectionPoint(node: bandFilters[$0]!, bus: 0) }
            + [AVAudioConnectionPoint(node: cueSend, bus: 0)]
        engine.connect(split, to: points, fromBus: 0, format: format)
        for (i, b) in Band.allCases.enumerated() {
            engine.connect(bandFilters[b]!, to: bandGains[b]!, format: format)
            engine.connect(bandGains[b]!, to: output, fromBus: 0, toBus: AVAudioNodeBus(i), format: format)
        }
        engine.connect(output, to: fxFilter, format: format)
        engine.connect(fxFilter, to: fxSplit, format: format)
        engine.connect(fxSplit, to: [AVAudioConnectionPoint(node: fxOut, bus: 0), AVAudioConnectionPoint(node: echoSend, bus: 0)],
                       fromBus: 0, format: format)
        engine.connect(echoSend, to: echo, format: format)
        engine.connect(echo, to: fxOut, fromBus: 0, toBus: 1, format: format)
        if let programBus { engine.connect(fxOut, to: programBus, fromBus: 0, toBus: busIndex, format: format) }
        if let cueBus { engine.connect(cueSend, to: cueBus, fromBus: 0, toBus: busIndex, format: format) }
        // Attaching a mixer node puts its volume back to 1, so the send set closed in `init` came
        // out wide open: every track had the echo on, with the button off. Close it here, wired.
        applyEchoSend()
    }

    /// Opens the echo send while the echo is on (or echoing out) and closes it otherwise.
    func applyEchoSend() {
        echoSend.outputVolume = echoOn || echoingOut ? Deck.echoSendLevel : 0
    }

    /// Re-wires only the player and the time-pitch for a file's format. The split mixer converts
    /// to the chain format. (Re-wiring the split's fan-out for a new sample rate made the engine's
    /// hidden splitter fail to initialise, error -10875, an uncatchable crash.)
    func connectSource(in engine: AVAudioEngine, format: AVAudioFormat) {
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: split, format: format)
    }

    func load(url: URL, analysis: TrackAnalysis, in engine: AVAudioEngine) throws {
        stop()
        pausedBeat = nil
        cueBeat = 0
        let f = try AVAudioFile(forReading: url)
        file = f
        grid = analysis.grid
        waveform = analysis.waveform
        key = analysis.key?.camelot
        (title, artist) = Deck.tags(url)
        connectSource(in: engine, format: f.processingFormat)
    }

    /// Title and artist from the file's tags, falling back to the file name.
    static func tags(_ url: URL) -> (String, String) {
        let items = AVURLAsset(url: url).commonMetadata
        func value(_ key: AVMetadataKey) -> String? {
            AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first?.stringValue
        }
        let guess = LibraryStore.guessFromFileName(url)
        return (value(.commonKeyTitle) ?? guess.title, value(.commonKeyArtist) ?? guess.artist)
    }

    /// Level trim (linear), applied with every band gain (see `MixEngine.setTrim`). 1 = none.
    var trim: Float = 1

    func setGain(_ gain: Float, band: Band) {
        bandGains[band]!.outputVolume = gain * trim
    }

    /// The deck's overall volume (channel fader × crossfader), applied after the bands are summed.
    func setVolume(_ gain: Float) {
        output.outputVolume = gain
    }

    /// Current gain of one band (handoff lane × EQ), as set on its mixer node. For tests and meters.
    public func bandGain(_ band: Band) -> Float { bandGains[band]!.outputVolume }

    /// Current overall deck volume, as set on the deck's output mixer. For tests and meters.
    public var outputGain: Float { output.outputVolume }

    /// Plays from a beat index (0 = first downbeat), starting at a host time (nil = now).
    /// `onOwnClock`: take `host` as it is on the player's own clock (to start two stopped decks
    /// together), instead of converting it from the true system clock.
    func play(fromBeat beat: Double, atHostTime host: UInt64?, onOwnClock: Bool = false) {
        guard let f = file, let g = grid else { return }
        let drift = clockDrift()   // read while the player still has a render time
        player.stop()
        let sr = f.processingFormat.sampleRate
        let start = AVAudioFramePosition(max(0, g.seconds(atBeat: beat)) * sr)
        guard start < f.length else { return }
        segmentStartFrame = start
        startedFromBeat = beat
        player.scheduleSegment(f, startingFrame: start, frameCount: AVAudioFrameCount(f.length - start), at: nil)
        if echoTailFromLastTrack {
            echoTailFromLastTrack = false
            if !echoOn { echo.reset() }   // the last track's echoes would sound like the echo is on
        }
        if let host, onOwnClock {
            player.play(at: AVAudioTime(hostTime: host))
        } else if let host {
            // `host` is on the true system clock; the player counts time on its own, drifted
            // clock (see `clockDrift`), and that clock runs at the stretch rate, since the player
            // sits before the time-stretcher: a start `lead` seconds away comes `lead / rate`
            // seconds later. Unscaled, a phrase ahead at a 1% tempo change started 0.3 beats early.
            let now = Int64(bitPattern: mach_absolute_time())
            let lead = max(0, Int64(bitPattern: host) - now)
            let at = now + drift + Int64(Double(lead) * Double(timePitch.rate))
            player.play(at: AVAudioTime(hostTime: UInt64(at)))
        } else {
            player.play()
        }
        isPlaying = true
    }

    /// How far ahead of the true system clock (the output's) this deck's player stamps its renders,
    /// in host ticks. A 44.1 kHz player's timestamps drift from it (with a 48 kHz output) at their
    /// own pace, more when the deck runs fast; 0 when either time isn't known.
    func clockDrift() -> Int64 {
        guard let p = player.lastRenderTime, p.isHostTimeValid,
              let o = player.engine?.outputNode.lastRenderTime, o.isHostTimeValid else { return 0 }
        return Int64(bitPattern: p.hostTime) - Int64(bitPattern: o.hostTime)
    }

    func stop() {
        player.stop()
        isPlaying = false
    }

    /// Playback position in the track, in seconds, as of the last render cycle.
    func position() -> (seconds: Double, renderTime: AVAudioTime)? {
        guard isPlaying, let f = file,
              let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let pt = player.playerTime(forNodeTime: nodeTime), pt.sampleTime >= 0
        else { return nil }
        return (Double(segmentStartFrame + pt.sampleTime) / f.processingFormat.sampleRate, nodeTime)
    }

    /// Where a stopped deck sits: its paused position, or its cue point.
    public var parkedBeat: Double { pausedBeat ?? cueBeat }

    /// Where to show the deck: playing, its current beat; started but waiting for a scheduled
    /// start (Next phrase, say), the beat it will start from; stopped, where it's parked.
    public var shownBeat: Double { currentBeat() ?? (isPlaying ? startedFromBeat : parkedBeat) }

    /// True once a stopped deck has been moved off bar 1 (jogged, paused or cued elsewhere).
    public var isParkedAway: Bool { !isPlaying && (pausedBeat != nil || cueBeat > 0) }

    /// True when the deck is still running but has played its whole file: the player runs on in
    /// silence, so its clock keeps counting (the coach and Auto read it past the end), but nothing
    /// is heard. The deck shows as stopped, and PLAY starts it again (see `MixEngine.play(deck:)`).
    public var hasEnded: Bool {
        guard isPlaying, let f = file, let p = position() else { return false }
        return p.seconds >= Double(f.length) / f.processingFormat.sampleRate
    }

    /// Current beat index, or nil when stopped.
    public func currentBeat() -> Double? {
        guard let g = grid, let p = position() else { return nil }
        return g.beat(atSeconds: p.seconds)
    }

    /// The last beat `displayBeat` returned, and the segment it was in, so it never steps back.
    private var lastDisplay: (beat: Double, segment: AVAudioFramePosition)?

    /// Current beat for drawing, or nil when stopped. The player's position only moves once per
    /// audio buffer (about every 10 ms, in uneven steps against the screen's frames), which makes
    /// a scrolling waveform judder; this carries it on from that render cycle to this moment at
    /// the playing rate, so it moves the same small amount every frame. Not for timing decisions:
    /// use `currentBeat` or `heardBeat` there.
    public func displayBeat() -> Double? {
        guard let g = grid, let p = position() else { lastDisplay = nil; return nil }
        var s = p.seconds
        if p.renderTime.isHostTimeValid {
            let since = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: p.renderTime.hostTime)
            // A render time can sit a little in the future (the output's presentation time); that's
            // a steady offset, so it still moves smoothly. Clamped against a stalled engine.
            s += min(max(since, -0.25), 0.25) * Double(timePitch.rate)
        }
        var b = g.beat(atSeconds: s)
        // A new buffer can land a hair behind the guess: hold still rather than step back.
        if let last = lastDisplay, last.segment == segmentStartFrame, b < last.beat, last.beat - b < 0.25 { b = last.beat }
        lastDisplay = (b, segmentStartFrame)
        return b
    }

    /// `shownBeat` for drawing: `displayBeat` while playing.
    public var shownDisplayBeat: Double { displayBeat() ?? (isPlaying ? startedFromBeat : parkedBeat) }

    /// How long after the player renders a moment it's heard: the time-stretcher's delay (seconds).
    public var soundDelay: Double { timePitch.latency }

    /// Current beat as heard (the player's beat less the time-stretcher's delay), or nil when stopped.
    public func heardBeat() -> Double? {
        guard let b = currentBeat(), let g = grid else { return nil }
        return b - soundDelay * Double(timePitch.rate) / g.secondsPerBeat
    }

    /// Effective tempo after sync (during a brake, the tempo it had before).
    public var playingBPM: Double? { grid.map { $0.bpm * Double(rateBeforeBrake ?? timePitch.rate) } }

    // MARK: Effects

    /// Sets the filter, −1…1 (see `filter`). Near the centre it's bypassed, so off is truly off.
    func applyFilter(_ v: Double) {
        filter = min(1, max(-1, v))
        let x = abs(filter)
        if x < 0.02 { for b in fxFilter.bands { b.bypass = true }; return }
        let (lowPass, f) = Deck.filterCutoff(filter)
        for b in fxFilter.bands {
            b.filterType = lowPass ? .lowPass : .highPass
            b.frequency = Float(f)
            b.bypass = false
        }
    }

    /// Where a glide is taking the filter, and the timer stepping it there.
    var filterTarget: Double = 0
    private var filterGlide: DispatchSourceTimer?
    /// How far a glide moves the filter each 4 ms step: from full back to off in about 130 ms.
    static let filterGlideStep = 0.03

    /// Moves the filter towards `v` a small step every 4 ms instead of at once, so a big jump
    /// (a phone's filter springing back to off) sweeps the cutoff rather than clicking. Small
    /// moves, like a finger dragging, land at once. `done` runs when a glide arrives.
    func glideFilter(to v: Double, done: @escaping () -> Void) {
        filterTarget = min(1, max(-1, v))
        if filterGlide == nil, abs(filterTarget - filter) <= Deck.filterGlideStep { applyFilter(filterTarget); return }
        guard filterGlide == nil else { return }   // already gliding: it heads for the new target
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { timer.setEventHandler(handler: nil); timer.cancel(); return }
            let d = self.filterTarget - self.filter
            if abs(d) <= Deck.filterGlideStep {
                self.applyFilter(self.filterTarget)
                timer.setEventHandler(handler: nil); timer.cancel()   // break the timer ↔ handler cycle
                self.filterGlide = nil
                done()
            } else {
                self.applyFilter(self.filter + (d > 0 ? 1 : -1) * Deck.filterGlideStep)
            }
        }
        filterGlide = timer
        timer.resume()
    }

    /// The filter type and cutoff for a position. Exponential sweeps, so the knob moves evenly
    /// through what you hear: low-pass 20 kHz → 150 Hz, high-pass 25 Hz → 6 kHz.
    public static func filterCutoff(_ v: Double) -> (lowPass: Bool, hz: Double) {
        let x = min(1, abs(v))
        return v < 0 ? (true, 20_000 * pow(150.0 / 20_000, x)) : (false, 25 * pow(6_000.0 / 25, x))
    }

    /// For tests and meters: the deck's sound after its effects, the echo's repeat time and send,
    /// whether the filter is bypassed, and the brake's rate, pitch and fade.
    public var effectsOutput: AVAudioNode { fxOut }
    public var echoTime: Double { echo.delayTime }
    public var echoSendGain: Float { echoSend.outputVolume }
    public var filterBypassed: Bool { fxFilter.bands.allSatisfy { $0.bypass } }
    public var playRate: Float { timePitch.rate }
    public var playPitch: Float { timePitch.pitch }
    public var sourceGain: Float { split.outputVolume }

    /// Echo repeat time for the tempo it plays at, at most the delay unit's 2 s.
    func applyEchoTime() {
        guard let bpm = playingBPM, bpm > 0 else { return }
        let t = min(2, echoBeats * 60 / bpm)
        if abs(Double(echo.delayTime) - t) > 0.002 { echo.delayTime = t }
    }
}
