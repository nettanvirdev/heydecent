import AVFoundation
import Observation

/// Plays synthesized speech in order and reports progress so the bubble can reveal text in sync.
///
/// One `AVAudioPlayerNode` feeds the main mixer at a fixed 48 kHz mono format; every provider's PCM
/// (Int16, any sample rate) is converted to it as it arrives, so utterances from different voices
/// play back to back without reconnecting anything. Each buffer is scheduled at an explicit sample
/// time on the node's timeline, which lets the player map "what is being heard now" back to a
/// position inside an utterance even when synthesis falls behind playback.
@Observable
final class SpeechPlayer {
    static let shared = SpeechPlayer()

    /// Output level 0…1 of what's playing (drives the notch "Speaking" bars).
    private(set) var outputLevel: Float = 0
    private(set) var isPlaying = false

    /// Called on the main actor as an utterance plays: (utteranceID, characters of its text spoken so far).
    @ObservationIgnored var onProgress: ((Int, Int) -> Void)?
    /// Called on the main actor when an utterance finished playing (or failed): utteranceID.
    @ObservationIgnored var onFinished: ((Int) -> Void)?

    /// Called on the main actor when an utterance's first audio is heard: utteranceID.
    @ObservationIgnored var onStarted: ((Int) -> Void)?
    /// Diagnostics: for the latest utterance that started from silence, seconds from its first audio
    /// arriving to it being rendered (excludes the output device's own latency, see `outputLatency`).
    private(set) var lastStartDelay: TimeInterval = 0
    /// The output device's presentation latency (≈10 ms built-in speakers, ≈160 ms AirPods).
    /// Progress callbacks already account for it, so the bubble stays in sync with what's heard.
    private(set) var outputLatency: TimeInterval = 0

    /// Main mixer volume 0…1 (self-test plays quietly; could duck under other audio).
    var volume: Float = 1 {
        didSet {
            guard output == .running, let engine else { return }
            let parts = AudioUnchecked((engine, volume))
            audioQueue.async { parts.value.0.mainMixerNode.outputVolume = parts.value.1 }
        }
    }

    /// Queues an utterance. Utterances play strictly in the order `play` is called; synthesis
    /// (the stream) may still be running while earlier ones play. Without character timings,
    /// progress is estimated from the audio duration.
    func play(id: Int, text: String, audio: AsyncThrowingStream<TTSChunk, Error>) {
        idleStop?.cancel()
        idleStop = nil
        let utterance = Utterance(id: id, text: text)
        queue.append(utterance)
        isPlaying = true
        // Start the output now so the first chunk can play the moment it arrives.
        ensureRunning()
        startTicking()
        utterance.consumer = Task { [weak self, weak utterance] in
            do {
                for try await chunk in audio {
                    guard let self, let utterance, !utterance.cancelled else { return }
                    self.ingest(chunk, into: utterance)
                }
            } catch {}
            guard let self, let utterance, !utterance.cancelled else { return }
            self.endOfStream(utterance)
        }
    }

    /// Opens the output device ahead of time (starting an engine on Bluetooth headphones can take
    /// a few hundred ms). Call when a reply is on its way, e.g. as the user releases the talk keys.
    /// The device is released again if nothing plays within a few seconds.
    func warmUp() {
        guard queue.isEmpty else { return }
        ensureRunning()
        scheduleIdleStop(after: 6)
    }

    /// True once the output device is open and audio would play immediately.
    var isOutputReady: Bool { output == .running }

