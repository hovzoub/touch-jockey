import AppKit
import SwiftUI
import TJCore

/// Both decks on one scrolling, beat-aligned timeline, redrawn every frame.
///
/// The playhead sits a third of the way in. Lines mark beats, bars and phrases
/// (8 bars) of the outgoing track. Zoomed out (`beatsVisible`), it shows a whole blend:
/// one track's outro over the other's intro.
///
/// The incoming track is drawn where it will play: as it plays, from its scheduled start
/// once cued, as Play all will start it while both decks are stopped, or otherwise at the
/// next phrase as a preview.
///
/// Dragging the stopped incoming track slides it as a whole against the outgoing one, as in the
/// line-up view: right, it comes in later (a plan, `MixEngine.plannedEntry`); left of where it
/// could start, it starts later in its own track instead, and the part it skips is drawn grey.
///
/// The view can be panned (`pan`) to look ahead of or behind the playhead, which may then be
/// off screen: drag a lane that can't be jogged (a playing deck), or scroll sideways (a trackpad
/// swipe or a mouse wheel). The pan is kept relative to the playhead, so it scrolls with the music.
///
/// Holding Option while dragging fine-tunes: the drag moves at a fixed `finePointsPerBeat`
/// whatever the zoom, and snaps to the beat, so you can line up beats zoomed out to 128 bars.
struct DeckTimeline: View {
    let mix: MixEngine
    var beatsVisible: Double = 48
    /// How many beats ahead of the playhead the view is looking (negative: behind).
    @Binding var pan: Double
    /// Dragging to pan: the pan when the drag began.
    @State private var panFrom: Double?
    @State private var dragDeck: Int?
    @State private var dragFromBeat: Double = 0
    /// Sliding the incoming track: the outgoing beat its beat 0 lined up with when the drag
    /// began, the beat it played from then, and whether it had a plan.
    @State private var slide: (zero: Double, from: Double, planned: Bool)?
    /// Whether the drag is fine-tuning (Option held), and where it was (its translation, and
    /// the beats it had moved) when it last switched between fine and normal, so pressing or
    /// letting go of Option mid-drag carries on from there instead of jumping.
    @State private var dragFine = false
    @State private var dragAnchor: (x: CGFloat, beats: Double) = (0, 0)
    @State private var dragBeats: Double = 0

    /// How far a fine-tuning drag moves per beat, whatever the zoom: 1 bar is 48 points.
    static let finePointsPerBeat: CGFloat = 12

    var body: some View {
        // Reading the frame's date inside the Canvas makes SwiftUI redraw it every frame;
        // without that it treats the drawing as unchanged and the waveform stands still.
        GeometryReader { geo in
            TimelineView(.animation) { timeline in
                Canvas { ctx, size in
                    _ = timeline.date
                    draw(ctx, size)
                }
                .contentShape(Rectangle())
                .background(ScrollCatcher { dx in pan -= Double(dx) / Double(geo.size.width / beatsVisible) })
                .pointingHandCursor()
                // Drag a stopped deck's waveform to jog it back and forth (snaps to the beat on release).
                .gesture(DragGesture(minimumDistance: 4)
                    .onChanged { g in jog(g, size: geo.size) }
                    .onEnded { _ in
                        if let i = dragDeck, slide == nil {
                            let unit = dragUnit
                            // Moved less than half a snap step: a click that wobbled, not a jog. Put
                            // the deck back where it was, rather than on the nearest beat, bar or phrase.
                            if abs(mix.decks[i].parkedBeat - dragFromBeat) < unit / 2 {
                                mix.seek(deck: i, toBeat: dragFromBeat)
                            } else {
                                mix.seek(deck: i, toBeat: (mix.decks[i].parkedBeat / unit).rounded() * unit)
                            }
                        }
                        dragDeck = nil
                        slide = nil
                        panFrom = nil
                    })
                // Clicking cues the incoming track at the next phrase (when it isn't playing yet and
                // has no plan). A planned track already starts by itself where it's drawn; cueing it
                // would drop the plan and pull it forward to the next phrase.
                .onTapGesture {
                    let inc = mix.decks[mix.incoming]
                    if inc.grid != nil, !inc.isPlaying, mix.plannedEntry == nil, mix.decks[mix.outgoing].isPlaying {
                        mix.cueIncoming(every: 32)
                    }
                }
            }
        }
    }

