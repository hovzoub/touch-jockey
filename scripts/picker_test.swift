// TrackPicker: how Auto, Cue a match and Level 1 choose the next track (no audio).
// Part 1 checks the scoring on made-up tracks. Part 2 runs 30 Auto picks in a row over the real
// library (read only), the old way and the new, and compares how often the genre or artist jumps.
// Run with scripts/picker_test.sh (builds first).
import Foundation
import TJCore

var failures = 0
func check(_ label: String, _ cond: Bool) {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)")
}

func track(_ title: String, _ artist: String, bpm: Double, key: String?, genre: String?) -> LibraryTrack {
    var d: [String: Any] = ["path": "/t/\(artist)/\(title)", "title": title, "artist": artist, "album": "",
                            "duration": 300, "bpm": bpm, "bpmConfidence": 1, "modified": 0, "size": 1, "onRemote": true]
    if let key { d["key"] = key }
    if let genre { d["genre"] = genre }
    return try! JSONDecoder().decode(LibraryTrack.self, from: JSONSerialization.data(withJSONObject: d))
}

struct Seeded: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
}

print("Scoring")
let ctx = TrackPicker.Context(bpm: 124, key: "8A", genre: "Melodic Techno", title: "Now", artist: "Stephan Bodzin",
                              path: "/t/now", recentArtists: ["Argy"])
let sameGenre = track("A", "Mathame", bpm: 124, key: "9A", genre: "Melodic Techno")
let relatedGenre = track("B", "Lane 8", bpm: 124, key: "9A", genre: "Melodic House")
let farGenre = track("C", "Radiohead", bpm: 124, key: "8A", genre: "Rock")
let sameArtist = track("D", "Stephan Bodzin", bpm: 124, key: "8A", genre: "Melodic Techno")
let recentArtist = track("E", "Argy", bpm: 124, key: "8A", genre: "Melodic Techno")
let tooFast = track("F", "Tale Of Us", bpm: 133, key: "8A", genre: "Melodic Techno")
let halfTime = track("G", "Tale Of Us", bpm: 62, key: "8A", genre: "Melodic Techno")
let remix = track("Now (Tale Of Us remix)", "Stephan Bodzin", bpm: 124, key: "8A", genre: "Melodic Techno")
let clash = track("H", "Mind Against", bpm: 124, key: "2B", genre: "Melodic Techno")
func score(_ t: LibraryTrack, ready: TrackPicker.Readiness = .remote, liked: Bool = false, w: Double = 0) -> Double? {
    TrackPicker.ranked([.init(t, readiness: ready, liked: liked)], after: ctx, readyWeight: w).first?.score
}
check("same genre beats a related one", score(sameGenre)! > score(relatedGenre)!)
check("a related genre beats Rock, even with Rock in the same key", score(relatedGenre)! > score(farGenre)!)
check("same artist back to back loses to another artist", score(sameArtist)! < score(sameGenre)!)
check("an artist from the last few loses too", score(recentArtist)! < score(sameGenre)!)
check("tempo over 6% away is left out", score(tooFast) == nil)
check("half tempo is left out (SYNC would play it double speed)", score(halfTime) == nil)
check("another version of the playing song is left out", score(remix) == nil)
check("a key clash scores below a neighbour", score(clash)! < score(sameGenre)!)
check("liked counts a little", score(sameGenre, liked: true)! > score(sameGenre)!)
check("Cue a match: on this Mac beats the server for the same fit",
      score(sameGenre, ready: .analysed, w: 3)! > score(sameGenre, ready: .remote, w: 3)!)
check("Cue a match: a far genre here doesn't beat the right genre on the server",
      score(farGenre, ready: .analysed, w: 3)! < score(sameGenre, ready: .remote, w: 3)!)
check("artist split: feat. credits", TrackPicker.artistNames("David Guetta feat. Sia") == ["david guetta", "sia"])
check("artist split: Above & Beyond stays one", TrackPicker.artistNames("Above & Beyond") == ["above & beyond"])
check("genre: Melodic Techno ~ Melodic House is related", TrackPicker.genreAffinity("Melodic Techno", "Melodic House") == 0.4)
check("genre: Trance vs Rock is unrelated", TrackPicker.genreAffinity("Trance", "Rock") == 0)

print("Energy (Auto's arc)")
let eCtx = TrackPicker.Context(bpm: 124, key: "8A", genre: "Melodic Techno", title: "Now", artist: "Stephan Bodzin",
                               path: "/t/now", targetEnergy: 0.6)
func eScore(_ t: LibraryTrack, energy: Double?, ctx c: TrackPicker.Context = eCtx) -> Double {
    TrackPicker.ranked([.init(t, readiness: .remote, energy: energy)], after: c, readyWeight: 0).first!.score
}
check("near the target energy beats far from it", eScore(sameGenre, energy: 0.62) > eScore(sameGenre, energy: 0.3) + 1)
check("unknown energy scores between the two", eScore(sameGenre, energy: nil) < eScore(sameGenre, energy: 0.6)
      && eScore(sameGenre, energy: nil) > eScore(sameGenre, energy: 0.2))
