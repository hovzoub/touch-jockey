// Genre overrides: setting, clearing, saving, and LibraryStore showing them (no audio).
// Uses a temporary overrides file; reads the real library cache but never writes it.
// Run with scripts/genres_test.sh (builds first).
import Foundation
import TJCore

var failures = 0
func check(_ label: String, _ cond: Bool) {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)")
}

print("GenreOverrides")
var o = GenreOverrides()
o.set("  Melodic Techno ", for: "/a.mp3")
check("genre is trimmed", o.genre(for: "/a.mp3") == "Melodic Techno")
o.set("   ", for: "/a.mp3")
check("blank clears", o.genre(for: "/a.mp3") == nil)
o.set("Progressive House", for: "/a/b c.flac")
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tj-genres-\(UUID().uuidString).json")
o.save(to: tmp)
check("round-trips through the file", GenreOverrides.load(from: tmp) == o)
check("file keeps slashes readable", (try? String(contentsOf: tmp))?.contains("\"/a/b c.flac\"") == true)
check("missing file loads empty", GenreOverrides.load(from: tmp.appendingPathExtension("none")).genres.isEmpty)

print("GenreNames")
func norm(_ s: String?) -> String? { GenreNames.normalize(s) }
check("case and hyphens: deep-house", norm("deep-house") == "Deep House")
check("all caps: DEEP HOUSE", norm("DEEP HOUSE") == "Deep House")
check("D&B is Drum & Bass", norm("D&B") == "Drum & Bass")
check("Drum n Bass is Drum & Bass", norm("Drum n Bass") == "Drum & Bass")
check("dnb is Drum & Bass", norm("dnb") == "Drum & Bass")
check("hip hop is Hip-Hop", norm("hip hop") == "Hip-Hop")
check("RnB is R&B", norm("RnB") == "R&B")
check("Beatport's slash name stays whole", norm("Minimal / Deep Tech") == "Minimal / Deep Tech")
check("Melodic House & Techno kept", norm("melodic house & techno") == "Melodic House & Techno")
check("several genres kept", norm("Melodic House; Techno") == "Melodic House, Techno")
check("slash-separated genres split", norm("Indie Dance / Nu Disco") == "Indie Dance, Nu Disco")
check("repeats dropped", norm("House;house;HOUSE") == "House")
check("at most four", GenreNames.split(norm("House;Techno;Trance;Dubstep;Ambient")).count == 4)
check("Electro is its own genre", norm("Electro") == "Electro")
check("Electro is not vague", !GenreNames.isVague("Electro"))
check("Alternative Rock kept", norm("Alternative Rock") == "Alternative Rock")
check("accents folded: Électronique", norm("Électronique, Dance") == "Electronic, Dance")
check("typo electonica", norm("electonica") == "Electronica")
check("YouTube category dropped", norm("People & Blogs") == nil)
check("Club is Dance, RnB is R&B", norm("Dance, Club, Pop, RnB") == "Dance, Pop, R&B")
check("ID3 number code dropped", norm("(13)") == nil)
check("ID3 code before a name", norm("(7)Hip-Hop") == "Hip-Hop")
check("placeholders dropped", norm("Other") == nil && norm("unknown") == nil && norm("  ") == nil)
check("a name off the list maps to the listed genre it names", norm("organic downtempo") == "Downtempo")
check("DnB Liquid VIP is Liquid Drum & Bass", norm("DnB Liquid VIP") == "Liquid Drum & Bass")
check("Deep Techno is Raw Techno", norm("Deep Techno") == "Raw Techno")
check("Country Rock is Rock (later word wins a tie)", norm("Country Rock") == "Rock")
check("a name matching nothing is dropped: Fire Island", norm("Fire Island") == nil)
check("a name matching nothing is dropped: Gay", norm("Gay") == nil)
check("Électronique alone is Electronic", norm("Électronique") == "Electronic")
check("every listed genre is its own canonical name", GenreNames.standard.allSatisfy { GenreNames.canonical($0) == $0 && GenreNames.isListed($0) })
check("the list has no repeats", Set(GenreNames.standard).count == GenreNames.standard.count)
check("vague: Electronic", GenreNames.isVague("Electronic"))
check("vague: Dance & EDM", GenreNames.isVague(norm("Dance & EDM")))
check("vague: none", GenreNames.isVague(nil))
check("not vague: Electronic, Techno", !GenreNames.isVague("Electronic, Techno"))
check("slash name stays whole in a list", norm(norm("Minimal / Deep Tech; House")) == "Minimal / Deep Tech, House")
check("normalize is stable", norm(norm("Melodic House; techno")) == norm("Melodic House; techno"))
check("override is normalized", { var x = GenreOverrides(); x.set("tech-house", for: "/t"); return x.genre(for: "/t") == "Tech House" }())

