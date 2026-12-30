import AppKit
import SwiftUI
import TJCore

@main
struct TouchJockeyApp: App {
    @StateObject private var model = AppModel()
    @AppStorage(UIScale.key) private var uiScale: Double = 1
    @AppStorage(infoTipsKey) private var showInfoTips = true

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("Touch Jockey") {
            ContentView()
                .id(uiScale)          // rebuild every view so all text picks up the new size
                .environmentObject(model)
                .environmentObject(model.library)
                .environmentObject(model.getSongs)
                .frame(minWidth: 1240, minHeight: 760)
                .preferredColorScheme(.dark)
                // Outside .id(uiScale), so changing the text size from Settings doesn't close and reopen it.
                .sheet(isPresented: $model.showSettings) {
                    SettingsView()
                        .id(uiScale)
                        .environmentObject(model)
                        .environmentObject(model.library)
                        .environmentObject(model.getSongs)
                        .preferredColorScheme(.dark)
                }
                .sheet(isPresented: $model.showGuide) {
                    GuideView().id(uiScale).environmentObject(model).preferredColorScheme(.dark)
                }
                .sheet(isPresented: $model.showArtistPicker) {
                    ArtistPickerView().id(uiScale).environmentObject(model).preferredColorScheme(.dark)
                }
                // A level just passed.
                .sheet(isPresented: Binding(get: { model.levelUp != nil }, set: { if !$0 { model.levelUp = nil } })) {
                    if let up = model.levelUp {
                        LevelUpView(level: up.level, next: up.next).id(uiScale).environmentObject(model).preferredColorScheme(.dark)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button(model.recording.active ? "Stop Recording Set" : "Record Set") { model.toggleRecording() }
                    .keyboardShortcut("r")
                    .disabled(model.testingTiming || model.recording == .saving || model.recording == .starting
                              || (model.showStart && !model.recording.active))
                Button("Show Recorded Sets in Finder") { model.showSets() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.openSettings() }
                    .keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Button("Touch Jockey Guide") { model.showGuide = true }
                    .keyboardShortcut("?")
            }
            CommandGroup(after: .appInfo) {
                Button("Restart Touch Jockey") { AppRestart.relaunch() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
            }
            CommandGroup(after: .toolbar) {
                Button("Start Screen") { model.showStart = true }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Skip to the Next Track") { model.autoSkip() }
                    .keyboardShortcut(.rightArrow)
                    .disabled(!model.autoOn)
                Divider()
                Button("Bigger Text") { uiScale = UIScale.stepped(uiScale, by: 0.1) }
                    .keyboardShortcut("+")
                Button("Smaller Text") { uiScale = UIScale.stepped(uiScale, by: -0.1) }
                    .keyboardShortcut("-")
                Button("Actual Size") { uiScale = 1 }
                    .keyboardShortcut("0")
                Divider()
                Toggle("Show Help Icons", isOn: $showInfoTips)
            }
        }
        .windowResizability(.contentMinSize)
    }
}

// MARK: - Restart

/// Quits and reopens the app, picking up a freshly built bundle.
enum AppRestart {
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to exit, then open the bundle again.
        task.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.1; done; open \"$0\"", path]
        try? task.run()
        // macOS refuses to quit while a sheet is open (the Settings sheet, where the Restart
        // button lives), so close every sheet first, then quit; force it if quitting still stalls.
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSApplication.shared.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exit(0) }
        }
    }
}

// MARK: - Text size

/// App-wide text scale, changed with ⌘+ / ⌘− / ⌘0 and remembered between launches.
enum UIScale {
    static let key = "uiScale"
    static let range: ClosedRange<Double> = 0.8...1.6
    static var current: CGFloat { CGFloat(UserDefaults.standard.object(forKey: key) as? Double ?? 1) }

    /// One step bigger or smaller, rounded to a whole 10% and kept in range.
    static func stepped(_ value: Double, by delta: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, ((value + delta) * 10).rounded() / 10))
    }
}

/// The level-up screen: the level just passed, and what the next one adds and takes away.
struct LevelUpView: View {
    @EnvironmentObject var m: AppModel
    let level: Int
    let next: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "star.fill").foregroundColor(TJ.gold)
                Cap(text: "Level \(level) passed")
            }
            if let n = next {
                let lv = GameLevel.level(n), ch = lv.changes
                Text("Level \(n): \(lv.title)").font(.tj(20, weight: .heavy))
                if !ch.ladder.isEmpty || !ch.added.isEmpty {
                    change("New", TJ.mint, ch.ladder.map { "\($0.title): \($0.line)" } + ch.added.map { "\($0.title): \($0.line)" })
                }
                if !ch.removed.isEmpty {
                    change("Gone", TJ.rose, ch.removed.map { "\($0.title): \($0.line)" })
                }
                Text("To pass it: \(lv.goalText).").font(.tj(12.5)).foregroundColor(TJ.mute)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Stay on level \(level)") { m.levelUp = nil }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
                    Button("Start level \(n)") { m.levelUp = nil; m.startLevel(n) }
                        .tjButton(TJ.gold, filled: true).keyboardShortcut(.defaultAction)
                }
            } else {
                Text("You've passed every level").font(.tj(20, weight: .heavy))
                Text("More levels are coming: the mixer, beatmatching by ear, and cue points and loops. Until then, set things up your way in **Free practice**, or replay any level.")
                    .font(.tj(12.5)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Close") { m.levelUp = nil }.tjButton(TJ.gold, filled: true).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
        .modalStyle(TJ.gold)
    }

    private func change(_ title: String, _ color: Color, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.tj(10.5, weight: .heavy)).tracking(1).foregroundColor(color)
            ForEach(lines, id: \.self) { line in
                Text("• " + line).font(.tj(12.5)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension Font {
    /// The app's font at a base size, scaled by the text-size setting.
    static func tj(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * UIScale.current, weight: weight)
    }
}

// MARK: - Palette (matches the web surface)

enum TJ {
    static let bg = Color(red: 0.043, green: 0.047, blue: 0.059)
    static let panel = Color(red: 0.082, green: 0.090, blue: 0.110)
    static let mute = Color(red: 0.545, green: 0.565, blue: 0.612)
    static let a = Color(red: 0.361, green: 0.722, blue: 1.0)
    static let b = Color(red: 1.0, green: 0.604, blue: 0.239)
    static let gold = Color(red: 1.0, green: 0.769, blue: 0.302)
    static let mint = Color(red: 0.357, green: 0.890, blue: 0.690)
    static let lav = Color(red: 0.769, green: 0.608, blue: 1.0)
    static let sky = Color(red: 0.561, green: 0.816, blue: 1.0)
    static let rose = Color(red: 1.0, green: 0.373, blue: 0.561)
    static func band(_ b: Band) -> Color {
        switch b {
        case .high: return Color(red: 0.561, green: 0.816, blue: 1.0)
        case .mid: return lav
        case .low: return Color(red: 1.0, green: 0.373, blue: 0.561)
        }
    }
    static func deck(_ i: Int) -> Color { i == 0 ? a : b }
}

struct Panel<Content: View>: View {
    var color: Color
    /// Stretch to the height the parent offers (used to match neighbouring panels).
    var fillHeight = false
    /// Top and bottom padding: less for a panel that is a single row.
    var vPad: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(.horizontal, 14).padding(.vertical, vPad)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(TJ.panel)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(color, lineWidth: 2))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Buttons

/// The app's button: a bright outline in one colour, or filled for the main action.
/// Slightly brighter on hover, tinted when pressed, dimmed when disabled.
struct TJButtonStyle: ButtonStyle {
    var color: Color
    var filled: Bool
    /// Smaller text and padding, for buttons that sit beside other content (a deck card's Tag and Crate).
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        TJButtonBody(configuration: configuration, color: color, filled: filled, compact: compact)
    }

    fileprivate struct TJButtonBody: View {
        let configuration: Configuration
        let color: Color
        let filled: Bool
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(.tj(compact ? 10.5 : 12, weight: .semibold))
                .foregroundColor(filled ? .black : color)
                .padding(.horizontal, compact ? 6 : 12)
                .padding(.vertical, compact ? 2.5 : 5)
                .background(
                    RoundedRectangle(cornerRadius: 6).fill(
                        filled ? color.opacity(pressed ? 0.75 : hover ? 0.92 : 1)
                               : color.opacity(pressed ? 0.28 : hover ? 0.14 : 0.04)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: compact ? 1.5 : 2))
                .opacity(enabled ? 1 : 0.35)
                .contentShape(Rectangle())
                .onHover { hover = $0 && enabled }
                .cursor(.pointingHand, enabled: enabled)
                .animation(.easeOut(duration: 0.08), value: pressed)
        }
    }
}

