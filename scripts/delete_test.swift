// Checks deleting a track on the music server: Lidarr lookup, delete, and a deck playing on
// after its file is gone. Uses a throwaway file in a test folder on the server; only looks
// (a dry run) at one real Lidarr-managed track. Needs `serenity-remote` reachable.
import Foundation
import AVFoundation
import TJCore

var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)"); if !ok { failures += 1 } }

let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent("tj-delete-test-\(UUID().uuidString.prefix(6))")
try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
let remote = RemoteSource(host: "serenity-remote", remoteRoot: "/srv/serenity/media/music", localRoot: tmp)

// A throwaway audio file: one second of silence.
let local = tmp.appendingPathComponent("_tj-delete-test/Throwaway - Delete me.wav")
try fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
do {
    let f = try AVAudioFile(forWriting: local, settings: fmt.settings)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44_100)!; buf.frameLength = 44_100
    try f.write(from: buf)
}
let rel = "_tj-delete-test/Throwaway - Delete me.wav"

try remote.upload(local, to: rel)
check(try remote.list().contains { $0.relativePath == rel }, "uploaded throwaway is listed on the server")
check(try remote.forgetInLidarr(rel) == .notManaged, "Lidarr doesn't manage the throwaway")
try remote.delete(rel)
check(!(try remote.list().contains { $0.relativePath == rel }), "throwaway is gone from the server")
try remote.delete(rel)   // already gone counts as deleted
check(true, "deleting it again is fine")
_ = try? remote.forgetInLidarr("../etc/passwd", dryRun: true)
do { try remote.delete("../x"); check(false, "refuses a path outside the music folder") }
catch { check(true, "refuses a path outside the music folder") }

let real = "John Summit/La danza (2022)/John Summit - La danza - 01 - La danza.mp3"
let outcome = try remote.forgetInLidarr(real, dryRun: true)
check(outcome == .wouldUnmonitor(album: "La danza"), "dry run finds a Lidarr track's album (\(outcome))")

// A deck holds its file open: deleting the file mustn't stop it reading.
let f = try AVAudioFile(forReading: local)
try fm.removeItem(at: local)
let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)!
f.framePosition = 20_000
try f.read(into: buf)
check(buf.frameLength == 4096 && !fm.fileExists(atPath: local.path), "an open file still reads after it's deleted")

try? fm.removeItem(at: tmp)
// The empty test folder on the server.
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
p.arguments = ["-T", "-o", "BatchMode=yes", "serenity-remote", "rmdir /srv/serenity/media/music/_tj-delete-test"]
try p.run(); p.waitUntilExit()
check(p.terminationStatus == 0, "test folder removed from the server")
print(failures == 0 ? "All passed." : "\(failures) failed."); exit(failures == 0 ? 0 : 1)
