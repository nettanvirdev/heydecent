import AVFoundation
import Foundation
import Speech

/// `-selftest audio`: input devices, speech recognition from a generated file (no microphone),
/// Apple voice synthesis, the speech player, and whether text insertion is allowed.
enum AudioSelfTest {
    static func run() async -> Bool {
        setvbuf(stdout, nil, _IOLBF, 0)  // keep lines even if the run is killed
        var ok = true
        ok = devices() && ok
        ok = await speechToText() && ok
        ok = await appleVoice() && ok
        ok = await player() && ok
        textInserter()
        return ok
    }

    private static func ms(_ start: CFAbsoluteTime) -> Int { Int((CFAbsoluteTimeGetCurrent() - start) * 1000) }

    // MARK: Devices

    private static func devices() -> Bool {
        let list = MicMonitor.shared.devices
        for d in list { print("      input: \(d.name) [\(d.id)]\(d.isDefault ? " (default)" : "")") }
        let valid = !list.isEmpty && list.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty }
        let mic: String = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: "granted"
        case .denied: "denied"
        case .restricted: "restricted"
        default: "not asked yet"
        }
        return SelfTest.check("audio.devices", valid, "\(list.count) input device(s), default: \(list.first(where: \.isDefault)?.name ?? "none"); mic permission \(mic) (capture not exercised here)")
    }

    // MARK: STT

    private static func speechToText() async -> Bool {
        let phrase = "hold control and option to talk to me"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heydecent-stt-\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", url.path, phrase]
        do {
            try say.run()
            say.waitUntilExit()
        } catch {
            return SelfTest.check("audio.stt", false, "couldn't run say: \(error)")
        }
        guard let file = try? AVAudioFile(forReading: url) else {
            return SelfTest.check("audio.stt", false, "couldn't read generated speech")
        }

        let provider = AppleSpeechProvider()
        let prepStart = CFAbsoluteTimeGetCurrent()
        do {
            try await provider.prepare()
        } catch {
            return SelfTest.check("audio.stt.prepare", false, "\(error)")
        }
        let mode = await AppleSpeechEngine.shared.mode
        SelfTest.check("audio.stt.prepare", true, "\(mode == .analyzer ? "SpeechAnalyzer + SpeechTranscriber" : "SFSpeechRecognizer (on device)") in \(ms(prepStart)) ms; speech auth status \(SFSpeechRecognizer.authorizationStatus().rawValue)")

        let startAt = CFAbsoluteTimeGetCurrent()
        let session: STTSession
        do {
            session = try await provider.startSession(vocabulary: ["HeyDecent"])
        } catch {
            return SelfTest.check("audio.stt.session", false, "\(error)")
        }
        let startMs = ms(startAt)

        let partials = PartialCollector()
        let listener = Task {
            for await text in session.updates { await partials.add(text) }
        }

        // Feed ~1024-frame buffers at 2× real time, the way the mic tap would (from a background thread).
        let format = file.processingFormat
        let frames: AVAudioFrameCount = 1024
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  (try? file.read(into: buffer, frameCount: frames)) != nil else { break }
            await Task.detached { session.append(buffer) }.value
            try? await Task.sleep(nanoseconds: UInt64(Double(buffer.frameLength) / format.sampleRate / 2 * 1e9))
        }
        // A little trailing room tone, like a real mic after the user stops talking.
        if let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 0.2)) {
            silence.frameLength = silence.frameCapacity
            session.append(silence)
        }

        let finishAt = CFAbsoluteTimeGetCurrent()
        let transcript = await session.finish()
        let finishMs = ms(finishAt)
        listener.cancel()
        let lower = transcript.lowercased()
        let partialCount = await partials.count
        var ok = SelfTest.check("audio.stt.transcript", lower.contains("control") && lower.contains("option"),
                                "\"\(transcript)\" (session start \(startMs) ms)")
        ok = SelfTest.check("audio.stt.finish-latency", finishMs < 300, "finish() took \(finishMs) ms") && ok
        ok = SelfTest.check("audio.stt.partials", partialCount >= 2, "\(partialCount) live updates before finish") && ok

        // A tap of the keys with no speech: finish() returns quickly with nothing.
        if let empty = try? await provider.startSession(vocabulary: []) {
            let e = CFAbsoluteTimeGetCurrent()
            let text = await empty.finish()
            ok = SelfTest.check("audio.stt.empty", text.isEmpty && ms(e) < 500, "no-audio session finished in \(ms(e)) ms → \"\(text)\"") && ok
        }

        // Cancel must be safe and quick.
        if let other = try? await provider.startSession(vocabulary: []) {
            let c = CFAbsoluteTimeGetCurrent()
            other.cancel()
            ok = SelfTest.check("audio.stt.cancel", ms(c) < 50, "cancel() took \(ms(c)) ms") && ok
        }
        return ok
    }

    private actor PartialCollector {
        private(set) var count = 0
        func add(_ text: String) { count += 1 }
    }

    // MARK: Apple voice

    private static func appleVoice() async -> Bool {
        let provider = AppleVoiceProvider()
        let voices = await provider.voices(key: nil)
        let allEnglish = voices.allSatisfy { AVSpeechSynthesisVoice(identifier: $0.id)?.language == "en-US" }
        var ok = SelfTest.check("audio.voice.list", !voices.isEmpty && allEnglish,
                                "\(voices.count) en-US voices; default \(provider.defaultVoiceID); first: \(voices.prefix(3).map { "\($0.name) (\($0.detail))" }.joined(separator: ", "))")

        let text = "Sure thing, here's the quick answer."
        for pass in ["cold", "warm"] {
            let start = CFAbsoluteTimeGetCurrent()
            var firstChunkMs = -1
            var bytes = 0
            var rates: Set<Double> = []
            var timings: [CharTiming] = []
            do {
                for try await chunk in provider.synthesize(text, voiceID: provider.defaultVoiceID, modelID: "system", speed: 1, key: nil) {
                    if firstChunkMs < 0, !chunk.pcm.isEmpty { firstChunkMs = ms(start) }
                    bytes += chunk.pcm.count
                    rates.insert(chunk.sampleRate)
                    timings += chunk.timings
                }
            } catch {
                ok = SelfTest.check("audio.voice.synthesize.\(pass)", false, "\(error)") && ok
                continue
            }
            let rate = rates.first ?? 0
            let duration = rate > 0 ? Double(bytes / 2) / rate : 0
            let monotonic = zip(timings, timings.dropFirst()).allSatisfy { $0.start <= $1.start } && timings.allSatisfy { $0.end >= $0.start }
            let covers = String(timings.map(\.character)) == text
            let inRange = (timings.last?.end ?? 0) <= duration + 0.05
            ok = SelfTest.check("audio.voice.synthesize.\(pass)",
                                bytes > 0 && bytes % 2 == 0 && rates.count == 1 && rate > 0 && monotonic && covers && inRange,
                                "first chunk \(firstChunkMs) ms, \(bytes) bytes @ \(Int(rate)) Hz (\(String(format: "%.2f", duration)) s), \(timings.count)/\(text.count) char timings, monotonic \(monotonic)") && ok
        }
        return ok
    }

    // MARK: Player

    private static func player() async -> Bool {
        let player = SpeechPlayer.shared
        let voice = AppleVoiceProvider()
        let previousVolume = player.volume
        player.volume = 0.1
        defer { player.volume = previousVolume }

        let texts = [1: "First sentence plays now.", 2: "Then the second one."]
        var finished: [Int] = []
        var progress: [Int: Int] = [:]
        var progressCalls = 0
        player.onProgress = { id, chars in
            progress[id] = max(progress[id] ?? 0, chars)
            progressCalls += 1
        }
        player.onFinished = { finished.append($0) }
        var startedAt: [Int: Int] = [:]

        let warm = CFAbsoluteTimeGetCurrent()
        player.warmUp()
        let warmCallMs = ms(warm)
        while !player.isOutputReady, CFAbsoluteTimeGetCurrent() - warm < 3 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        print("      player.warmUp() returned in \(warmCallMs) ms; output open after \(ms(warm)) ms (off the main thread)")
        let start = CFAbsoluteTimeGetCurrent()
        player.onStarted = { startedAt[$0] = ms(start) }
        for id in [1, 2] {
            player.play(id: id, text: texts[id]!, audio: voice.synthesize(texts[id]!, voiceID: voice.defaultVoiceID, modelID: "system", speed: 1, key: nil))
        }
        let playing = player.isPlaying
        var maxLevel: Float = 0
        let levelWatch = Task {
            while !Task.isCancelled {
                maxLevel = max(maxLevel, player.outputLevel)
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        let done = await AudioAsync.withTimeout(seconds: 15) { await player.waitUntilIdle() }
        levelWatch.cancel()
        let elapsed = ms(start)

        var ok = SelfTest.check("audio.player.order", done && finished == [1, 2] && playing && startedAt.count == 2,
                                "finished \(finished) in \(elapsed) ms, \(progressCalls) progress callbacks, heard from \(startedAt.sorted { $0.key < $1.key }.map { "\($0.value) ms" }.joined(separator: " / "))")
        ok = SelfTest.check("audio.player.start-delay", player.lastStartDelay < 0.03,
                            "first chunk → rendered in \(Int(player.lastStartDelay * 1000)) ms; output device adds \(Int(player.outputLatency * 1000)) ms (compensated in progress)") && ok
        ok = SelfTest.check("audio.player.progress",
                            progress[1] == texts[1]!.count && progress[2] == texts[2]!.count,
                            "reached \(progress[1] ?? 0)/\(texts[1]!.count) and \(progress[2] ?? 0)/\(texts[2]!.count) chars") && ok
        ok = SelfTest.check("audio.player.level", maxLevel > 0.05, "peak output level \(String(format: "%.2f", maxLevel))") && ok
        ok = SelfTest.check("audio.player.idle", !player.isPlaying, "isPlaying false after waitUntilIdle") && ok

        // stop() mid-utterance: returns fast, nothing fires afterwards.
        finished = []
        var callbacksAfterStop = 0
        var stopped = false
        player.onProgress = { _, _ in if stopped { callbacksAfterStop += 1 } }
        player.onFinished = { _ in if stopped { callbacksAfterStop += 1 } }
        let long = "This one is long enough that it will still be talking when we cut it off."
        player.play(id: 3, text: long, audio: voice.synthesize(long, voiceID: voice.defaultVoiceID, modelID: "system", speed: 1, key: nil))
        player.play(id: 4, text: "Never heard.", audio: voice.synthesize("Never heard.", voiceID: voice.defaultVoiceID, modelID: "system", speed: 1, key: nil))
        try? await Task.sleep(nanoseconds: 700_000_000)
        let stopAt = CFAbsoluteTimeGetCurrent()
        player.stop()
        stopped = true
        let stopMs = ms(stopAt)
        await player.waitUntilIdle()
        try? await Task.sleep(nanoseconds: 500_000_000)
        ok = SelfTest.check("audio.player.stop", stopMs < 20 && callbacksAfterStop == 0 && !player.isPlaying,
                            "stop() took \(stopMs) ms, \(callbacksAfterStop) callbacks after stop") && ok

        // Mixed sources: a 24 kHz provider without timings (ElevenLabs-like), a stream that throws and
        // an empty one must all finish in order without hanging the queue.
        finished = []
        progress = [:]
        player.onProgress = { id, chars in progress[id] = max(progress[id] ?? 0, chars) }
        player.onFinished = { finished.append($0) }
        let toneText = "A tone with no timings."
        player.play(id: 5, text: toneText, audio: tone(sampleRate: 24_000, seconds: 0.6, chunks: 4))
        player.play(id: 6, text: "This stream fails.", audio: AsyncThrowingStream { $0.finish(throwing: ProviderError.network("test")) })
        player.play(id: 7, text: "Empty.", audio: AsyncThrowingStream { $0.finish() })
        player.play(id: 8, text: "Back to Samantha.", audio: voice.synthesize("Back to Samantha.", voiceID: voice.defaultVoiceID, modelID: "system", speed: 1.3, key: nil))
        let mixedDone = await AudioAsync.withTimeout(seconds: 10) { await player.waitUntilIdle() }
        ok = SelfTest.check("audio.player.mixed", mixedDone && finished == [5, 6, 7, 8] && progress[5] == toneText.count && progress[8] == 17,
                            "finished \(finished); 24 kHz untimed progress \(progress[5] ?? 0)/\(toneText.count)") && ok

        player.onProgress = nil
        player.onFinished = nil
        player.onStarted = nil
        return ok
    }

    /// A quiet sine wave as s16le chunks, like a cloud TTS stream.
    private static func tone(sampleRate: Double, seconds: Double, chunks: Int) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { continuation in
            Task {
                let total = Int(sampleRate * seconds)
                let per = total / chunks
                for c in 0..<chunks {
                    var samples = [Int16](repeating: 0, count: per)
                    for i in 0..<per {
                        let t = Double(c * per + i) / sampleRate
                        samples[i] = Int16(sin(2 * .pi * 440 * t) * 6000)
                    }
                    continuation.yield(TTSChunk(pcm: samples.withUnsafeBufferPointer { Data(buffer: $0) }, sampleRate: sampleRate))
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                continuation.finish()
            }
        }
    }

    // MARK: Text insertion

    private static func textInserter() {
        print("INFO  audio.textinserter  — Accessibility trusted: \(TextInserter.isTrusted) (not typing into other apps during tests)")
    }
}
