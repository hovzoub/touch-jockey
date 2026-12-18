import SwiftUI
import TJCore

/// Picks the artist for **Auto**'s next song, from the Vibe menu's "By an artist…". Lists every
/// artist credit in the library with how many tracks Auto could play, filtered as you type.
/// Auto then loads one of theirs next (the one that blends best), and goes back to picking as usual.
struct ArtistPickerView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var artists: [(name: String, tracks: Int)] = []
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Cap(text: "Next song by")
                InfoTip("""
                    **Next song by** an artist: Auto picks its next song from theirs, the one that blends best with what's playing. After that one it picks as usual again.

                    A track already waiting that's by someone else makes way. To hear it sooner, click **Skip** once it's loaded.
                    """)
            }
            TextField("Find an artist", text: $query)
                .textFieldStyle(.plain)
                .font(.tj(13))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TJ.mint.opacity(0.6), lineWidth: 1.5))
                .focused($searchFocused)
                .onSubmit { if let first = shown.first { choose(first.name) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(shown, id: \.name) { a in
                        Button { choose(a.name) } label: {
                            HStack {
                                Text(a.name).font(.tj(12.5)).foregroundColor(.white).lineLimit(1)
                                Spacer()
                                Text("\(a.tracks)").font(.tj(11)).monospacedDigit().foregroundColor(TJ.mute)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(m.autoNextArtist == a.name ? TJ.mint.opacity(0.18) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                    if shown.isEmpty {
                        Text(artists.isEmpty ? "No analysed tracks to pick from yet." : "No artist matches \u{201C}\(query)\u{201D}.")
                            .font(.tj(11.5)).foregroundColor(TJ.mute).padding(8)
                    }
                }
            }
            .frame(height: 320)
            HStack {
                Button("Any artist") { m.setAutoNextArtist(nil); dismiss() }
                    .tjButton(TJ.mute)
                    .disabled(m.autoNextArtist == nil)
                Spacer()
                Button("Cancel") { dismiss() }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 420)
        .modalStyle(TJ.mint)
        .tooltipScope("tjArtistPickerTooltipSpace")
        .preferredColorScheme(.dark)
        .onAppear {
            TooltipCenter.shared.hideAll()
            artists = Self.artists(in: AppModel.usableTracks(m.library.playableTracks, avoiding: []))
            searchFocused = true
        }
    }

    private var shown: [(name: String, tracks: Int)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return artists }
        return artists.filter { $0.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private func choose(_ name: String) {
        m.setAutoNextArtist(name)
        dismiss()
    }

    /// Each artist credit, as the library writes it, with its track count; most tracks first.
    static func artists(in tracks: [LibraryTrack]) -> [(name: String, tracks: Int)] {
        var n: [String: Int] = [:]
        for t in tracks {
            let a = t.artist.trimmingCharacters(in: .whitespaces)
            if !a.isEmpty { n[a, default: 0] += 1 }
        }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }
}
