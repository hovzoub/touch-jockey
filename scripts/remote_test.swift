// Remote library: listing parser, quoting, the audio cache's eviction choice, LibraryStore
// merging a remote listing, analysis keys that survive a file leaving this Mac, and (if the host
// answers) a live listing and fetch. Uses temporary folders; never writes the real caches.
// Run with scripts/remote_test.sh (builds first).
import Foundation
import TJCore

var failures = 0
func check(_ label: String, _ cond: Bool) {
    if !cond { failures += 1 }
    print("  \(cond ? "ok  " : "FAIL") \(label)")
}
let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent("tj-remote-\(UUID().uuidString)", isDirectory: true)
try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmp) }

print("RemoteSource")
let listing = "123\t1700000000.5\t1700000100.25\tA & B/Al (2006)/A & B - Al - 01 - It's.flac\0" +
              "9\t1.0\t2.0\tCafe\u{0301}/x.mp3\0bad record\0"
let parsed = RemoteSource.parseListing(Data(listing.utf8))
check("parses two records, skips a bad one", parsed.count == 2)
check("size, dates and path", parsed.first == RemoteSource.Entry(relativePath: "A & B/Al (2006)/A & B - Al - 01 - It's.flac",
      size: 123, modified: Date(timeIntervalSince1970: 1700000000.5), changed: Date(timeIntervalSince1970: 1700000100.25)))
check("paths are NFC", parsed.last?.relativePath.unicodeScalars.count == "Café/x.mp3".precomposedStringWithCanonicalMapping.unicodeScalars.count)
check("quotes a single quote", RemoteSource.quote("It's") == "'It'\\''s'")
let src = RemoteSource(host: "h", remoteRoot: "/srv/m", localRoot: tmp.appendingPathComponent("mirror"))
let nfd = src.localRoot.path + "/Cafe\u{0301}/x.mp3"
check("relative path of a mirror file, in NFC", src.relativePath(of: nfd) == "Café/x.mp3".precomposedStringWithCanonicalMapping)
check("no relative path outside the mirror", src.relativePath(of: "/Users/x/Music/y.mp3") == nil)

print("AudioCache")
let cache = AudioCache(url: tmp.appendingPathComponent("audio-cache.json"))
cache.touch("/old"); Thread.sleep(forTimeInterval: 0.01)
cache.touch("/mid"); Thread.sleep(forTimeInterval: 0.01)
cache.touch("/new")
cache.touch("/bg", background: true)
let items = [AudioCache.Item(path: "/old", size: 10, isCopy: true), AudioCache.Item(path: "/mid", size: 10, isCopy: true),
             AudioCache.Item(path: "/new", size: 10, isCopy: true), AudioCache.Item(path: "/bg", size: 10, isCopy: true),
             AudioCache.Item(path: "/mine", size: 50, isCopy: false)]
check("nothing goes when it fits", cache.evictions(of: items, cap: 100, pinned: []).isEmpty)
check("analysis-only first, then least recently used", cache.evictions(of: items, cap: 75, pinned: []).map(\.path) == ["/bg", "/old"])
check("pinned stays", cache.evictions(of: items, cap: 75, pinned: ["/bg"]).map(\.path) == ["/old", "/mid"])
check("a file only on this Mac never goes", !cache.evictions(of: items, cap: 0, pinned: []).map(\.path).contains("/mine"))
cache.touch("/bg")
check("a real use after analysis counts", cache.evictions(of: items, cap: 85, pinned: []).map(\.path) == ["/old"])
cache.save()
check("use dates survive a save", AudioCache(url: tmp.appendingPathComponent("audio-cache.json")).evictions(of: items, cap: 85, pinned: []).map(\.path) == ["/old"])
// Files fetched before use dates were kept count from when they arrived, not as the oldest of all.
let untracked = [AudioCache.Item(path: "/a-early", size: 10, isCopy: true, added: Date(timeIntervalSinceNow: -3600)),
                 AudioCache.Item(path: "/b-late", size: 10, isCopy: true, added: Date(timeIntervalSinceNow: -60)),
                 AudioCache.Item(path: "/c-unknown", size: 10, isCopy: true)]