extension View {
    func tjButton(_ color: Color = TJ.sky, filled: Bool = false, compact: Bool = false) -> some View {
        buttonStyle(TJButtonStyle(color: color, filled: filled, compact: compact))
    }

    /// Pop-ups and sheets: dark background with a bright border so they stand out from the window behind.
    func modalStyle(_ color: Color) -> some View {
        background(TJ.bg)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color, lineWidth: 2.5))
    }
}

/// The status line's **Auto** button: the left part turns Auto on and off, the arrow opens the
/// vibe menu (the genres it keeps to). One outline round both, like a split button.
struct AutoButton: View {
    @EnvironmentObject var m: AppModel
    let menu: () -> Void

    var body: some View {
        let on = m.autoOn, c = TJ.mint, vibe = !m.autoGenres.isEmpty
        HStack(spacing: 0) {
            Button { m.setAuto(!on) } label: { Label("Auto", systemImage: "wand.and.stars") }
                .buttonStyle(Segment(color: c, filled: on))
                .tip(on
                     ? "**Auto is on**: Touch Jockey picks the next track and mixes it in by itself.\n\nClick to take over again. The music keeps playing."
                     : "**Auto**: let Touch Jockey DJ by itself, for when you'd rather listen.\n\nIt picks tracks that blend (from the crate or tag you're showing, or your whole library), keeping to the genre of what's playing, and mixes each one in over the end of the last, fitting the blend to the two tracks' intros and outros. Its handoffs don't count towards levels.\n\nIt stays on until you click it again, even if you stop the music: press play and it takes over.")
            Rectangle().fill(on ? Color.black.opacity(0.3) : c).frame(width: 2)
            Button(action: menu) {
                HStack(spacing: 3) {
                    if vibe { Image(systemName: "circle.fill").font(.tj(5)) }
                    Image(systemName: "chevron.down").font(.tj(8.5, weight: .bold))
                }
            }
            .buttonStyle(Segment(color: c, filled: on, narrow: true))
            .tip(vibe
                 ? "**Vibe: \(m.autoGenres.sorted().joined(separator: ", "))**. Auto plays only these genres.\n\nClick to change them, or the energy."
                 : "**Vibe**: choose the genres Auto keeps to, from submenus by family (House, Techno…), and how the energy goes: steady, building, or up and down. **Next song** picks the artist of the next track.\n\nWith no genre chosen, Auto follows the genre of what's playing and drifts only to related ones.")
        }
        .fixedSize()
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? c : c.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(c, lineWidth: 2))
    }

    /// One half of the button: the outline and fill are the whole button's; each half only lights up.
    private struct Segment: ButtonStyle {
        var color: Color
        var filled: Bool
        var narrow = false
        func makeBody(configuration: Configuration) -> some View {
            SegmentBody(configuration: configuration, color: color, filled: filled, narrow: narrow)
        }
        struct SegmentBody: View {
            let configuration: Configuration
            let color: Color
            let filled: Bool
            let narrow: Bool
            @State private var hover = false
            var body: some View {
                let pressed = configuration.isPressed
                configuration.label
                    .font(.tj(12, weight: .semibold))
                    .foregroundColor(filled ? .black : color)
                    .padding(.horizontal, narrow ? 8 : 12)
                    .padding(.vertical, 5)
                    .frame(maxHeight: .infinity)
                    .background(filled ? Color.black.opacity(pressed ? 0.25 : hover ? 0.08 : 0)
                                       : color.opacity(pressed ? 0.24 : hover ? 0.10 : 0))
                    .contentShape(Rectangle())
                    .onHover { hover = $0 }
                    .cursor(.pointingHand, enabled: true)
            }
        }
    }
}

struct Cap: View {
    var text: String
    var body: some View {
        Text(text.uppercased()).font(.tj(11, weight: .bold)).tracking(1.2).foregroundColor(TJ.gold)
    }
}

