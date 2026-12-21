import Foundation

/// Genres guessed from the audio, for tracks whose tag is missing or vague ("Electronic").
///
/// `scripts/genres/tj-genres.sh` runs a music style model (Essentia's Discogs-EffNet, 400 Discogs
/// styles) over the tracks on this Mac and writes its raw labels to
/// `~/Library/Application Support/TouchJockey/genre-suggestions.json`:
/// `{ path: { "size": n, "modified": <seconds since 2001>, "styles": [["Electronic---Trance", 0.79], …] } }`.
/// This turns those labels into the app's genre names (`mapped`) and picks the ones sure enough
/// to show (`suggestion`). The file is only read here; the library cache never stores a guess.
public struct GenreSuggestions: Equatable {
    public struct Entry: Codable, Equatable {
        public var size: Int
        public var modified: Date
        /// Discogs style labels with the model's score (0...1), best first.
        public var styles: [Style]

        public init(size: Int, modified: Date, styles: [Style]) {
            self.size = size; self.modified = modified; self.styles = styles
        }
    }

    /// One `["Parent---Style", score]` pair.
    public struct Style: Codable, Equatable {
        public var label: String
        public var score: Double

        public init(_ label: String, _ score: Double) { self.label = label; self.score = score }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            label = try c.decode(String.self)
            score = try c.decode(Double.self)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(label)
            try c.encode(score)
        }
    }

    /// Scores below this are too unsure to show.
    public static let minScore = 0.30

    public private(set) var entries: [String: Entry]

    public init(_ entries: [String: Entry] = [:]) { self.entries = entries }

    /// Discogs styles whose name differs from the app's standard one.
    static let styleFixes: [String: String] = [
        "Drum n Bass": "Drum & Bass", "Psy-Trance": "Psytrance", "Minimal Techno": "Minimal", "Nu-Disco": "Nu Disco",
        "Euro-Disco": "Disco", "Italo-Disco": "Disco", "Hip-House": "House",
    ]

    /// For styles outside Electronic, the parent says enough, except for these.
    static let otherFixes: [String: String] = [
        "Rock---Indie Rock": "Indie", "Rock---Alternative Rock": "Alternative Rock",
        "Pop---Synth-pop": "Synth-Pop", "Hip Hop---Trip Hop": "Downtempo",
    ]

    static let parents: [String: String] = [
        "Hip Hop": "Hip-Hop", "Funk / Soul": "Soul", "Folk, World, & Country": "Folk", "Stage & Screen": "Soundtrack",
        "Brass & Military": "Classical", "Non-Music": "", "Children's": "",
    ]

    /// The app's genre name for a Discogs label: "Electronic---Deep House" is **Deep House**,
    /// "Pop---K-pop" is **Pop**. Nil for labels that name no genre (Non-Music).
    public static func mapped(_ label: String) -> String? {
        let parts = label.components(separatedBy: "---")
        guard let parent = parts.first, !parent.isEmpty else { return nil }
        let style = parts.count > 1 ? parts[1] : ""
        if parent == "Electronic", !style.isEmpty {
            // A style the list doesn't have ("Leftfield") is just Electronic.
            return GenreNames.canonical(styleFixes[style] ?? style) ?? GenreNames.canonical("Electronic")
        }
        if let fixed = otherFixes[label] { return GenreNames.canonical(fixed) }
        return GenreNames.canonical(parents[parent] ?? parent)
    }

    /// The guessed genre for a track, if the model was sure enough and the file hasn't changed
    /// since: the best style, plus the second one when it's sure enough too and maps to another
    /// name ("Trance, Progressive House"). Nil otherwise.
    public func suggestion(for path: String, stamp: AnalysisCache.Stamp?) -> String? {
        guard let e = entries[path], let stamp, e.size == stamp.size,
              abs(e.modified.timeIntervalSince(stamp.modified)) < 1 else { return nil }
        var names: [String] = []
        for s in e.styles.prefix(2) where s.score >= Self.minScore {
            guard let name = Self.mapped(s.label), !names.contains(name) else { continue }
            names.append(name)
        }
        return names.isEmpty ? nil : GenreNames.normalize(names.joined(separator: ", "))
    }

    // MARK: Storage

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchJockey", isDirectory: true)
            .appendingPathComponent("genre-suggestions.json")
    }

    /// Empty if the file is missing or unreadable.
    public static func load(from url: URL = defaultURL) -> GenreSuggestions {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else { return GenreSuggestions() }
        return GenreSuggestions(map)
    }

    /// For tests; the app never writes this file (`tj-genres.sh` does).
    public func save(to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(entries) { try? data.write(to: url, options: .atomic) }
    }
}
