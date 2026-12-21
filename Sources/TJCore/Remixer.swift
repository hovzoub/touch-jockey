import Foundation

/// Who remixed a track, read from its title: "One By One (Stephen Jusko & DJ Blacklow Remix)"
/// is a remix by **Stephen Jusko & DJ Blacklow**. The artist stays the original one, the way
/// Beatport and Rekordbox keep a separate remixer.
///
/// `candidate` finds the name in the title's brackets and drops the words around it that only
/// describe the version ("Extended", "Radio", "2021", "Tech House"). `names` then tidies the names
/// across the library: a name that is another remixer's name plus more words ("Stephen Jusko &
/// DJ Blacklow Down In West Hollywood") is that remixer's.
public enum Remixer {
    /// Words that end a remixer's credit, the first one found: "X Remix", "X Edit 02", "X dub".
    /// "Version" isn't one: "(Dream Version)", "(US Version)" name no one.
    static let markers: Set<String> = ["remix", "rmx", "mix", "edit", "re-edit", "reedit", "rework", "bootleg", "flip",
                                       "refix", "dub", "vip", "remake", "reprise", "remode"]

    /// Words that describe the version, not who made it. Dropped from the end of the name; from
    /// its start too, except numbers ("7 Skies").
    static let descriptors: Set<String> = [
        "extended", "radio", "club", "original", "instrumental", "vocal", "acoustic", "intro", "outro", "single",
        "explicit", "clean", "live", "short", "long", "main", "full", "special", "official", "anniversary",
        "&", "and", "x", "vs", "vs.", "feat.", "ft.", "-", "–", "with", "12''", "12\"", "7\"", "7''",
        "ruff", "nasty", "slut",
    ]

    /// Words that join two remixers: a longer name that goes on with one isn't a shorter one's.
    static let joiners: Set<String> = ["&", "and", "x", "vs", "vs.", "feat.", "ft.", "with", "+", ","]

    /// Genres, lowercased, for dropping "Tech House" from "DJ Blacklow Tech House Remix".
    static let genres: Set<String> = Set(GenreNames.standard.map { $0.lowercased() })

    /// The remixer named in the title's brackets, before the library-wide tidying; nil for an
    /// "(Extended Mix)" or "(Radio Edit)" that names no one.
    public static func candidate(in title: String) -> String? {
        for group in brackets(title).reversed() {
            if let name = name(in: group) { return name }
        }
        return nil
    }

    /// The remixer of each title (path → name), with the names tidied across the library.
    public static func names(_ titles: [String: String]) -> [String: String] {
        var found: [String: String] = [:]
        for (path, title) in titles { if let c = candidate(in: title) { found[path] = c } }
        let known = Set(found.values)
        // Shortest first, so the shortest known name a longer one starts with wins.
        let byLength = known.sorted { $0.count < $1.count }
        var tidy: [String: String] = [:]
        for name in known {
            let lower = name.lowercased()
            tidy[name] = byLength.first { p in
                guard p != name, lower.hasPrefix(p.lowercased() + " ") else { return false }
                let next = lower.dropFirst(p.count + 1).split(separator: " ").first.map(String.init) ?? ""
                return !joiners.contains(next)
            } ?? name
        }
        return found.mapValues { tidy[$0] ?? $0 }
    }

    /// The artist, title and remixer to show when the artist tag names the remixer, as uploads
    /// often do: "The Beatles - Eleanor Rigby (Marc Stout Remix)" by Marc Stout is The Beatles'
    /// "Eleanor Rigby", remixed by Marc Stout. An uploader's account named after the artist
    /// ("VandeluxMusicRemixes" for "Vandelux - …") gives way to the title's artist the same way.
    /// Without an artist in the title the remixer isn't shown twice: the artist column has them.
    public static func untangle(artist: String, title: String, remixer: String) -> (artist: String, title: String, remixer: String?) {
        let same = compact(artist) == compact(remixer)
            || TrackNames.artists(artist).contains(compact(remixer))
        let prefix = artistPrefix(title)
        if let (a, rest) = prefix {
            let key = compact(a)
            let uploader = key.count >= 4 && compact(artist) != key && compact(artist).contains(key)
            if same || uploader { return (a, rest, remixer) }
        }
        return (artist, title, same ? nil : remixer)
    }

