import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import TJCore

// MARK: - Keys

/// UserDefaults keys for the settings window. Text size (`UIScale.key`), help icons
/// (`infoTipsKey`) and the library folder (`LibraryModel`) keep their own keys.
enum SettingsKey {
    /// The genres Auto keeps to (its vibe), empty for any.
    static let autoGenres = "autoGenres"
    static let autoArc = "autoArc"
    /// Each phone's choices, by its device id, kept across launches: its deck (`DeckAssignment`),
    /// what it shows (`SurfaceShow`), and the device the user put the lanes and crossfader on.
    static let deviceDecks = "surfaceDeviceDecks"
    static let deviceShows = "surfaceDeviceShows"
    static let crossDevice = "surfaceCrossDevice"
    /// Split the mixer across two devices, one per deck (`AppModel.splitMixer`).
    static let splitMixer = "splitMixerAcrossDevices"
    /// Whether SYNC is on when the app starts. The SYNC button still changes it for the session.
    static let syncOnByDefault = "syncOnByDefault"
    /// Stop the display and the Mac from sleeping while a deck plays.
    static let keepAwake = "keepAwakeWhilePlaying"
    /// The learning ladder, as `SkillLadder.dictionary` (`{"blend": "handoff", …}`).
    static let skillLadder = "skillLadder"
    /// How many bars the timeline shows: 12, 32, 64 or 128.
    static let timelineBars = "timelineBars"
    /// Whether the timeline panel shows the line-up view instead of the scrolling timeline.
    static let timelineLineUp = "timelineLineUp"
    /// From before Game mode: clean handoffs and unlocks. Read once, to migrate.
    static let skillProgress = "skillProgress"
    /// Game mode and Free practice, as `Progression.dictionary`.
    static let progression = "progression"
    /// Output devices, by Core Audio UID: the speakers (absent = the system default) and the
    /// headphones (absent = none).
    static let speakersDevice = "speakersDevice"
    static let headphonesDevice = "headphonesDevice"
    /// The headphone cue mix, 0 (cued decks only) … 1 (speaker mix only).
    static let cueMix = "cueMix"
    static let speakerVolume = "speakerVolume"
    static let outputDelays = "outputDelaysByPair"
    static let headphoneVolume = "headphoneVolume"
    static let initialVolume = 0.15

    static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }
}

// MARK: - Sections

enum SettingsSection: String, CaseIterable, Identifiable {
    case connect, skills, display, library, playback, audio, app
    var id: String { rawValue }

    var title: String {
        switch self {
        case .connect: return "Connect a phone"
        case .skills: return "Levels"
        case .display: return "Display"
        case .library: return "Library"
        case .playback: return "Playback"
        case .audio: return "Audio"
        case .app: return "About"
        }
    }

    var icon: String {
        switch self {
        case .connect: return "iphone.radiowaves.left.and.right"
        case .skills: return "graduationcap"
        case .display: return "textformat.size"
        case .library: return "music.note.list"
        case .playback: return "play.circle"
        case .audio: return "headphones"
        case .app: return "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .connect: return TJ.mint
        case .skills: return TJ.gold
        case .display: return TJ.sky
        case .library: return TJ.lav
        case .playback: return TJ.a
        case .audio: return TJ.b
        case .app: return TJ.gold
        }
    }
}

// MARK: - Window

