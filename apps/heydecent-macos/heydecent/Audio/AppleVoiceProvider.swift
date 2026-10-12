import AVFoundation
import AppKit
import Foundation

/// Text to speech with the voices built into macOS (US English).
///
/// `AVSpeechSynthesizer.write(_:toBufferCallback:toMarkerCallback:)` renders far faster than real time
/// and delivers its callbacks on the main thread no matter where it's called from, so synthesis is
/// driven from the main actor. A fresh synthesizer takes ~250 ms to produce its first buffer while a
/// reused one takes ~7 ms, so synthesizers are pooled: each call gets one to itself until it's done.
nonisolated struct AppleVoiceProvider: TTSProvider {
    static let fallbackVoiceID = "com.apple.voice.compact.en-US.Samantha"

    var info: ProviderInfo { ProviderInfo(id: .appleVoice, name: "Mac voices", role: .voice, blurb: "Built into macOS. Free, offline, instant.", needsKey: false) }
    var models: [TTSModel] { [TTSModel(id: "system", name: "macOS speech", detail: "On device")] }
    var defaultModelID: String { "system" }
    var builtInVoices: [TTSVoice] { Self.installedVoices().map(\.voice) }
    var defaultVoiceID: String { Self.installedVoices().first?.voice.id ?? Self.fallbackVoiceID }
    func voices(key: String?) async -> [TTSVoice] { builtInVoices }
    func validate(key: String) async -> KeyCheck { .valid }

    func synthesize(_ text: String, voiceID: String, modelID: String, speed: Double, key: String?) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { continuation in
            let job = Task { @MainActor in
                AppleVoiceSynthesis.run(text: text, voiceID: voiceID, speed: speed, continuation: continuation)
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    // MARK: Voices

    /// en-US voices, best first: Premium > Enhanced > Standard, then by name. Novelty voices are left
    /// out, and Personal Voice only appears once the user has allowed it.
    /// Cached: `speechVoices()` costs ~40 ms per call. Refreshed when macOS reports voice changes
    /// (downloads, Personal Voice authorization).
    static func installedVoices() -> [(voice: TTSVoice, quality: AVSpeechSynthesisVoiceQuality)] {
        AppleVoiceCache.shared.voices { loadVoices() }
    }

    private static func loadVoices() -> [(voice: TTSVoice, quality: AVSpeechSynthesisVoiceQuality)] {
        let personalAllowed = AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized
        let all = AVSpeechSynthesisVoice.speechVoices().filter { v in
            v.language == "en-US"
                && !v.voiceTraits.contains(.isNoveltyVoice)
                && (personalAllowed || !v.voiceTraits.contains(.isPersonalVoice))
        }
        let sorted = all.sorted { a, b in
            if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
            if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return a.identifier < b.identifier
        }
        // Prefer Samantha among standard voices (the familiar macOS default).
        let ordered = sorted.filter { $0.quality != .default } + sorted.filter { $0.quality == .default && $0.identifier == fallbackVoiceID }
            + sorted.filter { $0.quality == .default && $0.identifier != fallbackVoiceID }
        return ordered.map { v in
            let quality: String = switch v.quality {
            case .premium: "Premium"
            case .enhanced: "Enhanced"
            default: "Standard"
            }
            var detail = quality
            if v.voiceTraits.contains(.isPersonalVoice) { detail += " · Personal Voice" }
            switch v.gender {
            case .female: detail += " · Female"
            case .male: detail += " · Male"
            default: break
            }
            return (TTSVoice(id: v.identifier, name: v.name, detail: detail), v.quality)
        }
    }

    /// Maps the app's speed (0.5…1.5, 1 = normal) to an `AVSpeechUtterance` rate.
    static func utteranceRate(speed: Double) -> Float {
        let rate = AVSpeechUtteranceDefaultSpeechRate * Float(max(0.5, min(1.5, speed)))
        return max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, rate))
    }
}