// MARK: - Window

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var getSongs: GetSongsModel

    /// Only on the first appearance; text-size changes rebuild this view without showing it again.
    private static var splashDone = false
    @State private var showSplash = !ContentView.splashDone

    var body: some View {
        // Decks, timeline and mixer on top; the library table fills the rest; status line last.
        VStack(alignment: .leading, spacing: 10) {
            mainColumn
            // The library, with the level's lesson or the last scorecard beside it.
            HStack(alignment: .top, spacing: 10) {
                // The library gives up width (its text columns narrow) so the side column always fits.
                // Get songs takes the library's place while it's open: one at a time, each with room.
                if getSongs.open { GetSongsView().frame(minWidth: 0, maxWidth: .infinity) }
                else { LibraryView().frame(minWidth: 0, maxWidth: .infinity) }
                sideColumn
            }
            .frame(minHeight: 170, maxHeight: .infinity)
            if let ch = m.practiceChapter { practiceBar(ch) }
            statusLine
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .padding(.top, 4)
        .background(TJ.bg)
        // The start screen waits under the splash, so the splash fades straight into it.
        .overlay {
            if m.showStart { StartView().transition(.opacity) }
        }
        .overlay {
            if showSplash { SplashView().transition(.opacity) }
        }
        .onAppear {
            WindowPlacement.fullScreenOnLaptop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                ContentView.splashDone = true
                withAnimation(.easeOut(duration: 0.45)) { showSplash = false }
            }
        }
        .alert("Set recording", isPresented: Binding(get: { m.recordingError != nil },
                                                    set: { if !$0 { m.recordingError = nil } })) {
            Button("OK") { m.recordingError = nil }
        } message: {
            Text(m.recordingError ?? "")
        }
        .coordinateSpace(name: tooltipSpace)
        .overlay(TooltipLayer())
    }

    /// Beside the library. Game mode: the level's lesson, or the last scorecard until the next
    /// track is loaded. Free practice: the scorecard, as before.
    @ViewBuilder var sideColumn: some View {
        if m.progression.mode == .game {
            if !m.scoring, let r = m.lastReport { scorecard(r).frame(width: 340).layoutPriority(1) }
            else { lessonPanel.frame(width: 340).layoutPriority(1) }
        } else if m.scoring {
            scoringCard.frame(width: 340).layoutPriority(1)
        } else if let r = m.lastReport {
            scorecard(r).frame(width: 340).layoutPriority(1)
        }
    }

    /// The level being played, as a lesson: what the skill is, the steps (ticked off as you do
    /// them), the goal, and the way to the guide chapter that explains it in full.
    var lessonPanel: some View {
        let g = m.progression, lv = g.level
        let counting = g.playing == g.reached && !g.finished
        return Panel(color: TJ.gold, fillHeight: true) {
            HStack(spacing: 8) {
                Image(systemName: "gamecontroller.fill").foregroundColor(TJ.gold)
                Text("Level \(lv.number) · \(lv.title)").font(.tj(11, weight: .heavy)).tracking(1).textCase(.uppercase)
                    .foregroundColor(TJ.gold).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                InfoTip(lv.help)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(LocalizedStringKey(lv.intro)).font(.tj(12.5)).foregroundColor(Color.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(m.lessonSteps.enumerated()), id: \.offset) { k, step in
                        let done = k < m.lessonDone, now = k == m.lessonDone
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Group {
                                if done { Image(systemName: "checkmark").font(.tj(10, weight: .heavy)) }
                                else { Text("\(k + 1)").font(.tj(10.5, weight: .heavy)) }
                            }
                            .foregroundColor(done || now ? .black : TJ.mute)
                            .frame(width: 18, height: 18)
                            .background(RoundedRectangle(cornerRadius: 4).fill(done ? TJ.mint : now ? TJ.gold : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(done ? TJ.mint : now ? TJ.gold : TJ.mute, lineWidth: 1.5))
                            Text(LocalizedStringKey(step.text)).font(.tj(12.5, weight: now ? .semibold : .regular))
                                .foregroundColor(done ? TJ.mute : now ? .white : Color.white.opacity(0.6))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if m.scoring {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).tint(TJ.sky)
                    Text("Scoring this handoff").font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.sky)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                if lv.goal.isChecklist {
                    Text(counting ? "Do every step to pass this level." : "Replaying: the checklist doesn't count.")
                        .font(.tj(12)).foregroundColor(TJ.mute)
                } else if counting {
                    Text("Goal: \(g.count(lv.number)) of \(lv.goal.handoffs) \(lv.goalLine)")
                        .font(.tj(12)).foregroundColor(TJ.mute).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    ProgressView(value: Double(g.count(lv.number)), total: Double(lv.goal.handoffs)).tint(TJ.gold)
                } else {
                    Text(g.finished && g.playing == g.reached ? "Every level passed. Play on!" : "Replaying: handoffs here don't count. Level \(g.reached) does.")
                        .font(.tj(12)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    if lv.practiceTracks {
                        Button { m.setUpPractice() } label: { Label("Practice tracks", systemImage: "arrow.counterclockwise") }
                            .tjButton(TJ.sky)
                            .tip("**Practice tracks**: stop, and set two tracks up for a handoff: the tracks loaded (or two that fit from your library), one four phrases from its end, the other at bar 1. Press **Space** to start.")
                    }
                    Spacer(minLength: 0)
                    Button { m.openGuide(at: lv.guideChapter) } label: { Label("Read more", systemImage: "book") }
                        .tjButton(TJ.gold)
                        .tip("**Read more**: the guide chapter that explains this level in full.")
                }
            }
        }
    }


    @AppStorage(SettingsKey.timelineBars) private var timelineBars = 12
    @AppStorage(SettingsKey.timelineLineUp) private var lineUp = false
    /// How far the timeline is panned ahead of the playhead, in beats.
    @State private var timelinePan: Double = 0

    /// A row of small segment buttons, as on the timeline's corner.
    private func segment(_ title: String, on: Bool, minWidth: CGFloat = 26, color: Color = TJ.sky, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.tj(10.5, weight: .heavy)).monospacedDigit()
                .foregroundColor(on ? .black : color)
                .frame(minWidth: minWidth).padding(.vertical, 3).padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? color : Color.black.opacity(0.55)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func segmentGroup<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 2, content: content)
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.45)))
    }

    /// Timeline or line-up view.
    var timelineMode: some View {
        segmentGroup {
            segment("TIMELINE", on: !lineUp) { lineUp = false }
                .tip("**Timeline**: both tracks scrolling past the white line, beat for beat, as they play.")
            segment("LINE UP", on: lineUp) { lineUp = true }
                .tip("**Line up**: both whole tracks, one above the other. **Drag the waiting track** under the playing one to choose where it comes in; it then starts there by itself.")
        }
    }

    /// The timeline's zoom: how many bars it shows.
    var timelineZoom: some View {
        segmentGroup {
            ForEach([12, 32, 64, 128], id: \.self) { n in
                segment("\(n)", on: timelineBars == n) { timelineBars = n }
            }
            Text("BARS").font(.tj(9.5, weight: .heavy)).tracking(1).foregroundColor(TJ.sky).padding(.leading, 3)
        }
        .tip("**Zoom**: how many bars the timeline shows. Zoom out to **64** or **128** to see a whole blend: the new track's intro and bass against the playing track's outro.")
    }

    static let timelineHelp = """
                            **Timeline**: both tracks lined up beat for beat.

                            **The white line** is now; the music scrolls past it.

                            **Lines**: faint for **beats**, brighter for **bars** (4 beats), labelled for **phrases** (8 bars). Dance tracks change on phrases, so that's where to start a transition.

                            **The gold line** marks where the incoming track starts. **Dashed** means it isn't cued yet: it shows where **Next phrase** would start it (on the next phrase line), or **Play all** with both decks stopped (at the white line). **Click the timeline** (or press **Next phrase**) to start it there.

                            **A stopped track** is drawn as it will play, starting at the gold line; what comes before its start spot is **grey**, because it won't play. **Drag the waiting track** left or right to slide it against the playing one: dragged right, it comes in later and **starts there by itself**; dragged left of where it could start, it starts later in its own track instead. It snaps to the **beat** at 12 bars, the **bar** at 32, and the **phrase** at 64 or 128.

                            **Look ahead**: scroll sideways (swipe on the trackpad, or turn the mouse wheel), or drag the playing track's lane, to move the view later or earlier. The white line can go off screen; an arrow at the edge points to it, and **NOW** brings it back. This way you can stay zoomed in to **12 bars** and still fine-tune where the waiting track starts far ahead.

                            **Fine-tune**: hold **Option** (⌥) while you drag, and it moves slowly and snaps to the **beat** at any zoom. Zoom out to see far ahead, drag it roughly into place, then hold Option to line the beats up. Works for the jog below too.

                            **Colour**: bright for the **bass**, the lighter outline for everything else.

                            **Zoom**: **12 bars** to see the beats; **32**, **64** or **128** to see a whole blend, one track's outro over the other's intro. With both decks stopped, the tracks line up as **Play all** will start them, so you can see where the new track's intro and bass fall before you press it.

                            **Jog**: with both decks stopped, drag the playing track's waveform left or right to move through it. When you let go it snaps to the nearest **beat** at 12 bars, the nearest **bar** at 32, and the nearest **phrase** at 64 or 128. Press **CUE** there to make it the cue point, or **PLAY** to start from there. A playing deck can't be dragged, so it never slips out of sync.

                            **Line up**: switch to it to drag the waiting track under the playing one and plan where it comes in. A planned start shows here as a solid gold line.
                            """

    static let lineUpHelp = """
        **Line up**: both whole tracks, one above the other, on the playing track's bars. Anything stacked vertically plays at the same moment.

        **Drag the waiting track** left or right to choose the bar it starts on; it snaps to phrase lines. The gold line and its label say where. When the playing track gets there, the waiting track **starts by itself**, synced, from its start spot. Until you drag it, it's drawn dimmed: as a suggestion four phrases before the end, or, from level 4, at the earliest spot it could start, for you to place.

        It **slides freely** both ways. **Further left** than the playing track allows (it can't start in the part that has already played), it starts **later in its own track**: the part it skips is drawn grey. Drag it back to undo that. **Past the playing track's end**, it comes in after that track has run out, so there's nothing to blend with.

        **Both decks stopped**: drag the waiting track left until it starts **before** the other one, and it **goes first**. Let go and the two swap roles: it becomes the playing track, and the other comes in on the bar where you lined it up.

        Line its **intro** up under the playing track's **outro**, so its bass comes in as the other's goes.

        **Which part of it starts**: click the waiting deck's overview to choose. The line-up redraws from there.

        **Both decks stopped**: drag the playing track's lane to move where it starts, then press **Play all**. It starts that track, and the other comes in where you put it.

        **Next phrase** or **Next bar** still start it straight away, and drop the plan. So does **Clear**.
        """

    var mainColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                deckCard(0)
                deckCard(1)
            }
            Panel(color: TJ.sky) {
                Group {
                    if lineUp { LineUpView(mix: m.mix, suggest: m.has(.startSuggestion)) }
                    else { DeckTimeline(mix: m.mix, beatsVisible: Double(timelineBars * 4), pan: $timelinePan) }
                }
                .frame(height: 116)   // two compact lanes; the rest of the window goes to the mixer and library
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 6) {
                        if lineUp, m.plannedEntry != nil {
                            segment("CLEAR", on: false) { m.mix.planIncoming(atBeat: nil) }
                                .tip("**Clear**: drop the plan. The waiting track then waits for **Next phrase** or **Next bar** again.")
                        }
                        if !lineUp, timelinePan != 0 {
                            segment("NOW", on: false, color: .white) { timelinePan = 0 }
                                .tip("**Now**: scroll the timeline back to the white line, where the music is playing.")
                        }
                        timelineMode
                        if !lineUp { timelineZoom }
                        InfoTip(lineUp ? Self.lineUpHelp : Self.timelineHelp)
                    }
                    .padding(6)
                }
            }
            // Mixer panel (phone connection lives in Settings now).
            HStack(alignment: .top, spacing: 10) {
                MixerPanel()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// While a handoff is under way: where its scorecard will go, with the checks it is
    /// being scored on pulsing in turn.
    var scoringCard: some View {
        Panel(color: TJ.sky, fillHeight: true) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(TJ.sky)
                Text("Scoring this handoff").font(.tj(11, weight: .heavy)).tracking(1).textCase(.uppercase)
                    .foregroundColor(TJ.sky).lineLimit(1)
                Spacer(minLength: 0)
            }
            TimelineView(.animation(minimumInterval: 1.0 / 20)) { t in
                let phase = t.date.timeIntervalSinceReferenceDate
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(HandoffCoach.checkTitles.enumerated()), id: \.offset) { k, title in
                        // A pulse that runs down the list, one check after another.
                        let wave = 0.5 + 0.5 * cos((phase * 1.6 - Double(k) * 0.55) * .pi)
                        HStack(spacing: 8) {
                            Circle().fill(TJ.sky.opacity(0.25 + 0.75 * wave)).frame(width: 9, height: 9)
                                .scaleEffect(0.8 + 0.3 * wave)
                            Text(title).font(.tj(12.5, weight: .semibold))
                                .foregroundColor(Color.white.opacity(0.45 + 0.4 * wave))
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Text("Your scorecard appears when every lane reaches the new track and the old one stops.")
                .font(.tj(11.5)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// After a handoff at the handoff level: each check passed or missed, and how it counted
    /// towards the current level.
    func scorecard(_ r: HandoffReport) -> some View {
        let color = r.clean ? TJ.mint : TJ.gold
        let passed = r.checks.filter(\.passed).count
        return Panel(color: color, fillHeight: true) {
            HStack(spacing: 8) {
                Image(systemName: r.clean ? "checkmark.seal.fill" : "list.bullet.clipboard").foregroundColor(color)
                Text(r.clean ? "Scorecard · all \(r.checks.count) checks passed" : "Scorecard · \(passed) of \(r.checks.count) checks passed")
                    .font(.tj(11, weight: .heavy)).tracking(1).textCase(.uppercase).foregroundColor(color)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Button { m.lastReport = nil; m.lastOutcome = nil } label: { Image(systemName: "xmark") }
                    .tjButton(TJ.mute)
                    .tip("**Close** the scorecard. The next handoff brings a new one.")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(r.checks.enumerated()), id: \.offset) { k, c in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: c.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(c.passed ? TJ.mint : TJ.rose)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).font(.tj(12.5, weight: .semibold))
                                    .foregroundColor(c.passed ? .white : TJ.rose)
                                Text(k == 1 ? c.detail + Self.offsetText(r.bassSwapOffsetMs) : c.detail)
                                    .font(.tj(11.5)).foregroundColor(TJ.mute)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let advice = c.advice {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Image(systemName: "lightbulb.fill").font(.tj(10.5)).foregroundColor(TJ.gold)
                                        Text("Next time: " + advice).font(.tj(11.5)).foregroundColor(Color.white.opacity(0.85))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .padding(.top, 2)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let o = m.lastOutcome { outcomeLine(o) }
        }
    }

    /// How the handoff counted towards the level.
    @ViewBuilder func outcomeLine(_ o: Progression.Outcome) -> some View {
        switch o {
        case .counted(let level, let count, let goal):
            VStack(alignment: .leading, spacing: 5) {
                Text("Counts towards level \(level): \(count) of \(goal)")
                    .font(.tj(12, weight: .semibold)).foregroundColor(TJ.gold).monospacedDigit()
                ProgressView(value: Double(count), total: Double(goal)).tint(TJ.gold)
            }
        case .passed(let level, _):
            Label("Level \(level) passed!", systemImage: "star.fill")
                .font(.tj(12.5, weight: .bold)).foregroundColor(TJ.gold)
        case .notCounted(let why):
            Text(why).font(.tj(12)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// " 18 ms early." for a free bass swap; nothing at snap, where it lands on the bar.
    static func offsetText(_ ms: Double?) -> String {
        guard let ms else { return "" }
        let n = Int(abs(ms).rounded())
        return n < 5 ? " Right on the 1." : " \(n) ms \(ms < 0 ? "early" : "late")."
    }

    /// Shown after "Go practice" in the guide: what you're practising, the exercise, and the way back.
    func practiceBar(_ ch: GuideChapter) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "figure.dance").foregroundColor(TJ.sky)
            Text("Practising").font(.tj(11, weight: .heavy)).tracking(1).foregroundColor(TJ.sky)
            Text(ch.title).font(.tj(13, weight: .semibold)).lineLimit(1)
            if let steps = ch.practice {
                InfoTip("**Practice: \(ch.title)**\n\n" + steps)
            }
            Spacer()
            if ch.wantsPracticeTracks {
                Button { m.setUpPractice() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                    .tjButton(TJ.sky)
                    .tip("**Reset**: stop, and set the two decks up again: the deck you mix out of near its end, the other at bar 1."
                         + (m.ladder.blend != .mixer ? " The handoff lanes go back to the outgoing deck."
                            : ch.practiceMixerStart == .crossfader
                            ? " The mixer starts over too: every EQ in the centre, both faders up, and the crossfader on the outgoing deck's side."
                            : " The mixer starts over too: every EQ in the centre, the outgoing deck's fader up and the incoming deck's down.")
                         + "\n\nPress **Play all** for another run.")
                Button { m.setUpPractice(newPair: true) } label: { Label("New pair", systemImage: "shuffle") }
                    .tjButton(TJ.sky)
                    .tip("**New pair**: load two different tracks from your library, with similar tempos and keys that blend, and set them up for practice.")
            }
            Button { m.showGuide = true } label: { Label("Back to the guide", systemImage: "book") }
                .tjButton(TJ.gold, filled: true)
            Button { m.practiceChapter = nil } label: { Image(systemName: "xmark") }
                .tjButton(TJ.mute)
                .tip("**Stop practising**: hide this bar. The guide remembers where you were.")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(TJ.sky.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(TJ.sky, lineWidth: 2))
    }

    var statusLine: some View {
            HStack(spacing: 8) {
                Text(m.status).font(.tj(11)).foregroundColor(TJ.mute).lineLimit(1)
                Spacer()
                connectedIndicator
                SetRecordingControl(state: m.recording, testing: m.testingTiming,
                                    toggle: m.toggleRecording, reveal: m.showSets)
                AutoButton(menu: vibeMenu)
                if m.autoOn {
                    Button { m.autoSkip() } label: { Label("Skip", systemImage: "forward.end") }
                        .tjButton(TJ.mint)
                        .disabled(!m.canSkip)
                        .tip("**Skip**: move on from this track now. Auto mixes the next one in over the next few bars instead of waiting for this one to end.\n\nClick again during the blend to cut straight to the new track on the next bar.\n\nShortcut: **⌘→**")
                }
                levelBadge
                Button { withAnimation(.easeOut(duration: 0.3)) { m.showStart = true } } label: { Image(systemName: "house") }
                    .tjButton(TJ.mute)
                    .tip("**Start screen**: switch between **Game mode** and **Free practice**. The music keeps playing.\n\nShortcut: **⇧⌘H**")
                Button { m.showGuide = true } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Guide", systemImage: "book")
                        Image(systemName: "book")
                    }
                }
                    .accessibilityLabel("DJ Guide")
                    .tjButton(TJ.gold)
                    .tip("**DJ Guide**: learn DJing step by step, one technique at a time.\n\nShortcut: **⌘?**")
                Button { m.openSettings() } label: { Image(systemName: "gearshape") }
                    .tjButton(TJ.mute)
                    .tip("**Settings**: connect a phone, text size, library folder, playback options and more.\n\nShortcut: **⌘,**")
            }
    }

    /// The Auto button's arrow: the energy arc, and the genres Auto keeps to (its vibe). The genres
    /// are grouped by family (`GenreNames.groups`), each family a submenu; a click on a genre turns
    /// it on or off and leaves the menu open, so several can be picked in a row.
    func vibeMenu() {
        let m = m
        // The energy arc: one choice of three, at the top, then the genres.
        var items = [PopMenu.Item(title: "Energy"), .separator]
        items += AutoArc.allCases.map { arc in
            PopMenu.Item(title: arc.menuTitle, checked: m.autoArc == arc) { m.autoArc = arc }
        }
        // The next song: by anyone, or by an artist picked for it (one song, then as usual).
        items += [.separator, PopMenu.Item(title: "Next song"), .separator,
                  PopMenu.Item(title: "By any artist", action: { m.setAutoNextArtist(nil) }, isChecked: { m.autoNextArtist == nil }),
                  PopMenu.Item(title: m.autoNextArtist.map { "By \($0)… (change)" } ?? "By an artist…",
                               action: { m.showArtistPicker = true }, isChecked: { m.autoNextArtist != nil })]
        items += [.separator, PopMenu.Item(title: "Vibe: the genres Auto plays"), .separator,
                  PopMenu.Item(title: "Any genre", action: { m.autoGenres = [] }, isChecked: { m.autoGenres.isEmpty }),
                  .separator]
        items += GenreNames.families(of: m.library.tracks.map(\.genre)).map { family in
            let names = Set(family.genres.map(\.name))
            return PopMenu.Item(title: "\(family.name) (\(family.tracks))",
                                submenu: family.genres.map { g in
                                    PopMenu.Item(title: "\(g.name) (\(g.tracks))", action: {
                                        if m.autoGenres.contains(g.name) { m.autoGenres.remove(g.name) } else { m.autoGenres.insert(g.name) }
                                    }, stays: true, isChecked: { m.autoGenres.contains(g.name) })
                                },
                                isChecked: { !m.autoGenres.isDisjoint(with: names) })
        }
        items += [.separator, PopMenu.Item(title: "Right-click a track to change its genre, or ⌘-click several first")]
        PopMenu.show(items, color: TJ.mint)
    }

    /// The level being played and its goal, or Free practice. Opens Settings → Levels.
    var levelBadge: some View {
        let g = m.progression
        let lv = g.level
        let text: String
        var fraction: Double?
        if g.mode == .free {
            text = "Free practice"
        } else if g.playing < g.reached {
            text = "Level \(lv.number) · \(lv.title) · replay"
        } else if g.finished {
            text = "Level \(lv.number) · every level passed"
        } else if lv.goal.isChecklist {
            text = "Level \(lv.number) · \(lv.title) · \(m.lessonDone) of \(m.lessonSteps.count) steps"
            fraction = Double(m.lessonDone) / Double(max(1, m.lessonSteps.count))
        } else {
            text = "Level \(lv.number) · \(lv.title) · \(g.count(lv.number)) of \(lv.goal.handoffs)"
            fraction = Double(g.count(lv.number)) / Double(lv.goal.handoffs)
        }
        let color = g.mode == .free ? TJ.sky : TJ.gold
        return Button { m.openSettings(.skills) } label: {
            HStack(spacing: 6) {
                Image(systemName: g.mode == .free ? "slider.horizontal.3" : "gamecontroller.fill")
                ViewThatFits(in: .horizontal) {
                    Text(text)
                    Text(g.mode == .free ? "Practice" : "Level \(lv.number)")
                }
                .lineLimit(1).monospacedDigit().accessibilityLabel(text)
                if let f = fraction {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.25))
                        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 40 * max(0.04, f))
                    }
                    .frame(width: 40, height: 4)
                }
            }
        }
        .tjButton(color)
        .tip(g.mode == .free
             ? "**Free practice**: everything set up your way; handoffs don't count towards levels.\n\nClick for **Game mode** and your levels."
             : "**Level \(lv.number): \(lv.title)**. To pass it: \(lv.goalText).\n\nClick to see every level, replay one, or switch to **Free practice**.")
    }

    func deckCard(_ i: Int) -> some View {
        let d = m.decks[i]
        let isOut = m.outgoing == i
        // The deck the crowd hears: lit up in its colour. The other deck waits, a little dimmer.
        let onAir = isOut && d.playing
        let otherOnAir = !isOut && m.decks[m.outgoing].playing
        return deckCardBody(i, d, isOut)
            .overlay(RoundedRectangle(cornerRadius: 10).fill(TJ.deck(i).opacity(onAir ? 0.07 : 0)).allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(TJ.deck(i), lineWidth: onAir ? 4 : 0).allowsHitTesting(false))
            .shadow(color: TJ.deck(i).opacity(onAir ? 0.55 : 0), radius: 14)
            .opacity(otherOnAir ? 0.82 : 1)
            // Role label tucked into the card's top-right corner.
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if onAir {
                        HStack(spacing: 5) {
                            Image(systemName: "speaker.wave.2.fill").font(.tj(10, weight: .heavy))
                            Text("NOW PLAYING · MASTER").font(.tj(10.5, weight: .heavy)).tracking(1).lineLimit(1).fixedSize()
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(TJ.deck(i)))
                    } else {
                        Cap(text: isOut ? "Outgoing · Master" : "Incoming")
                    }
                    InfoTip(isOut
                        ? "**Outgoing deck**: the track the crowd hears now.\n\nIt's the **master**: it sets the tempo, and the other deck syncs to it. You blend away from it with the **handoff lanes**.\n\nA deck playing on its own is always the outgoing deck: pause this one while the other plays and they swap."
                        : "**Incoming deck**: the next track.\n\n1. **Load** it from the library.\n2. **Start** it: it plays silently, synced to the master.\n3. **Move the lanes** to bring it in.\n\nWhen every lane reaches it, it becomes the outgoing deck.")
                }
                .padding(.top, 7).padding(.trailing, 10)
            }
    }

    private func deckCardBody(_ i: Int, _ d: AppModel.DeckInfo, _ isOut: Bool) -> some View {
        Panel(color: TJ.deck(i)) {
            HStack(spacing: 10) {
                Text(d.name).font(.tj(15, weight: .heavy)).foregroundColor(.black)
                    .frame(width: 30, height: 30).background(TJ.deck(i)).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.title.isEmpty ? "No track" : d.title)
                        .font(.tj(isOut && d.playing ? 16 : 14, weight: isOut && d.playing ? .bold : .semibold)).lineLimit(1)
                    Text(([d.artist, d.genre ?? ""].filter { !$0.isEmpty } + [meta(d)]).joined(separator: " · "))
                        .font(.tj(12)).foregroundColor(TJ.mute).monospacedDigit().lineLimit(1)
                }
                if let path = m.loadedPaths[i] {
                    if m.library.track(at: path) != nil {
                        HStack(spacing: 4) {
                            DeckTagButton(path: path, color: TJ.deck(i))
                            DeckCrateButton(path: path, color: TJ.deck(i))
                            DeckDeleteButton(path: path, color: TJ.deck(i))
                        }
                    } else if !d.loading {
                        // Deleted while on the deck: it plays on from the audio the deck has.
                        DeckChipLabel(icon: "trash", text: "Deleted", menu: false).font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.rose)
                            .tip("**Deleted**: this song is gone from the library, this Mac and the music server. The deck keeps playing it until you load another track here.")
                    }
                }
                Spacer(minLength: 150)   // room for the role label in the corner
            }
            DeckPosition(mix: m.mix, deck: i, color: TJ.deck(i))
            // A connected phone or tablet showing this deck's effects takes them over, so the
            // card keeps the room; the note in the row below says where they are.
            let fxDevice = m.deviceShowingEffects(i)
            if fxDevice == nil { effectsRow(i, d) }
            HStack {
                if let fxDevice {
                    HStack(spacing: 5) {
                        Image(systemName: fxDevice.name.hasPrefix("iPad") ? "ipad" : "iphone").foregroundColor(TJ.mute)
                        Text("\(fxDevice.show == .all ? "Controls" : "Effects") on \(fxDevice.name)").font(.tj(11, weight: .semibold)).foregroundColor(TJ.mute).lineLimit(1)
                    }
                    .tip("**Effects on your phone or tablet**: this deck's filter, echo, echo out and brake are there while it's connected, so this card keeps the room.\n\nThey come back here when it disconnects. Choose what each device shows in its **gear menu** or in **Settings → Connect a phone**.")
                }
                if !isOut, m.has(.cueMatch), m.transportDevice == nil {
                    Button { m.previousMatch() } label: { Label("Previous match", systemImage: "chevron.left") }
                        .disabled(!m.canPreviousMatch).tjButton(TJ.deck(i))
                        .tip("**Previous match**: go back to the match **Cue a match** offered before this one, in case you pressed Next too quickly.\n\nPress again to keep going back; **Next match** then steps forward through them before finding new ones.")
                    Button { m.cueMatch() } label: { Label("Next match", systemImage: "wand.and.stars") }
                        .disabled(!m.canCueMatch).tjButton(TJ.deck(i))
                        .tip("**Next match** (Cue a match): load a track from your library that blends with the outgoing one: a tempo within 6%, and a key that sits next to it on the Camelot wheel when there is one.\n\nIt goes on this deck at bar 1, ready for **Next phrase**. Press again for a different one; each press replaces the track on this deck. **Previous match** goes back.")
                }
                if d.loading {
                    // Downloading from the music server first, or analysing.
                    let fetched = m.loadingPaths[i].flatMap { m.library.fetching[$0] }
                    Text(fetched == nil ? "Analysing…" : "Fetching…").font(.tj(12, weight: .semibold)).foregroundColor(TJ.gold)
                }
                Spacer()
                if !isOut, m.transportDevice == nil {
                    Button("Next bar") { m.cueIncoming(every: 4) }
                        .disabled(d.bpm == nil || !m.decks[m.outgoing].playing).tjButton(TJ.deck(i))
                        .tip("**Next bar**: start this track on the master's next **bar**, at most 4 beats away.\n\nQuick, but it lands on a phrase line only if you press it in the last bar of a phrase. To start in phrase every time, use **Next phrase**.\n\nIt plays from where it's parked, \(m.syncOn ? "synced," : "at its own tempo (SYNC is off),") and **silent** until you move the lanes.")
                    Button("Next phrase") { m.cueIncoming(every: 32) }
                        .disabled(d.bpm == nil || !m.decks[m.outgoing].playing).tjButton(TJ.deck(i))
                        .tip("**Next phrase**: start this track when the master reaches its next **phrase** line, up to 8 bars away.\n\nPhrases are where dance tracks change, so the track always comes in in phrase. To start sooner, use **Next bar**.\n\nIt plays from where it's parked, \(m.syncOn ? "synced," : "at its own tempo (SYNC is off),") and **silent** until you move the lanes.")
                    InfoTip("**Next bar** and **Next phrase** both start this track from where it's parked, on the master's beat, synced to it when **SYNC** is on, and **silent** until you move the lanes. They differ in **when** it starts:\n\n- **Next bar**: on the master's next bar, at most 4 beats away. Quick, but in phrase only if you press it in the last bar of a phrase.\n- **Next phrase**: on the master's next phrase line, up to 8 bars away. Always in phrase, which is what the scorecard checks.\n\nUse **Next phrase** for your handoffs.")
                }
                if m.headphones != nil {
                    Button { m.toggleCue(i) } label: { Image(systemName: "headphones").frame(width: 18) }
                        .tjButton(TJ.deck(i), filled: m.cue[i])
                        .tip(m.cue[i] ? "**In your headphones**: this deck plays in your headphones. Click to take it out.\n\nThe crowd hears it only through the mixer."
                                      : "**Headphones**: hear this deck in your headphones, even while it's silent in the speakers.\n\nUse it to check the next track before you bring it in.")
                }
                // CDJ-style transport: CUE, PLAY/PAUSE, then SYNC on the incoming deck. The master is named in the role label.
                // CUE comes with level 3 in Game mode (see GameLevel); until then Go practice places the tracks.
                if m.has(.cueButtons) {
                CueButton(color: TJ.deck(i), enabled: d.bpm != nil,
                          onDown: { m.cueDown(i) }, onUp: { m.cueUp(i) })
                    .tip(d.playing ? "**CUE**: jump back to the **cue point** and pause."
                          : d.atCue ? "**CUE**: hold to **preview** from the cue point; let go to return.\n\nPress **PLAY** while holding to keep it playing."
                          : "**CUE**: set the **cue point** here, snapped to the nearest beat.\n\nCUE always comes back to this spot.")
                }
                // A device set to All has PLAY and SYNC (and Next bar / phrase and the match buttons).
                if m.transportDevice == nil {
                Button { m.togglePlay(i) } label: {
                    Image(systemName: d.playing ? "pause.fill" : "play.fill").frame(width: 16)
                }
                .disabled(d.bpm == nil).tjButton(TJ.deck(i), filled: true)
                .tip(d.playing ? "**PAUSE**. Press again to carry on from here."
                      : isOut || !m.decks[m.outgoing].playing || !m.syncOn ? "**PLAY** from \(d.paused ? "where you paused" : "the cue point"), at the track's own tempo."
                      : "**PLAY**, synced to the master, starting on its next beat.\n\nIt's **silent** until you move the lanes.")
                }
                if !isOut, m.transportDevice == nil {
                    Button("SYNC") { m.toggleSync() }.tjButton(TJ.deck(i), filled: m.syncOn)
                        .tip(m.syncOn ? "**SYNC on**: this deck follows the master's **tempo** and **beat**. A track loaded here takes the master's tempo straight away, so its BPM already shows the synced tempo; the library shows its own.\n\nClick to turn it off and play at its own tempo."
                              : "**SYNC off**: this deck plays at its own tempo.\n\nClick to lock it to the master's tempo and beat.")
                }
            }
        }
    }

    /// The deck's effects: the filter, the echo (its repeat length, and echo out), and the brake.
    private func effectsRow(_ i: Int, _ d: AppModel.DeckInfo) -> some View {
        let c = TJ.deck(i)
        return HStack(spacing: 8) {
            MixerSlider(value: (d.filter + 1) / 2, color: c, axis: .horizontal, fill: .fromCentre, detent: 0.5, resetTo: 0.5,
                        readout: Self.filterText(d.filter)) { m.setFilter(i, $0 * 2 - 1) }
                .frame(width: 200 * UIScale.current)
                .tip("**Filter**: drag left to muffle this track down to its bass (**low-pass**), right to thin it out to its hats (**high-pass**). The centre is off.\n\n**Double-click** to put it back in the centre.")
            Button("Echo") { m.toggleEcho(i) }
                .disabled(d.echoingOut).tjButton(c, filled: d.echoOn)
                .tip(d.echoOn ? "**Echo on**: this track repeats in time with the beat. Click to turn it off; the repeats fade away by themselves."
                              : "**Echo**: repeat this track in time with the beat, as far apart as the length beside it.")
            segmentGroup {
                ForEach([0.5, 1.0, 2.0], id: \.self) { b in
                    segment(b == 0.5 ? "½" : "\(Int(b))", on: d.echoBeats == b, minWidth: 18, color: c) { m.setEchoBeats(i, b) }
                }
            }
            .tip("**Echo length**: how far apart the repeats are, in **beats**. They follow the tempo.")
            Button("Echo out") { m.echoOut(i) }
                .disabled(!d.playing || d.echoingOut || d.braking).tjButton(c, filled: d.echoingOut)
                .tip("**Echo out**: end this track now. The echo comes on, the track **stops** on its next beat, and the echoes ring out.\n\nIf the other deck is playing, it takes over.")
            Button("Brake") { m.brake(i) }
                .disabled(!d.playing || d.braking || d.echoingOut).tjButton(c, filled: d.braking)
                .tip("**Brake**: the track slows to a **stop** over two beats, like a turntable switched off, and pauses there.\n\nIf the other deck is playing, it takes over.")
            InfoTip("""
                **Effects** change how this deck sounds. They come after its fader, so echoes keep going after the track stops.

                - **Filter**: left muffles the track down to its bass, right thins it out to its hats. Sweep it slowly to build up to a drop, or to fade a track into the background.
                - **Echo**: repeats in time with the beat, ½, 1 or 2 beats apart. Turn it off and the repeats fade away by themselves.
                - **Echo out** and **Brake** end a track at once: when the next one isn't ready in time, or for a big finish. If the other deck is playing, it takes over, so start it first.
                """)
            Spacer(minLength: 0)
        }
    }

    /// The filter's readout: off in the centre, else its type and cutoff.
    static func filterText(_ v: Double) -> String {
        guard abs(v) >= 0.02 else { return "FILTER" }
        let (lowPass, hz) = Deck.filterCutoff(v)
        let f = hz < 1000 ? "\(Int(hz.rounded())) Hz" : String(format: "%.1f kHz", hz / 1000)
        return "\(lowPass ? "LOW-PASS" : "HIGH-PASS") \(f)"
    }

    func meta(_ d: AppModel.DeckInfo) -> String {
        guard let bpm = d.bpm else { return "Double-click a track in the library" }
        return String(format: "%.2f BPM%@%@ · %@", bpm, d.bpmUnsure ? " (unsure)" : "", d.key.map { " · key \($0)" } ?? "", d.playing ? "playing" : d.paused ? "paused" : "ready")
    }

    /// How many phones and tablets are connected. Click for the code to scan and the steps.
    var connectedIndicator: some View {
        Button { m.openSettings(.connect) } label: {
            let connections = "\(m.surfaces) connected"
            ViewThatFits(in: .horizontal) {
                Label(connections, systemImage: "iphone.radiowaves.left.and.right")
                Label(String(m.surfaces), systemImage: "iphone.radiowaves.left.and.right")
            }
                .accessibilityLabel(connections)
                .fixedSize(horizontal: false, vertical: true)
                .font(.tj(11.5, weight: .semibold)).monospacedDigit()
                .foregroundColor(m.surfaces > 0 ? TJ.mint : TJ.mute)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip("**Surfaces**: phones and tablets you use as touch controllers. This counts the ones connected now.\n\n**Click** for the code to scan and step-by-step instructions.")
    }
}

