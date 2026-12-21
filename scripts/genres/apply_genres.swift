// Replaces track genres with the ones guessed from the audio (genre-suggestions.json, written by
// tj-genres.sh) where the model is sure and the current genre is missing, vague or far off.
// Writes them as genre overrides, so the audio files aren't changed; restore a backup of
// genre-overrides.json to undo. Quit Touch Jockey first: it keeps the overrides in memory.
//
//   scripts/genres/apply-genres.sh [--no-build] [--apply] [--min 0.45] [--csv changes.csv]
//
// Without --apply it only reports (a dry run). A track changes when the model's best style
// scores at least --min and maps to a genre name, and the current genre (the override, else the
// file's) is missing or vague, or differs: none of the top three styles, and not a close genre
// (TrackPicker.genreAffinity under 0.85). Close genres stay: Discogs has no Melodic Techno,
// Melodic House or Indie Dance, so those tags are more precise than the model's nearest style.
import Foundation
import TJCore

var apply = false, minScore = 0.45, csvPath: String?
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--apply": apply = true
    case "--min": minScore = Double(args.next() ?? "") ?? minScore
    case "--csv": csvPath = args.next()
    default: print("Unknown option \(a)"); exit(2)
    }
}

let store = LibraryStore()  // reads the library cache; never scans or saves it
let suggestions = GenreSuggestions.load()
let overrides = store.genreOverrides

var changes: [(LibraryTrack, String?, String, GenreSuggestions.Entry)] = []
var noSuggestion = 0, stale = 0, unsure = 0, same = 0, close = 0
for t in store.tracks {
    guard let e = suggestions.entries[t.path] else { noSuggestion += 1; continue }
    guard let stamp = t.stamp, e.size == stamp.size, abs(e.modified.timeIntervalSince(stamp.modified)) < 1 else {
        stale += 1; continue
    }
    guard let best = e.styles.first, best.score >= minScore, let top = GenreSuggestions.mapped(best.label) else {
        unsure += 1; continue
    }
    var new = [top]
    if e.styles.count > 1, e.styles[1].score >= minScore, let second = GenreSuggestions.mapped(e.styles[1].label),
       second != top { new.append(second) }
    let newGenre = GenreNames.normalize(new.joined(separator: ", "))!
    let current = overrides.genre(for: t.path) ?? store.fileTrack(at: t.path)?.genre
    if !GenreNames.isVague(current) {
        let top3 = Set(e.styles.prefix(3).compactMap { GenreSuggestions.mapped($0.label) })
        let mine = GenreNames.split(current)
        if current == newGenre || mine.contains(where: top3.contains) { same += 1; continue }
        if TrackPicker.genreAffinity(current, top) >= 0.85 { close += 1; continue }
    }
    changes.append((t, current, newGenre, e))
}

func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
var csv = "artist,title,path,old,new,p1,top3\n"
for (t, old, new, e) in changes {
    let top3 = e.styles.prefix(3).map { "\($0.label) \(String(format: "%.2f", $0.score))" }.joined(separator: "; ")
    csv += [t.artist, t.title, t.path, old ?? "", new, String(format: "%.2f", e.styles[0].score), top3].map(q).joined(separator: ",") + "\n"
}
if let csvPath { try csv.write(toFile: csvPath, atomically: true, encoding: .utf8) }

print("\(store.tracks.count) tracks, \(suggestions.entries.count) with a guess")
print("  to change: \(changes.count)")
print("  kept, same genre in the model's top 3: \(same)")
print("  kept, close genre (more precise than the model's): \(close)")
print("  kept, model under \(minScore): \(unsure)")
print("  no guess: \(noSuggestion), guess for an older version of the file: \(stale)")
var byNew: [String: Int] = [:]; for c in changes { byNew[c.2, default: 0] += 1 }
print("new genres: " + byNew.sorted { $0.value > $1.value }.prefix(15).map { "\($0.key) \($0.value)" }.joined(separator: ", "))
var byOld: [String: Int] = [:]; for c in changes { byOld[c.1 ?? "none", default: 0] += 1 }
print("replacing: " + byOld.sorted { $0.value > $1.value }.prefix(15).map { "\($0.key) \($0.value)" }.joined(separator: ", "))

if apply {
    // Grouped by genre so each group is one save; setGenre clears the override when the new genre
    // is the file's own.
    var groups: [String: [String]] = [:]
    for (t, _, new, _) in changes { groups[new, default: []].append(t.path) }
    for (g, paths) in groups { store.setGenre(g, for: paths) }
    print("Applied: \(changes.count) genres written to genre-overrides.json")
} else {
    print("Dry run: nothing written. Add --apply to write them.")
}
