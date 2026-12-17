import SwiftUI
import TJCore

/// Picks genres from the fixed list (`GenreNames.groups`), the way tags are picked: the chosen ones
/// at the top (a click takes one off), then the genres of one family, or the ones a search finds,
/// filled when chosen (a click toggles one). Up to `GenreNames.maxGenres`.
struct GenrePicker: View {
    @Binding var selection: [String]
    /// The library's most used genres, the first family offered.
    let common: [String]
    /// What shows when nothing is chosen.
    var emptyText = "No genre"
    /// Nil is **Common**, the library's most used genres.
    @State private var family: String?
    @State private var query = ""
    @FocusState private var searching: Bool

    private static let commonCount = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6) {
                if selection.isEmpty {
                    Text(emptyText).font(.tj(12)).italic().foregroundColor(TJ.mute).frame(height: 24)
                }
                ForEach(selection, id: \.self) { g in
                    Button { selection.removeAll { $0 == g } } label: {
                        HStack(spacing: 5) {
                            Text(g).lineLimit(1)
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }
                    }
                    .tjButton(TJ.lav, filled: true)
                }
            }
            FlowLayout(spacing: 10) {
                TextField("Find a genre", text: $query)
                    .textFieldStyle(.plain).font(.tj(12)).focused($searching)
                    .padding(.horizontal, 7).frame(width: 110, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(searching ? TJ.lav : Color.white.opacity(0.15), lineWidth: 1.5))
                    .onSubmit(addFirstFound)
                if !common.isEmpty { tab("Common", nil) }
                ForEach(GenreNames.groups.map(\.name), id: \.self) { tab($0, $0) }
            }
            FlowLayout(spacing: 6) {
                ForEach(shown, id: \.self) { g in
                    let on = selection.contains(g)
                    Button { toggle(g) } label: { Text(g).lineLimit(1) }
                        .tjButton(TJ.lav, filled: on)
                        .disabled(!on && full)
                }
                if shown.isEmpty {
                    Text("No genre on the list matches.").font(.tj(11.5)).foregroundColor(TJ.mute).frame(height: 24)
                }
            }
            if full {
                Text("A song can have up to \(GenreNames.maxGenres) genres.").font(.tj(10.5)).foregroundColor(TJ.mute)
            }
        }
        .onAppear {
            // Open on the family of the first genre chosen, or the most used ones.
            family = selection.first.flatMap(GenreNames.family(of:)) ?? (common.isEmpty ? GenreNames.groups[0].name : nil)
        }
    }

    private var full: Bool { selection.count >= GenreNames.maxGenres }

    /// The genres a search finds, or those of the family showing.
    private var shown: [String] {
        let q = GenreNames.key(query)
        if !q.isEmpty {
            let words = query.lowercased().split(separator: " ").map(String.init)
            return GenreNames.standard.filter { g in
                GenreNames.key(g).contains(q) || words.allSatisfy { g.lowercased().contains($0) }
            }
        }
        guard let family else { return Array(common.filter(GenreNames.isListed).prefix(Self.commonCount)) }
        return GenreNames.groups.first { $0.name == family }?.genres ?? []
    }

    private func tab(_ title: String, _ value: String?) -> some View {
        let on = query.isEmpty && family == value
        return Button {
            family = value
            query = ""
        } label: {
            Text(title).font(.tj(11.5, weight: on ? .bold : .semibold))
                .foregroundColor(on ? TJ.lav : TJ.mute)
                .padding(.vertical, 3)
                .overlay(alignment: .bottom) { if on { Rectangle().fill(TJ.lav).frame(height: 1.5) } }
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ g: String) {
        if let i = selection.firstIndex(of: g) { selection.remove(at: i) } else if !full { selection.append(g) }
    }

    /// Return in the search adds the first genre it found.
    private func addFirstFound() {
        guard let g = shown.first(where: { !selection.contains($0) }), !full else { return }
        selection.append(g)
        query = ""
        searching = true
    }

    /// The library's genres, most used first.
    static func common(in tracks: [LibraryTrack]) -> [String] {
        var n: [String: Int] = [:]
        for t in tracks { for g in GenreNames.split(t.genre) { n[g, default: 0] += 1 } }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }
}