check("no use date: arrival date, else oldest", cache.evictions(of: untracked, cap: 15, pinned: []).map(\.path) == ["/c-unknown", "/a-early"])
check("a recorded use outranks an arrival date", cache.evictions(of: untracked + [items[0]], cap: 35, pinned: []).map(\.path) == ["/c-unknown"])

print("LibraryStore with a remote source")
let root = tmp.appendingPathComponent("Music", isDirectory: true)
let mirror = root.appendingPathComponent("server", isDirectory: true)
let remote = RemoteSource(host: "h", remoteRoot: "/srv/m", localRoot: mirror)
try! fm.createDirectory(at: mirror.appendingPathComponent("Art/Alb"), withIntermediateDirectories: true)
// A local copy of a remote file (same size), a local file the server lacks, a remote-only file.
let copyURL = mirror.appendingPathComponent("Art/Alb/Art - Alb - 01 - Copy.mp3")
try! Data(count: 100).write(to: copyURL)
try! Data(count: 7).write(to: mirror.appendingPathComponent("Art/Alb/Art - Alb - 02 - Mine.mp3"))
let entries = [RemoteSource.Entry(relativePath: "Art/Alb/Art - Alb - 01 - Copy.mp3", size: 100, modified: Date(timeIntervalSince1970: 1), changed: Date(timeIntervalSince1970: 2)),
               RemoteSource.Entry(relativePath: "Art/Alb/Art - Alb - 03 - Far.mp3", size: 300, modified: Date(timeIntervalSince1970: 3), changed: Date(timeIntervalSince1970: 4))]
let storeURL = tmp.appendingPathComponent("library.json")
let store = LibraryStore(overridesURL: tmp.appendingPathComponent("genres.json"), cacheURL: storeURL)
var tracks = store.scan(root: root, remote: remote, listing: entries)
func t(_ name: String) -> LibraryTrack? { tracks.first { $0.path.hasSuffix(name) } }
check("three tracks", tracks.count == 3)
check("a same-size local file is a copy", t("Copy.mp3")?.onRemote == true && t("Copy.mp3")?.size == 100)
check("a file the server lacks is this Mac's own", t("Mine.mp3")?.onRemote != true)
check("a remote-only file is listed at its mirror path", t("Far.mp3")?.path == mirror.appendingPathComponent("Art/Alb/Art - Alb - 03 - Far.mp3").path)
check("named from its file name", t("Far.mp3")?.title == "Far" && t("Far.mp3")?.artist == "Art" && t("Far.mp3")?.album == "Alb")
check("added = the server's change date", t("Far.mp3")?.added == Date(timeIntervalSince1970: 4))
check("its analysis key is the server's size and date", t("Far.mp3")?.stamp == AnalysisCache.Stamp(size: 300, modified: Date(timeIntervalSince1970: 3)))
// Offline: the remote-only track stays, as last listed.
store.setBPM(128, confidence: 0.9, key: "8A", for: t("Far.mp3")!.path)
tracks = store.scan(root: root, remote: remote, listing: nil)
check("offline, remote tracks stay listed", t("Far.mp3")?.bpm == 128 && tracks.count == 3)
// The copy leaves this Mac (evicted): still listed, with its analysis key unchanged.
let copyStamp = t("Copy.mp3")?.stamp
try! fm.removeItem(at: copyURL)
tracks = store.scan(root: root, remote: remote, listing: entries)
check("an evicted copy is still listed", t("Copy.mp3") != nil && t("Copy.mp3")?.onRemote == true)
check("with the same analysis key", t("Copy.mp3")?.stamp == copyStamp)
// The server drops a file: a local copy becomes this Mac's own; a remote-only one goes.
try! Data(count: 100).write(to: copyURL)
tracks = store.scan(root: root, remote: remote, listing: [])
check("a dropped file stays as this Mac's own", t("Copy.mp3")?.onRemote == false)
check("a dropped remote-only file goes", t("Far.mp3") == nil)