/// Settings and rarely needed options, in a sheet over the main window so the window keeps its space for DJing.
/// Opened with ⌘, (Touch Jockey → Settings…), the gear in the status line, or the connected-devices indicator.
struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var lib: LibraryModel
    @AppStorage(UIScale.key) private var uiScale: Double = 1
    @AppStorage(infoTipsKey) private var showInfoTips = true
    @AppStorage(SettingsKey.syncOnByDefault) private var syncOnByDefault = true
    @AppStorage(SettingsKey.keepAwake) private var keepAwake = true
    @AppStorage(LibraryModel.remoteOnKey) private var remoteOn = false
    @AppStorage(LibraryModel.remoteHostKey) private var remoteHost = ""
    @AppStorage(LibraryModel.remoteRootKey) private var remoteRoot = ""
    @AppStorage(LibraryModel.cacheCapKey) private var cacheCapGB = 0.0
    @AppStorage(GetSongsModel.externalKey) private var externalHotRip = false
    @AppStorage(GetSongsModel.hotripFolderKey) private var hotripFolder = "~/code/hotrip"
    @AppStorage(GetSongsModel.serverFolderKey) private var getSongsFolder = "HotRip"
    @State private var copied = false

    private var s: CGFloat { UIScale.current }
    private var section: SettingsSection { m.settingsSection }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                sidebar
                Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 6) {
                            Cap(text: section.title)
                            InfoTip(sectionHelp)
                            Spacer()
                        }
                        content
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            HStack {
                Spacer()
                Button("Done") { m.showSettings = false }
                    .keyboardShortcut(.defaultAction)
                    .tjButton(TJ.sky, filled: true)
                    .tip("**Done**: close Settings. Changes are saved as you make them.\n\nShortcut: **Return** or **Esc**")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(width: 760 * s, height: 500 * s)
        // Esc closes too.
        .background(Button("") { m.showSettings = false }.keyboardShortcut(.cancelAction).opacity(0))
        .modalStyle(TJ.sky)
        .tooltipScope("tjSettingsTooltipSpace")
        .onAppear { TooltipCenter.shared.hideAll() }   // a tip from the main window would linger under the sheet
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsSection.allCases) { sec in
                let on = sec == section
                Button { m.settingsSection = sec } label: {
                    HStack(spacing: 8) {
                        Image(systemName: sec.icon).frame(width: 18 * s)
                        Text(sec.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.tj(12.5, weight: .semibold))
                    .foregroundColor(on ? sec.color : TJ.mute)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 6).fill(on ? sec.color.opacity(0.14) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? sec.color : .clear, lineWidth: 2))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 190 * s)
    }

    // MARK: Sections

    @ViewBuilder private var content: some View {
        switch section {
        case .connect: connect
        case .skills: skills
        case .display: display
        case .library: library
        case .playback: playback
        case .audio: audio
        case .app: app
        }
    }

    private var sectionHelp: String {
        switch section {
        case .connect: return """
            **Surfaces**: phones and tablets you use as touch controllers. They open a web page from this Mac, so there's nothing to install.

            Any number can connect at once. **Touch ownership** stops two fingers on different devices fighting over the same lane.
            """
        case .skills: return """
            **Game mode**: Touch Jockey teaches DJing one level at a time. Each level teaches one skill and has a goal, a number of **clean handoffs** (every scorecard check passed). Pass it and the next level opens: it takes away a helper you no longer need, or adds a real DJ control.

            Only your **highest level** counts. You can **replay** an earlier one, helpers and all, whenever you like.

            **Free practice**: set everything up yourself, every control and every helper, with nothing locked. Handoffs here are scored but don't count towards levels.

            You can switch at any time, even in the middle of a mix: the sound carries over.
            """
        case .display: return """
            **Text size** scales every label and button in Touch Jockey.

            **Help icons** are these little ⓘ symbols. Turn them off once you know your way around; the **tooltips** on buttons stay.

            **Waveform colours**: one colour per deck, or coloured by frequency like club DJ software. It changes only how the timeline looks, never the sound, and it's the same in Game mode and Free practice.
            """
        case .library: return """
            **Library folder**: Touch Jockey shows every track in this folder and its subfolders.

            **Analysis** finds each track's **BPM** (tempo) and **beat grid** (where every beat falls), then saves it so tracks load instantly.
            """
        case .playback: return """
            **Playback** settings change how the decks behave.

            **SYNC** locks the incoming track's tempo and beat to the outgoing one, so the two play in time.
            """
        case .audio: return """
            **Speakers** play the mix: what the crowd hears.

            **Headphones** are for **cueing**: hearing the next track before anyone else does. Choose a headphone output and each deck gets a **headphones button**. Press it to hear that deck in your headphones, even while it's silent in the speakers. The **cue mix** slider beside the mixer sets what the headphones play: only the decks you've cued, only the speaker mix, or both.

            The headphones need their **own output**: a separate device (USB or Bluetooth headphones, or a second sound card), or channels 3–4 of a DJ controller or an audio interface. They can't share the speakers' output.
            """
        case .app: return "**Touch Jockey**: a DJ app for beginners. The Mac plays the music; phones and tablets are the controllers."
        }
    }

    /// The QR code and the steps side by side, then (with two or more devices) one block per
    /// device across the whole width, so its buttons never run off the right edge.
    private var connect: some View {
        VStack(alignment: .leading, spacing: 16) {
            connectSteps
            splitToggle
            if m.devices.count >= 2 { deckPickers }
        }
    }

    private var connectSteps: some View {
        HStack(alignment: .top, spacing: 20) {
            Group {
                if let url = m.connectURL, let qr = qrImage(url) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 190 * s, height: 190 * s)
                        .padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10))
                        .tip("**QR code**: point the phone's camera at it to open the touch surface.")
                } else {
                    Image(systemName: "wifi.slash").font(.tj(40)).foregroundColor(TJ.mute)
                        .frame(width: 206 * s, height: 206 * s)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.15), lineWidth: 1.5))
                        .tip("**No network**: this Mac has no Wi-Fi or network address, so phones can't reach it.")
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if let url = m.connectURL {
                    HStack(spacing: 8) {
                        Text(url).font(.tj(17, weight: .semibold)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url, forType: .string)
                            copied = true
                        }
                        .tjButton(TJ.mint)
                    }
                    if let ip = m.connectIPURL {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Can't find it by name? Use the number address:").font(.tj(12)).foregroundColor(TJ.mute)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(ip).font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).textSelection(.enabled)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .tip("**Number address**: this Mac's IP address on the network. Use it only where the name doesn't work. A home-screen app added from it stops working when the Mac's IP changes.")
                    }
                } else {
                    Text("No network address found. Connect this Mac to Wi-Fi.").font(.tj(13)).foregroundColor(TJ.mute)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        step(1, "Join the same Wi-Fi network as this Mac. On public Wi-Fi, use the phone's hotspot instead.")
                        InfoTip("""
                            **Phone can't connect?** Public Wi-Fi (cafés, hotels, airports, offices) often blocks devices from reaching each other. The phone gets the internet but not this Mac.

                            **Use your phone's hotspot instead:**
                            1. On the phone, turn on **Personal Hotspot** (Android: **Hotspot**).
                            2. On this Mac, join the phone's network from the Wi-Fi menu. A USB cable works too.
                            3. Open Touch Jockey on the phone again. If it can't find the Mac by name, type the **number address** shown under the code into Safari.

                            It uses no mobile data for DJing. Only what the Mac downloads from the internet counts.
                            """)
                    }
                    step(2, "Scan the code with the camera, or type the address into the browser.")
                    HStack(alignment: .top, spacing: 6) {
                        step(3, "On iPhone: in Safari tap Share, then Add to Home Screen. Open it from the icon for full screen.")
                        InfoTip("""
                            **The address is this Mac's name**, not its number (IP address). The home-screen icon remembers the address it was added from, and a Mac's number changes from network to network. Added from the name, it finds this Mac wherever it is.

                            **Added it before from a number** (such as 192.168.…)? Delete that icon and add it again from this code, once.
                            """)
                    }
                    step(4, "Hold the phone upright or sideways: the controls fit either way.")
                }
                Label(m.surfaces == 1 ? "1 connected now" : "\(m.surfaces) connected now",
                      systemImage: "iphone.radiowaves.left.and.right")
                    .font(.tj(13, weight: .semibold)).monospacedDigit()
                    .foregroundColor(m.surfaces > 0 ? TJ.mint : TJ.mute)
                    .tip("**Connected**: how many phones and tablets have the touch surface open right now.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Split the mixer into two: one device per deck.
    private var splitToggle: some View {
        row("Split the mixer") {
            Toggle("Split the mixer", isOn: $m.splitMixer).labelsHidden()
                .toggleStyle(.switch).tint(TJ.gold)
                .tip("""
                    **Split the mixer** across two phones or tablets: one controls **deck A**, the other **deck B**. Each shows its deck's channel and effects across the whole screen, like the two halves of a DJ mixer.

                    The first two devices to connect get A and B. Off, every device controls both decks. You can still change each device's deck below, or on the device in its gear menu.
                    """)
            if m.splitMixer && m.devices.count < 2 {
                Text("Connect a second device to split.").font(.tj(12)).foregroundColor(TJ.mute)
            }
        }
    }

    /// One row per connected surface: which deck it controls, what it shows, and which one has
    /// the controls that move both decks at once (the lanes or the crossfader).
    private var deckPickers: some View {
        let crossName = m.mix.ladder.blend == .mixer ? "Crossfader" : "Lanes"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Each device").font(.tj(13, weight: .semibold))
                InfoTip("""
                    **Each device** can show different controls, so two phones work as one bigger controller.

                    - **Deck**: which deck it controls. It shows that deck's **effects**, and on the mixer, its **channel** across the whole screen. **A + B** shows both decks.
                    - **Shows**: its deck's **Mixer** channel, its **Effects**, or **Both**. **All** makes it the whole controller (for a big iPad): both decks' PLAY, SYNC, Next bar / phrase and match buttons, the lanes or the mixer, and both decks' effects.
                    - **\(crossName)**: the controls that move both decks at once show on **one device only**. Click to move them to another.

                    You can also choose on the phone itself, in its gear menu.
                    """)
            }
            // Two lines per device: its name and the cross controls, then its deck and what it shows.
            ForEach(m.devices) { d in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: d.name.hasPrefix("iPad") ? "ipad" : "iphone").foregroundColor(TJ.mute)
                        Text(d.name).font(.tj(12.5, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        let here = m.crossDevice == d.id
                        Button(crossName) { m.putCrossControls(on: d.id) }
                            .tjButton(TJ.gold, filled: here)
                            .fixedSize()
                            .tip(here ? "**\(crossName)** show on this device." : "**\(crossName)**: move them to this device. The other devices drop them.")
                    }
                    HStack(spacing: 14) {
                        HStack(spacing: 4) {
                            Text("Deck").font(.tj(11.5)).foregroundColor(TJ.mute)
                            ForEach(DeckAssignment.allCases, id: \.self) { a in
                                let color = a == .a ? TJ.a : a == .b ? TJ.b : TJ.gold
                                Button(a.label) { m.assign(d.id, a) }.tjButton(color, filled: d.deck == a).fixedSize()
                            }
                        }
                        HStack(spacing: 4) {
                            Text("Shows").font(.tj(11.5)).foregroundColor(TJ.mute)
                            ForEach(SurfaceShow.allCases, id: \.self) { v in
                                Button(v.label) { m.setShow(d.id, v) }.tjButton(TJ.sky, filled: d.show == v).fixedSize()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 28 * s)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
            }
        }
        .padding(.top, 4)
    }

    @State private var confirmReset = false

    private var skills: some View {
        let g = m.progression
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                Button("Game mode") { m.setMode(.game) }.tjButton(TJ.gold, filled: g.mode == .game)
                    .tip("**Game mode**: one level at a time, each with a goal. Passing it opens the next.")
                Button("Free practice") { m.setMode(.free) }.tjButton(TJ.sky, filled: g.mode == .free)
                    .tip("**Free practice**: choose every control and helper yourself. Handoffs don't count towards levels.")
            }
            if g.mode == .game {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(GameLevel.all, id: \.number) { levelCard($0) }
                    ForEach(GameLevel.comingLater, id: \.self) { title in
                        HStack(spacing: 10) {
                            Image(systemName: "hourglass").font(.tj(10, weight: .bold)).foregroundColor(TJ.mute)
                                .frame(width: 20 * s, height: 20 * s)
                            Text(title).font(.tj(12.5, weight: .semibold)).foregroundColor(TJ.mute)
                            Text("coming later").font(.tj(11.5)).foregroundColor(TJ.mute)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                    }
                }
                HStack(spacing: 8) {
                    if !g.finished {
                        Button("I already DJ: open every level") { m.passAllLevels() }.tjButton(TJ.mute)
                            .tip("**Open every level** without the handoffs, so you can play any of them.")
                    }
                    Button("Start over") { confirmReset = true }.tjButton(TJ.mute)
                        .tip("**Start over** at level 1, with nothing counted. You'll be asked first.")
                        .confirmationDialog("Start over at level 1?", isPresented: $confirmReset) {
                            Button("Start over", role: .destructive) { m.resetLevels() }
                        } message: {
                            Text("Every level you've opened closes again, and the handoffs you've counted are cleared. Free practice keeps its setup.")
                        }
                }
            } else {
                Text("Set it up your way. Nothing is locked, and handoffs don't count towards levels.")
                    .font(.tj(12)).foregroundColor(TJ.mute)
                ForEach(Technique.allCases.filter { $0 != .waveform }, id: \.self) { t in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(t.title).font(.tj(13, weight: .semibold))
                        ForEach(t.levels, id: \.self) { level in levelRow(level) }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Helpers").font(.tj(13, weight: .semibold))
                    ForEach(Assist.allCases, id: \.self) { a in
                        Toggle(isOn: Binding(get: { g.freeSetup.has(a) }, set: { m.setFreeAssist(a, $0) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.title).font(.tj(12.5, weight: .semibold))
                                Text(a.line).font(.tj(11.5)).foregroundColor(TJ.mute)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
    }

    /// One Game mode level: passed, being played, open, or locked, with its goal and what it changes.
    private func levelCard(_ lv: GameLevel) -> some View {
        let g = m.progression
        let open = lv.number <= g.reached
        let playing = g.mode == .game && g.playing == lv.number
        let passed = g.passed(lv.number)
        let color = !open ? TJ.mute : passed ? TJ.mint : TJ.gold
        let ch = lv.changes
        let changeLine = [ch.added.isEmpty && ch.ladder.isEmpty ? nil : "New: " + (ch.ladder.map(\.title) + ch.added.map(\.title)).joined(separator: ", "),
                          ch.removed.isEmpty ? nil : "Gone: " + ch.removed.map(\.title).joined(separator: ", ")]
            .compactMap { $0 }.joined(separator: " · ")
        let status = passed ? "Passed"
            : !open ? "Locked: pass level \(lv.number - 1) first"
            : lv.goal.isChecklist ? "Do every step of its lesson"
            : "\(g.count(lv.number)) of \(lv.goal.handoffs) · " + lv.goalLine
        return HStack(spacing: 8) {
            HStack(spacing: 10) {
                Group {
                    if passed { Image(systemName: "checkmark").font(.tj(11, weight: .heavy)) }
                    else if !open { Image(systemName: "lock.fill").font(.tj(10, weight: .bold)) }
                    else { Text("\(lv.number)").font(.tj(11, weight: .heavy)) }
                }
                .foregroundColor(playing ? .black : color)
                .frame(width: 20 * s, height: 20 * s)
                .background(RoundedRectangle(cornerRadius: 4).fill(playing ? color : .clear))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 1.5))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Level \(lv.number) · \(lv.title)").font(.tj(12.5, weight: .semibold))
                        .foregroundColor(playing ? color : open ? .white : TJ.mute)
                    Text(status).font(.tj(11.5)).foregroundColor(TJ.mute).lineLimit(1).minimumScaleFactor(0.85)
                    if !changeLine.isEmpty {
                        Text(changeLine).font(.tj(11.5)).foregroundColor(open ? TJ.lav : TJ.mute).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: 0)
                if playing {
                    Text("PLAYING").font(.tj(10, weight: .heavy)).tracking(1).foregroundColor(color)
                } else if open {
                    Button("Play") { m.startLevel(lv.number) }.tjButton(color)
                        .tip(lv.number < g.reached ? "**Replay** this level, with its helpers. It won't count: only level \(g.reached) does."
                                                   : "**Play** this level. Its handoffs count towards passing it.")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(playing ? color.opacity(0.12) : Color.white.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(playing ? color : Color.white.opacity(0.1), lineWidth: playing ? 2 : 1))
            InfoTip(lv.help)
        }
    }

    /// One rung of a ladder (Free practice), or one waveform style in Display: click to move to it.
    /// The current one is highlighted. Nothing is locked here. `numbered: false` shows a tick
    /// instead of the rung number, for choices that are preferences rather than steps up.
    private func levelRow(_ level: SkillLevel, color: Color = SettingsSection.skills.color,
                          numbered: Bool = true) -> some View {
        let on = m.ladder[level.technique] == level
        return HStack(spacing: 8) {
            Button { m.setFreeLevel(level) } label: {
                HStack(spacing: 10) {
                    Group {
                        if numbered { Text("\(level.rung + 1)").font(.tj(11, weight: .heavy)) }
                        else if on { Image(systemName: "checkmark").font(.tj(10, weight: .heavy)) }
                        else { Color.clear }
                    }
                    .foregroundColor(on ? .black : color)
                        .frame(width: 20 * s, height: 20 * s)
                        .background(RoundedRectangle(cornerRadius: 4).fill(on ? color : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 1.5))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(level.title).font(.tj(12.5, weight: .semibold)).foregroundColor(on ? color : .white)
                        Text(level.line)
                            .font(.tj(11.5)).foregroundColor(TJ.mute).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? color.opacity(0.12) : Color.white.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? color : Color.white.opacity(0.1), lineWidth: on ? 2 : 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionalTip(text: on ? nil : level.switchTip))
            InfoTip(level.help)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.tj(11, weight: .heavy)).foregroundColor(.black)
                .frame(width: 18 * s, height: 18 * s).background(TJ.mint).clipShape(RoundedRectangle(cornerRadius: 4))
            Text(text).font(.tj(12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var display: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Text size") {
                Button { uiScale = UIScale.stepped(uiScale, by: -0.1) } label: { Image(systemName: "minus") }
                    .tjButton(TJ.sky).disabled(uiScale <= UIScale.range.lowerBound)
                    .tip("**Smaller text**, down to 80%.\n\nShortcut: **⌘−**")
                Text("\(Int((uiScale * 100).rounded()))%").font(.tj(13, weight: .semibold)).monospacedDigit()
                    .frame(width: 48 * s)
                    .tip("**Text size**: how big every label and button is, from 80% to 160%.")
                Button { uiScale = UIScale.stepped(uiScale, by: 0.1) } label: { Image(systemName: "plus") }
                    .tjButton(TJ.sky).disabled(uiScale >= UIScale.range.upperBound)
                    .tip("**Bigger text**, up to 160%.\n\nShortcut: **⌘+**")
                Button("Actual size") { uiScale = 1 }
                    .tjButton(TJ.sky).disabled(uiScale == 1)
                    .tip("**Actual size**: back to 100%.\n\nShortcut: **⌘0**")
            }
            row("Help icons") {
                Toggle("Show help icons", isOn: $showInfoTips).labelsHidden()
                    .toggleStyle(.switch).tint(TJ.sky)
                    .tip("**Show help icons**: the gold ⓘ symbols that explain each part of the window.\n\nAlso in **View → Show Help Icons**.")
            }
            // Stored on the skill ladder (`Progression.waveform`), but it's a display choice,
            // not a skill: nothing locks it and it's the same in Game mode and Free practice.
            VStack(alignment: .leading, spacing: 6) {
                Text("Waveform colours").font(.tj(13, weight: .semibold))
                ForEach(Technique.waveform.levels, id: \.self) { level in
                    levelRow(level, color: SettingsSection.display.color, numbered: false)
                }
            }
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Folder") {
                Label(lib.root.lastPathComponent, systemImage: "folder").font(.tj(13, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .tip("**Library folder**: \(lib.root.path)")
            }
            row("") {
                Button("Choose folder…") { lib.chooseFolder() }
                    .tjButton(TJ.lav)
                    .tip("**Choose folder**: pick which folder the library shows. Subfolders are included.")
                Button { lib.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .tjButton(TJ.lav).disabled(lib.scanning)
                    .tip("**Rescan**: look for new, changed or removed files in the library folder.")
            }
            row("Tracks") {
                Text(libraryStatus).font(.tj(12.5)).foregroundColor(TJ.mute).monospacedDigit()
                    .tip("**Tracks**: how many audio files the library found, and how many still need their BPM.")
            }
            musicServer
            row("Get songs") {
                Toggle("Use external HotRip after restart", isOn: $externalHotRip)
                    .tip("Leave off for built-in YouTube and SoundCloud. Turn on for a separate HotRip installation with Shazam and Mixcloud. Restart Touch Jockey to switch.")
            }
            if externalHotRip {
                row("HotRip folder") {
                    TextField("~/code/hotrip", text: $hotripFolder).textFieldStyle(.roundedBorder).frame(width: 260 * s)
                        .tip("**HotRip folder**: where the HotRip downloader is on this Mac. **Get songs** (in the library) starts it from here, and picks up finished songs from its **data/library** folder.")
                }
            }
            row("New songs in") {
                TextField("HotRip", text: $getSongsFolder).textFieldStyle(.roundedBorder).frame(width: 160 * s)
                    .tip("**New songs in**: the folder that songs from **Get songs** go into, inside the music server's folder (and its copy on this Mac), or inside the library folder without a server.")
            }
            row("Analysis") {
                Button { lib.reanalyseAll() } label: { Label("Re-analyse all tracks", systemImage: "waveform") }
                    .tjButton(TJ.gold).disabled(lib.scanning)
                    .tip("""
                        **Re-analyse all tracks**: forget the saved **BPM** and **beat grid** of every track and work them out again.

                        Use it after an update that improves beat detection. It runs in the background and can take a while for a big library.
                        """)
            }
        }
    }

    /// The remote source: a music folder on another machine, reached over SSH (see `RemoteSource`).
    @ViewBuilder private var musicServer: some View {
        row("Music server") {
            Toggle("Music server", isOn: $remoteOn).labelsHidden()
                .toggleStyle(.switch).tint(TJ.lav)
                .onChange(of: remoteOn) { _ in lib.reconnect() }
                .tip("""
                    **Music server**: keep your music on another computer and play it from there. The library lists every track on it; a track's audio is downloaded when you load it, and kept on this Mac up to the **space** you allow.

                    It connects with **SSH**, using your SSH keys (no password prompts).
                    """)
        }
        if remoteOn {
            row("SSH host") {
                TextField("serenity-remote", text: $remoteHost).textFieldStyle(.roundedBorder).frame(width: 200 * s)
                    .onSubmit { lib.reconnect() }
                    .tip("**SSH host**: the computer's name in your SSH config (`~/.ssh/config`), or `user@address`.")
            }
            row("Folder there") {
                TextField("/srv/music", text: $remoteRoot).textFieldStyle(.roundedBorder).frame(width: 260 * s)
                    .onSubmit { lib.reconnect() }
                    .tip("**Folder there**: where the music is on that computer. Subfolders are included.")
                Button { lib.reconnect() } label: { Label("Connect", systemImage: "network") }
                    .tjButton(TJ.lav).disabled(lib.scanning)
                    .tip("**Connect**: list the music on the server again.")
            }
            row("Status") {
                Text(serverStatus).font(.tj(12.5)).foregroundColor(lib.online == false ? TJ.b : TJ.mute).monospacedDigit()
                    .tip("**Status**: whether the server answers, and how much of its music is on this Mac.\n\nWhile it can't be reached, only the tracks on this Mac play; the rest are greyed out.")
            }
            row("Space on this Mac") {
                Picker("Space on this Mac", selection: $cacheCapGB) {
                    Text("No limit").tag(0.0)
                    ForEach([2.0, 5, 10, 20, 50], id: \.self) { gb in Text("\(Int(gb)) GB").tag(gb) }
                }
                .labelsHidden().frame(width: 120 * s)
                .onChange(of: cacheCapGB) { _ in lib.enforceCap() }
                .tip("""
                    **Space on this Mac**: how much downloaded music to keep. Past it, the tracks played longest ago are deleted from this Mac; they stay on the server and download again when you load them.

                    Tracks on a deck are always kept, and so is any file that isn't on the server.
                    """)
            }
        }
    }

    private var serverStatus: String {
        let host = lib.remote?.host ?? "The server"
        let remoteTracks = lib.tracks.filter { $0.onRemote == true }
        let here = remoteTracks.filter(lib.isLocal).count
        let gb = String(format: "%.1f GB", Double(lib.mirrorBytes) / 1_000_000_000)
        switch lib.online {
        case .none: return lib.scanning ? "Connecting…" : "Not connected"
        case .some(false): return "\(host) can't be reached · \(here) tracks on this Mac (\(gb))"
        case .some(true): return "Connected · \(here) of \(remoteTracks.count) tracks on this Mac (\(gb))"
        }
    }

    private var libraryStatus: String {
        if lib.scanning { return "Scanning… \(lib.scanned) files" }
        if lib.analysing > 0 { return "\(lib.tracks.count) tracks · finding BPM, \(lib.analysing) left" }
        return "\(lib.tracks.count) tracks, all analysed"
    }

    private var playback: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("SYNC on by default") {
                Toggle("SYNC on by default", isOn: $syncOnByDefault).labelsHidden()
                    .toggleStyle(.switch).tint(TJ.a)
                    .tip("""
                        **SYNC on by default**: when Touch Jockey starts, the incoming deck follows the master's **tempo** and **beat**.

                        Turn it off to beat-match by ear. Takes effect at the next start; the **SYNC** button on the deck changes it right away.
                        """)
            }
            row("Keep Mac awake") {
                Toggle("Keep Mac awake while playing", isOn: $keepAwake).labelsHidden()
                    .toggleStyle(.switch).tint(TJ.a)
                    .tip("**Keep Mac awake while playing**: the screen won't dim or sleep while a deck is playing.\n\nOnce everything stops, your normal energy settings apply again.")
            }
        }
    }

    @State private var outputDevices: [AudioOutputs.Device] = []

    private var audio: some View {
        let spkUID = UserDefaults.standard.string(forKey: SettingsKey.speakersDevice)
        let hpUID = UserDefaults.standard.string(forKey: SettingsKey.headphonesDevice)
        let speakers = m.speakers
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Active speakers • " + (speakers?.name ?? "None")).font(.tj(13, weight: .semibold))
                Text("Active headphones • " + (m.headphones?.name ?? "None")).font(.tj(13, weight: .semibold))
                if let issue = m.outputIssue { Text(issue).font(.tj(12)).foregroundColor(TJ.gold) }
                if m.headphones != nil {
                    if m.mix.canAdjustDelay {
                        OutputTimingView(ms: m.outputDelayMS, testing: m.testingTiming, recording: m.recording.active,
                                         playing: m.decks.contains { $0.playing },
                                         muted: m.speakerVolume == 0 || m.headphoneVolume == 0,
                                         setDelay: m.setOutputDelay) {
                            if m.testingTiming { m.mix.stopTimingTest() } else { m.mix.startTimingTest() }
                        }
                        .id([speakers?.uid, m.headphones?.uid])
                        .padding(.vertical, 6)
                    } else {
                        Text("Timing adjustment unavailable.").font(.tj(12)).foregroundColor(TJ.gold)
                    }
                }
                Text("Speakers").font(.tj(13, weight: .semibold))
                deviceRow("System default" + (spkUID == nil ? speakers.map { " (\($0.name))" } ?? "" : ""), icon: "hifispeaker",
                          selected: spkUID == nil) { m.setOutputs(speakers: nil, headphones: hpUID) }
                ForEach(outputDevices) { d in
                    deviceRow(d.name, icon: "hifispeaker", selected: spkUID == d.uid) { m.setOutputs(speakers: d.uid, headphones: hpUID == d.uid ? nil : hpUID) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Headphones").font(.tj(13, weight: .semibold))
                deviceRow("None", icon: "xmark", selected: hpUID == nil) { m.setOutputs(speakers: spkUID, headphones: nil) }
                ForEach(outputDevices.filter { $0.uid != speakers?.uid || $0.channels >= 4 }) { d in
                    deviceRow(d.uid == speakers?.uid ? "\(d.name), channels 3–4" : d.name, icon: "headphones",
                              selected: hpUID == d.uid) { m.setOutputs(speakers: spkUID, headphones: d.uid) }
                }
            }
            Text("Changing an output pauses the decks.").font(.tj(12)).foregroundColor(TJ.mute)
        }
        .onDisappear { m.mix.stopTimingTest() }
        // Control Center can add an AirPlay route without changing the current engine.
        .task {
            while !Task.isCancelled {
                let devices = AudioOutputs.devices()
                if outputDevices != devices { outputDevices = devices }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
            }
        }
    }

    /// One choice in a device list: the whole row is the button, outlined when chosen.
    private func deviceRow(_ name: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : icon)
                    .foregroundColor(selected ? TJ.b : TJ.mute).frame(width: 18)
                Text(name).font(.tj(13, weight: selected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 34 * s)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? TJ.b.opacity(0.14) : Color.white.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? TJ.b : Color.white.opacity(0.12), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .frame(maxWidth: 420 * s)
    }

    private var app: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                if let img = NSImage(contentsOf: AppModel.surfaceFolder().appendingPathComponent("tj-icon.png")) {
                    Image(nsImage: img).resizable().frame(width: 72 * s, height: 72 * s)
                        .clipShape(RoundedRectangle(cornerRadius: 16 * s))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Touch Jockey").font(.tj(20, weight: .bold))
                    Text("Version \(Self.version)").font(.tj(12.5)).foregroundColor(TJ.mute).textSelection(.enabled)
                        .tip("**Version**: which build of Touch Jockey this is.")
                }
            }
            Button { AppRestart.relaunch() } label: { Label("Restart Touch Jockey", systemImage: "arrow.clockwise") }
                .tjButton(TJ.rose)
                .tip("**Restart**: quit and reopen Touch Jockey, for example after a new build. The music stops.\n\nShortcut: **⌥⌘R**")
        }
    }

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development build"
    }

    /// A label on the left and its controls on the right, so rows line up.
    private func row<C: View>(_ label: String, @ViewBuilder _ controls: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.tj(13, weight: .semibold)).frame(width: 150 * s, alignment: .leading)
            controls()
            Spacer(minLength: 0)
        }
    }
}

