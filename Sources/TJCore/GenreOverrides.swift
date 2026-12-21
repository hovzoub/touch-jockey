import Foundation

/// Genres the user chose for tracks, used instead of the files' own genre tags, which
/// are often too broad ("House", "Electronic"). The audio files are never changed.
///
/// Stored as a `{ path: genre }` map in
/// `~/Library/Application Support/TouchJockey/genre-overrides.json`.
public struct GenreOverrides: Equatable {
    public private(set) var genres: [String: String] = [:]

    public init(_ genres: [String: String] = [:]) {
        for (path, g) in genres { set(g, for: path) }
    }

    public func genre(for path: String) -> String? { genres[path] }

    /// A blank genre removes the override, so the file's tag shows again. Only genres on the
    /// list are kept (`GenreNames`): "deep-house" is saved as "Deep House".
    public mutating func set(_ genre: String?, for path: String) {
        genres[path] = GenreNames.normalize(genre)
    }

    /// The track with its overridden genre, if it has one.
    public func apply(_ t: LibraryTrack) -> LibraryTrack {
        guard let g = genres[t.path] else { return t }
        var t = t
        t.genre = g
        return t
    }

    // MARK: Storage

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchJockey", isDirectory: true)
            .appendingPathComponent("genre-overrides.json")
    }

    /// Empty if the file is missing or unreadable.
    public static func load(from url: URL = defaultURL) -> GenreOverrides {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return GenreOverrides() }
        let o = GenreOverrides(map)
        // Genres typed before the fixed list move onto it as they load (`GenreNames`). A copy of the
        // file as it was is kept, once, so a name that matched nothing on the list isn't lost for good.
        if o.genres != map {
            let backup = url.deletingPathExtension().appendingPathExtension("before-genre-list.json")
            if !FileManager.default.fileExists(atPath: backup.path) { try? data.write(to: backup) }
        }
        return o
    }

    public func save(to url: URL = defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(genres) { try? data.write(to: url, options: .atomic) }
    }
}
