import Foundation
import os
import TJCore

/// **Auto**: Touch Jockey DJs by itself, for when you want to listen rather than mix.
///
/// It runs the same handoff a beginner practises, over and over:
///
/// 1. While a track plays, it picks the next one from the library and loads it on the other deck
///    at bar 1: a tempo within 6%, scored by key, genre, tempo and artist (`TrackPicker`), so the
///    vibe carries on and the same artist doesn't come back straight away.
/// 2. It plans that track to come in four phrases before the playing one ends, on a phrase
///    line (`MixEngine.suggestedEntry`, as **Practice tracks** sets up).
/// 3. Once it's in, it moves the lanes: the highs over the first two thirds of the blend, the
///    mids over the last two thirds, and as the mids arrive it flicks the bass across on that
///    downbeat. With every lane over, the old track stops on the next bar, and it starts again.
///
/// It picks from the crate shown in the library, if one is, from the tag filter, if one is
/// set, and from the genres chosen in its **Vibe** menu (the arrow on the Auto button), if any; otherwise from the whole library. A track you load on the waiting deck yourself is
/// used as the next one, unless it's parked past its first phrase (that's the old track of an
/// earlier handoff, left where it stopped). While it runs, the blend is the handoff lanes and SYNC is on (it
/// puts back what you had when it stops), and its handoffs don't count towards levels.
/// Only the Auto button turns it off: with the music stopped (by hand, or by Practice tracks)
/// it waits, and takes over again as soon as something plays.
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
    /// The handoff in progress: the outgoing deck, its lane moves, and whether the bass has
    /// been flicked.
    private var blend: (out: Int, plan: AutoBlend, from: [Band: Double], flicked: Bool)?
    /// SYNC was off when Auto started (or was turned off while it ran): put it back off when it
    /// stops. The blend needs no saving: it goes back to whatever the level gives.
    private var savedSync: Bool?
    /// When it last said it had nothing to pick, so it doesn't say so 30 times a second.
    private var lastNoPick: Date?

    private var mix: MixEngine { m.mix }
    private let log = Logger(subsystem: "TouchJockey", category: "Auto")

    // MARK: On and off

    func start() {
        // The playing track counts as played; one already waiting on the other deck goes next.
        played = Set([m.loadedPaths[mix.outgoing]].compactMap { $0 })
        history = []
        blend = nil
        lastNoPick = nil
        takeControls()
        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming]
        log.notice("on: outgoing \(self.mix.outgoing), playing \(out.isPlaying || inc.isPlaying)")
        if out.isPlaying || inc.isPlaying {
            m.status = "Auto is on: it picks and mixes the next track by itself."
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
        // Back to the level's own blend (the mixer, if it has one). The engine hands the sound
        // over without a jump: the mixer starts where the lanes are.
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
        if let b = blend, b.out != mix.outgoing {
            log.notice("handoff finished; deck \(self.mix.outgoing) is playing, picking the next track")
            if let p = m.loadedPaths[b.out] { played.insert(p) }
            blend = nil
        }

        if inc.isPlaying {
            runBlend(beat: ob, trackEnd: end)
            return
        }
        blend = nil
        guard !loading else { return }

        // The waiting deck needs a new track: it's empty, it holds one already played, or it's
        // parked past its first phrase (the old track of an earlier handoff, paused where it
        // stopped: brought in from there, it would come in near its own end).
        let incPath = m.loadedPaths[mix.incoming]
        if inc.grid == nil || incPath == nil || played.contains(incPath!) || inc.parkedBeat >= 32 {
            if inc.grid != nil, inc.parkedBeat >= 32, let p = incPath, !played.contains(p) {
                log.notice("deck \(self.mix.incoming) is parked at beat \(inc.parkedBeat): picking a fresh track")
                played.insert(p)
            }
            prepareNext()
            return
        }
        // Too late for a blend: the playing track has ended, so cut to the next one.
        if ob >= end - 1 {
            log.notice("track ended before a blend: cutting to deck \(self.mix.incoming)")
            if let old = m.loadedPaths[mix.outgoing] { played.insert(old) }   // before the roles swap
            played.insert(incPath!)
            mix.stop(deck: mix.outgoing)
            mix.play(deck: mix.incoming)
            return
        }
        // Ready: plan it four phrases before the end (or the next phrase line if that's gone by).
        // The engine starts it on the plan by itself, and drops a plan that was missed, so this
        // plans again.
        if mix.plannedEntry == nil, let e = mix.suggestedEntry, e < end {
            mix.planIncoming(atBeat: e)
            log.notice("planned deck \(self.mix.incoming) at beat \(e) (track ends at \(end))")
        }
    }

    /// Moves the lanes through the blend: highs, then mids, with the bass flicked across on a
    /// downbeat. The engine finishes the handoff on the bar after the last lane gets there.
    private func runBlend(beat ob: Double, trackEnd end: Double) {
        if blend == nil {
            // Its own blend starts where the new track comes in, with every lane on the old one.
            // Taking over one already under way (Auto turned on mid-handoff, or a track started
            // by hand), it carries on from this beat and from where the lanes are, so nothing jumps.
            let entry = mix.incomingStartBeat.flatMap { ob - $0 < 2 ? $0 : nil } ?? ob
            let to = mix.laneEnd(forDeck: mix.incoming)
            var from: [Band: Double] = [:]
            for band in Band.allCases { from[band] = mix.lanes[band] ?? mix.laneEnd(forDeck: mix.outgoing) }
            blend = (mix.outgoing, AutoBlend(entry: entry, trackEnd: end), from, from[.low] == to)
            log.notice("blend from beat \(entry) over \(self.blend!.plan.span) beats")
            // Both tracks in the blend are played now: when it's over, the deck the old one is
            // left on needs a new track (one you load there yourself is the only exception).
            for p in m.loadedPaths.compactMap({ $0 }) { played.insert(p) }
        }
        guard var b = blend, ob >= b.plan.entry else { return }
        let from = mix.laneEnd(forDeck: mix.outgoing), to = mix.laneEnd(forDeck: mix.incoming)
        for band in [Band.high, .mid] {
            guard let p = b.plan.progress(band, at: ob) else { continue }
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
        if ob >= end - 1, Band.allCases.contains(where: { (mix.lanes[$0] ?? from) != to }) {
            log.notice("old track ending mid-blend: finishing the handoff")
            for band in Band.allCases where (mix.lanes[band] ?? from) != to { mix.setLane(band, to) }
            b.flicked = true
            blend = b
        }
        // The bass swaps on a downbeat: a snapped flick just before the bar lands on it.
        if !b.flicked, ob >= b.plan.flickAt {
            mix.flick(.low, to: to)
            log.notice("bass flick for beat \(b.plan.bassSwapBeat)")
            b.flicked = true
            blend = b
        }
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

    /// Mixable tracks in the pool that haven't been played; starts over when they run out.
    /// With nothing usable in the crate or tag shown, it picks from the whole library rather
    /// than let the music run out.
    private func fresh() -> [LibraryTrack] {
        let onDecks = Set(m.loadedPaths.compactMap { $0 })
        var usable = AppModel.usableTracks(pool, avoiding: played.union(onDecks))
        if usable.isEmpty {
            played = onDecks
            usable = AppModel.usableTracks(pool, avoiding: onDecks)
        }
        if usable.isEmpty { usable = AppModel.usableTracks(m.library.playableTracks, avoiding: played.union(onDecks)) }
        if usable.isEmpty { usable = AppModel.usableTracks(m.library.playableTracks, avoiding: onDecks) }
        return usable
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
        guard let bpm = out.grid?.bpm else { return }
        if let p = m.loadedPaths[outIndex], history.last != p { history.append(p) }
        let recent = history.dropLast().reversed().prefix(4).compactMap { m.library.track(at: $0)?.artist }
        let usable = fresh()
        // Auto has the whole playing track to fetch one from the music server, so where a track
        // is counts for little: the best fit wins.
        let ranked = m.rankedNext(in: usable, readyWeight: 0.75, recentArtists: Array(recent))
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
        log.notice("next: \(pick.title, privacy: .public) (\(pick.genre ?? "no genre", privacy: .public), score \(score, privacy: .public) of \(ranked.count)) on deck \(inc)")
        m.load(pick.url, into: inc, assisted: true) { [weak self] ok in
            guard let self, self.m.autoOn else { return }
            self.loading = false
            guard ok else { self.played.insert(pick.path); return }   // try another on the next tick
            let key = pick.key.map { ", key \($0)" } ?? ""
            self.m.status = String(format: "Auto: next up %@ (%.1f BPM%@), coming in four phrases before the end.",
                                   pick.title, pick.bpm ?? 0, key)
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