// MARK: - QR code

/// A crisp QR code for a URL (draw it with `.interpolation(.none)`).
func qrImage(_ s: String) -> NSImage? {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(s.utf8)
    f.correctionLevel = "M"
    guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
    let rep = NSCIImageRep(ciImage: out)
    let img = NSImage(size: rep.size)
    img.addRepresentation(rep)
    return img
}

// MARK: - Skill ladder text

/// A `.tip` only when there's something a beginner wouldn't see coming.
private struct OptionalTip: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text { content.tip(text) } else { content }
    }
}

extension Technique {
    var title: String {
        switch self {
        case .blend: return "Blending"
        case .timing: return "Bass-swap timing"
        case .tempo: return "Tempo"
        case .waveform: return "Reading the waveform"
        }
    }
}

extension SkillLevel {
    var title: String {
        switch self {
        case .handoff: return "Handoff lanes"
        case .mixer: return "Mixer"
        case .snap: return "Snap to the bar"
        case .free: return "Free"
        case .sync: return "SYNC"
        case .single: return "One colour"
        case .spectrum: return "Frequency colours"
        }
    }

    /// One line under the title.
    var line: String {
        switch self {
        case .handoff: return "Three lanes move the lows, mids and highs from one track to the other."
        case .mixer: return "EQ, volume faders and a crossfader, like a club mixer."
        case .snap: return "A Flick waits for the next bar, so a bass swap always lands on the 1."
        case .free: return "A Flick lands the moment you flick: your timing decides."
        case .sync: return "Touch Jockey matches the incoming track's tempo and beat for you."
        case .single: return "Each deck's waveform in its own colour: height is loudness, the bright core is the bass."
        case .spectrum: return "Coloured by frequency, like club DJ software: red bass, green mids, blue highs."
        }
    }

