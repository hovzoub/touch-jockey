import AVFoundation
import SwiftUI
import TJCore

/// Streams a search result to listen to before getting it. It plays on the headphones when
/// they're set up in Touch Jockey, so it doesn't go out on the speakers during a mix; otherwise on
/// the Mac's default output. Both engines return a temporary stream URL.
@MainActor
final class SongPreviewer: ObservableObject {
    enum State: Equatable { case idle, loading, playing, paused, failed(String) }
    @Published private(set) var state: State = .idle
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double?

    private var request: Task<Void, Never>?
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?

    func toggle(_ r: HotRipClient.SearchResult, client: HotRipClient, device: String?) {
        switch state {
        case .playing: player?.pause(); state = .paused
        case .paused: player?.play(); state = .playing
        case .loading: break
        case .idle, .failed: start(r, client: client, device: device)
        }
    }

    func seek(to fraction: Double) {
        guard let d = duration, let p = player else { return }
        p.seek(to: CMTime(seconds: d * fraction, preferredTimescale: 600))
        position = d * fraction
    }

    func stop() {
        request?.cancel()
        request = nil
        player?.pause()
        if let t = timeObserver { player?.removeTimeObserver(t) }
        statusObserver = nil
        timeObserver = nil
        player = nil
        if state != .idle, case .failed = state {} else { state = .idle }
    }

    private func start(_ r: HotRipClient.SearchResult, client: HotRipClient, device: String?) {
        stop()
        position = 0
        state = .loading
        duration = r.durationSec
        request = Task { [self] in
            do {
                let url = try await client.preview(r.source, url: r.url)
                guard !Task.isCancelled, state == .loading else { return }
                let p = AVPlayer(url: url)
                if let device { p.audioOutputDeviceUniqueID = device }
                player = p
                statusObserver = p.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                    guard item.status == .failed else { return }
                    let why = item.error?.localizedDescription ?? "couldn't play it"
                    DispatchQueue.main.async { [weak self] in
                        guard self?.player?.currentItem === item else { return }
                        self?.state = .failed(why)
                    }
                }
                timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self, weak p] t in
                    let s = t.seconds
                    guard s.isFinite else { return }
                    DispatchQueue.main.async { [weak self, weak p] in
                        guard let p, self?.player === p else { return }
                        self?.position = s
                    }
                }
                p.play()
                state = .playing
            } catch let e as HotRipClient.Failure {
                guard !Task.isCancelled else { return }
                state = .failed(e.code == "drm" ? "This one is protected (DRM), so it can't be previewed or downloaded from here." : e.message)
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error.localizedDescription)
            }
        }
    }
}

/// Opens when a search result is clicked: the song bigger, a preview player, the name it will be
/// saved as (cleaned up, ready to fix), and Save to library.
struct SongPreviewView: View {
    let result: HotRipClient.SearchResult
    let client: HotRipClient
    let inLibrary: Bool
    /// The headphones' device, to preview on (nil = the Mac's default output).
    let headphones: String?
    let format: HotRipClient.Format
    let save: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = SongPreviewer()
    @State private var artist = ""
    @State private var title = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                AsyncImage(url: result.thumbnailUrl.flatMap(URL.init)) { img in img.resizable().scaledToFill() } placeholder: {
                    ZStack {
                        Color.white.opacity(0.06)
                        Image(systemName: "music.note").font(.tj(34)).foregroundColor(TJ.mute)
                    }
                }
                .frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    Text(result.title).font(.tj(15, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Text(result.artist).font(.tj(13)).foregroundColor(TJ.mute).lineLimit(1)
                    HStack(spacing: 8) {
                        Text(client.label(result.source)).font(.tj(10.5, weight: .semibold)).foregroundColor(TJ.mute)
                        if let d = result.durationSec { Text(Self.time(d)).font(.tj(10.5).monospacedDigit()).foregroundColor(TJ.mute) }
                        if let u = URL(string: result.url) {
                            Button("Open page") { NSWorkspace.shared.open(u) }.buttonStyle(.borderless).font(.tj(10.5)).foregroundColor(TJ.sky)
                        }
                    }
                    if inLibrary {
                        Label("Already in your library", systemImage: "checkmark").font(.tj(11.5, weight: .semibold)).foregroundColor(TJ.mint)
                    }
                    Spacer(minLength: 0)
                    player
                }
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            Cap(text: "Save as")
            field("Artist", $artist).focused($focused)
            field("Title", $title)
            Text(client.native != nil ? NativeSongs.filename(artist: artist, title: title) : "\(artist) - \(title).\(format.rawValue)")
                .font(.tj(10.5)).foregroundColor(TJ.mute).lineLimit(1).truncationMode(.middle)
            HStack {
                if client.native != nil {
                    Text("Only save music you have permission to use.").font(.tj(10.5)).foregroundColor(TJ.mute)
                }
                Spacer()
                Button("Cancel") { close() }.tjButton(TJ.mute).keyboardShortcut(.cancelAction)
                Button(inLibrary ? "Save to library anyway" : "Save to library", action: submit)
                    .tjButton(TJ.mint, filled: true).keyboardShortcut(.defaultAction)
                    .disabled(artist.trimmingCharacters(in: .whitespaces).isEmpty || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 520)
        .modalStyle(TJ.mint)
        .preferredColorScheme(.dark)
        .onAppear {
            TooltipCenter.shared.hideAll()
            artist = result.artist; title = result.title; focused = true
        }
        .onDisappear { preview.stop() }
    }

    /// Play/pause, how far in, and where it's playing.
    private var request: Task<Void, Never>?
    private var player: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Button { preview.toggle(result, client: client, device: headphones) } label: {
                    HStack(spacing: 5) {
                        if preview.state == .loading { ProgressView().controlSize(.mini) }
                        else { Image(systemName: preview.state == .playing ? "pause.fill" : "play.fill") }
                        Text(preview.state == .playing ? "Pause" : preview.state == .paused ? "Play" : "Preview")
                    }
                }
                .tjButton(TJ.sky, filled: preview.state == .playing)
                if let d = preview.duration, d > 0, preview.state == .playing || preview.state == .paused {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule().fill(TJ.sky).frame(width: g.size.width * min(1, max(0, preview.position / d)))
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { p in preview.seek(to: max(0, min(1, p.x / g.size.width))) }
                    }
                    .frame(height: 5)
                    Text(Self.time(preview.position)).font(.tj(10.5).monospacedDigit()).foregroundColor(TJ.mute)
                }
            }
            if case .failed(let why) = preview.state {
                Text(why).font(.tj(11)).foregroundColor(TJ.rose).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(headphones != nil ? "Plays in your headphones" : "Plays on the Mac's sound output")
                    .font(.tj(10.5)).foregroundColor(TJ.mute)
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.tj(12, weight: .semibold)).foregroundColor(TJ.mute).frame(width: 44, alignment: .leading)
            TextField(label, text: text)
                .textFieldStyle(.plain).font(.tj(13))
                .padding(.horizontal, 8).frame(height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.15), lineWidth: 1.5))
                .onSubmit(submit)
        }
    }

    private func submit() {
        let a = artist.trimmingCharacters(in: .whitespaces), t = title.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !t.isEmpty else { return }
        save(a, t)
        close()
    }

    private func close() { preview.stop(); dismiss() }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded()); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