print("Genre families (the Vibe menu)")
do {
    let f = GenreNames.families(of: ["Deep House, Tech House", "Deep House", "House", "Techno", nil, "Nu Disco", "Melodic Techno, Techno"])
    check("families in the list's order, empty ones left out", f.map(\.name) == ["House", "Techno", "Disco & dance"])
    check("a track with two genres of one family counts once", f.first?.tracks == 3)
    check("genres most used first, then by name", f.first?.genres.map(\.name) == ["Deep House", "House", "Tech House"])
    check("genre counts", f.first?.genres.map(\.tracks) == [2, 1, 1])
    check("Techno family: 2 tracks, Techno before Melodic Techno", f[1].tracks == 2 && f[1].genres.map(\.name) == ["Techno", "Melodic Techno"])
    check("off-list genres ignored", GenreNames.families(of: ["Fire Island", "Gay"]).isEmpty)
    check("a repeated genre counts once per track", GenreNames.families(of: ["House, House"]).first?.genres.first?.tracks == 1)
}

print("TrackPicker genres")
check("same genre in a list scores 1", TrackPicker.genreAffinity("Melodic House, Techno", "Techno") == 1)
check("single genres unchanged", TrackPicker.genreAffinity("Deep House", "Tech House") == 0.85)
check("unknown still 0.4", TrackPicker.genreAffinity(nil, "Techno") == 0.4)

print("LibraryStore")
try? FileManager.default.removeItem(at: tmp)
let store = LibraryStore(overridesURL: tmp)
if let first = store.tracks.first {
    let fileGenre = first.genre
    // A listed genre that isn't the file's own, since only listed genres are kept.
    let test = GenreNames.split(fileGenre).contains("Acid") ? "Jungle" : "Acid"
    store.setGenre(test, for: first.path)
    check("tracks show the override", store.tracks.first?.genre == test)
    check("track(at:) shows the override", store.track(at: first.path)?.genre == test)
    check("override is saved", GenreOverrides.load(from: tmp).genre(for: first.path) == test)
    check("a new store reads it", LibraryStore(overridesURL: tmp).track(at: first.path)?.genre == test)
    store.setGenre(nil, for: first.path)
    check("clearing brings back the file's genre", store.track(at: first.path)?.genre == fileGenre)
} else {
    print("  skip: library cache is empty")
}
try? FileManager.default.removeItem(at: tmp)

print("GenreSuggestions mapping")
check("Electronic---Deep House is Deep House", GenreSuggestions.mapped("Electronic---Deep House") == "Deep House")
check("Electronic---Psy-Trance is Psytrance", GenreSuggestions.mapped("Electronic---Psy-Trance") == "Psytrance")
check("Pop---K-pop is Pop", GenreSuggestions.mapped("Pop---K-pop") == "Pop")
check("Rock---Alternative Rock is Alternative Rock", GenreSuggestions.mapped("Rock---Alternative Rock") == "Alternative Rock")
check("Electronic---Drum n Bass is Drum & Bass", GenreSuggestions.mapped("Electronic---Drum n Bass") == "Drum & Bass")
check("Hip Hop---Boom Bap is Hip-Hop", GenreSuggestions.mapped("Hip Hop---Boom Bap") == "Hip-Hop")
check("Funk / Soul---Disco is Soul", GenreSuggestions.mapped("Funk / Soul---Disco") == "Soul")
check("Electronic---Tech Trance kept", GenreSuggestions.mapped("Electronic---Tech Trance") == "Tech Trance")
check("a style off the list is Electronic", GenreSuggestions.mapped("Electronic---Leftfield") == "Electronic")