    /// Resolves when everything queued so far has played (or `stop()` was called).
    func waitUntilIdle() async {
        guard !queue.isEmpty else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Stops immediately and drops the queue. No further callbacks fire for dropped utterances.
    func stop() {
        for u in queue {
            u.cancelled = true
            u.consumer?.cancel()
        }
        queue.removeAll()
        if output == .running, let node {
            // Drops everything scheduled; restart the node's clock so the next utterance starts at 0.
            node.stop()
            try? node.playAudio()
        }
        nodeCursor = 0
        isPlaying = false
        outputLevel = 0
        resumeWaiters()
        scheduleIdleStop()
    }

    // MARK: - State

    private final class Utterance {
        let id: Int
        let text: String
        let charCount: Int
        /// Audio at the node's sample rate.
        var samples: [Float] = []
        /// Start time (s) of each character, in order, when the provider gives timings.
        var charStarts: [Double] = []
        var streamDone = false
        var cancelled = false
        /// Frames already handed to the player node.
        var scheduledFrames = 0
        /// Where playback resumes after a device change (frames into the utterance).
        var resumeFrame = 0
        /// Scheduled pieces: node timeline start, utterance frame offset, length.
        var segments: [(nodeStart: Int64, offset: Int, frames: Int)] = []
        var reported = 0
        var started = false
        var firstChunkAt: CFAbsoluteTime?
        var resampler: PCMStreamConverter?
        var resamplerRate: Double = 0
        var consumer: Task<Void, Never>?

        init(id: Int, text: String) {
            self.id = id
            self.text = text
            charCount = text.count
        }

        var endNode: Int64? { segments.last.map { $0.nodeStart + Int64($0.frames) } }
        var fullyScheduled: Bool { streamDone && scheduledFrames >= samples.count }
    }

    private static let sampleRate: Double = 48_000
    /// How far ahead of the playhead a buffer is scheduled when the node has nothing queued.
    private static let leadFrames: Int64 = 480

    @ObservationIgnored private let format = AVAudioFormat(standardFormatWithSampleRate: SpeechPlayer.sampleRate, channels: 1)!
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var node: AVAudioPlayerNode?
    @ObservationIgnored private var queue: [Utterance] = []
    /// Node-timeline frame where the next scheduled buffer would start.
    @ObservationIgnored private var nodeCursor: Int64 = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var idleStop: DispatchWorkItem?
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var lastHeadPosition = 0
    @ObservationIgnored private var smoothedLevel: Float = 0
    @ObservationIgnored private var output: Output = .stopped
    @ObservationIgnored private var startGeneration = 0
    @ObservationIgnored private var attached = false
    @ObservationIgnored private let audioQueue = DispatchQueue(label: "app.heydecent.speech-output", qos: .userInteractive)

    // MARK: - Engine
    //
    // Starting/stopping an engine can block for hundreds of ms (Bluetooth routes), so those calls run
    // on `audioQueue`; the main actor only schedules buffers and reads the node's clock.

    private enum Output { case stopped, starting, running, failed }

    private func ensureRunning() {
        if engine == nil {
            engine = AVAudioEngine()
            node = AVAudioPlayerNode()
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { _ in
                MainActor.assumeIsolated { SpeechPlayer.shared.configurationChanged() }
            }
        }
        guard let engine, let node else { return }
        switch output {
        case .starting, .running:
            return
        case .stopped, .failed:
            output = .starting
            startGeneration += 1
            let generation = startGeneration
            let parts = AudioUnchecked((engine, node, format, volume, attached))
            attached = true
            audioQueue.async {
                let (engine, node, format, volume, attached) = parts.value
                if !attached { engine.attach(node) }
                try? engine.connectNode(node, to: engine.mainMixerNode, format: format)
                engine.mainMixerNode.outputVolume = volume
                engine.prepare()
                var ok = (try? engine.start()) != nil
                if ok { ok = (try? node.playAudio()) != nil }
                let latency = engine.outputNode.presentationLatency
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { SpeechPlayer.shared.engineStarted(ok, latency: latency, generation: generation) }
                }
            }
        }
    }

    private func engineStarted(_ ok: Bool, latency: TimeInterval, generation: Int) {
        guard generation == startGeneration, output == .starting else { return }
        output = ok ? .running : .failed
        outputLatency = ok ? latency : 0
        nodeCursor = 0
        schedule()
        tick()
    }

