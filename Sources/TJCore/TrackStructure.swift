import Foundation

/// The shape of a track for mixing it: where the music really ends, where its phrases start, its
/// intro and outro, how much energy it has, and (roughly) where it sings. **Auto** plans each
/// transition from it.
///
/// Worked out from what the analysis cache already holds, the `Waveform` (full, low, mid and high
/// levels at about 200 values a second) and the `BeatGrid`, so nothing is analysed again: it takes a
/// few milliseconds, and nothing about it is stored in the analysis cache. All positions are beat
/// indexes on the track's own grid (0 = its first downbeat), like everything else in the engine.
///
/// - **Phrases**: a phrase is 32 beats (8 bars). Tracks mostly change on phrase lines, so the bars
///   where the sound changes most show where they fall: `phraseOffset` is which beat (mod 32) they
///   start on. It stays 0 (the grid's first downbeat starts a phrase) unless the changes clearly
///   say otherwise.
/// - **Bass**: the low band holds both the kick and the bassline. A kick dies away within the beat;
///   a bassline fills the space between kicks. So a bar "has bass" when the low band stays up
///   between the kicks, and doesn't drop away anywhere there: a long kick's tail holds the low
///   band's average up, but it dies to almost nothing before the next kick (`hasBassline`). The intro runs until the bassline arrives (`bassIn`), the
///   outro from where it leaves for good (`bassOut`): a DJ intro or outro is the drums without it.
/// - **Music end**: the last bar with real sound in it, so a fade-out tail or silence at the end of
///   the file isn't counted as room to mix in.
/// - **Vocals** (heuristic, a first approximation): per bar, how much the mid band moves on its
///   own, apart from the beat. Singing (and other free-running mid sounds: some leads, risers) does;
///   pads, chords and drums repeat with the beat. It's a hint for avoiding two vocals on top of
///   each other, not a vocal detector.
/// - **Energy**: 0…1, from how dense and loud the main part is, how much bass it carries, how hard
///   the beat hits, its highs, and its tempo. Comparable between tracks.
///
/// `clear` is false when the shape isn't readable (no bassline found, or it comes in or leaves in
/// odd places); Auto then plans as it used to.
public struct TrackStructure: Equatable {
    /// Beats in the file (to the end of its last whole bar).
    public let totalBeats: Double
    /// End of the last bar with real music in it (≤ `totalBeats`).
    public let musicEnd: Double
    /// Phrase lines are at `phraseOffset + 32 k`. 0…28, a whole bar.
    public let phraseOffset: Double
    /// How sure the phrase offset is, 0…1 (0 when it fell back to 0 for lack of evidence).
    public let phraseConfidence: Double
    /// Where the bassline first comes in for good, on a bar line.
    public let bassIn: Double
    /// Where the bassline leaves for the last time, on a bar line.
    public let bassOut: Double
    /// The intro: from the first downbeat to here (the bassline's arrival, on its phrase line if one is near).
    public let introEnd: Double
    /// The outro: from here (the bassline's last bar, on its phrase line if one is near) to `musicEnd`.
    public let outroStart: Double
    /// The shape is readable enough to plan a transition from.
    public let clear: Bool
    /// Per bar (bar k = beats 4k…4k+4), how likely it carries a vocal, 0…1. Heuristic.
    public let vocal: [Double]
    /// Per bar, whether the bassline is there.
    public let hasBassline: [Bool]
    /// 0…1, comparable between tracks (see the type's notes).
    public let energy: Double
    /// Mean full-band level of the main part (between intro and outro), 0…1 of the track's own peak.
    /// The waveform is scaled per track, so this says how dense it is, not how loud it plays.
    public let mainLevel: Double
    /// What `energy` is made of, for tuning: density, bass share, beat punch, kick, hat busyness,
    /// groove share, tempo.
    public let energyParts: [Double]

    /// Beats in the intro, and in the outro.
    public var introBeats: Double { introEnd }
    public var outroBeats: Double { max(0, musicEnd - outroStart) }

