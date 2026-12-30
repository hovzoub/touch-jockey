import AVFoundation
import Foundation

/// Two decks and a handoff from the outgoing deck to the incoming one.
///
/// Decks have fixed positions, like a hardware mixer: each band's lane runs from
/// deck A (0) to deck B (1). The band gains follow an equal-power curve, so a lane
/// at 0.5 is as loud as either end. When every lane reaches the incoming deck's
/// side, the handoff finishes on the next bar: the outgoing deck stops and the
/// roles swap, with the lanes left where they are, so the next blend runs the
/// other way.
///
/// There is also a conventional two-channel mixer: per-deck EQ (high, mid, low), a
/// channel fader per deck and a crossfader. Which of the two blends depends on the
/// user's **blend** level on the `SkillLadder`:
///
/// - **Handoff** (beginner): the lanes drive the bands. The mixer is held neutral (EQ at
///   unity, faders full, crossfader centred) and ignores input. A handoff finishes when
///   every lane reaches the incoming side.
/// - **Mixer**: the lanes are bypassed and ignore input, so each band gain is that deck's
///   EQ gain.
///
/// At either level, a deck playing on its own is the master: when the outgoing deck stops
/// or pauses while the incoming deck plays, the roles swap, so SYNC keeps working and the
/// start buttons (`cueIncoming`) belong to the deck that is waiting. At the handoff level
/// the lanes go over to the new master too, so it plays in full (see `checkSoloSwap`).
///
///     band gain   = lane gain (handoff)  or  EQ gain (mixer)
///     deck volume = 1 (handoff)          or  channel fader gain × crossfader gain (mixer)
///
/// Switching level hands the current sound over to the other layer (see `setLadder`).
public final class MixEngine {
    public let engine = AVAudioEngine()
    public let decks: [Deck]
    public private(set) var outgoing = 0
    public var incoming: Int { 1 - outgoing }
    public private(set) var lanes: [Band: Double] = [.low: 0, .mid: 0, .high: 0]
    /// Beat on the outgoing deck at which the incoming deck is scheduled to start.
    public private(set) var incomingStartBeat: Double?
    /// Called on the main queue whenever roles, lanes or tracks change.
    public var onChange: (() -> Void)?
    /// Called on the main queue when a handoff at the handoff blend level ends, with how it went.
    public var onHandoffReport: ((HandoffReport) -> Void)?
    /// Scores the handoff in progress (see `HandoffCoach`).
    public private(set) var coach = HandoffCoach()

    private var finishScheduled = false
    /// Bumped to drop a queued finish (see `checkFinish`, `cancelFinish`).
    private var finishGeneration = 0
    /// Bumped per deck by each `load`, so only the latest choice loads (an older, slower one is dropped).
    private var loadGeneration = [0, 0]
    /// SYNC: the incoming deck follows the outgoing deck's tempo and beat. On by default.
    public private(set) var syncOn = true
    /// Decks currently previewing from the cue point while CUE is held.
    public private(set) var previewing: Set<Int> = []

    /// EQ control positions per deck and band, 0...1: 0 = kill, 0.5 = unity (0 dB), 1 = +6 dB.
    public private(set) var eq: [[Band: Double]] = [[.low: 0.5, .mid: 0.5, .high: 0.5], [.low: 0.5, .mid: 0.5, .high: 0.5]]
    /// Channel fader positions per deck, 0...1 (1 = full, the default).
    public private(set) var volumes: [Double] = [1, 1]
    /// Crossfader position, 0 = deck A only, 0.5 = both full, 1 = deck B only.
    public private(set) var crossfader: Double = 0.5

    /// The user's level on each technique (see `SkillLadder`). Beginner by default.
    public private(set) var ladder = SkillLadder()
    /// True when the user blends on the mixer rather than the handoff lanes.
    public var mixerMode: Bool { ladder.blend == .mixer }
    /// How long a Flick takes to land at the **free** timing level: short enough to feel
    /// instant, long enough not to click.
    public static let freeFlickRamp = 0.02
    /// Bumped per band to cancel a free Flick's ramp when the lane is moved again.
    private var rampGeneration: [Band: Int] = [:]
    /// Level per band carried over from the mixer on a switch to the handoff level (`handOverToLanes`),
    /// gliding back to full (absent = 1). Read on the timing thread by a snapped Flick.
    private let laneTrim = Locked<[Band: Double]>([:])
    /// Bumped to stop the trim's glide.
    private var trimGeneration = 0

    // MARK: Outputs: speakers and headphones
    //
    // Matrix inputs 1–2 carry the program and 3–4 carry the cue sends.
    // Route the program to the speakers at unity and blend the two input
    // pairs independently on the headphone outputs. Each bus renders once.

    /// Both decks after their faders: what the speakers play.
    let programBus = AVAudioMixerNode()
    public let recorder = SetRecorder()

    public func startRecording(in folder: URL = SetRecorder.folder) {
        recorder.start(on: programBus, in: folder, testing: testingTiming)
    }

    /// Decks sent to the headphones (their cue sends).
    let cueBus = AVAudioMixerNode()
    private let outputDelay = OutputDelay()
    public static let maximumDelayMS = OutputDelay.limit
    public private(set) var outputDelayMS = 0
    public var canAdjustDelay: Bool { hasHeadphones && outputDelay.available }

    /// Positive delays headphones, negative delays speakers, relative to each other.
    public func setOutputDelay(milliseconds: Int) {
        guard canAdjustDelay else { return }
        let value = min(Self.maximumDelayMS, max(-Self.maximumDelayMS, milliseconds))
        guard value != outputDelayMS else { return }
        outputDelayMS = value
        updateDelay()
        onChange?()
    }

    private func updateDelay(reset: Bool = false) {
        outputDelay.configure(first: headChannel, milliseconds: outputDelayMS, speakerGain: speakerVolume,
                              headphoneGain: headphoneVolume, reset: reset)
    }

    private let timingPlayer = AVAudioPlayerNode()
    private var timingTest: UUID?
    public var testingTiming: Bool { timingTest != nil }