print("Deleting a track from the library")
do {
    let dRoot = tmp.appendingPathComponent("DelMusic", isDirectory: true)
    let dMirror = dRoot.appendingPathComponent("server", isDirectory: true)
    let dRemote = RemoteSource(host: "h", remoteRoot: "/srv/m", localRoot: dMirror)
    try! fm.createDirectory(at: dMirror.appendingPathComponent("A/B"), withIntermediateDirectories: true)
    let goneURL = dMirror.appendingPathComponent("A/B/A - B - 01 - Gone.mp3")
    try! Data(count: 50).write(to: goneURL)
    let keep = RemoteSource.Entry(relativePath: "A/B/A - B - 02 - Keep.mp3", size: 60, modified: Date(timeIntervalSince1970: 1), changed: Date(timeIntervalSince1970: 1))
    let gone = RemoteSource.Entry(relativePath: "A/B/A - B - 01 - Gone.mp3", size: 50, modified: Date(timeIntervalSince1970: 1), changed: Date(timeIntervalSince1970: 1))
    let detailsURL = tmp.appendingPathComponent("del-details.json"), genresURL = tmp.appendingPathComponent("del-genres.json")
    let removedURL = tmp.appendingPathComponent("del-removed.json")
    let s = LibraryStore(overridesURL: genresURL, detailsURL: detailsURL, cacheURL: tmp.appendingPathComponent("del-lib.json"), removedURL: removedURL)
    var list = s.scan(root: dRoot, remote: dRemote, listing: [keep, gone])
    // As the scan found it (/private/var, not /var).
    let path = list.first { $0.path.hasSuffix("Gone.mp3") }!.path
    s.setDetails(DetailOverrides.Details(title: "Edited", artist: nil, album: nil), for: path)
    s.setGenre("House", for: path)
    check("two tracks before", list.count == 2 && s.track(at: path)?.title == "Edited")
    try! fm.removeItem(at: goneURL)
    s.remove(path: path, hide: true)
    check("gone from the store", s.track(at: path) == nil && s.tracks.count == 1)
    check("its edited details and genre are dropped", DetailOverrides.load(from: detailsURL).details(for: path) == nil
          && GenreOverrides.load(from: genresURL).genre(for: path) == nil)
    list = s.scan(root: dRoot, remote: dRemote, listing: [keep, gone])
    check("a listing that still has it doesn't bring it back", list.count == 1 && !list.contains { $0.path == path })
    let reopened = LibraryStore(overridesURL: genresURL, detailsURL: detailsURL, cacheURL: tmp.appendingPathComponent("del-lib.json"), removedURL: removedURL)
    list = reopened.scan(root: dRoot, remote: dRemote, listing: [keep, gone])
    check("nor after a relaunch", list.count == 1)
    var newer = gone; newer.size = 51
    list = reopened.scan(root: dRoot, remote: dRemote, listing: [keep, newer])
    check("a new file of another size there shows again", list.contains { $0.path.hasSuffix("Gone.mp3") })
    // Crates and tags forget it.
    var c = Crates()
    let id = c.makeCrate(named: "Set")!
    c.add(path, to: id); c.add("/other.mp3", to: id); c.tag(path, "Peak")
    c.forget(path)
    check("crates and tags forget it", c.crate(id)?.paths == ["/other.mp3"] && c.tags(of: path).isEmpty)
    // The server delete refuses paths outside its folder (no network needed to refuse).
    func refuses(_ rel: String) -> Bool { (try? dRemote.delete(rel)) == nil }
    check("server delete refuses ../ and absolute paths", refuses("../etc/x.mp3") && refuses("/etc/x.mp3") && refuses(""))
}