extension AppleVoiceProvider {
    /// Opens System Settings where the user downloads better (Enhanced / Premium) voices:
    /// Accessibility → Read & Speak (called Spoken Content before macOS 27) → System voice → Manage Voices….
    /// The first URL opens that pane on macOS 26 and 27.
    static func openVoiceSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent",
            "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent",
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    /// Loads the default voice so the first real sentence starts in milliseconds instead of ~250 ms.
    @MainActor static func warmUp(voiceID: String? = nil) {
        AppleVoiceSynthesis.warmUp(voiceID: voiceID ?? AppleVoiceProvider().defaultVoiceID)
    }
}

nonisolated final class AppleVoiceCache: @unchecked Sendable {
    static let shared = AppleVoiceCache()
    typealias Entry = (voice: TTSVoice, quality: AVSpeechSynthesisVoiceQuality)
    private let lock = NSLock()
    private var cached: [Entry]?
    private var observer: NSObjectProtocol?

    func voices(load: () -> [Entry]) -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil
            ) { [weak self] _ in self?.invalidate() }
        }
        let fresh = load()
        cached = fresh
        return fresh
    }

    func invalidate() {
        lock.lock()
        cached = nil
        lock.unlock()
    }
}

// MARK: - Synthesis

@MainActor
enum AppleVoiceSynthesis {
    /// Idle synthesizers ready for reuse.
    private static var pool: [AVSpeechSynthesizer] = []
    /// Synthesizers in use, retained until their render finishes.
    private static var busy: [ObjectIdentifier: AVSpeechSynthesizer] = [:]

    private static func checkout() -> AVSpeechSynthesizer {
        let synth = pool.popLast() ?? AVSpeechSynthesizer()
        busy[ObjectIdentifier(synth)] = synth
        return synth
    }

    private static func checkin(_ synth: AVSpeechSynthesizer, reusable: Bool) {
        busy[ObjectIdentifier(synth)] = nil
        if reusable, pool.count < 3 { pool.append(synth) }
    }

