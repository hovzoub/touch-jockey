import SwiftUI
import TJCore

struct OutputTimingView: View {
    let ms: Int
    let testing: Bool
    let recording: Bool
    let playing: Bool
    let muted: Bool
    let setDelay: (Int) -> Void
    let toggleTest: () -> Void

    @State var fineCenter: Int? = nil
    private var s: CGFloat { UIScale.current }
    private var scale: OutputTimingScale { .init(limit: MixEngine.maximumDelayMS, center: fineCenter) }
    private var target: String { ms == 0 ? "Off" : (ms > 0 ? "Headphones" : "Speakers") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Output timing").font(.tj(13, weight: .semibold))
                InfoTip("""
                    **Line up both outputs**

                    1. Pause both decks, turn both volumes down to a comfortable level and click **Test sound**.
                    2. If the headphones play first, move right to delay them. If the speakers play first, move left.
                    3. Choose **Fine** to zoom in without changing the sound. Use **−1** and **+1** to adjust by one millisecond until each tap sounds like one.

                    **Reset** removes the delay. Timing is saved for this device pair. AirPlay can share a name across rooms, so check again after switching rooms.
                    """)
                Spacer()
                Button("Fine ±50 ms") { fineCenter = fineCenter == nil ? ms : nil }
                    .tjButton(TJ.gold, filled: fineCenter != nil)
                    .accessibilityValue(fineCenter == nil ? "Off" : "On")
            }
            MixerSlider(value: scale.position(ms), color: TJ.gold, axis: .horizontal,
                        fill: fineCenter == nil ? .fromCentre : .none,
                        resetTo: scale.position(fineCenter ?? 0)) { x in
                setDelay(scale.milliseconds(x))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Output timing")
            .accessibilityValue("\(target) \(abs(ms)) ms")
            .accessibilityAdjustableAction { direction in
                nudge(direction == .increment ? 1 : -1)
            }
            HStack {
                Text("← Delay speakers")
                Spacer()
                Text("Delay headphones →")
            }
            .font(.tj(11, weight: .medium)).foregroundColor(TJ.mute)
            HStack(spacing: 6 * s) {
                stepButton(-10)
                stepButton(-1)
                VStack(spacing: 1) {
                    Text(target).font(.tj(11, weight: .medium))
                    Text("\(abs(ms)) ms").font(.tj(16, weight: .bold)).monospacedDigit()
                }
                .foregroundColor(TJ.gold)
                .frame(maxWidth: .infinity)
                stepButton(1)
                stepButton(10)
            }
            HStack {
                Button("Reset") {
                    fineCenter = nil
                    setDelay(0)
                }.tjButton(TJ.mute).disabled(ms == 0 && fineCenter == nil)
                Spacer()
                Button(testing ? "Stop test" : "Test sound", action: toggleTest)
                    .tjButton(TJ.sky, filled: testing)
                    .disabled(!testing && (recording || playing || muted))
            }
            if !testing && (recording || playing || muted) {
                Text(recording ? "Finish recording before testing." : playing ? "Pause both decks to test." : "Raise both volumes above zero to test.")
                    .font(.tj(12)).foregroundColor(TJ.gold)
            }
        }
        .frame(maxWidth: 420 * s)
    }

    private func nudge(_ step: Int) {
        let next = scale.nudged(ms, by: step)
        if let center = fineCenter, abs(next - center) > 50 { fineCenter = next }
        setDelay(next)
    }

    private func stepButton(_ step: Int) -> some View {
        let amount = abs(step) == 1 ? "1 millisecond" : "10 milliseconds"
        return Button { nudge(step) } label: {
            Text(step > 0 ? "+\(step)" : "−\(abs(step))")
                .font(.tj(15, weight: .bold)).monospacedDigit()
                .frame(minWidth: 62 * s - 24, minHeight: max(22, 36 * s - 10))
        }
        .tjButton(TJ.gold, filled: abs(step) == 1)
        .disabled(scale.nudged(ms, by: step) == ms)
        .accessibilityLabel("Move \(amount) toward delaying \(step > 0 ? "headphones" : "speakers")")
    }
}