    /// The phrase line at or before `beat`.
    public func phraseLine(atOrBefore beat: Double) -> Double {
        floor((beat - phraseOffset) / 32 + 1e-9) * 32 + phraseOffset
    }
    /// The phrase line at or after `beat`.
    public func phraseLine(atOrAfter beat: Double) -> Double {
        ceil((beat - phraseOffset) / 32 - 1e-9) * 32 + phraseOffset
    }
    /// The nearest phrase line to `beat`.
    public func nearestPhraseLine(_ beat: Double) -> Double {
        ((beat - phraseOffset) / 32).rounded() * 32 + phraseOffset
    }
    /// Whether `beat` is on a phrase line.
    public func isPhraseLine(_ beat: Double) -> Bool {
        let r = (beat - phraseOffset).truncatingRemainder(dividingBy: 32)
        return abs(r) < 0.01 || abs(abs(r) - 32) < 0.01
    }

    /// Share of bars from `from` to `to` (beats) that look vocal (heuristic: `vocal` ≥ `vocalThreshold`).
    public func vocalShare(from: Double, to: Double) -> Double {
        let a = max(0, Int(floor(from / 4))), b = min(vocal.count, Int(ceil(to / 4)))
        guard a < b else { return 0 }
        return Double(vocal[a..<b].filter { $0 >= Self.vocalThreshold }.count) / Double(b - a)
    }
    /// A bar's `vocal` at or above this counts as vocal. Tuned on Levels against its instrumental.
    public static let vocalThreshold = 0.5

    // MARK: Working it out

