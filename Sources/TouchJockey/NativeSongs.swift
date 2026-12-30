import AVFoundation
import Foundation

/// Get songs without a server. Only a user-initiated request starts a helper.
/// All work files belong to one request and stay outside the library.
struct NativeSongs {
    typealias Client = HotRipClient
    typealias Progress = @MainActor (Double?) -> Void
    let helpers: URL
    static let bundled = NativeSongs(helpers: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers"))
    #if arch(arm64)
    static let runtime = "deno-arm64"
    #else
    static let runtime = "deno-x86_64"
    #endif

    var available: Bool {
        ["yt-dlp", Self.runtime].allSatisfy { FileManager.default.isExecutableFile(atPath: helpers.appendingPathComponent($0).path) }
    }

    static func source(of link: String) -> Client.Source? {
        guard let u = URL(string: link), u.scheme?.lowercased() == "https",
              u.user == nil, u.password == nil, u.port == nil, let h = u.host?.lowercased() else { return nil }
        func domain(_ d: String) -> Bool { h == d || h.hasSuffix("." + d) }
        if domain("youtube.com") || h == "youtu.be" { return .youtube_music }
        if domain("soundcloud.com") { return .soundcloud }
        if domain("mixcloud.com") { return .mixcloud }
        return nil
    }

    /// Keep pasted channels, playlists, private links and redirect pages out of single-track jobs.
    static func track(_ link: String, on source: Client.Source) -> Bool {
        guard Self.source(of: link) == source, let u = URLComponents(string: link),
              let host = u.host?.lowercased() else { return false }
        let parts = u.path.split(separator: "/")
        switch source {
        case .youtube_music:
            var id: String?
            if host == "youtu.be", parts.count == 1 { id = String(parts[0]) }
            else if ["youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com"].contains(host) {
                if u.path == "/watch" { id = u.queryItems?.first { $0.name == "v" }?.value }
                else if parts.count == 2, parts[0] == "shorts" { id = String(parts[1]) }
            }
            return id?.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
        case .soundcloud:
            return ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"].contains(host)
                && parts.count == 2 && !parts.contains(".") && !parts.contains("..")
        case .mixcloud: return false
        }
    }

    private static func failure(_ message: String) -> Client.Failure {
        Client.Failure(code: "builtin", message: message)
    }

    private struct Item: Decodable {
        var webpage_url: String?
        var title: String
        var artist: String?
        var uploader: String?
        var duration: Double?
        var thumbnail: String?
        var live_status: String?
        enum CodingKeys: String, CodingKey {
            case webpage_url, title, artist, uploader, duration, live_status
            case thumbnail = "thumbnails.-1.url"
        }
        var credit: String { artist ?? uploader ?? "" }
    }
    private static let fields = "%(.{webpage_url,title,artist,uploader,duration,thumbnails.-1.url,live_status})j"
    private static let audio = ["--format", "bestaudio[ext=m4a]", "--match-filter", "!is_live & !is_upcoming"]
    private func workspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tj-song-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return dir
    }

    func search(_ source: Client.Source, _ query: String, limit: Int) async throws -> [Client.SearchResult] {
        guard source != .mixcloud, limit > 0 else { return [] }
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefix = source == .soundcloud ? "scsearch" : "ytsearch"
        let count = min(limit, 20)
        let data = try await run(["--flat-playlist", "--print", Self.fields, "--",
                                  "\(prefix)\(count):\(query.prefix(300))"], in: dir)
        var seen = Set<String>()
        return data.split(separator: 10).prefix(count).compactMap { row in
            guard let item = try? JSONDecoder().decode(Item.self, from: row),
                  let page = item.webpage_url, Self.track(page, on: source), seen.insert(page).inserted,
                  !item.title.isEmpty, item.live_status != "is_live", item.live_status != "is_upcoming" else { return nil }
            let thumbnail = item.thumbnail.flatMap { $0.hasPrefix("https://") ? $0 : nil }
            let duration = item.duration.flatMap { (0...86400).contains($0) ? $0 : nil }
            return Client.SearchResult(source: source, url: page, title: item.title, artist: item.credit,
                                       durationSec: duration, thumbnailUrl: thumbnail)
        }
    }