    /// "Artist - Title": the part before the first " - " outside brackets, when there is one and
    /// it has no brackets itself ("In The Dark - Extended Mix" has one, but the artist is never the remixer there).
    static func artistPrefix(_ title: String) -> (String, String)? {
        guard let r = title.range(of: " - ") ?? title.range(of: " – ") else { return nil }
        let a = title[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        let rest = title[r.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !rest.isEmpty, !a.contains("("), !a.contains("[") else { return nil }
        return (a, rest)
    }

    /// Lowercased letters and digits only: "Marc Stout" and "MARC-STOUT" are the same name.
    static func compact(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// The text inside each "(…)" and "[…]", in order.
    static func brackets(_ title: String) -> [String] {
        var out: [String] = [], depth = 0, current = ""
        for ch in title {
            if ch == "(" || ch == "[" {
                if depth == 0 { current = "" } else { current.append(ch) }
                depth += 1
            } else if (ch == ")" || ch == "]") && depth > 0 {
                depth -= 1
                if depth == 0 { out.append(current) } else { current.append(ch) }
            } else if depth > 0 {
                current.append(ch)
            }
        }
        return out
    }

    /// The name in one bracket's text: the words before its first marker that has any, without
    /// descriptors ("Dub Pistols Remix" is Dub Pistols').
    static func name(in group: String) -> String? {
        let words = group.split(whereSeparator: { $0 == " " }).map(String.init)
        for (m, w) in words.enumerated() where markers.contains(bare(w)) {
            if let name = name(Array(words[..<m])) { return name }
        }
        return nil
    }

    private static func name(_ words: [String]) -> String? {
        var name = words
        // "Above & Beyond's nasty dub" and "Eddie Thoneick’s Liberté mix" are theirs: cut after the 's.
        if let i = name.firstIndex(where: { w in ["'s", "’s"].contains { w.lowercased().hasSuffix($0) } }) {
            name = Array(name[...i])
            name[i].removeLast(2)
        }
        var trimmed = true
        while trimmed, !name.isEmpty {
            trimmed = false
            // A genre of up to three words at the end: "Tech House", "Future House".
            for n in stride(from: min(3, name.count), through: 1, by: -1)
            where genres.contains(name.suffix(n).map(bare).joined(separator: " ")) {
                name.removeLast(n); trimmed = true; break
            }
            if let w = name.last, isDescriptor(w) || markers.contains(bare(w)) { name.removeLast(); trimmed = true }
        }
        while let w = name.first, descriptors.contains(bare(w)) { name.removeFirst() }
        let joined = name.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }

    /// A word that only describes the version: a descriptor, a year ("2021"), an ordinal ("30th"),
    /// a decade ("80s", "2020's"), or a genre joined with a hyphen ("Slut-House").
    static func isDescriptor(_ word: String) -> Bool {
        let w = bare(word)
        if w.isEmpty || descriptors.contains(w) { return true }
        if w.allSatisfy(\.isNumber) { return true }
        for suffix in ["st", "nd", "rd", "th", "s", "'s", "’s"] where w.hasSuffix(suffix) {
            let head = w.dropLast(suffix.count)
            if !head.isEmpty, head.allSatisfy(\.isNumber) { return true }
        }
        if w.contains("-"), w.split(separator: "-").allSatisfy({ descriptors.contains(String($0)) || genres.contains(String($0)) }) {
            return true
        }
        return false
    }

    /// Lowercased, without surrounding punctuation.
    static func bare(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.:;!?\"“”"))
    }
}

/// Splitting a credit into names.
enum TrackNames {
    /// "Lana Del Rey x Marc Stout" → the compacted names of both.
    static func artists(_ artist: String) -> Set<String> {
        var s = " " + artist.lowercased() + " "
        for sep in [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " vs. ", " vs ", " x ", ", ", "; ", " with ", " & ", " and "] {
            s = s.replacingOccurrences(of: sep, with: "|")
        }
        return Set(s.split(separator: "|").map { Remixer.compact(String($0)) }.filter { !$0.isEmpty })
    }
}
