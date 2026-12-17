import Foundation

/// Titles, artists, albums and remixers the user typed for tracks, shown instead of the files' own tags
/// (an uploader's "Song DEEP HOUSE BLUES", say). The audio files are never changed, so this works
/// for tracks that are only on the music server too. Genres have their own `GenreOverrides`.
///
/// Stored as a `{ path: { title, artist, album, remixer } }` map in
/// `~/Library/Application Support/TouchJockey/detail-overrides.json`.
public struct DetailOverrides: Equatable {
    public struct Details: Codable, Equatable {
        public var title: String?
        public var artist: String?
        public var album: String?
        /// Who remixed the track, over the one read from its title (`Remixer`).
        public var remixer: String?

        public init(title: String? = nil, artist: String? = nil, album: String? = nil, remixer: String? = nil) {
            self.title = Self.clean(title); self.artist = Self.clean(artist); self.album = Self.clean(album)
            self.remixer = Self.clean(remixer)
        }

        var isEmpty: Bool { title == nil && artist == nil && album == nil && remixer == nil }

        /// Blank is no override. An album or remixer can be set to nothing on purpose, as "-".
        static func clean(_ s: String?) -> String? {
            let v = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? nil : v
        }
    }

    public private(set) var details: [String: Details] = [:]

    public init(_ details: [String: Details] = [:]) {
        for (path, d) in details { set(d, for: path) }
    }

    public func details(for path: String) -> Details? { details[path] }

    /// Empty details remove the override, so the file's tags show again.
    public mutating func set(_ d: Details?, for path: String) {
        let d = d.map { Details(title: $0.title, artist: $0.artist, album: $0.album, remixer: $0.remixer) }
        details[path] = (d?.isEmpty ?? true) ? nil : d
    }

    /// The track with its overridden details, if it has any. An album or remixer of "-" shows as none.
    public func apply(_ t: LibraryTrack) -> LibraryTrack {
        guard let d = details[t.path] else { return t }
        var t = t
        if let v = d.title { t.title = v }
        if let v = d.artist { t.artist = v }
        if let v = d.album { t.album = v == "-" ? "" : v }
        if let v = d.remixer { t.remixer = v == "-" ? nil : v }
        return t
    }

    // MARK: Storage

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchJockey", isDirectory: true)
            .appendingPathComponent("detail-overrides.json")
    }

    /// Empty if the file is missing or unreadable.
    public static func load(from url: URL = defaultURL) -> DetailOverrides {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: Details].self, from: data) else { return DetailOverrides() }
        return DetailOverrides(map)
    }

    public func save(to url: URL = defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(details) { try? data.write(to: url, options: .atomic) }
    }
}
