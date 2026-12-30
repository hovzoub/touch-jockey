import AVFoundation
import Foundation

/// One audio file in the library.
public struct LibraryTrack: Codable, Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    /// Filled in by background analysis, or when the track is loaded into a deck.
    public var bpm: Double?
    /// 0...1; below about 0.25 the BPM is a guess.
    public var bpmConfidence: Double?
    /// Camelot key, for example "8A".
    public var key: String?
    /// From the file's genre tag ("House", "Techno"), if it has one, unless the user chose
    /// another in `GenreOverrides`. Spelled the standard way by `GenreNames`; several genres are
    /// joined by ", " ("Melodic House, Techno").
    public var genre: String?
    public var modified: Date
    /// When the file arrived in the music folder (Finder's "Date Added"), for the library's
    /// **New** list. Nil in caches written before it was recorded, until the next scan.
    public var added: Date?
    /// Which `LibraryStore.tagsVersion` read the tags; older entries are read again. Nil for a
    /// track known only from a `RemoteSource` listing, whose tags are read once it's fetched.
    public var tagsVersion: Int?
    /// File size in bytes. With `modified`, the key to the track's analysis (`stamp`).
    public var size: Int?
    /// The `RemoteSource` has this file (same size), so its audio can be fetched when it isn't on
    /// this Mac, and the copy here may be deleted to save space. Nil or false: only on this Mac.
    public var onRemote: Bool?
    /// True when `genre` was guessed from the audio (`GenreSuggestions`) because the file's tag is
    /// missing or vague and the user chose none. Never stored in the library cache.
    public var genreGuessed: Bool? = nil
    /// Who remixed the track: the user's choice (`DetailOverrides`), or read from the title's
    /// brackets (`Remixer`). The artist stays the original one. Never stored in the library cache.
    public var remixer: String? = nil

    public var url: URL { URL(fileURLWithPath: path) }

    /// What the analysis cache knows this track by, whether or not its audio is on this Mac.
    public var stamp: AnalysisCache.Stamp? { size.map { AnalysisCache.Stamp(size: $0, modified: modified) } }
}

