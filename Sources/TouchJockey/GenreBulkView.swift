import SwiftUI
import TJCore

/// Tracks to give one genre in `GenreBulkView`.
struct GenreBulkTarget: Identifiable {
    let paths: [String]
    var id: String { paths.joined(separator: "\n") }
}

/// One genre for several tracks at once, opened by right-clicking a multiple selection in the
/// library. Saved as genre overrides (`GenreOverrides`): the files aren't changed.
struct GenreBulkView: View {
    let target: GenreBulkTarget
    @EnvironmentObject var lib: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var genre = ""
    @FocusState private var focused: Bool

    /// The genres the selected tracks show now, most common first.
    private var current: [(String, Int)] { counted(target.paths.compactMap(lib.track(at:))) }

    /// The library's genres, most common first, to pick from with a click.
    private var common: [String] {
        var n: [String: Int] = [:]
        for t in lib.tracks { for g in GenreNames.split(t.genre) { n[g, default: 0] += 1 } }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(16).map(\.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Cap(text: "Genre for \(target.paths.count) songs")
                InfoTip("""
                    **Genre** for every selected song at once. Type one, or click one your library already has. Separate several with commas: **Melodic House, Techno**.

                    The audio files aren't changed. **Use the files' genres** puts back what each file's own tag says, or Touch Jockey's guess from the audio where the tag is missing or vague.
                    """)
            }
            HStack(spacing: 10) {
                Text("Genre").font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 52, alignment: .leading)
                TextField(placeholder, text: $genre)
                    .textFieldStyle(.plain).font(.tj(13)).focused($focused)
                    .padding(.horizontal, 8).frame(height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? TJ.lav : Color.white.opacity(0.15), lineWidth: 1.5))
                    .onSubmit(save)
            }
            if !common.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text("Pick").font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 52, alignment: .leading)
                        .padding(.top, 5)
                    FlowLayout(spacing: 6) {
                        ForEach(common, id: \.self) { g in
                            Button { genre = g } label: { Text(g).lineLimit(1) }
                                .tjButton(TJ.lav, filled: GenreNames.key(genre) == GenreNames.key(g))
                        }
                    }
                }
            }
            Text(nowText).font(.tj(10.5)).foregroundColor(TJ.mute).lineLimit(2)
            HStack {
                Button("Use the files' genres") { lib.setGenre(paths: target.paths, genre: nil); dismiss() }
                    .tjButton(TJ.mute)
                Spacer()
                Button("Cancel") { dismiss() }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
                Button("Save", action: save).tjButton(TJ.lav, filled: true).keyboardShortcut(.defaultAction)
                    .disabled(GenreNames.normalize(genre) == nil)
            }
        }
        .padding(18)
        .frame(width: 500)
        .modalStyle(TJ.lav)
        .tooltipScope("tjGenreBulkTooltipSpace")
        .preferredColorScheme(.dark)
        .onAppear {
            TooltipCenter.shared.hideAll()
            // Start from the genre they share, if they all have the same one.
            if current.count == 1 { genre = current[0].0 }
            focused = true
        }
    }

    private var placeholder: String { current.isEmpty ? "No genre" : "Mixed genres" }

    private var nowText: String {
        guard !current.isEmpty else { return "None of them has a genre yet." }
        return "Now: " + current.prefix(4).map { "\($0.0) (\($0.1))" }.joined(separator: ", ") + (current.count > 4 ? ", …" : "")
    }

    private func counted(_ tracks: [LibraryTrack]) -> [(String, Int)] {
        var n: [String: Int] = [:]
        for t in tracks { if let g = t.genre { n[g, default: 0] += 1 } }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private func save() {
        guard GenreNames.normalize(genre) != nil else { return }
        lib.setGenre(paths: target.paths, genre: genre)
        dismiss()
    }
}