check("a fifth of the scale away or more gets nothing for energy", TrackPicker.energyPoints(0.35, target: 0.6) == 0)
check("without a target, energy doesn't count", score(sameGenre)! == TrackPicker.ranked([.init(sameGenre, energy: 0.1)], after: ctx, readyWeight: 0).first!.score)
check("energy doesn't beat the genre: a far genre on target loses to the same genre a little off",
      eScore(farGenre, energy: 0.6) < eScore(sameGenre, energy: 0.5))
var rising = eCtx; rising.rising = true
let stepUp = track("U", "Mathame", bpm: 124, key: "9A", genre: "Melodic Techno")
let stepDown = track("D2", "Mathame", bpm: 124, key: "7A", genre: "Melodic Techno")
check("rising: a Camelot step up (8A → 9A) gets a little more", eScore(stepUp, energy: 0.6, ctx: rising) > eScore(stepDown, energy: 0.6, ctx: rising))
check("not rising: no difference", eScore(stepUp, energy: 0.6) == eScore(stepDown, energy: 0.6))
check("Camelot step up wraps 12 → 1", MusicalKey.isStepUp(from: "12B", to: "1B") && !MusicalKey.isStepUp(from: "8A", to: "9B"))

print("Variety")
let field = (0..<12).map { track("T\($0)", "Artist \($0)", bpm: 124 + Double($0 % 4) * 0.5, key: ["8A", "9A", "7A", "8B"][$0 % 4],
                                    genre: "Melodic Techno") }
let ranked = TrackPicker.ranked(field.map { .init($0) }, after: ctx, readyWeight: 0)
var rng = Seeded(s: 7)
let picks = (0..<200).compactMap { _ in TrackPicker.pick(ranked, using: &rng)?.track.path }
let distinct = Set(picks).count
check("picks vary among the best (\(distinct) different in 200)", distinct >= 4)
let worst = Set(ranked.filter { $0.score < ranked[0].score - 2 }.map(\.track.path))
check("never one more than 2 points below the best", picks.allSatisfy { !worst.contains($0) })

// MARK: Real library

print("Your library: 30 Auto picks in a row, old way vs new")
let store = LibraryStore()
let fm = FileManager.default
let lib = store.tracks.filter { t in
    guard let b = t.bpm, b > 0 else { return false }
    return (t.bpmConfidence ?? 1) >= 0.25 && t.duration >= 180
}
let local = Set(lib.filter { fm.fileExists(atPath: $0.path) }.map(\.path))
print("  \(lib.count) usable tracks, \(local.count) on this Mac")

func oldPick(after a: LibraryTrack, from usable: [LibraryTrack], rng: inout Seeded) -> LibraryTrack? {
    let song = TrackPicker.songName(a.title)
    let matching = usable.filter { b in
        b.path != a.path && abs(b.bpm! / a.bpm! - 1) <= 0.06 && !(TrackPicker.songName(b.title) == song && b.artist == a.artist)
    }
    func clash(_ b: LibraryTrack) -> Int { a.key.flatMap { ka in b.key.map { MusicalKey.compatibility(ka, $0) } } ?? 2 }
    let best = matching.map(clash).min() ?? 2
    let partners = matching.filter { clash($0) == best }
    let here = partners.filter { local.contains($0.path) }
    return (here.isEmpty ? partners : here).randomElement(using: &rng)
}

func newPick(after a: LibraryTrack, from usable: [LibraryTrack], recent: [String], rng: inout Seeded) -> LibraryTrack? {
    let c = TrackPicker.Context(bpm: a.bpm!, key: a.key, genre: a.genre, title: a.title, artist: a.artist,
                                path: a.path, recentArtists: recent)
    let cands = usable.map { TrackPicker.Candidate($0, readiness: local.contains($0.path) ? .analysed : .remote) }
    return TrackPicker.pick(TrackPicker.ranked(cands, after: c, readyWeight: 0.75), using: &rng)?.track
}

// Keep the original benchmark when possible. Otherwise sample the available
// library with the same seed for both pickers so the comparison actually runs.
let preferredStarts = lib.filter { $0.genre == "Melodic Techno" }
let starts = preferredStarts.isEmpty ? lib : preferredStarts
print("  eligible starting tracks: \(starts.count)")

