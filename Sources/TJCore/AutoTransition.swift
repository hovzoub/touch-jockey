import Foundation

/// How **Auto** mixes one track into the next: where the new track comes in (on the playing
/// track's beats), where in its own track it starts, and which `AutoBlend` style, with the reason,
/// for the log. Planned from both tracks' `TrackStructure`.
///
/// The idea is the one DJs use with intros and outros:
///
/// - The bass swap lands on a phrase line of the playing track two bars or more before its music
///   ends (`swapBeat`), so the blend is over while the old track still plays.
/// - The new track is cued so that **its bassline arrives exactly on that swap**: it starts
///   `span` beats before its own bass, on a phrase line of the playing track, and its intro
///   (drums, no bass) plays over the old track's last phrases, usually its outro.
/// - The span is three phrases when both have the room, two or one when either is short.
/// - **Echo cut** instead of a blend: the keys clash, the new track has no intro and the old one no
///   outro (two radio edits), or there's no room left.
/// - Two tracks that both look vocal across the overlap (heuristic, see `TrackStructure.vocal`)
///   get a one-phrase blend whose mids swap with the bass, so the voices don't overlap.
///
/// Without a readable structure it falls back to the old plan: in four phrases before the end of
/// the file, on a phrase line, with the new track from bar 1.
public struct AutoTransition: Equatable {
    public let blend: AutoBlend
    /// The new track's beat to start from.
    public let cue: Double
    /// Why this plan, in a few words, for the log.
    public let reason: String
    /// Planned from both tracks' structure (false: the old fallback, or part of it).
    public let fromStructure: Bool

    public var entry: Double { blend.entry }
    public var swapBeat: Double { blend.bassSwapBeat }
    public var style: AutoBlend.Style { blend.style }

    public init(blend: AutoBlend, cue: Double, reason: String, fromStructure: Bool) {
        self.blend = blend; self.cue = cue; self.reason = reason; self.fromStructure = fromStructure
    }

    /// Two tracks count as a vocal clash when both are at least this vocal across the overlap.
    public static let vocalClash = 0.6

    /// Plans the next transition.
    ///
    /// - `out`, `fileEnd`: the playing track's structure (nil if unknown) and its length in beats.
    /// - `inc`: the new track's structure.
    /// - `earliest`: the first beat of the playing track the new one may come in on (a bar or so
    ///   from now, so the start can be scheduled).
    /// - `keyClash`: the keys are far apart on the Camelot wheel (`MusicalKey.compatibility` 2).
    public static func plan(out: TrackStructure?, fileEnd: Double, inc: TrackStructure?,
                            earliest: Double, keyClash: Bool) -> AutoTransition {
        let outClear = out?.clear == true, incClear = inc?.clear == true
        // The playing track's phrase lines, and where its music ends (the file's end without one).
        let offset = outClear ? out!.phraseOffset : 0
        let musicEnd = out.map { min($0.musicEnd, fileEnd) } ?? fileEnd
        func line(atOrBefore b: Double) -> Double { floor((b - offset) / 32 + 1e-9) * 32 + offset }
        func line(atOrAfter b: Double) -> Double { ceil((b - offset) / 32 - 1e-9) * 32 + offset }

        // Neither track's shape is readable: the old plan, four phrases before the file ends.
        if !outClear && !incClear {
            let entry = max(ceil(earliest / 32) * 32, max(0, floor((fileEnd - 128) / 32) * 32))
            guard entry < fileEnd - 8 else { return late(earliest: earliest, musicEnd: fileEnd, cue: 0, why: "no structure, no room left") }
            return AutoTransition(blend: AutoBlend(entry: entry, trackEnd: fileEnd), cue: 0,
                                  reason: "long: no readable structure, so four phrases before the end of the file", fromStructure: false)
        }

        let swap = line(atOrBefore: musicEnd - 8)
        let first = line(atOrAfter: earliest)
        let room = swap - first
        let intro = incClear ? inc!.introEnd : nil
        // Where the new track starts, moved on to its own next phrase line, so its phrases meet the
        // old track's on the entry and the swap (it matters when they don't start on beat 0).
        func onLine(_ c: Double) -> Double { incClear ? inc!.phraseLine(atOrAfter: c) : c }
        // An echo cut starts the new track one phrase before its bass (its drop), or at bar 1.
        let cutCue = onLine(intro.map { max(0, $0 - 32) } ?? 0)

        guard room >= 0 else {
            return late(earliest: earliest, musicEnd: musicEnd, cue: cutCue, why: "too late for a blend")
        }
        if keyClash {
            return AutoTransition(blend: AutoBlend(entry: swap, span: 0, style: .echoCut), cue: cutCue,
                                  reason: "echo cut: the keys clash, so the tracks don't overlap", fromStructure: outClear && incClear)
        }

        var span: Double, cue: Double, why: String
        if let intro {
            if let l = [96.0, 64, 32].first(where: { $0 <= room && $0 <= intro }) {
                span = l; cue = intro - l
                why = "its intro (\(Int(intro)) beats) over the old track's last phrases, bass in on the swap"
            } else if intro < 8, (out?.outroBeats ?? 0) < 32 || !outClear {
                return AutoTransition(blend: AutoBlend(entry: swap, span: 0, style: .echoCut), cue: onLine(0),
                                      reason: "echo cut: the new track has no intro and the old one no outro", fromStructure: outClear)
            } else if room >= 32 {
                span = 32; cue = onLine(max(0, intro - 32))
                why = "the new track's intro is short (\(Int(intro)) beats)"
            } else {
                return AutoTransition(blend: AutoBlend(entry: swap, span: 0, style: .echoCut), cue: cutCue,
                                      reason: "echo cut: no room for a blend before the old track ends", fromStructure: outClear)
            }
        } else {
            span = min(96, room); cue = 0
            why = "the new track's intro isn't readable, so from bar 1"
            if span < 32 {
                return AutoTransition(blend: AutoBlend(entry: swap, span: 0, style: .echoCut), cue: 0,
                                      reason: "echo cut: no room for a blend before the old track ends", fromStructure: false)
            }
        }
        if span < 96, room < 96 { why += "; only \(Int(room / 32)) phrase(s) of room left" }

        // Two vocals over each other (heuristic): one phrase, with the mids swapped on the bass.
        var midsWithBass = false
        if let out, let inc, outClear, incClear {
            let vOut = out.vocalShare(from: swap - span, to: swap)
            let vIn = inc.vocalShare(from: cue, to: cue + span)
            if vOut >= vocalClash, vIn >= vocalClash {
                cue += span - 32
                span = 32
                midsWithBass = true
                why = String(format: "both look vocal across the overlap (%.0f%%, %.0f%%; heuristic), so one phrase with the mids swapped on the bass",
                             vOut * 100, vIn * 100)
            }
        }
        let style: AutoBlend.Style = span >= 64 ? .long : .short
        let name = style == .long ? "long (\(Int(span / 32)) phrases)" : "short (1 phrase)"
        return AutoTransition(blend: AutoBlend(entry: swap - span, span: span, style: style, midsWithBass: midsWithBass),
                              cue: cue, reason: "\(name): \(why)", fromStructure: outClear && incClear)
    }

