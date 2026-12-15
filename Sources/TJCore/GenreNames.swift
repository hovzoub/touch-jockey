import Foundation

/// Cleans up genre names so one genre is always spelled one way.
///
/// File tags spell genres every way: "deep house", "Deep-House", "DEEP HOUSE", "D&B", "Drum n Bass".
/// `normalize` turns each spelling of a known genre into one standard name ("Deep House",
/// "Drum & Bass"), puts unknown ones in title case when they're all lower or all upper case, drops
/// placeholders ("Other", "Unknown", "Music") and keeps up to four genres from a tag that lists
/// several. A track's genres are written as one string, joined by ", " (`join`, `split`).
public enum GenreNames {
    /// How many genres one track keeps.
    public static let maxGenres = 4

    /// Standard names, mostly Beatport's for electronic music, plus the broad ones.
    public static let standard: [String] = [
        "House", "Deep House", "Tech House", "Progressive House", "Melodic House", "Melodic Techno",
        "Melodic House & Techno", "Afro House", "Organic House", "Electro House", "Electro", "Future House", "Bass House",
        "Jackin House", "Funky House", "Soulful House", "Tropical House", "Big Room", "Minimal / Deep Tech",
        "Minimal", "Deep Tech", "Nu Disco", "Disco", "Indie Dance", "Techno", "Peak Time Techno", "Hard Techno",
        "Raw Techno", "Acid", "Trance", "Progressive Trance", "Uplifting Trance", "Vocal Trance", "Psytrance",
        "Tech Trance", "Hard Trance", "Hands Up", "Hard Dance", "Hardstyle", "Drum & Bass", "Liquid Drum & Bass",
        "Jungle", "Dubstep", "Breaks", "Breakbeat", "Progressive Breaks", "UK Garage", "Bassline", "Grime", "Trap",
        "Electronica", "Electronic", "Euro House", "Eurodance", "Dance", "Dance & EDM", "EDM",
        "Downtempo", "Ambient", "Chillout", "Lounge", "Lo-Fi", "Synthwave", "Synth-Pop", "Hip-Hop", "R&B",
        "Soul", "Funk", "Jazz", "Pop", "Dance-Pop", "Rock", "Indie", "Alternative", "Alternative Rock", "Latin", "Reggaeton",
        "Dancehall", "Afrobeats", "Amapiano", "Classical", "Soundtrack", "Country", "Folk", "Reggae", "Metal",
    ]