print("GenreOverrides moving onto the list")
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tj-move-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let off = dir.appendingPathComponent("off.json"), listed = dir.appendingPathComponent("listed.json")
    func backup(_ u: URL) -> URL { u.deletingPathExtension().appendingPathExtension("before-genre-list.json") }
    try! Data(#"{"/x": "Fire Island, House"}"#.utf8).write(to: off)
    check("an off-list name is dropped as it loads", GenreOverrides.load(from: off).genres == ["/x": "House"])
    check("the file as it was is backed up", (try? String(contentsOf: backup(off))) == #"{"/x": "Fire Island, House"}"#)
    try! Data(#"{"/y": "Deep House, Techno"}"#.utf8).write(to: listed)
    check("listed genres load unchanged", GenreOverrides.load(from: listed).genres == ["/y": "Deep House, Techno"])
    check("no backup when nothing changed", !FileManager.default.fileExists(atPath: backup(listed).path))
}

print("Real library (read only)")
real: do {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TouchJockey", isDirectory: true)
    let cacheURL = support.appendingPathComponent("library-v2.json"), realOverrides = GenreOverrides.defaultURL
    // A copy of the overrides, so loading it can't leave a backup next to the real file.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tj-real-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let overridesCopy = dir.appendingPathComponent("genre-overrides.json")
    try? FileManager.default.copyItem(at: realOverrides, to: overridesCopy)
    guard FileManager.default.fileExists(atPath: cacheURL.path) else { print("  skip: no library cache"); break real }

    var raw: [String: Int] = [:]
    if let data = try? Data(contentsOf: cacheURL), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        for t in list { if let g = t["genre"] as? String { raw[g, default: 0] += 1 } }
    }
    if let data = try? Data(contentsOf: realOverrides), let map = try? JSONDecoder().decode([String: String].self, from: data) {
        for g in map.values { raw[g, default: 0] += 1 }
    }
    print("  raw genre -> now (tracks)")
    for (g, n) in raw.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
        let now = GenreNames.normalize(g)
        print("    \(g.debugDescription) -> \(now.map { $0.debugDescription } ?? "none") (\(n))")
    }

    let store = LibraryStore(overridesURL: overridesCopy, cacheURL: cacheURL)
    let off = store.tracks.flatMap { GenreNames.split($0.genre) }.filter { !GenreNames.isListed($0) }
    check("every genre the library shows is on the list (\(store.tracks.count) tracks)", off.isEmpty)
    if !off.isEmpty { print("    off the list: \(Set(off).sorted())") }

    // Set TJ_GENRES_BEFORE to a { path: shown genre } dump from the code before the list.
    if let before = ProcessInfo.processInfo.environment["TJ_GENRES_BEFORE"],
       let data = try? Data(contentsOf: URL(fileURLWithPath: before)),
       let old = try? JSONDecoder().decode([String: String].self, from: data) {
        var changed: [String: Int] = [:]
        for t in store.tracks where (old[t.path] ?? "") != (t.genre ?? "") {
            changed["\((old[t.path] ?? "").debugDescription) -> \((t.genre ?? "").debugDescription)", default: 0] += 1
        }
        print("  tracks whose shown genre changed: \(changed.values.reduce(0, +)) of \(store.tracks.count)")
        for (c, n) in changed.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) { print("    \(c) (\(n))") }
    } else {
        print("  (set TJ_GENRES_BEFORE to compare with the genres shown before)")
    }
}

