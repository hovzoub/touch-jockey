import Foundation

/// The fixed list of genres a track can have, and how any genre tag maps onto it.
///
/// Genres work like tags from a set list (`groups`), so one genre is always spelled one way and
/// the library, Auto's vibe and the genre picker all use the same names. File tags spell genres
/// every way: "deep house", "Deep-House", "DEEP HOUSE", "D&B", "Drum n Bass". `canonical` turns each
/// spelling of a listed genre into its name ("Deep House", "Drum & Bass"), maps a name that isn't
/// on the list onto the listed genre it names ("Organic Downtempo" is **Downtempo**, "Deep Techno"
/// is **Raw Techno**), and drops placeholders ("Other", "Unknown", "Music") and names that match
/// nothing. A tag that lists several keeps up to four. A track's genres are written as one string,
/// joined by ", " (`split`).
public enum GenreNames {
    /// How many genres one track keeps.
    public static let maxGenres = 4

    /// The genres a track can have, in families for the genre picker. Mostly Beatport's names
    /// for electronic music, plus the broad ones.
    public static let groups: [(name: String, genres: [String])] = [
        ("House", ["House", "Deep House", "Tech House", "Progressive House", "Melodic House", "Afro House",
                   "Organic House", "Electro House", "Future House", "Bass House", "Jackin House", "Funky House",
                   "Soulful House", "Tropical House", "Euro House", "Big Room"]),
        ("Techno", ["Techno", "Melodic Techno", "Melodic House & Techno", "Peak Time Techno", "Hard Techno",
                    "Raw Techno", "Minimal / Deep Tech", "Minimal", "Deep Tech", "Acid", "Electro"]),
        ("Trance", ["Trance", "Progressive Trance", "Uplifting Trance", "Vocal Trance", "Tech Trance", "Psytrance",
                    "Hard Trance", "Hands Up", "Hard Dance", "Hardstyle"]),
        ("Bass & breaks", ["Drum & Bass", "Liquid Drum & Bass", "Jungle", "Dubstep", "Breaks", "Breakbeat",
                           "Progressive Breaks", "UK Garage", "Bassline", "Grime", "Trap"]),
        ("Disco & dance", ["Nu Disco", "Disco", "Indie Dance", "Eurodance", "Dance", "Dance & EDM", "EDM",
                           "Electronica", "Electronic", "Synthwave"]),
        ("Chill", ["Downtempo", "Chillout", "Ambient", "Lounge", "Lo-Fi"]),
        ("Pop & more", ["Pop", "Dance-Pop", "Synth-Pop", "Hip-Hop", "R&B", "Soul", "Funk", "Jazz", "Rock", "Indie",
                        "Alternative", "Alternative Rock", "Metal", "Country", "Folk", "Classical", "Soundtrack"]),
        ("World", ["Latin", "Reggaeton", "Dancehall", "Reggae", "Afrobeats", "Amapiano"]),
    ]

    /// Every genre on the list.
    public static let standard: [String] = groups.flatMap { $0.genres }