    /// The ⓘ help: what the level is, and when to move on.
    var help: String {
        switch self {
        case .handoff: return """
            **Handoff lanes**: on the phone (or in the Mac's Handoff panel), one lane each for **LOWS**, **MIDS** and **HIGHS**. Slide a lane from one deck to the other to hand that part of the music over.

            **Move up when you can** blend a whole track with the lanes without thinking about them: the new hats come in early, the bass swaps on a phrase, and the old track has gone by the end.
            """
        case .mixer: return """
            **Mixer**: the real thing, on the Mac and on the phone. Each deck has **HIGH**, **MID** and **LOW** EQ and a **volume** fader, with a **crossfader** between them.

            Do the same moves as with the lanes: bring the new track in with its LOW killed, then swap the bass on a phrase. To finish, **stop or pause** the old track.

            Step back to the lanes any time; the sound carries over.
            """
        case .snap: return """
            **Snap to the bar**: Flick a lane and it swaps exactly on the next **bar** (every 4 beats), so a bass swap can't land off the beat.

            **Move up when you can** feel the 1 coming: count 1-2-3-4 with the music, and your flicks would land on the 1 even without the snap.
            """
        case .free: return """
            **Free**: a Flick swaps the band **the moment you flick**, with a tiny fade so it doesn't click. Early or late, you'll hear it.

            Flicks are part of the **handoff lanes**. On the mixer you swap the bass with the LOW EQ by hand.

            If swaps keep landing off the beat, step back to **snap** for a while.
            """
        case .sync: return """
            **SYNC**: the incoming track follows the master's **tempo** and **beat**, so the two never drift apart and you can focus on the blend.

            Beat-matching by ear will be the next level.
            """
        case .single: return """
            **One colour**: each deck's waveform in its own colour. **Height** is how loud the music is, and the **bright core** is the bass, so you can see where the kick drops out and comes back.

            **Try frequency colours** once you can spot the breakdowns and drops at a glance, and want to see the vocals and hi-hats too.
            """
        case .spectrum: return """
            **Frequency colours**: the waveform is coloured by what's playing, the way rekordbox and Serato show it.

            - **Red**: bass and kick.
            - **Green**: mids: vocals, chords, synth leads.
            - **Blue**: highs: hi-hats, cymbals, claps.

            Mixed colours mean several at once: **yellow** is bass with mids, **white** is everything. A blend point jumps out: a stretch with no red is a breakdown, and the red coming back is the drop.
            """
        }
    }