// MARK: - Launch splash

/// Shown for a moment at launch while the engine and control server start.
struct SplashView: View {
    @State private var appear = false
    var body: some View {
        ZStack {
            TJ.bg
            VStack(spacing: 18) {
                if let img = NSImage(contentsOf: AppModel.surfaceFolder().appendingPathComponent("tj-icon.png")) {
                    Image(nsImage: img).resizable().frame(width: 128, height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: 28))
                        .scaleEffect(appear ? 1 : 0.9)
                }
                Text("Touch Jockey").font(.tj(30, weight: .bold))
                Text("Starting the audio engine and touch surfaces…").font(.tj(13)).foregroundColor(TJ.mute)
            }
            .opacity(appear ? 1 : 0)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.5)) { appear = true } }
    }
}

// MARK: - CUE button

/// CUE needs press and release separately (hold to preview), so it uses a gesture instead of Button.
struct CueButton: View {
    let color: Color
    let enabled: Bool
    let onDown: () -> Void
    let onUp: () -> Void
    @State private var held = false
    @State private var hover = false

    var body: some View {
        Text("CUE")
            .font(.tj(12, weight: .heavy)).tracking(0.5)
            .foregroundColor(color)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(held ? 0.3 : hover ? 0.14 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: 2))
            .opacity(enabled ? 1 : 0.35)
            .contentShape(Rectangle())
            .onHover { hover = $0 && enabled }
            .cursor(.pointingHand, enabled: enabled)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard enabled, !held else { return }
                    held = true
                    onDown()
                }
                .onEnded { _ in
                    guard held else { return }
                    held = false
                    onUp()
                })
    }
}

extension AutoArc {
    /// The Vibe menu's wording: the name, and what it does in a few words (menu items have no tooltips).
    var menuTitle: String {
        switch self {
        case .steady: return "Steady: keep the energy of what's playing"
        case .build: return "Build: a little more with every track"
        case .waves: return "Up and down: rise and fall in waves"
        }
    }
}