    /// What a jog snaps to when let go: the beat close up, the bar at 32 bars, the phrase wider.
    var snapBeats: Double { beatsVisible <= 48 ? 1 : beatsVisible <= 128 ? 4 : 32 }

    /// What this drag snaps to: the beat while fine-tuning, otherwise the zoom's unit.
    private var dragUnit: Double { dragFine ? 1 : snapBeats }

    /// Dragging left moves the music left, so the deck moves later in the track (like sliding paper).
    /// The stopped incoming track slides as a whole instead (`slideIncoming`).
    private func jog(_ g: DragGesture.Value, size: CGSize) {
        if let panFrom {
            pan = panFrom - Double(g.translation.width / (size.width / beatsVisible))
            return
        }
        if dragDeck == nil {
            let deck = g.startLocation.y < size.height / 2 ? 0 : 1     // A on top, B below
            // A lane that can't be jogged (playing, or empty) pans the view instead.
            guard mix.decks[deck].grid != nil, !mix.decks[deck].isPlaying else {
                panFrom = pan
                pan -= Double(g.translation.width / (size.width / beatsVisible))
                return
            }
            dragDeck = deck
            dragFromBeat = mix.decks[deck].parkedBeat
            dragFine = NSEvent.modifierFlags.contains(.option)
            dragAnchor = (0, 0)
            dragBeats = 0
            if deck == mix.incoming {
                let a = incomingAlignment()
                // A start cut by an earlier slide comes back if it's slid later again.
                slide = (a.zero, mix.incomingSlideFrom, mix.plannedEntry != nil)
            }
        }
        guard let i = dragDeck else { return }
        let x = g.translation.width
        let fine = NSEvent.modifierFlags.contains(.option)
        if fine != dragFine {
            dragFine = fine
            dragAnchor = (x, dragBeats)
        }
        let zoomed = size.width / beatsVisible
        // Fine-tuning never moves faster than the zoom does: close up, it just snaps to the beat.
        let ppb = fine ? max(zoomed, Self.finePointsPerBeat) : zoomed
        dragBeats = dragAnchor.beats + Double((x - dragAnchor.x) / ppb)
        if let slide, i == mix.incoming {
            slideIncoming(slide, by: dragBeats)
            return
        }
        mix.seek(deck: i, toBeat: dragFromBeat - dragBeats)
    }

    /// Moves the stopped incoming track `beats` later against the outgoing one, snapped to the
    /// zoom's unit (the beat while fine-tuning). Where it can't come in that early (`MixEngine.earliestEntry`), it starts later
    /// in its own track instead. Coming in later than the earliest spot, or if it already had
    /// one, it gets a plan and starts there by itself; otherwise it waits for Next phrase or
    /// Play all, as before.
    private func slideIncoming(_ s: (zero: Double, from: Double, planned: Bool), by beats: Double) {
        let inc = mix.decks[mix.incoming]
        guard !inc.isPlaying, let ig = inc.grid, let earliest = mix.earliestEntry else { return }
        let unit = max(1, dragUnit)
        // Less than half a snap step from where it started: leave it exactly as it was, so a
        // click that wobbles doesn't jump it to the nearest beat, bar or phrase line.
        if abs(beats) < unit / 2 {
            if abs(dragFromBeat - inc.parkedBeat) > 0.001 { mix.seek(deck: mix.incoming, toBeat: dragFromBeat) }
            if s.planned { mix.planIncoming(atBeat: s.zero + dragFromBeat) } else if mix.plannedEntry != nil { mix.planIncoming(atBeat: nil) }
            return
        }
        let zero = ((s.zero + beats) / unit).rounded() * unit
        var from = s.from
        if zero + from < earliest - 0.01 { from = (earliest - zero - 0.01).rounded(.up) }
        guard from < ig.beat(atSeconds: ig.duration) - 4 else { return }   // it would be over by then
        mix.parkIncoming(from: from, wanted: s.from)
        let entry = zero + from
        if s.planned || entry > earliest + 0.01 {
            mix.planIncoming(atBeat: entry)
        } else if mix.plannedEntry != nil {
            mix.planIncoming(atBeat: nil)
        }
    }