func run(_ name: String, seed: UInt64, _ next: (LibraryTrack, [LibraryTrack], [String], inout Seeded) -> LibraryTrack?)
    -> (genreJumps: Int, farJumps: Int, artistRepeats: Int, localShare: Double) {
    var rng = Seeded(s: seed)
    guard var cur = starts.randomElement(using: &rng) else { return (0, 0, 0, 0) }
    var played: Set<String> = [cur.path], artists: [String] = [cur.artist]
    var genreJumps = 0, farJumps = 0, artistRepeats = 0, localCount = 0, n = 0
    for _ in 0..<30 {
        let usable = lib.filter { !played.contains($0.path) }
        guard let nx = next(cur, usable, Array(artists.dropLast().reversed()), &rng) else { break }
        n += 1
        if (nx.genre ?? "") != (cur.genre ?? "") { genreJumps += 1 }
        if TrackPicker.genreAffinity(cur.genre, nx.genre) == 0 { farJumps += 1 }
        if artists.suffix(3).contains(where: { !TrackPicker.artistNames($0).isDisjoint(with: TrackPicker.artistNames(nx.artist)) }) { artistRepeats += 1 }
        if local.contains(nx.path) { localCount += 1 }
        played.insert(nx.path); artists.append(nx.artist); cur = nx
    }
    return (genreJumps, farJumps, artistRepeats, n == 0 ? 0 : Double(localCount) / Double(n))
}

var old = (0, 0, 0, 0.0), new = (0, 0, 0, 0.0)
for seed in UInt64(1)...20 {
    let o = run("old", seed: seed) { a, u, _, r in oldPick(after: a, from: u, rng: &r) }
    let w = run("new", seed: seed) { a, u, rec, r in newPick(after: a, from: u, recent: rec, rng: &r) }
    old.0 += o.0; old.1 += o.1; old.2 += o.2; old.3 += o.3 / 20
    new.0 += w.0; new.1 += w.1; new.2 += w.2; new.3 += w.3 / 20
}
print("  over 20 runs of 30 picks:          old   new")
print(String(format: "  genre changes                    %4d  %4d", old.0, new.0))
print(String(format: "  jumps to an unrelated genre      %4d  %4d", old.1, new.1))
print(String(format: "  artist again within 3 tracks     %4d  %4d", old.2, new.2))
print(String(format: "  picks already on this Mac        %3.0f%%  %3.0f%%", old.3 * 100, new.3 * 100))
if !lib.isEmpty {
    check("fewer jumps to an unrelated genre", new.1 < old.1)
    check("fewer artist repeats", new.2 <= old.2)
}

// MARK: Energy arcs over the real library

print("Your library: energy arcs, 12 picks from a middling start, 20 runs each")
var energyOf: [String: Double] = [:]
for t in lib { if let a = AnalysisCache.load(t.url, stamp: t.stamp) { energyOf[t.path] = TrackStructure(waveform: a.waveform, grid: a.grid).energy } }
print("  energy known for \(energyOf.count) of \(lib.count)")
func arcRun(_ arc: AutoArc?, seed: UInt64) -> [Double] {
    var rng = Seeded(s: seed)
    let calm = lib.filter { (0.38...0.48).contains(energyOf[$0.path] ?? 1) }
    guard var cur = calm.randomElement(using: &rng), let e0 = energyOf[cur.path] else { return [] }
    var played: Set<String> = [cur.path], energies = [e0]
    for step in 0..<12 {
        let e = energies.last ?? e0
        let target = arc.map { $0.target(start: e0, current: e, step: step, drift: Double.random(in: -1...1, using: &rng)) }
        let c = TrackPicker.Context(bpm: cur.bpm!, key: cur.key, genre: cur.genre, title: cur.title, artist: cur.artist,
                                    path: cur.path, targetEnergy: target?.energy, rising: target?.rising ?? false)
        let cands = lib.filter { !played.contains($0.path) }.map { TrackPicker.Candidate($0, energy: energyOf[$0.path]) }
        guard let nx = TrackPicker.pick(TrackPicker.ranked(cands, after: c, readyWeight: 0), using: &rng)?.track else { break }
        played.insert(nx.path); energies.append(energyOf[nx.path] ?? e); cur = nx
    }
    return energies
}
func meanRise(_ arc: AutoArc?) -> (rise: Double, wobble: Double) {
    var rise = 0.0, wobble = 0.0
    for seed in UInt64(1)...20 {
        let es = arcRun(arc, seed: seed)
        guard es.count > 6 else { continue }
        let last: Double = es.suffix(3).reduce(0, +) / 3
        rise += (last - es[0]) / 20
        let steps: [Double] = zip(es, es.dropFirst()).map { abs($0.1 - $0.0) }
        let total: Double = steps.reduce(0, +)
        wobble += total / Double(steps.count) / 20
    }
    return (rise, wobble)
}
let none = meanRise(nil), steadyArc = meanRise(.steady), build = meanRise(.build)
print(String(format: "  no arc: rise %+.2f, step %.2f · steady: rise %+.2f, step %.2f · build: rise %+.2f, step %.2f",
             none.rise, none.wobble, steadyArc.rise, steadyArc.wobble, build.rise, build.wobble))
if energyOf.count > 100 {
    check("build raises the energy over a set more than steady does", build.rise > steadyArc.rise + 0.05)
    check("steady moves less from track to track than no arc", steadyArc.wobble < none.wobble)
}

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
