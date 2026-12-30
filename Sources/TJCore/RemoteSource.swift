import Foundation

/// A music folder on another machine, reached over SSH: the source of truth for the library's audio.
///
/// The Mac keeps a **mirror folder** (`localRoot`) that holds only some of the files: the ones
/// played or analysed lately, up to the cache cap (see `AudioCache`). The remote folder is listed
/// with `find`, and a file is fetched with `cat` into the mirror at the same relative path, so a
/// track's path (and with it its crates, tags, recents and analysis) is the same whether or not
/// its audio is on the Mac right now.
///
/// SSH runs with `BatchMode` (keys or ssh-agent only, never a password prompt) and one shared
/// connection (`ControlMaster`), so a fetch doesn't pay for a new handshake each time.
public struct RemoteSource: Equatable {
    /// An SSH host, usually an alias from `~/.ssh/config` such as "serenity-remote".
    public var host: String
    /// The music folder on that host, such as "/srv/serenity/media/music".
    public var remoteRoot: String
    /// The mirror folder on this Mac.
    public var localRoot: URL

    public init(host: String, remoteRoot: String, localRoot: URL) {
        self.host = host
        self.remoteRoot = remoteRoot
        self.localRoot = localRoot
    }

    /// One audio file in the remote folder.
    public struct Entry: Equatable {
        /// Relative to the remote root, Unicode NFC (how Linux stores names).
        public var relativePath: String
        public var size: Int
        public var modified: Date
        /// Status change time: a Lidarr import (a hard link) sets it, so it stands in for "date added".
        public var changed: Date

        public init(relativePath: String, size: Int, modified: Date, changed: Date) {
            self.relativePath = relativePath; self.size = size; self.modified = modified; self.changed = changed
        }
    }

    public enum Failure: LocalizedError {
        case ssh(status: Int32, message: String)
        case timedOut
        case incomplete(expected: Int, got: Int)

        public var errorDescription: String? {
            switch self {
            case .ssh(let status, let message):
                let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? "ssh failed (exit \(status))" : text
            case .timedOut: return "the connection timed out"
            case .incomplete(let expected, let got): return "the download stopped at \(got) of \(expected) bytes"
            }
        }
    }

    // MARK: Paths

    /// The mirror path for a remote file.
    public func localURL(for relativePath: String) -> URL {
        localRoot.appendingPathComponent(relativePath, isDirectory: false)
    }

    /// The path relative to the mirror folder, in NFC so it matches the remote listing, or nil
    /// when `path` isn't inside the mirror.
    public func relativePath(of path: String) -> String? {
        let p = path.precomposedStringWithCanonicalMapping
        for root in rootForms {
            if p.hasPrefix(root) { return String(p.dropFirst(root.count)) }
        }
        return nil
    }

    /// The mirror folder's path as it may appear in a file's path: as given, standardized, and
    /// with symlinks resolved (`/var` against `/private/var`), each in NFC with a trailing slash.
    /// Not derived from the file's own path: `standardizedFileURL` only strips `/private` from a
    /// path that exists, so it changes once the file is deleted.
    private var rootForms: [String] {
        var forms = [localRoot.path, localRoot.standardizedFileURL.path, localRoot.resolvingSymlinksInPath().path]
        // Foundation's own resolving strips `/private`; realpath(3) keeps it, as the file enumerator does.
        if let real = realpath(localRoot.path, nil) { forms.append(String(cString: real)); free(real) }
        return Array(Set(forms.map { ($0.hasSuffix("/") ? $0 : $0 + "/").precomposedStringWithCanonicalMapping }))
    }

    /// Quotes a string for the remote POSIX shell.
    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: SSH

    /// The shared connection's socket. In `~/.ssh` and short, because a Unix socket path has a
    /// 104-byte limit (`~/Library/Caches/…` plus the 40-character hash is too long).
    static let controlPath = "~/.ssh/tj-%C"

