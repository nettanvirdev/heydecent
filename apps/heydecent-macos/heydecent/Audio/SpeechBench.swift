import AVFoundation
import Foundation

/// `-selftest stt-bench`: word error rate and finish latency of on-device recognition on
/// HeyDecent-style requests, spoken by several US system voices, under different settings.
enum SpeechBench {
    static let phrases = [
        "What app am I using right now?",
        "Can you find the export button in Figma?",
        "Circle the notification in the top right corner.",
        "Summarize this Slack thread for me.",
        "Why is Xcode showing a build error here?",
        "Open my GitHub pull requests in Safari.",
        "What does this error message mean?",
        "Hey, my name is Tanvir, nice to meet you.",
        "Write a quick reply saying I will be there in ten minutes.",
        "Find something interesting on my screen and draw on it.",
    ]
    static let voices = ["Samantha", "Kathy", "Ralph", "Fred"]
    static let vocabulary = ["Figma", "Slack", "Xcode", "GitHub", "Safari", "Tanvir", "HeyDecent"]

    static func run() async -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hd-stt-bench")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var clips: [(URL, String)] = []
        for (vi, voice) in voices.enumerated() {
            for (pi, phrase) in phrases.enumerated() {
                let url = dir.appendingPathComponent("v\(vi)p\(pi).aiff")
                if !FileManager.default.fileExists(atPath: url.path) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                    p.arguments = ["-v", voice, "-o", url.path, phrase]
                    try? p.run(); p.waitUntilExit()
                }
                clips.append((url, phrase))
            }
        }
        let onlyGroq = ProcessInfo.processInfo.arguments.contains("-groqOnly")
        var configs: [(String, Bool, [String], (any STTProvider)?)] = onlyGroq ? [] : [
            ("apple, fast results", true, [], nil),
            ("apple, accurate", false, [], nil),
            ("apple, accurate + vocabulary", false, vocabulary, nil),
        ]
        // Groq: the real API when a key is saved, otherwise the in-process mock (sanity only).
        let groqKey = await MainActor.run { KeyStore.shared.key(for: .groq) }
        var groq = GroqWhisperProvider()
        groq.keyProvider = { groqKey }
        configs.append((groqKey == nil ? "groq (mock, sanity only)" : "groq whisper-large-v3-turbo", false, vocabulary, groq))
        for (name, fast, vocab, other) in configs {
            AppleSpeechEngine.useFastResults = fast
            let provider: any STTProvider = other ?? AppleSpeechProvider.fresh()
            do { try await provider.prepare() } catch { print("prepare failed: \(error)"); return false }
            var errors = 0, words = 0
            var finishes: [Double] = []
            var misses: [String] = []
            for (i, (url, phrase)) in clips.enumerated() {
                guard let session = try? await provider.startSession(vocabulary: vocab) else { continue }
                // Real time for a few clips (to time finish()), 4x faster for the rest.
                await feed(url, into: session, speed: i % 10 == 0 ? 1 : 4)
                let start = Date()
                let heard = await session.finish()
                finishes.append(Date().timeIntervalSince(start))
                let (e, n) = wordErrors(reference: phrase, hypothesis: heard)
                errors += e; words += n
                if e > 0, misses.count < 6 { misses.append("\"\(heard)\" ← \(phrase)") }
            }
            let wer = Double(errors) / Double(max(words, 1)) * 100
            let medianFinish = finishes.sorted()[finishes.count / 2] * 1000
            print(String(format: "%@: WER %.1f%% (%d/%d words), median finish %.0f ms", name, wer, errors, words, medianFinish))
            for m in misses { print("    \(m)") }
        }
        AppleSpeechEngine.useFastResults = false
        return true
    }

    private static func feed(_ url: URL, into session: STTSession, speed: Double) async {
        guard let file = try? AVAudioFile(forReading: url) else { return }
        let format = file.processingFormat
        let frames: AVAudioFrameCount = 2048
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  (try? file.read(into: buffer, frameCount: frames)) != nil, buffer.frameLength > 0 else { break }
            session.append(buffer)
            try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / format.sampleRate / speed))
        }
        // A little trailing silence, like a real release.
        if let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 0.25)) {
            silence.frameLength = silence.frameCapacity
            session.append(silence)
        }
    }

    /// Word-level edit distance after normalizing case, punctuation and number words.
    static func wordErrors(reference: String, hypothesis: String) -> (errors: Int, words: Int) {
        func norm(_ s: String) -> [String] {
            let numbers = ["10": "ten", "5": "five", "1": "one", "2": "two", "3": "three", "4": "four"]
            return s.lowercased()
                .replacingOccurrences(of: "i'll", with: "i will")
                .components(separatedBy: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "'")))
                .map { $0.replacingOccurrences(of: "'", with: "") }
                .filter { !$0.isEmpty }
                .map { numbers[$0] ?? $0 }
        }
        let r = norm(reference), h = norm(hypothesis)
        var d = Array(0...h.count)
        for i in 1...max(r.count, 1) where !r.isEmpty {
            var prev = d[0]; d[0] = i
            for j in 1...max(h.count, 1) where !h.isEmpty {
                let tmp = d[j]
                d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] == h[j - 1] ? 0 : 1))
                prev = tmp
            }
            if h.isEmpty { d[0] = i }
        }
        return (h.isEmpty ? r.count : d[h.count], r.count)
    }
}