/// Scans a music folder, reads tags, and keeps a cache so later launches are instant.
///
/// The cache (tags plus analysed BPM, keyed by path and modification date) lives in
/// `~/Library/Application Support/TouchJockey/library-v2.json`. The cache keeps the files' own
/// genres; `tracks`, `scan` and `track(at:)` hand out the user's `GenreOverrides` on top.
public final class LibraryStore {
    /// Bump when `readTags` reads more fields, so cached tracks get them on the next scan.
    public static let tagsVersion = 3
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "caf", "alac"]

    /// The tracks as cached, with the files' own genres.
    private var stored: [LibraryTrack] = []
    private var byPath: [String: LibraryTrack] = [:]
    private let cacheURL: URL
    private let overridesURL: URL
    public private(set) var genreOverrides: GenreOverrides
    /// Genres guessed from the audio, for tracks whose tag is missing or vague.
    public private(set) var genreSuggestions: GenreSuggestions
    private let suggestionsURL: URL
    public private(set) var detailOverrides: DetailOverrides
    private let detailsURL: URL
    /// Tracks the user deleted from the library whose file is still around (on the music server):
    /// NFC path → file size. The scan skips them, until a file of another size turns up there.
    public private(set) var removed: [String: Int] = [:]
    private let removedURL: URL
    /// Remixers read from the titles (path → name), tidied across the library by `Remixer.names`.
    private var remixers: [String: String] = [:]

    /// Every track, with the user's genre and detail overrides applied.
    public var tracks: [LibraryTrack] { stored.map(overridden) }

    /// A track as the user sees it: their genre, title, artist and album over the file's.
    /// Cached genres read before `GenreNames` get its spelling here too. Without a genre of the
    /// user's, a missing or vague one ("Electronic") gives way to the one guessed from the audio.
    private func overridden(_ t: LibraryTrack) -> LibraryTrack {
        var t = normalized(t)
        if genreOverrides.genre(for: t.path) == nil, GenreNames.isVague(t.genre),
           let guess = genreSuggestions.suggestion(for: t.path, stamp: t.stamp) {
            t.genre = guess
            t.genreGuessed = true
        }
        t = detailOverrides.apply(genreOverrides.apply(t))
        let d = detailOverrides.details(for: t.path)
        if d?.remixer == nil, let r = remixers[t.path] {
            t.remixer = r
            // The artist tag is often the uploader, who is the remixer: take the artist from the title.
            // Typed details count too: the earlier tidy-ups kept the uploader as the artist.
            let u = Remixer.untangle(artist: t.artist, title: t.title, remixer: r)
            t.artist = u.artist; t.title = u.title; t.remixer = u.remixer
        }
        return t
    }

    /// Reads the remixers from the titles the user sees again.
    private func findRemixers() {
        var titles: [String: String] = [:]
        for t in stored { titles[t.path] = detailOverrides.details(for: t.path)?.title ?? t.title }
        remixers = Remixer.names(titles)
    }

    private func normalized(_ t: LibraryTrack) -> LibraryTrack {
        var t = t
        t.genre = GenreNames.normalize(t.genre)
        return t
    }

    /// `cacheURL`: where the track cache lives; tests pass a temporary file.
    public init(overridesURL: URL = GenreOverrides.defaultURL, detailsURL: URL = DetailOverrides.defaultURL, cacheURL: URL? = nil,
                removedURL: URL? = nil, suggestionsURL: URL = GenreSuggestions.defaultURL) {
        self.overridesURL = overridesURL
        self.suggestionsURL = suggestionsURL
        genreSuggestions = GenreSuggestions.load(from: suggestionsURL)
        self.detailsURL = detailsURL
        genreOverrides = GenreOverrides.load(from: overridesURL)
        detailOverrides = DetailOverrides.load(from: detailsURL)
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchJockey", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.removedURL = removedURL ?? dir.appendingPathComponent("removed-tracks.json")
        if let data = try? Data(contentsOf: self.removedURL), let r = try? JSONDecoder().decode([String: Int].self, from: data) {
            removed = r
        }
        // Bump the version when the cached fields or how they are derived change.
        self.cacheURL = cacheURL ?? dir.appendingPathComponent("library-v2.json")
        if let data = try? Data(contentsOf: self.cacheURL),
           let cached = try? JSONDecoder().decode([LibraryTrack].self, from: data) {
            stored = cached
            byPath = Dictionary(cached.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        }
        findRemixers()
    }

    /// Walks `root` and returns the up-to-date track list. Tags are read only for new or changed files.
    /// Runs synchronously; call it off the main thread. Reads the genre overrides and genre
    /// suggestions files again, so a rescan picks up changes to them.
    ///
    /// With a `remote` source, the remote files join the list too, at their paths in its mirror
    /// folder, whether or not their audio is on this Mac. `listing` is the remote folder as just
    /// listed; nil when the host can't be reached, and then the remote tracks of the last scan stay.
    public func scan(root: URL, remote: RemoteSource? = nil, listing: [RemoteSource.Entry]? = nil,
                     progress: ((Int) -> Void)? = nil) -> [LibraryTrack] {
        genreOverrides = GenreOverrides.load(from: overridesURL)
        detailOverrides = DetailOverrides.load(from: detailsURL)
        genreSuggestions = GenreSuggestions.load(from: suggestionsURL)
        var found: [LibraryTrack] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .addedToDirectoryDateKey, .creationDateKey,
                                      .isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        // The remote source's mirror folder too, when it isn't inside the library folder.
        var roots = [root]
        if let mirror = remote?.localRoot, !mirror.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
           mirror.standardizedFileURL.path != root.standardizedFileURL.path { roots.append(mirror) }
        let sets = SetRecorder.folder.standardizedFileURL
        for walkRoot in roots {
            guard let walker = FileManager.default.enumerator(at: walkRoot, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                // Skip protected media and our own sets. Directory enumeration can expand
                // /var into /private/var, so compare standardized paths on both sides.
                if Self.isProtectedMediaFolder(url) ||
                    (url.lastPathComponent == sets.lastPathComponent && url.standardizedFileURL.path == sets.path) {
                    walker.skipDescendants()
                    continue
                }
                guard Self.audioExtensions.contains(url.pathExtension.lowercased()),
                      let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                let modified = values.contentModificationDate ?? .distantPast
                let size = values.fileSize
                if isRemoved(url.path, size: size) { continue }
                // A copied or hard-linked file (how Lidarr imports) gets a fresh "added to folder" date
                // even when it keeps an old creation date.
                var added = values.addedToDirectoryDate ?? values.creationDate ?? modified
                let known = byPath[url.path]
                // A file fetched again from the remote source gets its old date back, give or take the
                // file system's rounding: the same file. Keep the date the library knows it by.
                let same = known.map { abs($0.modified.timeIntervalSince(modified)) < 0.001 && ($0.size == nil || $0.size == size) } ?? false
                // A fetched file's "added" date is the day it was fetched; the remote one is truer.
                if same, known?.onRemote == true, let a = known?.added { added = a }
                if var known, same, known.tagsVersion == Self.tagsVersion {
                    known.added = added
                    known.size = size
                    found.append(known)
                } else {
                    var t = Self.readTags(url, modified: same ? known!.modified : modified)
                    t.added = added
                    t.size = size
                    // The same file with only its tags read again: keep its analysis.
                    if let known, same { t.bpm = known.bpm; t.bpmConfidence = known.bpmConfidence; t.key = known.key; t.onRemote = known.onRemote }
                    found.append(t)
                }
                if found.count % 25 == 0 { progress?(found.count) }
            }
        }
        if let remote { found = merge(found, remote: remote, listing: listing) }
        if removedChanged { saveRemoved() }
        found.sort { ($0.artist.lowercased(), $0.album.lowercased(), $0.path) < ($1.artist.lowercased(), $1.album.lowercased(), $1.path) }
        stored = found
        byPath = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        findRemixers()
        save()
        return tracks
    }

    /// Adds the remote source's tracks to the ones found on this Mac, and marks which local files
    /// are copies of remote ones.
    private func merge(_ local: [LibraryTrack], remote: RemoteSource, listing: [RemoteSource.Entry]?) -> [LibraryTrack] {
        var out = local
        // By path relative to the mirror, in NFC: the remote listing's form.
        var localIndex: [String: Int] = [:]
        for (i, t) in out.enumerated() { if let rel = remote.relativePath(of: t.path) { localIndex[rel] = i } }
        var knownRemote: [String: LibraryTrack] = [:]
        for t in stored where t.onRemote == true { if let rel = remote.relativePath(of: t.path) { knownRemote[rel] = t } }

        guard let listing else {
            // Offline: what the last listing said still holds.
            for (rel, t) in knownRemote where localIndex[rel] == nil { out.append(t) }
            return out
        }
        // Deleted tracks by relative path: the mirror's path can be spelled two ways (/var, /private/var).
        var removedRel: [String: String] = [:]
        for key in removed.keys { if let rel = remote.relativePath(of: key) { removedRel[rel] = key } }
        for e in listing {
            if let key = removedRel[e.relativePath], isRemoved(key, size: e.size) { continue }
            if let i = localIndex[e.relativePath] {
                out[i].onRemote = out[i].size == e.size
                continue
            }
            if var known = knownRemote[e.relativePath], known.size == e.size {
                known.added = known.added ?? e.changed
                out.append(known)
                continue
            }
            let url = remote.localURL(for: e.relativePath)
            let guess = Self.guessFromFileName(url)
            out.append(LibraryTrack(path: url.path, title: guess.title, artist: guess.artist, album: guess.album,
                                    duration: 0, bpm: nil, bpmConfidence: nil, key: nil, genre: nil,
                                    modified: e.modified, added: e.changed, tagsVersion: nil, size: e.size, onRemote: true))
        }
        // Files in the mirror that the remote folder no longer has (or has changed): this Mac's own now.
        let listed = Set(listing.map(\.relativePath))
        for (rel, i) in localIndex where !listed.contains(rel) { out[i].onRemote = false }
        return out
    }

    /// Reads the tags of a track whose audio has just arrived (a remote track known only by its
    /// file name until now), keeping its dates and analysis. Returns the updated track.
    @discardableResult
    public func refreshTags(path: String) -> LibraryTrack? {
        guard let known = byPath[path], known.tagsVersion != Self.tagsVersion,
              FileManager.default.fileExists(atPath: path) else { return byPath[path].map(overridden) }
        var t = Self.readTags(known.url, modified: known.modified)
        t.added = known.added; t.size = known.size; t.onRemote = known.onRemote
        t.bpm = known.bpm; t.bpmConfidence = known.bpmConfidence; t.key = known.key
        byPath[path] = t
        if let i = stored.firstIndex(where: { $0.path == path }) { stored[i] = t }
        findRemixers()
        return overridden(t)
    }

    // MARK: Deleting

    /// Whether the user deleted this track from the library. A file of another size at the same
    /// path is a new one (downloaded again, say): it's forgotten from the list and shows again.
    private func isRemoved(_ path: String, size: Int?) -> Bool {
        let key = path.precomposedStringWithCanonicalMapping
        guard let gone = removed[key] else { return false }
        if size == nil || gone == size { return true }
        removed[key] = nil
        removedChanged = true
        return false
    }

    private var removedChanged = false

    private func saveRemoved() {
        removedChanged = false
        if let data = try? JSONEncoder().encode(removed) { try? data.write(to: removedURL, options: .atomic) }
    }

    /// Takes a track out of the library: its cache entry and its edited details and genre. With
    /// `hide`, the file is still there (on the music server) and the scan must skip it from now on.
    /// Doesn't touch the audio file, crates or the analysis cache: the caller does.
    public func remove(path: String, hide: Bool) {
        let known = byPath[path]
        stored.removeAll { $0.path == path }
        byPath[path] = nil
        detailOverrides.set(nil, for: path)
        detailOverrides.save(to: detailsURL)
        genreOverrides.set(nil, for: path)
        genreOverrides.save(to: overridesURL)
        if hide, let size = known?.size { removed[path.precomposedStringWithCanonicalMapping] = size }
        saveRemoved()
        save()
    }

    /// Apple Music / iTunes library folders (and photo/music library packages) that the scan skips.
    static func isProtectedMediaFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        if ["musiclibrary", "photoslibrary", "tvlibrary", "itlp"].contains(ext) { return true }
        let musicHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music").standardizedFileURL.path
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        return parent == musicHome && ["Music", "iTunes", "Apple Music", "TV", "Podcasts", "Audio Music Apps", "GarageBand"].contains(name)
    }

    /// Records an analysed BPM for a track.
    public func setBPM(_ bpm: Double, confidence: Double, key: String? = nil, for path: String) {
        guard var t = byPath[path] else { return }
        t.bpm = bpm
        t.bpmConfidence = confidence
        if let key { t.key = key }
        byPath[path] = t
        if let i = stored.firstIndex(where: { $0.path == path }) { stored[i] = t }
    }

    public func track(at path: String) -> LibraryTrack? { byPath[path].map(overridden) }

    /// The remixer read from the track's title, before the user's choice.
    public func foundRemixer(at path: String) -> String? { remixers[path] }

    /// The track as its file's tags have it, without the user's overrides.
    public func fileTrack(at path: String) -> LibraryTrack? { byPath[path].map(normalized) }

    /// Sets (or, with nil or blank fields, clears) the title, artist, album and remixer shown for a track,
    /// and saves the overrides file.
    public func setDetails(_ d: DetailOverrides.Details?, for path: String) {
        detailOverrides.set(d, for: path)
        detailOverrides.save(to: detailsURL)
        findRemixers()
    }

    /// Sets (or, with nil or blank, clears) the genre shown for a track, and saves the overrides file.
    public func setGenre(_ genre: String?, for path: String) { setGenre(genre, for: [path]) }

    /// The same genre for many tracks, saved once. A genre that is the file's own clears the override.
    public func setGenre(_ genre: String?, for paths: [String]) {
        let g = GenreNames.normalize(genre)
        for path in paths {
            let own = byPath[path].flatMap { GenreNames.normalize($0.genre) }
            genreOverrides.set(g == own ? nil : g, for: path)
        }
        genreOverrides.save(to: overridesURL)
    }

    public func save() {
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: cacheURL, options: .atomic) }
    }

    /// Title, artist and album from a file name like "Artist - Album - 01 - Title" (how Lidarr names files),
    /// falling back to the folder names.
    public static func guessFromFileName(_ url: URL) -> (title: String, artist: String, album: String) {
        let name = url.deletingPathExtension().lastPathComponent
        let folderArtist = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        let folderAlbum = url.deletingLastPathComponent().lastPathComponent
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 4, Int(parts[2]) != nil {
            return (parts[3...].joined(separator: " - "), parts[0], parts[1])
        }
        // "Artist - Title" names a single: the folder is its album only in an Artist/Album layout,
        // not a flat folder of downloads.
        if parts.count >= 2 {
            let album = folderArtist.precomposedStringWithCanonicalMapping.lowercased() == parts[0].precomposedStringWithCanonicalMapping.lowercased() ? folderAlbum : ""
            return (parts[1...].joined(separator: " - "), parts[0], album)
        }
        return (name, folderArtist, folderAlbum)
    }

    static func readTags(_ url: URL, modified: Date) -> LibraryTrack {
        let asset = AVURLAsset(url: url)
        let items = asset.commonMetadata
        func value(_ key: AVMetadataKey) -> String? {
            AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first?.stringValue
        }
        let guess = guessFromFileName(url)
        return LibraryTrack(
            path: url.path,
            title: value(.commonKeyTitle) ?? guess.title,
            artist: value(.commonKeyArtist) ?? guess.artist,
            album: value(.commonKeyAlbumName) ?? guess.album,
            duration: CMTimeGetSeconds(asset.duration).isFinite ? CMTimeGetSeconds(asset.duration) : 0,
            bpm: nil,
            bpmConfidence: nil,
            key: nil,
            genre: genre(asset),
            modified: modified,
            added: nil,
            tagsVersion: tagsVersion,
            size: nil,
            onRemote: nil)
    }

    /// The genre tags, from ID3 (mp3), Vorbis comments (flac) or iTunes atoms (m4a), every one of
    /// them (a file can have several), spelled the standard way by `GenreNames`.
    static func genre(_ asset: AVAsset) -> String? {
        var raw: [String] = []
        for item in asset.metadata {
            let id = item.identifier?.rawValue.lowercased() ?? ""
            guard id.hasSuffix("/tcon") || id.hasSuffix("/genre") || id.hasSuffix("%a9gen"),
                  let g = item.stringValue else { continue }
            raw.append(g)
        }
        return GenreNames.normalize(raw.joined(separator: ";"))
    }
}
