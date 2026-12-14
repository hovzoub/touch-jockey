import SwiftUI
import TJCore

// MARK: - Chapters

/// One chapter of the built-in DJ guide, loaded from `Guide/NN-name.md` in the app bundle.
struct GuideChapter: Identifiable, Hashable {
    let id: String          // file name without extension, for example "04-first-transition"
    let title: String       // the chapter's "# " heading
    let body: String        // everything after the heading
    /// The chapter's file has a `<!-- practice-tracks -->` line: its exercise needs two tracks,
    /// so Go practice sets up a practice pair and the practice bar offers Reset and New pair.
    var wantsPracticeTracks = false
    /// How a practice run sets the mixer up: `<!-- practice-tracks crossfader -->` silences the
    /// incoming deck with the crossfader instead of its fader.
    var practiceMixerStart: MixEngine.PracticeMixerStart = .fader

    /// The chapter's "## Practice" section, if it has one (the exercise shown while practising).
    var practice: String? {
        guard let r = body.range(of: "## Practice") else { return nil }
        let rest = body[r.upperBound...]
        let end = rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex
        let text = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func loadAll() -> [GuideChapter] {
        let folder: URL = {
            if let r = Bundle.main.resourceURL?.appendingPathComponent("Guide"),
               FileManager.default.fileExists(atPath: r.path) { return r }
            return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Guide")
        }()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let text = try? String(contentsOf: url) else { return nil }
                var lines = text.components(separatedBy: "\n")
                let title = lines.first.map { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : $0 } ?? url.lastPathComponent
                lines.removeFirst()
                let marker = lines.map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { $0.hasPrefix("<!-- practice-tracks") }
                lines.removeAll { $0.trimmingCharacters(in: .whitespaces).hasPrefix("<!--") }
                return GuideChapter(id: url.deletingPathExtension().lastPathComponent, title: title,
                                    body: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                                    wantsPracticeTracks: marker != nil,
                                    practiceMixerStart: marker?.contains("crossfader") == true ? .crossfader : .fader)
            }
    }
}

/// Keys for the guide's saved state.
enum GuideKey {
    static let current = "guideCurrentChapter"  // id of the chapter last open
    static let seen = "guideSeenOnce"           // opened automatically on first launch
}

// MARK: - Window