    /// Where the incoming track comes in (an outgoing beat), the outgoing beat its beat 0 lines
    /// up with (so incoming beat = outgoing beat − zero), and the beat it plays from. A stopped
    /// track is always drawn as it will play, so what you see is what you get:
    /// - playing: where it really is; scheduled: from its start;
    /// - planned (dragged here or in the line-up view): from where it's parked, on the plan;
    /// - both stopped: as Play all starts them, together, each from where it's parked;
    /// - otherwise: as Next phrase would start it, from where it's parked, on the next phrase.
    private func incomingAlignment(outNow now: Double? = nil) -> (entry: Double, zero: Double, from: Double) {
        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming]
        let outNow = now ?? out.shownDisplayBeat
        let from = inc.isPlaying ? inc.startedFromBeat : max(0, inc.parkedBeat.rounded())
        if let s = mix.incomingStartBeat, inc.isPlaying, (out.heardBeat() ?? outNow) < s { return (s, s - from, from) }
        if inc.isPlaying, let ib = inc.displayBeat() { return (mix.incomingStartBeat ?? outNow - ib + from, outNow - ib, from) }
        if let p = mix.plannedEntry { return (p, p - from, from) }
        if !out.isPlaying { return (outNow, outNow - inc.parkedBeat, from) }
        let next = (floor(outNow / 32) + 1) * 32
        return (next, next - from, from)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let out = mix.decks[mix.outgoing], inc = mix.decks[mix.incoming]
        let ppb = size.width / beatsVisible                 // pixels per beat
        // Where the playhead is drawn: a third of the way in, moved by the pan (maybe off screen).
        let playX = size.width * 0.33 - CGFloat(pan) * ppb
        let laneGap: CGFloat = 8
        let laneH = (size.height - laneGap) / 2

        // Smoothed between audio buffers, so the scroll moves evenly every frame.
        let outNow = out.shownDisplayBeat
        let incPreview = !inc.isPlaying
        let (entryBeat, startBeat, incFrom) = incomingAlignment(outNow: outNow)
        let incNow = outNow - startBeat

        // Beat, bar and phrase lines across both lanes.
        let first = Int(floor(outNow - Double(playX / ppb))), last = Int(ceil(outNow + Double((size.width - playX) / ppb)))
        for b in first...last {
            let x = playX + CGFloat(Double(b) - outNow) * ppb
            let phrase = b % 32 == 0, bar = b % 4 == 0
            // Zoomed out, leave out lines that would be closer than a few pixels.
            if !phrase, ppb * (bar ? 4 : 1) < 5 { continue }
            let w: CGFloat = phrase ? 2 : 1
            let alpha = phrase ? 0.45 : bar ? 0.24 : 0.08
            ctx.fill(Path(CGRect(x: x - w / 2, y: 0, width: w, height: size.height)), with: .color(.white.opacity(alpha)))
            if phrase {
                ctx.draw(Text("BAR \(b / 4 + 1)").font(.tj(9.5, weight: .bold)).foregroundColor(.white.opacity(0.55)),
                         at: CGPoint(x: x + 4, y: 2), anchor: .topLeading)
            }
        }

