import AppKit
import SwiftUI
import TJCore

/// The library as a full-width table along the bottom of the window: search, recent picks,
/// crates and tags, and every track under the music folder, with sortable columns.
struct LibraryView: View {
    @EnvironmentObject var lib: LibraryModel
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var gs: GetSongsModel
    @FocusState private var searchFocused: Bool
    /// The selected tracks: a click selects one, ⌘-click adds or removes one, ⇧-click a run.
    @State private var selection: Set<String> = []
    /// Where a ⇧-click run starts: the last track clicked without ⇧.
    @State private var anchor: String?
    @State private var bulkGenre: GenreBulkTarget?
    @State private var hovered: String?
    @State private var sortKey: SortKey? = nil
    @State private var ascending = true
    /// Width available to the table, measured once per layout; header and rows share fixed widths from it.
    @State private var tableWidth: CGFloat = 900
    /// A crate or tag being named, or a crate about to be deleted.
    @State private var prompt: NamePrompt?
    /// A track whose details are being edited.
    @State private var editing: SongDetailsTarget?

    enum SortKey: String, CaseIterable { case title, artist, remixer, album, genre, bpm, key, fit, length, added }

    // Column widths (the text columns share what's left).
    private let dotW: CGFloat = 16, bpmW: CGFloat = 62, keyW: CGFloat = 52, lenW: CGFloat = 66, addedW: CGFloat = 70, deckW: CGFloat = 44, loadW: CGFloat = 64
    /// The library colours tempo and key against the playing track (an assist the game takes away at level 4).
    private var hints: Bool { m.has(.libraryHints) }
    /// The Fit column, only while hints are on.
    private var fitW: CGFloat { hints ? 58 : 0 }
    private let gap: CGFloat = 10

    /// Title, artist, remixer, album, genre and tags split what's left after the fixed columns.
    private var textWidths: (title: CGFloat, artist: CGFloat, remixer: CGFloat, album: CGFloat, genre: CGFloat, tags: CGFloat) {
        let fixed = dotW + bpmW + keyW + fitW + lenW + addedW + deckW + loadW + gap * (hints ? 14 : 13) + 16
        let flex = max(250, tableWidth - fixed)
        return (flex * 0.26, flex * 0.17, flex * 0.14, flex * 0.13, flex * 0.12, flex * 0.18)
    }