    public init(waveform w: Waveform, grid g: BeatGrid) {
        let total = floor(g.beat(atSeconds: g.duration) / 4) * 4
        totalBeats = max(0, total)
        let bars = max(0, Int(total / 4))
        let hasBands = w.mid.count == w.full.count && w.high.count == w.full.count && !w.full.isEmpty

        // Per bar: mean levels, and the low band at the kick against between the kicks.
        var full = [Double](repeating: 0, count: bars), low = full, mid = full, high = full
        var lowOff = full, lowDip = full, punch = full, vocalRaw = full, kick = full, busy = full
        let spb = g.secondsPerBeat
        func index(_ s: Double) -> Int { Int((s * w.rate).rounded()) }
        for k in 0..<bars {
            let s0 = g.seconds(atBeat: Double(4 * k)), s1 = g.seconds(atBeat: Double(4 * k + 4))
            let i0 = max(0, index(s0)), i1 = min(w.full.count, index(s1))
            guard i1 - i0 >= 8 else { continue }
            var f = 0.0, l = 0.0, m = 0.0, h = 0.0
            for i in i0..<i1 {
                f += Double(w.full[i]); l += Double(w.low[i])
                if hasBands { m += Double(w.mid[i]); h += Double(w.high[i]) }
            }
            let n = Double(i1 - i0)
            full[k] = f / n; low[k] = l / n; mid[k] = m / n; high[k] = h / n
            // Beat by beat: the low band between the kicks (35%…85% of the beat), and how much the
            // full band jumps at the beat.
            var off = 0.0, hit = 0.0, on = 0.0, dip = 0.0
            for beat in 0..<4 {
                let b0 = s0 + Double(beat) * spb
                func mean(_ a: [Float], _ p0: Double, _ p1: Double) -> Double {
                    let j0 = max(0, index(b0 + p0 * spb)), j1 = min(a.count, max(j0 + 1, index(b0 + p1 * spb)))
                    guard j0 < j1 else { return 0 }
                    var s = 0.0
                    for j in j0..<j1 { s += Double(a[j]) }
                    return s / Double(j1 - j0)
                }
                off += mean(w.low, 0.35, 0.85)
                // The quietest 25 ms of the beat's second half: a kick's tail has died away by
                // then, a bassline hasn't.
                var least = Double.infinity, p = 0.4
                while p < 0.95 { least = min(least, mean(w.low, p, p + 0.025 / spb)); p += 0.0125 / spb }
                dip += least.isFinite ? least : 0
                on += mean(w.low, 0, 0.12)
                hit += max(0, mean(w.full, 0, 0.12) - mean(w.full, 0.4, 0.7))
            }
            lowOff[k] = off / 4; lowDip[k] = dip / 4; punch[k] = hit / 4
            kick[k] = max(0, on - off) / 4 / max(0.02, low[k])
            if hasBands, high[k] > 0.02 {
                var d = 0.0
                for i in (i0 + 1)..<i1 { d += abs(Double(w.high[i]) - Double(w.high[i - 1])) }
                busy[k] = d / Double(i1 - i0 - 1) / high[k]
            }
            if hasBands { vocalRaw[k] = Self.freeMotion(w.mid, from: s0, beat: spb, rate: w.rate) }
        }

        func percentile(_ a: [Double], _ p: Double) -> Double {
            let s = a.sorted()
            guard !s.isEmpty else { return 0 }
            return s[min(s.count - 1, max(0, Int(Double(s.count - 1) * p)))]
        }
        let fullRef = max(1e-3, percentile(full, 0.75))
        let offRef = percentile(lowOff, 0.75), dipRef = percentile(lowDip, 0.75)

        // Music: bars with real sound. The end is the last such bar (a fade-out ends early).
        let music = full.map { $0 >= 0.3 * fullRef }
        let lastMusic = music.lastIndex(of: true) ?? (bars - 1)
        musicEnd = bars == 0 ? 0 : Double(4 * (lastMusic + 1))

        // Bassline: the low band holds up between the kicks. Needs a real bassline to compare with:
        // in a track whose low band is only a kick, `offRef` is small next to the kick itself.
        let bassline = (0..<bars).map { offRef > 0.08 && lowOff[$0] >= 0.55 * offRef && lowDip[$0] >= 0.4 * dipRef }
        hasBassline = bassline
        func sustained(_ k: Int) -> Bool { bassline[k] && (k + 1 >= bars || bassline[k + 1]) }
        let firstBass = (0..<bars).first(where: sustained)
        let lastBass = (0..<bars).reversed().first { $0 >= 1 && bassline[$0] && bassline[$0 - 1] }

        // Phrase lines: where the sound changes most. Score each bar offset by the mean change at
        // the bar lines it would put phrases on.
        var novelty = [Double](repeating: 0, count: bars)
        let refs = [fullRef, max(1e-3, percentile(low, 0.75)), max(1e-3, percentile(mid, 0.75)), max(1e-3, percentile(high, 0.75))]
        for k in 1..<max(1, bars) {
            let d = [abs(full[k] - full[k - 1]) / refs[0], abs(low[k] - low[k - 1]) / refs[1],
                     abs(mid[k] - mid[k - 1]) / refs[2], abs(high[k] - high[k - 1]) / refs[3],
                     bassline[k] != bassline[k - 1] ? 0.5 : 0]
            novelty[k] = d.reduce(0, +)
        }
        let scored: [(offset: Int, score: Double)] = (0..<8).map { o in
            let ks = stride(from: o, to: bars, by: 8).filter { $0 >= 1 && $0 <= lastMusic }
            guard !ks.isEmpty else { return (o * 4, 0) }
            return (o * 4, ks.map { novelty[$0] }.reduce(0, +) / Double(ks.count))
        }
        let meanNovelty = bars > 1 ? novelty[1...].reduce(0, +) / Double(bars - 1) : 0
        let best = scored.max { $0.score < $1.score } ?? (0, 0)
        let atZero = scored.first?.score ?? 0
        var po = 0.0, pc = 0.0
        if best.offset != 0, bars >= 32, best.score >= 1.3 * atZero, best.score >= 1.5 * meanNovelty, meanNovelty > 0 {
            po = Double(best.offset)
            pc = min(1, (best.score / max(atZero, 1e-6) - 1) / 1.5)
        } else if best.offset == 0, meanNovelty > 0 {
            pc = min(1, (best.score / meanNovelty - 1) / 1.5)
        }
        phraseOffset = po
        phraseConfidence = max(0, pc)

        let bIn = Double(4 * (firstBass ?? 0)), bOut = Double(4 * ((lastBass ?? (bars - 1)) + 1))
        bassIn = bIn
        bassOut = bOut
        // On the phrase line when one is within two bars, so the plan can put them together.
        func snap(_ b: Double) -> Double {
            let p = ((b - po) / 32).rounded() * 32 + po
            return abs(p - b) <= 8 && p >= 0 ? p : b
        }
        let end = bars == 0 ? 0 : Double(4 * (lastMusic + 1))
        let iEnd = min(snap(bIn), end), oStart = max(min(snap(bOut), end), iEnd)
        introEnd = iEnd
        outroStart = oStart

        // Readable: a bassline that arrives in the first half, leaves in the second, and isn't a
        // stray bar or two.
        let bassBars = bassline.filter { $0 }.count
        clear = bars >= 32 && firstBass != nil && lastBass != nil
            && bIn <= 0.5 * end && bOut >= 0.5 * end && bOut - bIn >= 64
            && Double(bassBars) >= 0.3 * Double(bars)

        // Vocal likelihood: the mid band's own movement, scaled so the threshold sits between
        // Levels and its instrumental. A bar has to have mids at all to count.
        vocal = (0..<bars).map { k in
            guard mid[k] > 0.05 else { return 0 }
            return min(1, max(0, (vocalRaw[k] - 0.10) / 0.16))
        }

        // The main part: between intro and outro (the whole track if those are odd).
        let a = Int(iEnd / 4), b = Int(oStart / 4)
        let main = a < b && b - a >= 8 ? Array(a..<b) : Array(0..<bars)
        func avg(_ x: [Double]) -> Double { main.isEmpty ? 0 : main.map { x[$0] }.reduce(0, +) / Double(main.count) }
        let density = avg(full)
        mainLevel = density
        let bassShare = main.isEmpty ? 0 : Double(main.filter { bassline[$0] }.count) / Double(main.count)
        let hitN = avg(punch) / max(1e-3, density)
        let kickN = avg(kick), busyN = avg(busy)
        // How much of the music is the full groove (loud, with the bassline), not breakdowns.
        let musicBars = max(1, lastMusic + 1)
        let groove = Double((0..<musicBars).filter { full[$0] >= 0.6 * fullRef && bassline[$0] }.count) / Double(musicBars)
        let tempo = min(1, max(0, (g.bpm - 110) / 30))
        energyParts = [density, bassShare, hitN, kickN, busyN, groove, tempo]
        // Each part scaled by its spread over a real library of 930 tracks (5th to 95th
        // percentile → 0…1), then weighted by ear: density, groove and bass carry most of what
        // "energy" means on a dance floor. Heuristic: it ranks a set, it doesn't measure anything.
        func n(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(1, max(0, (x - lo) / (hi - lo))) }
        let raw = 0.30 * n(density, 0.29, 0.52) + 0.15 * n(bassShare, 0.54, 0.99) + 0.15 * n(hitN, 0.05, 1.16)
            + 0.10 * n(busyN, 0.12, 0.28) + 0.15 * n(groove, 0.42, 0.93) + 0.15 * tempo
        _ = kickN
        energy = min(1, max(0, raw))
    }