    private func stopEngine() {
        guard let engine, let node, output != .stopped else { return }
        output = .stopped
        startGeneration += 1
        let parts = AudioUnchecked((engine, node))
        audioQueue.async {
            parts.value.1.stop()
            parts.value.0.stop()
        }
    }

    private func scheduleIdleStop(after delay: Double = 2) {
        idleStop?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.queue.isEmpty else { return }
                self.stopEngine()
                self.ticker?.cancel()
                self.ticker = nil
                self.outputLevel = 0
            }
        }
        idleStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func configurationChanged() {
        // Output device changed (AirPods connected, etc.): the engine stopped and dropped what was
        // scheduled. Restart and reschedule from where the listener was.
        guard output != .stopped else { return }
        stopEngine()
        guard !queue.isEmpty else { return }
        for (i, u) in queue.enumerated() {
            u.segments = []
            u.resumeFrame = i == 0 ? min(lastHeadPosition, u.samples.count) : 0
            u.scheduledFrames = u.resumeFrame
        }
        ensureRunning()
    }

    /// The node-timeline frame being heard right now (accounts for output latency).
    private func heardFrame() -> Int64 {
        max(0, playheadFrame() - Int64(outputLatency * Self.sampleRate))
    }

    private func playheadFrame() -> Int64 {
        guard output == .running, let node, let renderTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: renderTime) else { return 0 }
        return max(0, playerTime.sampleTime)
    }

    // MARK: - Ingest & schedule

    private func ingest(_ chunk: TTSChunk, into u: Utterance) {
        if u.firstChunkAt == nil, !chunk.pcm.isEmpty { u.firstChunkAt = CFAbsoluteTimeGetCurrent() }
        if !chunk.timings.isEmpty {
            u.charStarts.append(contentsOf: chunk.timings.map(\.start))
        }
        guard !chunk.pcm.isEmpty, chunk.sampleRate > 0 else { return }
        let floats = AudioPCM.floats(fromInt16: chunk.pcm)
        if chunk.sampleRate == Self.sampleRate {
            u.samples.append(contentsOf: floats)
        } else {
            if u.resampler == nil || u.resamplerRate != chunk.sampleRate {
                if let tail = u.resampler?.flush() { append(tail, to: u) }
                u.resampler = PCMStreamConverter(outputFormat: format)
                u.resamplerRate = chunk.sampleRate
            }
            guard let inFormat = AVAudioFormat(standardFormatWithSampleRate: chunk.sampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(floats.count))
            else { return }
            buffer.frameLength = AVAudioFrameCount(floats.count)
            floats.withUnsafeBufferPointer { src in
                buffer.floatChannelData![0].update(from: src.baseAddress!, count: floats.count)
            }
            if let out = u.resampler?.convert(buffer) { append(out, to: u) }
        }
        schedule()
    }

    private func append(_ buffer: AVAudioPCMBuffer, to u: Utterance) {
        guard let data = buffer.floatChannelData?[0] else { return }
        u.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }

    private func endOfStream(_ u: Utterance) {
        if let tail = u.resampler?.flush() { append(tail, to: u) }
        u.resampler = nil
        u.streamDone = true
        schedule()
        tick()
    }

    /// Hands newly available audio to the node, strictly in queue order.
    private func schedule() {
        guard output == .running, let node else { return }
        for u in queue {
            if u.scheduledFrames < u.samples.count {
                let count = u.samples.count - u.scheduledFrames
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
                buffer.frameLength = AVAudioFrameCount(count)
                u.samples.withUnsafeBufferPointer { src in
                    buffer.floatChannelData![0].update(from: src.baseAddress! + u.scheduledFrames, count: count)
                }
                let playhead = playheadFrame()
                let start = max(nodeCursor, playhead + Self.leadFrames)
                if u.segments.isEmpty, u.resumeFrame == 0, nodeCursor <= playhead {
                    lastStartDelay = Double(start - playhead) / Self.sampleRate
                    if let firstChunkAt = u.firstChunkAt {
                        // Includes waiting for the output to open when it wasn't warmed up.
                        lastStartDelay = max(lastStartDelay, CFAbsoluteTimeGetCurrent() - firstChunkAt + Double(start - playhead) / Self.sampleRate)
                    }
                }
                node.scheduleBuffer(buffer, at: AVAudioTime(sampleTime: start, atRate: Self.sampleRate), options: [])
                u.segments.append((start, u.scheduledFrames, count))
                u.scheduledFrames += count
                nodeCursor = start + Int64(count)
            }
            // Later utterances wait until this one's audio is complete.
            if !u.fullyScheduled { return }
        }
    }

    // MARK: - Progress, level, completion

    private func startTicking() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    private func tick() {
        let heard = heardFrame()
        // No output device (engine failed to start): don't hang the queue, just release utterances
        // as their streams end.
        let silent = output == .failed
        while let head = queue.first {
            if silent {
                guard head.streamDone else { break }
                finish(head)
                continue
            }
            let position = position(of: head, at: heard)
            lastHeadPosition = position
            if !head.started, let first = head.segments.first, heard >= first.nodeStart {
                head.started = true
                onStarted?(head.id)
            }
            report(head, position: position)
            guard head.fullyScheduled, (head.endNode.map { heard >= $0 } ?? true) else { break }
            finish(head)
        }
        updateLevel(heard: heard)
        if queue.isEmpty, isPlaying {
            isPlaying = false
            resumeWaiters()
            scheduleIdleStop()
        }
    }

    /// Frames into `u` that are being heard at node frame `heard`.
    private func position(of u: Utterance, at heard: Int64) -> Int {
        guard let seg = u.segments.last(where: { $0.nodeStart <= heard }) else { return u.resumeFrame }
        return seg.offset + Int(min(Int64(seg.frames), heard - seg.nodeStart))
    }

    private func report(_ u: Utterance, position: Int) {
        let seconds = Double(position) / Self.sampleRate
        var chars: Int
        if !u.charStarts.isEmpty {
            chars = u.charStarts.lastIndex(where: { $0 <= seconds }).map { $0 + 1 } ?? 0
        } else {
            // ~14 characters per second of speech until the real duration is known.
            let estimate = Double(u.charCount) / 14 * Self.sampleRate
            let total = u.streamDone ? Double(u.samples.count) : max(Double(u.samples.count), estimate)
            chars = total > 0 ? Int(Double(u.charCount) * Double(position) / total) : 0
        }
        chars = min(u.charCount, chars)
        guard chars > u.reported else { return }
        u.reported = chars
        onProgress?(u.id, chars)
    }

    private func finish(_ u: Utterance) {
        queue.removeFirst()
        if u.reported < u.charCount {
            u.reported = u.charCount
            onProgress?(u.id, u.charCount)
        }
        onFinished?(u.id)
    }

    private func updateLevel(heard: Int64) {
        var rms: Float = 0
        if let head = queue.first, !head.samples.isEmpty {
            let center = position(of: head, at: heard)
            let lo = max(0, center - 512), hi = min(head.samples.count, center + 512)
            if hi > lo {
                var sum: Float = 0
                for i in lo..<hi { sum += head.samples[i] * head.samples[i] }
                rms = sqrt(sum / Float(hi - lo))
            }
        }
        let target = rms > 0 ? min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 40)) : 0
        smoothedLevel = smoothedLevel * 0.5 + target * 0.5
        if smoothedLevel < 0.01 { smoothedLevel = 0 }
        if abs(smoothedLevel - outputLevel) > 0.01 || (smoothedLevel == 0 && outputLevel != 0) {
            outputLevel = smoothedLevel
        }
    }

    private func resumeWaiters() {
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}