    /// Tooltip on a level the user isn't on, for a change they might not expect.
    var switchTip: String? {
        switch self {
        case .handoff: return "**Back to the handoff lanes**: the Mixer panel and the phone switch to the lanes right away. The sound carries over; the EQ and faders reset."
        case .mixer: return "**Move up to the mixer**: the Mixer panel and the phone switch to EQ and faders right away. The sound carries over."
        default: return nil
        }
    }
}

extension Assist {
    var title: String {
        switch self {
        case .cueMatch: return "Cue a match"
        case .libraryHints: return "Library colours"
        case .startSuggestion: return "Suggested start"
        case .cueButtons: return "CUE buttons"
        case .pickPartner: return "Pick track B for me"
        }
    }

    var line: String {
        switch self {
        case .cueMatch: return "A button that loads a track that blends with the playing one."
        case .libraryHints: return "Fit and key colours show which tracks suit the playing one."
        case .startSuggestion: return "The line-up view suggests where the next track comes in."
        case .cueButtons: return "Set your own cue points, and preview from them."
        case .pickPartner: return "With nothing playing, pick track A and TJ cues a track that blends with it on the other deck."
        }
    }
}

extension GameLevel {
    /// The goal's unit in words: "clean handoffs" plus any condition.
    var goalLine: String {
        "clean handoffs" + (goal.ownFittingPick ? " with tracks you pick that fit" : "")
    }

