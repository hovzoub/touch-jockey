import Foundation

/// Which tracks' audio the mirror folder keeps, when a `RemoteSource` is the library's source.
///
/// Remembers when each file was last used (loaded on a deck, prefetched, or analysed) and, when
/// the files in the mirror add up to more than the cap, picks the least recently used ones to
/// delete. **Only copies are ever picked**: a file whose remote copy was in the last listing with
/// the same size. A file that exists only on this Mac is never deleted, nor one that is pinned
/// (on a deck, or being loaded).
///
/// The use dates live in `~/Library/Application Support/TouchJockey/audio-cache.json`.
public final class AudioCache {
    /// One file in the mirror, as eviction sees it.
    public struct Item: Equatable {
        public var path: String
        public var size: Int
        /// The remote file has the same size, so this one is a copy and can be fetched again.
        public var isCopy: Bool
        /// When the file arrived on this Mac: its use date when none was ever recorded (files
        /// fetched before use dates were kept), so those don't all count as the oldest.
        public var added: Date?
        public init(path: String, size: Int, isCopy: Bool, added: Date? = nil) {
            self.path = path; self.size = size; self.isCopy = isCopy; self.added = added
        }
    }

    private var lastUsed: [String: Date]
    private let url: URL
    private let lock = NSLock()

    public init(url: URL = AudioCache.defaultURL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let d = try? JSONDecoder().decode([String: Date].self, from: data) {
            lastUsed = d
        } else {
            lastUsed = [:]
        }
    }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchJockey/audio-cache.json")
    }

    /// Records a use now. `background`: fetched only to be analysed, so it goes first when
    /// space runs out (unless it's used for real later).
    public func touch(_ path: String, background: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if background {
            if lastUsed[path] == nil { lastUsed[path] = .distantPast }
        } else {
            lastUsed[path] = Date()
        }
    }

    /// Whether the file was only ever fetched to be analysed: never loaded or prefetched.
    public func onlyAnalysed(_ path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lastUsed[path] == .distantPast
    }

    public func forget(_ path: String) {
        lock.lock(); lastUsed[path] = nil; lock.unlock()
    }

    public func save() {
        lock.lock(); let d = lastUsed; lock.unlock()
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: url, options: .atomic) }
    }

    /// The files to delete so the mirror fits in `cap` bytes: copies only, never `pinned`, least
    /// recently used first (a file with no recorded use counts from when it was `added`, else as the
    /// oldest; ties go by path, so the choice is stable). Deletes nothing when it already fits.
    public func evictions(of items: [Item], cap: Int, pinned: Set<String>) -> [Item] {
        lock.lock(); let used = lastUsed; lock.unlock()
        var total = items.reduce(0) { $0 + $1.size }
        guard total > cap else { return [] }
        let candidates = items.filter { $0.isCopy && !pinned.contains($0.path) }
            .sorted { a, b in
                let ua = used[a.path] ?? a.added ?? .distantPast, ub = used[b.path] ?? b.added ?? .distantPast
                return ua != ub ? ua < ub : a.path < b.path
            }
        var out: [Item] = []
        for item in candidates where total > cap {
            out.append(item)
            total -= item.size
        }
        return out
    }
}
