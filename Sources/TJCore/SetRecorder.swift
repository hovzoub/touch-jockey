import AVFoundation
import os

/// Record the stereo program, upstream of output gains, device delay and private cue sends.
/// Transport and state changes belong to the main queue. File setup and closing never run
/// on the audio thread. Each tap captures its own take so a late callback can't cross sets.
public final class SetRecorder {
    public enum State: Equatable {
        case idle, starting, recording(Int), saving, saved(URL), failed(String)
        public var active: Bool {
            switch self {
            case .starting, .recording: return true
            default: return false
            }
        }
    }

    public static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music/Touch Jockey Sets", isDirectory: true)
    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onChange?(state) } }
    }
    public var onChange: ((State) -> Void)?
    private let io = DispatchQueue(label: "dev.touchjockey.set-recorder", qos: .userInitiated)
    private var current: Take?
    private weak var bus: AVAudioMixerNode?
    private var timer: Timer?

    func start(on node: AVAudioMixerNode, in folder: URL, testing: Bool) {
        guard current == nil else { return }
        guard !testing else { state = .failed("Stop the timing test before recording."); return }
        guard node.engine?.isRunning == true else {
            state = .failed("Choose a working speaker in Settings → Audio, then try again.")
            return
        }
        let take = Take(folder: folder)
        current = take
        state = .starting
        io.async { [weak self] in
            let error = take.open()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.current === take, self.state == .starting else { return }
                if let error {
                    self.current = nil
                    self.state = .failed(error)
                    return
                }
                guard node.engine?.isRunning == true else { self.stop(); return }
                self.bus = node
                node.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
                    take.append(buffer)
                }
                self.state = .recording(0)
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    self?.update()
                }
            }
        }
    }

    private func update() {
        guard let take = current, case .recording = state else { return }
        let progress = take.progress.withLock { $0 }
        guard !progress.failed, bus?.engine?.isRunning == true else { stop(); return }
        state = .recording(Int(Double(progress.frames) / Deck.chainFormat.sampleRate))
    }

    public func stop() {
        guard let take = current, state.active else { return }
        timer?.invalidate()
        timer = nil
        bus?.removeTap(onBus: 0)
        bus = nil
        state = .saving
        io.async { [weak self] in
            let result = take.finish()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.current === take else { return }
                self.current = nil
                self.state = result
            }
        }
    }

    /// Normal quit and restart must wait for the encoder to write the M4A index.
    public func finishBeforeQuit() {
        stop()
        io.sync {}
    }

    private final class Take {
        let folder: URL
        let temporary: URL
        let destination: URL
        // Only closing contends with the tap. UI reads a separate snapshot.
        private let gate = OSAllocatedUnfairLock()
        private var file: ExtAudioFileRef?
        private var frames: Int64 = 0
        private var failure: OSStatus = noErr
        let progress = OSAllocatedUnfairLock(initialState: (frames: Int64(0), failed: false))

        init(folder: URL) {
            self.folder = folder
            let id = UUID().uuidString
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let name = "Set \(date.string(from: Date())) – \(id.prefix(6)).m4a"
            destination = folder.appendingPathComponent(name)
            temporary = folder.appendingPathComponent(".\(id).m4a")
        }

        func open() -> String? {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch { return "Cannot create the sets folder. Check its permissions and free space." }
            var format = AudioStreamBasicDescription()
            format.mFormatID = kAudioFormatMPEG4AAC
            format.mSampleRate = Deck.chainFormat.sampleRate
            format.mChannelsPerFrame = 2
            var size = UInt32(MemoryLayout.size(ofValue: format))
            guard AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &format) == noErr,
                  ExtAudioFileCreateWithURL(temporary as CFURL, kAudioFileM4AType, &format, nil, 0, &file) == noErr,
                  let file else { return "Cannot start a set. Check free space and access to the sets folder." }
            var client = Deck.chainFormat.streamDescription.pointee
            guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &client) == noErr,
                  Self.configureAAC(file),
                  ExtAudioFileWriteAsync(file, 0, nil) == noErr else {
                ExtAudioFileDispose(file)
                self.file = nil
                try? FileManager.default.removeItem(at: temporary)
                return "The AAC encoder could not start. Try recording again."
            }
            return nil
        }

        private static func configureAAC(_ file: ExtAudioFileRef) -> Bool {
            var converter: AudioConverterRef?
            var size = UInt32(MemoryLayout.size(ofValue: converter))
            guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr,
                  let converter else { return false }
            var rate: UInt32 = 256_000
            // Core Audio expects a pointer-sized NULL configuration after a rate change.
            var config: UInt = 0
            return AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout.size(ofValue: rate)), &rate) == noErr &&
                ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig,
                                        UInt32(MemoryLayout.size(ofValue: config)), &config) == noErr
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            // Prewarmed above. Core Audio copies the samples to its bounded asynchronous
            // writer before returning. No disk access, waiting or buffer ownership transfer.
            _ = gate.withLockIfAvailable {
                guard let file else { return }
                if failure == noErr {
                    failure = ExtAudioFileWriteAsync(file, buffer.frameLength, buffer.audioBufferList)
                    if failure == noErr { frames += Int64(buffer.frameLength) }
                }
                _ = progress.withLockIfAvailable { $0 = (frames, failure != noErr) }
            }
        }

        func finish() -> State {
            let result = gate.withLock { () -> OSStatus? in
                guard let handle = file else { return nil }
                file = nil
                return ExtAudioFileDispose(handle)
            }
            guard let result else { return .idle }
            if frames == 0 {
                try? FileManager.default.removeItem(at: temporary)
                return failure == noErr ? .idle : .failed("No audio was saved. Check free space and try again.")
            }
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
            } catch {
                return .failed("Could not finish saving. Recover the temporary file at \(temporary.path).")
            }
            guard result == noErr, failure == noErr else {
                return .failed("Recording interrupted. Check free space. A partial set may be in \(destination.path).")
            }
            return .saved(destination)
        }
    }
}
