import Foundation
import os
import TJCore

/// **Auto**: Touch Jockey DJs by itself, for when you want to listen rather than mix.
///
/// It runs the same handoff a beginner practises, over and over, planned from the tracks' shape:
///
/// 1. While a track plays, it picks the next one from the library and loads it on the other deck:
///    a tempo within 6% of the tempo the playing track will be at by then, scored by key, genre,
///    tempo, artist and energy (`TrackPicker`, with the target from the **energy arc** chosen in
///    the Vibe menu: steady, build, or up and down), so the vibe carries on and the same artist
///    doesn't come back straight away. Tracks whose BPM is less than 0.5 sure are left out unless
///    nothing else is left.
/// 2. It reads both tracks' shape (`TrackStructure`: phrase lines, intro, outro, where the music
///    really ends) and plans the transition (`AutoTransition`): the new track's intro over the old
///    track's last phrases, cued so its bassline arrives exactly on the bass swap, which lands on a
///    phrase line before the old track's music ends. It chooses a long blend (three or two
///    phrases), a short one (one phrase), or an echo cut (clashing keys, two radio edits, no room),
///    and logs which and why. Without a readable shape it plans as it used to, four phrases before
///    the end of the file.
/// 3. It matches the new track's level to the playing one (`Loudness`, at most ±6 dB, set before
///    it's heard; the deck keeps it from then on).
/// 4. Once it's in, it moves the lanes (`AutoBlend`): the highs, then the mids, with the bass
///    flicked across on the downbeat. An echo cut flicks everything over on the phrase line while
///    the old track echoes out. With every lane over, the old track stops on the next bar, and it
///    starts again. If the beats drift apart mid-blend (a wrong BPM), it bails out with an echo cut.
/// 5. After each handoff it glides the new track back towards its own tempo over two phrases, in
///    steps too small to hear, so tempo changes don't pile up over a set.
///
/// It picks from the crate shown in the library, if one is, from the tag filter, if one is set,
/// and from the genres chosen in its **Vibe** menu (the arrow on the Auto button), if any; otherwise
/// from the whole library. A track you load on the waiting deck yourself is used as the next one,
/// unless it's parked past its first phrase (that's the old track of an earlier handoff, left where
/// it stopped). While it runs, the blend is the handoff lanes and SYNC is on (it puts back what you
/// had when it stops), and its handoffs don't count towards levels. Only the Auto button turns it
/// off: with the music stopped (by hand, or by Practice tracks) it waits, and takes over again as
/// soon as something plays.
///
/// What it does is logged: `log stream --predicate 'subsystem == "TouchJockey"'`.
final class AutoDJ {
    unowned let m: AppModel
    init(_ m: AppModel) { self.m = m }

    /// Tracks played (or tried) this run, so nothing repeats until the pool runs out.
    private var played: Set<String> = []
    /// What played this run, in order, for not bringing the same artist back too soon.
    private var history: [String] = []
    /// A load is in progress; don't start another or give up while it runs.
    private var loading = false
    /// The handoff in progress: the outgoing deck, its lane moves, where the lanes started, whether
    /// the flicked bands have gone, and the trainwreck guard's state.
    private var blend: (out: Int, plan: AutoBlend, from: [Band: Double], flicked: Bool, badSince: Double?)?
    /// The transition planned for the track waiting on the incoming deck (and that track's path).
    private var transition: (path: String, plan: AutoTransition)?
    /// Where Auto parked the waiting deck itself (its cue into the new track), so that isn't
    /// mistaken for an old track left parked mid-way.
    private var cued: (deck: Int, path: String)?
    /// The playing beat a plan was last refused at, so a refusal isn't retried every tick.
    private var refusedAt: Double?
    /// SYNC was off when Auto started (or was turned off while it ran): put it back off when it
    /// stops. The blend needs no saving: it goes back to whatever the level gives.
    private var savedSync: Bool?
    /// When it last said it had nothing to pick, so it doesn't say so 30 times a second.
    private var lastNoPick: Date?
    /// **Skip** was pressed: the next transition is planned to start now (`AutoTransition.soon`)
    /// rather than at the playing track's end. Cleared when that blend starts.
    private(set) var skipping = false

