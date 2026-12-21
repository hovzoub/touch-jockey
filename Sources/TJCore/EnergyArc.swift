import Foundation

/// How **Auto** steers the energy (`TrackStructure.energy`, 0…1) over a set, chosen in its Vibe menu.
public enum AutoArc: String, CaseIterable {
    /// Stay near the energy of what's playing, drifting gently.
    case steady
    /// Rise over the set, a little with every track.
    case build
    /// Rise and fall in waves of about eight tracks.
    case waves

    /// The menu's wording.
    public var title: String {
        switch self {
        case .steady: return "Steady"
        case .build: return "Build"
        case .waves: return "Up and down"
        }
    }

    /// The energy wanted for the next track, and whether the arc is rising there.
    ///
    /// - `start`: the energy of the set's first track.
    /// - `current`: the energy of the track playing now.
    /// - `step`: how many tracks have followed the first one (0 when the second is picked).
    /// - `drift`: −1…1, a random nudge for Steady, so it wanders a little rather than locking on.
    public func target(start: Double, current: Double, step: Int, drift: Double = 0) -> (energy: Double, rising: Bool) {
        let s = Double(step + 1)
        switch self {
        case .steady:
            return (clamp(current + 0.04 * drift), false)
        case .build:
            // About +0.04 a track from where the set started, but always a small step up from
            // what's playing (never a leap: the next track has to exist), up to 0.8.
            return (clamp(min(current + 0.1, max(current + 0.05, start + 0.04 * s)), hi: 0.8), true)
        case .waves:
            let phase = 2 * Double.pi * s / 8
            return (clamp(start + 0.15 * sin(phase)), cos(phase) > 0)
        }
    }

    private func clamp(_ x: Double, hi: Double = 1) -> Double { min(hi, max(0, x)) }
}