        // Fixed positions: deck A always on top, deck B always below.
        func laneRect(_ deck: Int) -> CGRect {
            CGRect(x: 0, y: deck == 0 ? 0 : laneH + laneGap, width: size.width, height: laneH)
        }
        let incTop = laneRect(mix.incoming).minY
        lane(ctx, deck: out, color: TJ.deck(mix.outgoing), now: outNow,
             rect: laneRect(mix.outgoing), ppb: ppb, playX: playX, dim: false)
        // A stopped track is drawn in colour from where it will start; what comes before won't
        // play, so it's grey (still there to line up by).
        lane(ctx, deck: inc, color: TJ.deck(mix.incoming), now: incNow,
             rect: laneRect(mix.incoming), ppb: ppb, playX: playX, dim: incPreview,
             from: incPreview ? incFrom : nil)
        // Frequency colours are opaque and pale, so they hide the phrase lines drawn under the
        // lanes: draw those again on top, as a dark cut with a light core.
        if mix.ladder.waveform == .spectrum {
            for b in stride(from: Int((Double(first) / 32).rounded(.up)) * 32, through: last, by: 32) {
                let x = playX + CGFloat(Double(b) - outNow) * ppb
                for d in [mix.outgoing, mix.incoming] {
                    let r = laneRect(d)
                    SpectrumPainter.phraseLine(ctx, x: x, top: r.minY, bottom: r.maxY)
                }
            }
        }

