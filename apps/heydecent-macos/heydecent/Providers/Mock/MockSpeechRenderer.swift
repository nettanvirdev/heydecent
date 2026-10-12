import AVFoundation
import Foundation

/// Renders text to real speech with the system's en-US voice (AVSpeechSynthesizer.write), as
/// s16le mono PCM at a chosen rate plus per-character timings estimated from the word markers.
/// Used only by the ElevenLabs mock. If the system can't render (no voice, timeout) it falls back
/// to a quiet synthetic "babble" with the same timing shape, so the mock never fails.
nonisolated enum MockSpeechRenderer {
    struct Rendered: Sendable {
        var samples: [Int16]
        var sampleRate: Int
        var timings: [CharTiming]
        var usedSystemVoice: Bool
        var duration: Double { Double(samples.count) / Double(sampleRate) }
    }

    /// Blocks the calling thread (never call on main) until rendering finishes.
    static func render(_ text: String, speed: Double, sampleRate: Int = 24_000, timeout: Double = 8) -> Rendered {
        if let r = renderSystem(text, speed: speed, sampleRate: sampleRate, timeout: timeout) { return r }
        return renderSynthetic(text, speed: speed, sampleRate: sampleRate)
    }

    // MARK: AVSpeechSynthesizer

    /// Collects what the synthesizer hands back. Callbacks arrive on its own queue.
    private final class Collector: @unchecked Sendable {
        let lock = NSLock()
        var samples: [Float] = []
        var sourceRate: Double = 22_050
        var bytesPerFrame = 4
        var words: [(range: NSRange, offset: Int)] = []
        var done = false
        var lastActivity = Date()
        var synthesizer: AVSpeechSynthesizer? // kept alive until rendering is over
    }

    private static func renderSystem(_ text: String, speed: Double, sampleRate: Int, timeout: Double) -> Rendered? {
        guard !Thread.isMainThread else { return nil }
        let collector = Collector()
        let finished = DispatchSemaphore(value: 0)

        // AVSpeechSynthesizer is created and driven from the main queue (it relies on a run loop);
        // the buffers come back on its internal queue.
        DispatchQueue.main.async {
            let synthesizer = AVSpeechSynthesizer()
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            let rate = AVSpeechUtteranceDefaultSpeechRate * Float(min(max(speed, 0.5), 1.5))
            utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            collector.lock.withLock { collector.synthesizer = synthesizer }
            synthesizer.write(utterance, toBufferCallback: { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                collector.lock.lock()
                defer { collector.lock.unlock() }
                if collector.done { return }
                collector.lastActivity = Date()
                if pcm.frameLength == 0 {
                    collector.done = true
                    finished.signal()
                    return
                }
                collector.sourceRate = pcm.format.sampleRate
                collector.bytesPerFrame = Int(pcm.format.streamDescription.pointee.mBytesPerFrame)
                appendChannel0(pcm, to: &collector.samples)
            }, toMarkerCallback: { markers in
                collector.lock.withLock {
                    collector.lastActivity = Date()
                    for m in markers where m.mark == .word {
                        collector.words.append((m.textRange, m.byteSampleOffset))
                    }
                }
            })
        }

        // Wait for the end-of-stream buffer; also stop if audio started and then went quiet.
        let deadline = Date().addingTimeInterval(timeout)
        while finished.wait(timeout: .now() + 0.1) == .timedOut {
            let (idle, hasAudio) = collector.lock.withLock { (Date().timeIntervalSince(collector.lastActivity), !collector.samples.isEmpty) }
            if hasAudio && idle > 1.5 { break }
            if Date() > deadline { break }
        }
        let (floats, sourceRate, bytesPerFrame, words) = collector.lock.withLock { () -> ([Float], Double, Int, [(range: NSRange, offset: Int)]) in
            collector.done = true
            return (collector.samples, collector.sourceRate, collector.bytesPerFrame, collector.words)
        }
        DispatchQueue.main.async {
            collector.lock.withLock {
                collector.synthesizer?.stopSpeaking(at: .immediate)
                collector.synthesizer = nil
            }
        }
        guard floats.count > Int(sourceRate * 0.05) else { return nil }

        let trimmed = trimTrailingSilence(floats)
        let samples = resample(trimmed, from: sourceRate, to: Double(sampleRate))
        let duration = Double(samples.count) / Double(sampleRate)

        // Word markers' byteSampleOffset: frames on current systems, bytes on some older ones.
        let frames = floats.count
        let maxOffset = words.map(\.offset).max() ?? 0
        let divisor = Double(maxOffset > Int(Double(frames) * 1.05) ? max(bytesPerFrame, 1) : 1)
        let wordTimes = words.map { (range: $0.range, start: Double($0.offset) / divisor / sourceRate) }
            .sorted { $0.start < $1.start }
        let timings = charTimings(text, words: wordTimes, duration: duration)
        return Rendered(samples: samples, sampleRate: sampleRate, timings: timings, usedSystemVoice: true)
    }

    private static func appendChannel0(_ buffer: AVAudioPCMBuffer, to out: inout [Float]) {
        let n = Int(buffer.frameLength)
        let stride = buffer.stride
        if let f = buffer.floatChannelData {
            for i in 0..<n { out.append(f[0][i * stride]) }
        } else if let s = buffer.int16ChannelData {
            for i in 0..<n { out.append(Float(s[0][i * stride]) / 32768) }
        } else if let s = buffer.int32ChannelData {
            for i in 0..<n { out.append(Float(s[0][i * stride]) / 2_147_483_648) }
        }
    }

    private static func trimTrailingSilence(_ x: [Float]) -> [Float] {
        var end = x.count
        while end > 0, abs(x[end - 1]) < 0.0005 { end -= 1 }
        return Array(x[..<min(x.count, end + 2_000)])
    }

    /// Linear-interpolation resampler to s16.
    static func resample(_ x: [Float], from: Double, to: Double) -> [Int16] {
        guard !x.isEmpty else { return [] }
        let ratio = from / to
        let count = Int(Double(x.count) / ratio)
        var out = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let pos = Double(i) * ratio
            let j = Int(pos)
            let frac = Float(pos - Double(j))
            let a = x[min(j, x.count - 1)], b = x[min(j + 1, x.count - 1)]
            let v = max(-1, min(1, a + (b - a) * frac))
            out[i] = Int16(v * 32767)
        }
        return out
    }

    // MARK: Timings

    /// Per-character timings: each word's characters share the span from its marker to ~85% of the
    /// way to the next word; spaces and punctuation fill the gaps. Monotonic by construction.
    static func charTimings(_ text: String, words: [(range: NSRange, start: Double)], duration: Double) -> [CharTiming] {
        let chars = Array(text)
        guard !chars.isEmpty else { return [] }
        // UTF-16 offset of each character, to match NSRange markers.
        var offsets: [Int] = []
        var o = 0
        for ch in chars { offsets.append(o); o += ch.utf16.count }

        // Word index for each character (nil = between words).
        var wordOf = [Int?](repeating: nil, count: chars.count)
        for (w, word) in words.enumerated() {
            for (i, off) in offsets.enumerated() where off >= word.range.location && off < word.range.location + word.range.length {
                wordOf[i] = w
            }
        }
        if words.isEmpty || wordOf.allSatisfy({ $0 == nil }) {
            // No markers: spread evenly over the audio.
            let lead = min(0.05, duration * 0.1)
            let step = max(duration - 2 * lead, 0.01) / Double(chars.count)
            return chars.enumerated().map { CharTiming(character: $1, start: lead + Double($0) * step, end: lead + Double($0 + 1) * step) }
        }

        func wordSpan(_ w: Int) -> (Double, Double) {
            let start = min(words[w].start, duration)
            let next = w + 1 < words.count ? words[w + 1].start : duration
            return (start, start + max(next - start, 0.02) * 0.85)
        }

        var out: [CharTiming] = []
        var i = 0
        var lastEnd = 0.0
        while i < chars.count {
            if let w = wordOf[i] {
                var j = i
                while j < chars.count, wordOf[j] == w { j += 1 }
                let (s, e) = wordSpan(w)
                let start = max(s, lastEnd)
                let step = max(e - start, 0.001) / Double(j - i)
                for k in i..<j {
                    out.append(CharTiming(character: chars[k], start: start + Double(k - i) * step, end: start + Double(k - i + 1) * step))
                }
                lastEnd = out.last!.end
                i = j
            } else {
                var j = i
                while j < chars.count, wordOf[j] == nil { j += 1 }
                let nextStart = j < chars.count ? max(wordSpan(wordOf[j]!).0, lastEnd) : max(duration, lastEnd)
                let step = max(nextStart - lastEnd, 0) / Double(j - i)
                for k in i..<j {
                    out.append(CharTiming(character: chars[k], start: lastEnd + Double(k - i) * step, end: lastEnd + Double(k - i + 1) * step))
                }
                lastEnd = out.last!.end
                i = j
            }
        }
        return out
    }

    // MARK: Synthetic fallback

    /// A soft, voice-like hum (one blip per word) with matching timings.
    static func renderSynthetic(_ text: String, speed: Double, sampleRate: Int) -> Rendered {
        let perChar = 0.065 / min(max(speed, 0.5), 1.5)
        let chars = Array(text)
        let duration = max(0.3, Double(chars.count) * perChar + 0.2)
        let count = Int(duration * Double(sampleRate))
        var samples = [Int16](repeating: 0, count: count)
        for (i, ch) in chars.enumerated() where !ch.isWhitespace && !ch.isPunctuation {
            let start = Int((0.1 + Double(i) * perChar) * Double(sampleRate))
            let len = Int(perChar * Double(sampleRate))
            let freq = 180 + Double(i % 7) * 12
            for n in 0..<len where start + n < count {
                let env = sin(Double.pi * Double(n) / Double(len))
                samples[start + n] = Int16(sin(2 * Double.pi * freq * Double(start + n) / Double(sampleRate)) * env * 5_000)
            }
        }
        let timings = chars.enumerated().map {
            CharTiming(character: $1, start: 0.1 + Double($0) * perChar, end: 0.1 + Double($0 + 1) * perChar)
        }
        return Rendered(samples: samples, sampleRate: sampleRate, timings: timings, usedSystemVoice: false)
    }
}