    /// A short, uneven pulse pattern is easier to align than a constant beat.
    /// Both outputs use the same program signal and their own volume controls.
    public func startTimingTest() {
        guard !recorder.state.active, canAdjustDelay, engine.isRunning, !testingTiming, !decks.contains(where: { $0.isPlaying }),
              speakerVolume > 0, headphoneVolume > 0 else { return }
        let format = Deck.chainFormat
        let rate = format.sampleRate
        let frames = AVAudioFrameCount(6 * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let data = buffer.floatChannelData else { return }
        buffer.frameLength = frames
        for channel in 0...1 {
            data[channel].update(repeating: 0, count: Int(frames))
            for time in [0.2, 0.95, 2.4, 2.75] {
                for i in 0..<Int(0.055 * rate) {
                    let t = Double(i) / rate
                    let envelope = min(1, t * 500) * exp(-95 * t)
                    data[channel][Int(time * rate) + i] = Float(0.17 * envelope * sin(2 * .pi * 930 * t))
                }
            }
        }
        let token = UUID()
        timingTest = token
        updateDelay(reset: true)
        applyHeadphoneMix()
        timingPlayer.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.timingTest == token else { return }
                self.stopTimingTest()
            }
        }
        timingPlayer.play()
        onChange?()
    }

    public func stopTimingTest() {
        guard testingTiming else { return }
        timingTest = nil
        timingPlayer.stop()
        updateDelay(reset: true)
        if engine.isRunning { applyHeadphoneMix() }
        onChange?()
    }

    let router: AVAudioUnit
    /// The router node, whose output carries every channel before the master volume. For tests and meters.
    public var routerNode: AVAudioNode { router }

    /// Decks sent to the headphones.
    public private(set) var cue: [Bool] = [false, false]
    /// Headphone mix: 0 = only the cued decks, 1 = only the speaker mix. Both full at the centre.
    public private(set) var cueMix: Double = 0.5
    /// Independent linear output gains, downstream of the headphone cue/mix blend.
    public private(set) var speakerVolume = 1.0
    public private(set) var headphoneVolume = 1.0
    /// The output device the speakers play on, and the headphones' device (nil = no headphones).
    public private(set) var speakers: AudioOutputs.Device?
    public private(set) var headphones: AudioOutputs.Device?
    public private(set) var outputIssue: String?
    public var hasHeadphones: Bool { headphones != nil }
    /// The devices asked for (UIDs; nil speakers = the system default), kept for re-applying
    /// after a device change.
    private var wantSpeakers: String?, wantHeadphones: String?
    private var aggregate: AudioDeviceID?
    /// First output channel of the headphones (nil = none).
    private var headChannel: Int?
    private var reconfiguring = false
    private var deviceLatency: Double = 0
    /// Include any extra speaker delay when resuming from the last audible beat.
    public var outputLatency: Double { deviceLatency + Double(max(0, -outputDelayMS)) / 1000 }

    private var configurationObserver: NSObjectProtocol?
    private var configurationCheck: DispatchWorkItem?

    private let outputDevices: () -> [AudioOutputs.Device]
    private var headphoneRetry: DispatchWorkItem?
    private var failedJoins = 0

    public init(outputDevices: @escaping () -> [AudioOutputs.Device] = AudioOutputs.devices) {
        self.outputDevices = outputDevices
        decks = [Deck(name: "A"), Deck(name: "B")]
        let desc = AudioComponentDescription(componentType: kAudioUnitType_Mixer, componentSubType: kAudioUnitSubType_MatrixMixer,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        // Apple's own units instantiate in-process and call back before returning.
        var unit: AVAudioUnit?
        AVAudioUnit.instantiate(with: desc, options: .loadInProcess) { u, _ in unit = u }
        router = unit!
        outputDelay.install(on: router.audioUnit)
        var inputs: UInt32 = 2, outputs: UInt32 = 1
        AudioUnitSetProperty(router.audioUnit, kAudioUnitProperty_ElementCount, kAudioUnitScope_Input, 0, &inputs, 4)
        AudioUnitSetProperty(router.audioUnit, kAudioUnitProperty_ElementCount, kAudioUnitScope_Output, 0, &outputs, 4)
        for n in [programBus, cueBus, router] as [AVAudioNode] { engine.attach(n) }
        for (i, d) in decks.enumerated() { d.attach(to: engine, program: programBus, cue: cueBus, bus: AVAudioNodeBus(i)) }
        engine.attach(timingPlayer)
        engine.connect(timingPlayer, to: programBus, fromBus: 0, toBus: 2, format: Deck.chainFormat)
        // Wire each deck at the chain format so the engine can start before any track is loaded.
        for d in decks { d.wire(in: engine) }
        wireBuses()
        wireOutputs()
        applyGains()
        applyCue()
        // Core Audio can stop the graph during a device switch, even after start() returns.
        // Never block its notification thread waiting for the main queue.
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.scheduleConfigurationCheck() }
        }
    }

    deinit {
        recorder.finishBeforeQuit()
        headphoneRetry?.cancel()
        configurationCheck?.cancel()
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        engine.stop()
        outputDelay.remove(from: router.audioUnit)
        if let aggregate { AudioOutputs.destroyAggregate(aggregate) }
    }

    private func scheduleConfigurationCheck() {
        configurationCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in self?.configurationChanged() }
        configurationCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: check)
    }

    private func configurationChanged() {
        guard !reconfiguring, let speakers else { return }
        let devices = outputDevices()
        let currentSpeaker = devices.first { $0.uid == speakers.uid }
        let sameOutput = wantSpeakers != nil || AudioOutputs.defaultOutput() == speakers.id
        if !sameOutput || currentSpeaker != speakers ||
            headphones.map({ !devices.contains($0) }) == true ||
            (aggregate.map { AudioOutputs.outputChannels($0) < speakers.channels + 2 } ?? false) {
            setOutputs(speakers: wantSpeakers, headphones: wantHeadphones)
            return
        }
        // Ignore late notifications for a healthy route. Rebuilding it would pause a new mix.
        guard !routeMatches(speaker: speakers) else { return }
        reconfiguring = true
        defer { reconfiguring = false }
        pauseForDeviceSwitch()
        previewing.removeAll()
        if !startOutput(speaker: speakers) { rejectOutput() }
        onChange?()
    }

    public func start() throws {
        updateDelay(reset: true)
        engine.prepare()
        try engine.start()
        applyRouting()
        if !reconfiguring, aggregate == nil {
            let id = engine.outputNode.auAudioUnit.deviceID
            speakers = outputDevices().first { $0.id == id }
            deviceLatency = AudioOutputs.outputLatency(id)
        }
    }

    /// Pauses the playing decks for a device switch, each where it was last **heard**. The player
    /// runs ahead of the speakers by the output latency, and the switch throws away the sound still
    /// on its way to the old device, so the rendered position would resume that far on: on AirPlay
    /// about 2 s, a jump forward. (`outputLatency` is still the old device's here.)
    private func pauseForDeviceSwitch() {
        recorder.stop()
        for i in decks.indices where decks[i].isPlaying {
            let d = decks[i]
            let heard = d.currentBeat().flatMap { b in
                d.grid.map { g in max(d.startedFromBeat, b - outputLatency * Double(d.timePitch.rate) / g.secondsPerBeat) }
            }
            pause(deck: i)
            if let heard { d.pausedBeat = heard }
        }
    }

    private func routeMatches(speaker: AudioOutputs.Device) -> Bool {
        let channels = AVAudioChannelCount(headChannel.map { $0 + 2 } ?? min(2, speaker.channels))
        return engine.outputNode.auAudioUnit.deviceID == (aggregate ?? speaker.id)
            && hardwareFormat.channelCount >= channels
            && engine.mainMixerNode.outputFormat(forBus: 0).channelCount >= channels
            && engine.outputNode.inputFormat(forBus: 0).channelCount >= channels
            && engine.isRunning
    }

    /// A new device can invalidate the first start as it publishes its stream format.
    /// Retry the selected route only, without recreating the aggregate or falling back.
    private func startOutput(speaker: AudioOutputs.Device) -> Bool {
        stopTimingTest()
        let target = aggregate ?? speaker.id
        for attempt in 0..<3 {
            engine.stop()
            do {
                if engine.outputNode.auAudioUnit.deviceID != target {
                    try engine.outputNode.auAudioUnit.setDeviceID(target)
                }
                wireOutputs()
                try start()
                if routeMatches(speaker: speaker) {
                    deviceLatency = AudioOutputs.outputLatency(speaker.id)
                    applyCue()
                    return true
                }
            } catch {
                if attempt == 2 { return false }
            }
        }
        return false
    }

    private func rejectOutput() {
        engine.stop()
        headChannel = nil
        outputDelayMS = 0
        speakers = nil
        headphones = nil
        if let a = aggregate { AudioOutputs.destroyAggregate(a); aggregate = nil }
        outputIssue = "Speaker output unavailable. Choose an output in Settings → Audio."
    }

    /// Wires the buses into the router once, at the decks' chain format. They never change with
    /// the device: re-connecting a mixer's output into another mixer after the engine has handled a
    /// device change trips an AVAudioEngine assertion (WillDisconnectFromMixer), an uncatchable crash.
    private func wireBuses() {
        let stereo = Deck.chainFormat
        engine.connect(programBus, to: router, fromBus: 0, toBus: 0, format: stereo)
        engine.connect(cueBus, to: router, fromBus: 0, toBus: 1, format: stereo)
    }

    /// Connects the router's output for the current output device: one channel per device
    /// channel, at the chain's rate; the main mixer converts to the device's rate.
    private func wireOutputs() {
        let hw = hardwareFormat
        let sr = hw.sampleRate > 0 ? hw.sampleRate : 48_000
        let n = max(1, Int(hw.channelCount))
        func format(_ rate: Double) -> AVAudioFormat {
            n > 2 ? AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(n))!)
                  : AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(n))!
        }
        engine.connect(router, to: engine.mainMixerNode, format: format(Deck.chainFormat.sampleRate))
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format(sr))
    }

    /// The output device's own format, every channel. (`outputNode.outputFormat` reports only the
    /// device's stereo pair, so a four-channel aggregate would look like two.)
    public var hardwareFormat: AVAudioFormat { engine.outputNode.auAudioUnit.outputBusses[0].format }

    /// Sets the router's gains: speaker mix to channels 1–2, headphone mix to the headphones' pair.
    /// Needs the engine running (the unit initialised).
    private func applyRouting() {
        let au = router.audioUnit
        func set(_ scope: AudioUnitScope, _ element: UInt32, _ v: Float, _ id: AudioUnitParameterID = kMatrixMixerParam_Volume) {
            AudioUnitSetParameter(au, id, scope, element, v, 0)
        }
        let n = UInt32(max(1, hardwareFormat.channelCount))
        set(kAudioUnitScope_Global, 0xFFFF_FFFF, 1)
        for b: UInt32 in 0..<2 { set(kAudioUnitScope_Input, b, 1, kMatrixMixerParam_Enable) }
        for c: UInt32 in 0..<4 { set(kAudioUnitScope_Input, c, 1) }
        // Start unused outputs silent. On a mono speaker device the headphone
        // pair begins at channel 2, so only the first channel carries program.
        for c in 0..<n { set(kAudioUnitScope_Output, c, 0) }
        applySpeakerVolume()
        applyHeadphoneVolume()
        for i: UInt32 in 0..<4 { for o in 0..<n { set(kAudioUnitScope_Global, (i << 16) | o, 0) } }
        // Speaker mix: left and right to channels 1 and 2 (both to channel 1 on a mono device).
        set(kAudioUnitScope_Global, (0 << 16) | 0, 1)
        set(kAudioUnitScope_Global, (1 << 16) | (headChannel == 1 ? 0 : min(1, n - 1)), 1)
        applyHeadphoneMix()
    }

    /// Adjust just the selected output channels. The program bus also feeds the
    /// headphones, so muting the speakers must leave that bus at full gain.
    public func setSpeakerVolume(_ value: Double) {
        guard value.isFinite else { return }
        speakerVolume = min(1, max(0, value))
        if engine.isRunning { applySpeakerVolume() }
        updateDelay()
        onChange?()
    }

    public func setHeadphoneVolume(_ value: Double) {
        guard value.isFinite else { return }
        headphoneVolume = min(1, max(0, value))
        if engine.isRunning { applyHeadphoneVolume() }
        updateDelay()
        onChange?()
    }

    private func applySpeakerVolume() {
        let count = min(2, headChannel ?? 2, Int(hardwareFormat.channelCount))
        setOutputGain(speakerVolume, channels: 0..<count)
    }

    private func applyHeadphoneVolume() {
        guard let first = headChannel, first + 1 < Int(hardwareFormat.channelCount) else { return }
        setOutputGain(headphoneVolume, channels: first..<(first + 2))
    }

    private func setOutputGain(_ value: Double, channels: Range<Int>) {
        for channel in channels {
            AudioUnitSetParameter(router.audioUnit, kMatrixMixerParam_Volume, kAudioUnitScope_Output,
                                  UInt32(channel), Float(value), 0)
        }
    }

    /// Only change headphone crosspoints during a cue mix adjustment.
    /// Clearing the entire matrix here would briefly mute the speakers.
    private func applyHeadphoneMix() {
        guard let first = headChannel, first + 1 < Int(hardwareFormat.channelCount) else { return }
        let program = testingTiming ? 1 : Float(min(1, 2 * cueMix))
        let cueLevel = Float(min(1, 2 * (1 - cueMix)))
        for side: UInt32 in 0..<2 {
            let output = UInt32(first) + side
            AudioUnitSetParameter(router.audioUnit, kMatrixMixerParam_Volume, kAudioUnitScope_Global,
                                  (side << 16) | output, program, 0)
            AudioUnitSetParameter(router.audioUnit, kMatrixMixerParam_Volume, kAudioUnitScope_Global,
                                  ((side + 2) << 16) | output, cueLevel, 0)
        }
    }

    /// Chooses the output devices by UID: the speakers (nil = the system default) and the headphones
    /// (nil = none). Playing decks pause, because the engine restarts on the new device.
    ///
    /// Headphones on another device join it to the speakers in a private aggregate device. On the
    /// same device they need four or more outputs, and use channels 3–4.
    @discardableResult
    public func setOutputs(speakers sUID: String?, headphones hUID: String?) -> Bool {
        failedJoins = 0
        return configureOutputs(speakers: sUID, headphones: hUID)
    }

    /// A speaker-only engine gets no configuration change when Bluetooth
    /// headphones return. Look for the requested UID only while it is missing.
    private func waitForHeadphones() {
        headphoneRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let speakers = self.speakers, self.headphones == nil,
                  let uid = self.wantHeadphones else { return }
            let devices = self.outputDevices()
            guard let hp = devices.first(where: { $0.uid == uid && $0.channels >= 2 }) else {
                self.failedJoins = 0
                self.reportHeadphoneWait("Headphones disconnected. Waiting for them to return.")
                self.waitForHeadphones()
                return
            }
            guard devices.contains(speakers) else {
                self.scheduleConfigurationCheck()
                return
            }
            guard hp.uid != speakers.uid || speakers.channels >= 4 else {
                self.reportHeadphoneWait("Choose a separate stereo output for headphones in Settings → Audio.")
                return
            }
            // Some device pairs cannot be aggregated. Don't repeatedly stop a
            // working speaker route. A fresh reconnect or manual choice retries.
            if self.failedJoins >= 3 {
                self.reportHeadphoneWait("Headphones couldn't connect. Reselect them in Settings → Audio.")
                self.waitForHeadphones()
                return
            }
            // Switching to an aggregate stops the render graph. Never interrupt
            // a playing or scheduled deck just because headphones appeared.
            if self.decks.contains(where: { $0.isPlaying }) || !self.previewing.isEmpty {
                self.reportHeadphoneWait("Headphones found. Pause both decks to reconnect.")
                self.waitForHeadphones()
                return
            }
            self.configureOutputs(speakers: self.wantSpeakers, headphones: uid)
        }
        headphoneRetry = work
        let delay = failedJoins == 1 || failedJoins == 2 ? 2.0 : 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reportHeadphoneWait(_ message: String) {
        guard outputIssue != message else { return }
        outputIssue = message
        onChange?()
    }

    @discardableResult
    private func configureOutputs(speakers sUID: String?, headphones hUID: String?) -> Bool {
        headphoneRetry?.cancel()
        headphoneRetry = nil
        reconfiguring = true
        defer { reconfiguring = false }
        stopTimingTest()
        wantSpeakers = sUID; wantHeadphones = hUID
        let devs = outputDevices()
        let defaultID = AudioOutputs.defaultOutput()
        let spk = devs.first { device in sUID.map { device.uid == $0 } ?? (device.id == defaultID) }
        let hp = hUID.flatMap { u in devs.first { $0.uid == u } }
        pauseForDeviceSwitch()
        previewing.removeAll()
        engine.stop()
        configurationCheck?.cancel()
        // Keep the old device alive until the engine no longer targets it.
        let previous = aggregate
        aggregate = nil
        defer {
            if let previous { AudioOutputs.destroyAggregate(previous) }
            onChange?()
        }
        guard let spk else { rejectOutput(); return false }
        headChannel = nil
        if spk.uid != speakers?.uid || hp?.uid != headphones?.uid { outputDelayMS = 0 }
        if let hp, hp.channels >= 2 {
            if hp.uid == spk.uid {
                if spk.channels >= 4 { headChannel = 2 }
            } else if let a = AudioOutputs.makeAggregate(speakers: spk, headphones: hp) {
                aggregate = a; headChannel = spk.channels
            }
        }
        if !startOutput(speaker: spk) {
            // A returning Bluetooth device may publish channels before it can
            // actually start. Keep the selected speakers available for playback.
            guard let failed = aggregate else { rejectOutput(); return false }
            aggregate = nil
            headChannel = nil
            let restored = startOutput(speaker: spk)
            AudioOutputs.destroyAggregate(failed)
            guard restored else { rejectOutput(); return false }
        }
        if headChannel == nil { outputDelayMS = 0 }
        speakers = spk
        headphones = headChannel == nil ? nil : hp
        scheduleConfigurationCheck()
        outputIssue = nil
        if hUID != nil && headphones == nil {
            if let hp, hp.uid == spk.uid {
                outputIssue = "Choose a separate stereo output for headphones in Settings → Audio."
            } else {
                let available = (hp?.channels ?? 0) >= 2
                failedJoins = available ? failedJoins + 1 : 0
                outputIssue = available ? "Headphones unavailable. Retrying the connection."
                                        : "Headphones disconnected. Waiting for them to return."
                waitForHeadphones()
            }
        }
        return outputIssue == nil
    }

    /// Sends a deck to the headphones, or takes it off.
    public func setCue(deck i: Int, _ on: Bool) {
        cue[i] = on
        applyCue()
        onChange?()
    }

    /// Headphone mix: 0 = only the cued decks, 1 = only the speaker mix, both full at the centre.
    public func setCueMix(_ v: Double) {
        cueMix = min(max(v, 0), 1)
        applyCue()
        onChange?()
    }

    private func applyCue() {
        for (i, d) in decks.enumerated() { d.cueSend.outputVolume = cue[i] ? 1 : 0 }
        applyHeadphoneMix()
    }

    // MARK: Tracks

    /// Analyses and loads a track into a deck. Analysis runs off the main thread. `stamp`: the size
    /// and date the library knows the file by, for the analysis cache (see `AnalysisCache.Stamp`).
    ///
    /// Call it on the main queue. A later `load` into the same deck wins: if this one finishes after
    /// it, it leaves the deck alone and completes with `LoadError.superseded`.
    public func load(url: URL, into deckIndex: Int, stamp: AnalysisCache.Stamp? = nil,
                     completion: @escaping (Result<BeatGrid, Error>) -> Void) {
        loadGeneration[deckIndex] += 1
        let generation = loadGeneration[deckIndex]
        AnalysisPriority.beginForeground()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AnalysisCache.analysis(for: url, stamp: stamp) }
            AnalysisPriority.endForeground()
            DispatchQueue.main.async {
                guard generation == self.loadGeneration[deckIndex] else {
                    completion(.failure(LoadError.superseded))
                    return
                }
                switch result {
                case .success(let analysis):
                    do {
                        let grid = analysis.grid
                        let interrupts = deckIndex == self.incoming && self.decks[deckIndex].isPlaying
                        self.cancelBrake(deck: deckIndex)
                        self.cancelEchoOut(deck: deckIndex)
                        try self.decks[deckIndex].load(url: url, analysis: analysis, in: self.engine)
                        self.decks[deckIndex].trim = 1
                        if self.tempoGlide?.deck == deckIndex { self.tempoGlide = nil }
                        if interrupts { self.incomingStopped() } else { self.cancelFinish() }
                        if deckIndex == self.incoming { self.incomingStartBeat = nil }
                        self.plannedEntry = nil
                        self.slideCut = nil
                        // A new track starts at its own tempo, then SYNC matches the waiting
                        // deck to the master straight away, so its BPM shows synced before it plays.
                        self.decks[deckIndex].timePitch.rate = 1
                        if !self.decks[self.incoming].isPlaying { self.matchIncomingTempo() }
                        self.applyGains()
                        completion(.success(grid))
                    } catch { completion(.failure(error)) }
                case .failure(let e): completion(.failure(e))
                }
                self.onChange?()
            }
        }
    }

    public enum LoadError: Error {
        /// Another track was loaded into the deck while this one was being analysed.
        case superseded
    }

    // MARK: Transport

    /// Starts the outgoing deck from its first downbeat at its natural tempo.
    public func playOutgoing() {
        stopTimingTest()
        let d = decks[outgoing]
        d.timePitch.rate = 1
        d.play(fromBeat: 0, atHostTime: nil)
        onChange?()
    }

    /// Starts the incoming deck, phase-aligned (and synced, with SYNC on), on the outgoing deck's next
    /// boundary of `every` beats (4 = next bar, 32 = next phrase).
    ///
    /// It starts from where it's parked: its paused position or cue point (bar 1 unless it was
    /// moved), on a whole beat so the beats line up. Park it on a bar and the bars line up too.
    public func cueIncoming(every beats: Double = 32) {
        guard !decks[incoming].isPlaying, let (host, beat) = hostTime(ofNextBoundary: beats) else { return }
        startIncoming(host: host, onBeat: beat)
    }

    /// Starts the incoming deck, synced, from where it's parked, at `host` (the outgoing deck's beat `beat`).
    private func startIncoming(host: UInt64, onBeat beat: Double) {
        stopTimingTest()
        let inc = decks[incoming], out = decks[outgoing]
        guard !inc.isPlaying, let outBPM = out.playingBPM, let inGrid = inc.grid else { return }
        // On the beat either way; matched to the master's tempo only with SYNC on.
        if syncOn {
            baseRatio = outBPM / inGrid.bpm
            phaseIntegral = 0
            inc.timePitch.rate = Float(baseRatio)
            lockedDeck = incoming
        } else {
            inc.timePitch.rate = 1
            lockedDeck = nil
        }
        inc.play(fromBeat: max(0, inc.parkedBeat.rounded()), atHostTime: host)
        inc.pausedBeat = nil
        incomingStartBeat = beat
        plannedEntry = nil
        onChange?()
    }

    // MARK: Planned start (the line-up view)

    /// Where the incoming track is planned to start: an outgoing-deck beat, set by dragging it
    /// under the outgoing track in the line-up view. When the outgoing deck gets there, the
    /// incoming track starts by itself, synced, from where it's parked. Starting it any other
    /// way, loading a track, swapping roles or practice set-up drops the plan.
    public private(set) var plannedEntry: Double?

    /// The earliest beat a plan can use: the outgoing deck's next phrase line while it plays,
    /// or, while it's stopped, where it's parked (then both start together, as Play all does).
    public var earliestEntry: Double? {
        let out = decks[outgoing]
        guard out.grid != nil else { return nil }
        if out.isPlaying { return (floor((out.currentBeat() ?? out.shownBeat) / 32) + 1) * 32 }
        return out.parkedBeat
    }

    /// A sensible first plan: four phrases before the outgoing track ends, on a phrase line, or
    /// the earliest beat if that has gone by.
    public var suggestedEntry: Double? {
        guard let g = decks[outgoing].grid, let earliest = earliestEntry else { return nil }
        let end = g.beat(atSeconds: g.duration)
        return max(earliest, max(0, floor((end - 128) / 32) * 32))
    }

    /// Plans the incoming track's start at the outgoing deck's beat `beat` (no earlier than
    /// `earliestEntry`), or drops the plan with nil. Ignored while the incoming deck plays.
    /// With both decks stopped, makes the other deck the outgoing one: it plays first, and the
    /// deck that was outgoing waits to come in. The lanes go over to the new outgoing deck, and at
    /// the mixer level the EQs, faders and crossfader swap sides too, so it's the one heard. Any
    /// plan is dropped (the caller plans the new incoming deck). Does nothing while a deck plays.
    public func swapRoles() {
        guard decks.allSatisfy({ !$0.isPlaying }) else { return }
        coach.cancel()
        cancelFinish()
        outgoing = incoming
        plannedEntry = nil
        slideCut = nil
        incomingStartBeat = nil
        for b in Band.allCases { lanes[b] = laneEnd(forDeck: outgoing); cancelLaneMoves(b) }
        if mixerMode {
            eq.swapAt(0, 1)
            volumes.swapAt(0, 1)
            crossfader = 1 - crossfader
        }
        applyGains()
        onChange?()
    }

    /// A slide's cut: the incoming track can't come in before `earliestEntry`, so slid earlier
    /// than that it starts later in its own track. `wanted` is where it was parked before the cut,
    /// `at` where the cut parked it. Valid only while it's still parked at `at`.
    private var slideCut: (wanted: Double, at: Double)?

    /// Where a slide of the stopped incoming track starts from: where it's parked, or, if an
    /// earlier slide cut its start, where it was parked before that cut. So sliding it later
    /// again gives the cut part back, rather than the track losing its start for good.
    public var incomingSlideFrom: Double {
        let parked = decks[incoming].parkedBeat
        if let c = slideCut, abs(parked - c.at) < 0.01 { return c.wanted }
        return parked
    }

    /// Parks the stopped incoming track on `from` during a slide that started from `wanted`,
    /// remembering the cut when `from` is later (see `incomingSlideFrom`).
    public func parkIncoming(from: Double, wanted: Double) {
        if abs(from - decks[incoming].parkedBeat) > 0.01 { seek(deck: incoming, toBeat: from) }
        slideCut = from > wanted + 0.01 ? (wanted, from) : nil
    }

    ///
    /// `notBefore` replaces `earliestEntry` as the limit (Auto plans on the track's own phrase
    /// lines, which needn't be multiples of 32, and late exits on a bar line): it must still leave
    /// a beat or two to schedule the start.
    public func planIncoming(atBeat beat: Double?, notBefore: Double? = nil) {
        guard let beat else {
            if plannedEntry != nil { plannedEntry = nil; onChange?() }
            return
        }
        guard let earliest = notBefore ?? earliestEntry, decks[incoming].grid != nil, !decks[incoming].isPlaying else { return }
        let b = max(beat, earliest)
        if plannedEntry != b { plannedEntry = b; onChange?() }
    }

    /// Starts the incoming track as the outgoing deck nears the plan; drops a plan that was missed.
    private func checkPlan() {
        guard let p = plannedEntry else { return }
        let out = decks[outgoing]
        guard !decks[incoming].isPlaying, decks[incoming].grid != nil else { plannedEntry = nil; onChange?(); return }
        guard out.isPlaying, let ob = out.currentBeat() else { return }
        if ob >= p { plannedEntry = nil; onChange?(); return }
        // Schedule it two beats ahead (the start is scaled for the incoming deck's rate, see
        // `Deck.play`), and the phase lock does the rest.
        if p - ob <= 2, let host = hostTime(ofBeat: p) { startIncoming(host: host, onBeat: p) }
    }

    /// Play or resume one deck from where it was paused (bar 1 if stopped).
    ///
    /// The outgoing deck plays at its own tempo. The incoming deck, if the outgoing one is
    /// playing, starts synced and lands on the outgoing deck's next beat, so it is never
    /// out of time; otherwise it plays at its own tempo too.
    public func play(deck i: Int) {
        stopTimingTest()
        let d = decks[i]
        resetIfEnded(i)
        guard d.grid != nil, !d.isPlaying else { return }
        let from = d.pausedBeat ?? d.cueBeat
        if i == incoming { plannedEntry = nil }
        if i == incoming, syncOn, decks[outgoing].isPlaying, let outBPM = decks[outgoing].playingBPM, let g = d.grid,
           let (host, beat) = hostTime(ofNextBoundary: 1) {
            baseRatio = outBPM / g.bpm
            phaseIntegral = 0
            d.timePitch.rate = Float(baseRatio)
            lockedDeck = i
            d.play(fromBeat: from.rounded(), atHostTime: host)   // whole beat, so it lands on the beat
            incomingStartBeat = beat
        } else {
            // Its own tempo, unless it's the outgoing deck with the incoming one synced to it.
            if i == incoming || !decks[incoming].isPlaying { d.timePitch.rate = 1 }
            if lockedDeck == i { lockedDeck = nil }
            d.play(fromBeat: from, atHostTime: nil)
        }
        d.pausedBeat = nil
        checkSoloSwap()
        onChange?()
    }

    /// Starts every loaded deck that isn't playing, each from where it is paused (or its cue point).
    ///
    /// With both decks stopped they start at the same instant, a moment from now, with the
    /// incoming deck nudged to a whole-beat offset so their beats line up, and synced to the
    /// outgoing deck's tempo when SYNC is on. If one deck already plays, the other joins it on
    /// its next beat, as PLAY does.
    public func playAll() {
        stopTimingTest()
        previewing.removeAll()
        for i in decks.indices { resetIfEnded(i) }
        let out = decks[outgoing], inc = decks[incoming]
        guard !out.isPlaying, !inc.isPlaying, let og = out.grid, let ig = inc.grid else {
            for i in decks.indices where decks[i].grid != nil && !decks[i].isPlaying { play(deck: i) }
            return
        }
        let outFrom = out.pausedBeat ?? out.cueBeat
        // With a plan, only the outgoing deck starts; the incoming one comes in on the plan.
        if let p = plannedEntry, p > outFrom + 0.01 { play(deck: outgoing); return }
        plannedEntry = nil
        let inFrom = inc.pausedBeat ?? inc.cueBeat
        // Same fraction of a beat as the outgoing deck, so the two beat grids line up.
        let frac = outFrom - floor(outFrom)
        let inStart = max(0, (inFrom - frac).rounded() + frac)
        out.timePitch.rate = 1
        if syncOn {
            baseRatio = og.bpm / ig.bpm
            phaseIntegral = 0
            inc.timePitch.rate = Float(baseRatio)
            lockedDeck = incoming
        } else {
            inc.timePitch.rate = 1
            lockedDeck = nil
        }
        // Far enough ahead that both players are scheduled before the first one sounds. Both are
        // stopped, so neither clock has a drift worth reading (a stopped player's is stale): they
        // take the same time on their own clocks, which lines them up.
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.08)
        out.play(fromBeat: outFrom, atHostTime: host, onOwnClock: true)
        inc.play(fromBeat: inStart, atHostTime: host, onOwnClock: true)
        out.pausedBeat = nil
        inc.pausedBeat = nil
        incomingStartBeat = outFrom
        checkSoloSwap()
        onChange?()
    }

    // MARK: CUE (CDJ behaviour)

    /// CUE pressed. Playing: back to the cue point and pause. Paused away from the cue point:
    /// set the cue point here (snapped to the nearest beat). Paused on the cue point: preview
    /// from it until CUE is released.
    public func cueDown(deck i: Int) {
        let d = decks[i]
        guard d.grid != nil else { return }
        if d.isPlaying {
            d.stop()
            d.pausedBeat = nil
            if i == incoming { incomingStartBeat = nil; incomingStopped() }
        } else {
            let pos = d.pausedBeat ?? d.cueBeat
            if abs(pos - d.cueBeat) > 0.05 {
                d.cueBeat = max(0, pos.rounded())
                d.pausedBeat = nil
            } else {
                previewing.insert(i)
                d.pausedBeat = nil
                play(deck: i)
            }
        }
        checkSoloSwap()
        onChange?()
    }

    /// CUE released: a preview stops and returns to the cue point.
    public func cueUp(deck i: Int) {
        guard previewing.remove(i) != nil else { return }
        let d = decks[i]
        d.stop()
        d.pausedBeat = nil
        if i == incoming { incomingStartBeat = nil; incomingStopped() }
        checkSoloSwap()
        onChange?()
    }

    /// PLAY pressed while CUE is held: keep playing after CUE is released (CDJ behaviour).
    public func keepPreviewPlaying(deck i: Int) { previewing.remove(i); onChange?() }

    // MARK: SYNC

    public func setSync(_ on: Bool) {
        syncOn = on
        if on { matchIncomingTempo() } else { decks[incoming].timePitch.rate = 1; lockedDeck = nil }
        onChange?()
    }

    /// With SYNC on, sets the incoming deck to the master's tempo (playing or not).
    private func matchIncomingTempo() {
        let inc = decks[incoming]
        guard syncOn, let outBPM = decks[outgoing].playingBPM, let g = inc.grid else { return }
        baseRatio = outBPM / g.bpm
        phaseIntegral = 0
        inc.timePitch.rate = Float(baseRatio)
    }

    /// Jog a stopped deck to a beat (it plays from there; CUE then sets the cue point there).
    /// Does nothing while the deck plays, so a jog can never knock a playing track out of sync.
    public func seek(deck i: Int, toBeat beat: Double) {
        let d = decks[i]
        guard let g = d.grid, !d.isPlaying else { return }
        d.pausedBeat = min(max(0, beat), g.beat(atSeconds: g.duration) - 1)
        onChange?()
    }

    /// Pause one deck, remembering its position (a deck that played to its end goes back to its cue point).
    public func pause(deck i: Int) {
        let d = decks[i]
        guard d.isPlaying else { return }
        d.pausedBeat = d.hasEnded ? nil : d.currentBeat()
        d.stop()
        if i == incoming { incomingStartBeat = nil; incomingStopped() }
        checkSoloSwap()
        onChange?()
    }

    /// Stop one deck and return it to its cue point (bar 1 unless one was set).
    public func stop(deck i: Int) {
        let d = decks[i]
        let wasPlaying = d.isPlaying
        d.stop()
        d.pausedBeat = nil
        if i == incoming { incomingStartBeat = nil; if wasPlaying { incomingStopped() } }
        checkSoloSwap()
        onChange?()
    }

    /// A deck that has played to its end (`Deck.hasEnded`) stops, back on its cue point, so PLAY
    /// starts it again. Its clock ran on until now for the coach and Auto.
    private func resetIfEnded(_ i: Int) {
        let d = decks[i]
        guard d.hasEnded else { return }
        d.stop()
        d.pausedBeat = nil
        if i == incoming { incomingStartBeat = nil; incomingStopped() }
    }

    /// The incoming deck stopped (pause, stop, CUE, a new track) while the outgoing one plays: the
    /// handoff in progress is dropped, unscored, and its queued finish with it, so the outgoing deck
    /// keeps playing. At the handoff level the lanes glide back to the outgoing deck, so it plays in
    /// full: on the stopped deck's side, a lane would be silence.
    private func incomingStopped() {
        cancelFinish()
        guard !mixerMode, decks[outgoing].isPlaying else { return }
        coach.cancel()
        let home = laneEnd(forDeck: outgoing)
        for b in Band.allCases where lanes[b] != home { rampLane(b, to: home, over: 0.25) }
    }

    public func stopAll() {
        recorder.stop()
        stopTimingTest()
        previewing.removeAll()
        for i in decks.indices { cancelBrake(deck: i) }
        for d in decks { d.stop(); d.pausedBeat = nil }
        tempoGlide = nil
        incomingStartBeat = nil
        cancelFinish()
        coach.cancel()
        let end = laneEnd(forDeck: outgoing)
        for b in Band.allCases { cancelLaneMoves(b) }
        lanes = [.low: end, .mid: end, .high: end]
        applyGains()
        updateDelay(reset: true)
        onChange?()
    }

    /// How the mixer starts a practice run: which control keeps the incoming deck silent.
    public enum PracticeMixerStart {
        /// The incoming deck's channel fader is down; the crossfader is centred.
        case fader
        /// Both faders are up; the crossfader is on the outgoing deck's side.
        case crossfader
    }

    /// Sets both decks up for practising a transition: stops everything (as `stopAll`), parks
    /// the outgoing deck on the phrase line that leaves `phrasesLeft` phrases or a little more before
    /// its end, and makes that its cue point, then puts the incoming deck at bar 1. Both sit
    /// on phrase lines, so Play all and Next phrase start them in phrase, and Stop all comes back here.
    ///
    /// At the mixer level the mixer starts over too: every EQ in the centre, the outgoing deck
    /// fully up and the incoming one silent, by its fader or the crossfader (`mixerStart`).
    /// At the handoff level the mixer is bypassed and held neutral, so it's left alone.
    public func parkForPractice(phrasesLeft: Int = 4, mixerStart: PracticeMixerStart = .fader) {
        stopAll()
        plannedEntry = nil
        resetEffects()
        if mixerMode {
            eq = [[.low: 0.5, .mid: 0.5, .high: 0.5], [.low: 0.5, .mid: 0.5, .high: 0.5]]
            switch mixerStart {
            case .fader:
                volumes[outgoing] = 1
                volumes[incoming] = 0
                crossfader = 0.5
            case .crossfader:
                volumes = [1, 1]
                crossfader = laneEnd(forDeck: outgoing)
            }
            applyGains()
            onChange?()
        }
        let out = decks[outgoing], inc = decks[incoming]
        guard let og = out.grid, inc.grid != nil else { return }
        let total = og.beat(atSeconds: og.duration)
        out.cueBeat = max(0, floor((total - Double(32 * phrasesLeft)) / 32) * 32)
        inc.cueBeat = 0
        onChange?()
    }

    // MARK: Handoff lanes

    /// Moves a lane. Ignored at the **mixer** blend level, where the lanes are bypassed.
    public func setLane(_ band: Band, _ value: Double) {
        guard !mixerMode else { return }
        cancelLaneMoves(band)   // a hand on the lane cancels a Flick that hasn't landed yet
        moveLane(band, value)
    }

    private func moveLane(_ band: Band, _ value: Double) {
        guard !mixerMode else { return }
        lanes[band] = min(1, max(0, value))
        applyGains()
        coachSample()
        checkFinish()
        onChange?()
    }

    /// A flick: the band jumps to `target` (0 = A, 1 = B). At the **snap** timing level it
    /// lands exactly on the outgoing deck's next bar; at **free** it lands now, over a
    /// `freeFlickRamp` ramp so it doesn't click. Ignored at the mixer blend level.
    public func flick(_ band: Band, to target: Double) {
        guard !mixerMode else { return }
        if ladder.timing == .free { rampLane(band, to: target, over: Self.freeFlickRamp); return }
        guard let timing = heardTime(ofNextBoundary: 4) else { setLane(band, target); return }
        // The gains are set on a precise timer thread, exactly at the bar (less the render lead);
        // the lane state catches up on the main queue just after. A hand on the lane before then
        // (`setLane`, which bumps the generation) cancels the flick.
        rampGeneration[band, default: 0] += 1
        let gen = rampGeneration[band] ?? 0
        let lead = timing.lead
        let token = flickTokens.withLock { t -> Int in t[band] = gen; return gen }
        let deckA = decks[0], deckB = decks[1]
        atPrecise(hostTime: timing.host, lead: lead) { [weak self] in
            guard let self, self.flickTokens.withLock({ $0[band] == token }) else { return }
            let trim = self.laneTrim.withLock { $0[band] ?? 1 }
            deckA.setGain(Float(cos(target * .pi / 2) * trim), band: band)
            deckB.setGain(Float(sin(target * .pi / 2) * trim), band: band)
            DispatchQueue.main.async {
                guard self.rampGeneration[band] == gen else { return }
                self.moveLane(band, target)
            }
        }
    }

    /// The flick each band is waiting to land (its generation). Read on the timing thread.
    private let flickTokens = Locked<[Band: Int]>([:])

    /// Cancels a lane's moves still on their way: a free Flick's ramp, and a snapped Flick whose
    /// gains are queued on the timing thread for the bar. Anything that puts the lanes somewhere
    /// new calls it, so a late Flick can't leave the gains disagreeing with the lanes.
    private func cancelLaneMoves(_ band: Band) {
        rampGeneration[band, default: 0] += 1
        flickTokens.withLock { $0[band] = nil }
    }

    /// Moves a lane to `target` in a few steps over `seconds`.
    private func rampLane(_ band: Band, to target: Double, over seconds: Double) {
        let from = lanes[band] ?? 0
        cancelLaneMoves(band)
        let gen = rampGeneration[band]
        let steps = 5
        for k in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds * Double(k) / Double(steps)) { [weak self] in
                guard let self, self.rampGeneration[band] == gen else { return }
                self.moveLane(band, from + (target - from) * Double(k) / Double(steps))
            }
        }
    }

    /// Back to the last stable mix: everything on the outgoing deck. Ignored at the mixer level.
    public func backToStable() {
        guard !mixerMode else { return }
        for b in Band.allCases { lanes[b] = laneEnd(forDeck: outgoing); cancelLaneMoves(b) }
        cancelFinish()
        coach.cancel()
        applyGains()
        onChange?()
    }

    private func applyGains() {
        let mixer = mixerMode
        let trim = laneTrim.withLock { $0 }
        for b in Band.allCases {
            let x = lanes[b] ?? 0
            // Handoff: the lanes, equal power (A = cos, B = sin), at the level carried over from the
            // mixer (see `handOverToLanes`). Mixer: the lanes are bypassed.
            let t = trim[b] ?? 1
            let lane = mixer ? [1.0, 1.0] : [cos(x * .pi / 2) * t, sin(x * .pi / 2) * t]
            for i in 0..<2 {
                let eqG = mixer ? Self.eqGain(eq[i][b] ?? 0.5) : 1
                decks[i].setGain(Float(lane[i] * eqG), band: b)
            }
        }
        // Handoff: the mixer is held neutral, so both decks are at full volume.
        let xf = mixer ? Self.crossfaderGains(crossfader) : (a: 1.0, b: 1.0)
        decks[0].setVolume(Float((mixer ? Self.faderGain(volumes[0]) : 1) * xf.a))
        decks[1].setVolume(Float((mixer ? Self.faderGain(volumes[1]) : 1) * xf.b))
    }

    // MARK: Skill ladder

    /// Puts one technique on a level (see `SkillLadder`).
    public func setLevel(_ level: SkillLevel) {
        var next = ladder
        next.set(level)
        setLadder(next)
    }

    /// Changes the user's levels. Changing the **blend** level hands the current sound
    /// over to the other layer, so nothing jumps:
    ///
    /// - **Handoff → mixer**: each deck's EQ is set to the gain its lane was giving that
    ///   band (a lane on A gives A unity and B a kill; half-way gives both −3 dB). Faders
    ///   stay full and the crossfader centred, as the handoff held them. Gains below the
    ///   EQ's lowest step (about −29 dB) round to a kill or that step.
    /// - **Mixer → handoff**: each lane is set to the balance between the decks the mixer
    ///   was giving that band (EQ × fader × crossfader), counting only decks that are
    ///   playing. A lane holds only the balance between A and B, so the level the mixer gave
    ///   that band (both faders down, a band turned down on both decks) carries over as a trim
    ///   that glides back to full over `trimGlide` seconds: no jump, and the handoff level, which
    ///   has no level controls, ends up at full. A band that is silent on every playing deck goes
    ///   to a stopped deck's side (or to the outgoing side if nothing is playing). Then the mixer
    ///   resets to neutral.
    public func setLadder(_ next: SkillLadder) {
        let wasMixer = mixerMode
        ladder = next
        if wasMixer != mixerMode {
            for b in Band.allCases { cancelLaneMoves(b) }
            cancelFinish()
            if mixerMode { handOverToMixer() } else { handOverToLanes() }
        }
        applyGains()
        if !mixerMode { checkFinish() }
        checkSoloSwap()
        onChange?()
    }

    private func handOverToMixer() {
        let trim = laneTrim.withLock { t -> [Band: Double] in let old = t; t = [:]; return old }
        trimGeneration += 1
        for b in Band.allCases {
            let x = lanes[b] ?? 0, t = trim[b] ?? 1
            eq[0][b] = Self.eqPosition(forGain: cos(x * .pi / 2) * t)
            eq[1][b] = Self.eqPosition(forGain: sin(x * .pi / 2) * t)
        }
        volumes = [1, 1]
        crossfader = 0.5
    }

    /// How long the level carried over from the mixer takes to glide back to full (see `setLadder`).
    public static let trimGlide = 2.0

    /// Glides `laneTrim` from where `handOverToLanes` set it back to 1, in small steps.
    private func glideTrim() {
        trimGeneration += 1
        let gen = trimGeneration
        let start = laneTrim.withLock { $0 }
        guard start.values.contains(where: { $0 < 0.999 }) else { laneTrim.withLock { $0 = [:] }; return }
        let steps = 60
        for k in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.trimGlide * Double(k) / Double(steps)) { [weak self] in
                guard let self, self.trimGeneration == gen else { return }
                let f = Double(k) / Double(steps)
                self.laneTrim.withLock { t in
                    if k == steps { t = [:] } else { for (b, s) in start { t[b] = s + (1 - s) * f } }
                }
                self.applyGains()
            }
        }
    }

    private func handOverToLanes() {
        let xf = Self.crossfaderGains(crossfader)
        let deckGain = [Self.faderGain(volumes[0]) * xf.a, Self.faderGain(volumes[1]) * xf.b]
        let silentSide = decks.indices.first { !decks[$0].isPlaying } ?? outgoing
        let anyPlaying = decks.contains { $0.isPlaying }
        var trim: [Band: Double] = [:]
        for b in Band.allCases {
            let g = (0..<2).map { decks[$0].isPlaying ? Self.eqGain(eq[$0][b] ?? 0.5) * deckGain[$0] : 0 }
            if g[0] + g[1] > 1e-6 {
                lanes[b] = atan2(g[1], g[0]) / (.pi / 2)
            } else {
                lanes[b] = laneEnd(forDeck: anyPlaying ? silentSide : outgoing)
            }
            // The level the lane can't hold. Nothing playing: nothing to carry.
            let level = min(1, (g[0] * g[0] + g[1] * g[1]).squareRoot())
            if anyPlaying, level < 0.999 { trim[b] = level }
        }
        laneTrim.withLock { $0 = trim }
        glideTrim()
        eq = [[.low: 0.5, .mid: 0.5, .high: 0.5], [.low: 0.5, .mid: 0.5, .high: 0.5]]
        volumes = [1, 1]
        crossfader = 0.5
    }

    /// A deck playing on its own is the master: when the outgoing deck has stopped or paused
    /// and the incoming one plays, they swap roles. Returns whether they did.
    ///
    /// At the handoff level every lane goes over to the new master, so it plays in full
    /// rather than silently, and any handoff in progress is dropped without a report. A CUE
    /// preview there doesn't count: it is a listen, not a new master.
    @discardableResult
    private func checkSoloSwap() -> Bool {
        guard !decks[outgoing].isPlaying, decks[incoming].isPlaying,
              mixerMode || !previewing.contains(incoming) else { return false }
        outgoing = incoming
        incomingStartBeat = nil
        plannedEntry = nil
        settleRate()
        cancelFinish()
        if !mixerMode {
            coach.cancel()
            for b in Band.allCases { lanes[b] = laneEnd(forDeck: outgoing); cancelLaneMoves(b) }
            applyGains()
        }
        return true
    }

    // MARK: Mixer (EQ, channel faders, crossfader)

    /// Sets one EQ control, 0...1 (0 = kill, 0.5 = unity, 1 = +6 dB). Ignored at the handoff level.
    public func setEQ(deck i: Int, band: Band, _ value: Double) {
        guard mixerMode, decks.indices.contains(i) else { return }
        eq[i][band] = min(1, max(0, value))
        applyGains()
        onChange?()
    }

    /// Sets a channel fader, 0...1 (1 = full). Ignored at the handoff level.
    public func setVolume(deck i: Int, _ value: Double) {
        guard mixerMode, decks.indices.contains(i) else { return }
        volumes[i] = min(1, max(0, value))
        applyGains()
        onChange?()
    }

    /// Sets the crossfader, 0 (A) ... 0.5 (both full) ... 1 (B). Ignored at the handoff level.
    public func setCrossfader(_ value: Double) {
        guard mixerMode else { return }
        crossfader = min(1, max(0, value))
        applyGains()
        onChange?()
    }

    /// Range of the EQ's lower half: from unity down to this many dB just above the kill.
    public static let eqCutRange = 30.0
    /// Boost at the top of the EQ.
    public static let eqMaxBoost = 6.0

    /// EQ control position → linear gain.
    ///
    /// Upper half: 0 dB to +6 dB, linear in dB. Lower half: 0 dB down to −30 dB, linear
    /// in dB, and the bottom 2% of travel is a full kill (silence), like an isolator EQ.
    public static func eqGain(_ v: Double) -> Double {
        let v = min(1, max(0, v))
        if v <= 0.02 { return 0 }
        let db = v >= 0.5 ? (v - 0.5) / 0.5 * eqMaxBoost : (v / 0.5 - 1) * eqCutRange
        return pow(10, db / 20)
    }

    /// Linear gain → the EQ position that gives it (the inverse of `eqGain`). Gains above
    /// +6 dB clamp to the top; gains below the lowest step above the kill (about −29 dB)
    /// round to that step or, below half of it, to the kill.
    public static func eqPosition(forGain g: Double) -> Double {
        if g >= 1 { return min(1, 0.5 + 0.5 * (20 * log10(g)) / eqMaxBoost) }
        let lowest = 0.021
        if g < eqGain(lowest) { return g < eqGain(lowest) / 2 ? 0 : lowest }
        return max(lowest, 0.5 * (1 + 20 * log10(g) / eqCutRange))
    }

    /// Channel fader position → linear gain: a squared taper, so half-way is about −12 dB,
    /// close to the feel of a hardware fader.
    public static func faderGain(_ v: Double) -> Double {
        let v = min(1, max(0, v))
        return v * v
    }

    /// Crossfader position → gains for A and B.
    ///
    /// Both decks are at full volume in the centre. Moving towards one side fades the
    /// other deck out over that half of the travel with an equal-power (quarter-sine)
    /// curve: smooth, with no dip in the middle and no click at the ends.
    public static func crossfaderGains(_ x: Double) -> (a: Double, b: Double) {
        let x = min(1, max(0, x))
        let a = x <= 0.5 ? 1 : cos((x - 0.5) * .pi)   // 1 at the centre, 0 at B's end
        let b = x >= 0.5 ? 1 : sin(x * .pi)           // 0 at A's end, 1 at the centre
        return (a, b)
    }

    /// Lane value meaning "all on this deck": 0 for A, 1 for B.
    public func laneEnd(forDeck i: Int) -> Double { i == 0 ? 0 : 1 }

    private var allOnIncoming: Bool {
        let end = laneEnd(forDeck: incoming)
        return Band.allCases.allSatisfy { abs((lanes[$0] ?? 0) - end) <= 0.001 }
    }

    private func checkFinish() {
        guard !finishScheduled, allOnIncoming,
              decks[incoming].isPlaying,
              let timing = heardTime(ofNextBoundary: 4) else { return }
        finishScheduled = true
        finishGeneration += 1
        let generation = finishGeneration, out = outgoing
        // The old track stops as the next bar is heard, unless the handoff was called off meanwhile
        // (`cancelFinish`): the same decks, the incoming one still playing, every lane still over.
        Self.fire(at: timing.host, lead: timing.lead, on: .main) {
            guard generation == self.finishGeneration else { return }
            self.finishScheduled = false
            guard !self.mixerMode, self.outgoing == out, self.decks[self.incoming].isPlaying,
                  self.allOnIncoming else { return }
            self.coachSample()
            let report = self.coach.finish(atBeat: timing.beat)
            // The old track pauses on the bar it stopped at, so its deck shows where it got to
            // and PLAY (or bringing it back in) carries on from there rather than from bar 1.
            let old = self.decks[self.outgoing]
            old.stop()
            if let g = old.grid { old.pausedBeat = min(timing.beat, g.beat(atSeconds: g.duration) - 1) }
            self.outgoing = self.incoming
            self.incomingStartBeat = nil
            self.plannedEntry = nil
            self.settleRate()
            // Lanes stay where they are: the new outgoing deck is now fully up.
            self.onChange?()
            if let report { self.onHandoffReport?(report) }
        }
    }

    /// Drops a finish queued by `checkFinish`.
    private func cancelFinish() {
        finishGeneration += 1
        finishScheduled = false
    }

    // MARK: Handoff coach

    /// Starts, follows and ends the coach's handoff. Called every tick.
    private func coachTick() {
        let out = decks[outgoing], inc = decks[incoming]
        guard !mixerMode, out.isPlaying, inc.isPlaying, let g = out.grid, let ob = out.heardBeat() else {
            if coach.active, !finishScheduled { coach.cancel() }
            return
        }
        if !coach.active {
            // The incoming track has started (not just been scheduled to).
            guard let s = incomingStartBeat, ob >= s else { return }
            coach.begin(entryBeat: s, timing: ladder.timing)
        }
        let end = g.beat(atSeconds: g.duration)
        if ob >= end {
            // The old track has ended (its player runs on in silence), mid-blend or even before
            // the new one came in (Next phrase waits for a phrase line past the end). Score it
            // once: clearing the start beat stops a new handoff beginning on the next tick.
            if let r = coach.ranOut(atBeat: ob, trackEndBeat: end) { onHandoffReport?(r) }
            incomingStartBeat = nil
            return
        }
        coachSample()
    }

    /// Tells the coach where the lanes are, as the music is heard.
    private func coachSample() {
        guard coach.active, let g = decks[outgoing].grid, let ob = decks[outgoing].heardBeat() else { return }
        let toB = incoming == 1
        var progress: [Band: Double] = [:]
        for b in Band.allCases { let x = lanes[b] ?? 0; progress[b] = toB ? x : 1 - x }
        coach.sample(beat: ob, progress: progress, secondsPerBeat: g.secondsPerBeat / Double(decks[outgoing].timePitch.rate))
    }

    // MARK: Phase lock

    /// Base tempo ratio for the incoming deck, before phase correction.
    private var baseRatio: Double = 1
    private var phaseIntegral: Double = 0
    /// Latest phase error in beats (positive = incoming is behind), for display and tests.
    public private(set) var phaseError: Double = 0

    /// Keeps the incoming deck's beats on the outgoing deck's beats.
    ///
    /// The time-stretcher doesn't play at exactly the rate it is given (about 0.1% off
    /// in testing), so a fixed ratio drifts. This proportional-integral loop measures the
    /// offset to the nearest whole beat and trims the incoming rate by at most ±1%.
    /// Call it regularly (the app calls it 30 times a second).
    public func syncTick(interval dt: Double) {
        if checkSoloSwap() { onChange?() }
        checkPlan()
        stepTempoGlide(interval: dt)
        coachTick()
        for d in decks where d.echoOn && !d.braking { d.applyEchoTime() }
        let inc = decks[incoming], out = decks[outgoing]
        // A brake changes the rate on purpose: leave both decks alone until it's over.
        guard syncOn, !inc.braking, !out.braking, inc.isPlaying, out.isPlaying, incomingStartBeat == nil || (outgoingBeat() ?? 0) >= (incomingStartBeat ?? 0),
              let ib = inc.currentBeat(), let ob = out.currentBeat(), ib >= 0 else { return }
        let diff = ob - ib
        let e = diff - diff.rounded()
        phaseError = e
        phaseIntegral = max(-5, min(5, phaseIntegral + e * dt))
        // Gains for a damping ratio of about 0.75 and ~3 s settling at ~2 beats a second.
        let correction = max(-0.01, min(0.01, 0.3 * e + 0.08 * phaseIntegral))
        inc.timePitch.rate = Float(baseRatio * (1 + correction))
    }

    /// The new outgoing deck (it was the incoming one, synced) has nobody to follow now: it plays
    /// on at its synced tempo without the phase lock's correction (up to ±1%, frozen wherever the
    /// lock last left it), so its tempo is exactly the one the set was at. With key lock the step
    /// is inaudible. A deck that started unsynced (SYNC off) keeps its own rate.
    private func settleRate() {
        let d = decks[outgoing]
        if lockedDeck == outgoing, !d.braking, d.isPlaying, abs(Double(d.timePitch.rate) / baseRatio - 1) <= 0.0101 {
            d.timePitch.rate = Float(baseRatio)
        }
        lockedDeck = nil
        phaseIntegral = 0
    }

    /// The deck the phase lock is holding to `baseRatio` (the incoming one, started synced).
    private var lockedDeck: Int?

    // MARK: Tempo glide

    /// A glide of the outgoing deck's tempo (see `glideTempo`).
    private var tempoGlide: (deck: Int, from: Double, to: Double, beats: Double, done: Double)?

    /// Glides deck `i`'s playing rate to `rate` (1 = its own tempo) over `beats` of its beats, in
    /// steps too small to hear (key lock keeps the pitch). For **Auto**: after each handoff it takes
    /// the playing track back towards its own tempo, so tempo changes don't stack up track after
    /// track. Moves only while the deck plays on its own: with the other deck playing (a blend, which
    /// syncs to this one) it holds, and carries on afterwards. A brake, a load, `stopAll` or another
    /// glide ends it.
    public func glideTempo(deck i: Int, toRate rate: Double, overBeats beats: Double) {
        let d = decks[i]
        guard decks.indices.contains(i), beats > 0, d.grid != nil else { return }
        tempoGlide = (i, Double(d.timePitch.rate), rate, beats, 0)
    }

    /// The rate deck `i` is gliding to, if a glide is under way.
    public func glideTarget(deck i: Int) -> Double? { tempoGlide.flatMap { $0.deck == i ? $0.to : nil } }

    public func cancelTempoGlide() { tempoGlide = nil }

    /// One step of the glide, from `syncTick`.
    private func stepTempoGlide(interval dt: Double) {
        guard var g = tempoGlide else { return }
        let d = decks[g.deck]
        guard d.grid != nil, d.isPlaying, !d.braking, g.deck == outgoing else { tempoGlide = nil; return }
        guard !decks[1 - g.deck].isPlaying, let grid = d.grid else { return }   // a blend: hold
        // Beats go by at the playing rate; the glide is linear in beats.
        g.done += dt * Double(d.timePitch.rate) / grid.secondsPerBeat
        let f = min(1, g.done / g.beats)
        d.timePitch.rate = Float(g.from + (g.to - g.from) * f)
        tempoGlide = f >= 1 ? nil : g
        // The waiting deck follows, so its tempo shows (and starts) synced to the new one.
        if !decks[incoming].isPlaying { matchIncomingTempo() }
    }

    // MARK: Level trim

    /// Sets a deck's level trim in dB (clamped to ±12): a gain on its bands, on top of the lanes or
    /// the EQ, so it holds at every blend level. **Auto** uses it to match an incoming track's
    /// loudness to the playing one. It stays with the deck (the track keeps its level when it
    /// becomes the outgoing one, and when Auto stops) until another track is loaded there, which
    /// puts it back to 0 dB.
    public func setTrim(deck i: Int, dB: Double) {
        guard decks.indices.contains(i) else { return }
        decks[i].trim = Float(pow(10, min(12, max(-12, dB)) / 20))
        applyGains()
        onChange?()
    }

    /// A deck's level trim in dB.
    public func trimDB(deck i: Int) -> Double { 20 * log10(Double(decks[i].trim)) }

    // MARK: Timing

    /// Host time at which the outgoing deck reaches beat `target`, or nil if it's stopped or past it.
    /// A true system-clock time (see `renderAnchor`), as `Deck.play(fromBeat:atHostTime:)` takes it.
    public func hostTime(ofBeat target: Double) -> UInt64? {
        let out = decks[outgoing]
        guard let g = out.grid, let (beat, host) = renderAnchor(deck: outgoing) else { return nil }
        guard target > beat else { return nil }
        let wallSeconds = (target - beat) * g.secondsPerBeat / Double(out.timePitch.rate)
        return host + AVAudioTime.hostTime(forSeconds: wallSeconds)
    }

    /// Deck `i`'s beat at its last render, and when that render is due on the true system clock:
    /// the player's own timestamp, less how far its clock has drifted from the output's. Each
    /// player's timestamps drift from the system clock, and at their own pace (about 1 ms for every
    /// second played, measured, more for a deck running fast): a start planned on the outgoing
    /// deck's clock and read on the incoming deck's came in a quarter of a beat out after a few
    /// minutes. `Deck.play` turns the time back into its own player's clock.
    private func renderAnchor(deck i: Int) -> (beat: Double, host: UInt64)? {
        let d = decks[i]
        guard let g = d.grid, let p = d.position(), p.renderTime.isHostTimeValid else { return nil }
        let host = UInt64(Int64(bitPattern: p.renderTime.hostTime) - d.clockDrift())
        return (g.beat(atSeconds: p.seconds), host)
    }

    /// Host time and beat index of the outgoing deck's next multiple of `every` beats.
    public func hostTime(ofNextBoundary every: Double) -> (UInt64, Double)? {
        let out = decks[outgoing]
        guard let g = out.grid, let (beat, host) = renderAnchor(deck: outgoing) else { return nil }
        let target = (floor(beat / every) + 1) * every
        let wallSeconds = (target - beat) * g.secondsPerBeat / Double(out.timePitch.rate)
        return (host + AVAudioTime.hostTime(forSeconds: wallSeconds), target)
    }

    /// When the outgoing deck's next boundary is **heard**, as a true system-clock host time, and
    /// how early a gain change must be made to land on it: (host, lead seconds, target beat).
    ///
    /// Not `hostTime(ofNextBoundary:)`: a 44.1 kHz player's render timestamps drift against the
    /// system clock (about 1.5 ms a second, measured) when the output runs at 48 kHz. That's fine
    /// for `AVAudioPlayerNode.play(at:)`, which uses the same drifting clock, but timers need the
    /// real one. The output node's timestamps are true: each is when that buffer is heard.
    /// The time-stretcher delays the sound by its own latency, so the bar is heard that much later.
    func heardTime(ofNextBoundary every: Double) -> (host: UInt64, lead: Double, beat: Double)? {
        heardTime(deck: outgoing, ofNextBoundary: every)
    }

    /// `heardTime(ofNextBoundary:)` on any deck's own beats.
    func heardTime(deck i: Int, ofNextBoundary every: Double) -> (host: UInt64, lead: Double, beat: Double)? {
        let out = decks[i]
        guard let g = out.grid, let p = out.position(),
              let o = engine.outputNode.lastRenderTime, o.isHostTimeValid else { return nil }
        let beat = g.beat(atSeconds: p.seconds)
        let target = (floor(beat / every) + 1) * every
        let wall = (target - beat) * g.secondsPerBeat / Double(out.timePitch.rate) + out.timePitch.latency
        // A change made now is heard from the next buffer on: as far ahead as the last buffer
        // was rendered of being heard.
        let now = mach_absolute_time()
        let ahead = o.hostTime > now ? AVAudioTime.seconds(forHostTime: o.hostTime - now) : 0
        return (o.hostTime + AVAudioTime.hostTime(forSeconds: wall), ahead + renderLead, target)
    }

    /// Current beat on the outgoing deck.
    public func outgoingBeat() -> Double? { decks[outgoing].currentBeat() }


    /// Runs a block on the timing thread `lead` seconds before `host` (see `heardTime`).
    /// Only touch thread-safe things in the block (node volumes); hop to main for state.
    private func atPrecise(hostTime host: UInt64, lead: Double, _ block: @escaping () -> Void) {
        Self.fire(at: host, lead: lead, on: Self.timingQueue, block)
    }

    private static let timingQueue = DispatchQueue(label: "tj.timing", qos: .userInteractive)

    /// `asyncAfter` lets the system move a timer by up to ~10% of its delay (100+ ms on a bar), so
    /// beat-timed actions use a strict timer source with no leeway instead.
    static func fire(at host: UInt64, lead: Double, on queue: DispatchQueue, _ block: @escaping () -> Void) {
        let now = mach_absolute_time()
        let delay = max(0, (host > now ? AVAudioTime.seconds(forHostTime: host - now) : 0) - lead)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now() + delay, leeway: .nanoseconds(0))
        timer.setEventHandler {
            block()
            timer.setEventHandler(handler: nil)   // break the timer ↔ handler cycle
            timer.cancel()
        }
        timer.resume()
    }

    /// Extra lead (seconds) for beat-timed gain changes, on top of the measured render-ahead.
    /// Tuned with scripts/flick_timing.sh.
    public var renderLead: Double = 0
}

/// A value guarded by a lock, for state shared between the main and timing threads.
final class Locked<T> {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