    func preview(_ source: Client.Source, url: String) async throws -> URL {
        guard Self.track(url, on: source) else { throw Self.failure("Choose one public track.") }
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try await run(Self.audio + ["--get-url", "--", url], in: dir)
        guard let stream = URL(string: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              stream.scheme == "https", stream.user == nil, let host = stream.host,
              ["googlevideo.com", "sndcdn.com", "soundcloud.com", "media-streaming.soundcloud.cloud"].contains(where: { host.hasSuffix("." + $0) }) else {
            throw Self.failure("No playable preview for this track.")
        }
        return stream
    }

    struct Import {
        let file: URL
        let result: Client.DownloadResult
        func discard() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    static func filename(artist: String, title: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let name = [artist, title].filter { !$0.isEmpty }.joined(separator: " - ")
            .components(separatedBy: unsafe).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var base = String(name.prefix(180))
        while base.utf8.count > 210 { base.removeLast() }
        return (base.isEmpty ? "Track" : base) + ".m4a"
    }

    func fetch(_ source: Client.Source, url: String, artist: String, title: String,
               progress: @escaping Progress) async throws -> Import {
        guard Self.track(url, on: source) else { throw Self.failure("Choose one public track.") }
        let dir = try workspace()
        do {
            let args = Self.audio + ["--no-simulate", "--abort-on-unavailable-fragments", "--fixup", "never",
                "--max-filesize", "512M", "--output", ".input.m4a", "--print", "before_dl:" + Self.fields,
                "--progress", "--newline", "--progress-template", "download:%(progress._percent_str)s", "--", url]
            let data = try await run(args, in: dir, progress: progress)
            try Task.checkCancellation()
            guard let row = data.split(separator: 10).first(where: { $0.first == 123 }),
                  let item = try? JSONDecoder().decode(Item.self, from: row) else {
                throw Self.failure("No audio available for this track.")
            }
            let a = title.isEmpty ? item.credit : artist
            let t = title.isEmpty ? item.title : title
            let file = dir.appendingPathComponent(Self.filename(artist: a, title: t))
            await progress(nil)
            try await Self.tag(dir.appendingPathComponent(".input.m4a"), to: file, artist: a, title: t)
            try Task.checkCancellation()
            return Import(file: file, result: .init(path: file.lastPathComponent, format: .m4a, title: t, artist: a))
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// Reject unsafe subfolders and use a non-replacing move for both engines.
    static func place(_ source: URL, under root: URL, folder: String, name: String) throws {
        let fm = FileManager.default
        let parts = folder.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(".."), !parts.contains("."), !parts.contains(""),
              name == (name as NSString).lastPathComponent, !name.hasPrefix("."),
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw failure("Check the new songs folder in Settings.")
        }
        var dir = root
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for part in parts {
            dir = dir.appendingPathComponent(String(part), isDirectory: true)
            if !fm.fileExists(atPath: dir.path) { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
            guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw failure("Choose a folder inside your library.")
            }
        }
        let dest = dir.appendingPathComponent(name)
        guard !fm.fileExists(atPath: dest.path) else { throw failure("Already in the library. Change the title to save a copy.") }
        try fm.moveItem(at: source, to: dest)
    }

    // Copy the AAC packets and add iTunes-compatible tags without another lossy encode.
    static func tag(_ input: URL, to output: URL, artist: String, title: String) async throws {
        let asset = AVURLAsset(url: input)
        guard try await asset.loadTracks(withMediaType: .audio).count == 1,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw failure("The source didn't return playable audio.")
        }
        func tag(_ key: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = key
            item.value = value as NSString
            return item
        }
        session.metadata = [tag(.commonIdentifierArtist, artist), tag(.commonIdentifierTitle, title)]
        if #available(macOS 15, *) {
            try await session.export(to: output, as: .m4a)
        } else {
            session.outputURL = output
            session.outputFileType = .m4a
            await session.export()
            guard session.status == .completed else { throw session.error ?? failure("Couldn't save this audio.") }
        }
        let audio = try AVAudioFile(forReading: output)
        guard audio.length > 0 else { throw failure("The track is empty.") }
    }

    // File-backed output avoids pipe back pressure. Poll from a nonisolated async task so a
    // canceled search or dismissed preview can stop the process without blocking the mixer.
    private func run(_ args: [String], in dir: URL, progress: Progress? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard available else { throw Self.failure("This build is missing the Get songs tools.") }
        let p = Process()
        p.currentDirectoryURL = dir
        p.executableURL = helpers.appendingPathComponent("yt-dlp")
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "DENO_DIR": dir.path, "NO_COLOR": "1",
                         "DENO_NO_UPDATE_CHECK": "1", "TMPDIR": dir.path, "LANG": "en_US.UTF-8"]
        p.arguments = ["--ignore-config", "--no-plugin-dirs", "--no-cache-dir", "--no-playlist",
                       "--js-runtimes", "deno:" + helpers.appendingPathComponent(Self.runtime).path,
                       "--no-warnings", "--socket-timeout", "12", "--retries", "1", "--extractor-retries", "1",
                       "--fragment-retries", "1", "--color", "never"] + args
        p.standardInput = FileHandle.nullDevice
        func handle(_ name: String) throws -> FileHandle {
            let file = dir.appendingPathComponent(name)
            try Data().write(to: file)
            return try FileHandle(forWritingTo: file)
        }
        let stdout = try handle("out"), stderr = try handle("err")
        defer { try? stdout.close(); try? stderr.close() }
        p.standardOutput = stdout
        p.standardError = stderr
        let out = dir.appendingPathComponent("out")
        let reader = try FileHandle(forReadingFrom: out)
        defer { try? reader.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(progress == nil ? 55 : 600))
        try p.run()
        do {
            while p.isRunning {
                try await Task.sleep(nanoseconds: 200_000_000)
                guard ContinuousClock.now < deadline else { throw Self.failure("The source timed out. Try again.") }
                if let progress, let chunk = try reader.read(upToCount: 65536),
                   let line = String(decoding: chunk, as: UTF8.self).split(separator: "\n").last,
                   line.hasSuffix("%"), let value = Double(line.dropLast().trimmingCharacters(in: .whitespaces)),
                   (0...100).contains(value) { await progress(value) }
            }
        } catch {
            if p.isRunning {
                // Process normally creates its own group, including the helper's workers.
                let pid = p.processIdentifier
                let target = getpgid(pid) == pid ? -pid : pid
                kill(target, SIGTERM)
                await Task.detached {
                    for _ in 0..<10 where p.isRunning { try? await Task.sleep(nanoseconds: 50_000_000) }
                    if p.isRunning { kill(target, SIGKILL) }
                    p.waitUntilExit()
                }.value
            }
            throw error
        }
        try Task.checkCancellation()
        if p.terminationStatus != 0 {
            let reason = (try? String(contentsOf: dir.appendingPathComponent("err"), encoding: .utf8))?.lowercased() ?? ""
            if reason.contains("drm") { throw Self.failure("This track is protected.") }
            if reason.contains("sign in") || reason.contains("login") { throw Self.failure("The source requires sign-in.") }
            if reason.contains("timed out") || reason.contains("resolve") { throw Self.failure("Check your connection and try again.") }
            if reason.contains("format is not available") { throw Self.failure("No compatible M4A audio. Try another result.") }
            throw Self.failure("The source couldn't complete the request. Try again or pick another track.")
        }
        return try Data(contentsOf: out)
    }
}