    var body: some View {
        Panel(color: TJ.lav, fillHeight: true) {
            // One tight stack, so the header and column titles don't get the panel's 10 pt gaps.
            VStack(alignment: .leading, spacing: 4) {
                header
                // Measure the width the panel offers, not the row's own: the columns are sized from it,
                // so measuring the row would never let the table get narrower.
                columnHeaders
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { tableWidth = g.size.width }
                            .onChange(of: g.size.width) { tableWidth = $0 }
                    })
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                list
            }
        }
        // ⌘F jumps to the search field.
        .background(Button("") { searchFocused = true }.keyboardShortcut("f").opacity(0))
        .sheet(item: $prompt) { p in NamePromptView(prompt: p) }
        .sheet(item: $editing) { t in SongDetailsView(target: t).environmentObject(lib).environmentObject(m) }
        .sheet(item: $bulkGenre) { t in GenreBulkView(target: t).environmentObject(lib) }
    }

    // MARK: Header: title, search, Recent/All, status

    private var header: some View {
        HStack(spacing: 12) {
            Cap(text: "Library")
            InfoTip(hints ? Self.help : Self.helpWithoutHints)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(TJ.mute)
                TextField("Search title, artist, remixer, genre or tag", text: $lib.query)
                    .textFieldStyle(.plain).focused($searchFocused)
                if !lib.query.isEmpty {
                    Button { lib.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundColor(TJ.mute)
                }
            }
            .padding(.horizontal, 8).frame(minWidth: 150, idealWidth: 300, maxWidth: 300, minHeight: 24, maxHeight: 24)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(searchFocused ? TJ.sky : Color.white.opacity(0.15), lineWidth: 1.5))
            .tip("**Search** the library by title, artist, remixer, album, genre or tag.\n\nShortcut: **⌘F**")
            // Recent / All / a crate as the app's own buttons: the selected one is filled.
            HStack(spacing: 6) {
                Button("Recent (\(lib.recents.count))") { lib.source = .recent }
                    .tjButton(TJ.lav, filled: lib.source == .recent)
                    .tip("**Recent**: the tracks you loaded onto a deck lately, last one first.")
                Button("New (\(lib.newTracks.count))") { lib.showNew() }
                    .tjButton(TJ.lav, filled: lib.source == .added)
                    .tip("**New**: tracks added to your music folder in the last \(LibraryModel.newDays) days, newest first.\n\nClicking it looks in the folder again, so songs that just arrived show up.")
                Button("All (\(lib.tracks.count))") { lib.source = .all }
                    .tjButton(TJ.lav, filled: lib.source == .all)
                Button { cratesMenu() } label: {
                    HStack(spacing: 4) {
                        Text(lib.selectedCrate.map { "\($0.name) (\($0.paths.count))" } ?? "Crates").lineLimit(1)
                        Image(systemName: "chevron.down").font(.tj(8.5, weight: .bold))
                    }
                    .frame(maxWidth: 190)
                }
                .tjButton(TJ.lav, filled: lib.selectedCrate != nil)
                .tip("**Crates**: your own lists of tracks, such as one for a set you're planning or for a mood. A track can be in several.\n\nClick to show one crate, or to make, rename or delete one.\n\nTo add a track, **right-click** it: the song editor has its crates. A loaded track's deck card has a **Crate** button too.")
                Button { tagsMenu() } label: {
                    HStack(spacing: 4) {
                        Text(lib.tagFilter.map { "Tag: \($0)" } ?? "Tags").lineLimit(1)
                        Image(systemName: "chevron.down").font(.tj(8.5, weight: .bold))
                    }
                    .frame(maxWidth: 150)
                }
                .tjButton(TJ.mint, filled: lib.tagFilter != nil)
                .tip("**Tags**: short labels on tracks, such as where they fit in a night (**Warm-up**, **Peak**) or whether they have a **Vocal**.\n\nClick to show only the tracks with one tag, within the list you're viewing.\n\nTo tag a track, **right-click** it (the song editor has its tags), or click **Tag** on the deck it's loaded on.")
            }
            Spacer()
            Text(status).font(.tj(11)).foregroundColor(TJ.mute).lineLimit(1)
            Button { gs.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle").font(.tj(11, weight: .bold))
                    Text("Get songs")
                }
            }
            .tjButton(TJ.mint, filled: gs.open)
            .tip("**Get songs** you don't have yet: search YouTube Music and SoundCloud, or go through what you Shazamed, and download them into the library.")
        }
    }

    private var status: String {
        if lib.scanning { return "Scanning… \(lib.scanned) files" }
        if lib.online == false, let host = lib.remote?.host { return "\(host) can't be reached: only tracks on this Mac play" }
        if lib.analysing > 0 { return "\(lib.tracks.count) tracks · finding BPM, \(lib.analysing) left" }
        return "\(lib.visible.count) shown · double-click loads into deck \(m.decks[m.incomingForLoading].name)"
    }

    static let help = """
                **Library**: every track in your music folder.

                **Load** a track by double-clicking it (it goes to the next deck), or hover it and press **A** or **B**.

                **Sort** by clicking a column title; click again to reverse.

                **Fit** shows how close each track's tempo is to the track playing now: **green** within 3%, **gold** within 6%, **red** further off. Close tempos blend most easily.

                **BPM?** A question mark means the beat was weak, so the tempo is a guess.

                **Key** is shown in Camelot notation (for example **8A**). Keys that sit next to each other on the Camelot wheel blend smoothly: **green** means the same key or a neighbour of the playing track, **gold** two steps away, **red** a likely clash.

                **Genre** comes from the file's own tag, so it's often broad: "House" covers everything from melodic techno to tech house. Genres come from a fixed list, like tags, so one genre is always spelled one way: a file's "deep-house" shows as **Deep House**, and a name that isn't on the list shows as the listed genre it names, or none. A track can have up to four. To give several tracks one genre, **⌘-click** or **⇧-click** to select them, then **right-click** one. Genres in *italics* are guessed by Touch Jockey from the audio, for tracks whose tag is missing or vague; **right-click** a track to set your own.

                **Crates** are your own lists of tracks, for a set or a mood. **Tags** are short labels such as **Warm-up**, **Peak** or **Vocal**. **Right-click** a track to edit it: its title, artist, remixer, album, genre, crates and tags. The **Crates** and **Tags** buttons show one crate or one tag.

                **Recent** lists the tracks you loaded lately. **New** lists the tracks added to your music folder in the last \(LibraryModel.newDays) days, newest first; the **Added** column shows when. **Search** looks in titles, artists, remixers, albums, genres and tags. **⌘F** jumps to it.

                **Folder**: change it, or rescan it, in **Settings** (**⌘,**).
                """

    /// Level 4 and up: no Fit column, no colours; the user reads tempo and key themselves.
    static let helpWithoutHints = """
                **Library**: every track in your music folder.

                **Load** a track by double-clicking it (it goes to the next deck), or hover it and press **A** or **B**.

                **Sort** by clicking a column title; click again to reverse.

                **Reading a track yourself**: compare its **BPM** with the playing track's. Within about **6%** (7 BPM at 124) blends naturally.

                **Key** is in Camelot notation (for example **8A**). Keys that blend: the **same** key, **one number either side** with the same letter (7A, 9A), or the **same number with the other letter** (8B).

                **BPM?** A question mark means the beat was weak, so the tempo is a guess.

                **Genre** comes from the file's own tag, so it's often broad. **⌘-click** or **⇧-click** several tracks, then **right-click**, to give them all one genre. Genres in *italics* are guessed by Touch Jockey from the audio, for tracks whose tag is missing or vague; **right-click** a track to set your own.

                **Crates** and **Tags**: right-click a track to add it to a crate or tag it; the buttons show one crate or one tag.

                **Recent** lists the tracks you loaded lately. **New** lists the ones added to your music folder in the last \(LibraryModel.newDays) days. **⌘F** jumps to search.
                """

    // MARK: Columns

    private var columnHeaders: some View {
        let w = textWidths
        return HStack(spacing: gap) {
            Color.clear.frame(width: dotW, height: 1)
            sortHeader("Title", .title).frame(width: w.title, alignment: .leading)
            sortHeader("Artist", .artist).frame(width: w.artist, alignment: .leading)
            sortHeader("Remixer", .remixer).frame(width: w.remixer, alignment: .leading)
            sortHeader("Album", .album).frame(width: w.album, alignment: .leading)
            sortHeader("Genre", .genre).frame(width: w.genre, alignment: .leading)
            Text("TAGS").font(.tj(10.5, weight: .bold)).tracking(1).lineLimit(1).fixedSize().foregroundColor(TJ.mute)
                .frame(width: w.tags, alignment: .leading)
            Group {
                sortHeader("BPM", .bpm).frame(width: bpmW, alignment: .trailing)
                sortHeader("Key", .key).frame(width: keyW, alignment: .trailing)
            if hints { sortHeader("Fit", .fit).frame(width: fitW, alignment: .trailing) }
            sortHeader("Length", .length).frame(width: lenW, alignment: .trailing)
            sortHeader("Added", .added).frame(width: addedW, alignment: .trailing)
            Text("DECK").font(.tj(10.5, weight: .bold)).tracking(1).lineLimit(1).fixedSize().foregroundColor(TJ.mute).frame(width: deckW)
            }
            Color.clear.frame(width: loadW, height: 1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }

    private func sortHeader(_ title: String, _ key: SortKey) -> some View {
        Button {
            // Added starts newest first; the rest start ascending.
            if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = key != .added }
        } label: {
            HStack(spacing: 3) {
                Text(title.uppercased()).font(.tj(10.5, weight: .bold)).tracking(1).lineLimit(1).fixedSize()
                if sortKey == key { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.tj(8.5, weight: .bold)) }
            }
            .foregroundColor(sortKey == key ? TJ.gold : TJ.mute)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    // MARK: Rows

    private var rows: [LibraryTrack] {
        let base = lib.visible
        guard let key = sortKey else { return base }
        func cmp(_ a: LibraryTrack, _ b: LibraryTrack) -> Bool {
            switch key {
            case .title: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .artist: return a.artist.localizedCaseInsensitiveCompare(b.artist) == .orderedAscending
            // Tracks without a remixer go last.
            case .remixer: return (a.remixer ?? "\u{10FFFF}").localizedCaseInsensitiveCompare(b.remixer ?? "\u{10FFFF}") == .orderedAscending
            case .album: return a.album.localizedCaseInsensitiveCompare(b.album) == .orderedAscending
            case .genre: return (a.genre ?? "\u{10FFFF}").localizedCaseInsensitiveCompare(b.genre ?? "\u{10FFFF}") == .orderedAscending
            case .bpm: return (a.bpm ?? .infinity) < (b.bpm ?? .infinity)
            case .key: return MusicalKey.sortIndex(a.key) < MusicalKey.sortIndex(b.key)
            case .fit: return (fitRatio(a.bpm) ?? .infinity) < (fitRatio(b.bpm) ?? .infinity)
            case .length: return a.duration < b.duration
            case .added: return (a.added ?? .distantPast) < (b.added ?? .distantPast)
            }
        }
        return base.sorted { ascending ? cmp($0, $1) : cmp($1, $0) }
    }

    private var list: some View {
        let rows = self.rows
        return ScrollView {
            LazyVStack(spacing: 1) {
                if rows.isEmpty {
                    Text(emptyText)
                        .font(.tj(12)).foregroundColor(TJ.mute).padding(.top, 16)
                }
                ForEach(rows) { t in row(t) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func row(_ t: LibraryTrack) -> some View {
        let selected = selection.contains(t.path)
        let isHovered = hovered == t.path
        return HStack(spacing: gap) {
            textCells(t)
            numberCells(t)
            deckCells(t, showLoad: selected || isHovered)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .opacity(lib.isAvailable(t) ? 1 : 0.4)
        .background(selected ? Color.white.opacity(0.08) : isHovered ? Color.white.opacity(0.04) : Color.clear)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? TJ.mint : .clear, lineWidth: 1.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? t.path : (hovered == t.path ? nil : hovered) }
        .pointingHandCursor()
        .onTapGesture(count: 2) { m.load(t.url, into: m.incomingForLoading) }
        .onTapGesture { click(t.path) }
        .onRightClick {
            if selection.count > 1, selection.contains(t.path) {
                bulkGenre = GenreBulkTarget(paths: rows.map(\.path).filter(selection.contains))
            } else {
                selection = [t.path]; anchor = t.path
                editing = SongDetailsTarget(path: t.path)
            }
        }
    }

    /// A click selects one track; ⌘-click adds or removes it; ⇧-click selects the run from the last click.
    private func click(_ path: String) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let a = anchor {
            let order = rows.map(\.path)
            if let i = order.firstIndex(of: a), let j = order.firstIndex(of: path) {
                selection.formUnion(order[min(i, j)...max(i, j)])
                return
            }
        }
        if flags.contains(.command) {
            if selection.contains(path) { selection.remove(path) } else { selection.insert(path) }
        } else {
            selection = [path]
        }
        anchor = path
    }

    private var emptyText: String {
        if lib.scanning { return "Scanning…" }
        if !lib.query.isEmpty { return "No tracks match." }
        if let tag = lib.tagFilter { return "No tracks here are tagged \(tag). Right-click a track to tag it." }
        switch lib.source {
        case .recent: return "Tracks you load show up here."
        case .added: return "Nothing added to your music folder in the last \(LibraryModel.newDays) days."
        case .crate: return "This crate is empty. Right-click a track in All to add it."
        case .all: return "No tracks match."
        }
    }

    /// Fit dot, title, artist, remixer, album, genre, tags.
    @ViewBuilder private func textCells(_ t: LibraryTrack) -> some View {
        let w = textWidths
        Circle().fill(hints ? fitColor(fitRatio(t.bpm)) : .clear).frame(width: 8, height: 8).frame(width: dotW)
        Text(t.title).font(.tj(12.5, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            .frame(width: w.title, alignment: .leading)
        Text(t.artist.isEmpty ? "–" : t.artist).font(.tj(12)).foregroundColor(Color.white.opacity(0.8)).lineLimit(1)
            .frame(width: w.artist, alignment: .leading)
        Text(t.remixer ?? "").font(.tj(12)).foregroundColor(Color.white.opacity(0.8)).lineLimit(1)
            .frame(width: w.remixer, alignment: .leading)
        Text(t.album).font(.tj(12)).foregroundColor(TJ.mute).lineLimit(1)
            .frame(width: w.album, alignment: .leading)
        // A genre guessed from the audio (`GenreSuggestions`) is in italics.
        Text(t.genre ?? "").font(.tj(12)).italic(t.genreGuessed == true).foregroundColor(TJ.mute).lineLimit(1)
            .frame(width: w.genre, alignment: .leading)
        HStack(spacing: 4) {
            ForEach(lib.crates.tags(of: t.path), id: \.self) { tag in
                Text(tag).font(.tj(10, weight: .semibold)).foregroundColor(TJ.mint).lineLimit(1).fixedSize()
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(TJ.mint.opacity(0.14)))
            }
        }
        .frame(width: w.tags, alignment: .leading).clipped()
    }

    // MARK: Crates and tags

    /// The Crates button: show a crate, make one, or rename or delete the one shown.
    private func cratesMenu() {
        var items: [PopMenu.Item] = lib.crates.crates.map { c in
            PopMenu.Item(title: "\(c.name) (\(c.paths.count))", checked: lib.source == .crate(c.id)) { lib.source = .crate(c.id) }
        }
        if items.isEmpty { items.append(PopMenu.Item(title: "No crates yet: right-click a track to start one")) }
        items.append(.separator)
        items.append(PopMenu.Item(title: "New crate…") {
            prompt = NamePrompt(title: "New crate", action: "Create", placeholder: "Sunset set") { name in
                lib.editCrates { if let id = $0.makeCrate(named: name) { lib.source = .crate(id) } }
            }
        })
        if let c = lib.selectedCrate {
            items.append(PopMenu.Item(title: "Rename \(c.name)…") {
                prompt = NamePrompt(title: "Rename crate", action: "Rename", initial: c.name) { name in
                    lib.editCrates { $0.renameCrate(c.id, to: name) }
                }
            })
            items.append(PopMenu.Item(title: "Delete \(c.name)…") {
                prompt = NamePrompt(title: "Delete \(c.name)?", action: "Delete",
                                    message: "The crate goes, but its \(c.paths.count) tracks stay in your library.") { _ in
                    lib.editCrates { $0.deleteCrate(c.id) }
                }
            })
        }
        PopMenu.show(items)
    }

    /// The Tags button: show only tracks with one tag.
    private func tagsMenu() {
        var items = [PopMenu.Item(title: "Any tag", checked: lib.tagFilter == nil) { lib.tagFilter = nil }, .separator]
        items += lib.crates.allTags.map { tag in
            PopMenu.Item(title: "\(tag) (\(lib.crates.count(tag: tag)))", checked: lib.tagFilter == tag) { lib.tagFilter = tag }
        }
        items += [.separator, PopMenu.Item(title: "Right-click a track, or click Tag on a deck, to tag it")]
        PopMenu.show(items)
    }

    /// BPM, key, fit, length.
    @ViewBuilder private func numberCells(_ t: LibraryTrack) -> some View {
        let unsure = (t.bpmConfidence ?? 1) < 0.25
        let ratio = fitRatio(t.bpm)
        Text(t.bpm.map { String(format: unsure ? "%.0f?" : "%.1f", $0) } ?? "…")
            .font(.tj(12)).monospacedDigit()
            .foregroundColor(t.bpm == nil || unsure ? TJ.mute : .primary)
            .frame(width: bpmW, alignment: .trailing)
            .tip(unsure ? "**Unsure BPM**: the beat was weak, so this tempo is a guess.\n\nSync may drift with this track." : "")
        Text(t.key ?? "")
            .font(.tj(12, weight: .semibold)).monospacedDigit()
            .foregroundColor(keyColor(t.key))
            .frame(width: keyW, alignment: .trailing)
        if hints {
            Text(ratio.map { $0 < 0.0005 ? "same" : String(format: "%.1f%%", $0 * 100) } ?? "")
                .font(.tj(12)).monospacedDigit().foregroundColor(fitColor(ratio))
                .frame(width: fitW, alignment: .trailing)
        }
        Text(duration(t.duration)).font(.tj(12)).monospacedDigit().foregroundColor(TJ.mute)
            .frame(width: lenW, alignment: .trailing)
        Text(addedText(t.added)).font(.tj(12)).monospacedDigit().foregroundColor(TJ.mute).lineLimit(1)
            .frame(width: addedW, alignment: .trailing)
    }

    /// "Today", "Yesterday", "Dec 3", or "Mar 2024" for anything older than this year.
    private func addedText(_ date: Date?) -> String {
        guard let date else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return (cal.isDate(date, equalTo: Date(), toGranularity: .year) ? Self.dayFormat : Self.monthFormat).string(from: date)
    }

    private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMd"); return f }()
    private static let monthFormat: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMyyyy"); return f }()

    /// Which deck the track is on, and the load buttons.
    @ViewBuilder private func deckCells(_ t: LibraryTrack, showLoad: Bool) -> some View {
        Group {
            if let i = m.loadedPaths.firstIndex(of: t.path) {
                Text(i == 0 ? "A" : "B").font(.tj(10, weight: .heavy)).foregroundColor(.black)
                    .frame(width: 18, height: 18).background(TJ.deck(i)).clipShape(RoundedRectangle(cornerRadius: 4))
            } else if let f = lib.fetching[t.path] {
                ProgressView(value: f).progressViewStyle(.circular).controlSize(.mini)
                    .tip("**Downloading** from \(lib.remote?.host ?? "the music server"): \(Int(f * 100))%")
            } else if !lib.isLocal(t) {
                Image(systemName: lib.isAvailable(t) ? "icloud" : "icloud.slash")
                    .font(.system(size: 11)).foregroundColor(TJ.mute)
                    .tip(lib.isAvailable(t)
                         ? "**On \(lib.remote?.host ?? "the music server")**: not on this Mac yet. Loading it downloads it first, which takes a few seconds."
                         : "**Not on this Mac**, and \(lib.remote?.host ?? "the music server") can't be reached, so it can't play right now.")
            }
        }
        .frame(width: deckW)
        // The load buttons are always laid out and only faded in, so a row doesn't grow
        // taller (and "pop") when it's hovered: the buttons are taller than the text.
        HStack(spacing: 6) {
            deckButton(t, 0)
            deckButton(t, 1)
        }
        .opacity(showLoad ? 1 : 0)
        .allowsHitTesting(showLoad)
        .accessibilityHidden(!showLoad)
        .frame(width: loadW)
    }

    private func deckButton(_ t: LibraryTrack, _ deck: Int) -> some View {
        Button { m.load(t.url, into: deck) } label: {
            Text(deck == 0 ? "A" : "B").font(.tj(11, weight: .heavy)).foregroundColor(.black)
                .frame(width: 24, height: 20).background(TJ.deck(deck)).clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain).pointingHandCursor().tip("**Load into deck \(deck == 0 ? "A" : "B")**.\n\nIf that deck is playing, it stops.")
    }

    // MARK: Fit

    /// The deck Fit and Key compare with: the newest track playing. Once the incoming track has
    /// started, the next pick follows it, not the track on its way out.
    private var referenceDeck: Int {
        let incoming = 1 - m.outgoing
        return m.decks[incoming].playing ? incoming : m.outgoing
    }

    /// How far a track's tempo is from the playing track's, as a fraction (nearest of its tempo, half and double).
    private func fitRatio(_ bpm: Double?) -> Double? {
        guard hints, let bpm, let ref = m.decks[referenceDeck].bpm, ref > 0 else { return nil }
        return AppModel.tempoFit(bpm, to: ref)
    }

    /// Key colour against the playing track: green = same key or a Camelot neighbour (blends cleanly),
    /// gold = two steps away (use with care), red = clashes.
    private func keyColor(_ key: String?) -> Color {
        guard let key else { return TJ.mute }
        guard hints, let playing = m.decks[referenceDeck].key else { return .primary }
        switch MusicalKey.compatibility(key, playing) {
        case 0: return TJ.mint
        case 1: return TJ.gold
        default: return Color(red: 1.0, green: 0.37, blue: 0.56)
        }
    }

    private func fitColor(_ ratio: Double?) -> Color {
        guard let ratio else { return Color.white.opacity(0.15) }
        return ratio <= 0.03 ? TJ.mint : ratio <= 0.06 ? TJ.gold : Color(red: 1.0, green: 0.37, blue: 0.56)
    }

    private func duration(_ s: Double) -> String {
        guard s > 0 else { return "" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}

// MARK: - Tagging a deck's track

/// The tags of the track on a deck, as a button on its card: click to add or remove a tag
/// without finding the track in the library.
struct DeckTagButton: View {
    @EnvironmentObject var lib: LibraryModel
    let path: String
    let color: Color
    @State private var prompt: NamePrompt?

    var body: some View {
        let tags = lib.crates.tags(of: path)
        Button { menu() } label: {
            DeckChipLabel(icon: "tag", text: tags.isEmpty ? "Tag" : tags.joined(separator: " · "))
        }
        .tjButton(color, filled: !tags.isEmpty, compact: true)
        .tip("**Tags** for this track, such as **Warm-up**, **Peak** or **Vocal**. Click to add or remove one.\n\nThe library's **Tags** button shows only the tracks with a tag.")
        .sheet(item: $prompt) { p in NamePromptView(prompt: p) }
    }

    private func menu() {
        var items = lib.crates.allTags.map { tag in
            PopMenu.Item(title: tag, checked: lib.crates.has(path, tag: tag)) { lib.editCrates { $0.toggleTag(path, tag) } }
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(PopMenu.Item(title: "New tag…") {
            prompt = NamePrompt(title: "New tag", action: "Add", placeholder: "Melodic") { name in
                lib.editCrates { $0.tag(path, name) }
            }
        })
        PopMenu.show(items)
    }
}

/// Deletes the track on a deck, for the song you don't want to hear again: from the library, this
/// Mac and the music server, after a confirmation that lists exactly what goes. The deck keeps
/// playing the audio it already has, so nothing cuts out; the card shows the track as deleted.
struct DeckDeleteButton: View {
    @EnvironmentObject var lib: LibraryModel
    @EnvironmentObject var m: AppModel
    let path: String
    let color: Color
    @State private var plan: LibraryModel.DeletePlan?
    @State private var confirm = false
    @State private var deleting = false
    @State private var failure: String?

    var body: some View {
        Button {
            failure = nil
            plan = lib.deletePlan(path)
            confirm = plan != nil
        } label: {
            DeckChipLabel(icon: "trash", text: deleting ? "Deleting…" : "Delete", menu: false)
        }
        .tjButton(TJ.rose, compact: true)
        .disabled(deleting || !lib.canDelete(path))
        .tip("**Delete** this song for good: from the library, this Mac and the music server, so it never comes up again. You'll see exactly what goes first.\n\nIt keeps playing until you load another track on this deck, so nothing cuts out.")
        .confirmationDialog(title, isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
        } message: {
            Text(plan?.message ?? "")
        }
        .alert("Couldn't delete it", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var title: String {
        guard let t = lib.track(at: path) else { return "Delete this song?" }
        let name = t.title, artist = t.artist
        return artist.isEmpty ? "Delete “\(name)”?" : "Delete “\(name)” by \(artist)?"
    }

    private func delete() {
        deleting = true
        lib.deleteTrack(path) { result in
            deleting = false
            switch result {
            case .success(let summary): m.status = summary
            case .failure(let error): failure = error.localizedDescription
            }
        }
    }
}

/// The crates the track on a deck is in, as a button on its card beside its tags: click to put
/// it in a crate or take it out (it can be in several), or to make a new crate for it.
struct DeckCrateButton: View {
    @EnvironmentObject var lib: LibraryModel
    let path: String
    let color: Color
    @State private var prompt: NamePrompt?

    var body: some View {
        let names = lib.crates.crates.filter { lib.crates.contains($0.id, path) }.map(\.name)
        Button { menu() } label: {
            DeckChipLabel(icon: "shippingbox", text: names.isEmpty ? "Crate" : names.joined(separator: " · "))
        }
        .tjButton(color, filled: !names.isEmpty, compact: true)
        .tip("**Crates** this track is in: your own playlists, such as a set or a night. A track can be in several. Click to add it to one or take it out, or to make a new crate.\n\nThe library's **Crates** button shows a crate's tracks.")
        .sheet(item: $prompt) { p in NamePromptView(prompt: p) }
    }

    private func menu() {
        var items = lib.crates.crates.map { c in
            PopMenu.Item(title: c.name, checked: lib.crates.contains(c.id, path)) { lib.editCrates { $0.toggle(path, in: c.id) } }
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(PopMenu.Item(title: "New crate…") {
            prompt = NamePrompt(title: "New crate", action: "Add", placeholder: "Friday warm-up") { name in
                // makeCrate returns the crate that already has this name, if there is one.
                lib.editCrates { c in if let id = c.makeCrate(named: name) { c.add(path, to: id) } }
            }
        })
        PopMenu.show(items)
    }
}

/// The label of a deck card's Tag or Crate button: icon, names (or the button's name), and a menu arrow.
struct DeckChipLabel: View {
    let icon: String
    let text: String
    /// The little arrow that says the chip opens a menu.
    var menu = true

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.tj(9, weight: .semibold))
            Text(text).lineLimit(1)
            if menu { Image(systemName: "chevron.down").font(.tj(7.5, weight: .bold)) }
        }
        .frame(maxWidth: 150, alignment: .leading)
    }
}

// MARK: - Naming a crate or tag

/// A crate or tag to name, or (with a message and no field) something to confirm.
struct NamePrompt: Identifiable {
    let id = UUID()
    var title: String
    var action: String
    var initial = ""
    var placeholder = ""
    /// Set for a confirmation: no name field, and the action is destructive.
    var message: String? = nil
    var done: (String) -> Void
}

private struct NamePromptView: View {
    let prompt: NamePrompt
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Cap(text: prompt.title)
            if let message = prompt.message {
                Text(message).font(.tj(12.5)).fixedSize(horizontal: false, vertical: true)
            } else {
                TextField(prompt.placeholder, text: $name)
                    .textFieldStyle(.plain).font(.tj(13)).focused($focused)
                    .padding(.horizontal, 8).frame(height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(TJ.lav, lineWidth: 1.5))
                    .onSubmit(submit)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
                Button(prompt.action, action: submit)
                    .tjButton(prompt.message == nil ? TJ.lav : Color(red: 1.0, green: 0.37, blue: 0.56), filled: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(prompt.message == nil && name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
        .modalStyle(prompt.message == nil ? TJ.lav : Color(red: 1.0, green: 0.37, blue: 0.56))
        .preferredColorScheme(.dark)
        .onAppear { name = prompt.initial; focused = true }
    }

    private func submit() {
        guard prompt.message != nil || !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        prompt.done(name)
        dismiss()
    }
}
