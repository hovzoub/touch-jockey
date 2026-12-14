import Foundation

/// A beginner's helper that a game level takes away once the skill behind it is learnt.
///
/// Each is a "crutch": it does part of the DJ's job for them. Game levels switch them off one
/// by one; Free practice lets the user switch each on or off.
public enum Assist: String, CaseIterable, Codable {
    /// The **Cue a match** button loads a track that blends with the playing one.
    case cueMatch
    /// The library colours each track's tempo (**Fit**) and key against the playing track.
    case libraryHints
    /// The line-up view shows a suggested start spot for the waiting track.
    case startSuggestion
    /// The **CUE** buttons (set a cue point and preview from it). Not a crutch but a real
    /// control, held back until the basics are in place so the decks stay simple.
    case cueButtons
    /// With nothing playing, a track the user picks becomes **track A** on the outgoing deck, and
    /// TJ cues a track that blends with it (**track B**) on the other deck, both ready to mix.
    case pickPartner
}

/// Everything a session is set up with: the ladder levels and the assists that are on.
public struct Setup: Equatable {
    public var ladder: SkillLadder
    public var assists: Set<Assist>

    public init(ladder: SkillLadder = SkillLadder(), assists: Set<Assist> = Set(Assist.allCases)) {
        self.ladder = ladder
        self.assists = assists
    }

    /// Beginner ladder, every assist on.
    public static let everything = Setup()

    public func has(_ a: Assist) -> Bool { assists.contains(a) }
}

/// One level of Game mode: the skill it teaches, how it's set up, and what passes it.
public struct GameLevel: Equatable {
    /// What has to be shown to pass the level: this many clean handoffs, and, if `ownFittingPick`,
    /// each with a track the user picked themselves that fits the playing one. No handoffs:
    /// the level passes when its lesson's steps are all done once.
    public struct Goal: Equatable {
        public var handoffs: Int
        public var ownFittingPick: Bool
        public var isChecklist: Bool { handoffs == 0 }
    }

    /// 0, 1, 2…
    public let number: Int
    public let title: String
    /// The guide chapter with the full explanation (its file name without ".md").
    public let guideChapter: String
    public let ladder: SkillLadder
    public let assists: Set<Assist>
    public let goal: Goal
    /// The lesson: what the skill is, in a sentence or two (markdown).
    public let intro: String
    /// The lesson's steps, ticked off as the user does them (one run per handoff).
    public let steps: [LessonStep]
    /// Starting the level sets up two practice tracks, as Go practice does.
    public let practiceTracks: Bool

    /// The levels in order. Each takes away a crutch or adds a real skill.
    public static let all: [GameLevel] = {
        var free = SkillLadder(); free.set(.free)
        let helpers: Set<Assist> = [.cueMatch, .libraryHints, .startSuggestion]
        func step(_ text: String, _ t: LessonTrigger) -> LessonStep { LessonStep(text: text, trigger: t) }
        let start = step("Press **Next phrase** to start it", .nextStarted)
        let highsMids = step("Slide **HIGH** and **MID** across to the new track", .highsMids)
        let finish = step("Finish: every lane on the new track", .finished)
        let ownPick = step("Pick a track with a green **Fit** and **Key**, and load it on the incoming deck", .ownFittingPick)
        return [
            GameLevel(number: 0, title: "The basics", guideChapter: "03-beats-bars-phrases",
                      ladder: SkillLadder(), assists: helpers, goal: Goal(handoffs: 0, ownFittingPick: false),
                      intro: "First, watch one. **Auto** DJs by itself: it picks a track that blends and mixes it in, the highs first, then the mids, then the bass on a downbeat.\n\nDance music is built from **beats**, **bars** of 4 beats, and **phrases** of 8 bars. Tracks change on phrase lines, and that's where DJs mix.",
                      steps: [step("Press **Auto** and watch it mix one track into the next. Then press **Auto** again to take over", .autoWatched),
                              step("Load a track: double-click one in the library", .trackLoaded),
                              step("Press **Space** to play it", .playing),
                              step("Count along through a whole **phrase**, 8 bars of 4 beats, from one phrase line to the next", .phraseHeard),
                              step("Load a second track: double-click another one", .nextLoaded),
                              step("Press **Next phrase** on it: it starts on the next phrase line, silent until you move the lanes", .nextStarted)],
                      practiceTracks: false),
            GameLevel(number: 1, title: "First handoff", guideChapter: "04-first-transition",
                      ladder: SkillLadder(), assists: helpers.union([.pickPartner]), goal: Goal(handoffs: 3, ownFittingPick: false),
                      intro: "A **handoff** moves the music from one track to the other, band by band, with the three lanes. Bring the highs and mids over first, then swap the bass on a phrase line.",
                      steps: [step("Pick track A from the library: TJ cues a track that blends on the other deck. Or press **Next match**", .nextLoaded),
                              start, highsMids,
                              step("Flick **LOW** across: the bass swap. It lands on the next bar", .bassSwap),
                              finish],
                      practiceTracks: true),
            GameLevel(number: 2, title: "Choose the next track", guideChapter: "05-choosing-tracks",
                      ladder: SkillLadder(), assists: [.libraryHints, .startSuggestion], goal: Goal(handoffs: 5, ownFittingPick: true),
                      intro: "Now you pick the next track. In the library, a green **Fit** dot means a similar tempo, and a green or gold **Key** means it blends.",
                      steps: [ownPick, start, highsMids,
                              step("Flick **LOW** across on a phrase line", .bassSwap), finish],
                      practiceTracks: true),
            GameLevel(number: 3, title: "Time it yourself", guideChapter: "06-timing-yourself",
                      ladder: free, assists: [.libraryHints, .startSuggestion, .cueButtons], goal: Goal(handoffs: 5, ownFittingPick: true),
                      intro: "Bass swaps now land **the moment you flick**. Count the bars along with the music, and flick on the ONE of a new phrase, a touch early rather than late.",
                      steps: [ownPick, start, highsMids,
                              step("Count the bars, and flick **LOW** on the ONE of a phrase", .bassSwap), finish],
                      practiceTracks: true),
            GameLevel(number: 4, title: "Read the keys", guideChapter: "05-choosing-tracks",
                      ladder: free, assists: [.cueButtons], goal: Goal(handoffs: 5, ownFittingPick: true),
                      intro: "The library no longer colours tracks for you. Compare the **BPM** (within about 6%) and the **Camelot key** (the same number, one either side, or the other letter) yourself.",
                      steps: [step("Read the BPM and key, and load a track that fits on the incoming deck", .ownFittingPick),
                              step("Start it: plan it in **Line up**, or press **Next phrase**", .nextStarted),
                              highsMids, step("Flick **LOW** on the ONE of a phrase", .bassSwap), finish],
                      practiceTracks: true),
        ]
    }()