/// The built-in tutorial: learn DJ techniques with Touch Jockey's starter controls, then level up.
/// Opened from Help → Touch Jockey Guide (⌘?), the book button in the status line, and once
/// automatically on first launch.
struct GuideView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @State private var chapters = GuideChapter.loadAll()
    @State private var current: String = UserDefaults.standard.string(forKey: GuideKey.current) ?? ""

    private var index: Int { chapters.firstIndex { $0.id == current } ?? 0 }

    /// The Game mode level each chapter teaches: a level's own chapter, and the intro chapters
    /// for the basics. Chapters without one (the welcome, the mixer, what's coming) have none.
    static let levelFor: [String: Int] = {
        var map: [String: Int] = ["01-what-a-dj-does": 0, "02-setup": 0]
        for lv in GameLevel.all where map[lv.guideChapter] == nil { map[lv.guideChapter] = lv.number }
        return map
    }()

    /// The chapter's mark in the sidebar: passed, open, locked, or plain reading.
    private func mark(_ id: String) -> (icon: String, color: Color) {
        guard let n = Self.levelFor[id] else { return ("book", TJ.mute) }
        let g = app.progression
        if g.passed(n) { return ("checkmark.circle.fill", TJ.mint) }
        if n <= g.reached { return ("gamecontroller.fill", TJ.gold) }
        return ("lock.fill", TJ.mute)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
            content
        }
        .frame(width: 900 * UIScale.current, height: 620 * UIScale.current)
        .modalStyle(TJ.gold)
        .onAppear { if current.isEmpty, let first = chapters.first { current = first.id } }
        .onChange(of: current) { UserDefaults.standard.set($0, forKey: GuideKey.current) }
        .background(Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "book.fill").foregroundColor(TJ.gold)
                Text("DJ Guide").font(.tj(15, weight: .bold))
            }
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(chapters.enumerated()), id: \.element.id) { i, ch in
                        Button { current = ch.id } label: {
                            HStack(spacing: 8) {
                                Image(systemName: mark(ch.id).icon).foregroundColor(mark(ch.id).color)
                                    .frame(width: 16)
                                Text(i == 0 ? ch.title : "\(i). \(ch.title)")
                                    .font(.tj(12.5, weight: ch.id == current ? .semibold : .regular))
                                    .foregroundColor(ch.id == current ? .white : Color.white.opacity(0.75))
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(ch.id == current ? TJ.gold.opacity(0.14) : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ch.id == current ? TJ.gold : .clear, lineWidth: 2))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                }
            }
            Spacer(minLength: 0)
            Text(app.progression.mode == .game ? "Playing level \(app.progression.playing) of \(GameLevel.last)" : "Free practice")
                .font(.tj(11)).foregroundColor(TJ.mute)
        }
        .padding(16)
        .frame(width: 250 * UIScale.current)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if chapters.isEmpty {
                Text("The guide's chapters are missing from the app bundle.").foregroundColor(TJ.mute).padding(24)
                Spacer()
            } else {
                let ch = chapters[index]
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(ch.title).font(.tj(24, weight: .bold))
                        GuideMarkdown(source: ch.body)
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(ch.id)   // start each chapter at the top
                footer(ch)
            }
        }
    }

    private func footer(_ ch: GuideChapter) -> some View {
        HStack(spacing: 10) {
            Button { if index > 0 { current = chapters[index - 1].id } } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .tjButton(TJ.mute).disabled(index == 0)
            Spacer()
            if let n = Self.levelFor[ch.id] {
                // A chapter with a level: its practice is the level's lesson.
                let open = n <= app.progression.reached
                Button {
                    app.startLevel(n)
                    dismiss()
                } label: { Label(open ? "Play level \(n)" : "Level \(n) locked", systemImage: open ? "gamecontroller.fill" : "lock.fill") }
                .tjButton(TJ.gold).disabled(!open)
                .tip(open ? "**Play level \(n)**: close the guide and start this level. Its lesson, beside the library, ticks off each step as you do it."
                          : "**Locked**: pass level \(n - 1) first. Settings → Levels shows every level.")
            } else if ch.practice != nil {
                Button {
                    app.practiceChapter = ch
                    if ch.wantsPracticeTracks, !app.mix.decks.contains(where: { $0.isPlaying }) { app.setUpPractice() }
                    dismiss()
                } label: { Label("Go practice", systemImage: "figure.dance") }
                .tjButton(TJ.sky)
                .tip(ch.wantsPracticeTracks
                     ? "**Go practice**: close the guide and try this chapter's exercise. A practice bar keeps the steps at hand, and brings you back here when you're ready.\n\nThe two decks are **set up for you**: the tracks already loaded, or two that fit from your library, one near its end and the other at bar 1. Press **Play all** to start."
                     : "**Go practice**: close the guide and try this chapter's exercise. A practice bar keeps the steps at hand, and brings you back here when you're ready.")
            }
            if index < chapters.count - 1 {
                Button { current = chapters[index + 1].id } label: { Label("Next", systemImage: "chevron.right") }
                    .tjButton(TJ.gold, filled: true)
            } else {
                Button("Close") { dismiss() }.tjButton(TJ.gold, filled: true)
                    .tip("**Close** the guide. It opens again at this chapter.\n\nShortcut: **Esc**")
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 14)
        .background(Color.white.opacity(0.03))
    }
}

// MARK: - Markdown

/// Renders the guide's simple markdown: "## " headings, paragraphs, "- " bullets,
/// "1. " numbered steps and "> " tip boxes, with **bold** and *italic* inline.
struct GuideMarkdown: View {
    let source: String

