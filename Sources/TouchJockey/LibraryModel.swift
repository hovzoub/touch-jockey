import AppKit
import Foundation
import TJCore

/// The library as the window sees it: scanned tracks, search, recents, crates and tags,
/// and background BPM analysis.
final class LibraryModel: ObservableObject {
    /// What the list draws from: recent loads, tracks newly added to the folder, everything, or one crate.
    enum Source: Equatable { case recent, added, all, crate(UUID) }

    /// How far back the **New** list reaches.
    static let newDays = 30

    @Published private(set) var tracks: [LibraryTrack] = []
    @Published private(set) var recents: [String] = []      // paths, most recent first
    @Published var query = ""
    @Published var source: Source = .all
    /// Only tracks with this tag (within the source), or nil for all.
    @Published var tagFilter: String?
    @Published private(set) var crates = Crates.load()
    @Published private(set) var root: URL
    @Published private(set) var scanning = false
    @Published private(set) var scanned = 0
    @Published private(set) var analysing = 0                // tracks still waiting for a BPM

    // MARK: Remote source state (see `RemoteSource`, `AudioCache`)

    /// Whether the remote source answered the last listing: nil before the first try, or with no remote source.
    @Published private(set) var online: Bool?
    /// Tracks whose audio is on this Mac now.
    @Published private(set) var localPaths: Set<String> = []
    /// Downloads under way, 0…1 by path.
    @Published private(set) var fetching: [String: Double] = [:]
    /// Bytes of audio in the mirror folder.
    @Published private(set) var mirrorBytes = 0
    /// Tracks the audio cache must keep: on a deck, or being loaded. Set by `AppModel`.
    var pinned: Set<String> = []
    /// Tracks being loaded onto a deck now (a subset of `pinned`): they can't be deleted until loaded. Set by `AppModel`.
    var loading: Set<String> = []
    /// Remote-only tracks fetched just to be analysed, from the fetch until their audio is dropped
    /// again. The cap ignores them: they're about to go, so they mustn't push real cache out, and
    /// they mustn't be deleted before the analysis has read them. Main thread only.
    private var analysingPaths: Set<String> = []
    private let audioCache = AudioCache()
    /// One serial queue for fetches that can wait (prefetch, analysis); deck loads don't queue behind them.
    private let fetchQueue = DispatchQueue(label: "tj.library.fetch", qos: .utility)
    private let fetchLock = NSLock()
    private var inFlight: [String: DispatchGroup] = [:]

    private let store = LibraryStore()
    private let storeQueue = DispatchQueue(label: "tj.library.store")
    private let analysisQueue = DispatchQueue(label: "tj.library.analysis", qos: .utility)
    private var generation = 0
    private static let rootKey = "libraryRoot", recentsKey = "recentTracks", maxRecents = 30
    static let remoteOnKey = "remoteSourceOn", remoteHostKey = "remoteSourceHost",
               remoteRootKey = "remoteSourceRoot", remoteMirrorKey = "remoteSourceMirror",
               cacheCapKey = "audioCacheCapGB"

    /// The remote source from Settings, or nil when it's off.
    var remote: RemoteSource? {
        let d = UserDefaults.standard
        guard d.bool(forKey: Self.remoteOnKey),
              let host = d.string(forKey: Self.remoteHostKey), !host.isEmpty,
              let rroot = d.string(forKey: Self.remoteRootKey), !rroot.isEmpty else { return nil }
        let mirror = d.string(forKey: Self.remoteMirrorKey).flatMap { $0.isEmpty ? nil : $0 }
            ?? root.appendingPathComponent(host, isDirectory: true).path
        return RemoteSource(host: host, remoteRoot: rroot, localRoot: URL(fileURLWithPath: (mirror as NSString).expandingTildeInPath, isDirectory: true))
    }

    /// The audio cache cap in bytes, or nil for no limit.
    var cacheCap: Int? {
        let gb = UserDefaults.standard.double(forKey: Self.cacheCapKey)
        return gb > 0 ? Int(gb * 1_000_000_000) : nil
    }