    /// Other spellings, by `key`, of standard names.
    static let aliases: [String: String] = [
        "dnb": "Drum & Bass", "dandb": "Drum & Bass", "drumnbass": "Drum & Bass", "drumbass": "Drum & Bass",
        "liquiddnb": "Liquid Drum & Bass", "liquid": "Liquid Drum & Bass", "liquidfunk": "Liquid Drum & Bass",
        "hiphop": "Hip-Hop", "hiphopandrap": "Hip-Hop", "rap": "Hip-Hop", "hiphoprap": "Hip-Hop",
        "rnb": "R&B", "randb": "R&B", "randbandsoul": "R&B", "rhythmandblues": "R&B",
        "ukg": "UK Garage", "garage": "UK Garage", "2step": "UK Garage",
        "melodichousetechno": "Melodic House & Techno", "mhandt": "Melodic House & Techno",
        "minimaldeeptech": "Minimal / Deep Tech", "minimalanddeeptech": "Minimal / Deep Tech",
        "peaktimedrivingtechno": "Peak Time Techno", "peaktime": "Peak Time Techno", "drivingtechno": "Peak Time Techno",
        "hardtechnoindustrial": "Hard Techno", "industrialtechno": "Hard Techno",
        "rawdeephypnotictechno": "Raw Techno", "hypnotictechno": "Raw Techno",
        "psychedelictrance": "Psytrance", "psy": "Psytrance", "goatrance": "Psytrance",
        "progressivetrance": "Progressive Trance", "upliftingtrance": "Uplifting Trance",
        "trancemainfloor": "Trance", "trancerawdeephypnotic": "Trance",
        "nudiscodisco": "Nu Disco", "discohouse": "Nu Disco",
        "chill": "Chillout", "chillout": "Chillout", "chillouttrance": "Chillout", "chilloutlounge": "Chillout",
        "lofi": "Lo-Fi", "lofihiphop": "Lo-Fi", "synthpop": "Synth-Pop", "dancepop": "Dance-Pop",
        "electronicdance": "Dance & EDM", "danceelectronic": "Dance & EDM", "danceandelectronic": "Dance & EDM",
        "electronicdancemusic": "EDM", "electronicmusic": "Electronic",
        "deephousemusic": "Deep House", "housemusic": "House", "jackinhouse": "Jackin House", "jackin": "Jackin House",
        "funkysoulfuldisco": "Funky House", "soulfulhouse": "Soulful House", "tropical": "Tropical House",
        "bigroomhouse": "Big Room", "mainstage": "Big Room", "breakbeatuk": "Breaks", "ukbass": "Bassline",
        "afro": "Afro House", "afrohouse": "Afro House", "afrobeat": "Afrobeats",
        "downtempochillout": "Downtempo", "ambientchillout": "Ambient", "film": "Soundtrack", "score": "Soundtrack",
        "indierock": "Indie", "indiepop": "Indie", "heavymetal": "Metal",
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

    /// What two spellings of one genre share: lower case without accents, "&", "+", "'n'" and " n " as "and",
    /// and no spaces or punctuation. "Drum & Bass", "drum-and-bass" and "Drum'n'Bass" all give "drumandbass".
    public static func key(_ s: String) -> String {
        var t = " " + s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() + " "
        for (from, to) in [("&", " and "), ("+", " and "), ("'n'", " and "), ("’n’", " and "), (" n ", " and ")] {
            t = t.replacingOccurrences(of: from, with: to)
        }
        // "D and B" and "R and B" keep their meaning once the spaces go.
        return String(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// The standard name of one genre, or nil for a placeholder or an empty or numeric tag.
    public static func canonical(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // ID3v1-style number codes, "(13)" or "(13)Pop".
        s = s.replacingOccurrences(of: #"^\(\d+\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let k = key(s)
        guard !k.isEmpty, Int(k) == nil, !placeholders.contains(k) else { return nil }
        if let known = byKey[k] { return known }
        return titleCased(s)
    }

    /// A whole tag as the library shows it: each genre in it standard, joined by ", ".
    /// Nil when nothing in it names a genre.
    public static func normalize(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let list = genres(in: raw)
        return list.isEmpty ? nil : list.joined(separator: ", ")
    }

    /// The genres a tag lists, standard and without repeats, at most `maxGenres`. Genres are
    /// separated by ";", ",", "|", or "/"; a standard name with a slash in it ("Minimal / Deep Tech")
    /// stays whole.
    public static func genres(in raw: String) -> [String] {
        var out: [String] = [], seen: Set<String> = []
        for part in raw.components(separatedBy: CharacterSet(charactersIn: ";,|\0\n")) {
            let pieces = byKey[key(part)] != nil ? [part] : part.components(separatedBy: "/")
            for p in pieces {
                guard let g = canonical(p), seen.insert(key(g)).inserted else { continue }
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

    /// Whether a track's genres say little about how it sounds: none at all, or only broad ones
    /// such as "Electronic" or "Dance & EDM".
    public static func isVague(_ genre: String?) -> Bool {
        split(genre).allSatisfy { vagueKeys.contains(key($0)) }
    }

    /// "deep house" and "DEEP HOUSE" become "Deep House"; mixed case is kept as typed ("DnB", "UKG").
    /// Short words stay in capitals when the tag is all capitals and they look like initials: "UK", "EDM".
    static func titleCased(_ s: String) -> String {
        let letters = s.filter(\.isLetter)
        let allLower = letters == letters.lowercased(), allUpper = letters == letters.uppercased()
        guard allLower || allUpper else { return s }
        let small: Set<String> = ["and", "of", "the", "n", "&"]
        return s.split(separator: " ", omittingEmptySubsequences: true).enumerated().map { i, w -> String in
            let word = String(w)
            if allUpper, word.count <= 3, word.allSatisfy({ $0.isLetter }) { return word }
            let lower = word.lowercased()
            if i > 0, small.contains(lower) { return lower }
            // Capitalise after hyphens too: "lo-fi" → "Lo-Fi".
            return lower.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
        }.joined(separator: " ")
    }
}