print("LibraryStore with guessed genres")
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tj-guess-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cacheURL = dir.appendingPathComponent("library.json"), suggestionsURL = dir.appendingPathComponent("suggestions.json")
    let overridesURL = dir.appendingPathComponent("overrides.json")
    // Tracks as the library cache stores them (dates in seconds since 2001).
    func track(_ name: String, _ genre: String?) -> [String: Any] {
        var t: [String: Any] = ["path": "/x/\(name).mp3", "title": name, "artist": "A", "album": "", "duration": 300,
                                "modified": 1000, "size": 100, "tagsVersion": LibraryStore.tagsVersion]
        if let genre { t["genre"] = genre }
        return t
    }
    let cache = [track("vague", "Electronic"), track("specific", "Techno"), track("overridden", nil), track("low", nil),
                 track("stale", nil), track("none", nil)]
    try! JSONSerialization.data(withJSONObject: cache).write(to: cacheURL)
    let when = Date(timeIntervalSinceReferenceDate: 1000)
    func entry(_ styles: [(String, Double)], size: Int = 100) -> GenreSuggestions.Entry {
        GenreSuggestions.Entry(size: size, modified: when, styles: styles.map { GenreSuggestions.Style($0.0, $0.1) })
    }
    let sure = entry([("Electronic---Psy-Trance", 0.6), ("Electronic---Progressive House", 0.4), ("Electronic---Trance", 0.35)])
    GenreSuggestions([
        "/x/vague.mp3": sure, "/x/specific.mp3": sure, "/x/overridden.mp3": sure,
        "/x/low.mp3": entry([("Electronic---House", 0.29), ("Electronic---Techno", 0.2)]),
        "/x/stale.mp3": entry([("Electronic---House", 0.8)], size: 999),
    ]).save(to: suggestionsURL)
    var o = GenreOverrides(); o.set("Deep House", for: "/x/overridden.mp3"); o.save(to: overridesURL)

    let s = LibraryStore(overridesURL: overridesURL, detailsURL: dir.appendingPathComponent("details.json"), cacheURL: cacheURL,
                         removedURL: dir.appendingPathComponent("removed.json"), suggestionsURL: suggestionsURL)
    let vague = s.track(at: "/x/vague.mp3")
    check("vague tag gets the guess (two sure styles)", vague?.genre == "Psytrance, Progressive House")
    check("guess is marked", vague?.genreGuessed == true)
    check("tracks shows the guess too", s.tracks.first { $0.path == "/x/vague.mp3" }?.genreGuessed == true)
    check("fileTrack has no guess", s.fileTrack(at: "/x/vague.mp3")?.genre == "Electronic" && s.fileTrack(at: "/x/vague.mp3")?.genreGuessed == nil)
    check("specific tag kept", s.track(at: "/x/specific.mp3")?.genre == "Techno" && s.track(at: "/x/specific.mp3")?.genreGuessed == nil)
    check("override beats the guess", s.track(at: "/x/overridden.mp3")?.genre == "Deep House" && s.track(at: "/x/overridden.mp3")?.genreGuessed == nil)
    check("score under 0.3 ignored", s.track(at: "/x/low.mp3")?.genre == nil)
    check("stale stamp ignored", s.track(at: "/x/stale.mp3")?.genre == nil)
    check("no suggestion, no genre", s.track(at: "/x/none.mp3")?.genre == nil && s.track(at: "/x/none.mp3")?.genreGuessed == nil)
    s.setGenre("House", for: "/x/vague.mp3")
    check("user's genre replaces the guess", s.track(at: "/x/vague.mp3")?.genre == "House" && s.track(at: "/x/vague.mp3")?.genreGuessed == nil)
    s.setGenre(nil, for: "/x/vague.mp3")
    check("clearing it brings the guess back", s.track(at: "/x/vague.mp3")?.genreGuessed == true)
    s.save()
    let saved = (try? String(contentsOf: cacheURL)) ?? ""
    check("cache never stores a guess", !saved.contains("Psytrance") && !saved.contains("genreGuessed"))
}

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
