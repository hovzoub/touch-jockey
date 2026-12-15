import Foundation

/// The lane moves of an **Auto** handoff (the app's `AutoDJ`), in outgoing-deck beats.
///
/// From `entry`, where the new track comes in, over `span` beats, in one of three styles
/// (`AutoTransition` chooses):
///
/// - **Long** (three phrases, the classic blend): HIGH slides across over the first two thirds,
///   MID over the last two thirds, and LOW is flicked across on the downbeat where MID gets there
///   (`bassSwapBeat`): the bass is the last thing to change, with the rest of the new track already in.
/// - **Short** (one phrase, when there's little room): HIGH over the first half, MID over the
///   second, LOW flicked at the end. With `midsWithBass` (two vocals that would clash) MID isn't
///   slid but flicked with LOW, so the two tracks' mids are never heard together.
/// - **Echo cut** (no room, clashing keys, or a radio edit with no intro): no overlap. On the
///   phrase line at `entry` every lane is flicked over as the new track starts, and the old track
///   echoes out (`MixEngine.echoOut`), its last beat ringing on over the new one.
///
/// With every lane over, the engine finishes the handoff on the next bar.
public struct AutoBlend: Equatable {
    public enum Style: String, Equatable { case long, short, echoCut = "echo cut" }

    public let entry: Double
    public let span: Double
    public let style: Style
    /// MID is flicked with LOW instead of slid (short style only).
    public let midsWithBass: Bool

    /// The long style. `span` is three phrases (`maxSpan`) when the old track has room, ending at
    /// least two bars before it does; never under four bars.
    public init(entry: Double, trackEnd: Double, maxSpan: Double = 96) {
        self.entry = entry
        let room = floor((trackEnd - entry - 8) / 4) * 4
        span = max(16, min(maxSpan, room))
        style = .long
        midsWithBass = false
    }

    /// A blend in a given style. An echo cut has no span.
    public init(entry: Double, span: Double, style: Style, midsWithBass: Bool = false) {
        self.entry = entry
        self.style = style
        self.span = style == .echoCut ? 0 : max(4, span)
        self.midsWithBass = style == .short && midsWithBass
    }

    /// How far HIGH or MID is towards the new track at outgoing beat `beat`, 0...1.
    /// A band that isn't slid (LOW; MID when `midsWithBass`; everything in an echo cut) is nil:
    /// it's flicked (see `flicked`).
    public func progress(_ band: Band, at beat: Double) -> Double? {
        func ramp(_ a: Double, _ b: Double) -> Double { b <= a ? (beat >= a ? 1 : 0) : min(1, max(0, (beat - a) / (b - a))) }
        switch (style, band) {
        case (.echoCut, _), (_, .low): return nil
        case (.long, .high): return ramp(entry, entry + span * 2 / 3)
        case (.long, .mid): return ramp(entry + span / 3, entry + span)
        case (.short, .high): return ramp(entry, entry + span / 2)
        case (.short, .mid): return midsWithBass ? nil : ramp(entry + span / 2, entry + span)
        }
    }

    /// The bands flicked on `bassSwapBeat` rather than slid.
    public var flicked: [Band] { Band.allCases.filter { progress($0, at: entry) == nil } }

    /// The bar line where the bass swaps over: the end of the blend, as MID arrives. With a
    /// blend of whole phrases from a phrase line, that's a phrase line too. An echo cut swaps
    /// everything at its entry.
    public var bassSwapBeat: Double { floor((entry + span) / 4) * 4 }

    /// When to flick: just before the bar, so a snapped flick lands on it.
    public var flickAt: Double { bassSwapBeat - 0.75 }
}