print("Real library: analysis keys by stamp match the file's own")
let real = LibraryStore(cacheURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("TouchJockey/library-v2.json"))
var matched = 0, total = 0
for tr in real.tracks where fm.fileExists(atPath: tr.path) && AnalysisCache.has(tr.url) {
    let size = (try? fm.attributesOfItem(atPath: tr.path)[.size] as? Int) ?? -1
    total += 1
    if AnalysisCache.has(tr.url, stamp: AnalysisCache.Stamp(size: size, modified: tr.modified)) { matched += 1 }
}
print("  \(matched) of \(total) analysed local tracks found by stamp")
check("every analysed track is found by its library stamp", total > 0 && matched == total)

let host = ProcessInfo.processInfo.environment["TJ_REMOTE_HOST"] ?? "serenity-remote"
let remoteRoot = ProcessInfo.processInfo.environment["TJ_REMOTE_ROOT"] ?? "/srv/serenity/media/music"
print("Live: \(host)")
let live = RemoteSource(host: host, remoteRoot: remoteRoot, localRoot: tmp.appendingPathComponent("live"))
if live.reachable() {
    let started = Date()
    let list = try! live.list()
    print(String(format: "  listed %d files in %.1fs", list.count, Date().timeIntervalSince(started)))
    check("lists the music", list.count > 100)
    check("no hidden files", !list.contains { $0.relativePath.split(separator: "/").contains { $0.hasPrefix(".") } })
    if let small = list.filter({ $0.relativePath.contains("'") || $0.relativePath.contains("&") }).min(by: { $0.size < $1.size }) ?? list.min(by: { $0.size < $1.size }) {
        let dest = live.localURL(for: small.relativePath)
        let t0 = Date()
        var lastProgress = 0.0
        do {
            try live.fetch(small.relativePath, size: small.size, to: dest, modified: small.modified) { lastProgress = $0 }
            let dt = Date().timeIntervalSince(t0)
            print(String(format: "  fetched %@ (%.1f MB) in %.1fs", small.relativePath, Double(small.size) / 1e6, dt))
            let attrs = try fm.attributesOfItem(atPath: dest.path)
            check("fetched file has the remote size", attrs[.size] as? Int == small.size)
            check("and the remote date (to the ms)", abs((attrs[.modificationDate] as! Date).timeIntervalSince(small.modified)) < 0.001)
            check("progress reached 100%", lastProgress == 1)
            check("no partial file left", (try fm.contentsOfDirectory(atPath: dest.deletingLastPathComponent().path)).allSatisfy { !$0.hasSuffix(".part") })
        } catch { check("fetch: \(error.localizedDescription)", false) }
        do {
            try live.fetch(small.relativePath + ".missing", size: 1, to: tmp.appendingPathComponent("missing.mp3"), modified: nil)
            check("a missing file fails", false)
        } catch { check("a missing file fails (\(error.localizedDescription.prefix(60)))", true) }
    }
    // Delete: a throwaway hidden file of our own at the top of the folder (the listing skips
    // hidden files), never a real song.
    let junk = tmp.appendingPathComponent("junk.mp3")
    try! Data(count: 16).write(to: junk)
    let junkRel = ".tj-delete-test-\(UUID().uuidString.prefix(8)).mp3"
    do {
        try live.upload(junk, to: junkRel)
        try live.fetch(junkRel, size: 16, to: tmp.appendingPathComponent("junk-back.mp3"), modified: nil)
        try live.delete(junkRel)
        let back = (try? live.fetch(junkRel, size: 16, to: tmp.appendingPathComponent("junk-again.mp3"), modified: nil)) != nil
        check("deletes a file on the server", !back)
        check("deleting it again is fine (already gone)", (try? live.delete(junkRel)) != nil)
    } catch { check("delete: \(error.localizedDescription)", false); try? live.delete(junkRel) }
} else {
    print("  skipped: \(host) can't be reached")
}
let bad = RemoteSource(host: "tj-no-such-host.invalid", remoteRoot: "/", localRoot: tmp)
check("an unknown host isn't reachable", !bad.reachable())

print(failures == 0 ? "All passed." : "\(failures) FAILED.")
exit(failures == 0 ? 0 : 1)