        // Where the incoming track starts.
        if inc.grid != nil {
            let x = playX + CGFloat(entryBeat - outNow) * ppb
            if x > 0, x < size.width {
                var line = Path()
                line.move(to: CGPoint(x: x, y: incTop))
                line.addLine(to: CGPoint(x: x, y: incTop + laneH))
                if incPreview, mix.plannedEntry != nil {
                    // Planned in the line-up view: it will start here by itself.
                    ctx.stroke(line, with: .color(TJ.gold), lineWidth: 2)
                    ctx.draw(Text("\(inc.name) STARTS HERE BY ITSELF (PLANNED)").font(.tj(9.5, weight: .heavy)).foregroundColor(TJ.gold),
                             at: CGPoint(x: x + 5, y: incTop + 3), anchor: .topLeading)
                } else if incPreview {
                    // Not scheduled: a dashed preview of the next phrase, which moves on as the music plays.
                    ctx.stroke(line, with: .color(TJ.gold.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    if mix.decks[mix.outgoing].isPlaying {
                        ctx.draw(Text("\(inc.name) NOT CUED · CLICK HERE OR PRESS NEXT PHRASE TO START IT AT THIS PHRASE")
                                    .font(.tj(9.5, weight: .heavy)).foregroundColor(TJ.gold.opacity(0.75)),
                                 at: CGPoint(x: x + 5, y: incTop + 3), anchor: .topLeading)
                    }
                } else if mix.incomingStartBeat != nil {
                    ctx.stroke(line, with: .color(TJ.gold), lineWidth: 2)
                    ctx.draw(Text("\(inc.name) STARTS HERE").font(.tj(9.5, weight: .heavy)).foregroundColor(TJ.gold),
                             at: CGPoint(x: x + 5, y: incTop + 3), anchor: .topLeading)
                }
            }
        }

        // Playhead; panned off screen, an arrow at that edge points back to it.
        if playX >= 0, playX <= size.width {
            ctx.fill(Path(CGRect(x: playX - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        } else {
            let left = playX < 0, y = size.height / 2, e: CGFloat = left ? 2 : size.width - 2
            var arrow = Path()
            arrow.move(to: CGPoint(x: e, y: y))
            arrow.addLine(to: CGPoint(x: e + (left ? 9 : -9), y: y - 8))
            arrow.addLine(to: CGPoint(x: e + (left ? 9 : -9), y: y + 8))
            arrow.closeSubpath()
            ctx.fill(arrow, with: .color(.white))
        }
    }

    private func lane(_ ctx: GraphicsContext, deck: Deck, color: Color, now: Double,
                      rect: CGRect, ppb: CGFloat, playX: CGFloat, dim: Bool, from: Double? = nil) {
        ctx.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(.black.opacity(0.35)))
        guard let g = deck.grid, let wf = deck.waveform else {
            ctx.draw(Text("Deck \(deck.name): load a track").font(.tj(12)).foregroundColor(TJ.mute),
                     at: CGPoint(x: rect.midX, y: rect.midY))
            return
        }
        let mid = rect.midY, half = rect.height / 2 - 4
        let step: CGFloat = 2
        // Columns are fixed to the track, not to the screen: each one always covers the same
        // stretch of audio and slides left with it. (Fixed to the screen, every column re-sampled
        // a slightly different stretch each frame, so the peaks flickered and the waveform
        // seemed to crawl instead of scroll.)
        let colBeats = Double(step / ppb)
        let colSeconds = g.secondsPerBeat * colBeats
        let spectrum = mix.ladder.waveform == .spectrum && !wf.mid.isEmpty
        var full = Path(), low = Path(), painter = SpectrumPainter()
        var skippedFull = Path(), skippedLow = Path()
        let firstCol = Int(floor((now + Double(rect.minX - playX) / Double(ppb)) / colBeats))
        let lastCol = Int(ceil((now + Double(rect.maxX - playX) / Double(ppb)) / colBeats))
        var ctx = ctx
        ctx.clip(to: Path(roundedRect: rect, cornerRadius: 6))
        for k in firstCol...max(firstCol, lastCol) {
            let beat = Double(k) * colBeats
            let x = playX + CGFloat(beat - now) * ppb
            let s = g.seconds(atBeat: beat)
            if s >= 0, s < g.duration {
                let lv = wf.bands(from: s, to: s + colSeconds)
                let hf = CGFloat(lv.full) * half, hl = CGFloat(lv.low) * half
                let column = CGRect(x: x, y: mid - hf, width: step - 0.5, height: hf * 2)
                if beat < (from ?? -.infinity) {
                    skippedFull.addRect(column)
                    skippedLow.addRect(CGRect(x: x, y: mid - hl, width: step - 0.5, height: hl * 2))
                } else if spectrum {
                    painter.add(column, low: lv.low, mid: lv.mid, high: lv.high)
                } else {
                    full.addRect(column)
                    low.addRect(CGRect(x: x, y: mid - hl, width: step - 0.5, height: hl * 2))
                }
            }
        }
        ctx.fill(skippedFull, with: .color(TJ.mute.opacity(0.25)))
        ctx.fill(skippedLow, with: .color(TJ.mute.opacity(0.65)))
        let o = dim ? 0.3 : 1.0
        if spectrum {
            painter.fill(ctx, opacity: o)
        } else {
            ctx.fill(full, with: .color(color.opacity(0.35 * o)))
            ctx.fill(low, with: .color(color.opacity(0.9 * o)))
        }
        // This deck's own bar at the playhead, so the two decks' positions can be compared at a glance.
        if now >= 0 {
            ctx.draw(Text("BAR \(Int(floor(now / 4)) + 1)").font(.tj(10, weight: .heavy)).foregroundColor(color.opacity(o)),
                     at: CGPoint(x: playX + 6, y: rect.minY + 4), anchor: .topLeading)
        }
        ctx.fill(Path(roundedRect: CGRect(x: rect.minX + 5, y: rect.minY + 4, width: 18, height: 18), cornerRadius: 4),
                 with: .color(color))
        ctx.draw(Text(deck.name).font(.tj(11, weight: .heavy)).foregroundColor(.black),
                 at: CGPoint(x: rect.minX + 14, y: rect.minY + 13))
    }
}

/// Sideways scrolling (a trackpad swipe, or a mouse wheel) over the view it backs: reports
/// how far the content should move right, in points, and keeps the event from going further.
private struct ScrollCatcher: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.view = v
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak c = context.coordinator] e in
            guard let c, let v = c.view, let w = v.window, e.window === w,
                  v.bounds.contains(v.convert(e.locationInWindow, from: nil)) else { return e }
            // A trackpad gives points; a mouse wheel gives lines. A wheel only scrolls up and down,
            // so that pans too (down = later).
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            let d = abs(e.scrollingDeltaX) >= abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
            if d != 0 { c.onScroll(d * k) }
            return nil
        }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { context.coordinator.onScroll = onScroll }

    static func dismantleNSView(_ v: NSView, coordinator: Coordinator) {
        if let m = coordinator.monitor { NSEvent.removeMonitor(m) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScroll: onScroll) }

    final class Coordinator {
        var onScroll: (CGFloat) -> Void
        weak var view: NSView?
        var monitor: Any?
        init(onScroll: @escaping (CGFloat) -> Void) { self.onScroll = onScroll }
    }
}