    static func warmUp(voiceID: String) {
        guard pool.isEmpty else { return }
        let synth = checkout()
        let utterance = AVSpeechUtterance(string: "Hi.")
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceID) ?? AVSpeechSynthesisVoice(identifier: AppleVoiceProvider.fallbackVoiceID)
        var done = false
        synth.write(utterance) { buffer in
            guard !done, (buffer as? AVAudioPCMBuffer)?.frameLength ?? 0 == 0 else { return }
            done = true
            checkin(synth, reusable: true)
        }
    }

    static func run(text: String, voiceID: String, speed: Double, continuation: AsyncThrowingStream<TTSChunk, Error>.Continuation) {
        guard !Task.isCancelled else { continuation.finish(throwing: CancellationError()); return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continuation.finish(); return }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceID)
            ?? AVSpeechSynthesisVoice(identifier: AppleVoiceProvider.fallbackVoiceID)
            ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AppleVoiceProvider.utteranceRate(speed: speed)

        let synth = checkout()
        let render = Render(text: text, continuation: continuation)
        let boxed = AudioUnchecked(synth)
        continuation.onTermination = { reason in
            guard case .cancelled = reason else { return }
            Task { @MainActor in
                guard !render.finished else { return }
                render.finished = true
                boxed.value.stopSpeaking(at: .immediate)
                checkin(boxed.value, reusable: false)
            }
        }
        synth.write(utterance, toBufferCallback: { buffer in
            guard !render.finished else { return }
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                render.complete()
                checkin(synth, reusable: true)
            } else {
                render.add(pcm)
            }
        }, toMarkerCallback: { markers in
            guard !render.finished else { return }
            for marker in markers where marker.mark == .word {
                render.word(byteOffset: Int(marker.byteSampleOffset), range: marker.textRange)
            }
        })
    }

    /// Accumulates one utterance's audio and word markers and turns them into `TTSChunk`s.
    final class Render {
        let continuation: AsyncThrowingStream<TTSChunk, Error>.Continuation
        var finished = false

        private let characters: [Character]
        /// UTF-16 offset where each character starts (markers use NSRange).
        private let utf16Starts: [Int]
        private var sampleRate: Double = 0
        private var bytesPerFrame = 4
        private var pending = Data()
        private var framesRendered = 0
        private var sentFirst = false
        /// Word starts seen so far: (character index, start seconds). Timings for a word are emitted
        /// once the next word starts (its end is then known).
        private var words: [(char: Int, start: Double)] = []
        private var emittedChars = 0
        private var pendingTimings: [CharTiming] = []

        /// Coalesce later chunks to ~90 ms; the first goes out immediately.
        private static let chunkFrames = 2048

        init(text: String, continuation: AsyncThrowingStream<TTSChunk, Error>.Continuation) {
            self.continuation = continuation
            characters = Array(text)
            var starts: [Int] = []
            starts.reserveCapacity(characters.count)
            var offset = 0
            for c in characters {
                starts.append(offset)
                offset += c.utf16.count
            }
            utf16Starts = starts
        }

        func add(_ buffer: AVAudioPCMBuffer) {
            if sampleRate == 0 {
                sampleRate = buffer.format.sampleRate
                bytesPerFrame = max(1, Int(buffer.format.streamDescription.pointee.mBytesPerFrame))
            }
            pending.append(AudioPCM.int16Data(from: buffer))
            framesRendered += Int(buffer.frameLength)
            if !sentFirst || pending.count / 2 >= Self.chunkFrames { flush() }
        }

        func word(byteOffset: Int, range: NSRange) {
            let start = sampleRate > 0 ? Double(byteOffset / bytesPerFrame) / sampleRate : Double(byteOffset / 4) / 22_050
            let charIndex = utf16Starts.firstIndex { $0 >= range.location } ?? characters.count
            if let last = words.last, charIndex <= last.char { return }
            words.append((charIndex, start))
            if words.count >= 2 { emitTimings(through: words.count - 2, end: start) }
        }

        func complete() {
            guard !finished else { return }
            let total = sampleRate > 0 ? Double(framesRendered) / sampleRate : 0
            if words.isEmpty {
                spread(from: 0, to: characters.count, start: 0, end: total)
            } else {
                emitTimings(through: words.count - 1, end: max(total, words.last!.start))
            }
            flush(force: true)
            finished = true
            continuation.finish()
        }

        /// Emits timings for words up to `index`; word `index` ends at `end`.
        private func emitTimings(through index: Int, end: Double) {
            guard index >= 0 else { return }
            for i in 0...index {
                let w = words[i]
                let charEnd = i + 1 < words.count ? words[i + 1].char : characters.count
                guard charEnd > emittedChars else { continue }
                let wordEnd = i + 1 < words.count ? words[i + 1].start : end
                // Characters before the first word (leading quotes etc.) share its start.
                spread(from: emittedChars, to: charEnd, start: w.start, end: max(w.start, wordEnd))
            }
        }

        private func spread(from: Int, to: Int, start: Double, end: Double) {
            guard to > from else { return }
            let n = to - from
            let step = (end - start) / Double(n)
            for k in 0..<n {
                let s = start + step * Double(k)
                pendingTimings.append(CharTiming(character: characters[from + k], start: s, end: s + step))
            }
            emittedChars = to
        }

        private func flush(force: Bool = false) {
            guard !pending.isEmpty || (force && !pendingTimings.isEmpty) else { return }
            let chunk = TTSChunk(pcm: pending, sampleRate: sampleRate > 0 ? sampleRate : 22_050, timings: pendingTimings)
            pending = Data()
            pendingTimings = []
            sentFirst = true
            continuation.yield(chunk)
        }
    }
}