    /// Other spellings, by `key`, of listed genres, and names off the list that mean one of them.
    static let aliases: [String: String] = [
        "dnb": "Drum & Bass", "dandb": "Drum & Bass", "drumnbass": "Drum & Bass", "drumbass": "Drum & Bass",
        "halftime": "Drum & Bass", "neurofunk": "Drum & Bass",
        "liquiddnb": "Liquid Drum & Bass", "liquid": "Liquid Drum & Bass", "liquidfunk": "Liquid Drum & Bass",
        "hiphop": "Hip-Hop", "hiphopandrap": "Hip-Hop", "rap": "Hip-Hop", "hiphoprap": "Hip-Hop",
        "rnb": "R&B", "randb": "R&B", "randbandsoul": "R&B", "rhythmandblues": "R&B",
        "ukg": "UK Garage", "garage": "UK Garage", "2step": "UK Garage",
        "melodichousetechno": "Melodic House & Techno", "mhandt": "Melodic House & Techno",
        "minimaldeeptech": "Minimal / Deep Tech", "minimalanddeeptech": "Minimal / Deep Tech",
        "peaktimedrivingtechno": "Peak Time Techno", "peaktime": "Peak Time Techno", "drivingtechno": "Peak Time Techno",
        "hardtechnoindustrial": "Hard Techno", "industrialtechno": "Hard Techno",
        "rawdeephypnotictechno": "Raw Techno", "hypnotictechno": "Raw Techno", "deeptechno": "Raw Techno",
        "psychedelictrance": "Psytrance", "psy": "Psytrance", "goatrance": "Psytrance",
        "progressivetrance": "Progressive Trance", "upliftingtrance": "Uplifting Trance",
        "trancemainfloor": "Trance", "trancerawdeephypnotic": "Trance",
        "nudiscodisco": "Nu Disco", "discohouse": "Nu Disco", "italodisco": "Disco", "eurodisco": "Disco",
        "italodance": "Eurodance", "hardcore": "Hard Dance", "gabber": "Hard Dance",
        "chill": "Chillout", "chillout": "Chillout", "chillouttrance": "Chillout", "chilloutlounge": "Chillout",
        "lofi": "Lo-Fi", "lofihiphop": "Lo-Fi", "synthpop": "Synth-Pop", "dancepop": "Dance-Pop",
        "electropop": "Synth-Pop", "retrowave": "Synthwave", "outrun": "Synthwave", "chillwave": "Synthwave",
        "triphop": "Downtempo", "downbeat": "Downtempo", "idm": "Electronica",
        "electronicdance": "Dance & EDM", "danceelectronic": "Dance & EDM", "danceandelectronic": "Dance & EDM",
        "electronicdancemusic": "EDM", "electronicmusic": "Electronic", "club": "Dance",
        "deephousemusic": "Deep House", "housemusic": "House", "jackinhouse": "Jackin House", "jackin": "Jackin House",
        "funkysoulfuldisco": "Funky House", "soulfulhouse": "Soulful House", "tropical": "Tropical House",
        "bigroomhouse": "Big Room", "mainstage": "Big Room", "breakbeatuk": "Breaks", "ukbass": "Bassline",
        "bigbeat": "Breaks",
        "afro": "Afro House", "afrohouse": "Afro House", "afrobeat": "Afrobeats",
        "downtempochillout": "Downtempo", "ambientchillout": "Ambient", "film": "Soundtrack", "score": "Soundtrack",
        "indierock": "Indie", "indiepop": "Indie", "heavymetal": "Metal", "blues": "Soul",
        "soundtrackfilm": "Soundtrack",
        "electronique": "Electronic", "electronico": "Electronic", "elektronisch": "Electronic",
        "electonica": "Electronica", "electronika": "Electronica",
    ]

    /// Tags that name no genre at all.
    static let placeholders: Set<String> = ["other", "unknown", "none", "genre", "music", "na", "misc", "various",
                                            "default", "undefined", "unspecified", "null", "nogenre", "untitled",
                                            // YouTube video categories, which downloads carry as a genre.
                                            "peopleandblogs", "entertainment", "filmandanimation", "howtoandstyle",
                                            "gaming", "nonprofitsandactivism", "scienceandtechnology", "travelandevents",
                                            "newsandpolitics", "education", "autosandvehicles", "petsandanimals",
                                            "sports", "party"]

    /// Broad tags that say little about how a track sounds. A track with only these is worth a better guess.
    static let vagueKeys: Set<String> = ["electronic", "dance", "danceandedm", "edm", "electronica", "club"]

    private static let byKey: [String: String] = {
        var m: [String: String] = [:]
        for name in standard { m[key(name)] = name }
        for (k, v) in aliases { m[k] = v }
        return m
    }()

    private static let familyOf: [String: String] = {
        var m: [String: String] = [:]
        for g in groups { for name in g.genres { m[name] = g.name } }
        return m
    }()

    /// Whether a name is on the list, spelled exactly as the list spells it.
    public static func isListed(_ name: String) -> Bool { familyOf[name] != nil }

    /// The family (`groups`) a listed genre is in.
    public static func family(of name: String) -> String? { familyOf[name] }