    /// Levels still to come, shown locked at the end of the path.
    public static let comingLater = ["The mixer", "Beatmatching by ear", "Cue points and loops"]

    public static func level(_ n: Int) -> GameLevel { all[min(max(n, 0), all.count - 1)] }

    /// The highest level number.
    public static var last: Int { all.count - 1 }

    /// What this level adds compared with the one before it, and what it takes away.
    public var changes: (added: [Assist], removed: [Assist], ladder: [SkillLevel]) {
        guard number > 0 else { return ([], [], []) }
        let before = GameLevel.level(number - 1)
        let removed = Assist.allCases.filter { before.assists.contains($0) && !assists.contains($0) }
        let added = Assist.allCases.filter { !before.assists.contains($0) && assists.contains($0) }
        let steps = Technique.allCases.map { self.ladder[$0] }.filter { before.ladder[$0.technique] != $0 }
        return (added, removed, steps)
    }
}

/// What the app knew about a handoff's new track when the handoff began.
public struct HandoffContext: Equatable {
    /// The user picked it (not Cue a match, not Go practice).
    public var ownPick: Bool
    /// Its tempo is within 6% of the playing track's and its key blends (Camelot ±1, or unknown).
    public var fits: Bool

    public init(ownPick: Bool, fits: Bool) { self.ownPick = ownPick; self.fits = fits }
}

/// Where the user is: Game mode or Free practice, the levels they've reached, and their
/// Free practice setup. Saved in UserDefaults (`dictionary`).
///
/// In Game mode only handoffs on the highest level reached count towards passing it; earlier
/// levels can be replayed, crutches and all, for fun. Free practice never counts.
public struct Progression: Equatable {
    public enum Mode: String { case game, free }

    /// How a scored handoff counted.
    public enum Outcome: Equatable {
        /// Counted towards `level`: `count` of `goal`.
        case counted(level: Int, count: Int, goal: Int)
        /// Passed `level`; `next` is now open (nil: that was the last level).
        case passed(level: Int, next: Int?)
        /// Didn't count, and why.
        case notCounted(String)
    }

    public var mode: Mode = .game
    /// The highest level open (0 is the basics).
    public private(set) var reached = 0
    /// The level being played (at most `reached`).
    public private(set) var playing = 0
    /// Handoffs counted towards each level's goal.
    public private(set) var counts: [Int: Int] = [:]
    /// Every level passed (the last one included).
    public private(set) var finished = false
    /// Free practice: the user's own ladder and assists.
    public var freeSetup = Setup.everything
    /// How to show the waveform. A display choice, so it applies in both modes.
    public var waveform: SkillLevel = .single

    public init() {}

    public var level: GameLevel { GameLevel.level(playing) }

    /// What the session runs with now.
    public var setup: Setup {
        var s = mode == .free ? freeSetup : Setup(ladder: level.ladder, assists: level.assists)
        s.ladder.set(waveform)
        return s
    }

