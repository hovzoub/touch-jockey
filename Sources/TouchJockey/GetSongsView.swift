import AppKit
import SwiftUI
import TJCore

/// The **Get songs** drawer beside the library: find a song on YouTube Music or SoundCloud (or
/// in the Shazam list with external HotRip), preview it and add it to the library.
struct GetSongsView: View {
    @EnvironmentObject var gs: GetSongsModel
    @EnvironmentObject var lib: LibraryModel
    @EnvironmentObject var m: AppModel
    @FocusState private var searchFocused: Bool
    /// The result whose name is being checked before it downloads.
    @State private var opened: Client.SearchResult?
    @State private var hovered: String?

    typealias Client = HotRipClient

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if gs.engineUp == false {
                if gs.builtIn {
                    Text("Get songs tools are missing. Use a complete Touch Jockey build.").font(.tj(12)).foregroundColor(TJ.rose)
                } else { engineDown }
            } else {
                tabs
                switch gs.tab {
                case .search: searchTab
                case .shazam: shazamTab
                case .link: linkTab
                case .downloads: downloadList
                }
            }
            // With HotRip down there are no tabs, so downloads still in flight show here.
            if gs.engineUp == false, !gs.downloads.isEmpty { downloadList }
            Spacer(minLength: 0)
            Text(destination).font(.tj(10.5)).foregroundColor(TJ.mute).lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(TJ.bg)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(TJ.mint, lineWidth: 2))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .sheet(item: $opened) { r in
            SongPreviewView(result: r, client: gs.client, inLibrary: gs.inLibrary(artist: r.artist, title: r.title) != nil,
                            headphones: m.headphones?.uid, format: gs.outputFormat) { artist, title in
                gs.get(r, artist: artist, title: title)
            }
        }
    }

    private var destination: String {
        if let r = lib.remote { return "New songs go to \(r.host) · \(GetSongsModel.serverFolder)/, with a copy on this Mac so they play at once" }
        return "New songs go to \(lib.root.lastPathComponent)/\(GetSongsModel.serverFolder)/"
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Cap(text: "Get songs")
            InfoTip(gs.builtIn ? Self.builtInHelp : Self.help)
            if gs.builtIn {
                badge("Built in", TJ.mint)
            } else {
                badge(gs.engineUp == true ? "HotRip running" : gs.engineUp == false ? "HotRip not running" : "Connecting…",
                      gs.engineUp == true ? TJ.mint : gs.engineUp == false ? TJ.rose : TJ.mute)
            }
            if let t = gs.tier, gs.engineUp == true {
                switch t {
                case "premium": badge("YT Music: Premium ~258k", TJ.gold)
                case "free": badge("YT Music: Free ~133k", TJ.gold)
                default: EmptyView()
                }
            }
            Spacer()
            Button { gs.toggle() } label: { Label("Back to library", systemImage: "chevron.left") }
                .tjButton(TJ.mint)
                .keyboardShortcut(.cancelAction)
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.tj(10.5, weight: .semibold))
        }
        .foregroundColor(color)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: 1.5))
    }

    private var engineDown: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("HotRip, the downloader, isn't running.").font(.tj(13, weight: .semibold))
            Text("It runs in Docker. Start it here, or with **npm start dev** in \(GetSongsModel.hotripFolder.path).")
                .font(.tj(12)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(gs.startingEngine ? "Starting…" : "Start HotRip") { gs.startEngine() }
                    .tjButton(TJ.mint, filled: true).disabled(gs.startingEngine)
                Button("Check again") { gs.checkEngine() }.tjButton(TJ.sky)
            }
            if let msg = gs.engineMessage {
                Text(msg).font(.tj(11.5)).foregroundColor(TJ.rose).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: Tabs and format

    private var tabs: some View {
        HStack(spacing: 6) {
            tabButton("Search", .search)
            if !gs.builtIn { tabButton(shazamTitle, .shazam) }
            tabButton("Paste a link", .link)
            tabButton(downloadsTitle, .downloads)
            Spacer(minLength: 6)
            if gs.builtIn {
                Text("M4A").font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.gold)
                    .tip("Saves the source audio with the artist and title you choose. Quality depends on the upload.")
            } else {
                HStack(spacing: 0) {
                    ForEach([Client.Format.flac, .mp3], id: \.self) { f in
                        Button { gs.format = f } label: {
                            Text(f.label).font(.tj(11.5, weight: .semibold))
                                .foregroundColor(gs.format == f ? .black : TJ.gold)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(gs.format == f ? TJ.gold : Color.clear)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).pointingHandCursor()
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TJ.gold, lineWidth: 2))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .tip("**FLAC** is lossless and big (about 30–50 MB a song). **MP3 320k** is a fifth of that and sounds the same on most speakers.\n\nNew downloads use the one chosen here.")
            }
        }
    }

    /// "Downloads (2)" counts the ones still going, so a Get from another tab shows up.
    private var downloadsTitle: String {
        let running = gs.downloads.filter(\.active).count
        return running > 0 ? "Downloads (\(running))" : "Downloads"
    }

    private var shazamTitle: String {
        let missing = gs.shazam.filter { !$0.inLibrary && !$0.queued }.count
        return gs.shazam.isEmpty ? "Shazam" : "Shazam (\(missing) missing)"
    }

    private func tabButton(_ title: String, _ tab: GetSongsModel.Tab) -> some View {
        Button(title) {
            gs.tab = tab
            if tab == .shazam, gs.shazam.isEmpty, !gs.shazamLoading { gs.loadShazam() }
        }
        .tjButton(TJ.sky, filled: gs.tab == tab)
    }

    // MARK: Search

    private var searchTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundColor(TJ.mute)
                    TextField(gs.builtIn ? "Search YouTube and SoundCloud" : "Artist and title", text: $gs.query)
                        .textFieldStyle(.plain).focused($searchFocused)
                        .onSubmit { gs.search() }
                    if gs.searching { ProgressView().controlSize(.mini) }
                }
                .padding(.horizontal, 8).frame(height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(searchFocused ? TJ.sky : Color.white.opacity(0.15), lineWidth: 1.5))
                Button("Search") { gs.search() }.tjButton(TJ.sky)
                    .disabled(gs.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .onAppear { searchFocused = true }
            if let e = gs.searchError {
                Text(e).font(.tj(11.5)).foregroundColor(TJ.mute)
            }
            if gs.builtIn, gs.results.isEmpty, !gs.searching, gs.searchError == nil {
                Text("Search by artist or title. Click a result to preview it and choose a name before saving.")
                    .font(.tj(12)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
            }
            if !gs.results.isEmpty {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(gs.results) { r in resultRow(r) }
                    }
                }
                .frame(maxHeight: .infinity)
                if gs.outputFormat == .flac, gs.results.contains(where: { $0.source == .youtube_music }) {
                    Text("YouTube Music gives about 258k at best, so FLAC from it is a lossless copy of a lossy file. SoundCloud is true FLAC only when the artist uploaded it.")
                        .font(.tj(10.5)).foregroundColor(TJ.mute).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func resultRow(_ r: Client.SearchResult) -> some View {
        let have = gs.inLibrary(artist: r.artist, title: r.title)
        return HStack(spacing: 10) {
            artwork(r.thumbnailUrl)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.title).font(.tj(12.5, weight: .semibold)).lineLimit(1)
                Text(r.artist).font(.tj(11.5)).foregroundColor(TJ.mute).lineLimit(1)
            }
            Spacer(minLength: 6)
            sourceBadge(r.source)
            Text(duration(r.durationSec)).font(.tj(11).monospacedDigit()).foregroundColor(TJ.mute).frame(width: 36, alignment: .trailing)
            Group {
                if gs.getting(r.url) {
                    Text("Getting").font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.sky)
                } else if have != nil {
                    Image(systemName: "checkmark").font(.tj(11.5, weight: .bold)).foregroundColor(TJ.mint).help("In your library")
                }
            }
            .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(gs.getting(r.url) ? TJ.sky.opacity(0.07) : hovered == r.url ? Color.white.opacity(0.05) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? r.url : (hovered == r.url ? nil : hovered) }
        .onTapGesture { opened = r }
        .pointingHandCursor()
    }

    private func artwork(_ url: String?) -> some View {
        AsyncImage(url: url.flatMap(URL.init)) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
            .frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func sourceBadge(_ s: Client.Source) -> some View {
        let color = s == .youtube_music ? TJ.rose : s == .soundcloud ? TJ.b : TJ.a
        return Text(gs.client.label(s)).font(.tj(10, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color, lineWidth: 1.5))
    }

    private func duration(_ s: Double?) -> String {
        guard let s, s > 0 else { return "" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }

    // MARK: Paste a link

    private var linkTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(gs.builtIn ? "Full YouTube or SoundCloud track link" : "A SoundCloud, YouTube Music or Mixcloud link", text: $gs.link)
                    .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.15), lineWidth: 1.5))
                    .onSubmit { gs.getLink() }
                Button("Get") { gs.getLink() }.tjButton(TJ.mint).disabled(gs.linkSource == nil)
            }
            if !gs.link.isEmpty, gs.linkSource == nil {
                Text(gs.builtIn ? "Paste the full https link to one public track." : "Use a SoundCloud, YouTube or Mixcloud link.").font(.tj(11.5)).foregroundColor(TJ.rose)
            }
        }
    }

    // MARK: Shazam

    @ViewBuilder private var shazamTab: some View {
        if let s = gs.spotify, !s.connected {
            VStack(alignment: .leading, spacing: 8) {
                if s.configured {
                    Text("Connect your Spotify account so Touch Jockey can read **My Shazam Tracks**.").font(.tj(12))
                    HStack(spacing: 8) {
                        Button("Connect Spotify") { gs.connectSpotify() }.tjButton(TJ.mint, filled: true)
                        Button("I've connected it") { gs.loadShazam() }.tjButton(TJ.sky)
                    }
                } else {
                    Text("Spotify isn't set up in HotRip yet. In \(GetSongsModel.hotripFolder.path), run **npm start run spotify config <clientId>** with your Spotify app's client id (HotRip's README has the steps), then come back here.")
                        .font(.tj(12)).fixedSize(horizontal: false, vertical: true)
                    Button("Check again") { gs.loadShazam() }.tjButton(TJ.sky)
                }
            }
        } else if let e = gs.shazamError {
            VStack(alignment: .leading, spacing: 8) {
                Text(e).font(.tj(12)).foregroundColor(TJ.rose).fixedSize(horizontal: false, vertical: true)
                Button("Try again") { gs.loadShazam() }.tjButton(TJ.sky)
            }
        } else if gs.shazamLoading && gs.shazam.isEmpty {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading My Shazam Tracks…").font(.tj(12)).foregroundColor(TJ.mute) }
        } else {
            shazamList
        }
    }

    private var shazamList: some View {
        let missing = gs.shazam.filter { !$0.inLibrary }
        let rows = gs.showAllShazam ? gs.shazam : missing
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("My Shazam Tracks").font(.tj(12.5, weight: .semibold))
                    Text("from Spotify · \(gs.shazam.count) tracks · \(gs.shazam.count - missing.count) already in your library")
                        .font(.tj(11)).foregroundColor(TJ.mute)
                }
                Spacer()
                Picker("", selection: $gs.showAllShazam) {
                    Text("Missing").tag(false)
                    Text("All").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 130)
                Button { gs.loadShazam() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).foregroundColor(TJ.mute).pointingHandCursor()
                    .tip("**Read the list again** from Spotify.")
            }
            if rows.isEmpty {
                Text("Every Shazamed song is in your library.").font(.tj(12)).foregroundColor(TJ.mute)
            }
            ScrollView {
                VStack(spacing: 2) { ForEach(rows) { shazamRow($0) } }
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 10) {
                let n = gs.checkedShazam.count
                Button(n == 0 ? "Get checked" : "Get \(n) checked") { gs.getChecked() }
                    .tjButton(TJ.mint, filled: true).disabled(n == 0)
                Text("Below 70% a match is left unchecked: a wrong match is a bad file in the library.")
                    .font(.tj(10.5)).foregroundColor(TJ.mute).lineLimit(2)
            }
        }
    }

    private func shazamRow(_ row: GetSongsModel.ShazamRow) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { row.checked }, set: { v in gs.setRow(row.id) { $0.checked = v } }))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(row.inLibrary || row.queued || !isMatched(row))
            artwork(row.track.artworkUrl)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.track.title).font(.tj(12.5, weight: .semibold)).lineLimit(1)
                Text([row.artist, shazamed(row.track.addedAt)].compactMap { $0 }.joined(separator: " · "))
                    .font(.tj(11.5)).foregroundColor(TJ.mute).lineLimit(1)
            }
            Spacer(minLength: 6)
            matchCell(row)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(row.checked ? TJ.mint.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func isMatched(_ row: GetSongsModel.ShazamRow) -> Bool {
        if case .matched = row.state { return true }
        return false
    }

    @ViewBuilder private func matchCell(_ row: GetSongsModel.ShazamRow) -> some View {
        if row.inLibrary {
            Label("In library", systemImage: "checkmark").font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.mint)
        } else if row.queued {
            Text("Getting").font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.sky)
        } else {
            switch row.state {
            case .pending: Text("Waiting to search").font(.tj(11.5)).foregroundColor(TJ.mute)
            case .matching: HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("Searching…").font(.tj(11.5)).foregroundColor(TJ.mute) }
            case .matched(let best, let others):
                let score = best.score ?? 0
                sourceBadge(best.source)
                Text("\(Int((min(score, 1) * 100).rounded()))% match").font(.tj(11.5))
                    .foregroundColor(score >= GetSongsModel.checkScore ? TJ.mint : TJ.gold)
                    .tip("**\(best.artist) · \(best.title)**\(best.durationSec.map { " (\(duration($0)))" } ?? "")\n\nHow well its title, artist and length agree with Spotify's.")
                pickMenu(row, others)
            case .weak(let others):
                Text(others.isEmpty ? "No match found" : "No good match").font(.tj(11.5)).foregroundColor(others.isEmpty ? TJ.rose : TJ.gold)
                if !others.isEmpty { pickMenu(row, others) }
                Button("Search") {
                    gs.query = "\(row.track.artists.first ?? "") \(GetSongsModel.cleanTitle(row.track.title, credits: true))"
                    gs.tab = .search
                    gs.search()
                }
                .tjButton(TJ.sky)
            case .failed(let e):
                Text("Search failed").font(.tj(11.5)).foregroundColor(TJ.rose).tip(e)
            }
        }
    }

    private func pickMenu(_ row: GetSongsModel.ShazamRow, _ others: [Client.SearchResult]) -> some View {
        Menu {
            ForEach(others) { r in
                Button("\(r.artist) · \(r.title)  (\(r.source.label), \(duration(r.durationSec)), \(Int((min(r.score ?? 0, 1) * 100).rounded()))%)") {
                    gs.pick(r, for: row.id)
                }
            }
        } label: { Text("Pick…").font(.tj(11.5)) }
        .menuStyle(.borderlessButton).fixedSize().disabled(others.isEmpty)
    }

    private func shazamed(_ iso: String?) -> String? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        guard let d = f.date(from: iso) else { return nil }
        return "Shazamed " + d.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: Downloads

    private var downloadList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if gs.downloads.isEmpty {
                    Text("Nothing downloaded yet. Click Get on a search result, a Shazam song or a link.")
                        .font(.tj(12)).foregroundColor(TJ.mute)
                }
                Spacer()
                if gs.downloads.contains(where: { !$0.active }) {
                    Button("Clear finished") { gs.clearFinished() }.buttonStyle(.borderless).font(.tj(11)).foregroundColor(TJ.mute)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(gs.downloads.reversed()) { downloadRow($0) }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func downloadRow(_ d: GetSongsModel.Download) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(d.name).font(.tj(12, weight: .semibold)).lineLimit(1).foregroundColor(d.stage == .waiting ? TJ.mute : .white)
                Spacer(minLength: 6)
                Text(status(d)).font(.tj(11)).foregroundColor(statusColor(d)).lineLimit(1)
                if d.stage == .done, let p = d.path, lib.track(at: p) != nil {
                    let deck = m.incomingForLoading
                    Button("Load \(deck == 0 ? "A" : "B")") { m.load(URL(fileURLWithPath: p), into: deck) }
                        .tjButton(TJ.deck(deck))
                } else if case .failed = d.stage, d.source == .soundcloud, !d.handedOff, let alt = Optional(d) {
                    Button(gs.builtIn ? "Search again" : "Try YT Music") {
                        let names = [alt.artist, alt.title].filter { !$0.isEmpty }.joined(separator: " ")
                        gs.query = names.isEmpty ? GetSongsModel.linkWords(alt.url) ?? "" : names
                        gs.tab = .search; gs.search()
                    }
                    .tjButton(TJ.sky)
                } else if [.starting, .waiting, .downloading, .converting].contains(d.stage) {
                    Button { gs.cancel(d) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).foregroundColor(TJ.mute).pointingHandCursor()
                        .help("Cancel")
                }
            }
            if let p = progress(d) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.08))
                        RoundedRectangle(cornerRadius: 2).fill(d.stage == .uploading ? TJ.lav : TJ.sky).frame(width: g.size.width * p)
                    }
                }
                .frame(height: 4)
            }
        }
    }

    private func progress(_ d: GetSongsModel.Download) -> Double? {
        switch d.stage {
        case .downloading: return d.percent.map { $0 / 100 }
        case .converting, .moving: return 1
        default: return nil
        }
    }

    private func status(_ d: GetSongsModel.Download) -> String {
        let f = d.format.label
        switch d.stage {
        case .starting: return "\(f) · Starting"
        case .waiting: return "\(f) · Waiting"
        case .downloading:
            if d.percent == nil { return "\(f) · Getting audio…" }
            let eta = d.eta.map { $0 > 0 ? String(format: " · %d:%02d left", Int($0) / 60, Int($0) % 60) : "" } ?? ""
            return "\(f) · Downloading \(Int(d.percent ?? 0))%\(eta)"
        case .converting: return gs.builtIn ? "Adding tags" : "\(f) · Converting and tagging"
        case .moving: return "Adding to the library"
        case .uploading: return "Sending to \(lib.remote?.host ?? "the server")"
        case .uploadWaiting: return "On this Mac, upload waiting"
        case .done: return "In library"
        case .failed(let why): return why
        case .canceled: return "Canceled"
        }
    }

    private func statusColor(_ d: GetSongsModel.Download) -> Color {
        switch d.stage {
        case .done: return TJ.mint
        case .failed: return TJ.rose
        case .uploadWaiting: return TJ.gold
        default: return TJ.mute
        }
    }

    static let builtInHelp = """
        **Search** sends your words to YouTube and SoundCloud. Click a result to **Preview**, edit the artist and title, then **Save to library**. Only save music you have permission to download and use.

        **Paste a link** takes a full link to one public track. Live, protected and sign-in only tracks or tracks without compatible audio may be unavailable.

        **Downloads** shows the queue. Finished songs appear in your library as M4A. If you use a music server, they also upload there. Use **Settings → Library** to change the folder or enable external HotRip.
        """

    static let help = """
        **Get songs** downloads tracks you don't have yet, through **HotRip** (a downloader that runs in Docker on this Mac).

        **Search** looks on YouTube Music, SoundCloud and Mixcloud (its hour-long DJ mixes come last). Songs already in your library have a tick. **Click a result** to see it bigger, **preview** it, fix its artist and title, and **Save to library**.

        A song SoundCloud **protects** can't be downloaded; the same song is then fetched from YouTube Music, when a close match is there.

        **Shazam** lists the songs you Shazamed (Shazam saves them to a Spotify playlist) that aren't in your library yet, each matched to a download. Check the ones you want and click **Get**.

        **FLAC** is lossless; **MP3 320k** is smaller. YouTube Music's own audio is about 258k at best, so FLAC from it doesn't add detail.

        Finished songs go to your music server (and stay on this Mac too), show up in **New**, and get their BPM and key found straight away.
        """
}