    init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: Self.rootKey), FileManager.default.fileExists(atPath: saved) {
            root = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory: true)
        }
        recents = defaults.stringArray(forKey: Self.recentsKey) ?? []
        tracks = store.tracks
        source = recents.isEmpty ? .all : .recent
        rescan()
    }

    // MARK: Folder

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = root
        panel.prompt = "Use as library"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        root = url
        UserDefaults.standard.set(url.path, forKey: Self.rootKey)
        rescan()
    }

    func rescan() {
        generation += 1
        let gen = generation, root = root
        scanning = true
        scanned = 0
        let remote = remote
        storeQueue.async {
            var listing: [RemoteSource.Entry]?
            if let remote {
                do { listing = try remote.list() } catch { NSLog("Touch Jockey: can't list %@: %@", remote.host, error.localizedDescription) }
            }
            let found = self.store.scan(root: root, remote: remote, listing: listing) { n in DispatchQueue.main.async { self.scanned = n } }
            let local = Set(found.lazy.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path))
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.tracks = found
                self.localPaths = local
                self.online = remote == nil ? nil : listing != nil
                self.scheduleRetry()
                self.scanning = false
                self.enforceCap()
                self.analyseMissing(generation: gen)
            }
        }
    }

    // MARK: Remote audio

    /// Whether the track's audio is on this Mac.
    func isLocal(_ t: LibraryTrack) -> Bool { localPaths.contains(t.path) }

    /// Whether the track can be loaded now: its audio is here, or the remote source has it and
    /// hasn't failed to answer.
    func isAvailable(_ t: LibraryTrack) -> Bool {
        isLocal(t) || (t.onRemote == true && remote != nil && online != false)
    }

    /// The tracks that can be loaded now.
    var playableTracks: [LibraryTrack] { tracks.filter(isAvailable) }

    /// The tracks in `list` that load at once: audio here and already analysed. Failing those, the
    /// ones whose audio is here (analysed on load), and failing those, all of `list` (fetched first).
    /// A fresh analysis or a download competes with the background analysis pass, so it can take a while.
    func preferLocal(_ list: [LibraryTrack]) -> [LibraryTrack] {
        let here = list.filter(isLocal)
        let ready = here.filter { AnalysisCache.has($0.url, stamp: $0.stamp) }
        return !ready.isEmpty ? ready : !here.isEmpty ? here : list
    }

    enum FetchPriority { case now, soon, analysis }

    /// Makes sure the track's audio is on this Mac, fetching it from the remote source if needed,
    /// then calls `done` on main with the track (its tags read, if they weren't). `.now` is for a
    /// deck load and starts at once; `.soon` (prefetch) and `.analysis` wait their turn.
    func ensureLocal(_ path: String, priority: FetchPriority = .now, progress: ((Double) -> Void)? = nil,
                     done: @escaping (Result<LibraryTrack, Error>) -> Void) {
        guard let t = track(at: path) else { done(.failure(FetchError.notInLibrary)); return }
        if isLocal(t) {
            audioCache.touch(path, background: priority == .analysis)
            done(.success(t)); return
        }
        guard let remote, t.onRemote == true, let rel = remote.relativePath(of: path), t.size != nil else {
            done(.failure(FetchError.notOnRemote)); return
        }
        let queue = priority == .now ? DispatchQueue.global(qos: .userInitiated) : fetchQueue
        queue.async {
            let result = Result { try self.fetchBlocking(remote: remote, rel: rel, track: t, priority: priority, progress: progress) }
            // The download failed: if the server doesn't answer either, it's gone until it answers again.
            var gone = false
            if case .failure(let e) = result, e is RemoteSource.Failure { gone = !remote.reachable() }
            DispatchQueue.main.async {
                if gone { self.wentOffline() }
                done(result)
            }
        }
    }

    enum FetchError: LocalizedError {
        case notInLibrary, notOnRemote
        var errorDescription: String? {
            switch self {
            case .notInLibrary: return "it isn't in the library"
            case .notOnRemote: return "its file isn't on this Mac, and the music server doesn't have it"
            }
        }
    }

    func track(at path: String) -> LibraryTrack? { tracks.first { $0.path == path } }

    /// Fetches one track (or waits for the fetch already under way), reads its tags, and makes
    /// room in the cache. Blocking: call it off main.
    private func fetchBlocking(remote: RemoteSource, rel: String, track t: LibraryTrack, priority: FetchPriority,
                               progress: ((Double) -> Void)?) throws -> LibraryTrack {
        fetchLock.lock()
        if let running = inFlight[t.path] {
            fetchLock.unlock()
            running.wait()
            guard FileManager.default.fileExists(atPath: t.path) else { throw FetchError.notOnRemote }
            return storeQueue.sync { self.store.track(at: t.path) } ?? t
        }
        let group = DispatchGroup()
        group.enter()
        inFlight[t.path] = group
        fetchLock.unlock()
        defer {
            fetchLock.lock(); inFlight[t.path] = nil; fetchLock.unlock()
            group.leave()
            DispatchQueue.main.async { self.fetching[t.path] = nil }
        }
        // Already here (fetched by another queue a moment ago).
        if !FileManager.default.fileExists(atPath: t.path) {
            DispatchQueue.main.async { self.fetching[t.path] = 0 }
            var last = 0.0
            try remote.fetch(rel, size: t.size ?? 0, to: t.url, modified: t.modified) { f in
                guard f - last >= 0.02 || f >= 1 else { return }
                last = f
                progress?(f)
                DispatchQueue.main.async { self.fetching[t.path] = f }
            }
        }
        audioCache.touch(t.path, background: priority == .analysis)
        let updated = storeQueue.sync { () -> LibraryTrack? in
            let u = self.store.refreshTags(path: t.path)
            self.store.save()
            return u
        } ?? t
        DispatchQueue.main.async {
            self.localPaths.insert(t.path)
            if let i = self.tracks.firstIndex(where: { $0.path == t.path }) {
                var u = updated
                // Analysis results that arrived meanwhile stay.
                u.bpm = u.bpm ?? self.tracks[i].bpm; u.bpmConfidence = u.bpmConfidence ?? self.tracks[i].bpmConfidence
                u.key = u.key ?? self.tracks[i].key
                self.tracks[i] = u
            }
            self.enforceCap()
        }
        return updated
    }

    /// Fetches tracks likely to be played next, one at a time in the background, so loading them
    /// is instant. Skips the ones already here.
    func prefetch(_ paths: [String]) {
        guard remote != nil, online != false else { return }
        for p in paths {
            guard let t = track(at: p), !isLocal(t), t.onRemote == true else { continue }
            fetchLock.lock(); let busy = inFlight[p] != nil; fetchLock.unlock()
            if busy { continue }
            ensureLocal(p, priority: .soon) { _ in }
        }
    }

    /// Deletes the least recently used copies until the mirror fits the cache cap. Never a file
    /// that's only on this Mac, nor one on a deck or being loaded (`pinned`).
    func enforceCap() {
        guard let remote else { mirrorBytes = 0; return }
        let mirrorTracks = tracks.filter { localPaths.contains($0.path) && remote.relativePath(of: $0.path) != nil }
        mirrorBytes = mirrorTracks.reduce(0) { $0 + ($1.size ?? 0) }
        audioCache.save()
        guard let cap = cacheCap else { return }
        let fm = FileManager.default
        let items = mirrorTracks.filter { !analysingPaths.contains($0.path) }.map {
            AudioCache.Item(path: $0.path, size: $0.size ?? 0, isCopy: $0.onRemote == true,
                            added: (try? fm.attributesOfItem(atPath: $0.path))?[.creationDate] as? Date)
        }
        fetchLock.lock(); let busy = Set(inFlight.keys); fetchLock.unlock()
        let doomed = audioCache.evictions(of: items, cap: cap, pinned: pinned.union(busy))
        guard !doomed.isEmpty else { return }
        for item in doomed {
            do {
                try FileManager.default.removeItem(atPath: item.path)
                localPaths.remove(item.path)
                mirrorBytes -= item.size
                audioCache.forget(item.path)
            } catch {
                NSLog("Touch Jockey: couldn't remove cached %@: %@", item.path, error.localizedDescription)
            }
        }
        audioCache.save()
    }

    /// Deletes a file fetched only for analysis, unless it has been loaded or prefetched since,
    /// or is on a deck. It's a copy: the server has it.
    private func dropIfOnlyAnalysed(_ path: String) {
        guard audioCache.onlyAnalysed(path), !pinned.contains(path),
              let t = track(at: path), t.onRemote == true, remote?.relativePath(of: path) != nil else { return }
        fetchLock.lock(); let busy = inFlight[path] != nil; fetchLock.unlock()
        guard !busy, (try? FileManager.default.removeItem(atPath: path)) != nil else { return }
        localPaths.remove(path)
        audioCache.forget(path)
        mirrorBytes -= t.size ?? 0
    }

    /// Checks the remote source again (after a change in Settings, or when it was offline).
    func reconnect() { rescan() }

    private var retryTimer: Timer?

    /// The remote source stopped answering: only local tracks play, and it's tried again every minute.
    private func wentOffline() {
        guard online != false else { return }
        online = false
        scheduleRetry()
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        guard online == false, remote != nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            guard let self, let remote = self.remote else { return }
            DispatchQueue.global(qos: .utility).async {
                let back = remote.reachable()
                DispatchQueue.main.async {
                    if back { self.rescan() } else { self.scheduleRetry() }
                }
            }
        }
    }

    /// Throws away every cached analysis and analyses the whole library again in the background,
    /// for example after the beat detection has improved.
    func reanalyseAll() {
        generation += 1   // stops any analysis or scan in progress at its next step
        // Queued behind the track being analysed now, so nothing writes to the cache after it's cleared.
        analysisQueue.async {
            AnalysisCache.clearAll()
            // A fresh scan, which then analyses every track that has no cached analysis: all of them.
            DispatchQueue.main.async { self.rescan() }
        }
    }

    // MARK: Recents and analysis results

    /// Called when a track is loaded into a deck.
    func noteLoaded(path: String, bpm: Double, confidence: Double, key: String?) {
        recents.removeAll { $0 == path }
        recents.insert(path, at: 0)
        if recents.count > Self.maxRecents { recents.removeLast(recents.count - Self.maxRecents) }
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
        apply(bpm: bpm, confidence: confidence, key: key, path: path, save: true)
    }

    private func apply(bpm: Double, confidence: Double, key: String?, path: String, save: Bool) {
        if let i = tracks.firstIndex(where: { $0.path == path }) {
            tracks[i].bpm = bpm; tracks[i].bpmConfidence = confidence
            if let key { tracks[i].key = key }
        }
        storeQueue.async {
            self.store.setBPM(bpm, confidence: confidence, key: key, for: path)
            if save { self.store.save() }
        }
    }

    /// Analyses every track that has no BPM or no cached analysis, one at a time at low priority,
    /// so the BPM column fills in and later loads are instant.
    /// Tracks only on the remote source are fetched first (into the cache, oldest-first to go),
    /// after every local one, and only while the remote source answers.
    private func analyseMissing(generation gen: Int) {
        let missing = tracks.filter { ($0.bpm == nil || !AnalysisCache.has($0.url, stamp: $0.stamp)) && isAvailable($0) }
        let todo = (missing.filter(isLocal) + missing.filter { !isLocal($0) }).map { ($0.path, $0.stamp) }
        analysing = todo.count
        guard !todo.isEmpty else { return }
        analysisQueue.async {
            for (n, (path, stamp)) in todo.enumerated() {
                if gen != self.generation { return }
                AnalysisPriority.waitForForeground()
                var fetchedForAnalysis = false
                if !FileManager.default.fileExists(atPath: path), !AnalysisCache.has(URL(fileURLWithPath: path), stamp: stamp) {
                    let fetched = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async {
                        self.analysingPaths.insert(path)
                        self.ensureLocal(path, priority: .analysis) { _ in fetched.signal() }
                    }
                    fetched.wait()
                    fetchedForAnalysis = true
                }
                // Full analysis, cached on disk, so loading the track later is instant.
                let analysis = try? AnalysisCache.analysis(for: URL(fileURLWithPath: path), stamp: stamp)
                // Fetched only to be analysed: the analysis is kept, the audio goes again, so the
                // first scan of a big server doesn't fill this Mac.
                // Kept instead when it was loaded or prefetched meanwhile: then it counts towards the cap again.
                if fetchedForAnalysis {
                    DispatchQueue.main.async {
                        self.analysingPaths.remove(path)
                        self.dropIfOnlyAnalysed(path)
                        self.enforceCap()
                    }
                }
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    if let a = analysis { self.apply(bpm: a.grid.bpm, confidence: a.grid.confidence, key: a.key?.camelot, path: path, save: n % 10 == 9 || n == todo.count - 1) }
                    self.analysing = todo.count - n - 1
                }
            }
        }
    }

    // MARK: Song details

    /// The track as its file's tags have it, before the user's overrides.
    func fileTrack(at path: String) -> LibraryTrack? { storeQueue.sync { store.fileTrack(at: path) } }

    /// The remixer read from the track's title, before the user's choice.
    func foundRemixer(at path: String) -> String? { storeQueue.sync { store.foundRemixer(at: path) } }

    /// Shows this title, artist, album, remixer and genre for a track instead of its file's tags. A blank
    /// field shows the file's own again; the file isn't changed.
    func setDetails(path: String, details: DetailOverrides.Details?, genre: String?) {
        storeQueue.async {
            self.store.setDetails(details, for: path)
            self.store.setGenre(genre, for: path)
            let updated = self.store.track(at: path)
            DispatchQueue.main.async {
                guard let updated, let i = self.tracks.firstIndex(where: { $0.path == path }) else { return }
                // Analysis results that arrived meanwhile stay.
                var u = updated
                u.bpm = u.bpm ?? self.tracks[i].bpm; u.key = u.key ?? self.tracks[i].key
                self.tracks[i] = u
            }
        }
    }

    /// Shows one genre for many tracks (the library's multiple selection); nil puts back the files' own.
    func setGenre(paths: [String], genre: String?) {
        storeQueue.async {
            self.store.setGenre(genre, for: paths)
            let updated = paths.compactMap { self.store.track(at: $0) }
            DispatchQueue.main.async {
                let index = Dictionary(self.tracks.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
                for u in updated { if let i = index[u.path] { self.tracks[i].genre = u.genre; self.tracks[i].genreGuessed = u.genreGuessed } }
            }
        }
    }

    // MARK: Deleting

    /// What deleting a track removes, for the confirmation to spell out.
    struct DeletePlan {
        /// The file on the music server (deleted for good), or nil when it isn't there.
        var serverFile: String?
        var host: String?
        /// The file on this Mac: the music server's cached copy, or the only copy (moved to the Trash).
        var localFile: String?
        var localIsOnlyCopy: Bool
        var crates: [String]
        var tags: [String]
        var hasAnalysis: Bool
        var hasEdits: Bool
        /// On a deck: it keeps playing from the audio the deck already has.
        var onDeck: Bool

        /// Exactly what goes, file by file, so nothing is a surprise.
        var message: String {
            var lines: [String] = []
            if let server = serverFile {
                lines.append("Deletes the file on \(host ?? "the music server") for good (it can't be put back):\n\(server)")
                if let local = localFile { lines.append("Deletes its copy on this Mac:\n\(local)") }
                lines.append("If Lidarr manages it, Lidarr stops monitoring its album, so it isn't downloaded again.")
            } else if let local = localFile {
                lines.append("Moves the file to the Trash (it's the only copy):\n\(local)")
            }
            var also: [String] = []
            if !crates.isEmpty { also.append("crates: \(crates.joined(separator: ", "))") }
            if !tags.isEmpty { also.append("tags: \(tags.joined(separator: ", "))") }
            if hasAnalysis { also.append("its beat analysis") }
            if hasEdits { also.append("your edited details") }
            also.append("recently played")
            lines.append("Also removes it from Touch Jockey's \(also.joined(separator: "; ")).")
            if onDeck { lines.append("It's on a deck: it keeps playing until you load another track there.") }
            return lines.joined(separator: "\n\n")
        }
    }

    func deletePlan(_ path: String) -> DeletePlan? {
        guard let t = track(at: path) else { return nil }
        let rel = remote?.relativePath(of: path)
        let onServer = t.onRemote == true && rel != nil
        let serverFile = onServer ? remote.map { ($0.remoteRoot as NSString).appendingPathComponent(rel!) } : nil
        let edited = storeQueue.sync { store.detailOverrides.details(for: path) != nil || store.genreOverrides.genre(for: path) != nil }
        return DeletePlan(serverFile: serverFile, host: onServer ? remote?.host : nil,
                          localFile: isLocal(t) ? path : nil, localIsOnlyCopy: !onServer,
                          crates: crates.crates.filter { $0.paths.contains(path) }.map(\.name),
                          tags: crates.tags(of: path),
                          hasAnalysis: AnalysisCache.has(t.url, stamp: t.stamp), hasEdits: edited,
                          onDeck: pinned.contains(path))
    }

    /// Whether a track can be deleted now: not being loaded onto a deck or downloading. A track
    /// already on a deck can: the deck holds the file open, so it plays on after the file is gone.
    func canDelete(_ path: String) -> Bool {
        fetchLock.lock(); let busy = inFlight[path] != nil; fetchLock.unlock()
        return !loading.contains(path) && !busy
    }

    /// Deletes a track for good: from the music server (when it's there, telling Lidarr first so
    /// it doesn't download it again), its copy on this Mac (the only copy goes to the Trash), its
    /// analysis, crates, tags, edited details and recents. When the server or Lidarr can't do its
    /// part, the library is left as it was and `done` gets the error. On success `done` gets a
    /// line saying what was done. Calls `done` on main.
    func deleteTrack(_ path: String, done: @escaping (Result<String, Error>) -> Void) {
        guard let t = track(at: path) else { done(.failure(FetchError.notInLibrary)); return }
        guard canDelete(path) else { done(.failure(DeleteError.inUse)); return }
        let remote = remote
        let rel = remote?.relativePath(of: path)
        let onServer = t.onRemote == true && rel != nil
        let name = t.title.isEmpty ? t.url.deletingPathExtension().lastPathComponent : "“\(t.title)”"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var summary = "Deleted \(name)"
                if onServer, let remote, let rel {
                    guard self.online != false else { throw DeleteError.offline(remote.host) }
                    let lidarr = try remote.forgetInLidarr(rel)
                    try remote.delete(rel)
                    summary += " from \(remote.host)"
                    if case .unmonitored(let album) = lidarr {
                        summary += album.isEmpty ? "; Lidarr no longer monitors its album" : "; Lidarr no longer monitors “\(album)”"
                    }
                } else {
                    summary += " (moved to the Trash)"
                }
                let fm = FileManager.default
                if fm.fileExists(atPath: path) {
                    // A cached copy is just deleted; this Mac's only copy goes to the Trash, so it can be put back.
                    if onServer { try? fm.removeItem(atPath: path) } else { try fm.trashItem(at: t.url, resultingItemURL: nil) }
                }
                AnalysisCache.remove(t.url, stamp: t.stamp)
                // Hidden too, in case the server's listing still has it (a file that couldn't be
                // seen as deleted); a new file there of another size shows again.
                self.storeQueue.sync { self.store.remove(path: path, hide: onServer) }
                DispatchQueue.main.async {
                    self.tracks.removeAll { $0.path == path }
                    self.localPaths.remove(path)
                    self.audioCache.forget(path)
                    self.audioCache.save()
                    if self.recents.contains(path) {
                        self.recents.removeAll { $0 == path }
                        UserDefaults.standard.set(self.recents, forKey: Self.recentsKey)
                    }
                    self.editCrates { $0.forget(path) }
                    self.enforceCap()
                    done(.success(summary + "."))
                }
            } catch {
                NSLog("Touch Jockey: couldn't delete %@: %@", path, error.localizedDescription)
                DispatchQueue.main.async { done(.failure(error)) }
            }
        }
    }

    enum DeleteError: LocalizedError {
        case inUse, offline(String)
        var errorDescription: String? {
            switch self {
            case .inUse: return "it's loading onto a deck or downloading. Try again in a moment."
            case .offline(let host): return "\(host) isn't answering, so its file can't be deleted. Try again when it's back."
            }
        }
    }

    // MARK: Newly added

    /// Tracks added to the music folder in the last `newDays` days, newest first.
    var newTracks: [LibraryTrack] {
        let since = Date().addingTimeInterval(-Double(Self.newDays) * 86_400)
        return tracks.filter { ($0.added ?? .distantPast) >= since }
            .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
    }

    /// Shows the **New** list, rescanning first so files that just arrived (from Lidarr, say) are in it.
    func showNew() {
        source = .added
        if !scanning { rescan() }
    }

    // MARK: Crates and tags

    /// Changes the crates and tags, and saves them.
    func editCrates(_ change: (inout Crates) -> Void) {
        change(&crates)
        crates.save()
        // A deleted crate can't stay selected; a tag nobody has any more can't stay a filter.
        if case .crate(let id) = source, crates.crate(id) == nil { source = .all }
        if let t = tagFilter, crates.count(tag: t) == 0, !Crates.starterTags.contains(t) { tagFilter = nil }
    }

    var selectedCrate: Crates.Crate? {
        if case .crate(let id) = source { return crates.crate(id) }
        return nil
    }

    // MARK: What the list shows

    var visible: [LibraryTrack] {
        let byPath = { Dictionary(self.tracks.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }) }
        var base: [LibraryTrack]
        switch source {
        case .recent: let b = byPath(); base = recents.compactMap { b[$0] }
        case .added: base = newTracks
        case .all: base = tracks
        case .crate(let id): let b = byPath(); base = (crates.crate(id)?.paths ?? []).compactMap { b[$0] }
        }
        if let tag = tagFilter { base = base.filter { crates.has($0.path, tag: tag) } }
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return base }
        return base.filter { t in
            let hay = "\(t.title) \(t.artist) \(t.remixer ?? "") \(t.album) \(t.genre ?? "") \(crates.tags(of: t.path).joined(separator: " "))".lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }
}