    public func count(_ level: Int) -> Int { counts[level] ?? 0 }

    public func passed(_ level: Int) -> Bool { level < reached || (level == reached && finished) }

    /// Plays an open level (Game mode).
    public mutating func play(_ n: Int) {
        mode = .game
        playing = min(max(0, n), reached)
    }

    /// Opens every level, for people who already DJ.
    public mutating func passAll() {
        reached = GameLevel.last
        finished = true
        playing = reached
    }

    /// Back to the start with nothing counted (Free practice setup kept).
    public mutating func reset() {
        reached = 0; playing = 0; counts = [:]; finished = false
    }

    /// The lesson's checklist was completed. Passes a checklist level (the basics), if it's
    /// the one being played at the top; nil otherwise.
    public mutating func completeChecklist() -> Outcome? {
        guard mode == .game, playing == reached, !finished, level.goal.isChecklist else { return nil }
        return pass()
    }

    private mutating func pass() -> Outcome {
        let done = playing
        if reached < GameLevel.last {
            reached += 1
            return .passed(level: done, next: reached)
        }
        finished = true
        return .passed(level: done, next: nil)
    }

    /// Counts a scored handoff, if it can count.
    public mutating func record(_ r: HandoffReport, _ c: HandoffContext) -> Outcome {
        guard mode == .game else { return .notCounted("Free practice: handoffs here don't count towards levels.") }
        guard playing == reached else {
            return .notCounted("You're replaying level \(playing): only level \(reached) counts.")
        }
        guard !finished else { return .notCounted("You've passed every level. New levels are coming.") }
        guard !level.goal.isChecklist else { return .notCounted("Level \(playing) passes with its checklist, not handoffs.") }
        guard r.clean else { return .notCounted("Not clean, so it doesn't count towards level \(playing) yet.") }
        let goal = level.goal
        if goal.ownFittingPick {
            guard c.ownPick else {
                return .notCounted("Go practice or Cue a match chose this track. Pick one yourself for it to count.")
            }
            guard c.fits else {
                return .notCounted("Its tempo or key didn't fit the playing track, so it doesn't count. Look for a green Fit and key.")
            }
        }
        let n = count(playing) + 1
        counts[playing] = n
        guard n >= goal.handoffs else { return .counted(level: playing, count: n, goal: goal.handoffs) }
        return pass()
    }

    // MARK: Storage

    /// `{"mode": "game", "reached": 2, "playing": 2, "counts": {"1": 3}, "finished": false,
    ///   "freeLadder": {...}, "freeAssists": ["cueMatch", …], "waveform": "single"}`
    public var dictionary: [String: Any] {
        ["mode": mode.rawValue, "reached": reached, "playing": playing, "finished": finished,
         "counts": Dictionary(uniqueKeysWithValues: counts.map { (String($0.key), $0.value) }),
         "freeLadder": freeSetup.ladder.dictionary, "freeAssists": freeSetup.assists.map(\.rawValue).sorted(),
         "waveform": waveform.rawValue]
    }

    public init(dictionary d: [String: Any]) {
        mode = (d["mode"] as? String).flatMap(Mode.init) ?? .game
        reached = min(max(0, d["reached"] as? Int ?? 0), GameLevel.last)
        playing = min(max(0, d["playing"] as? Int ?? reached), reached)
        finished = d["finished"] as? Bool ?? false
        for (k, v) in d["counts"] as? [String: Int] ?? [:] { if let n = Int(k) { counts[n] = v } }
        freeSetup = Setup(ladder: SkillLadder(dictionary: d["freeLadder"] as? [String: String] ?? [:]),
                          assists: Set((d["freeAssists"] as? [String] ?? Assist.allCases.map(\.rawValue)).compactMap(Assist.init)))
        waveform = (d["waveform"] as? String).flatMap(SkillLevel.init).flatMap { $0.technique == .waveform ? $0 : nil } ?? .single
    }

    /// From the settings saved before Game mode: the ladder the user had picked and their old
    /// unlocks (`{"cleanHandoffs": 7, "earned": ["freeTiming"], "unlockEverything": false}`).
    /// Their ladder becomes their Free practice setup; Free timing earned means level 3 is open.
    public static func migrating(ladder: [String: String], oldProgress p: [String: Any]?) -> Progression {
        var g = Progression()
        let old = SkillLadder(dictionary: ladder)
        g.freeSetup = Setup(ladder: old)
        g.waveform = old.waveform
        if p?["unlockEverything"] as? Bool == true {
            g.passAll()
        } else if (p?["earned"] as? [String] ?? []).contains("freeTiming") || old.timing == .free {
            g.reached = 3; g.playing = 3
        }
        // Someone already on the mixer was practising their own way: keep them there.
        if old.blend == .mixer { g.mode = .free }
        return g
    }
}
