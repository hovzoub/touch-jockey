import Foundation

/// Positive offsets delay headphones, negative offsets delay speakers.
/// Keep the fine window fixed during a drag so the thumb tracks the pointer.
struct OutputTimingScale {
    let limit: Int
    let center: Int?

    private var lower: Int { max(-limit, (center ?? 0) - 50) }
    private var upper: Int { min(limit, (center ?? 0) + 50) }

    func position(_ ms: Int) -> Double {
        if center != nil {
            return Double(min(upper, max(lower, ms)) - lower) / Double(upper - lower)
        }
        // More travel near zero for small Bluetooth offsets.
        let fraction = sqrt(Double(abs(ms)) / Double(limit))
        return 0.5 + (ms < 0 ? -fraction : fraction) / 2
    }

    func milliseconds(_ position: Double) -> Int {
        let x = min(1, max(0, position))
        if center != nil { return lower + Int((x * Double(upper - lower)).rounded()) }
        let u = x * 2 - 1
        return Int((u * abs(u) * Double(limit)).rounded())
    }

    func nudged(_ ms: Int, by step: Int) -> Int {
        min(limit, max(-limit, ms + step))
    }
}
