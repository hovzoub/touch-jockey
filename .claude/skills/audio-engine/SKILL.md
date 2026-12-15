---
name: audio-engine
description: How Touch Jockey's audio engine, beat analysis, sync and mixer gain model work. Use when changing TJCore (MixEngine, Deck, BeatAnalyzer, AnalysisCache, Library) or anything that affects timing, sync or levels.
---

# Touch Jockey audio engine (TJCore)

## Signal path (per deck, `Deck.swift`)

player → `AVAudioUnitTimePitch` (tempo change with key lock) → three parallel band
filters (24 dB/oct: low < 200 Hz, mid, high > 2.5 kHz) → per-band mixer gains → deck
output mixer → effects → program bus.

**Effects** (`Effects.swift`), after the deck's volume so echoes ring on after a stop:
output → filter (`AVAudioUnitEQ`, 2 × 12 dB/oct) → `fxSplit` ⇉ dry → `fxOut`, and
`echoSend` (0 or 0.7) → `AVAudioUnitDelay` (100% wet) → `fxOut`. Wired once in `Deck.wire`
and switched only by parameters: **never connect nodes while the engine runs** (re-wiring
caused uncatchable AVAudioEngine crashes). The echo time follows `playingBPM` in `syncTick`.
Brake ramps the time-pitch's rate and pitch (and fades `split`) on an 8 ms timer, then
pauses; `syncTick` leaves both decks alone while either brakes, and `playingBPM` reports
the rate from before the brake. `scripts/effects_test.sh` measures all of it.

**Set a mixer node's `outputVolume` after attaching it**, never only in `init`: attaching puts it
back to 1. (The echo send set closed in `Deck.init` came out wide open, so every track had
the echo on with its button off; `Deck.wire` closes it now.) Loading a track drops a pending
echo out (it would stop the new track) and cuts the old track's echoes when the new one starts.

## Outputs: speakers and headphones (`AudioOutputs.swift`, `MixEngine` outputs)

```
deck output ──► programBus ──┬──────────────────────────► router in 1–2 ──► speaker channels
                             └─► headProgram ─┐
deck cueSend ─► cueBus ──────────────────────┴─► headBus ─► router in 3–4 ──► headphone channels
```

- The cue send taps each deck after the time-pitch, **before** the bands, lanes and faders, so a
  cued deck is heard in the headphones even while silent in the speakers. `cueMix` 0…1 balances
  `cueBus` (cued decks) against `headProgram` (the speaker mix), both full at the centre.
- **Never split the time-pitch's output to two paths:** it renders twice per cycle and the track
  plays at double speed. The deck splits from a unity mixer (`split`) after it instead. Offline
  rendering doesn't show this; only a live engine does.
- The router is Apple's matrix mixer (`kAudioUnitSubType_MatrixMixer`): 2 stereo inputs, one
  output with every device channel; crosspoints set in `applyRouting` (needs the engine running).
- Headphones on another device: a private aggregate device (speakers keep the clock, headphones
  drift-corrected). Same device with 4+ outputs: channels 3–4.
- **Read the channel count from `outputNode.auAudioUnit.outputBusses[0].format`**
  (`hardwareFormat`). `outputNode.outputFormat(forBus:)` reports only the device's stereo pair.
- A device switch fires `AVAudioEngineConfigurationChange` a moment later, and the engine
  re-wires its last stage to stereo. Within 2 s of `setOutputs` the engine wires again
  (`configurationChanged`); later changes (unplugging) set up the chosen devices from scratch.
- `scripts/outputs_test.sh` checks the levels per channel on a real second output device.

## Skill ladder (`SkillLadder.swift`)

- One level per technique: blend (`handoff`, `mixer`), timing (`snap`, `free`),
  tempo (`sync`). `MixEngine.ladder`, changed with `setLevel` / `setLadder`. The app
  saves it and broadcasts it as `ladder` in `state`.
- A new level: a `SkillLevel` case (in ladder order) with its `technique`, its text in
  `Settings.swift`, and the engine behaviour. Guard behaviour on the level, not on UI.
- **Switching blend level must not jump the sound.** `setLadder` hands over: lanes →
  EQ positions (`eqPosition(forGain:)`), or the mixer's per-band A/B balance (playing
  decks only) → lanes, then the mixer resets. The level the lanes can't hold carries
  over as `laneTrim`, gliding to full over `trimGlide`. `mixer_test.sh` measures the jump.

## Gain model (`MixEngine.applyGains`)

```
                handoff level   mixer level
band gain   =   lane gain       EQ gain                    (each band's mixer node)
deck volume =   1               fader gain × crossfader    (each deck's output node)
```

- **Handoff level:** the mixer is held neutral (stored values too) and `setEQ`,
  `setVolume`, `setCrossfader` are ignored. **Mixer level:** the lanes are bypassed and
  `setLane`, `flick`, `backToStable` are ignored.
- **Lanes**, one per band, run from 0 (deck A) to 1 (deck B), with equal power
  (A = cos, B = sin). The phone moves them. Flick jumps a lane on the next bar
  (`snap`) or now over `freeFlickRamp` (20 ms, `free`); a new `setLane` cancels a ramp.
  Anything that puts the lanes somewhere new calls `cancelLaneMoves`, which also drops a
  snapped Flick's gains queued on the timing thread (else they land after Back to).
- **Calling a handoff off:** the queued finish carries a generation; `cancelFinish` drops it.
  The incoming deck stopping (`incomingStopped`) cancels it and glides the lanes home.
  `scripts/interrupt_test.sh` covers this, load races, SYNC-off starts and ended tracks.
- **Loads:** `MixEngine.load` keeps a generation per deck; an older load that finishes last
  completes with `LoadError.superseded` and leaves the deck alone.
