import AVFoundation
import Foundation

/// Per-deck effects: a filter, a beat-synced echo (with an echo out), and a vinyl-style brake.
///
/// The units are wired into each deck once (see `Deck`), after the deck's volume, so they work
/// the same at the handoff and the mixer level, and an echo rings on after its track stops.
/// Echo out and brake both end in a pause, so the usual rule follows: if the other deck is
/// playing, it becomes the master (and at the handoff level every lane goes over to it).
extension MixEngine {
    /// Sets a deck's filter: −1 low-pass (only the bass left) … 0 off … 1 high-pass (only the hats).
    /// With `glide`, a jump is swept over instead of taken at once (see `Deck.glideFilter`): a
    /// phone's filter springs back to off when it's let go, and a sudden cutoff change clicks.
    public func setFilter(deck i: Int, _ v: Double, glide: Bool = false) {
        guard decks.indices.contains(i) else { return }
        if glide { decks[i].glideFilter(to: v) { [weak self] in self?.onChange?() } }
        else { decks[i].filterTarget = min(1, max(-1, v)); decks[i].applyFilter(v) }
        onChange?()
    }

    /// Turns a deck's echo on or off. Off stops taking in sound; what's already echoing rings out.
    public func setEcho(deck i: Int, _ on: Bool) {
        guard decks.indices.contains(i) else { return }
        let d = decks[i]
        guard !d.echoingOut else { return }
        d.echoOn = on
        d.echoGeneration += 1
        if on { d.echo.feedback = Deck.echoFeedback; d.applyEchoTime() }
        d.applyEchoSend()
        onChange?()
    }

    /// How long a deck's echo repeats take, in beats (½, 1 or 2 make musical sense).
    public func setEchoBeats(deck i: Int, _ beats: Double) {
        guard decks.indices.contains(i), beats > 0 else { return }
        decks[i].echoBeats = beats
        decks[i].applyEchoTime()
        onChange?()
    }

    /// Echo out: the echo comes on now, the track stops on its next beat, and the echoes ring
    /// out over the silence (or under the other track). A way to end a track cleanly at any time.
    /// `every`: stop on the next multiple of that many beats instead (4 = the next bar line, as
    /// **Auto**'s echo cut uses it).
    public func echoOut(deck i: Int, every beats: Double = 1) {
        guard decks.indices.contains(i) else { return }
        let d = decks[i]
        guard d.isPlaying, !d.echoingOut, !d.braking, let timing = heardTime(deck: i, ofNextBoundary: beats) else { return }
        d.echoingOut = true
        d.echoOn = true
        d.echo.feedback = Deck.echoOutFeedback
        d.applyEchoTime()
        d.echoGeneration += 1
        let started = d.echoGeneration
        d.applyEchoSend()
        onChange?()
        Self.fire(at: timing.host, lead: timing.lead, on: .main) { [weak self] in
            guard let self, d.echoingOut, d.echoGeneration == started else { return }
            self.pause(deck: i)
            // Nothing new goes in; the echoes already going round fade by themselves.
            d.echoOn = false
            d.echoingOut = false
            d.applyEchoSend()
            self.onChange?()
            let gen = d.echoGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                if d.echoGeneration == gen, !d.echoOn { d.echo.feedback = Deck.echoFeedback }
            }
        }
    }

    /// A new track is going into the deck: an echo out still waiting for its beat would stop the
    /// new track instead, so it's dropped, the send follows the Echo button again, and the old
    /// track's echoes are cut when the new one starts.
    func cancelEchoOut(deck i: Int) {
        let d = decks[i]
        d.echoGeneration += 1
        if d.echoingOut { d.echoOn = false }   // as when an echo out ends
        d.echoingOut = false
        d.echo.feedback = Deck.echoFeedback
        d.applyEchoSend()
        d.echoTailFromLastTrack = true
    }

    /// Brake: the track slows to a stop over `beats` beats, its pitch falling with it like a
    /// turntable switched off, then pauses there. PLAY carries on from where it stopped.
    public func brake(deck i: Int, beats: Double = 2) {
        guard decks.indices.contains(i) else { return }
        let d = decks[i]
        guard d.isPlaying, !d.braking, !d.echoingOut, let g = d.grid else { return }
        let r0 = d.timePitch.rate
        let seconds = beats * g.secondsPerBeat / Double(r0)
        d.braking = true
        d.rateBeforeBrake = r0
        d.brakeGeneration += 1
        let gen = d.brakeGeneration
        let start = Date()
        onChange?()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            func end() { timer.setEventHandler(handler: nil); timer.cancel() }   // break the timer ↔ handler cycle
            guard let self, d.brakeGeneration == gen else { end(); return }
            let t = Date().timeIntervalSince(start) / seconds
            if t >= 1 {
                end()
                self.pause(deck: i)
                self.cancelBrake(deck: i)
                self.onChange?()
                return
            }
            // A turntable's speed falls evenly; the pitch falls with it (as far as two octaves).
            let speed = max(1.0 / 32, 1 - t)
            d.timePitch.rate = Float(Double(r0) * speed)
            d.timePitch.pitch = Float(max(-2400, 1200 * log2(speed)))
            // Fade the last part, so it stops without a click.
            d.split.outputVolume = Float(t < 0.75 ? 1 : (1 - t) / 0.25)
        }
        timer.resume()
    }

    /// Ends a brake early (a new track, Stop all), putting the rate, pitch and level back.
    func cancelBrake(deck i: Int) {
        let d = decks[i]
        d.brakeGeneration += 1
        guard d.braking else { return }
        if let r0 = d.rateBeforeBrake { d.timePitch.rate = r0 }
        d.rateBeforeBrake = nil
        d.timePitch.pitch = 0
        d.split.outputVolume = 1
        d.braking = false
    }

    /// Every effect off: filter centred, echo off (its repeats cut), no brake.
    public func resetEffects() {
        for (i, d) in decks.enumerated() {
            cancelBrake(deck: i)
            d.filterTarget = 0
            d.applyFilter(0)
            d.echoingOut = false
            d.echoOn = false
            d.echoSend.outputVolume = 0
            d.echo.feedback = Deck.echoFeedback
            d.echo.reset()
            d.echoGeneration += 1
        }
        onChange?()
    }
}
