import AVFoundation
import Foundation

/// How loud a track plays, for **Auto**'s level matching.
///
/// The cached `Waveform` is scaled per track (its loudest moments reach 1), so it can't say how
/// loud one track is against another. This reads the audio itself instead, but only a little of it:
/// a second at each of `chunks` points spread over the main part of the track (between its intro
/// and outro, see `TrackStructure`), with a gentle high-pass so rumble below 60 Hz doesn't count.
/// The quietest third of those seconds (a breakdown) is left out, and the rest is averaged as
/// power, in dB of full scale. That takes a fraction of a second per track; nothing is cached on disk.
public enum Loudness {
    /// Loudness of the main part, in dBFS (RMS), or nil if the file can't be read.
    public static func measure(url: URL, grid: BeatGrid, structure: TrackStructure?, chunks: Int = 24) -> Double? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let sr = f.processingFormat.sampleRate
        var a = grid.seconds(atBeat: structure?.introEnd ?? 0), b = grid.seconds(atBeat: structure?.outroStart ?? 0)
        if b - a < 30 { a = grid.duration * 0.15; b = grid.duration * 0.85 }
        let len = AVAudioFrameCount(sr)
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: len) else { return nil }
        // First-order high-pass at 60 Hz.
        let k = exp(-2 * Double.pi * 60 / sr)
        var powers: [Double] = []
        for i in 0..<chunks {
            let t = a + (b - a) * (Double(i) + 0.5) / Double(chunks)
            let start = AVAudioFramePosition(t * sr)
            guard start >= 0, start + AVAudioFramePosition(len) < f.length else { continue }
            f.framePosition = start
            buf.frameLength = 0
            guard (try? f.read(into: buf, frameCount: len)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { continue }
            var sum = 0.0
            let n = Int(buf.frameLength), channels = Int(buf.format.channelCount)
            for c in 0..<channels {
                var prevX = 0.0, prevY = 0.0
                let p = ch[c]
                for j in 0..<n {
                    let x = Double(p[j])
                    let y = k * (prevY + x - prevX)
                    prevX = x; prevY = y
                    sum += y * y
                }
            }
            powers.append(sum / Double(n * channels))
        }
        guard !powers.isEmpty else { return nil }
        let kept = powers.sorted().suffix(max(1, powers.count * 2 / 3))
        let mean = kept.reduce(0, +) / Double(kept.count)
        return mean > 0 ? 10 * log10(mean) : nil
    }

    /// The trim (dB) that brings a new track to the level the playing one is heard at (its own
    /// loudness plus its trim), at most `limit` dB either way.
    public static func matchingTrim(playing: Double, playingTrim: Double, incoming: Double, limit: Double = 6) -> Double {
        min(limit, max(-limit, playing + playingTrim - incoming))
    }
}
