import AppKit
import Foundation
import TJCore

/// Connects the mix engine to the window and to the touch surfaces.
final class AppModel: ObservableObject {
    struct DeckInfo: Equatable {
        var name: String
        var title = ""
        var artist = ""
        var bpm: Double?
        var playing = false
        var loading = false
        /// The tempo detection wasn't confident; sync may be off.
        var bpmUnsure = false
        /// Camelot key of the loaded track.
        var key: String?
        /// Genre of the loaded track, as the library shows it (the user's choice or the file's tag).
        var genre: String?
        var paused = false
        var atCue = true
        /// Effects: filter −1…1, echo on and its repeat in beats, an echo out or a brake under way.
        var filter = 0.0
        var echoOn = false
        var echoBeats = 1.0
        var echoingOut = false
        var braking = false
    }

    /// A connected phone or tablet, and which deck it controls (its effects, and its mixer channel).
    struct SurfaceDevice: Identifiable, Equatable {
        /// Stable id the page keeps in its own storage, so a reload keeps its assignment.
        let id: String
        let client: ControlServer.ClientID
        /// "iPhone", "iPad 2" … numbered when two of the same kind are connected.
        var name: String
        var deck: DeckAssignment
        /// What the device shows, with two or more connected: its mixer, its effects, or both.
        var show: SurfaceShow = .both
    }

    let mix = MixEngine()
    @Published private(set) var recording: SetRecorder.State = .idle
    @Published var recordingError: String?
    private var quitObserver: NSObjectProtocol?

    func toggleRecording() {
        if recording.active { mix.recorder.stop() }
        else { mix.startRecording() }
    }

    func showSets() {
        if case .saved(let url) = recording, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            do {
                try FileManager.default.createDirectory(at: SetRecorder.folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(SetRecorder.folder)
            } catch { recordingError = error.localizedDescription }
        }
    }

    deinit {
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    let library = LibraryModel()
    /// The Get songs drawer (built-in or external HotRip).
    lazy var getSongs = GetSongsModel(library: library)
    /// File loaded on each deck, for marking it in the library.
    @Published var loadedPaths: [String?] = [nil, nil] { didSet { pinTracks() } }
    /// Tracks being fetched or loaded on each deck.
    private(set) var loadingPaths: [String?] = [nil, nil] { didSet { pinTracks() } }
    /// Counts loads per deck, so a slow fetch finishing late doesn't replace a track loaded since.
    private var loadTokens = [0, 0]
    @Published var showSettings = false
    /// The built-in DJ guide. Opens by itself the first time the app runs.
    /// The guide chapter being practised: shown in the practice bar until the user stops or goes back.
    @Published var practiceChapter: GuideChapter?
    @Published var showGuide = !UserDefaults.standard.bool(forKey: GuideKey.seen) {
        didSet { if showGuide { UserDefaults.standard.set(true, forKey: GuideKey.seen) } }
    }
    @Published var settingsSection: SettingsSection = .connect
    @Published var syncOn = true
    /// **Auto**: Touch Jockey picks and mixes the tracks by itself (see `AutoDJ`).
    @Published private(set) var autoOn = false
    /// The genres Auto keeps to (the vibe), as the library writes them; empty for any genre.
    /// Saved names are spelled the standard way (`GenreNames`) as they load.
    @Published var autoGenres: Set<String> = Set((UserDefaults.standard.stringArray(forKey: SettingsKey.autoGenres) ?? [])
                                                    .compactMap(GenreNames.canonical)) {
        didSet { UserDefaults.standard.set(autoGenres.sorted(), forKey: SettingsKey.autoGenres) }
    }
    /// How Auto steers the energy over a set (its Vibe menu): steady by default.
    @Published var autoArc: AutoArc = AutoArc(rawValue: UserDefaults.standard.string(forKey: SettingsKey.autoArc) ?? "") ?? .steady {
        didSet { UserDefaults.standard.set(autoArc.rawValue, forKey: SettingsKey.autoArc) }
    }
    /// An artist Auto picks the next song from (one song: it's cleared once that's loaded).
    @Published var autoNextArtist: String?
    /// The artist picker (the Vibe menu's "By an artist…") is open.
    @Published var showArtistPicker = false
    /// Handoffs Auto finished this session (level 0's 'watch one' step).
    private var autoHandoffs = 0
    private(set) lazy var auto = AutoDJ(self)
    private(set) var server: ControlServer?

    @Published var decks = [DeckInfo(name: "A"), DeckInfo(name: "B")]
    @Published var lanes: [Band: Double] = [.low: 0, .mid: 0, .high: 0]
    @Published var outgoing = 0
    /// Mixer controls, mirrored from the engine (see MixEngine for ranges).
    @Published var eq: [[Band: Double]] = [[.low: 0.5, .mid: 0.5, .high: 0.5], [.low: 0.5, .mid: 0.5, .high: 0.5]]
    @Published var volumes: [Double] = [1, 1]
    @Published var crossfader = 0.5
    /// Headphone cueing, mirrored from the engine: decks sent to the headphones, the cue mix,
    /// and the output devices in use (nil headphones = none).
    @Published var cue = [false, false]
    @Published var cueMix = 0.5
    @Published private(set) var speakerVolume = SettingsKey.initialVolume
    @Published private(set) var outputDelayMS = 0
    @Published private(set) var testingTiming = false
    private var timingPair: String?
    @Published private(set) var headphoneVolume = SettingsKey.initialVolume
    @Published var outputIssue: String?
    @Published var speakers: AudioOutputs.Device?
    @Published var headphones: AudioOutputs.Device?
    /// The level per technique the engine runs with: set by the Game mode level or by the
    /// Free practice setup (see `progression`).
    @Published var ladder = SkillLadder()
    /// Game mode or Free practice, the levels reached, and the Free practice setup. Saved in UserDefaults.
    @Published private(set) var progression = Progression()
    /// Per deck: its track was chosen by Cue a match or Go practice, not by the user.
    private var pickedByAssist = [false, false]
    /// The new track of the handoff being scored, as it was when the handoff began.
    private var scoringContext: HandoffContext?
    /// The level's lesson steps, ticked off from what the app sees (see `LessonTracker`).
    private var tracker = LessonTracker(steps: [])
    /// How many of the lesson's steps are done, for the lesson panel.
    @Published private(set) var lessonDone = 0
    /// Handoffs scored this session; the lesson's "finish" step watches it.
    private var handoffsScored = 0
    /// The last handoff's scorecard, shown until dismissed or replaced by the next one.
    @Published var lastReport: HandoffReport?
    /// A handoff is under way and being scored; its scorecard comes when it finishes.
    @Published var scoring = false
    /// Where the incoming track is planned to start (an outgoing beat), set in the line-up view.
    @Published var plannedEntry: Double?
    /// How that handoff counted towards the current level.
    @Published var lastOutcome: Progression.Outcome?
    /// A level just passed: the level-up screen shows until dismissed.
    @Published var levelUp: (level: Int, next: Int?)?
    /// The start screen (Game mode or Free practice) covers the window. Up at every launch.
    @Published var showStart = true { didSet { if !showStart { startSeen = true } } }
    /// A mode has been chosen this session, so the start screen offers a way back to the decks.
    @Published private(set) var startSeen = false
    @Published var beat: Double?
    @Published var surfaces = 0
    /// Surfaces that said hello, in the order they connected.
    @Published var devices: [SurfaceDevice] = []
    /// Assignments by device id, kept across launches so a phone that reconnects gets its deck back.
    private var assignments: [String: DeckAssignment] = savedChoices(SettingsKey.deviceDecks) {
        didSet { UserDefaults.standard.set(assignments.mapValues(\.rawValue), forKey: SettingsKey.deviceDecks) }
    }
    /// What each device shows, by device id, kept across launches like `assignments`.
    private var shows: [String: SurfaceShow] = savedChoices(SettingsKey.deviceShows) {
        didSet { UserDefaults.standard.set(shows.mapValues(\.rawValue), forKey: SettingsKey.deviceShows) }
    }
    /// The device the user put the crossfader (or the lanes) on, if they chose one.
    @Published private(set) var crossChoice: String? = UserDefaults.standard.string(forKey: SettingsKey.crossDevice) {
        didSet { UserDefaults.standard.set(crossChoice, forKey: SettingsKey.crossDevice) }
    }
    /// Split the mixer across two devices: one controls deck A, the other deck B (Settings →
    /// Connect a phone). Off, every device controls both decks.
    @Published var splitMixer = SettingsKey.bool(SettingsKey.splitMixer, default: false) {
        didSet {
            UserDefaults.standard.set(splitMixer, forKey: SettingsKey.splitMixer)
            if splitMixer != oldValue { splitMixer ? applySplit() : unsplit() }
        }
    }
    private static func savedChoices<V: RawRepresentable>(_ key: String) -> [String: V] where V.RawValue == String {
        ((UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]).compactMapValues(V.init(rawValue:))
    }
    @Published var status = "Load a track into each deck."
    /// The address phones use, by the Mac's Bonjour name (`ControlServer.bonjourName`), so a
    /// home-screen app added from it survives the Mac's IP changing. Nil without a network.
    @Published var connectURL: String?
    /// The same by IP address, for networks where the name doesn't work.
    @Published var connectIPURL: String?

    /// Which surface currently has a finger on each control (touch ownership). Keys are
    /// control ids: a lane's band ("low"), "eq:A:low", "vol:B" or "xfade".
    private var owners: [String: ControlServer.ClientID] = [:]
    private var keyMonitor: Any?
    private var ticker: Timer?
    /// The phone page's current version (see `ControlServer.pageVersion`), re-read every 2 s.
    private var pageVersion = ""
    private var pageCheckTicks = 0
    /// Held while a deck plays and Keep Mac awake is on, so the display doesn't sleep mid-set.
    private var awakeActivity: NSObjectProtocol?

    /// The addresses phones use to open the touch surface. Re-read every 2 s, so they follow
    /// the Mac when it changes network, for example onto a phone's hotspot.
    private func refreshConnectURL() {
        guard let server else { return }
        let ip = ControlServer.lanAddress().map { "http://\($0):\(server.httpPort)" }
        // Only with a network: the name alone is no use when nothing can reach the Mac.
        let named = ip == nil ? nil : ControlServer.bonjourName().map { "http://\($0):\(server.httpPort)" } ?? ip
        if named != connectURL { connectURL = named }
        let fallback = named == ip ? nil : ip
        if fallback != connectIPURL { connectIPURL = fallback }
    }

    init() {
        // Space bar = Play all, unless someone is typing in a field, a sheet (Settings, Guide) is open,
        // or the start screen is up.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 49, !e.isARepeat,
                  e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let w = e.window, w.attachedSheet == nil, w.sheetParent == nil,
                  !(w.firstResponder is NSText), !self.showStart else { return e }
            if self.canPlayAll { self.playAll() }
            return nil
        }
        let ud = UserDefaults.standard
        mix.setSpeakerVolume(ud.object(forKey: SettingsKey.speakerVolume) as? Double ?? SettingsKey.initialVolume)
        mix.setHeadphoneVolume(ud.object(forKey: SettingsKey.headphoneVolume) as? Double ?? SettingsKey.initialVolume)
        do { try mix.start() } catch { status = "Audio engine failed to start: \(error.localizedDescription)" }
        mix.onChange = { [weak self] in self?.refresh() }
        mix.recorder.onChange = { [weak self] state in
            self?.recording = state
            if case .failed(let message) = state { self?.recordingError = message }
        }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            self?.mix.recorder.finishBeforeQuit()
        }
        mix.onHandoffReport = { [weak self] r in self?.record(r) }