    /// The words of a tag, lower case without accents, with "&", "+", "'n'" and " n " as "and".
    static func words(_ s: String) -> [String] {
        var t = " " + s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() + " "
        for (from, to) in [("&", " and "), ("+", " and "), ("'n'", " and "), ("’n’", " and "), (" n ", " and ")] {
            t = t.replacingOccurrences(of: from, with: to)
        }
        return t.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// What two spellings of one genre share: its `words` run together. "Drum & Bass",
    /// "drum-and-bass" and "Drum'n'Bass" all give "drumandbass"; "D and B" and "R and B" keep their meaning.
    public static func key(_ s: String) -> String { words(s).joined() }

    /// The listed genre for one genre tag, or nil for a placeholder, an empty or numeric tag, or a
    /// name that matches nothing on the list.
    public static func canonical(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // ID3v1-style number codes, "(13)" or "(13)Pop".
        s = s.replacingOccurrences(of: #"^\(\d+\)"#, with: "", options: .regularExpression)
        let w = words(s), k = w.joined()
        guard !k.isEmpty, Int(k) == nil, !placeholders.contains(k) else { return nil }
        return byKey[k] ?? nearest(w)
    }

    /// For a name off the list: the listed genre (or alias) that the most of its words spell, in a
    /// row. "Organic Downtempo" is **Downtempo**, "Deep House Music" **Deep House**. On a tie the
    /// later one wins, since the last word usually says what it is: "Country Rock" is **Rock**.
    static func nearest(_ w: [String]) -> String? {
        var best: (span: Int, name: String)?
        for i in w.indices {
            var k = ""
            for j in i..<min(w.count, i + 5) {
                k += w[j]
                if let name = byKey[k], best.map({ j - i + 1 >= $0.span }) ?? true { best = (j - i + 1, name) }
            }
        }
        return best?.name
    }

    /// A whole tag as the library shows it: each genre in it on the list, joined by ", ".
    /// Nil when nothing in it names a listed genre.
    public static func normalize(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let list = genres(in: raw)
        return list.isEmpty ? nil : list.joined(separator: ", ")
    }

    /// The listed genres a tag names, without repeats, at most `maxGenres`. Genres are separated by
    /// ";", ",", "|", or "/"; a listed name with a slash in it ("Minimal / Deep Tech") stays whole.
    public static func genres(in raw: String) -> [String] {
        var out: [String] = [], seen: Set<String> = []
        for part in raw.components(separatedBy: CharacterSet(charactersIn: ";,|\0\n")) {
            let pieces = byKey[key(part)] != nil ? [part] : part.components(separatedBy: "/")
            for p in pieces {
                guard let g = canonical(p), seen.insert(g).inserted else { continue }
                out.append(g)
                if out.count == maxGenres { return out }
            }
        }
        return out
    }

    /// The genres in a track's genre string, as `normalize` wrote it.
    public static func split(_ genre: String?) -> [String] {
        guard let genre else { return [] }
        return genre.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The families (`groups`) the given tracks' genres fall in, in the list's order, each with the
    /// number of tracks in it (a track with two of its genres counts once) and its genres those
    /// tracks have, most used first. Families no track is in are left out, and so are genres off the list.
    /// `trackGenres` is one genre string per track, as `normalize` wrote it.
    public static func families(of trackGenres: [String?]) -> [(name: String, tracks: Int, genres: [(name: String, tracks: Int)])] {
        var perGenre: [String: Int] = [:], perFamily: [String: Int] = [:]
        for g in trackGenres {
            let listed = split(g).filter(isListed)
            for name in Set(listed) { perGenre[name, default: 0] += 1 }
            for f in Set(listed.compactMap(family(of:))) { perFamily[f, default: 0] += 1 }
        }
        return groups.compactMap { group in
            guard let n = perFamily[group.name] else { return nil }
            let genres = group.genres.compactMap { g in perGenre[g].map { (name: g, tracks: $0) } }
                .sorted { $0.tracks != $1.tracks ? $0.tracks > $1.tracks : $0.name < $1.name }
            return (name: group.name, tracks: n, genres: genres)
        }
    }

    /// Whether a track's genres say little about how it sounds: none at all, or only broad ones
    /// such as "Electronic" or "Dance & EDM".
    public static func isVague(_ genre: String?) -> Bool {
        split(genre).allSatisfy { vagueKeys.contains(key($0)) }
    }
}
