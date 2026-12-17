import SwiftUI
import TJCore

/// A track to edit in `SongDetailsView`.
struct SongDetailsTarget: Identifiable {
    let path: String
    var id: String { path }
}

/// The song editor, opened by right-clicking a library track: the title, artist, album and genre
/// the library shows, and the track's crates and tags. Details are saved as overrides
/// (`DetailOverrides`, `GenreOverrides`), so the file isn't changed and a track that's only on the
/// music server can be edited too. Nothing is saved until **Save**.
struct SongDetailsView: View {
    let target: SongDetailsTarget
    @EnvironmentObject var lib: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var remixer = ""
    /// The remixer read from the title, when the user hasn't chosen one.
    @State private var foundRemixer: String?
    @State private var genres: [String] = []
    /// The library's genres, most used first, for the genre picker.
    @State private var commonGenres: [String] = []
    /// The picker waits for `load`, so it opens on the family of the track's genre.
    @State private var loaded = false
    @State private var file: LibraryTrack?
    /// The genre guessed from the audio, when that's what the library shows: kept as it is, it
    /// stays a guess rather than becoming the user's own.
    @State private var guessedGenre: String?
    /// Crates the track will be in, by id, and new crates to make for it, by name.
    @State private var inCrates: Set<UUID> = []
    @State private var newCrates: [String] = []
    @State private var tags: Set<String> = []
    /// Tags typed here that aren't on any track yet.
    @State private var newTags: [String] = []
    @State private var crateName = ""
    @State private var tagName = ""
    @FocusState private var focused: Field?
    /// What a delete would remove, while its confirmation is up.
    @State private var deletePlan: LibraryModel.DeletePlan?
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?