    /// How much a band moves on its own over one bar, apart from the beat: each beat's level
    /// pattern is compared with the bar's average beat; what doesn't repeat, relative to the level.
    static func freeMotion(_ a: [Float], from s0: Double, beat spb: Double, rate: Double) -> Double {
        let bins = 12
        var pattern = [Double](repeating: 0, count: bins)
        var values = [[Double]](repeating: [Double](repeating: 0, count: bins), count: 4)
        for beat in 0..<4 {
            for p in 0..<bins {
                let t0 = s0 + (Double(beat) + Double(p) / Double(bins)) * spb
                let t1 = t0 + spb / Double(bins)
                let j0 = max(0, Int(t0 * rate)), j1 = min(a.count, max(j0 + 1, Int(t1 * rate)))
                var s = 0.0
                if j0 < j1 { for j in j0..<j1 { s += Double(a[j]) }; s /= Double(j1 - j0) }
                values[beat][p] = s
                pattern[p] += s / 4
            }
        }
        let level = pattern.reduce(0, +) / Double(bins)
        guard level > 1e-3 else { return 0 }
        var dev = 0.0
        for beat in 0..<4 { for p in 0..<bins { let d = values[beat][p] - pattern[p]; dev += d * d } }
        return (dev / Double(4 * bins)).squareRoot() / level
    }
}