        let root = Self.surfaceFolder()
        let server = ControlServer(root: root)
        server.onMessage = { [weak self] id, msg in self?.handle(id, msg) }
        server.onClientsChanged = { [weak self] n in self?.surfaces = n }
        do {
            try server.start()
            self.server = server
            refreshConnectURL()
        } catch {
            status = "Control server failed to start: \(error.localizedDescription)"
        }

        // ~30 state updates a second to every surface, and the beat readout in the window.
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        let sync = SettingsKey.bool(SettingsKey.syncOnByDefault, default: true)
        mix.setSync(sync)
        syncOn = sync
        let defaults = UserDefaults.standard
        if let p = defaults.dictionary(forKey: SettingsKey.progression) {
            progression = Progression(dictionary: p)
        } else {
            // From before Game mode: the ladder they chose becomes their Free practice setup.
            progression = .migrating(ladder: defaults.dictionary(forKey: SettingsKey.skillLadder) as? [String: String] ?? [:],
                                     oldProgress: defaults.dictionary(forKey: SettingsKey.skillProgress))
            saveProgression()
        }
        mix.setLadder(progression.setup.ladder)
        tracker = LessonTracker(steps: progression.level.steps)
        mix.setCueMix(UserDefaults.standard.object(forKey: SettingsKey.cueMix) as? Double ?? 0.5)
        if ud.string(forKey: SettingsKey.speakersDevice) != nil || ud.string(forKey: SettingsKey.headphonesDevice) != nil {
            applyOutputs()
        }
        refresh()
        applyLaunchArguments()
    }

    /// Developer shortcuts preload decks with `--a <file> --b <file>`. For this launch only,
    /// `--volume 0.3` overrides both output levels without changing their saved values.
    /// `--from <beat>` parks deck A there, and `--auto` turns Auto on once deck A is loaded (or
    /// at once without `--a`), for watching a transition without clicking.
    private func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let auto = args.contains("--auto")
        if let v = value("--volume").flatMap(Double.init) {
            mix.setSpeakerVolume(v)
            mix.setHeadphoneVolume(v)
        }
        if let a = value("--a") {
            loadTrack(URL(fileURLWithPath: a), into: 0) { [weak self] ok in
                guard let self, ok else { return }
                if let f = value("--from").flatMap(Double.init) { self.mix.seek(deck: 0, toBeat: f) }
                if auto { self.setAuto(true) }
            }
        } else if auto {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.setAuto(true) }
        }
        if let b = value("--b") { loadTrack(URL(fileURLWithPath: b), into: 1) }
    }

    static func surfaceFolder() -> URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Surface"),
           FileManager.default.fileExists(atPath: r.path) { return r }
        // Running the bare binary from a checkout.
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Surface")
    }

    // MARK: Window actions

    /// Opens the guide at a chapter (its file name without ".md").
    func openGuide(at chapter: String) {
        UserDefaults.standard.set(chapter, forKey: GuideKey.current)
        showGuide = true
    }

    /// Shows the Settings sheet, on `section` if given, otherwise where it was last left.
    func openSettings(_ section: SettingsSection? = nil) {
        if let section { settingsSection = section }
        showSettings = true
    }

    /// Loads a track. `assisted`: Cue a match or Go practice chose it, so it doesn't count as the user's own pick.
    /// A track whose audio is only on the remote source is fetched first.
    /// With **Pick track B for me** on and nothing playing, the user's own pick is track A instead:
    /// see `pickTrackA`.
    func load(_ url: URL, into deck: Int, assisted: Bool = false, then done: ((Bool) -> Void)? = nil) {
        if !assisted, picksPartner { pickTrackA(url, then: done); return }
        loadTrack(url, into: deck, assisted: assisted, then: done)
    }

    /// Whether a track the user picks now becomes track A, with TJ choosing track B.
    private var picksPartner: Bool { has(.pickPartner) && !mix.decks.contains { $0.isPlaying } }

    /// Level 1: loads the user's pick on the outgoing deck as track A, cues a track that blends
    /// with it on the other deck (one already on this Mac if there is one, as Cue a match does),
    /// then parks both as a practice pair: A near its end, B at bar 1, ready for Play all.
    private func pickTrackA(_ url: URL, then done: ((Bool) -> Void)?) {
        let out = mix.outgoing
        loadTrack(url, into: out) { [weak self] ok in
            done?(ok)
            guard let self, ok, self.loadedPaths[out] == url.path else { return }
            self.cueMatch { [weak self] ok in
                guard let self, ok, self.loadedPaths[out] == url.path else { return }
                self.mix.parkForPractice(mixerStart: self.practiceChapter?.practiceMixerStart ?? .fader)
                let inc = self.mix.incoming
                self.status = "Ready to mix: \(self.decks[out].title) on deck \(self.mix.decks[out].name), near its end, and \(self.decks[inc].title) on deck \(self.mix.decks[inc].name) at bar 1. Press Play all."
                self.refresh()
            }
        }
    }

    private func loadTrack(_ url: URL, into deck: Int, assisted: Bool = false, then done: ((Bool) -> Void)? = nil) {
        loadTokens[deck] += 1
        let token = loadTokens[deck]
        decks[deck].loading = true
        loadingPaths[deck] = url.path
        guard let track = library.track(at: url.path), !library.isLocal(track) else {
            loadNow(url, into: deck, token: token, stamp: library.track(at: url.path)?.stamp, assisted: assisted, then: done)
            return
        }
        let name = track.title, host = library.remote?.host ?? "the music server"
        guard library.isAvailable(track) else {
            decks[deck].loading = false
            loadingPaths[deck] = nil
            status = "\(name) isn't on this Mac, and \(host) can't be reached."
            done?(false)
            return
        }
        status = "Fetching \(name) from \(host)…"
        library.ensureLocal(track.path, priority: .now, progress: { [weak self] f in
            DispatchQueue.main.async {
                guard let self, self.loadTokens[deck] == token else { return }
                self.status = "Fetching \(name) from \(host)… \(Int(f * 100))%"
            }
        }) { [weak self] result in
            guard let self else { return }
            guard self.loadTokens[deck] == token else { done?(false); return }   // another track was loaded meanwhile
            switch result {
            case .success(let t):
                self.loadNow(url, into: deck, token: token, stamp: t.stamp, assisted: assisted, then: done)
            case .failure(let e):
                self.decks[deck].loading = false
                self.loadingPaths[deck] = nil
                self.status = "Couldn't fetch \(name) from \(host): \(e.localizedDescription)"
                self.refresh()
                done?(false)
            }
        }
    }

    private func loadNow(_ url: URL, into deck: Int, token: Int, stamp: AnalysisCache.Stamp?, assisted: Bool,
                         then done: ((Bool) -> Void)?) {
        status = "Analysing \(url.deletingPathExtension().lastPathComponent)…"
        mix.load(url: url, into: deck, stamp: stamp) { [weak self] result in
            guard let self else { return }
            if self.loadTokens[deck] == token {
                self.decks[deck].loading = false
                self.loadingPaths[deck] = nil
            }
            switch result {
            case .success(let g):
                self.loadedPaths[deck] = url.path
                self.decks[deck].genre = self.library.tracks.first { $0.path == url.path }?.genre
                self.pickedByAssist[deck] = assisted
                // A new track for the next handoff: the last scorecard gives way to the lesson.
                if deck == self.mix.incoming, self.progression.mode == .game { self.lastReport = nil; self.lastOutcome = nil }
                self.library.noteLoaded(path: url.path, bpm: g.bpm, confidence: g.confidence, key: self.mix.decks[deck].key)
                self.decks[deck].bpmUnsure = g.confidence < 0.25
                self.status = String(format: "Deck %@: %.2f BPM, first downbeat at %.2fs.", self.mix.decks[deck].name, g.bpm, g.firstBeat)
                self.prefetchMatches()
            case .failure(MixEngine.LoadError.superseded): break   // a later choice for this deck won
            case .failure(let e): self.status = "Couldn't load that file: \(e.localizedDescription)"
            }
            self.refresh()
            if case .success = result { done?(true) } else { done?(false) }
        }
    }

    /// Keeps the tracks on the decks, and the ones being loaded, in the audio cache.
    private func pinTracks() {
        library.pinned = Set((loadedPaths + loadingPaths).compactMap { $0 })
        library.loading = Set(loadingPaths.compactMap { $0 })
    }

    /// Fetches a few tracks that blend with the outgoing one, in the background, so Cue a match,
    /// Auto and a load from the library don't wait on the network for them.
    private func prefetchMatches() {
        guard library.remote != nil, library.online == true else { return }
        guard mix.decks[mix.outgoing].grid != nil else { return }
        let onDecks = Set(loadedPaths.compactMap { $0 })
        // The best few by key, genre and tempo, wherever they are: the ones not here yet come over.
        let best = rankedNext(in: Self.usableTracks(library.playableTracks, avoiding: onDecks), readyWeight: 0)
            .prefix(8).map(\.track)
        let here = best.filter(library.isLocal).count
        guard here < Self.prefetchCount else { return }
        library.prefetch(best.filter { !library.isLocal($0) }.prefix(Self.prefetchCount - here).map(\.path))
    }

    /// How many blending tracks to keep on this Mac for the outgoing one.
    static let prefetchCount = 3

    // MARK: Practice tracks

    /// Gets both decks ready to practise a transition (see `MixEngine.parkForPractice`).
    ///
    /// Uses the tracks already on the decks when both are loaded and `newPair` is false.
    /// Otherwise it keeps the outgoing deck's track (unless `newPair`) and picks the rest from the
    /// library: tracks within 6% of each other's tempo, preferring compatible keys.
    func setUpPractice(newPair: Bool = false) {
        let out = mix.outgoing, inc = mix.incoming
        mix.stopAll()
        if !newPair, mix.decks[out].grid != nil, mix.decks[inc].grid != nil {
            mix.parkForPractice(mixerStart: practiceChapter?.practiceMixerStart ?? .fader)
            status = "Ready to practise: \(mix.decks[out].name) near its end, \(mix.decks[inc].name) at bar 1. Press Play all."
            refresh()
            return
        }
        let keep = newPair ? nil : loadedPaths[out].flatMap { p in library.tracks.first { $0.path == p } }
        let avoid = Set(loadedPaths.compactMap { $0 })
        guard let pair = Self.practicePair(from: library.playableTracks, keeping: keep, avoiding: newPair ? avoid : []) else {
            status = library.tracks.isEmpty
                ? "No tracks in the library yet. Choose your music folder in Settings → Library."
                : "Couldn't find two analysed tracks with similar tempos. Load two tracks yourself and press Reset."
            refresh()
            return
        }
        status = "Loading a practice pair…"
        var waiting = 0, ok = true
        func finished(_ loaded: Bool) {
            ok = ok && loaded
            waiting -= 1
            guard waiting == 0, ok else { return }
            mix.parkForPractice(mixerStart: practiceChapter?.practiceMixerStart ?? .fader)
            status = "Practice pair ready: \(pair.0.title) near its end, \(pair.1.title) at bar 1. Press Play all."
            refresh()
        }
        if loadedPaths[out] != pair.0.path { waiting += 1 }
        if loadedPaths[inc] != pair.1.path { waiting += 1 }
        if waiting == 0 { waiting = 1; finished(true); return }
        if loadedPaths[out] != pair.0.path { load(pair.0.url, into: out, assisted: true, then: finished) }
        if loadedPaths[inc] != pair.1.path { load(pair.1.url, into: inc, assisted: true, then: finished) }
    }

    /// Library tracks good enough to mix with: a confident BPM and at least three minutes long
    /// (long enough for a few phrases, and no radio liners). `minConfidence`: how sure the BPM must
    /// be (below 0.25 it's a guess; Auto asks for 0.5 where it can, see `AutoDJ`).
    static func usableTracks(_ tracks: [LibraryTrack], avoiding avoid: Set<String>, minConfidence: Double = 0.25) -> [LibraryTrack] {
        tracks.filter { t in
            guard let bpm = t.bpm, bpm > 0 else { return false }
            return (t.bpmConfidence ?? 1) >= minConfidence && t.duration >= 180 && !avoid.contains(t.path)
        }
    }

    /// The tracks in `usable` that blend with a track of tempo `bpm` and Camelot `key`: tempo
    /// within 6%, and the best key match there is (same key or a Camelot neighbour first).
    /// Leaves out the track itself and other versions of the same song (remixes, edits).
    static func partners(bpm: Double, key: String?, title: String, artist: String, path: String?,
                         in usable: [LibraryTrack]) -> [LibraryTrack] {
        let song = songName(title)
        let matching = usable.filter { b in
            b.path != path && abs(b.bpm! / bpm - 1) <= 0.06 && !(songName(b.title) == song && b.artist == artist)
        }
        func clash(_ b: LibraryTrack) -> Int {
            guard let key, let kb = b.key else { return 2 }
            return MusicalKey.compatibility(key, kb)
        }
        let best = matching.map(clash).min() ?? 2
        return matching.filter { clash($0) == best }
    }

    /// A title without its version: "Titanium (Alesso remix)" → "titanium".
    static func songName(_ title: String) -> String { TrackPicker.songName(title) }

    /// The tracks in `usable` that may follow the outgoing deck's track, best first (see
    /// `TrackPicker`). `readyWeight` is how much a track already on this Mac counts; `recentArtists`
    /// are the artists played before the outgoing track, most recent first.
    ///
    /// Auto passes more: `bpm`, the tempo the playing deck will be heard at when the next blend
    /// starts (its own grid's tempo otherwise), and `energy`, its energy arc's target (with whether
    /// the arc is rising), which brings each track's energy (`TrackProfiles`) into the score.
    func rankedNext(in usable: [LibraryTrack], readyWeight: Double, recentArtists: [String] = [],
                    bpm heardBPM: Double? = nil, energy: (target: Double, rising: Bool)? = nil) -> [TrackPicker.Scored] {
        let out = mix.outgoing, d = mix.decks[out]
        guard let bpm = heardBPM ?? d.grid?.bpm else { return [] }
        let path = loadedPaths[out]
        let ctx = TrackPicker.Context(bpm: bpm, key: d.key, genre: path.flatMap { library.track(at: $0)?.genre },
                                      title: decks[out].title, artist: decks[out].artist, path: path,
                                      recentArtists: recentArtists, targetEnergy: energy?.target, rising: energy?.rising ?? false)
        let profiles = TrackProfiles.shared
        let cands = usable.map { t in
            TrackPicker.Candidate(t, readiness: !library.isLocal(t) ? .remote
                                    : AnalysisCache.has(t.url, stamp: t.stamp) ? .analysed : .local,
                                  liked: library.crates.has(t.path, tag: "Like"),
                                  energy: energy == nil ? nil : profiles.energy(t))
        }
        return TrackPicker.ranked(cands, after: ctx, readyWeight: readyWeight)
    }

    /// Two tracks to practise a transition with: the first to mix out of, the second to bring in.
    /// Both need a confident BPM and room for a few phrases; the tempos must be within 6%, and
    /// compatible keys (Camelot neighbours) win. Picks at random among the good pairs, so
    /// each new pair is different.
    static func practicePair(from tracks: [LibraryTrack], keeping keep: LibraryTrack?,
                             avoiding avoid: Set<String>) -> (LibraryTrack, LibraryTrack)? {
        let usable = usableTracks(tracks, avoiding: avoid)
        func partners(of a: LibraryTrack) -> [LibraryTrack] {
            Self.partners(bpm: a.bpm!, key: a.key, title: a.title, artist: a.artist, path: a.path, in: usable)
        }
        // Keep the track already on the outgoing deck if it has a partner; otherwise start fresh.
        if let keep, keep.bpm != nil, let b = partners(of: keep).randomElement() { return (keep, b) }
        var fallback: (LibraryTrack, LibraryTrack)?
        for a in usable.shuffled() {
            let ps = partners(of: a)
            guard let b = ps.randomElement() else { continue }
            if let ka = a.key, let kb = b.key, MusicalKey.compatibility(ka, kb) == 0 { return (a, b) }
            if fallback == nil { fallback = (a, b) }
        }
        return fallback
    }

    // MARK: Next track

    /// Tracks already offered as a match for the outgoing track, so pressing again brings a different one.
    private var offeredMatches: (forPath: String?, paths: Set<String>) = (nil, [])
    /// The matches offered for the outgoing track, in order, and which one is on the incoming
    /// deck, so **Previous match** can step back through them (and Next forward again). Up to 10 back.
    @Published private(set) var matchHistory: (forPath: String?, paths: [String], at: Int) = (nil, [], -1)

    /// Whether Previous match has an earlier match to go back to.
    var canPreviousMatch: Bool {
        canCueMatch && matchHistory.forPath == loadedPaths[mix.outgoing] && matchHistory.at > 0
    }

    /// Goes back to the match offered before the one on the incoming deck.
    func previousMatch() {
        guard canPreviousMatch else { return }
        matchHistory.at -= 1
        loadMatch(path: matchHistory.paths[matchHistory.at])
    }

    /// Loads an earlier match again, by its path, if it's still in the library.
    private func loadMatch(path: String, then done: ((Bool) -> Void)? = nil) {
        guard let t = library.tracks.first(where: { $0.path == path }) else { done?(false); return }
        loadMatch(t, then: done)
    }

    private func loadMatch(_ pick: LibraryTrack, then done: ((Bool) -> Void)? = nil) {
        let out = mix.outgoing, inc = mix.incoming, d = mix.decks[out]
        let keyNote: String
        if let ka = d.key, let kb = pick.key {
            keyNote = ["blends with", "two steps from", "clashes with"][MusicalKey.compatibility(ka, kb)] + " \(ka)"
        } else { keyNote = "key unknown" }
        load(pick.url, into: inc, assisted: true) { [weak self] ok in
            guard let self, ok else { done?(false); return }
            self.status = String(format: "Deck %@: %@, %.1f BPM, key %@ (%@). Press Next phrase to bring it in.",
                                 self.mix.decks[inc].name, pick.title, pick.bpm ?? 0, pick.key ?? "?", keyNote)
            done?(true)
        }
    }

    /// Whether the incoming deck can take a match now: the outgoing deck has a track, and the
    /// incoming deck isn't playing or loading.
    var canCueMatch: Bool {
        let inc = mix.incoming
        return mix.decks[mix.outgoing].grid != nil && !mix.decks[inc].isPlaying && !decks[inc].loading
    }

    /// Loads a library track that blends with the outgoing one into the incoming deck, at bar 1,
    /// ready for Next phrase. Pressing again offers another, until they run out and it starts over.
    func cueMatch(then done: ((Bool) -> Void)? = nil) {
        guard canCueMatch else { done?(false); return }
        let out = mix.outgoing
        let d = mix.decks[out]
        guard d.grid != nil else { done?(false); return }
        let outPath = loadedPaths[out]
        if offeredMatches.forPath != outPath { offeredMatches = (outPath, []) }
        if matchHistory.forPath != outPath { matchHistory = (outPath, [], -1) }
        // Stepped back with Previous match: Next goes forward through the ones already offered first.
        if matchHistory.at + 1 < matchHistory.paths.count {
            matchHistory.at += 1
            loadMatch(path: matchHistory.paths[matchHistory.at], then: done)
            return
        }
        let onDecks = Set(loadedPaths.compactMap { $0 })
        // Scored by key, genre, tempo and artist (see `TrackPicker`). Someone is waiting on the
        // button, so a track on this Mac counts for a lot: one on the music server has to download.
        func candidates() -> [TrackPicker.Scored] {
            rankedNext(in: Self.usableTracks(library.playableTracks, avoiding: onDecks.union(offeredMatches.paths)),
                       readyWeight: 3)
        }
        var pool = candidates()
        if pool.isEmpty, !offeredMatches.paths.isEmpty { offeredMatches.paths = []; pool = candidates() }
        guard let pick = TrackPicker.pick(pool)?.track else {
            status = "No track in your library is within 6% of \(d.title)'s tempo. Pick one from the library yourself."
            done?(false)
            return
        }
        offeredMatches.paths.insert(pick.path)
        matchHistory.paths.append(pick.path)
        // Keeps the one on the deck and the 10 before it.
        if matchHistory.paths.count > 11 { matchHistory.paths.removeFirst(matchHistory.paths.count - 11) }
        matchHistory.at = matchHistory.paths.count - 1
        loadMatch(pick, then: done)
    }

    /// Where a double-clicked track goes: the outgoing deck if it's empty, otherwise the incoming one.
    /// With **Pick track B for me** and nothing playing, the outgoing deck: the pick is track A.
    var incomingForLoading: Int { mix.decks[mix.outgoing].grid == nil || picksPartner ? mix.outgoing : mix.incoming }

    func playOutgoing() { mix.playOutgoing() }
    func togglePlay(_ i: Int) {
        if mix.previewing.contains(i) { mix.keepPreviewPlaying(deck: i); return }
        // A deck that has played to its end shows as stopped: PLAY starts it again.
        mix.decks[i].isPlaying && !mix.decks[i].hasEnded ? mix.pause(deck: i) : mix.play(deck: i)
    }
    func cueDown(_ i: Int) { mix.cueDown(deck: i) }
    func cueUp(_ i: Int) { mix.cueUp(deck: i) }
    func toggleSync() { mix.setSync(!mix.syncOn); syncOn = mix.syncOn }
    func cueIncoming(every beats: Double) {
        mix.cueIncoming(every: beats)
        // Past the old track's end, the new one starts after silence: nothing to blend with.
        let out = mix.decks[mix.outgoing]
        if let s = mix.incomingStartBeat, let g = out.grid, s >= g.beat(atSeconds: g.duration) {
            status = "Deck \(out.name) ends before that \(beats >= 32 ? "phrase" : "bar") line, so there's nothing left to blend with. Start the next handoff while it has a few phrases left."
        }
    }
    func stopAll() { mix.stopAll() }
    func toggleCue(_ i: Int) { mix.setCue(deck: i, !mix.cue[i]) }

    // Effects (see `MixEngine` in Effects.swift).
    func setFilter(_ i: Int, _ v: Double) { mix.setFilter(deck: i, v) }
    func toggleEcho(_ i: Int) { mix.setEcho(deck: i, !mix.decks[i].echoOn) }
    func setEchoBeats(_ i: Int, _ beats: Double) { mix.setEchoBeats(deck: i, beats) }
    func echoOut(_ i: Int) { mix.echoOut(deck: i) }
    func brake(_ i: Int) { mix.brake(deck: i) }
    func setSpeakerVolume(_ value: Double) {
        mix.setSpeakerVolume(value)
        UserDefaults.standard.set(mix.speakerVolume, forKey: SettingsKey.speakerVolume)
    }

    func setHeadphoneVolume(_ value: Double) {
        mix.setHeadphoneVolume(value)
        UserDefaults.standard.set(mix.headphoneVolume, forKey: SettingsKey.headphoneVolume)
    }

    func setOutputDelay(_ milliseconds: Int) {
        guard let timingPair, mix.canAdjustDelay else { return }
        mix.setOutputDelay(milliseconds: milliseconds)
        var offsets = UserDefaults.standard.dictionary(forKey: SettingsKey.outputDelays) as? [String: Int] ?? [:]
        offsets[timingPair] = mix.outputDelayMS == 0 ? nil : mix.outputDelayMS
        UserDefaults.standard.set(offsets, forKey: SettingsKey.outputDelays)
    }

    /// Follow the actual devices, including idle Bluetooth rejoins and default-output changes.
    private func refreshTiming() {
        if speakers != mix.speakers || headphones != mix.headphones {
            speakers = mix.speakers
            headphones = mix.headphones
            if let speakers, let headphones, mix.canAdjustDelay {
                let pair = "\(speakers.uid.utf8.count):\(speakers.uid)\(headphones.uid)"
                timingPair = pair
                let saved = UserDefaults.standard.dictionary(forKey: SettingsKey.outputDelays)
                mix.setOutputDelay(milliseconds: saved?[pair] as? Int ?? 0)
            } else {
                timingPair = nil
            }
        }
        if outputDelayMS != mix.outputDelayMS { outputDelayMS = mix.outputDelayMS }
        if testingTiming != mix.testingTiming { testingTiming = mix.testingTiming }
    }

    func setCueMix(_ v: Double) {
        mix.setCueMix(v)
        UserDefaults.standard.set(mix.cueMix, forKey: SettingsKey.cueMix)
    }

    /// Chooses the output devices by UID (nil speakers = the system default, nil headphones = none)
    /// and remembers them. Playing decks pause while the audio moves to the new devices.
    func setOutputs(speakers: String?, headphones: String?) {
        let ud = UserDefaults.standard
        ud.set(speakers, forKey: SettingsKey.speakersDevice)
        ud.set(headphones, forKey: SettingsKey.headphonesDevice)
        applyOutputs()
    }

    private func applyOutputs() {
        let ud = UserDefaults.standard
        let hp = ud.string(forKey: SettingsKey.headphonesDevice)
        mix.setOutputs(speakers: ud.string(forKey: SettingsKey.speakersDevice), headphones: hp)
        refresh()
    }
    /// Turns Auto on or off. Turning it off leaves the music playing; `note` replaces the status line.
    func setAuto(_ on: Bool, note: String? = nil) {
        guard on != autoOn else { return }
        autoOn = on
        if on { auto.start() } else {
            auto.stop()
            // The lesson carries on from here: tracks Auto loaded don't count as the user's own.
            tracker.restart(handoffs: handoffsScored, onDecks: Set(loadedPaths.compactMap { $0 }))
            observeLesson()
            status = note ?? "Auto is off. The music keeps playing; you're DJing again."
        }
        if on, let note { status = note }
    }
    /// Skip, while Auto runs: mix the next track in now rather than at the playing one's end
    /// (pressed again mid-blend, cut to it on the next bar). See `AutoDJ.skip`.
    func autoSkip() {
        guard autoOn, let note = auto.skip() else { return }
        status = note
    }
    /// Picks the artist for Auto's next song, or nil for any. A waiting track by someone else
    /// makes way for one by them.
    func setAutoNextArtist(_ a: String?) {
        autoNextArtist = a
        if autoOn { auto.nextArtistChanged() }
        status = a.map { "Auto: the next song will be by \($0)." } ?? "Auto: the next song can be by anyone."
    }
    /// Skip can do something: Auto is on and a track is playing.
    var canSkip: Bool { autoOn && decks.contains { $0.playing } }
    func playAll() { mix.playAll() }
    /// Play all would start something: a loaded deck is not playing.
    var canPlayAll: Bool { (0..<2).contains { loadedPaths[$0] != nil && !decks[$0].playing } }
    func setLane(_ b: Band, _ v: Double) { mix.setLane(b, v) }
    func flick(_ b: Band) { mix.flick(b, to: (mix.lanes[b] ?? 0) < 0.5 ? 1 : 0) }
    func setEQ(_ deck: Int, _ b: Band, _ v: Double) { mix.setEQ(deck: deck, band: b, v) }
    func setVolume(_ deck: Int, _ v: Double) { mix.setVolume(deck: deck, v) }
    func setCrossfader(_ v: Double) { mix.setCrossfader(v) }

    // MARK: Game mode and Free practice

    /// What's on now: the level's assists in Game mode, the user's own in Free practice.
    var assists: Set<Assist> { progression.setup.assists }
    func has(_ a: Assist) -> Bool { assists.contains(a) }

    /// Plays an open level in Game mode, and sets up practice tracks if it wants them and
    /// nothing is playing.
    func startLevel(_ n: Int) {
        changeProgression { $0.play(n) }
        lastReport = nil; lastOutcome = nil
        if progression.level.practiceTracks, !mix.decks.contains(where: { $0.isPlaying }) { setUpPractice() }
    }

    /// Game mode or Free practice.
    func setMode(_ mode: Progression.Mode) { changeProgression { $0.mode = mode } }

    /// Free practice: one technique to a level (any level; nothing is locked here).
    func setFreeLevel(_ level: SkillLevel) {
        if level.technique == .waveform { changeProgression { $0.waveform = level }; return }
        changeProgression { $0.freeSetup.ladder.set(level) }
    }

    /// Free practice: an assist on or off.
    func setFreeAssist(_ a: Assist, _ on: Bool) {
        changeProgression { if on { $0.freeSetup.assists.insert(a) } else { $0.freeSetup.assists.remove(a) } }
    }

    /// For people who already DJ: every level open.
    func passAllLevels() { changeProgression { $0.passAll() } }

    /// Back to level 1 with nothing counted.
    func resetLevels() { changeProgression { $0.reset() } }

    /// Changes the progression, saves it, and applies the setup it gives: the engine's ladder
    /// (which hands the sound over without a jump) and the controls shown.
    private func changeProgression(_ change: (inout Progression) -> Void) {
        let before = (progression.mode, progression.playing)
        change(&progression)
        saveProgression()
        // Another level, or back to Game mode: its lesson starts from the top.
        if before != (progression.mode, progression.playing) {
            tracker = LessonTracker(steps: progression.level.steps, handoffs: handoffsScored)
            lessonDone = 0
        }
        let ladder = progression.setup.ladder
        if ladder != mix.ladder {
            mix.setLadder(ladder)
            owners.removeAll()   // the controls on the phones change; nobody holds the new ones yet
        }
        refresh()
    }

    /// A handoff began: remember whether its new track was the user's own pick and fits.
    private func noteHandoffBegan() {
        scoringContext = HandoffContext(ownPick: !pickedByAssist[mix.incoming], fits: incomingFits)
    }

    /// The incoming track's tempo is within 6% of the outgoing one's and its key blends (or is unknown).
    private var incomingFits: Bool {
        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming]
        guard let ob = out.grid?.bpm, let ib = inc.grid?.bpm else { return false }
        guard Self.tempoFit(ib, to: ob) <= 0.06 else { return false }
        if let ka = out.key, let kb = inc.key { return MusicalKey.compatibility(ka, kb) <= 1 }
        return true
    }

    /// Ticks off the lesson's steps from what's happening now; passes the basics when its
    /// checklist is done.
    private func observeLesson() {
        guard progression.mode == .game else { return }
        let inc = mix.incoming, toB = inc == 1
        var o = LessonObservation()
        o.anyLoaded = mix.decks.contains { $0.grid != nil }
        o.anyPlaying = mix.decks.contains { $0.isPlaying }
        o.outgoingPlaying = mix.decks[mix.outgoing].isPlaying
        o.outgoingBeat = mix.outgoingBeat()
        o.incomingPath = mix.decks[inc].grid != nil ? loadedPaths[inc] : nil
        o.incomingOwnFittingPick = !pickedByAssist[inc] && incomingFits
        o.incomingPlaying = mix.decks[inc].isPlaying
        for b in Band.allCases { let x = mix.lanes[b] ?? 0; o.lanes[b] = toB ? x : 1 - x }
        o.handoffs = handoffsScored
        // While Auto DJs, only watching counts: what Auto does mustn't tick the user's own steps.
        if autoOn { o = LessonObservation() }
        o.autoHandoffs = autoHandoffs
        tracker.observe(o)
        if lessonDone != tracker.done { lessonDone = tracker.done }
        if tracker.complete, let outcome = progression.completeChecklist() {
            saveProgression()
            lastOutcome = outcome
            if case .passed(let level, let next) = outcome { levelUp = (level, next) }
        }
    }

    /// The level's lesson steps (for the lesson panel).
    var lessonSteps: [LessonStep] { tracker.steps }

    /// How far one tempo is from another, as a fraction, also trying half and double tempo.
    static func tempoFit(_ bpm: Double, to ref: Double) -> Double {
        guard ref > 0 else { return .infinity }
        return [bpm, bpm * 2, bpm / 2].map { abs($0 - ref) / ref }.min() ?? .infinity
    }

    /// A handoff ended: show its scorecard, and count it towards the level.
    private func record(_ r: HandoffReport) {
        // Auto's handoffs don't count towards levels; level 0 only asks to have watched one.
        guard !autoOn else { scoringContext = nil; autoHandoffs += 1; observeLesson(); return }
        let outcome = progression.record(r, scoringContext ?? HandoffContext(ownPick: false, fits: false))
        scoringContext = nil
        handoffsScored += 1
        observeLesson()   // ticks "finish"
        // The next handoff is a new run of the lesson; the track just mixed out doesn't count as new.
        tracker.restart(handoffs: handoffsScored, onDecks: Set(loadedPaths.compactMap { $0 }))
        lessonDone = 0
        lastReport = r
        lastOutcome = outcome
        if case .passed(let level, let next) = outcome { levelUp = (level, next) }
        saveProgression()
    }

    private func saveProgression() {
        UserDefaults.standard.set(progression.dictionary, forKey: SettingsKey.progression)
    }

    // MARK: Surfaces

    /// Which deck a surface controls, with two or more surfaces connected: its effects at every
    /// level, and its mixer channel at the mixer level, so one phone per deck gives each the whole screen.
    /// A choice that undoes the split (no device left on A, or none on B) turns **Split the mixer** off.
    func assign(_ deviceID: String, _ deck: DeckAssignment) {
        setDeck(deviceID, deck)
        if splitMixer, !isSplit { splitMixer = false }
    }

    private func setDeck(_ deviceID: String, _ deck: DeckAssignment) {
        assignments[deviceID] = deck
        if let i = devices.firstIndex(where: { $0.id == deviceID }) { devices[i].deck = deck }
    }

    /// One connected device controls deck A and another deck B (devices set to All have no deck).
    private var isSplit: Bool {
        let decked = devices.filter { $0.show != .all }
        return decked.contains { $0.deck == .a } && decked.contains { $0.deck == .b }
    }

    /// With **Split the mixer** on: give deck A and deck B to a device each. A device that already
    /// has one of them keeps it (a phone that reconnects keeps its deck); the rest go, in the order
    /// they connected, to devices on A + B or set to All (which then shows Both). More devices
    /// than two keep what they had.
    func applySplit() {
        guard splitMixer, devices.count >= 2 else { return }
        var taken: Set<DeckAssignment> = []
        var open: [String] = []
        for d in devices {
            if d.show != .all, d.deck != .both, !taken.contains(d.deck) { taken.insert(d.deck) } else { open.append(d.id) }
        }
        for deck in [DeckAssignment.a, .b] where !taken.contains(deck) {
            guard !open.isEmpty else { break }
            let id = open.removeFirst()
            if devices.first(where: { $0.id == id })?.show == .all { setShow(id, .both) }
            setDeck(id, deck)
        }
    }

    /// **Split the mixer** turned off: every device controls both decks again.
    private func unsplit() {
        for d in devices where d.deck != .both { setDeck(d.id, .both) }
    }

    /// What a surface shows, with two or more surfaces connected: its deck's mixer channel, its
    /// deck's effects, or both. The lanes and the crossfader show on one device only (`crossDevice`).
    func setShow(_ deviceID: String, _ show: SurfaceShow) {
        shows[deviceID] = show
        if let i = devices.firstIndex(where: { $0.id == deviceID }) { devices[i].show = show }
        if show == .all { crossChoice = deviceID }
    }

    /// Puts the lanes and the crossfader on this device; the others drop them.
    func putCrossControls(on deviceID: String) {
        crossChoice = deviceID
        if let i = devices.firstIndex(where: { $0.id == deviceID }), devices[i].show == .effects { setShow(deviceID, .both) }
    }

    /// The one device that shows the controls that move both decks at once: the lanes and the
    /// crossfader. Two devices showing them would just fight. It's the one the user chose, else
    /// the first connected that shows a mixer, else the first connected (someone must blend).
    var crossDevice: String? {
        let mixers = devices.filter { $0.show != .effects }
        if let c = crossChoice, mixers.contains(where: { $0.id == c && $0.show == .all }) { return c }
        if let all = devices.first(where: { $0.show == .all }) { return all.id }
        if let c = crossChoice, mixers.contains(where: { $0.id == c }) { return c }
        return (mixers.first ?? devices.first)?.id
    }

    /// Whether a connected device shows deck `i`'s mixer channel (its EQ and volume fader), so
    /// the Mac's blend panel can leave it out. One device alone shows both channels; with more,
    /// a device shows its deck's (or both, when assigned A + B) unless it shows only effects.
    func deviceShowsChannel(_ i: Int) -> Bool {
        if devices.count == 1 { return true }
        let deck: DeckAssignment = i == 0 ? .a : .b
        return devices.contains { $0.show == .all || ($0.show != .effects && ($0.deck == .both || $0.deck == deck)) }
    }

    /// Whether a connected device shows the lanes and the crossfader (one always does, see `crossDevice`).
    var deviceShowsCrossControls: Bool { crossDevice != nil }

    /// The connected device set to **All**, which has both decks' transport (PLAY, SYNC, Next
    /// bar / phrase, Previous / Next match), so the deck cards leave those buttons out.
    var transportDevice: SurfaceDevice? { devices.first { $0.show == .all } }

    /// The connected device that shows deck `i`'s effects (filter, echo, echo out, brake), if
    /// any, so the deck card can leave them out. Follows the phone page: one device alone shows
    /// both decks'; with more, a device shows its deck's (or both, when A + B) unless it shows
    /// only the mixer. At the handoff level a device set to Mixer without the lanes has no
    /// channel to show, so it shows its deck's effects instead.
    func deviceShowingEffects(_ i: Int) -> SurfaceDevice? {
        if devices.count == 1 { return devices[0] }
        let deck: DeckAssignment = i == 0 ? .a : .b
        let cross = crossDevice
        return devices.first { d in
            let show: SurfaceShow = ladder.blend != .mixer && d.id != cross && d.show == .mixer ? .effects : d.show
            return d.show == .all || (show != .mixer && (d.deck == .both || d.deck == deck))
        }
    }

    private func hello(_ client: ControlServer.ClientID, deviceID: String, kind: String) {
        // The same phone on a new connection (it reconnected before the old one was noticed
        // dead): free whatever the old connection held, or those controls would ignore it.
        for old in devices where old.id == deviceID && old.client != client {
            for (c, owner) in owners where owner == old.client { owners[c] = nil }
        }
        devices.removeAll { $0.client == client || $0.id == deviceID }
        let same = devices.filter { $0.name == kind || $0.name.hasPrefix(kind + " ") }.count
        devices.append(SurfaceDevice(id: deviceID, client: client, name: same == 0 ? kind : "\(kind) \(same + 1)",
                                     deck: assignments[deviceID] ?? .both, show: shows[deviceID] ?? .both))
        applySplit()
    }

    private func handle(_ id: ControlServer.ClientID, _ msg: [String: Any]) {
        let band = (msg["band"] as? String).flatMap(Band.init(rawValue:))
        // Mixer messages name the deck as 0/1 or "A"/"B".
        let deck = (msg["deck"] as? Int) ?? (msg["deck"] as? String).flatMap { ["A": 0, "B": 1][$0.uppercased()] }
        // Touch ownership: `grab` / `release` name a control id, or a lane's band.
        let control = (msg["control"] as? String) ?? band?.rawValue
        func free(_ c: String?) -> Bool { c.map { owners[$0] == nil || owners[$0] == id } ?? true }
        let deckName = deck.map { $0 == 0 ? "A" : "B" } ?? ""
        switch msg["t"] as? String {
        case "grab":
            if let control, owners[control] == nil { owners[control] = id }
        case "release":
            if let control, owners[control] == id { owners[control] = nil }
        case "lane":
            if let band, let v = msg["v"] as? Double, free(band.rawValue) {
                mix.setLane(band, v)
            }
        case "flick":
            if let band, let to = msg["to"] as? Double { mix.flick(band, to: to) }
        case "stable":
            mix.backToStable()
        // The transport of a device set to All.
        case "toggle":
            if let deck { togglePlay(deck) }
        case "sync":
            toggleSync()
        case "match":
            cueMatch()
        case "prevMatch":
            previousMatch()
        case "playAll":
            if canPlayAll { playAll() }
        case "stopAll":
            stopAll()
        case "skip":
            autoSkip()
        case "play":
            mix.play(deck: mix.outgoing)
        case "cue":
            cueIncoming(every: (msg["every"] as? Double) ?? 32)
        case "eq":
            if let deck, let band, let v = msg["v"] as? Double, free("eq:\(deckName):\(band.rawValue)") {
                mix.setEQ(deck: deck, band: band, v)
            }
        case "volume":
            if let deck, let v = msg["v"] as? Double, free("vol:\(deckName)") { mix.setVolume(deck: deck, v) }
        case "xfade":
            if let v = msg["v"] as? Double, free("xfade") { mix.setCrossfader(v) }
        case "filter":
            if let deck, let v = msg["v"] as? Double, free("filter:\(deckName)") { mix.setFilter(deck: deck, v, glide: true) }
        case "echo":
            if let deck, let on = msg["on"] as? Bool { mix.setEcho(deck: deck, on) }
        case "echoBeats":
            if let deck, let b = msg["beats"] as? Double, [0.5, 1, 2].contains(b) { mix.setEchoBeats(deck: deck, b) }
        case "echoOut":
            if let deck { mix.echoOut(deck: deck) }
        case "brake":
            if let deck { mix.brake(deck: deck) }
        case "hello":
            if let device = msg["device"] as? String, !device.isEmpty {
                hello(id, deviceID: String(device.prefix(64)), kind: String(((msg["kind"] as? String) ?? "Phone").prefix(24)))
            }
        case "assign":
            if let device = devices.first(where: { $0.client == id }),
               let raw = msg["deck"] as? String, let a = DeckAssignment(rawValue: raw) { assign(device.id, a) }
        case "show":
            if let device = devices.first(where: { $0.client == id }),
               let raw = msg["show"] as? String, let v = SurfaceShow(rawValue: raw) { setShow(device.id, v) }
        case "crossHere":
            if let device = devices.first(where: { $0.client == id }) { putCrossControls(on: device.id) }
        case "disconnect":
            for (b, owner) in owners where owner == id { owners[b] = nil }
            devices.removeAll { $0.client == id }
        default:
            break
        }
    }

    private func refresh() {
        outgoing = mix.outgoing
        if plannedEntry != mix.plannedEntry { plannedEntry = mix.plannedEntry }
        lanes = mix.lanes
        if eq != mix.eq { eq = mix.eq }
        if volumes != mix.volumes { volumes = mix.volumes }
        if crossfader != mix.crossfader { crossfader = mix.crossfader }
        if ladder != mix.ladder { ladder = mix.ladder }
        if cue != mix.cue { cue = mix.cue }
        if cueMix != mix.cueMix { cueMix = mix.cueMix }
        if speakerVolume != mix.speakerVolume { speakerVolume = mix.speakerVolume }
        if headphoneVolume != mix.headphoneVolume { headphoneVolume = mix.headphoneVolume }
        if outputIssue != mix.outputIssue { outputIssue = mix.outputIssue }
        refreshTiming()
        for i in 0..<2 {
            let d = mix.decks[i]
            decks[i].title = d.title
            decks[i].artist = d.artist
            decks[i].key = d.key
            decks[i].bpm = d.playingBPM
            // A deck that has played to its end runs on in silence (its clock still counts): stopped.
            decks[i].playing = d.isPlaying && !d.hasEnded
            decks[i].paused = d.pausedBeat != nil
            decks[i].atCue = !decks[i].playing && d.pausedBeat == nil
            decks[i].filter = d.filter
            decks[i].echoOn = d.echoOn
            decks[i].echoBeats = d.echoBeats
            decks[i].echoingOut = d.echoingOut
            decks[i].braking = d.braking
        }
        // No hover tooltips while either deck plays.
        let playing = mix.decks.contains { $0.isPlaying && !$0.hasEnded }
        if TooltipCenter.shared.quiet != playing { TooltipCenter.shared.quiet = playing }
    }

    private func tick() {
        mix.syncTick(interval: 1.0 / 30)
        if autoOn { auto.tick() }
        if scoring != mix.coach.active {
            scoring = mix.coach.active
            if scoring { noteHandoffBegan() }
        }
        observeLesson()
        let b = mix.outgoingBeat()
        if (b == nil) != (beat == nil) || b.map({ Int($0 * 4) }) != beat.map({ Int($0 * 4) }) { beat = b }
        // A deck that plays to its end shows as stopped: keep the play state honest.
        for i in 0..<2 where decks[i].playing != (mix.decks[i].isPlaying && !mix.decks[i].hasEnded) { refresh() }
        updateKeepAwake()

        if pageCheckTicks % 60 == 0 {
            if let v = server?.pageVersion() { pageVersion = v }
            refreshConnectURL()
        }
        pageCheckTicks += 1

        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming], cross = crossDevice
        var state: [String: Any] = [
            "t": "state",
            "out": out.name, "in": inc.name,
            "lanes": Dictionary(uniqueKeysWithValues: mix.lanes.map { ($0.key.rawValue, $0.value) }),
            "owners": owners,
            "decks": mix.decks.map { d -> [String: Any] in
                ["name": d.name, "title": d.title, "artist": d.artist, "bpm": d.playingBPM ?? 0, "playing": d.isPlaying && !d.hasEnded, "loaded": d.grid != nil, "beat": d.currentBeat() ?? -1,
                 // Effects: filter −1…1, echo on, its repeat in beats, an echo out or a brake under way.
                 "fx": ["filter": d.filter, "echo": d.echoOn, "echoBeats": d.echoBeats, "echoOut": d.echoingOut, "brake": d.braking]]
            },
            "surfaces": surfaces,
            // For a device set to All: SYNC, whether Cue a match is on, and what can be pressed now.
            "transport": ["sync": mix.syncOn, "match": has(.cueMatch), "canMatch": canCueMatch,
                          "canPrev": canPreviousMatch, "canPlayAll": canPlayAll,
                          "auto": autoOn, "canSkip": canSkip] as [String: Any],
            // The phone page's version: a surface served an older one reloads itself.
            "page": pageVersion,
            // Each surface finds itself by its device id: [{"id", "name", "deck": "A" | "B" | "both",
            // "show": "both" | "mixer" | "effects", "cross": shows the lanes and crossfader}].
            "devices": devices.map { ["id": $0.id, "name": $0.name, "deck": $0.deck.rawValue, "show": $0.show.rawValue,
                                      "cross": $0.id == cross] },
            // Mixer: EQ per deck (0 kill, 0.5 unity, 1 +6 dB), channel faders, crossfader.
            "eq": mix.eq.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) },
            "volume": mix.volumes,
            "xfade": mix.crossfader,
            // The learning ladder: {"blend": "handoff" | "mixer", "timing": "snap" | "free", "tempo": "sync"}.
            "ladder": mix.ladder.dictionary,
            // Game mode ("game", with its "level") or Free practice ("free").
            "mode": progression.mode.rawValue,
            "level": progression.playing,
        ]
        if let b { state["beat"] = b; state["bpm"] = out.playingBPM ?? 0 }
        if let start = mix.incomingStartBeat, let b, b < start { state["startsIn"] = start - b }
        server?.broadcast(state)
    }

    private func updateKeepAwake() {
        let want = SettingsKey.bool(SettingsKey.keepAwake, default: true) && mix.decks.contains { $0.isPlaying }
        if want, awakeActivity == nil {
            awakeActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "A deck is playing")
        } else if !want, let a = awakeActivity {
            ProcessInfo.processInfo.endActivity(a)
            awakeActivity = nil
        }
    }
}

/// Which deck a surface controls: its effects, and at the mixer level its channel.
enum DeckAssignment: String, CaseIterable {
    case a = "A", both, b = "B"
    var label: String { self == .both ? "A + B" : rawValue }
}

/// What a connected device shows, with two or more connected.
enum SurfaceShow: String, CaseIterable {
    case mixer, both, effects
    /// The whole controller (for a big iPad): both decks' transport, the lanes or the mixer, and
    /// both decks' effects. It takes the lanes and the crossfader, and has no deck of its own.
    case all
    var label: String { self == .both ? "Both" : rawValue.capitalized }
}