    func sshArguments(_ command: String, connectTimeout: Int = 15) -> [String] {
        ["-T",
         "-o", "BatchMode=yes",
         "-o", "ConnectTimeout=\(connectTimeout)",
         "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3",
         "-o", "ControlMaster=auto",
         "-o", "ControlPath=\(Self.controlPath)",
         "-o", "ControlPersist=600",
         host, command]
    }

    /// Runs `command` on the host and writes its output to `output` (or collects it), with a
    /// time limit. Calls `progress` with the bytes written so far.
    private func run(_ command: String, to output: FileHandle? = nil, input: FileHandle? = nil, timeout: TimeInterval,
                     progress: ((Int) -> Void)? = nil) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = sshArguments(command)
        // A GUI app's environment can lack a PATH that finds Homebrew tools (a ProxyCommand such as cloudflared).
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        p.standardInput = input ?? FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err

        let lock = NSLock()
        var collected = Data(), errors = Data(), written = 0, writeError: Error?
        let done = DispatchGroup()
        done.enter(); done.enter()
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; done.leave(); return }
            lock.lock(); defer { lock.unlock() }
            if let output {
                do { try output.write(contentsOf: chunk) } catch { writeError = error }
                written += chunk.count
                progress?(written)
            } else {
                collected.append(chunk)
            }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; done.leave(); return }
            lock.lock(); errors.append(chunk); lock.unlock()
        }
        try p.run()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            throw Failure.timedOut
        }
        p.waitUntilExit()
        if let writeError { throw writeError }
        guard p.terminationStatus == 0 else {
            throw Failure.ssh(status: p.terminationStatus, message: String(decoding: errors, as: UTF8.self))
        }
        return collected
    }

    /// Whether the host answers, within a few seconds.
    public func reachable() -> Bool {
        (try? run("true", timeout: 20)) != nil
    }

    // MARK: Listing

    /// Every audio file in the remote folder (by `LibraryStore.audioExtensions`), skipping hidden ones.
    public func list() throws -> [Entry] {
        let exts = LibraryStore.audioExtensions.sorted().map { "-iname '*.\($0)'" }.joined(separator: " -o ")
        let cmd = "cd \(Self.quote(remoteRoot)) && find . -mindepth 1 -name '.*' -prune -o -type f \\( \(exts) \\) -printf '%s\\t%T@\\t%C@\\t%P\\0'"
        return Self.parseListing(try run(cmd, timeout: 120))
    }

    /// Parses `find -printf '%s\t%T@\t%C@\t%P\0'`.
    public static func parseListing(_ data: Data) -> [Entry] {
        data.split(separator: 0).compactMap { record in
            let fields = String(decoding: record, as: UTF8.self).split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let size = Int(fields[0]), let mod = Double(fields[1]), let ch = Double(fields[2]),
                  !fields[3].isEmpty else { return nil }
            return Entry(relativePath: String(fields[3]).precomposedStringWithCanonicalMapping, size: size,
                         modified: Date(timeIntervalSince1970: mod), changed: Date(timeIntervalSince1970: ch))
        }
    }

    // MARK: Fetching

    /// Copies one remote file to `destination`, through a temporary file beside it, so a
    /// half-downloaded file never looks like a track. Sets the file's modification date to
    /// `modified` (the date the library and the analysis cache know it by). Blocking.
    public func fetch(_ relativePath: String, size: Int, to destination: URL, modified: Date?,
                      progress: ((Double) -> Void)? = nil) throws {
        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Hidden, so a library scan skips it.
        let temp = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).part")
        fm.createFile(atPath: temp.path, contents: nil)
        defer { try? fm.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        let remote = (remoteRoot as NSString).appendingPathComponent(relativePath)
        // Generous: about 0.2 MB/s at worst, plus the connection. Through the Cloudflare tunnel a
        // download runs at about 0.75 MB/s alone and half that beside another one, so a big FLAC
        // timed out at 1 MB/s and was fetched again and again.
        let limit = 60 + Double(size) / 200_000
        do {
            _ = try run("cat -- \(Self.quote(remote))", to: handle, timeout: limit) { got in
                if size > 0 { progress?(min(1, Double(got) / Double(size))) }
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        let got = (try? fm.attributesOfItem(atPath: temp.path)[.size] as? Int) ?? 0
        guard got == size else { throw Failure.incomplete(expected: size, got: got) }
        if let modified { try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: temp.path) }
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: temp, to: destination)
    }

    // MARK: Deleting

    /// Deletes one file in the remote folder for good (there's no Trash over SSH). A file that's
    /// already gone counts as deleted. Refuses a path that leaves the remote folder. Blocking.
    public func delete(_ relativePath: String) throws {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/").contains("..") else {
            throw Failure.ssh(status: -1, message: "won't delete \(relativePath): it isn't inside \(remoteRoot)")
        }
        let q = Self.quote((remoteRoot as NSString).appendingPathComponent(relativePath))
        _ = try run("[ ! -e \(q) ] || rm -- \(q)", timeout: 30)
    }

    // MARK: Lidarr

    /// What Lidarr did about a deleted file.
    public enum LidarrOutcome: Equatable {
        /// No Lidarr container runs on the host.
        case noLidarr
        /// Lidarr runs but doesn't manage this file (a HotRip download, say).
        case notManaged
        /// Lidarr managed it: its album is now unmonitored, so it isn't downloaded again, and
        /// Lidarr deleted the file and forgot it. `album` is the album's title.
        case unmonitored(album: String)
        /// A dry run: Lidarr manages it, in this album, and nothing was changed.
        case wouldUnmonitor(album: String)
    }

    /// Tells Lidarr, when it runs on the host in Docker and manages this file, to stop monitoring
    /// the file's album and to delete the file, so a plain `rm` doesn't leave a "missing" track
    /// that Lidarr downloads again. Lidarr has no per-track monitoring, so the whole album is
    /// unmonitored; its other files stay. Talks to Lidarr's API from inside its container (the
    /// API key is read there and never leaves the host). `dryRun` only looks. Blocking.
    public func forgetInLidarr(_ relativePath: String, dryRun: Bool = false) throws -> LidarrOutcome {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/").contains("..") else { return .notManaged }
        let cmd = "bash -c \(Self.quote(Self.lidarrScript)) tj \(Self.quote(relativePath)) \(dryRun ? 1 : 0)"
        let out = String(decoding: try run(cmd, timeout: 60), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = out.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        switch fields.first {
        case "none": return .noLidarr
        case "unmanaged": return .notManaged
        case "unmonitored": return .unmonitored(album: fields.count > 1 ? fields[1] : "")
        case "dry": return .wouldUnmonitor(album: fields.count > 1 ? fields[1] : "")
        default: throw Failure.ssh(status: -1, message: "Lidarr gave an answer Touch Jockey doesn't know: \(out.prefix(200))")
        }
    }

    /// Runs on the host as `bash -c script tj <relative path> <dry run 0|1>`. Prints one line:
    /// `none`, `unmanaged`, `dry<TAB>album` or `unmonitored<TAB>album`. Matches the file by its
    /// path under each of Lidarr's root folders, whatever the container calls the music folder.
    static let lidarrScript = #"""
    set -u
    rel=$1; dry=$2
    c=$(docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F'\t' 'tolower($2) ~ /lidarr/ { print $1; exit }')
    [ -n "$c" ] || { echo none; exit 0; }
    api() {
      docker exec -i "$c" sh -c '
        cfg=/config/config.xml
        K=$(sed -n "s:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p" $cfg)
        P=$(sed -n "s:.*<Port>\(.*\)</Port>.*:\1:p" $cfg); B=$(sed -n "s:.*<UrlBase>\(.*\)</UrlBase>.*:\1:p" $cfg)
        u="http://localhost:${P:-8686}${B}/api/v1/$2"
        if [ "$1" = GET ] || [ "$1" = DELETE ]; then curl -sSf -X "$1" -H "X-Api-Key: $K" "$u"
        else curl -sSf -X "$1" -H "X-Api-Key: $K" -H "Content-Type: application/json" --data-binary @- "$u"; fi' sh "$1" "$2"
    }
    fail() { echo "Lidarr: $1" >&2; exit 1; }
    roots=$(api GET rootfolder </dev/null | jq -r '.[].path') || fail "couldn't list its root folders"
    artists=$(api GET artist </dev/null) || fail "couldn't list its artists"
    top=${rel%%/*}; id=; full=
    while IFS= read -r r; do
      [ -n "$r" ] || continue
      id=$(printf '%s' "$artists" | jq -r --arg p "${r%/}/$top" 'first(.[] | select(.path == $p) | .id) // empty')
      if [ -n "$id" ]; then full="${r%/}/$rel"; break; fi
    done <<< "$roots"
    [ -n "$id" ] || { echo unmanaged; exit 0; }
    tf=$(api GET "trackfile?artistId=$id" </dev/null | jq -c --arg p "$full" 'first(.[] | select(.path == $p)) // empty') \
      || fail "couldn't list the artist's files"
    [ -n "$tf" ] || { echo unmanaged; exit 0; }
    tfid=$(printf '%s' "$tf" | jq -r .id); album=$(printf '%s' "$tf" | jq -r .albumId)
    title=$(api GET "album/$album" </dev/null | jq -r '.title // ""' | tr '\t\n' '  ')
    if [ "$dry" = 1 ]; then printf 'dry\t%s\n' "$title"; exit 0; fi
    printf '{"albumIds":[%s],"monitored":false}' "$album" | api PUT album/monitor >/dev/null || fail "couldn't unmonitor “$title”"
    api DELETE "trackfile/$tfid" </dev/null >/dev/null || fail "unmonitored “$title” but couldn't delete the file"
    printf 'unmonitored\t%s\n' "$title"
    """#

    // MARK: Uploading

    /// Copies a file from this Mac up to `relativePath` on the host, creating its folder, through a
    /// hidden temporary file (the listing skips hidden files) that is checked for size and then
    /// renamed. The remote file gets the local file's modification time, whole seconds, so the
    /// listing and the mirror copy agree on the track's analysis stamp. Blocking.
    public func upload(_ local: URL, to relativePath: String) throws {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/").contains("..") else {
            throw Failure.ssh(status: -1, message: "Invalid upload destination")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: local.path)
        let size = attrs[.size] as? Int ?? 0
        let mtime = Int((attrs[.modificationDate] as? Date ?? Date()).timeIntervalSince1970)
        let remote = (remoteRoot as NSString).appendingPathComponent(relativePath)
        let dir = (remote as NSString).deletingLastPathComponent
        let temp = (dir as NSString).appendingPathComponent(".\((remote as NSString).lastPathComponent).\(UUID().uuidString.prefix(8)).part")
        let q = Self.quote
        let cmd = "mkdir -p \(q(dir)) && cat > \(q(temp)) && [ \"$(stat -c %s \(q(temp)))\" -eq \(size) ]"
            + " && touch -m -d @\(mtime) \(q(temp)) && mv -nT -- \(q(temp)) \(q(remote))"
            + " || { rm -f -- \(q(temp)); exit 1; }"
            // A lost SSH reply can cause a retry. Accept identical bytes but never replace another song.
            + " ; if [ -f \(q(temp)) ]; then cmp -s -- \(q(temp)) \(q(remote)); status=$?; rm -f -- \(q(temp));"
            + " if [ $status = 1 ]; then exit 73; else exit $status; fi; fi"
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        // Generous: about 0.5 MB/s at worst, plus the connection.
        _ = try run(cmd, input: handle, timeout: 60 + Double(size) / 500_000)
    }
}
