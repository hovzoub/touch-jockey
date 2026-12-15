import Foundation

/// Chooses the next track to mix in: what **Auto**, **Cue a match** and Level 1's pick of track B
/// all use.
///
/// Every candidate within 6% of the playing track's tempo gets a score, and the pick is drawn at
/// random from the best few, weighted by score, so the same track doesn't always win but a poor
/// one never does. The score adds up:
///
/// - **Key** (Camelot): the same key or a neighbour is best, two steps away is fine, a clash is last.
/// - **Genre**: the same genre is best, a related one (Melodic Techno beside Melodic House) next,
///   an unrelated one (Rock after Trance) last.
/// - **Tempo**: the closer, the less the track is stretched.
/// - **Artist**: the same artist as the playing track, or one played in the last few, loses points.
/// - **Liked**: a track tagged Like gets a little more.
/// - **Energy** (Auto only, when it has a target): up to 3 points, the closer the track's energy
///   (`TrackStructure.energy`) is to the target, the more points; a track whose energy isn't known
///   yet gets the middle. While the energy is meant to rise, a key one step up the Camelot wheel
///   (8A → 9A, the classic lift) gets a little more.
/// - **Ready**: a track whose audio is on this Mac loads at once; one on the music server has to
///   download first. `readyWeight` says how much that matters: a lot when someone is waiting on
///   the button, little for Auto, which has the whole playing track to fetch it.
///
/// A second version of the same song (a remix, an edit) is never picked.
public enum TrackPicker {
    /// How quickly a candidate's audio can be loaded.
    public enum Readiness: Int { case analysed = 0, local = 1, remote = 2 }

    public struct Candidate {
        public var track: LibraryTrack
        public var readiness: Readiness
        public var liked: Bool
        /// 0…1 (`TrackStructure.energy`), nil if not known yet.
        public var energy: Double?
        public init(_ track: LibraryTrack, readiness: Readiness = .analysed, liked: Bool = false, energy: Double? = nil) {
            self.track = track; self.readiness = readiness; self.liked = liked; self.energy = energy
        }
    }

    /// The playing track, and what was played before it (most recent first).
    public struct Context {
        public var bpm: Double
        public var key: String?
        public var genre: String?
        public var title: String
        public var artist: String
        public var path: String?
        public var recentArtists: [String]
        /// The energy wanted next, 0…1 (Auto's energy arc); nil leaves energy out of the score.
        public var targetEnergy: Double?
        /// The arc is rising: a Camelot step up gets a small bonus.
        public var rising: Bool
        public init(bpm: Double, key: String?, genre: String?, title: String, artist: String, path: String?,
                    recentArtists: [String] = [], targetEnergy: Double? = nil, rising: Bool = false) {
            self.bpm = bpm; self.key = key; self.genre = genre; self.title = title; self.artist = artist
            self.path = path; self.recentArtists = recentArtists; self.targetEnergy = targetEnergy; self.rising = rising
        }
    }

    /// The furthest a candidate's tempo may be from the playing track's.
    public static let maxTempoGap = 0.06

    public struct Scored {
        public var candidate: Candidate
        public var score: Double
        public var track: LibraryTrack { candidate.track }
    }

    /// The candidates that may follow, best first, with their scores.
    public static func ranked(_ cands: [Candidate], after ctx: Context, readyWeight: Double) -> [Scored] {
        let song = songName(ctx.title)
        let artists = artistNames(ctx.artist)
        let recent = ctx.recentArtists.prefix(4).map(artistNames)
        return cands.compactMap { c -> Scored? in
            let t = c.track
            guard let bpm = t.bpm, bpm > 0, t.path != ctx.path else { return nil }
            let gap = abs(bpm / ctx.bpm - 1)
            guard gap <= maxTempoGap else { return nil }
            let tArtists = artistNames(t.artist)
            if songName(t.title) == song, !tArtists.isDisjoint(with: artists) { return nil }

            var s = 0.0
            // Key: 3 for the same key or a neighbour, 1.5 for two steps, 0 for a clash; unknown 1.
            if let ka = ctx.key, let kb = t.key {
                s += [3.0, 1.5, 0][MusicalKey.compatibility(ka, kb)]
            } else { s += 1 }
            s += 4 * genreAffinity(ctx.genre, t.genre)
            s += 1.5 * (1 - gap / maxTempoGap)
            if !tArtists.isDisjoint(with: artists) { s -= 4 }
            else if recent.contains(where: { !$0.isDisjoint(with: tArtists) }) { s -= 2 }
            if c.liked { s += 0.75 }
            if let target = ctx.targetEnergy { s += energyPoints(c.energy, target: target) }
            if ctx.rising, let ka = ctx.key, let kb = t.key, MusicalKey.isStepUp(from: ka, to: kb) { s += 0.5 }
            s += readyWeight * [1.0, 0.6, 0][c.readiness.rawValue]
            return Scored(candidate: c, score: s)
        }
        .sorted { $0.score > $1.score }
    }