    private enum Block: Hashable {
        case heading(String), paragraph(String), bullets([String]), steps([String]), tip(String), picture(String)
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = [], bullets: [String] = [], steps: [String] = [], tip: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] }
            if !bullets.isEmpty { out.append(.bullets(bullets)); bullets = [] }
            if !steps.isEmpty { out.append(.steps(steps)); steps = [] }
            if !tip.isEmpty { out.append(.tip(tip.joined(separator: " "))); tip = [] }
        }
        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("## ") { flush(); out.append(.heading(String(line.dropFirst(3)))); continue }
            if line.hasPrefix("![") && line.hasSuffix("]") { flush(); out.append(.picture(String(line.dropFirst(2).dropLast()))); continue }
            if line.hasPrefix("- ") {
                if bullets.isEmpty { flush() }
                bullets.append(String(line.dropFirst(2))); continue
            }
            if let dot = line.firstIndex(of: "."), let _ = Int(line[..<dot]), line[line.index(after: dot)...].hasPrefix(" ") {
                if steps.isEmpty { flush() }
                steps.append(String(line[line.index(dot, offsetBy: 2)...])); continue
            }
            if line.hasPrefix("> ") {
                if tip.isEmpty { flush() }
                tip.append(String(line.dropFirst(2))); continue
            }
            if !bullets.isEmpty || !steps.isEmpty || !tip.isEmpty { flush() }
            para.append(line)
        }
        flush()
        return out
    }

    private func inline(_ s: String) -> Text {
        Text((try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let t):
                    Text(t.uppercased()).font(.tj(12, weight: .heavy)).tracking(1.2).foregroundColor(TJ.gold)
                        .padding(.top, 8)
                case .paragraph(let t):
                    inline(t).font(.tj(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                case .bullets(let items):
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle().fill(TJ.gold).frame(width: 5, height: 5).offset(y: -2)
                                inline(item).font(.tj(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                case .steps(let items):
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(i + 1)").font(.tj(11, weight: .heavy)).foregroundColor(.black)
                                    .frame(width: 20, height: 20).background(TJ.gold).clipShape(RoundedRectangle(cornerRadius: 5))
                                inline(item).font(.tj(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                case .tip(let t):
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "lightbulb.fill").foregroundColor(TJ.gold)
                        inline(t).font(.tj(13.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(TJ.gold.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(TJ.gold.opacity(0.7), lineWidth: 1.5))
                case .picture(let name):
                    GuidePicture(name: name)
                }
            }
        }
    }
}

// MARK: - Pictures

/// A picture of real controls in a chapter, from a line `![name]`: the app's own views,
/// drawn with sample values and not clickable, each with a caption under it.
struct GuidePicture: View {
    let name: String

    var body: some View {
        Group {
            switch name {
            case "effects": effects
            default: EmptyView()
            }
        }
        .allowsHitTesting(false)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    /// A deck card's effects row: the filter turned to low-pass, Echo on at 1 beat.
    private var effects: some View {
        let c = TJ.a, filter = -0.45
        return HStack(alignment: .top, spacing: 10) {
            captioned("Filter") {
                MixerSlider(value: (filter + 1) / 2, color: c, axis: .horizontal, fill: .fromCentre, detent: 0.5,
                            resetTo: 0.5, readout: ContentView.filterText(filter)) { _ in }
                    .frame(width: 200 * UIScale.current)
            }
            captioned("Echo") { Button("Echo") {}.tjButton(c, filled: true) }
            captioned("Echo length") {
                HStack(spacing: 2) {
                    ForEach(["½", "1", "2"], id: \.self) { t in
                        Text(t).font(.tj(10.5, weight: .heavy)).monospacedDigit()
                            .foregroundColor(t == "1" ? .black : c)
                            .frame(minWidth: 18).padding(.vertical, 3).padding(.horizontal, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(t == "1" ? c : Color.black.opacity(0.55)))
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.45)))
            }
            captioned("Echo out") { Button("Echo out") {}.tjButton(c) }
            captioned("Brake") { Button("Brake") {}.tjButton(c) }
        }
    }

    private func captioned<C: View>(_ caption: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 6) {
            content().frame(height: 30)
            Text(caption).font(.tj(11)).foregroundColor(TJ.mute)
        }
    }
}
