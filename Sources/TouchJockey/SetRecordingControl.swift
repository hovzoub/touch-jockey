import SwiftUI
import TJCore

/// Stays in the status line in both Game mode and Free practice.
struct SetRecordingControl: View {
    let state: SetRecorder.State
    let testing: Bool
    let toggle: () -> Void
    let reveal: () -> Void

    static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        return minutes < 60 ? String(format: "%02d:%02d", minutes, seconds % 60)
            : String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds % 60)
    }

    var body: some View {
        HStack(spacing: 6) {
            if case .saved = state {
                Button(action: reveal) { Label("Saved", systemImage: "folder") }
                    .tjButton(TJ.mint, compact: true)
                    .accessibilityLabel("Show saved set in Finder")
                    .tip("Show this set in Finder.")
            }
            Button(action: toggle) {
                switch state {
                case .recording(let seconds):
                    Label("Stop " + Self.duration(seconds), systemImage: "stop.fill")
                        .monospacedDigit()
                        .accessibilityLabel("Stop recording set")
                        .accessibilityValue(Self.duration(seconds))
                case .starting: Text("Starting…")
                case .saving: Text("Saving…")
                default: Label("Record set", systemImage: "record.circle")
                }
            }
            .tjButton(TJ.rose, filled: state.active)
            .disabled(testing || state == .saving || state == .starting)
            .tip(state.active ? "**Stop recording** saves your set and leaves the music playing. ⌘R"
                 : "**Record set** saves the main mix, even when the speakers are muted. ⌘R")
            InfoTip("""
                **Record your set**

                1. Click **Record set** or press **⌘R**. The timer shows how much you've recorded.
                2. Click **Stop** beside the timer to save without stopping the decks.
                3. Click **Saved** to find your M4A in **Music → Touch Jockey Sets**.

                The recording follows your blend, EQ and effects. Private cues, listening levels and output delays stay out of the file. **Stop all** and output switches also finish the recording.
                """)
        }
        .fixedSize()
    }
}