    /// The whole goal: "3 clean handoffs", or the checklist.
    var goalText: String {
        goal.isChecklist ? "every step of its lesson, once" : "\(goal.handoffs) \(goalLine)"
    }

    /// What the level teaches and how to pass it, for its ⓘ help.
    var help: String {
        let pass = goal.isChecklist ? "**To pass**: do every step of the lesson once."
            : "**To pass**: \(goal.handoffs) \(goalLine) (every check on the scorecard passed)."
        switch number {
        case 0: return """
            **Level 0: The basics**. Load and play a track, count along through a **phrase** (8 bars of 4 beats), then start a second track on the next phrase line with **Next phrase**.

            The steps tick off by themselves as you do them.

            \(pass)
            """
        case 1: return """
            **Level 1: First handoff**. Start the next track with **Next phrase**, slide the **highs** and **mids** across, then flick the **bass** over on a phrase line. Bass swaps snap to the next bar for you.

            Every helper is on. Pick **track A** from the library while nothing is playing, and TJ picks a **track B** that blends with it (preferring tracks already on this Mac) and cues both, ready to mix. **Cue a match** finds another B.

            \(pass)
            """
        case 2: return """
            **Level 2: Choose the next track**. **Cue a match** is gone: pick the next track from the library yourself. A green **Fit** dot and a green or gold **Key** mean it suits the playing track.

            A track that Go practice or Cue a match chose doesn't count.

            \(pass)
            """
        case 3: return """
            **Level 3: Time it yourself**. Bass swaps now land **the moment you flick**, not on the next bar: count the bars along with the music and flick on the ONE of a phrase.

            You also get the **CUE** buttons, to set your own starting points.

            \(pass)
            """
        default: return """
            **Level 4: Read the keys**. The library no longer colours **tempo** and **key** for you, and the line-up view no longer suggests a start spot. Read the **BPM** and **Camelot key** yourself: within about 6% on tempo, and the same number, one step either side, or the same number with the other letter.

            \(pass)
            """
        }
    }
}