- **A track that plays to its end** keeps `isPlaying` (its clock runs on for the coach and
  Auto) but `hasEnded` is true: the app shows it stopped, and `play` starts it again.
- **EQ** position 0…1: +6 dB at the top, 0 dB at the centre, −30 dB lower down,
  and a kill in the bottom 2%.
- **Fader** taper: position squared. **Crossfader**: both decks full at the centre.
- At the handoff level only the lanes finish a handoff. When every lane reaches the
  incoming deck's side, the outgoing deck stops on the next bar and the roles swap.
  **The lanes stay where they are**, because decks have fixed positions.
- At the mixer level the roles swap when the outgoing deck stops or pauses while the
  incoming deck plays (`checkMixerSwap`, also polled from `syncTick`), so SYNC follows
  the deck you hear.

## Auto's engine hooks

- **Level trim** (`setTrim(deck:dB:)`, `Deck.trim`): multiplies every band gain, so it holds at
  both blend levels and in a snapped Flick (set on the timing thread through `Deck.setGain`).
  A load puts it back to 0 dB. Auto uses it to match loudness; nothing else sets it.
- **Tempo glide** (`glideTempo(deck:toRate:overBeats:)`): stepped from `syncTick`, linear in
  beats; holds while the other deck plays (it would drag the synced one along), ends on a
  brake, load or `stopAll`.
- **After a handoff** (`settleRate`, from `checkFinish` and `checkSoloSwap`): the new outgoing
  deck drops the phase lock's correction and plays at the clean synced ratio, but only if the
  lock was holding it (`lockedDeck`), never a deck started unsynced.
- `planIncoming(atBeat:notBefore:)` lets Auto plan on a track's own phrase lines (they needn't
  be multiples of 32) or on a bar line; `echoOut(deck:every:)` stops on the next bar for an echo cut.
- `TrackStructure`, `AutoTransition`, `Loudness`, `TrackProfiles` derive everything from the
  cached waveform and grid: **don't bump `AnalysisCache.version` for them**. `scripts/structure_test.sh`
  covers them; `scripts/auto_test.sh` covers the engine hooks.

## Timing and sync

- Beat positions come from the player's sample time (`Deck.position()`), converted
  with the track's `BeatGrid`. Scheduled starts (`hostTime(ofBeat:)`, `hostTime(ofNextBoundary:)`)
  are on the **true** system clock: the outgoing player's `lastRenderTime` less its drift from the
  output node's (`Deck.clockDrift()`). `Deck.play(fromBeat:atHostTime:)` turns that back into its
  own player's clock: it adds that player's drift, and scales the lead by its stretch rate (the
  player sits before the time-stretcher, so its clock runs at that rate). Each player's clock drifts
  at its own pace, so planning on one deck's clock and starting on the other's came in up to a
  quarter of a beat out after a few minutes; without the rate scaling, a start a phrase ahead came
  in 0.25 beats early per 1% of tempo difference. The muted engine tests don't show the rate effect:
  check starts in the app (the phase error just after the incoming deck starts).
- **SYNC** sets the incoming deck's rate to the master's BPM ÷ its own. The time-stretcher
  runs about 0.1% off the rate it's given, so `syncTick` runs a PI phase lock at 30 Hz
  (gains 0.3 / 0.08, correction clamped to ±1%). It locks in about 3 s, to within
  0.001 beats. Re-test alignment after changing it.
- **Timers aimed at a beat** (a snapped Flick, the handoff's final stop) use
  `heardTime(ofNextBoundary:)` and `fire(at:lead:on:)`, never `asyncAfter` (it may move a
  timer by ~10% of its delay: 100+ ms on a bar). Three measured facts drive this:
  1. A 44.1 kHz player's `lastRenderTime.hostTime` drifts about 1.5 ms/s against the system
     clock when the output runs at 48 kHz; the **output node's** timestamps are true.
     (Each player drifts at its own pace; see scheduled starts above.)
  2. The time-stretcher delays the sound by `timePitch.latency` (about 93 ms), so a bar is
     heard that much after the player renders it (`Deck.heardBeat()`).
  3. Audio is rendered ahead of being heard, so gain changes are made that much early.
  The gains are set on a timing thread, then the lane state follows on main.
  `scripts/flick_timing.sh` measures it to the sample: flicks land within about ±20 ms (mean about
  −9 ms since the output router was added).
- Transport follows CDJ conventions: CUE, PLAY/PAUSE, SYNC/MASTER. CUE snaps to the
  nearest beat.

## Beat analysis (`BeatAnalyzer.swift`)

- Onset envelope weighted towards the kick, at about 200 Hz, then a comb search over
  70–180 BPM.
- Each candidate is scored by the **average** onset at its predicted beats. Never use
  a sum: it favours fast tempos. A log-Gaussian preference centred on 125 BPM decides
  between half and double tempo.
- The fine pass searches **every phase** again. A coarse phase is meaningless a
  quarter-BPM away.
- `confidence` below 0.25 means the tempo is a guess. The UI marks it "?".

## Caches: bump the version whenever derivation changes

- `AnalysisCache` (`~/Library/Application Support/TouchJockey/analysis/`): its
  `version` is part of the cache key. **Bump it** whenever the analysis output or
  method changes, or users keep stale results.
- With a music server (`RemoteSource`), a track's audio may not be on this Mac, so the
  analysis key comes from the library's **stamp** (`LibraryTrack.size` + `modified`), not
  the file: pass `track.stamp` to `AnalysisCache` and `MixEngine.load`. A fetched file gets
  its known modification date back, and the scan treats dates within 1 ms as the same file.
  `scripts/remote_test.sh` checks every analysed track is still found by its stamp.
- The library cache file is versioned by name (`library-v2.json`). Bump the name
  when cached fields or how they are derived change.