    /// **Skip**: the playing track has to go now, not at its end. A quick blend that starts on
    /// the playing track's next 4-bar line (`earliest` or after): four bars, HIGH then MID, with
    /// the bass flicked on the bar where they arrive. The new track is cued so its bassline
    /// arrives on that swap, as in `plan`. Clashing keys, or a new track with no intro, get an
    /// echo cut on the next bar instead. All over in about eight bars.
    public static func soon(out: TrackStructure?, inc: TrackStructure?, earliest: Double, keyClash: Bool) -> AutoTransition {
        let offset = out?.clear == true ? out!.phraseOffset : 0
        let entry = ceil((earliest - offset) / 16 - 1e-9) * 16 + offset
        let incClear = inc?.clear == true
        let intro = incClear ? inc!.introEnd : nil
        func onLine(_ c: Double) -> Double { incClear ? inc!.phraseLine(atOrAfter: c) : c }
        let cutCue = onLine(intro.map { max(0, $0 - 32) } ?? 0)
        func cut(_ why: String) -> AutoTransition {
            AutoTransition(blend: AutoBlend(entry: ceil(earliest / 4) * 4, span: 0, style: .echoCut), cue: cutCue,
                           reason: "skip, echo cut on the next bar: \(why)", fromStructure: false)
        }
        if keyClash { return cut("the keys clash") }
        let span = 16.0
        if let intro {
            guard intro >= 8 else { return cut("the new track has no intro") }
            return AutoTransition(blend: AutoBlend(entry: entry, span: span, style: .short),
                                  cue: max(0, intro - span),
                                  reason: "skip, four bars: the end of its intro (\(Int(intro)) beats) over the old track, bass in on the swap",
                                  fromStructure: out?.clear == true)
        }
        return AutoTransition(blend: AutoBlend(entry: entry, span: span, style: .short), cue: 0,
                              reason: "skip, four bars: the new track's intro isn't readable, so from bar 1", fromStructure: false)
    }

    /// No phrase line left before the music ends: an echo cut on the next bar line (a beat or more
    /// ahead), so the old track still goes out cleanly.
    static func late(earliest: Double, musicEnd: Double, cue: Double, why: String) -> AutoTransition {
        let bar = ceil(earliest / 4) * 4
        return AutoTransition(blend: AutoBlend(entry: bar, span: 0, style: .echoCut), cue: cue,
                              reason: "echo cut on the next bar: \(why)", fromStructure: false)
    }
}
