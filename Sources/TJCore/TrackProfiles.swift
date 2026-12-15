import Foundation

/// Each library track's energy (and, roughly, how vocal it is), for **Auto**'s energy arc: worked
/// out from the cached analysis (`TrackStructure`), so it needs no new analysis.
///
/// The analysis cache isn't touched: profiles live in their own small file
/// (`~/Library/Application Support/TouchJockey/profiles-v2.json`), keyed by path with the size and
/// date the analysis was keyed by, so an edited file gets a new profile. Bump the file name when
/// how a profile is worked out changes.
public final class TrackProfiles {
    public struct Profile: Codable, Equatable {
        public var size: Int
        public var modified: Date
        public var energy: Double
        /// Share of the track's bars that look vocal (heuristic).
        public var vocal: Double
    }

    public static let shared = TrackProfiles()

    private let url: URL
    private let lock = NSLock()
    private var byPath: [String: Profile] = [:]
    private var building = false

    public init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("TouchJockey/profiles-v2.json")) {
        self.url = url
        if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: Profile].self, from: d) { byPath = m }
    }

    /// The track's energy, if its profile is known and still matches the file.
    public func energy(_ t: LibraryTrack) -> Double? { profile(t)?.energy }

    public func profile(_ t: LibraryTrack) -> Profile? {
        guard let st = t.stamp else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let p = byPath[t.path], p.size == st.size, abs(p.modified.timeIntervalSince(st.modified)) < 0.001 else { return nil }
        return p
    }

    /// Records a profile worked out elsewhere (a track just loaded into a deck).
    public func set(_ s: TrackStructure, for t: LibraryTrack) {
        guard let st = t.stamp else { return }
        lock.lock()
        byPath[t.path] = Profile(size: st.size, modified: st.modified, energy: s.energy,
                                 vocal: s.vocalShare(from: 0, to: s.musicEnd))
        lock.unlock()
    }

    /// Works out the missing profiles in the background, from tracks that have a cached analysis
    /// (nothing is analysed or downloaded for this), stepping aside while a deck loads, and saves
    /// them. Does nothing if it's already running. `done` runs on the main queue with how many it added.
    public func build(_ tracks: [LibraryTrack], done: ((Int) -> Void)? = nil) {
        lock.lock()
        if building { lock.unlock(); return }
        building = true
        lock.unlock()
        let missing = tracks.filter { profile($0) == nil && $0.stamp != nil }
        DispatchQueue.global(qos: .utility).async {
            var added = 0
            for t in missing {
                AnalysisPriority.waitForForeground()
                guard let a = AnalysisCache.load(t.url, stamp: t.stamp) else { continue }
                self.set(TrackStructure(waveform: a.waveform, grid: a.grid), for: t)
                added += 1
                if added % 100 == 0 { self.save() }
            }
            if added > 0 { self.save() }
            self.lock.lock(); self.building = false; self.lock.unlock()
            DispatchQueue.main.async { done?(added) }
        }
    }

    public func save() {
        lock.lock()
        let m = byPath
        lock.unlock()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(m) { try? d.write(to: url, options: .atomic) }
    }
}