    /// Each track's shape, worked out once per track from its deck's waveform.
    private var structures: [String: TrackStructure] = [:]
    /// Each track's measured loudness (dBFS), and those being measured.
    private var loudness: [String: Double] = [:]
    private var measuring: Set<String> = []
    /// The track on each deck whose level trim Auto has set (or decided to leave).
    private var trimmed: [String?] = [nil, nil]
    /// The energy arc: the first track's energy, and how many tracks have followed it.
    private var arcStart: Double?
    private var arcStep = 0

    private var mix: MixEngine { m.mix }
    private let log = Logger(subsystem: "TouchJockey", category: "Auto")

    // MARK: On and off

    func start() {
        // The playing track counts as played; one already waiting on the other deck goes next.
        played = Set([m.loadedPaths[mix.outgoing]].compactMap { $0 })
        history = []
        blend = nil
        // The plan for the waiting track (`transition`) is kept: it's tied to that track, and the
        // engine may still hold its start. Turned back on mid-blend, Auto finishes it on its swap.
        cued = nil
        refusedAt = nil
        lastNoPick = nil
        skipping = false
        arcStart = nil
        arcStep = 0
        trimmed = [nil, nil]
        takeControls()
        // Energy for the arc: worked out in the background for every analysed track not yet done.
        TrackProfiles.shared.build(m.library.tracks) { [weak self] n in
            if n > 0 { self?.log.notice("energy worked out for \(n) more tracks") }
        }
        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming]
        log.notice("on: outgoing \(self.mix.outgoing), playing \(out.isPlaying || inc.isPlaying), energy arc \(self.m.autoArc.rawValue, privacy: .public)")
        if out.isPlaying || inc.isPlaying {
            m.status = "Auto is on: it picks and mixes the next track by itself."
            // A track playing on its own, off its own tempo (a glide stopped when Auto went off):
            // back to its own tempo, as after any handoff.
            if out.isPlaying, !inc.isPlaying, abs(Double(out.playRate) - 1) > 0.001 {
                mix.glideTempo(deck: mix.outgoing, toRate: 1, overBeats: 64)
            }
        } else if out.grid != nil {
            mix.play(deck: mix.outgoing)
            m.status = "Auto is on: playing \(m.decks[mix.outgoing].title)."
        } else {
            loadFirst()
        }
    }

    func stop() {
        log.notice("off")
        blend = nil
        loading = false
        skipping = false
        // A tempo glide stops where it is: you're DJing again, and the tempo is yours.
        mix.cancelTempoGlide()
        // Back to the level's own blend (the mixer, if it has one). The engine hands the sound
        // over without a jump: the mixer starts where the lanes are. Level trims stay with their
        // decks, so nothing jumps either.
        let ladder = m.progression.setup.ladder
        if ladder != mix.ladder { mix.setLadder(ladder) }
        // SYNC goes back off, unless both decks are playing: then the tracks would drift apart
        // mid-blend, so it stays on and you turn it off when you're ready.
        if let s = savedSync, !(mix.decks[0].isPlaying && mix.decks[1].isPlaying) {
            mix.setSync(s); m.syncOn = s
        }
        savedSync = nil
    }

    /// While Auto runs it mixes with the handoff lanes and SYNC on. A level picked meanwhile
    /// (one with the mixer) or SYNC turned off would leave it unable to blend, so it takes
    /// them back; `stop` restores what the level and you had.
    private func takeControls() {
        if mix.mixerMode {
            var l = mix.ladder
            l.set(.handoff)
            mix.setLadder(l)
        }
        if !mix.syncOn {
            savedSync = false
            mix.setSync(true)
            m.syncOn = true
        }
    }

    // MARK: Skip

    /// **Skip**: move past the playing track now rather than at its end. With the next track
    /// waiting, it's mixed in with a quick blend from the next 4-bar line (see
    /// `AutoTransition.soon`); with none yet, as soon as one is loaded. Pressed again during a
    /// blend, the rest of it is cut: everything flicks over on the next bar while the old track
    /// echoes out. Returns what it did, for the status line.
    @discardableResult
    func skip() -> String? {
        let o = mix.outgoing, out = mix.decks[o], inc = mix.decks[mix.incoming]
        guard out.isPlaying, out.currentBeat() != nil else { return nil }
        if inc.isPlaying {
            guard var b = blend, !b.flicked else { return nil }
            log.notice("skip mid-blend: echo cut on the next bar")
            let to = mix.laneEnd(forDeck: mix.incoming)
            for band in Band.allCases { mix.flick(band, to: to) }
            mix.echoOut(deck: o, every: 4)
            // No more slides from here: a lane set by hand cancels its flick.
            b.plan = AutoBlend(entry: b.plan.entry, span: 0, style: .echoCut)
            b.flicked = true
            blend = b
            return "Skipping: everything goes over to \(m.decks[mix.incoming].title) on the next bar."
        }
        log.notice("skip: planning the next transition to start now")
        skipping = true
        // Plan again on the next tick, this time to start now. A track already waiting keeps
        // its place; the engine's start for it is dropped.
        transition = nil
        mix.planIncoming(atBeat: nil)
        refusedAt = nil
        let next = m.loadedPaths[mix.incoming] != nil && inc.grid != nil && !loading
        return next ? "Skipping: \(m.decks[mix.incoming].title) comes in over the next few bars."
                    : "Skipping: the next track comes in as soon as it's loaded."
    }

    /// Whether `t` is by `artist`: its artist names them (case and accents aside), alone or in a
    /// collaboration ("Lane 8 & Kidnap" is by Lane 8).
    static func isBy(_ t: LibraryTrack, _ artist: String) -> Bool {
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let name = artist.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        if t.artist.compare(name, options: opts) == .orderedSame { return true }
        // A whole name inside a longer credit, not part of another word ("Lane 8" isn't in "Lane 88").
        var from = t.artist.startIndex
        while let r = t.artist.range(of: name, options: opts, range: from..<t.artist.endIndex) {
            let before = r.lowerBound == t.artist.startIndex ? nil : t.artist[t.artist.index(before: r.lowerBound)]
            let after = r.upperBound == t.artist.endIndex ? nil : t.artist[r.upperBound]
            if !(before?.isLetter ?? false || before?.isNumber ?? false), !(after?.isLetter ?? false || after?.isNumber ?? false) { return true }
            from = r.upperBound
        }
        return false
    }

    /// An artist was picked for the next song (or the pick cleared). A track already waiting
    /// that isn't by them, and isn't playing yet, makes way: the next tick loads one that is.
    func nextArtistChanged() {
        guard let a = m.autoNextArtist, !loading else { return }
        let i = mix.incoming, inc = mix.decks[i]
        guard !inc.isPlaying, let p = m.loadedPaths[i] else { return }
        if let t = m.library.track(at: p), Self.isBy(t, a) { return }
        log.notice("next artist \(a, privacy: .public): the waiting track makes way")
        played.insert(p)
        transition = nil
        cued = nil
        mix.planIncoming(atBeat: nil)
    }

    // MARK: Every tick (30 times a second)

    func tick() {
        if mix.mixerMode || !mix.syncOn { takeControls() }
        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming]
        // The music is stopped (by hand, by Practice tracks, or it ran out): wait. Auto takes
        // over again when something plays; only the Auto button turns it off.
        if !out.isPlaying && !inc.isPlaying {
            if blend != nil { log.notice("music stopped mid-blend; waiting"); blend = nil }
            return
        }
        guard out.isPlaying, let og = out.grid, let ob = out.currentBeat() else { return }
        let end = og.beat(atSeconds: og.duration)

        // A handoff has finished (the decks swapped roles): get ready for the next one.
        if let b = blend, b.out != mix.outgoing { handoffFinished(from: b.out) }

        for d in 0..<2 { measureLoudness(deck: d) }

        if inc.isPlaying {
            runBlend(beat: ob, fileEnd: end)
            return
        }
        blend = nil
        guard !loading else { return }

        // The waiting deck needs a new track: it's empty, it holds one already played, or it's
        // parked past its first phrase (the old track of an earlier handoff, paused where it
        // stopped: brought in from there, it would come in near its own end). Where Auto cued it
        // itself (into a long intro) doesn't count.
        let incPath = m.loadedPaths[mix.incoming]
        let cuedHere = cued.map { $0.deck == mix.incoming && $0.path == incPath } ?? false
        if inc.grid == nil || incPath == nil || played.contains(incPath!) || (inc.parkedBeat >= 32 && !cuedHere) {
            if inc.grid != nil, inc.parkedBeat >= 32, let p = incPath, !played.contains(p) {
                log.notice("deck \(self.mix.incoming) is parked at beat \(inc.parkedBeat): picking a fresh track")
                played.insert(p)
            }
            prepareNext()
            return
        }
        // Its level, matched to the playing track before it's heard.
        matchLevel()
        // Too late for anything else: the playing track's music has ended (a quiet tail or silence
        // left, or its deck running on in silence), so start the next one now, a phrase before
        // its bass, as an echo cut would.
        if ob >= min(end, structure(deck: mix.outgoing)?.musicEnd ?? end) - 1 {
            log.notice("track ended before a blend: starting deck \(self.mix.incoming)")
            if let old = m.loadedPaths[mix.outgoing] { played.insert(old) }   // before the roles swap
            played.insert(incPath!)
            if let s = structure(deck: mix.incoming), s.clear {
                mix.seek(deck: mix.incoming, toBeat: s.phraseLine(atOrAfter: max(0, s.introEnd - 32)))
            }
            mix.stop(deck: mix.outgoing)
            mix.play(deck: mix.incoming)
            return
        }
        // Plan the transition, once per track, and again if the plan was missed (the engine drops
        // a plan whose beat has gone by). The engine starts the new track on the plan by itself.
        if mix.plannedEntry == nil, transition?.path != incPath || refusedAt.map({ ob - $0 >= 4 }) ?? true {
            plan(incoming: incPath!, beat: ob, fileEnd: end)
        }
    }

    /// Plans how the waiting track comes in (see `AutoTransition`), cues it, and tells the engine.
    private func plan(incoming path: String, beat ob: Double, fileEnd end: Double) {
        let o = mix.outgoing, i = mix.incoming
        let outS = structure(deck: o), incS = structure(deck: i)
        let keys = (mix.decks[o].key, mix.decks[i].key)
        let clash = keys.0.flatMap { a in keys.1.map { MusicalKey.compatibility(a, $0) == 2 } } ?? false
        let missed = transition?.path == path
        var t = AutoTransition.plan(out: outS, fileEnd: end, inc: incS, earliest: ob + 4, keyClash: clash)
        // Skip: a quick blend now, unless the usual one would be over sooner anyway.
        if skipping {
            let soon = AutoTransition.soon(out: outS, inc: incS, earliest: ob + 4, keyClash: clash)
            if soon.swapBeat < t.swapBeat { t = soon }
        }
        transition = (path, t)
        if abs(mix.decks[i].parkedBeat - t.cue) > 0.01 { mix.seek(deck: i, toBeat: t.cue) }
        cued = (i, path)
        mix.planIncoming(atBeat: t.entry, notBefore: ob + 2)
        if mix.plannedEntry == nil {
            refusedAt = ob
            log.error("couldn't plan deck \(i) at beat \(t.entry) (playing beat \(ob))")
            return
        }
        refusedAt = nil
        let shape = [outS, incS].map { s in
            s.map { String(format: "phrase +%.0f%@, intro %.0f, outro %.0f, music ends %.0f", $0.phraseOffset,
                           $0.phraseConfidence < 0.2 ? "?" : "", $0.introEnd, $0.outroBeats, $0.musicEnd) + ($0.clear ? "" : ", unclear") } ?? "none"
        }
        log.notice("\(missed ? "plan missed; again: " : "", privacy: .public)\(t.style.rawValue, privacy: .public) from beat \(t.entry) (swap \(t.swapBeat)), deck \(i) from its beat \(t.cue). \(t.reason, privacy: .public). Old: \(shape[0], privacy: .public). New: \(shape[1], privacy: .public)")
    }

    /// A handoff is over: the new track plays on its own. It glides back to its own tempo, and the
    /// next track gets picked.
    private func handoffFinished(from old: Int) {
        let d = mix.decks[mix.outgoing]
        log.notice("handoff finished; deck \(self.mix.outgoing) is playing, picking the next track")
        if let p = m.loadedPaths[old] { played.insert(p) }
        blend = nil
        transition = nil
        arcStep += 1
        // Back to its own tempo over two phrases (64 beats), so tempo changes don't stack up.
        if let g = d.grid, abs(Double(d.playRate) - 1) > 0.001 {
            mix.glideTempo(deck: mix.outgoing, toRate: 1, overBeats: 64)
            log.notice("tempo glide: \(String(format: "%.2f", g.bpm * Double(d.playRate)), privacy: .public) → its own \(String(format: "%.2f", g.bpm), privacy: .public) BPM over two phrases")
        }
    }

    /// Moves the lanes through the blend. The engine finishes the handoff on the bar after the last
    /// lane gets there (an echo cut: when the old track stops).
    private func runBlend(beat ob: Double, fileEnd end: Double) {
        let o = mix.outgoing, i = mix.incoming
        let musicEnd = min(end, structure(deck: o)?.musicEnd ?? end)
        if blend == nil {
            // Its own blend starts where the new track comes in, with every lane on the old one.
            // Taking over one already under way (Auto turned on mid-handoff, or a track started
            // by hand), it carries on from this beat and from where the lanes are, so nothing jumps.
            let entry = mix.incomingStartBeat.flatMap { ob - $0 < 2 ? $0 : nil } ?? ob
            let to = mix.laneEnd(forDeck: i)
            var from: [Band: Double] = [:]
            for band in Band.allCases { from[band] = mix.lanes[band] ?? mix.laneEnd(forDeck: o) }
            let own = transition.flatMap { t in t.path == m.loadedPaths[i] ? t.plan : nil }
            var planned = own.flatMap { abs($0.entry - entry) < 2 ? $0.blend : nil }
            // Its own blend already under way (Auto turned back on mid-blend): from here and from
            // where the lanes are, still to the plan's swap, so the bass lands on its phrase line.
            if planned == nil, let t = own, t.style != .echoCut, entry > t.entry, t.swapBeat - entry >= 4 {
                planned = AutoBlend(entry: entry, span: t.swapBeat - entry + 1e-6, style: t.style, midsWithBass: t.blend.midsWithBass)
            }
            let plan = planned ?? AutoBlend(entry: entry, trackEnd: musicEnd)
            blend = (o, plan, from, from[.low] == to, nil)
            skipping = false
            log.notice("blend (\(plan.style.rawValue, privacy: .public)\(plan.midsWithBass ? ", mids with the bass" : "", privacy: .public)) from beat \(entry) over \(plan.span) beats\(planned == nil ? " (not Auto's own plan)" : "", privacy: .public)")
            // Both tracks in the blend are played now: when it's over, the deck the old one is
            // left on needs a new track (one you load there yourself is the only exception).
            for p in m.loadedPaths.compactMap({ $0 }) { played.insert(p) }
        }
        guard var b = blend, ob >= b.plan.entry - 1 else { return }
        let from = mix.laneEnd(forDeck: o), to = mix.laneEnd(forDeck: i)
        for band in Band.allCases {
            guard ob >= b.plan.entry, let p = b.plan.progress(band, at: ob) else { continue }
            let start = b.from[band] ?? from
            let v = start + (to - start) * p
            let now = mix.lanes[band] ?? from
            // Small steps on the way, but always land exactly on the end: the engine finishes
            // the handoff only with every lane all the way over, and a lane left a hair short
            // (within the step) used to leave both tracks playing out to silence.
            if abs(now - v) > 0.002 || (p >= 1 && now != v) { mix.setLane(band, v) }
        }
        // The old track is running out with a lane still short: put every lane over now so the
        // handoff finishes (and the next track gets picked) rather than both tracks ending.
        if ob >= musicEnd - 1, Band.allCases.contains(where: { (mix.lanes[$0] ?? from) != to }) {
            log.notice("old track ending mid-blend: finishing the handoff")
            for band in Band.allCases where (mix.lanes[band] ?? from) != to { mix.setLane(band, to) }
            b.flicked = true
        }
        // Trainwreck guard: the phase lock settles within a couple of seconds; if the beats are
        // still apart after that (a wrong BPM, a grid off the beat), the blend can't work. Echo
        // the old track out on the next bar and bring everything over, rather than let it clash.
        if !b.flicked, b.plan.style != .echoCut, ob >= b.plan.entry + 8 {
            let e = mix.phaseError
            if abs(e) > 0.08 {
                let since = b.badSince ?? ob
                b.badSince = since
                if ob - since >= 8 {
                    log.error("trainwreck guard: beats \(String(format: "%.2f", e), privacy: .public) of a beat apart for two bars; bailing out with an echo cut")
                    for band in Band.allCases { mix.flick(band, to: to) }
                    mix.echoOut(deck: o, every: 4)
                    b.plan = AutoBlend(entry: b.plan.entry, span: 0, style: .echoCut)
                    b.flicked = true
                }
            } else { b.badSince = nil }
        }
        // The flicked bands (the bass, or everything in an echo cut) swap on a downbeat: a snapped
        // flick just before the bar lands on it. An echo cut echoes the old track out on that bar.
        if !b.flicked, ob >= b.plan.flickAt {
            for band in b.plan.flicked { mix.flick(band, to: to) }
            if b.plan.style == .echoCut {
                mix.echoOut(deck: o, every: 4)
                log.notice("echo cut on beat \(b.plan.bassSwapBeat)")
            } else {
                log.notice("\(b.plan.flicked.map(\.rawValue).joined(separator: " and "), privacy: .public) flick for beat \(b.plan.bassSwapBeat)")
            }
            b.flicked = true
        }
        blend = b
    }

    // MARK: Track shape and level

    /// The shape of the track on deck `i`, worked out from its waveform the first time it's asked for.
    private func structure(deck i: Int) -> TrackStructure? {
        guard let path = m.loadedPaths[i] else { return nil }
        if let s = structures[path] { return s }
        let d = mix.decks[i]
        guard let w = d.waveform, let g = d.grid else { return nil }
        let s = TrackStructure(waveform: w, grid: g)
        structures[path] = s
        if let t = m.library.track(at: path) { TrackProfiles.shared.set(s, for: t) }
        return s
    }

    /// Measures the loudness of the track on deck `i` in the background, once per track.
    private func measureLoudness(deck i: Int) {
        guard let path = m.loadedPaths[i], loudness[path] == nil, !measuring.contains(path),
              let g = mix.decks[i].grid, let url = mix.decks[i].file?.url else { return }
        let s = structure(deck: i)
        measuring.insert(path)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let v = Loudness.measure(url: url, grid: g, structure: s)
            DispatchQueue.main.async {
                guard let self else { return }
                self.measuring.remove(path)
                self.loudness[path] = v ?? .nan
                if let v { self.log.notice("loudness of \(url.lastPathComponent, privacy: .public): \(String(format: "%.1f", v), privacy: .public) dBFS") }
            }
        }
    }

    /// Trims the waiting track so it plays as loud as the playing one (at most ±6 dB), once per
    /// track and only before it's heard; the deck keeps the trim from then on.
    private func matchLevel() {
        let o = mix.outgoing, i = mix.incoming
        guard let path = m.loadedPaths[i], trimmed[i] != path, !mix.decks[i].isPlaying,
              let outPath = m.loadedPaths[o], let lo = loudness[outPath], let li = loudness[path] else { return }
        trimmed[i] = path
        guard lo.isFinite, li.isFinite else { log.notice("level match skipped: couldn't measure the loudness"); return }
        let t = Loudness.matchingTrim(playing: lo, playingTrim: mix.trimDB(deck: o), incoming: li)
        mix.setTrim(deck: i, dB: t)
        log.notice("level match: deck \(i) trimmed \(String(format: "%+.1f", t), privacy: .public) dB (\(String(format: "%.1f", li), privacy: .public) dBFS to the playing \(String(format: "%.1f", lo + self.mix.trimDB(deck: o)), privacy: .public))")
    }

    // MARK: Picking tracks

    /// Where Auto picks from: the crate shown, or the whole library, narrowed by the tag filter.
    private var pool: [LibraryTrack] {
        let lib = m.library
        var base = lib.playableTracks
        if let c = lib.selectedCrate {
            let paths = Set(c.paths)
            base = base.filter { paths.contains($0.path) }
        }
        if let tag = lib.tagFilter { base = base.filter { lib.crates.has($0.path, tag: tag) } }
        // Any one of a track's genres in the vibe will do; compared by `GenreNames.key`, so a vibe
        // chosen before the genres were cleaned up ("deep house") still finds "Deep House".
        let vibe = Set(m.autoGenres.map(GenreNames.key))
        if !vibe.isEmpty { base = base.filter { !vibe.isDisjoint(with: GenreNames.split($0.genre).map(GenreNames.key)) } }
        return base
    }

    /// Auto wants tracks whose BPM is at least this sure (a wrong one trainwrecks the blend), and
    /// falls back to the usual 0.25 only when nothing else is left.
    static let preferredConfidence = 0.5

    /// Mixable tracks in the pool that haven't been played; starts over when they run out.
    /// With nothing usable in the crate or tag shown, it picks from the whole library rather
    /// than let the music run out. At each step, sure BPMs first.
    private func fresh() -> [LibraryTrack] {
        let onDecks = Set(m.loadedPaths.compactMap { $0 })
        func usable(_ tracks: [LibraryTrack], avoiding avoid: Set<String>) -> [LibraryTrack] {
            let sure = AppModel.usableTracks(tracks, avoiding: avoid, minConfidence: Self.preferredConfidence)
            if !sure.isEmpty { return sure }
            let any = AppModel.usableTracks(tracks, avoiding: avoid)
            if !any.isEmpty { log.notice("no track with a sure BPM left: picking from \(any.count) less sure ones") }
            return any
        }
        var list = usable(pool, avoiding: played.union(onDecks))
        if list.isEmpty {
            played = onDecks
            list = usable(pool, avoiding: onDecks)
        }
        if list.isEmpty { list = usable(m.library.playableTracks, avoiding: played.union(onDecks)) }
        if list.isEmpty { list = usable(m.library.playableTracks, avoiding: onDecks) }
        return list
    }

    /// A random track to start with.
    private func loadFirst() {
        guard let pick = m.library.preferLocal(fresh()).randomElement() else {
            m.setAuto(false, note: "Auto needs tracks: no analysed track of three minutes or more in \(sourceName).")
            return
        }
        loading = true
        let deck = mix.outgoing
        m.load(pick.url, into: deck, assisted: true) { [weak self] ok in
            guard let self, self.m.autoOn else { return }
            self.loading = false
            self.played.insert(pick.path)
            guard ok else { self.m.setAuto(false, note: "Auto couldn't load \(pick.title)."); return }
            self.mix.play(deck: deck)
            self.m.status = "Auto is on: playing \(pick.title)."
        }
    }

    /// Loads the next track on the waiting deck: one that blends with the playing track, or the
    /// closest tempo if none is within 6%.
    private func prepareNext() {
        let outIndex = mix.outgoing, inc = mix.incoming
        let out = mix.decks[outIndex]
        guard let g = out.grid else { return }
        // The tempo the playing track will be heard at when the next blend starts: its own, if it's
        // gliding back there (as it does after every handoff), else the rate it plays at now.
        let bpm = g.bpm * (mix.glideTarget(deck: outIndex) ?? Double(out.playRate))
        if let p = m.loadedPaths[outIndex], history.last != p { history.append(p) }
        let recent = history.dropLast().reversed().prefix(4).compactMap { m.library.track(at: $0)?.artist }
        var usable = fresh()
        // An artist picked for the next song: only their tracks, from the pool if it has any,
        // else from the whole library (any not on a deck, played or not).
        let artist = m.autoNextArtist
        if let a = artist {
            var mine = usable.filter { Self.isBy($0, a) }
            if mine.isEmpty {
                let onDecks = Set(m.loadedPaths.compactMap { $0 })
                mine = AppModel.usableTracks(m.library.playableTracks.filter { Self.isBy($0, a) }, avoiding: onDecks)
            }
            if mine.isEmpty {
                log.notice("no track by \(a, privacy: .public) to play next")
                m.status = "Auto: no other track by \(a) to play, so it picks as usual."
                m.autoNextArtist = nil
            } else {
                usable = mine
            }
        }
        // The energy arc's target for the next track.
        let energy = structure(deck: outIndex).map { s -> (target: Double, rising: Bool) in
            if arcStart == nil { arcStart = s.energy }
            let t = m.autoArc.target(start: arcStart ?? s.energy, current: s.energy, step: arcStep, drift: .random(in: -1...1))
            return (t.energy, t.rising)
        }
        // Auto has the whole playing track to fetch one from the music server, so where a track
        // is counts for little: the best fit wins.
        let ranked = m.rankedNext(in: usable, readyWeight: 0.75, recentArtists: Array(recent), bpm: bpm, energy: energy)
        // None within 6%: the closest tempo (never a half or double one, which SYNC would play
        // at twice or half speed).
        guard let pick = TrackPicker.pick(ranked)?.track
                ?? usable.min(by: { abs($0.bpm! / bpm - 1) < abs($1.bpm! / bpm - 1) }) else {
            if lastNoPick.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                lastNoPick = Date()
                m.status = "Auto: no other track to play in your library. It stops when this one ends."
                log.error("no track to pick from \(self.sourceName, privacy: .public)")
            }
            return
        }
        loading = true
        let score = ranked.first { $0.track.path == pick.path }.map { String(format: "%.1f", $0.score) } ?? "fallback"
        let e = TrackProfiles.shared.energy(pick).map { String(format: "%.2f", $0) } ?? "?"
        let target = energy.map { String(format: "%.2f%@", $0.target, $0.rising ? " rising" : "") } ?? "none"
        let facts = String(format: "%.1f BPM, sure %.2f, key %@", pick.bpm ?? 0, pick.bpmConfidence ?? 0, pick.key ?? "?")
        log.notice("next: \(pick.title, privacy: .public) (\(pick.genre ?? "no genre", privacy: .public), \(facts, privacy: .public), score \(score, privacy: .public) of \(ranked.count), energy \(e, privacy: .public) for \(target, privacy: .public) [\(self.m.autoArc.rawValue, privacy: .public)], against \(String(format: "%.2f", bpm), privacy: .public) BPM) on deck \(inc)")
        m.load(pick.url, into: inc, assisted: true) { [weak self] ok in
            guard let self, self.m.autoOn else { return }
            self.loading = false
            guard ok else { self.played.insert(pick.path); return }   // try another on the next tick
            let key = pick.key.map { ", key \($0)" } ?? ""
            // The artist was for this one song: after it, Auto picks as usual.
            if let a = artist, self.m.autoNextArtist == a { self.m.autoNextArtist = nil }
            self.m.status = String(format: "Auto: next up %@ (%.1f BPM%@).", pick.title, pick.bpm ?? 0, key)
        }
    }

    private var sourceName: String {
        let lib = m.library
        var place = lib.selectedCrate.map { "the crate \($0.name)" } ?? "your library"
        if let tag = lib.tagFilter { place += " tagged \(tag)" }
        if !m.autoGenres.isEmpty { place += " in \(m.autoGenres.sorted().joined(separator: ", "))" }
        return place
    }
}
