import AVFoundation
import Foundation
import TJCore

/// No connection to the user's library, devices, servers or app preferences.
final class LibraryModel {
    let root: URL
    let remote: RemoteSource? = nil
    var tracks: [LibraryTrack] = []
    init(_ root: URL) { self.root = root }
    func track(at path: String) -> LibraryTrack? { tracks.first { $0.path == path } }
    func rescan() {
        let store = LibraryStore(cacheURL: root.appendingPathComponent(".cache"))
        tracks = store.scan(root: root)
    }
}

@main struct TestSongs {
    static func check(_ ok: Bool, _ message: String) {
        guard ok else { fatalError("Failed: " + message) }
        print("PASS", message)
    }

    @MainActor static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<180 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        fatalError("Timed out")
    }

    static func fixture(_ file: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
                                        AVSampleRateKey: 44100, AVEncoderBitRateKey: 128000]
        let audio = try AVAudioFile(forWriting: file, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 88200)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<88200 {
            for c in 0..<2 { buffer.floatChannelData![c][i] = 0.1 * sin(Float(i) * 0.03) }
        }
        try audio.write(from: buffer)
    }

    @MainActor static func main() async throws {
        let tmp = URL(fileURLWithPath: CommandLine.arguments[1])
        let fm = FileManager.default
        let lib = LibraryModel(tmp.appendingPathComponent("Music"))
        let sc = "https://soundcloud.com/artist/song"
        let yt = "https://www.youtube.com/watch?v=abcdefghijk"
        check(NativeSongs.track(yt, on: .youtube_music) && NativeSongs.track(sc, on: .soundcloud), "individual track URLs")
        for link in ["https://evilsoundcloud.com/a/b", "https://user@soundcloud.com/a/b", "file:///tmp/song",
                     "http://soundcloud.com/a/b", "https://youtube.com/playlist?list=abc", "https://soundcloud.com/a/sets/test"] {
            check(!NativeSongs.track(link, on: .soundcloud) && !NativeSongs.track(link, on: .youtube_music), "reject " + link)
        }
        let name = NativeSongs.filename(artist: "../", title: "🎧:" + String(repeating: "a", count: 500))
        check(!name.contains("/") && !name.contains(":") && name.utf8.count < 230, "safe short name")
        let audio = tmp.appendingPathComponent("source.m4a")
        try fixture(audio)
        try fm.createDirectory(at: lib.root, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: lib.root.appendingPathComponent("outside"), withDestinationURL: tmp)
        for folder in ["../escape", "outside", "safe/../../escape"] {
            check((try? NativeSongs.place(audio, under: lib.root, folder: folder, name: name)) == nil, "refuse " + folder)
        }
        let remote = RemoteSource(host: "unused.invalid", remoteRoot: "/unused", localRoot: tmp)
        check((try? remote.upload(audio, to: "../escape")) == nil, "reject remote traversal")
        let tool = tmp.appendingPathComponent("yt-dlp")
        let fake = #"""
        #!/bin/sh
        for arg in "$@"; do last="$arg"; done
        case "$last" in
          *:stale) sleep 12 ;;
          scsearch*:partial) sleep 1; exit 1 ;;
          *badhost) echo "https://fakegooglevideo.com/stream"; exit 0 ;;
          *preview) echo "https://playback.media-streaming.soundcloud.cloud/stream"; exit 0 ;;
        esac
        case "$last" in
          ytsearch*) echo '{"webpage_url":"https://www.youtube.com/watch?v=abcdefghijk","title":"YouTube","uploader":"Test"}' ;;
          scsearch*) echo '{"webpage_url":"https://soundcloud.com/artist/song","title":"SoundCloud","uploader":"Test"}' ;;
          *slow) sleep 15 ;;
          *fail) echo "DRM" >&2; exit 1 ;;
          *) echo '{"title":"Original","uploader":"Original artist"}'
             cp "$(dirname "$0")/source.m4a" .input.m4a ;;
        esac
        """#
        try fake.write(to: tool, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        try fm.copyItem(at: tool, to: tmp.appendingPathComponent(NativeSongs.runtime))
        let gs = GetSongsModel(library: lib, tools: NativeSongs(helpers: tmp))
        gs.toggle()
        check(gs.engineUp == true && gs.builtIn && gs.outputFormat == .m4a, "no Docker startup")
        let preview = try await gs.client.preview(.soundcloud, url: sc + "preview")
        check(preview.scheme == "https", "SoundCloud streaming host")
        let bad = try? await gs.client.preview(.soundcloud, url: sc + "badhost")
        check(bad == nil, "reject unrelated preview host")
        gs.query = "stale"
        gs.search()
        try await Task.sleep(nanoseconds: 250_000_000)
        gs.query = "partial"
        gs.search()
        try await wait { !gs.results.isEmpty }
        check(gs.searching && gs.results.first?.source == .youtube_music, "early preview while other source is pending")
        try await wait { !gs.searching }
        check(gs.results.count == 1 && gs.searchError?.contains("SoundCloud") == true, "partial failure preserves results")
        gs.query = "song"
        gs.search()
        try await wait { !gs.searching }
        check(Set(gs.results.map(\.source)) == [.soundcloud, .youtube_music], "both sources in results")
        gs.link = sc + "slow"; gs.getLink()
        gs.link = sc + "fail"; gs.getLink()
        gs.link = sc; gs.getLink()
        gs.link = sc; gs.getLink()
        gs.get(gs.results.first { $0.source == .youtube_music }!, artist: "DJ", title: "Test")
        check(gs.downloads.count == 4 && gs.downloads[1].stage == .waiting, "queue and duplicate suppression")
        gs.cancel(gs.downloads[2])
        try await Task.sleep(nanoseconds: 250_000_000)
        gs.cancel(gs.downloads[0])
        try await wait { gs.downloads.allSatisfy { !$0.active } }
        check(gs.downloads[0].stage == .canceled && gs.downloads[2].stage == .canceled, "cancel active and waiting imports")
        if case .failed(let message) = gs.downloads[1].stage { check(message.contains("protected"), "protected track skipped") }
        else { fatalError("Expected error") }
        check(gs.downloads[3].stage == .done, "queue recovers and saves to library")
        lib.rescan()
        check(lib.tracks.count == 1 && lib.tracks.first?.title == "Test" && lib.tracks.first?.artist == "DJ", "library reads edited tags")
        let path = URL(fileURLWithPath: gs.downloads[3].path!)
        let original = try Data(contentsOf: path)
        check(try AVAudioFile(forReading: path).length >= 87000, "decodable M4A")
        check((try? NativeSongs.place(audio, under: lib.root, folder: "HotRip", name: path.lastPathComponent)) == nil, "duplicate refused")
        check(try Data(contentsOf: path) == original, "existing file intact")
        gs.link = sc; gs.getLink()
        try await wait { gs.downloads.last?.active == false }
        check(gs.downloads.last?.title == "Original" && gs.downloads.last?.stage == .done, "link metadata")
        check(try !fm.contentsOfDirectory(atPath: tmp.path).contains { $0.hasPrefix("tj-song-") }, "temporary files cleaned up")
        if CommandLine.arguments.contains("--live") {
            let helpers = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/TouchJockey.app/Contents/Helpers")
            let n = NativeSongs(helpers: helpers)
            for s in [HotRipClient.Source.soundcloud, .youtube_music] {
                let results = try await n.search(s, "Creative Commons music", limit: 2)
                check(!results.isEmpty, "\(s) public search")
                // Public CC examples by Unwritten Stories and the Blender Foundation. No playback or library scan.
                let url = s == .soundcloud ? "https://soundcloud.com/unwritten-stories/overthinking-creative-commons-free-happy-electronic-music" : "https://www.youtube.com/watch?v=aqz-KE-bpKQ"
                let stream = try await n.preview(s, url: url)
                check(try await AVURLAsset(url: stream).load(.isPlayable), "\(s) preview asset")
                let song = try await n.fetch(s, url: url, artist: "Test", title: "Test") { _ in }
                defer { song.discard() }
                let decoded = try AVAudioFile(forReading: song.file)
                let pcm = AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 4096)!
                try decoded.read(into: pcm)
                check(pcm.frameLength == 4096, "\(s) import and decode")
            }
        }
        UserDefaults.standard.set(true, forKey: GetSongsModel.externalKey)
        let old = GetSongsModel(library: lib)
        check(!old.builtIn && old.outputFormat == .flac && gs.builtIn, "external mode applies on restart only")
        UserDefaults.standard.removeObject(forKey: GetSongsModel.externalKey)
    }
}