    /// Draws one from the best: the top few within `margin` points of the winner, each weighted
    /// by how close it is to the winner's score.
    public static func pick<R: RandomNumberGenerator>(_ ranked: [Scored], margin: Double = 2, top: Int = 8,
                                                      using rng: inout R) -> Scored? {
        guard let best = ranked.first?.score else { return nil }
        let pool = ranked.prefix(top).filter { $0.score >= best - margin }
        let weights = pool.map { exp(($0.score - best) * 1.2) }
        var r = Double.random(in: 0..<weights.reduce(0, +), using: &rng)
        for (s, w) in zip(pool, weights) {
            if r < w { return s }
            r -= w
        }
        return pool.last
    }

    public static func pick(_ ranked: [Scored]) -> Scored? {
        var g = SystemRandomNumberGenerator()
        return pick(ranked, using: &g)
    }

    // MARK: Pieces of the score

    /// Up to 3 points for energy: 3 on the target, none a fifth of the scale or more away, 1.5 when
    /// the track's energy isn't known. Less than a genre's 4, so the arc bends the set without
    /// leaving its genre.
    public static func energyPoints(_ energy: Double?, target: Double) -> Double {
        guard let energy else { return 1.5 }
        return 3 * (1 - min(1, abs(energy - target) / 0.2))
    }

    /// A title without its version: "Titanium (Alesso remix)" → "titanium".
    public static func songName(_ title: String) -> String {
        let cut = title.firstIndex { $0 == "(" || $0 == "[" } ?? title.endIndex
        return title[..<cut].trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The artists credited: "David Guetta feat. Sia" → ["david guetta", "sia"]. "Above & Beyond"
    /// stays one name.
    public static func artistNames(_ artist: String) -> Set<String> {
        var s = artist.lowercased()
        for sep in [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " vs. ", " vs ", " x ", ", ", "; ", " with "] {
            s = s.replacingOccurrences(of: sep, with: "|")
        }
        return Set(s.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Broad families of genre, for telling a near genre from a far one.
    enum Family: CaseIterable { case techno, house, trance, electronic, pop, rock, downtempo }

    /// The family a genre tag belongs to, from its words; nil when it says nothing useful.
    static func family(_ genre: String?) -> Family? {
        guard let g = genre?.lowercased(), !g.isEmpty else { return nil }
        if g.contains("techno") { return .techno }
        if g.contains("trance") { return .trance }
        if g.contains("house") { return .house }
        if g.contains("rock") || g.contains("indie") && !g.contains("dance") || g.contains("punk") || g.contains("metal") { return .rock }
        if g.contains("ambient") || g.contains("downtempo") || g.contains("chill") || g.contains("lounge") { return .downtempo }
        if g.contains("pop") || g.contains("rnb") || g.contains("r&b") || g.contains("hip") { return .pop }
        if g.contains("electr") || g.contains("indie dance") || g.contains("edm") || g.contains("dance")
            || g.contains("club") || g.contains("bass") || g.contains("dnb") || g.contains("drum") { return .electronic }
        return nil
    }

    /// Families that blend: techno and house share a floor, as do trance and progressive.
    static let neighbours: [Family: Set<Family>] = [
        .techno: [.house, .electronic],
        .house: [.techno, .electronic, .pop],
        .trance: [.electronic, .house],
        .electronic: [.techno, .house, .trance, .pop],
        .pop: [.electronic, .house],
        .rock: [],
        .downtempo: [.electronic],
    ]

    /// 0…1: how well two tracks' genres follow each other: the best of any genre of one beside any of
    /// the other (a track can have several, "Melodic House, Techno"). 1 for the same genre, 0.85 for
    /// the same family, 0.4 for neighbouring families, 0 for unrelated ones, 0.4 when either is unknown.
    public static func genreAffinity(_ a: String?, _ b: String?) -> Double {
        let la = GenreNames.split(a), lb = GenreNames.split(b)
        guard la.count > 1 || lb.count > 1 else { return oneGenreAffinity(a, b) }
        var best = 0.0
        for x in la.isEmpty ? [""] : la { for y in lb.isEmpty ? [""] : lb { best = max(best, oneGenreAffinity(x, y)) } }
        return best
    }

    static func oneGenreAffinity(_ a: String?, _ b: String?) -> Double {
        let na = a?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let nb = b?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if !na.isEmpty, na == nb { return 1 }
        guard let fa = family(a), let fb = family(b) else { return 0.4 }
        if fa == fb { return 0.85 }
        return neighbours[fa]?.contains(fb) == true ? 0.4 : 0
    }
}
