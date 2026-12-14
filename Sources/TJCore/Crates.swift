import Foundation

/// The user's own grouping of the library, the way DJs organise a collection:
///
/// - **Crates** are hand-picked lists of tracks ("Sunset set", "Afterlife favourites"),
///   like Serato crates or rekordbox playlists. A track can be in any number of them.
/// - **Tags** are short labels on a track ("Warm-up", "Peak", "Vocal"), like rekordbox's
///   My Tag. The library filters by them.
///
/// Both refer to tracks by file path. Kept apart from the library cache (which is rebuilt
/// when the analysis changes), in `~/Library/Application Support/TouchJockey/crates.json`.
public struct Crates: Codable, Equatable {
    public struct Crate: Codable, Equatable, Identifiable {
        public let id: UUID
        public var name: String
        /// In the order they were added.
        public var paths: [String]
    }

    public private(set) var crates: [Crate] = []
    /// Path → its tags, sorted.
    public private(set) var tags: [String: [String]] = [:]

    /// Always offered, as a start: where in a night a track fits, and whether it has vocals.
    /// The user's own tags are listed after them.
    public static let starterTags = ["Warm-up", "Build", "Peak", "Closing", "Vocal", "Instrumental"]

    public init() {}

    // MARK: Crates

    public func crate(_ id: UUID) -> Crate? { crates.first { $0.id == id } }

    /// Makes a crate, or returns the one that already has this name (ignoring case).
    /// Nil for a blank name.
    @discardableResult
    public mutating func makeCrate(named raw: String) -> UUID? {
        let name = Self.clean(raw)
        guard !name.isEmpty else { return nil }
        if let same = crates.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return same.id }
        let c = Crate(id: UUID(), name: name, paths: [])
        crates.append(c)
        crates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return c.id
    }

    /// False if the name is blank or another crate has it.
    @discardableResult
    public mutating func renameCrate(_ id: UUID, to raw: String) -> Bool {
        let name = Self.clean(raw)
        guard !name.isEmpty, let i = crates.firstIndex(where: { $0.id == id }),
              !crates.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        crates[i].name = name
        crates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return true
    }

    /// Deletes the crate only: its tracks stay in the library.
    public mutating func deleteCrate(_ id: UUID) { crates.removeAll { $0.id == id } }

    public func contains(_ id: UUID, _ path: String) -> Bool { crate(id)?.paths.contains(path) ?? false }

    public mutating func add(_ path: String, to id: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == id }), !crates[i].paths.contains(path) else { return }
        crates[i].paths.append(path)
    }

    public mutating func remove(_ path: String, from id: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == id }) else { return }
        crates[i].paths.removeAll { $0 == path }
    }

    public mutating func toggle(_ path: String, in id: UUID) {
        contains(id, path) ? remove(path, from: id) : add(path, to: id)
    }

    // MARK: Tags

    public func tags(of path: String) -> [String] { tags[path] ?? [] }

    public func has(_ path: String, tag: String) -> Bool { tags(of: path).contains(tag) }

    /// Tags a track. A tag that matches an existing one apart from case takes its spelling.
    public mutating func tag(_ path: String, _ raw: String) {
        var name = Self.clean(raw)
        guard !name.isEmpty else { return }
        if let same = allTags.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { name = same }
        var list = tags(of: path)
        guard !list.contains(name) else { return }
        list.append(name)
        tags[path] = list.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public mutating func untag(_ path: String, _ name: String) {
        var list = tags(of: path)
        list.removeAll { $0 == name }
        tags[path] = list.isEmpty ? nil : list
    }

    public mutating func toggleTag(_ path: String, _ name: String) {
        has(path, tag: name) ? untag(path, name) : tag(path, name)
    }

    /// Takes a track out of every crate and drops all its tags, for a track deleted from the library.
    public mutating func forget(_ path: String) {
        for i in crates.indices { crates[i].paths.removeAll { $0 == path } }
        tags[path] = nil
    }

    /// Every tag to offer: the starter tags, then the user's own, alphabetically.
    public var allTags: [String] {
        let own = Set(tags.values.joined()).subtracting(Self.starterTags)
        return Self.starterTags + own.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// How many tracks have the tag.
    public func count(tag: String) -> Int { tags.values.filter { $0.contains(tag) }.count }

    /// Collapses runs of spaces and trims; at most 40 characters.
    static func clean(_ s: String) -> String {
        String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(40))
    }

    // MARK: Storage

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchJockey", isDirectory: true)
            .appendingPathComponent("crates.json")
    }

    /// Empty if the file is missing or unreadable.
    public static func load(from url: URL = defaultURL) -> Crates {
        guard let data = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(Crates.self, from: data) else { return Crates() }
        return c
    }

    public func save(to url: URL = defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}
