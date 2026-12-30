import Foundation

/// A client of the HotRip engine: the song downloader that runs in a Docker container and answers
/// HTTP on 127.0.0.1:4820. It searches SoundCloud, YouTube Music and Mixcloud, downloads one track at a time
/// as FLAC or MP3 320k into its library folder, and reads a Spotify playlist (Shazam's) to work from.
/// Progress comes over server-sent events.
struct HotRipClient {
    var base: URL
    var native: NativeSongs? = nil

    func label(_ source: Source) -> String { native != nil && source == .youtube_music ? "YouTube" : source.label }

    static let defaultURL = "http://127.0.0.1:4820"

    // MARK: Types (the engine's JSON)

    enum Source: String, Codable, CaseIterable { case youtube_music, soundcloud, mixcloud
        var label: String {
            switch self { case .youtube_music: return "YT Music"; case .soundcloud: return "SoundCloud"; case .mixcloud: return "Mixcloud" }
        }
    }
    enum Format: String, Codable, CaseIterable { case flac, mp3, m4a
        var label: String { self == .m4a ? "M4A" : self == .flac ? "FLAC" : "MP3 320k" }
    }
    enum Phase: String, Codable { case queued, downloading, postprocessing, done, error, canceled }

    struct SearchResult: Codable, Hashable, Identifiable {
        var source: Source
        var url: String
        var title: String
        var artist: String
        var durationSec: Double?
        var thumbnailUrl: String?
        /// Only on a Spotify match: 0 to about 1.25.
        var score: Double?
        var id: String { url }
    }

    struct EngineError: Codable { var code: String; var message: String }
    struct ErrorEnvelope: Codable { var error: EngineError }

    struct DownloadResult: Codable { var path: String; var format: Format; var title: String; var artist: String }

    /// One server-sent event, or one job from `GET /downloads`.
    struct JobEvent: Codable {
        var jobId: String
        var phase: Phase
        var percent: Double?
        var etaSec: Double?
        var result: DownloadResult?
        var error: EngineError?
    }

    struct SpotifyStatus: Codable { var configured: Bool; var connected: Bool; var redirectUri: String }

    struct SpotifyTrack: Codable, Hashable, Identifiable {
        var id: String
        var title: String
        var artists: [String]
        var album: String?
        var durationSec: Double?
        var addedAt: String?
        var spotifyUrl: String?
        var artworkUrl: String?
    }

    struct Playlist: Codable {
        struct Info: Codable { var name: String? }
        var playlist: Info?
        var tracks: [SpotifyTrack]
    }

    struct Match: Codable { var query: String; var best: SearchResult?; var candidates: [SearchResult] }

    struct Failure: LocalizedError {
        var code: String
        var message: String
        var errorDescription: String? { message }
    }

    // MARK: Calls

    func health() async -> Bool {
        guard let (_, r) = try? await session.data(from: base.appendingPathComponent("health")) else { return false }
        return (r as? HTTPURLResponse)?.statusCode == 200
    }

    func search(_ source: Source, _ query: String, limit: Int = 10) async throws -> [SearchResult] {
        if let native { return try await native.search(source, query, limit: limit) }
        return try await post("search", ["source": source.rawValue, "query": query, "limit": limit])
    }

    private struct PreviewStream: Codable { var streamUrl: String }

    /// A short-lived URL to stream a search result from (HLS or AAC), to listen before getting it.
    func preview(_ source: Source, url: String) async throws -> URL {
        if let native { return try await native.preview(source, url: url) }
        let p: PreviewStream = try await post("preview", ["source": source.rawValue, "url": url])
        guard let u = URL(string: p.streamUrl) else { throw URLError(.badURL) }
        return u
    }

    /// Queues a download and returns its job id. Artist and title name and tag the file.
    /// Without them, the engine reads them from the source.
    func download(_ source: Source, url: String, format: Format, artist: String?, title: String?) async throws -> String {
        struct R: Codable { var jobId: String }
        var body: [String: Any] = ["source": source.rawValue, "url": url, "format": format.rawValue]
        if let artist, let title { body["artist"] = artist; body["title"] = title }
        let r: R = try await post("downloads", body)
        return r.jobId
    }

    func cancel(_ jobId: String) async {
        var req = URLRequest(url: base.appendingPathComponent("downloads").appendingPathComponent(jobId))
        req.httpMethod = "DELETE"
        _ = try? await session.data(for: req)
    }

    func jobs() async throws -> [JobEvent] { try await get("downloads") }

    /// Every job's events, until the connection drops (then it returns).
    func events(_ handle: @escaping (JobEvent) -> Void) async throws {
        var req = URLRequest(url: base.appendingPathComponent("downloads/events"))
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 24 * 3600
        let (bytes, _) = try await streaming.bytes(for: req)
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if let e = try? JSONDecoder().decode(JobEvent.self, from: Data(json.utf8)) { handle(e) }
        }
    }

    func qualityTier() async -> String? {
        struct R: Codable { var qualityTier: String }
        return (try? await post("auth/test", [:]) as R)?.qualityTier
    }

    func spotifyStatus() async throws -> SpotifyStatus { try await get("spotify/status") }

    func shazamPlaylist() async throws -> Playlist { try await get("spotify/playlist") }

    func match(_ track: SpotifyTrack, on source: Source) async throws -> Match {
        let t = try JSONSerialization.jsonObject(with: JSONEncoder().encode(track))
        return try await post("spotify/match", ["track": t, "source": source.rawValue])
    }

    var spotifyLoginURL: URL { base.appendingPathComponent("spotify/login") }

    // MARK: Plumbing

    private var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 90
        return URLSession(configuration: c)
    }
    private var streaming: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 24 * 3600
        return URLSession(configuration: c)
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try decode(try await session.data(from: base.appendingPathComponent(path)))
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any]) async throws -> T {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try decode(try await session.data(for: req))
    }

    private func decode<T: Decodable>(_ reply: (Data, URLResponse)) throws -> T {
        let (data, r) = reply
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
            throw Failure(code: e?.error.code ?? "unknown", message: e?.error.message ?? "HotRip answered \(status)")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
