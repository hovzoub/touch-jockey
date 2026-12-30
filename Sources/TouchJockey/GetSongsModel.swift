import AppKit
import Foundation
import TJCore

/// The **Get songs** drawer's state: built-in search and imports or the optional HotRip engine, and
/// bringing each finished song into the library.
///
/// A finished file is moved from HotRip's library folder into the music server's mirror folder
/// (`HotRip/` under it, by default), so it plays at once, then copied up to the server at the same
/// relative path, so the server stays the source of truth. Uploads that fail wait, and are tried
/// again every minute (and at the next launch). Without a music server the file goes into the
/// music folder instead.
final class GetSongsModel: ObservableObject {
    typealias Client = HotRipClient

    enum Tab: Equatable { case search, shazam, link, downloads }

    // Fixed for this session so a preference change never hands a running job to another engine.
    static let externalKey = "getSongsUseExternalHotRip"
    let native: NativeSongs?
    private var importing: (id: UUID, task: Task<Void, Never>)?
    var builtIn: Bool { native != nil }
    var outputFormat: Client.Format { builtIn ? .m4a : format }

    @Published var open = false
    @Published var tab: Tab = .search
    /// Whether the engine answered the last health check: nil before the first one.
    @Published private(set) var engineUp: Bool?
    @Published private(set) var startingEngine = false
    @Published private(set) var engineMessage: String?
    /// YouTube Music's quality with the engine's cookies: premium, free or none.
    @Published private(set) var tier: String?
    @Published var format: Client.Format {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: Self.formatKey) }
    }

    // Search
    @Published var query = ""
    /// nil searches both sources.
    @Published private(set) var results: [Client.SearchResult] = []
    @Published private(set) var searching = false
    @Published private(set) var searchError: String?
    @Published private(set) var searchedFor = ""

    // Paste a link
    @Published var link = ""

    // Downloads, oldest first.
    @Published private(set) var downloads: [Download] = []

    // Shazam (a Spotify playlist)
    @Published private(set) var spotify: Client.SpotifyStatus?
    @Published private(set) var shazam: [ShazamRow] = []
    @Published private(set) var shazamLoading = false
    @Published private(set) var shazamError: String?
    @Published var showAllShazam = false

    struct Download: Identifiable {
        let id = UUID()
        var jobId: String?
        var source: Client.Source?
        var url: String
        var artist: String
        var title: String
        var format: Client.Format
        /// The length the search showed, to pick the same version elsewhere.
        var duration: Double? = nil
        /// Failed here, but being fetched from YT Music instead.
        var handedOff = false
        var stage: Stage = .starting
        var percent: Double?
        var eta: Double?
        /// Where the song is in the library, once it's there.
        var path: String?

        var name: String { title.isEmpty ? url : artist.isEmpty ? title : "\(artist) · \(title)" }
        var active: Bool {
            switch stage { case .done, .failed, .canceled: return false; default: return true }
        }
    }

    enum Stage: Equatable {
        case starting, waiting, downloading, converting, moving, uploading, uploadWaiting, done, failed(String), canceled
    }

    struct ShazamRow: Identifiable {
        var track: Client.SpotifyTrack
        var inLibrary: Bool
        var state: MatchState = .pending
        var checked = false
        /// A download was queued for it.
        var queued = false
        var id: String { track.id }
        var artist: String { track.artists.joined(separator: ", ") }
    }

    enum MatchState {
        case pending, matching
        /// The best result, and the next-best ones to pick from instead.
        case matched(Client.SearchResult, [Client.SearchResult])
        /// Nothing scored high enough; the closest ones to pick from.
        case weak([Client.SearchResult])
        case failed(String)
    }

    /// A checked match must score this much; the engine's own floor (0.6) only says "maybe".
    static let checkScore = 0.7

    static let formatKey = "getSongsFormat", hotripFolderKey = "hotripFolder",
               engineURLKey = "hotripURL", serverFolderKey = "getSongsServerFolder",
               pendingKey = "getSongsPendingUploads"

    private let lib: LibraryModel
    private var eventsTask: Task<Void, Never>?
    private var healthTimer: Timer?
    private var retryTimer: Timer?
    private var rescanTimer: Timer?
    private var searchTask: Task<Void, Never>?
    private var shazamTask: Task<Void, Never>?
    private let fileQueue = DispatchQueue(label: "tj.getsongs.files", qos: .userInitiated)
    /// Relative paths (under the mirror) still to copy up to the server.
    private var pendingUploads: [String] {
        didSet { UserDefaults.standard.set(pendingUploads, forKey: Self.pendingKey) }
    }

    init(library: LibraryModel, tools: NativeSongs = .bundled) {
        lib = library
        let d = UserDefaults.standard
        native = d.bool(forKey: Self.externalKey) ? nil : tools
        format = d.string(forKey: Self.formatKey).flatMap(Client.Format.init) ?? .flac
        pendingUploads = d.stringArray(forKey: Self.pendingKey) ?? []
        if !pendingUploads.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.uploadPending() }
        }
        guard !builtIn else { return }
        // Songs HotRip finished while Touch Jockey wasn't running come in once it's up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.checkEngine() }
    }

    // MARK: Settings

    var client: Client {
        let s = UserDefaults.standard.string(forKey: Self.engineURLKey).flatMap { $0.isEmpty ? nil : $0 } ?? Client.defaultURL
        return Client(base: URL(string: s) ?? URL(string: Client.defaultURL)!, native: native)
    }

    /// The HotRip checkout: its compose file starts the engine, and its `data/library` is where
    /// the engine puts finished files.
    static var hotripFolder: URL {
        let s = UserDefaults.standard.string(forKey: hotripFolderKey).flatMap { $0.isEmpty ? nil : $0 } ?? "~/code/hotrip"
        return URL(fileURLWithPath: (s as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// The folder new songs go into, under the music server's folder (and its mirror).
    static var serverFolder: String {
        let s = UserDefaults.standard.string(forKey: serverFolderKey)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return (s?.isEmpty == false ? s! : "HotRip")
    }

    // MARK: Opening

    func toggle() {
        open.toggle()
        if open { checkEngine() } else { healthTimer?.invalidate() }
    }

    /// Asks the engine whether it's up; while the drawer is open and it isn't, asks again every 5 s.
    func checkEngine() {
        if let native { engineUp = native.available; return }
        let c = client
        Task {
            let up = await c.health()
            await MainActor.run {
                let was = self.engineUp
                self.engineUp = up
                if up {
                    self.startingEngine = false
                    self.engineMessage = nil
                    self.healthTimer?.invalidate()
                    self.listen()
                    if was != true { self.adoptFinished() }
                    if was != true { self.refreshTier(); if self.tab == .shazam { self.loadShazam() } }
                } else if self.open {
                    self.healthTimer?.invalidate()
                    self.healthTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.checkEngine() }
                }
            }
        }
    }

    private func refreshTier() {
        let c = client
        Task {
            let t = await c.qualityTier()
            await MainActor.run { self.tier = t }
        }
    }

    /// Starts the engine's container with Docker Compose, from the HotRip folder.
    func startEngine() {
        let compose = Self.hotripFolder.appendingPathComponent("docker-compose.dev.yml")
        guard FileManager.default.fileExists(atPath: compose.path) else {
            engineMessage = "No HotRip at \(Self.hotripFolder.path). Set its folder in Settings → Library."
            return
        }
        startingEngine = true
        engineMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["docker", "compose", "-f", compose.path, "up", "-d", "hotrip-engine"]
            p.currentDirectoryURL = Self.hotripFolder
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin"
            p.environment = env
            let err = Pipe()
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            var message: String?
            do {
                try p.run()
                let data = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus != 0 {
                    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    message = text.contains("daemon") ? "Docker isn't running. Open Docker Desktop, then try again."
                        : "Couldn't start HotRip: \(text.split(separator: "\n").last.map(String.init) ?? "docker failed")"
                }
            } catch {
                message = "Couldn't run docker: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                if let message { self.startingEngine = false; self.engineMessage = message }
                // The server takes a moment to listen.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.checkEngine() }
            }
        }
    }

    // MARK: Events

    /// Follows every job's events; reconnects while anything is under way or the drawer is open.
    private func listen() {
        guard eventsTask == nil else { return }
        let c = client
        eventsTask = Task {
            do {
                try await c.events { e in DispatchQueue.main.async { self.apply(e) } }
            } catch {}
            await MainActor.run {
                self.eventsTask = nil
                guard self.open || self.downloads.contains(where: { $0.active && $0.jobId != nil }) else { return }
                self.engineUp = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.checkEngine() }
            }
        }
    }

    private func apply(_ e: Client.JobEvent) {
        guard let i = downloads.firstIndex(where: { $0.jobId == e.jobId }) else { return }
        guard downloads[i].active else { return }
        switch e.phase {
        case .queued: downloads[i].stage = .waiting
        case .downloading:
            downloads[i].stage = .downloading
            if let p = e.percent { downloads[i].percent = p }
            downloads[i].eta = e.etaSec
        case .postprocessing: downloads[i].stage = .converting; downloads[i].percent = nil
        case .done:
            if let r = e.result {
                if downloads[i].title.isEmpty { downloads[i].artist = r.artist; downloads[i].title = r.title }
                bringIn(downloads[i].id, result: r)
            } else { downloads[i].stage = .failed("HotRip finished without a file") }
        case .error:
            if e.error?.code == "drm", downloads[i].source == .soundcloud, !downloads[i].title.isEmpty {
                fallBackToYTMusic(downloads[i].id)
            } else {
                downloads[i].stage = .failed(Self.explain(e.error))
            }
        case .canceled: downloads[i].stage = .canceled
        }
    }

    /// Many official SoundCloud uploads (labels, big artists) are DRM-protected and can't be
    /// downloaded. Gets the same song from YT Music instead, when a close match is there. A
    /// pasted link carries no names, so the song is looked up on SoundCloud first: its search
    /// names the track the link points at, even when the streams are DRM-locked.
    private func fallBackToYTMusic(_ id: UUID) {
        guard let d = downloads.first(where: { $0.id == id }) else { return }
        update(id) { $0.stage = .failed("protected on SoundCloud, looking on YT Music…"); $0.handedOff = true }
        let c = client
        Task {
            var hit: Client.SearchResult?
            if d.title.isEmpty { hit = await soundCloudHit(d) }
            let artist = hit?.artist ?? d.artist
            let title = hit?.title ?? d.title
            if hit != nil {
                // Show the row what the song is, not the bare link — whatever the match finds.
                await MainActor.run { self.update(id) { $0.artist = artist; $0.title = title } }
            }
            let track = Client.SpotifyTrack(id: d.url, title: title, artists: artist.isEmpty ? [] : [artist],
                                            album: nil, durationSec: hit?.durationSec ?? d.duration, addedAt: nil)
            let best = title.isEmpty ? nil : (try? await c.match(track, on: .youtube_music))?.best
            await MainActor.run {
                guard let best, (best.score ?? 0) >= Self.checkScore else {
                    self.update(id) { $0.stage = .failed("protected on SoundCloud, and no close match on YT Music"); $0.handedOff = false }
                    return
                }
                self.update(id) { $0.stage = .failed("protected on SoundCloud, getting it from YT Music") }
                // Keep the names already chosen (Save as), not YT Music's.
                self.enqueue(Download(source: .youtube_music, url: best.url, artist: artist, title: title,
                                      format: d.format, duration: best.durationSec))
            }
        }
    }

    /// A pasted link's own track, from SoundCloud's search: the search names the DRM track the
    /// link points at, even when its streams don't play. nil when the link carries no words to
    /// search, or the search doesn't return it.
    private func soundCloudHit(_ d: Download) async -> Client.SearchResult? {
        guard let query = Self.linkWords(d.url) else { return nil }
        let c = client
        return (try? await c.search(.soundcloud, query, limit: 8))?.first { Self.sameTrack($0.url, d.url) }
    }

    /// The words a pasted link carries: the track slug of a SoundCloud URL ("long-jacket" →
    /// "long jacket"), the only name a bare link has.
    static func linkWords(_ link: String) -> String? {
        guard let u = URL(string: link), u.host?.lowercased().hasSuffix("soundcloud.com") == true else { return nil }
        let slug = u.pathComponents.last(where: { !$0.isEmpty }) ?? ""
        let words = slug.replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }

    /// Two SoundCloud links to the same track, share params (?si=…, ?utm_…) aside.
    static func sameTrack(_ a: String, _ b: String) -> Bool {
        guard let ua = URL(string: a), let ub = URL(string: b), let ha = ua.host, let hb = ub.host else { return false }
        return ha.lowercased() == hb.lowercased() && ua.path == ub.path
    }

    /// File names being moved into the library, so a song is never brought in twice.
    private var adopting: Set<String> = []

    /// Brings in songs HotRip finished while Touch Jockey wasn't listening (it was restarted, or
    /// the connection dropped): the jobs it still knows, then audio files left in its library folder
    /// from the last week (older ones there predate Get songs, or are HotRip's own tests).
    private func adoptFinished() {
        let c = client
        Task {
            let jobs = (try? await c.jobs()) ?? []
            await MainActor.run {
                for j in jobs where self.downloads.contains(where: { $0.jobId == j.jobId }) { self.apply(j) }
                self.sweepOrphans()
            }
        }
    }

    private func sweepOrphans() {
        let dir = Self.hotripFolder.appendingPathComponent("data/library", isDirectory: true)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { return }
        let now = Date()
        for f in files where LibraryStore.audioExtensions.contains(f.pathExtension.lowercased()) {
            let name = f.lastPathComponent
            guard !adopting.contains(name),
                  let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(mod) > 30, now.timeIntervalSince(mod) < 7 * 86_400 else { continue }
            let base = (name as NSString).deletingPathExtension
            let parts = base.components(separatedBy: " - ")
            let artist = parts.count > 1 ? parts[0] : "", title = parts.count > 1 ? parts[1...].joined(separator: " - ") : base
            let format = Client.Format(rawValue: f.pathExtension.lowercased()) ?? .flac
            let d = Download(source: nil, url: name, artist: artist, title: title, format: format, stage: .moving)
            downloads.append(d)
            bringIn(d.id, result: Client.DownloadResult(path: "/data/library/\(name)", format: format, title: title, artist: artist))
        }
    }

    static func explain(_ e: Client.EngineError?) -> String {
        switch e?.code {
        case "drm": return "the source blocks this one (DRM)"
        case "not-found": return "not found at the source"
        case "network": return "network trouble, try again"
        case "cookie-expired": return "YouTube Music cookies expired"
        case "auth-required": return "the source wants a sign-in"
        default: return e?.message ?? "failed"
        }
    }

    /// A failed request's words for the row: the engine's stable codes explained, anything else as it came.
    static func describe(_ error: Error) -> String {
        guard let f = error as? Client.Failure else { return error.localizedDescription }
        return explain(Client.EngineError(code: f.code, message: f.message))
    }

    // MARK: Search

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searchTask?.cancel()
        searching = true
        searchError = nil
        searchedFor = q
        let c = client, sources = Client.Source.allCases.filter { !builtIn || $0 != .mixcloud }
        results = []
        searchTask = Task { @MainActor in
            var all: [[Client.SearchResult]] = []
            var failures: [String] = []
            await withTaskGroup(of: Result<[Client.SearchResult], Error>.self) { g in
                for s in sources {
                    g.addTask {
                        do {
                            return .success(try await c.search(s, q, limit: s == .mixcloud ? 4 : 8))
                        } catch {
                            return .failure(Client.Failure(code: "search", message: c.label(s) + " — " + error.localizedDescription))
                        }
                    }
                }
                for await r in g {
                    switch r {
                    case .success(let list):
                        all.append(list)
                        // Let the DJ preview results while the slower service is still searching.
                        if c.native != nil, !Task.isCancelled, self.results.isEmpty { self.results = list.map(Self.tidy) }
                    case .failure(let e): failures.append(e.localizedDescription)
                    }
                }
            }
            // Interleave the song sources so both show near the top; Mixcloud's hour-long mixes go last.
            let songs = all.filter { $0.first?.source != .mixcloud }, mixes = all.filter { $0.first?.source == .mixcloud }.joined()
            var merged: [Client.SearchResult] = []
            for i in 0..<(songs.map(\.count).max() ?? 0) { for l in songs where i < l.count { merged.append(l[i]) } }
            merged += mixes
            if Task.isCancelled { return }
            let list = merged.map(Self.tidy), failed = failures.joined(separator: " · ")
            self.results = list
            self.searching = false
            self.searchError = failed.isEmpty ? (list.isEmpty ? "Nothing found" : nil) : failed
        }
    }

    /// Queues a download of a search result.
    func get(_ r: Client.SearchResult, artist: String? = nil, title: String? = nil) {
        enqueue(Download(source: r.source, url: r.url, artist: artist ?? r.artist, title: title ?? r.title, format: outputFormat,
                         duration: r.durationSec))
    }

    /// Queues a download of a pasted SoundCloud, YouTube (Music) or Mixcloud link.
    func getLink() {
        let s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let source = linkSource else { return }
        link = ""
        enqueue(Download(source: source, url: s, artist: "", title: "", format: outputFormat))
    }

    var linkSource: Client.Source? {
        let s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let source = NativeSongs.source(of: s), !builtIn || NativeSongs.track(s, on: source) else { return nil }
        return source
    }

    private func runNext() {
        guard importing == nil, let native,
              let d = downloads.first(where: { $0.stage == .waiting }), let source = d.source else { return }
        update(d.id) { $0.stage = .downloading }
        let task = Task { @MainActor in
            defer { self.importing = nil; self.runNext() }
            do {
                let song = try await native.fetch(source, url: d.url, artist: d.artist, title: d.title) { value in
                    self.update(d.id) {
                        guard $0.stage == .downloading else { return }
                        $0.percent = value
                        if value == nil { $0.stage = .converting }
                    }
                }
                guard !Task.isCancelled else { song.discard(); return }
                self.update(d.id) { $0.artist = song.result.artist; $0.title = song.result.title }
                self.bringIn(d.id, result: song.result, staged: song)
            } catch {
                self.update(d.id) { $0.stage = Task.isCancelled ? .canceled : .failed(Self.describe(error)) }
            }
        }
        importing = (d.id, task)
    }

    private func enqueue(_ d: Download) {
        guard !getting(d.url) else { return }
        downloads.append(d)
        if builtIn {
            update(d.id) { $0.stage = .waiting }
            runNext()
            return
        }
        let id = d.id, c = client
        Task {
            do {
                let job = try await c.download(d.source ?? .youtube_music, url: d.url, format: d.format,
                                               artist: d.artist.isEmpty ? nil : d.artist, title: d.title.isEmpty ? nil : d.title)
                await MainActor.run {
                    guard let i = self.downloads.firstIndex(where: { $0.id == id }) else { return }
                    self.downloads[i].jobId = job
                    if self.downloads[i].stage == .starting { self.downloads[i].stage = .waiting }
                    self.listen()
                }
            } catch {
                await MainActor.run {
                    if let f = error as? Client.Failure, f.code == "drm", d.source == .soundcloud {
                        // DRM blocked the engine's info request, so no job exists and no event
                        // will come: the fallback looks the song up on SoundCloud's own search.
                        self.fallBackToYTMusic(id)
                    } else {
                        self.update(id) { $0.stage = .failed(Self.describe(error)) }
                    }
                }
            }
        }
    }

    func cancel(_ d: Download) {
        if importing?.id == d.id { importing?.task.cancel() }
        guard let job = d.jobId else { update(d.id) { $0.stage = .canceled }; return }
        let c = client
        Task { await c.cancel(job) }
    }

    func clearFinished() { downloads.removeAll { !$0.active } }

    /// Whether a download of this source URL is under way.
    func getting(_ url: String) -> Bool { downloads.contains { $0.url == url && $0.active } }

    private func update(_ id: UUID, _ change: (inout Download) -> Void) {
        if let i = downloads.firstIndex(where: { $0.id == id }) { change(&downloads[i]) }
    }

    // MARK: Into the library

    /// Moves a finished file into the mirror (or the music folder), then uploads it to the server.
    private func bringIn(_ id: UUID, result: Client.DownloadResult, staged: NativeSongs.Import? = nil) {
        let name = (result.path as NSString).lastPathComponent
        guard !adopting.contains(name), LibraryStore.audioExtensions.contains((name as NSString).pathExtension.lowercased()) else {
            staged?.discard()
            update(id) { $0.stage = .failed("Already adding this file or unsupported audio.") }
            return
        }
        adopting.insert(name)
        update(id) { $0.stage = .moving; $0.percent = nil }
        let source = staged?.file ?? Self.hotripFolder.appendingPathComponent("data/library", isDirectory: true).appendingPathComponent(name)
        let remote = lib.remote
        let folder = Self.serverFolder
        let rel = (folder as NSString).appendingPathComponent(name)
        let root = remote?.localRoot ?? lib.root
        let dest = root.appendingPathComponent(rel, isDirectory: false)
        let exists = lib.track(at: dest.path) != nil
        fileQueue.async {
            defer { staged?.discard() }
            let fm = FileManager.default
            var failure: String?
            do {
                guard !exists else { throw Client.Failure(code: "exists", message: "Already in the library. Change the title to save a copy.") }
                try NativeSongs.place(source, under: root, folder: folder, name: name)
                // Whole seconds, so the server's copy (see `RemoteSource.upload`) gets the same stamp.
                let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
                try? fm.setAttributes([.modificationDate: now], ofItemAtPath: dest.path)
            } catch {
                failure = staged != nil || fm.fileExists(atPath: source.path)
                    ? "couldn't move it into the library: \(error.localizedDescription)"
                    : "HotRip's file isn't in \(source.deletingLastPathComponent().path). Check the HotRip folder in Settings → Library."
            }
            DispatchQueue.main.async {
                self.adopting.remove(name)
                if let failure { self.update(id) { $0.stage = .failed(failure) }; return }
                self.update(id) { $0.path = dest.path; $0.stage = remote == nil ? .done : .uploading }
                self.rescanSoon()
                if remote != nil { self.pendingUploads.append(rel); self.upload(rel, id: id) }
            }
        }
    }

    private let uploadQueue = DispatchQueue(label: "tj.getsongs.upload", qos: .utility)

    private func upload(_ rel: String, id: UUID?) {
        guard let remote = lib.remote else { return }
        let local = remote.localURL(for: rel)
        if let id { update(id) { $0.stage = .uploading } }
        uploadQueue.async {
            let result = Result { try remote.upload(local, to: rel) }
            DispatchQueue.main.async {
                let match: (Download) -> Bool = { d in id.map { d.id == $0 } ?? (d.path == local.path) }
                switch result {
                case .success:
                    self.pendingUploads.removeAll { $0 == rel }
                    if let i = self.downloads.firstIndex(where: match) { self.downloads[i].stage = .done }
                    self.rescanSoon()
                case .failure(RemoteSource.Failure.ssh(status: 73, message: _)):
                    self.pendingUploads.removeAll { $0 == rel }
                    if let i = self.downloads.firstIndex(where: match) {
                        self.downloads[i].stage = .failed("Saved locally. A different file has this name on the server.")
                    }
                case .failure(let e):
                    NSLog("Touch Jockey: couldn't upload %@: %@", rel, e.localizedDescription)
                    if !FileManager.default.fileExists(atPath: local.path) { self.pendingUploads.removeAll { $0 == rel } }
                    if let i = self.downloads.firstIndex(where: match) { self.downloads[i].stage = .uploadWaiting }
                    self.retryTimer?.invalidate()
                    self.retryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in self?.uploadPending() }
                }
            }
        }
    }

    /// Tries every waiting upload again.
    func uploadPending() {
        for rel in Set(pendingUploads) {
            let path = lib.remote?.localURL(for: rel).path
            let id = downloads.first { $0.path == path }?.id
            upload(rel, id: id)
        }
    }

    /// One rescan for a burst of arrivals.
    private func rescanSoon() {
        rescanTimer?.invalidate()
        rescanTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in self?.lib.rescan() }
    }

    // MARK: Already in the library?

    /// A track in the library with this artist and title, if any. Loose: case, accents,
    /// punctuation and "feat." credits don't count.
    func inLibrary(artist: String, title: String) -> LibraryTrack? {
        let t = Self.key(Self.cleanTitle(title, credits: true)), a = Self.key(artist.split(separator: ",").first.map(String.init) ?? artist)
        guard !t.isEmpty else { return nil }
        return lib.tracks.first { track in
            let tt = Self.key(Self.cleanTitle(track.title, credits: true))
            let ta = Self.key(track.artist)
            let fromName = Self.key(((track.path as NSString).lastPathComponent as NSString).deletingPathExtension)
            return (tt == t && (a.isEmpty || ta.contains(a) || a.contains(ta) && !ta.isEmpty))
                || fromName == a + t
        }
    }

    /// The artist and title a result should be named by. YouTube Music often answers with no artist
    /// ("Unknown") and "Artist - Title (Official Audio)" as the title; a SoundCloud upload often
    /// repeats its artist in the title.
    static func tidy(_ r: Client.SearchResult) -> Client.SearchResult {
        var r = r
        let unknown = r.artist.isEmpty || ["unknown", "unknown artist", "various artists"].contains(r.artist.lowercased())
        // An account name such as "markkendrick_1" is an uploader, not the artist.
        let uploader = r.artist.contains("_") || r.artist.rangeOfCharacter(from: .decimalDigits) != nil
            || (!r.artist.contains(" ") && r.artist == r.artist.lowercased())
        // A Mixcloud title names a mix ("Art in Motion - Mixtape #14"), not "Artist - Title".
        if r.source != .mixcloud, let dash = r.title.range(of: " - ") {
            let left = String(r.title[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            if unknown || uploader || key(left) == key(r.artist) {
                r.artist = left
                r.title = String(r.title[dash.upperBound...])
            }
        }
        r.title = NameCase.normalize(dropGenreTail(cleanTitle(r.title).trimmingCharacters(in: .whitespaces)))
        r.artist = NameCase.normalize(r.artist)
        return r
    }

    /// Words uploaders tack onto a title to be found: "You Knew Better DEEP HOUSE INDIE DANCE".
    static let genreWords: Set<String> = ["deep", "house", "tech", "techno", "melodic", "progressive", "indie", "dance",
        "dark", "pop", "blues", "original", "mix", "edm", "afro", "organic", "minimal", "electronic", "chill", "lofi",
        "dnb", "trance", "disco", "nu", "funky", "soulful", "vocal", "club", "edit", "extended"]

    /// Drops a run of two or more such words (or of all-capital words) from the end of a title,
    /// keeping at least one word.
    static func dropGenreTail(_ title: String) -> String {
        var words = title.split(separator: " ").map(String.init)
        var n = 0
        while n < words.count - 1 {
            let w = words[words.count - 1 - n]
            let bare = w.trimmingCharacters(in: .punctuationCharacters)
            let caps = bare.count >= 2 && bare == bare.uppercased() && bare.rangeOfCharacter(from: .letters) != nil
            guard genreWords.contains(bare.lowercased()) || caps else { break }
            n += 1
        }
        // Not when the whole title shouts: then the capitals are the title.
        let rest = words.dropLast(n).joined(separator: " ")
        guard n >= 2, rest.rangeOfCharacter(from: .lowercaseLetters) != nil else { return title }
        words.removeLast(n)
        return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -|·"))
    }

    /// Drops "(Official Video)", "[Lyrics]" and the like, and "feat." credits.
    static func cleanTitle(_ s: String, credits: Bool = false) -> String {
        var t = s
        for pattern in [#"\((official|lyric|lyrics|audio|video|visuali[sz]er|hd|hq)[^)]*\)"#, #"\[[^\]]*\]"#,
                        #"\s*"[^"]*"\s*$"#] + (credits ? [#"\(?\b(feat|ft)\.?\s[^()]*\)?"#] : []) {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t
    }

    static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    // MARK: Shazam

    func loadShazam() {
        shazamTask?.cancel()
        shazamLoading = true
        shazamError = nil
        let c = client
        shazamTask = Task {
            do {
                let status = try await c.spotifyStatus()
                await MainActor.run { self.spotify = status }
                guard status.connected else { await MainActor.run { self.shazamLoading = false }; return }
                let list = try await c.shazamPlaylist()
                let rows: [ShazamRow] = await MainActor.run {
                    list.tracks.map { t in
                        let old = self.shazam.first { $0.id == t.id }
                        var row = ShazamRow(track: t, inLibrary: self.inLibrary(artist: t.artists.first ?? "", title: t.title) != nil)
                        if let old { row.state = old.state; row.checked = old.checked; row.queued = old.queued }
                        return row
                    }
                }
                await MainActor.run { self.shazam = rows; self.shazamLoading = false }
                await matchMissing()
            } catch {
                await MainActor.run { self.shazamLoading = false; self.shazamError = error.localizedDescription }
            }
        }
    }

    /// Finds each missing track on YouTube Music, then SoundCloud, one at a time, newest first.
    private func matchMissing() async {
        let c = client
        let todo = await MainActor.run { self.shazam.filter { !$0.inLibrary && !$0.queued && { if case .pending = $0.state { return true }; return false }($0) }.map(\.track) }
        for t in todo {
            if Task.isCancelled { return }
            await MainActor.run { self.setRow(t.id) { $0.state = .matching } }
            var state: MatchState
            do {
                let yt = try await c.match(t, on: .youtube_music)
                var m = yt
                if (yt.best?.score ?? 0) < Self.checkScore, let sc = try? await c.match(t, on: .soundcloud),
                   (sc.best?.score ?? 0) > (yt.best?.score ?? 0) { m = sc }
                let others = (yt.candidates + (m.query == yt.query && m.best?.source == .soundcloud ? m.candidates : []))
                    .filter { $0.url != m.best?.url }.sorted { ($0.score ?? 0) > ($1.score ?? 0) }
                state = m.best.map { .matched($0, Array(others.prefix(6))) } ?? .weak(Array(others.prefix(6)))
            } catch {
                state = .failed(error.localizedDescription)
            }
            let found = state
            await MainActor.run {
                self.setRow(t.id) { row in
                    row.state = found
                    if case .matched(let best, _) = found { row.checked = (best.score ?? 0) >= Self.checkScore }
                }
            }
        }
    }

    func setRow(_ id: String, _ change: (inout ShazamRow) -> Void) {
        if let i = shazam.firstIndex(where: { $0.id == id }) { change(&shazam[i]) }
    }

    /// Uses another result for a Shazam track (from **Pick…**), and checks it.
    func pick(_ r: Client.SearchResult, for id: String) {
        setRow(id) { row in
            var others: [Client.SearchResult] = []
            switch row.state {
            case .matched(let b, let o): others = [b] + o
            case .weak(let o): others = o
            default: break
            }
            row.state = .matched(r, others.filter { $0.url != r.url })
            row.checked = true
        }
    }

    var checkedShazam: [ShazamRow] {
        shazam.filter { row in
            guard row.checked, !row.queued, case .matched = row.state else { return false }
            return true
        }
    }

    /// Downloads every checked Shazam track, named and tagged with Spotify's artist and title.
    func getChecked() {
        for row in checkedShazam {
            guard case .matched(let best, _) = row.state else { continue }
            get(best, artist: row.artist, title: row.track.title)
            setRow(row.id) { $0.queued = true; $0.checked = false }
        }
    }

    func connectSpotify() { NSWorkspace.shared.open(client.spotifyLoginURL) }
}
