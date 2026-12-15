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
check("four genres keep R&B", norm("Dance, Club, Pop, RnB") == "Dance, Club, Pop, R&B")
check("ID3 number code dropped", norm("(13)") == nil)
check("ID3 code before a name", norm("(7)Hip-Hop") == "Hip-Hop")
check("placeholders dropped", norm("Other") == nil && norm("unknown") == nil && norm("  ") == nil)
check("unknown lower case is title-cased", norm("organic downtempo") == "Organic Downtempo")
check("unknown mixed case kept", norm("DnB Liquid VIP") == "DnB Liquid VIP")
check("vague: Electronic", GenreNames.isVague("Electronic"))
check("vague: Dance & EDM", GenreNames.isVague(norm("Dance & EDM")))
check("vague: none", GenreNames.isVague(nil))
check("not vague: Electronic, Techno", !GenreNames.isVague("Electronic, Techno"))
check("slash name stays whole in a list", norm(norm("Minimal / Deep Tech; House")) == "Minimal / Deep Tech, House")
check("normalize is stable", norm(norm("Melodic House; techno")) == norm("Melodic House; techno"))
check("override is normalized", { var x = GenreOverrides(); x.set("tech-house", for: "/t"); return x.genre(for: "/t") == "Tech House" }())

print("TrackPicker genres")
check("same genre in a list scores 1", TrackPicker.genreAffinity("Melodic House, Techno", "Techno") == 1)
check("single genres unchanged", TrackPicker.genreAffinity("Deep House", "Tech House") == 0.85)
check("unknown still 0.4", TrackPicker.genreAffinity(nil, "Techno") == 0.4)

print("LibraryStore")
try? FileManager.default.removeItem(at: tmp)
let store = LibraryStore(overridesURL: tmp)
if let first = store.tracks.first {
    let fileGenre = first.genre
    store.setGenre("Test Genre", for: first.path)
    check("tracks show the override", store.tracks.first?.genre == "Test Genre")
    check("track(at:) shows the override", store.track(at: first.path)?.genre == "Test Genre")
    check("override is saved", GenreOverrides.load(from: tmp).genre(for: first.path) == "Test Genre")
    check("a new store reads it", LibraryStore(overridesURL: tmp).track(at: first.path)?.genre == "Test Genre")
    store.setGenre(nil, for: first.path)
    check("clearing brings back the file's genre", store.track(at: first.path)?.genre == fileGenre)
} else {
    print("  skip: library cache is empty")
}
try? FileManager.default.removeItem(at: tmp)

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
