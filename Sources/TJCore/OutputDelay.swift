import AVFoundation
import os

/// Delay the earlier stereo pair after the cue blend. Positive offsets hold
/// headphones back. Negative offsets hold speakers back. Zero is transparent.
final class OutputDelay {
    static let limit = 3000

    private struct Command {
        var firstHeadphone = 0
        var frames = 0
        var reset = 0
        var speakerGain: Float = 1
        var headphoneGain: Float = 1
    }

    private let command = OSAllocatedUnfairLock(initialState: Command())
    private let rate = Deck.chainFormat.sampleRate
    private let speakers = Pair()
    private let headphones = Pair()
    private var active = Command()
    private(set) var available = false

    func install(on unit: AudioUnit) {
        available = AudioUnitAddRenderNotify(unit, Self.render, Unmanaged.passUnretained(self).toOpaque()) == noErr
    }

    func remove(from unit: AudioUnit) {
        if available { AudioUnitRemoveRenderNotify(unit, Self.render, Unmanaged.passUnretained(self).toOpaque()) }
    }

    func configure(first: Int?, milliseconds: Int, speakerGain: Double, headphoneGain: Double, reset: Bool) {
        command.withLock {
            $0.firstHeadphone = first ?? 0
            $0.frames = Int((Double(milliseconds) * rate / 1000).rounded())
            $0.speakerGain = Float(speakerGain)
            $0.headphoneGain = Float(headphoneGain)
            if reset { $0.reset &+= 1 }
        }
    }

    private static let render: AURenderCallback = { context, flags, _, bus, frames, data in
        guard bus == 0, flags.pointee.contains(.unitRenderAction_PostRender),
              !flags.pointee.contains(.unitRenderAction_PostRenderError), let data else { return noErr }
        let state = Unmanaged<OutputDelay>.fromOpaque(context).takeUnretainedValue()
        if state.process(UnsafeMutableAudioBufferListPointer(data), Int(frames),
                         silent: flags.pointee.contains(.unitRenderAction_OutputIsSilence)) {
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
        }
        return noErr
    }

    private func process(_ buffers: UnsafeMutableAudioBufferListPointer, _ count: Int, silent: Bool) -> Bool {
        // The render thread never waits for a UI write. Only it touches ring storage.
        let next = command.withLockIfAvailable { $0 } ?? active
        let reset = next.reset != active.reset || next.firstHeadphone != active.firstHeadphone
        active = next
        if reset { speakers.clear(); headphones.clear() }
        let h = next.firstHeadphone
        guard h > 0, h + 1 < buffers.count else { return false }
        let a = speakers.process(buffers, 0, min(2, h), count, max(0, -next.frames), next.speakerGain, silent)
        let b = headphones.process(buffers, h, 2, count, max(0, next.frames), next.headphoneGain, silent)
        return a || b
    }

    /// Keep recent history even at zero so increasing the delay during a mix
    /// can crossfade between two read positions without restarting the graph.
    private final class Pair {
        struct Frame {
            var left: Float = 0
            var right: Float = 0
            var gain: Float = 0
        }
        private let capacity = Int(Deck.chainFormat.sampleRate * Double(OutputDelay.limit) / 1000) + 1
        private let history: UnsafeMutablePointer<Frame>
        private var write = 0
        private var valid = 0
        private var delay = 0
        private var target = 0
        private var remaining = 0
        private let fade = 384

        init() {
            history = .allocate(capacity: capacity)
            history.initialize(repeating: Frame(), count: capacity)
        }
        deinit {
            history.deinitialize(count: capacity)
            history.deallocate()
        }

        func clear() {
            valid = 0
            remaining = 0
        }

        private func read(_ offset: Int, _ gain: Float) -> Frame {
            guard offset < valid else { return Frame() }
            let f = history[write >= offset ? write - offset : write + capacity - offset]
            // The matrix already applied volume. Respect a subsequent reduction
            // immediately, including a mute, without boosting older samples.
            if f.gain <= gain { return f }
            let factor = gain / f.gain
            return Frame(left: f.left * factor, right: f.right * factor, gain: gain)
        }

        func process(_ buffers: UnsafeMutableAudioBufferListPointer, _ first: Int, _ width: Int,
                     _ count: Int, _ requested: Int, _ gain: Float, _ silent: Bool) -> Bool {
            let last = first + width - 1
            guard buffers[first].mNumberChannels == 1, buffers[last].mNumberChannels == 1,
                  buffers[first].mDataByteSize >= count * 4, buffers[last].mDataByteSize >= count * 4,
                  let left = buffers[first].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[last].mData?.assumingMemoryBound(to: Float.self) else {
                clear()
                return false
            }
            if valid == 0 { delay = requested; target = requested }
            if remaining == 0 && requested != delay {
                target = requested
                remaining = fade
            }
            let delayed = delay != 0 || remaining > 0
            for i in 0..<count {
                history[write] = silent || gain == 0 ? Frame() : Frame(left: left[i], right: right[i], gain: gain)
                valid = min(capacity, valid + 1)
                if delayed || silent {
                    var f = read(delay, gain)
                    if remaining > 0 {
                        let g = read(target, gain)
                        let t = Float(fade - remaining + 1) / Float(fade)
                        f.left += t * (g.left - f.left)
                        f.right += t * (g.right - f.right)
                        remaining -= 1
                        if remaining == 0 { delay = target }
                    }
                    left[i] = f.left
                    if width > 1 { right[i] = f.right }
                }
                write += 1
                if write == capacity { write = 0 }
            }
            return delayed
        }
    }
}