    enum Field { case title, artist, album, remixer, crate, tag }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Cap(text: "Song details")
                InfoTip("""
                    **Song details** change what the library shows for this track: its **title**, **artist**, **album**, **remixer** and **genre**, and which **crates** and **tags** it has.

                    The audio file isn't changed, so it works for tracks that are only on the music server too. Other apps still see the file's own tags.

                    The **remixer** is read from the title's brackets: "One By One (Stephen Jusko & DJ Blacklow Remix)" is a remix by Stephen Jusko & DJ Blacklow. Type another to correct it.

                    **Genres** come from a fixed list, up to \(GenreNames.maxGenres): click one to add it or take it off, or type in **Find a genre** and press Return. With none picked, the file's own genre shows.

                    Empty the album or remixer for none. An emptied title or artist goes back to the file's. **Use the file's tags** puts them all back.
                    """)
            }
            Group {
                field("Title", $title, file?.title, .title)
                field("Artist", $artist, file?.artist, .artist)
                field("Album", $album, (file?.album).flatMap { $0.isEmpty ? nil : $0 } ?? "No album", .album)
                field("Remixer", $remixer, foundRemixer ?? "No remixer", .remixer)
            }
            HStack(alignment: .top, spacing: 10) {
                Text("Genres").font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 60, alignment: .leading)
                    .padding(.top, 5)
                if loaded {
                    GenrePicker(selection: $genres, common: commonGenres, emptyText: noGenreText)
                }
            }
            Text((target.path as NSString).lastPathComponent)
                .font(.tj(10.5)).foregroundColor(TJ.mute).lineLimit(1).truncationMode(.middle)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            section("Crates") {
                ForEach(lib.crates.crates, id: \.id) { c in
                    chip(c.name, on: inCrates.contains(c.id), color: TJ.lav) { inCrates.formSymmetricDifference([c.id]) }
                }
                ForEach(newCrates, id: \.self) { name in
                    chip(name, on: true, color: TJ.lav) { newCrates.removeAll { $0 == name } }
                }
                addField("New crate", $crateName, .crate) { name in
                    if let c = lib.crates.crates.first(where: { $0.name.lowercased() == name.lowercased() }) {
                        inCrates.insert(c.id)
                    } else if !newCrates.contains(where: { $0.lowercased() == name.lowercased() }) {
                        newCrates.append(name)
                    }
                }
            }
            section("Tags") {
                ForEach(lib.crates.allTags + newTags, id: \.self) { tag in
                    chip(tag, on: tags.contains(tag), color: TJ.mint) { tags.formSymmetricDifference([tag]) }
                }
                addField("New tag", $tagName, .tag) { name in
                    if let known = (lib.crates.allTags + newTags).first(where: { $0.lowercased() == name.lowercased() }) {
                        tags.insert(known)
                    } else {
                        newTags.append(name); tags.insert(name)
                    }
                }
            }

            if let deleteError {
                Text("Couldn't delete it: \(deleteError)").font(.tj(11.5)).foregroundColor(TJ.rose)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Use the file's tags", action: useFileTags)
                    .tjButton(TJ.mute)
                Button(deleting ? "Deleting…" : "Delete song") {
                    deleteError = nil
                    deletePlan = lib.deletePlan(target.path)
                    confirmDelete = deletePlan != nil
                }
                .tjButton(TJ.rose)
                .disabled(deleting || !lib.canDelete(target.path))
                .tip(lib.canDelete(target.path)
                     ? "**Delete song** for good: from the music server too, not just this library. You'll be asked first."
                     : "It's on a deck. Eject it to delete it.")
                .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive, action: delete)
                } message: {
                    Text(deleteMessage)
                }
                Spacer()
                Button("Cancel") { dismiss() }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
                Button("Save", action: save).tjButton(TJ.lav, filled: true).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 500)
        .modalStyle(TJ.lav)
        // A sheet is its own window: its tips need their own layer, or they draw in the main window, under the sheet.
        .tooltipScope("tjSongDetailsTooltipSpace")
        .preferredColorScheme(.dark)
        .onAppear { TooltipCenter.shared.hideAll(); load() }
    }

    private func field(_ label: String, _ text: Binding<String>, _ placeholder: String?, _ f: Field) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 60, alignment: .leading)
            TextField(placeholder ?? "", text: text)
                .textFieldStyle(.plain).font(.tj(13)).focused($focused, equals: f)
                .padding(.horizontal, 8).frame(height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused == f ? TJ.lav : Color.white.opacity(0.15), lineWidth: 1.5))
                .onSubmit(save)
        }
    }

    private func section<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 60, alignment: .leading)
                .padding(.top, 5)
            FlowLayout(spacing: 6) { content() }
        }
    }

    /// A crate or tag the track has (filled) or doesn't (outlined); a click toggles it.
    private func chip(_ name: String, on: Bool, color: Color, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) { Text(name).lineLimit(1) }.tjButton(color, filled: on)
    }

    /// A small field that adds what's typed when Return is pressed (an empty one saves).
    private func addField(_ placeholder: String, _ text: Binding<String>, _ f: Field, add: @escaping (String) -> Void) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain).font(.tj(12)).focused($focused, equals: f)
            .padding(.horizontal, 7).frame(width: 110, height: 24)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused == f ? TJ.lav : Color.white.opacity(0.15), lineWidth: 1.5))
            .onSubmit {
                let name = text.wrappedValue.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { save(); return }
                add(name)
                text.wrappedValue = ""
                focused = f
            }
    }

    /// Fields start filled with what the library shows now, ready to edit.
    private func load() {
        file = lib.fileTrack(at: target.path)
        let shown = lib.track(at: target.path) ?? file
        title = shown?.title ?? ""
        artist = shown?.artist ?? ""
        album = shown?.album ?? ""
        foundRemixer = lib.foundRemixer(at: target.path)
        remixer = shown?.remixer ?? ""
        genres = GenreNames.split(shown?.genre)
        commonGenres = GenrePicker.common(in: lib.tracks)
        guessedGenre = shown?.genreGuessed == true ? shown?.genre : nil
        inCrates = Set(lib.crates.crates.filter { lib.crates.contains($0.id, target.path) }.map(\.id))
        tags = Set(lib.crates.tags(of: target.path))
        focused = .title
        loaded = true
    }

    /// With no genre picked, the file's own genre shows (or the guess from the audio).
    private var noGenreText: String {
        guard let g = file?.genre ?? guessedGenre else { return "No genre" }
        return "None picked: shows \(g)"
    }

    private var shownName: String {
        let t = title.trimmingCharacters(in: .whitespaces).isEmpty ? (file?.title ?? "this song") : title
        let a = artist.trimmingCharacters(in: .whitespaces).isEmpty ? file?.artist : artist
        return a.map { "“\(t)” by \($0)" } ?? "“\(t)”"
    }

    private var deleteTitle: String { "Delete \(shownName)?" }

    /// Exactly what goes, file by file, so nothing is a surprise.
    private var deleteMessage: String {
        guard let p = deletePlan else { return "" }
        var lines: [String] = []
        if let server = p.serverFile {
            lines.append("Deletes the file on \(p.host ?? "the music server") for good (it can't be put back):\n\(server)")
            if let local = p.localFile { lines.append("Deletes its copy on this Mac:\n\(local)") }
        } else if let local = p.localFile {
            lines.append("Moves the file to the Trash (it's the only copy):\n\(local)")
        }
        var also: [String] = []
        if !p.crates.isEmpty { also.append("crates: \(p.crates.joined(separator: ", "))") }
        if !p.tags.isEmpty { also.append("tags: \(p.tags.joined(separator: ", "))") }
        if p.hasAnalysis { also.append("its beat analysis") }
        if p.hasEdits { also.append("your edited details") }
        also.append("recently played")
        lines.append("Also removes it from Touch Jockey's \(also.joined(separator: "; ")).")
        if p.serverFile != nil {
            lines.append("If Lidarr still monitors its album, it may download it again: unmonitor it there.")
        }
        return lines.joined(separator: "\n\n")
    }

    private func delete() {
        deleting = true
        lib.deleteTrack(target.path) { error in
            deleting = false
            if let error { deleteError = error.localizedDescription } else { dismiss() }
        }
    }

    private func useFileTags() {
        title = file?.title ?? ""; artist = file?.artist ?? ""; album = file?.album ?? ""; genres = GenreNames.split(file?.genre)
        remixer = foundRemixer ?? ""
    }

    private func save() {
        func override(_ v: String, _ fileValue: String?) -> String? {
            let t = v.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t == fileValue ? nil : t
        }
        // An emptied album means none (stored as "-"); an emptied title or artist goes back to the file's.
        let noAlbum = album.trimmingCharacters(in: .whitespaces).isEmpty && !(file?.album ?? "").isEmpty
        // Likewise an emptied remixer, when the title names one; the one read from the title isn't stored.
        let noRemixer = remixer.trimmingCharacters(in: .whitespaces).isEmpty && foundRemixer != nil
        let d = DetailOverrides.Details(title: override(title, file?.title), artist: override(artist, file?.artist),
                                        album: noAlbum ? "-" : override(album, file?.album),
                                        remixer: noRemixer ? "-" : override(remixer, foundRemixer))
        let picked = genres.joined(separator: ", ")
        let keepsGuess = guessedGenre != nil && picked == guessedGenre
        lib.setDetails(path: target.path, details: d, genre: keepsGuess ? nil : override(picked, file?.genre))

        let path = target.path, wantCrates = inCrates, makeCrates = newCrates, wantTags = tags
        lib.editCrates { c in
            for crate in c.crates {
                if wantCrates.contains(crate.id) { c.add(path, to: crate.id) } else { c.remove(path, from: crate.id) }
            }
            for name in makeCrates { if let id = c.makeCrate(named: name) { c.add(path, to: id) } }
            for tag in c.tags(of: path) where !wantTags.contains(tag) { c.untag(path, tag) }
            for tag in wantTags where !c.has(path, tag: tag) { c.tag(path, tag) }
        }
        dismiss()
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - s.height) / 2), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + s.width > width { rows.append(Row()) }
            rows[rows.count - 1].width += (rows[rows.count - 1].items.isEmpty ? 0 : spacing) + s.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, s.height)
            rows[rows.count - 1].items.append(i)
        }
        return rows
    }
}
