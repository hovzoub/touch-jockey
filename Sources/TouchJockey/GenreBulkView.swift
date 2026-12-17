import SwiftUI
import TJCore

/// Tracks to give the same genres in `GenreBulkView`.
struct GenreBulkTarget: Identifiable {
    let paths: [String]
    var id: String { paths.joined(separator: "\n") }
}

/// The same genres for several tracks at once, opened by right-clicking a multiple selection in
/// the library. Picked from the fixed list (`GenrePicker`) and saved as genre overrides
/// (`GenreOverrides`): the files aren't changed.
struct GenreBulkView: View {
    let target: GenreBulkTarget
    @EnvironmentObject var lib: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var genres: [String] = []
    @State private var common: [String] = []
    @State private var current: [(String, Int)] = []
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Cap(text: "Genres for \(target.paths.count) songs")
                InfoTip("""
                    **Genres** for every selected song at once, up to \(GenreNames.maxGenres). Pick them from the list: **Common** has the ones your library uses most, and the other headings group the rest. Or type in **Find a genre** and press Return.

                    **Save** gives every selected song exactly these genres. The audio files aren't changed. **Use the files' genres** puts back what each file's own tag says, or Touch Jockey's guess from the audio where the tag is missing or vague.
                    """)
            }
            if ready {
                HStack(alignment: .top, spacing: 10) {
                    Text("Genres").font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 52, alignment: .leading)
                        .padding(.top, 5)
                    GenrePicker(selection: $genres, common: common, emptyText: current.isEmpty ? "No genre" : "Mixed genres")
                }
            }
            Text(nowText).font(.tj(10.5)).foregroundColor(TJ.mute).lineLimit(2)
            HStack {
                Button("Use the files' genres") { lib.setGenre(paths: target.paths, genre: nil); dismiss() }
                    .tjButton(TJ.mute)
                Spacer()
                Button("Cancel") { dismiss() }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
                Button("Save", action: save).tjButton(TJ.lav, filled: true).keyboardShortcut(.defaultAction)
                    .disabled(genres.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 500)
        .modalStyle(TJ.lav)
        .tooltipScope("tjGenreBulkTooltipSpace")
        .preferredColorScheme(.dark)
        .onAppear {
            TooltipCenter.shared.hideAll()
            common = GenrePicker.common(in: lib.tracks)
            current = counted(target.paths.compactMap(lib.track(at:)))
            // Start from the genres they share, if they all have the same ones.
            if current.count == 1 { genres = GenreNames.split(current[0].0) }
            ready = true
        }
    }

    private var nowText: String {
        guard !current.isEmpty else { return "None of them has a genre yet." }
        return "Now: " + current.prefix(4).map { "\($0.0) (\($0.1))" }.joined(separator: "; ") + (current.count > 4 ? "; …" : "")
    }

    private func counted(_ tracks: [LibraryTrack]) -> [(String, Int)] {
        var n: [String: Int] = [:]
        for t in tracks { if let g = t.genre { n[g, default: 0] += 1 } }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private func save() {
        guard !genres.isEmpty else { return }
        lib.setGenre(paths: target.paths, genre: genres.joined(separator: ", "))
        dismiss()
    }
}
