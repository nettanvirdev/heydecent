import CoreGraphics
import Foundation
import ImageIO

/// `-selftest providers`: Keychain, parsers, the Anthropic and ElevenLabs clients against the
/// in-process mock, a free real-network check against api.anthropic.com, and (only when
/// HD_TEST_ELEVENLABS_KEY is set) a short live ElevenLabs run.
enum ProviderSelfTest {
    static func run() async -> Bool {
        var ok = true
        ok = keyStore() && ok
        ok = sseParser() && ok
        ok = jsonSplitter() && ok
        ok = chunkDecoder() && ok
        ok = await anthropicMock() && ok
        ok = await anthropicRequestShapes() && ok
        ok = await anthropicReal() && ok
        ok = await elevenLabsMock() && ok
        ok = await elevenLabsReal() && ok
        return ok
    }

    @discardableResult
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") -> Bool { SelfTest.check(name, ok, detail) }

    // MARK: Keychain

    static func keyStore() -> Bool {
        let service = "com.heydecent.selftest.\(UUID().uuidString)"
        let store = KeyStore(service: service)
        let id = ProviderID.anthropic
        var ok = true
        defer { try? store.remove(id); try? KeyStore(service: service).remove(.elevenLabs) }
        do {
            try store.save("  sk-ant-selftest-first-1234 \n", for: id)
            ok = check("keystore: save + read back (trimmed)", store.key(for: id) == "sk-ant-selftest-first-1234") && ok
            ok = check("keystore: hasKey", store.hasKey(id)) && ok
            ok = check("keystore: hint is last 4", store.hints[id] == "1234", "hint=\(store.hints[id] ?? "nil")") && ok
            try store.save("sk-ant-selftest-second-9876", for: id)
            ok = check("keystore: update", store.key(for: id) == "sk-ant-selftest-second-9876" && store.hints[id] == "9876") && ok
            let fresh = KeyStore(service: service)
            ok = check("keystore: persists across instances", fresh.hasKey(id) && fresh.key(for: id) == "sk-ant-selftest-second-9876") && ok
            fresh.loadHints()
            ok = check("keystore: hints load in a new instance", fresh.hints[id] == "9876") && ok
            ok = check("keystore: other providers unaffected", !fresh.hasKey(.elevenLabs) && fresh.key(for: .elevenLabs) == nil) && ok
            try store.remove(id)
            let after = KeyStore(service: service)
            ok = check("keystore: remove", !store.hasKey(id) && store.key(for: id) == nil && !after.hasKey(id) && after.key(for: id) == nil) && ok
            do { try store.save("   ", for: id); ok = check("keystore: rejects empty key", false) && ok }
            catch { ok = check("keystore: rejects empty key", true) && ok }
        } catch {
            ok = check("keystore: no Keychain errors", false, error.localizedDescription) && ok
        }
        return ok
    }

    // MARK: Parsers

    static func sseParser() -> Bool {
        let stream = "\u{FEFF}: hello comment\r\nevent: message_start\r\ndata: {\"type\":\"message_start\"}\r\n\r\n"
            + "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"h\u{E9}llo \u{1F600}\"}}\n\n"
            + "data: line one\ndata: line two\n\n"
            + "event: ping\rdata: {}\r\r"
            + "event: message_stop\ndata: {\"type\":\"message_stop\"}" // no trailing blank line
        let bytes = Array(stream.utf8)
        let expected: [SSEEvent] = [
            SSEEvent(event: "message_start", data: "{\"type\":\"message_start\"}"),
            SSEEvent(event: "content_block_delta", data: "{\"type\":\"content_block_delta\",\"delta\":{\"text\":\"h\u{E9}llo \u{1F600}\"}}"),
            SSEEvent(event: nil, data: "line one\nline two"),
            SSEEvent(event: "ping", data: "{}"),
            SSEEvent(event: "message_stop", data: "{\"type\":\"message_stop\"}"),
        ]
        var allOK = true
        // Every split size from 1 byte up, plus a deterministic ragged split.
        var splits: [[Int]] = (1...9).map { [$0] }
        splits.append([3, 1, 7, 2, 11, 1, 1, 5])
        for pattern in splits {
            var parser = SSEParser()
            var got: [SSEEvent] = []
            var i = 0, p = 0
            while i < bytes.count {
                let n = pattern[p % pattern.count]
                got += parser.push(bytes[i..<min(i + n, bytes.count)])
                i += n; p += 1
            }
            if let last = parser.finish() { got.append(last) }
            if got != expected { allOK = false; print("      split \(pattern): got \(got)") }
        }
        return check("sse parser: events survive arbitrary byte splits (LF/CRLF/CR, BOM, comments, multi-line, UTF-8)", allOK)
    }

    static func jsonSplitter() -> Bool {
        let a = #"{"audio_base64":"QUJD","alignment":{"characters":["{","}","\"","]"],"x":[1,2]}}"#
        let b = #"{"text":"braces } { inside \\\"quoted\\\" strings","n":null}"#
        let c = #"{"empty":{},"list":[{"a":1},{"b":[2,3]}]}"#
        let framings: [(String, String)] = [
            ("newline-delimited", a + "\n" + b + "\n\n" + c + "\n"),
            ("concatenated", a + b + c),
            ("array-wrapped", "[" + a + ",\n" + b + "," + c + "]"),
            ("CRLF + keep-alives", "\r\n" + a + "\r\n\r\n" + b + "\r\n" + c),
        ]
        var ok = true
        for (name, text) in framings {
            var splitter = JSONObjectSplitter()
            var objects: [Data] = []
            for (i, byte) in text.utf8.enumerated() {
                if let d = splitter.push(byte) { objects.append(d) }
                _ = i
            }
            let strings = objects.map { String(decoding: $0, as: UTF8.self) }
            let parsed = objects.compactMap(HTTP.json)
            ok = check("json splitter: \(name)", strings == [a, b, c] && parsed.count == 3 && !splitter.hasPartialObject,
                       strings == [a, b, c] ? "" : "got \(strings)") && ok
        }
        var partial = JSONObjectSplitter()
        _ = partial.push(Array(#"{"a":"}"#.utf8))
        ok = check("json splitter: reports a cut-off object", partial.hasPartialObject) && ok
        return ok
    }

    static func chunkDecoder() -> Bool {
        func chunk(_ bytes: [UInt8], _ chars: String?, _ starts: [Double], _ ends: [Double]) -> [String: Any] {
            var o: [String: Any] = ["audio_base64": Data(bytes).base64EncodedString()]
            if let chars {
                o["alignment"] = ["characters": chars.map(String.init), "character_start_times_seconds": starts, "character_end_times_seconds": ends]
            } else {
                o["alignment"] = NSNull()
            }
            return o
        }
        var ok = true
        // Odd byte carry: 3 + 3 + 2 bytes → 2, 4, 2 bytes out.
        var d = ElevenLabsProvider.ChunkDecoder(sampleRate: 24_000)
        let c1 = d.decode(chunk([1, 2, 3], nil, [], []))
        let c2 = d.decode(chunk([4, 5, 6], nil, [], []))
        let c3 = d.decode(chunk([7, 8], nil, [], []))
        let joined = (c1?.pcm ?? Data()) + (c2?.pcm ?? Data()) + (c3?.pcm ?? Data())
        ok = check("chunk decoder: carries odd bytes so samples never split",
                   c1?.pcm.count == 2 && c2?.pcm.count == 4 && c3?.pcm.count == 2 && Array(joined) == [1, 2, 3, 4, 5, 6, 7, 8]) && ok

        // 0.25 s of audio per chunk = 12000 bytes.
        let quarter = [UInt8](repeating: 0, count: 12_000)
        var cumulative = ElevenLabsProvider.ChunkDecoder(sampleRate: 24_000)
        let a1 = cumulative.decode(chunk(quarter, "hi", [0.0, 0.1], [0.1, 0.2]))!
        let a2 = cumulative.decode(chunk(quarter, " yo", [0.25, 0.3, 0.4], [0.3, 0.4, 0.45]))!
        ok = check("chunk decoder: cumulative alignment kept as-is",
                   cumulative.relativeTimings == false && a1.timings.map(\.start) == [0, 0.1] && a2.timings.map(\.start) == [0.25, 0.3, 0.4]) && ok

        var relative = ElevenLabsProvider.ChunkDecoder(sampleRate: 24_000)
        _ = relative.decode(chunk(quarter, "hi", [0.0, 0.1], [0.1, 0.2]))
        let r2 = relative.decode(chunk(quarter, " yo", [0.0, 0.05, 0.15], [0.05, 0.15, 0.2]))!
        ok = check("chunk decoder: per-chunk alignment offset to the utterance",
                   relative.relativeTimings == true && r2.timings.map(\.start) == [0.25, 0.3, 0.4], "\(r2.timings.map(\.start))") && ok
        return ok
    }

    // MARK: Anthropic vs mock

    struct LLMRun {
        var text = ""
        var events: [LLMEvent] = []
        var error: ProviderError?
        var firstTextMs: Double?
        var refused: Bool { events.contains { if case .refusal = $0 { true } else { false } } }
        var done: (String?, Int?, Int?)? {
            for e in events { if case .done(let s, let i, let o) = e { return (s, i, o) } }
            return nil
        }
    }

    static func collect(_ stream: AsyncThrowingStream<LLMEvent, Error>) async -> LLMRun {
        var run = LLMRun()
        let start = Date()
        do {
            for try await e in stream {
                run.events.append(e)
                if case .text(let t) = e {
                    if run.firstTextMs == nil { run.firstTextMs = Date().timeIntervalSince(start) * 1000 }
                    run.text += t
                }
            }
        } catch {
            run.error = HTTP.providerError(error)
        }
        return run
    }

    static func request(_ text: String, model: String = "claude-haiku-5-5", image: Data? = nil, maxTokens: Int = 1024) -> LLMRequest {
        var parts: [LLMPart] = []
        if let image { parts.append(.image(image, mediaType: "image/png")) }
        parts.append(.text(text))
        return LLMRequest(model: model, system: "You are HeyDecent, a tiny buddy in the notch. Speak briefly.",
                          messages: [.user("hi"), .assistant("hey!"), LLMMessage(role: .user, parts: parts)], maxTokens: maxTokens)
    }

    static func anthropicMock() async -> Bool {
        let p = AnthropicProvider()
        var ok = true

        let plain = await collect(p.stream(request("what's the capital of france?"), key: nil))
        let expected = MockAnthropic.replyText(for: "what's the capital of france?", imageSize: nil)
        ok = check("anthropic mock: stream assembles the full reply", plain.error == nil && plain.text == expected,
                   plain.error.map { "\($0)" } ?? "first text after \(Int(plain.firstTextMs ?? -1)) ms") && ok
        if let done = plain.done {
            ok = check("anthropic mock: .done with stop reason + usage", done.0 == "end_turn" && (done.1 ?? 0) > 0 && (done.2 ?? 0) > 0,
                       "stop=\(done.0 ?? "nil") in=\(done.1 ?? -1) out=\(done.2 ?? -1)") && ok
        } else {
            ok = check("anthropic mock: .done with stop reason + usage", false, "no .done") && ok
        }
        ok = check("anthropic mock: realistic pacing (first text ≥ 300 ms)", (plain.firstTextMs ?? 0) >= 300) && ok

        let png = makePNG(width: 1512, height: 982)
        let point = await collect(p.stream(request("where is the apple menu?", image: png), key: nil))
        ok = check("anthropic mock: point tag passes through unmodified",
                   point.text.contains("[[point:24,17,30|apple menu]]") && point.text.hasPrefix("found something!"), point.text) && ok

        let circled = await collect(p.stream(request("what's this circled thing?", image: png), key: nil))
        ok = check("anthropic mock: circled reply", circled.text.hasPrefix("ooh, that circled bit?")) && ok
        let hello = await collect(p.stream(request("hello! my name is sam"), key: nil))
        ok = check("anthropic mock: greeting reply", hello.text.hasPrefix("hey, nice to meet you!")) && ok

        let bad = await collect(AnthropicProvider.stream(request("hi"), key: "bad-key", session: MockAPI.session))
        ok = check("anthropic mock: bad key → .unauthorized", bad.error == .unauthorized, "\(String(describing: bad.error))") && ok

        MockAPI.clearCaptured()
        let overloaded = await collect(p.stream(request("tell me a joke mock:overloaded"), key: nil))
        let attempts = MockAPI.captured(path: "/v1/messages").count
        ok = check("anthropic mock: 529 overloaded retried once, then succeeds", overloaded.error == nil && !overloaded.text.isEmpty && attempts == 2,
                   "attempts=\(attempts) error=\(String(describing: overloaded.error))") && ok

        let limited = await collect(p.stream(request("mock:ratelimit"), key: nil))
        ok = check("anthropic mock: 429 → .rateLimited", limited.error == .rateLimited, "\(String(describing: limited.error))") && ok

        let refused = await collect(p.stream(request("mock:refuse"), key: nil))
        ok = check("anthropic mock: refusal → .refusal + .done(refusal)", refused.refused && refused.done?.0 == "refusal" && refused.text.isEmpty) && ok

        let midError = await collect(p.stream(request("tell me something mock:error"), key: nil))
        ok = check("anthropic mock: mid-stream error event → .overloaded (no retry after text)",
                   midError.error == .overloaded && !midError.text.isEmpty, "\(String(describing: midError.error)) text=\(midError.text.count)") && ok

        let short = await collect(p.stream(request("what's the capital of france?", maxTokens: 5), key: nil))
        ok = check("anthropic mock: max_tokens stop", short.done?.0 == "max_tokens" && short.text.count < expected.count) && ok

        let unknown = await collect(p.stream(request("hi", model: "claude-nope-1"), key: nil))
        if case .badRequest(let m)? = unknown.error {
            ok = check("anthropic mock: unknown model → .badRequest", m.contains("claude-nope-1"), m) && ok
        } else {
            ok = check("anthropic mock: unknown model → .badRequest", false, "\(String(describing: unknown.error))") && ok
        }

        // Cancellation: drop the consumer while the mock is still "thinking".
        let cancelledBefore = MockAPI.cancelledLoads
        let slowStart = Date()
        let consumer = Task { await collect(p.stream(request("mock:slow hello"), key: nil)) }
        try? await Task.sleep(for: .milliseconds(300))
        consumer.cancel()
        let cancelled = await consumer.value
        let cancelMs = Date().timeIntervalSince(slowStart) * 1000
        try? await Task.sleep(for: .milliseconds(100))
        let networkCancelled = MockAPI.cancelledLoads > cancelledBefore
        ok = check("anthropic mock: cancellation stops promptly and cancels the request", cancelled.text.isEmpty && cancelled.done == nil
                   && cancelMs < 900 && networkCancelled, "\(Int(cancelMs)) ms, network cancelled=\(networkCancelled)") && ok

        // Breaking out of the loop early (onTermination) must not hang or leak.
        let breakStart = Date()
        var firstPiece = ""
        do {
            for try await e in p.stream(request("what's the capital of france?"), key: nil) {
                if case .text(let t) = e { firstPiece = t; break }
            }
        } catch {}
        ok = check("anthropic mock: consumer can stop after the first piece", !firstPiece.isEmpty && Date().timeIntervalSince(breakStart) < 1.5) && ok

        MockAPI.clearCaptured()
        p.preconnect(key: nil)
        ElevenLabsProvider().preconnect(key: nil)
        try? await Task.sleep(for: .milliseconds(50))
        ok = check("preconnect: no-op when mocked", MockAPI.captured().isEmpty) && ok

        ok = check("anthropic mock: validate good key", await AnthropicProvider.validate(key: "sk-ant-mock", session: MockAPI.session) == .valid) && ok
        let badCheck = await AnthropicProvider.validate(key: "bad-key", session: MockAPI.session)
        ok = check("anthropic mock: validate bad key", badCheck == .invalid("Anthropic rejected that key."), "\(badCheck)") && ok
        return ok
    }

    /// The exact request JSON per model, captured by the mock (which also enforces the API's rules).
    static func anthropicRequestShapes() async -> Bool {
        let p = AnthropicProvider()
        var ok = true
        for model in p.models {
            MockAPI.clearCaptured()
            let run = await collect(p.stream(request("hello", model: model.id, image: makePNG(width: 64, height: 40)), key: nil))
            guard let captured = MockAPI.captured(path: "/v1/messages").last, let body = captured.json else {
                ok = check("anthropic request: \(model.id)", false, "nothing captured") && ok
                continue
            }
            let thinking = body["thinking"] as? [String: Any]
            let effort = (body["output_config"] as? [String: Any])?["effort"] as? String
            let fallbacks = body["fallbacks"] as? String
            let beta = captured.headers["anthropic-beta"]
            var shapeOK: Bool
            switch model.id {
            case "claude-haiku-5-5":
                shapeOK = thinking?["type"] as? String == "disabled" && thinking?.count == 1 && fallbacks == nil && body["fallbacks"] == nil && beta == nil
            case "claude-sonnet-5-5":
                shapeOK = thinking?["type"] as? String == "between_tools" && thinking?.count == 1
                    && fallbacks == "default" && beta == "server-side-fallback-2026-07-01"
            default:
                shapeOK = body["thinking"] == nil && fallbacks == "default" && beta == "server-side-fallback-2026-07-01"
            }
            let system = (body["system"] as? [[String: Any]])?.first
            let messages = body["messages"] as? [[String: Any]] ?? []
            let lastContent = messages.last?["content"] as? [[String: Any]] ?? []
            let image = lastContent.first { $0["type"] as? String == "image" }
            let source = image?["source"] as? [String: Any]
            let common = effort == "low" && body["stream"] as? Bool == true && body["max_tokens"] as? Int == 1024
                && body["temperature"] == nil && body["top_p"] == nil && body["top_k"] == nil
                && (system?["cache_control"] as? [String: Any])?["type"] as? String == "ephemeral"
                && captured.headers["anthropic-version"] == "2023-06-01" && captured.headers["x-api-key"] == "mock-key"
                && captured.headers["content-type"] == "application/json"
                && messages.last?["role"] as? String == "user" && messages.count == 3
                && source?["type"] as? String == "base64" && source?["media_type"] as? String == "image/png" && (source?["data"] as? String)?.isEmpty == false
            shapeOK = shapeOK && common && run.error == nil
            ok = check("anthropic request: \(model.id) thinking/effort/fallbacks/beta", shapeOK,
                       "thinking=\(thinking.map { "\($0)" } ?? "omitted") effort=\(effort ?? "nil") fallbacks=\(fallbacks ?? "none") beta=\(beta ?? "none")"
                       + (run.error.map { " error=\($0)" } ?? "")) && ok
        }
        return ok
    }

    static func anthropicReal() async -> Bool {
        let check1 = await AnthropicProvider().validate(key: "sk-ant-invalid-selftest")
        if case .unreachable(let m) = check1 {
            print("SKIP  anthropic real: offline (\(m))")
            return true
        }
        var ok = check("anthropic real: invalid key → .invalid (URL + headers reach the real API)",
                       check1 == .invalid("Anthropic rejected that key."), "\(check1)")
        let run = await collect(AnthropicProvider().stream(request("hi"), key: "sk-ant-invalid-selftest"))
        ok = check("anthropic real: streaming with an invalid key → .unauthorized", run.error == .unauthorized, "\(String(describing: run.error))") && ok
        return ok
    }

    // MARK: ElevenLabs

    struct TTSRun {
        var chunks: [TTSChunk] = []
        var error: ProviderError?
        var firstChunkMs: Double?
        var pcm: Data { chunks.reduce(into: Data()) { $0 += $1.pcm } }
        var timings: [CharTiming] { chunks.flatMap(\.timings) }
        var audioSeconds: Double { Double(pcm.count / 2) / 24_000 }
    }

    static func collect(_ stream: AsyncThrowingStream<TTSChunk, Error>) async -> TTSRun {
        var run = TTSRun()
        let start = Date()
        do {
            for try await c in stream {
                if run.firstChunkMs == nil { run.firstChunkMs = Date().timeIntervalSince(start) * 1000 }
                run.chunks.append(c)
            }
        } catch {
            run.error = HTTP.providerError(error)
        }
        return run
    }

    static func timingsOK(_ run: TTSRun, text: String) -> (Bool, String) {
        let t = run.timings
        let monotonic = zip(t, t.dropFirst()).allSatisfy { $0.start <= $1.start } && t.allSatisfy { $0.end >= $0.start && $0.start >= 0 }
        let covers = String(t.map(\.character)) == text
        let inAudio = (t.last?.end ?? 0) <= run.audioSeconds + 0.15
        return (monotonic && covers && inAudio,
                "monotonic=\(monotonic) covers=\(covers) lastEnd=\(String(format: "%.2f", t.last?.end ?? 0))s audio=\(String(format: "%.2f", run.audioSeconds))s")
    }

    static func elevenLabsMock() async -> Bool {
        let p = ElevenLabsProvider()
        var ok = true
        let text = "Hey there! I'm your little buddy, up in the notch."
        MockAPI.clearCaptured()
        let run = await collect(p.synthesize(text, voiceID: p.defaultVoiceID, modelID: p.defaultModelID, speed: 1.0, key: nil))
        let evenChunks = run.chunks.allSatisfy { $0.pcm.count % 2 == 0 && $0.sampleRate == 24_000 }
        ok = check("elevenlabs mock: synthesize streams 24 kHz s16 PCM in chunks", run.error == nil && run.chunks.count > 1 && evenChunks && run.audioSeconds > 1,
                   "\(run.chunks.count) chunks, \(String(format: "%.2f", run.audioSeconds)) s, first chunk after \(Int(run.firstChunkMs ?? -1)) ms"
                   + (run.error.map { ", error=\($0)" } ?? "")) && ok
        let (tOK, tDetail) = timingsOK(run, text: text)
        ok = check("elevenlabs mock: monotonic timings cover the text", tOK, tDetail) && ok
        let peak = stride(from: 0, to: run.pcm.count - 1, by: 2).reduce(0) { m, i in
            max(m, abs(Int(Int16(bitPattern: UInt16(run.pcm[i]) | UInt16(run.pcm[i + 1]) << 8))))
        }
        ok = check("elevenlabs mock: audio is not silent", peak > 1_000, "peak=\(peak)") && ok

        let body = MockAPI.captured(path: "/stream/with-timestamps").last
        let url = body?.url.absoluteString ?? ""
        ok = check("elevenlabs request: URL, header, body", url.hasSuffix("/v1/text-to-speech/\(p.defaultVoiceID)/stream/with-timestamps?output_format=pcm_24000")
                   && body?.headers["xi-api-key"] == "mock-key" && body?.json?["model_id"] as? String == p.defaultModelID
                   && body?.json?["text"] as? String == text, url) && ok

        MockAPI.clearCaptured()
        let fast = await collect(p.synthesize("Quick one.", voiceID: "nPczCjzI2devNBz1zQrb", modelID: "eleven_flash_v2_5", speed: 1.5, key: nil))
        let sentSpeed = ((MockAPI.captured(path: "/stream/with-timestamps").last?.json?["voice_settings"] as? [String: Any])?["speed"] as? NSNumber)?.doubleValue
        ok = check("elevenlabs request: speed clamped to 0.7…1.2", fast.error == nil && sentSpeed == 1.2, "sent \(sentSpeed ?? -1)") && ok

        let bad = await collect(ElevenLabsProvider.synthesize("hi", voiceID: p.defaultVoiceID, modelID: p.defaultModelID, speed: 1, key: "bad-key", session: MockAPI.session))
        ok = check("elevenlabs mock: bad key → .unauthorized", bad.error == .unauthorized, "\(String(describing: bad.error))") && ok
        let quota = await collect(ElevenLabsProvider.synthesize("hi", voiceID: p.defaultVoiceID, modelID: p.defaultModelID, speed: 1, key: "quota-key", session: MockAPI.session))
        if case .unavailable? = quota.error { ok = check("elevenlabs mock: out of credits → .unavailable", true) && ok }
        else { ok = check("elevenlabs mock: out of credits → .unavailable", false, "\(String(describing: quota.error))") && ok }
        let unknownVoice = await collect(p.synthesize("hi", voiceID: "nope", modelID: p.defaultModelID, speed: 1, key: nil))
        if case .badRequest? = unknownVoice.error { ok = check("elevenlabs mock: unknown voice → .badRequest", true) && ok }
        else { ok = check("elevenlabs mock: unknown voice → .badRequest", false, "\(String(describing: unknownVoice.error))") && ok }

        let restrictedSynth = await collect(ElevenLabsProvider.synthesize("Hi.", voiceID: p.defaultVoiceID, modelID: p.defaultModelID, speed: 1, key: "restricted-key", session: MockAPI.session))
        ok = check("elevenlabs mock: TTS-only key can still speak", restrictedSynth.error == nil && !restrictedSynth.pcm.isEmpty) && ok

        let v1 = await ElevenLabsProvider.validate(key: "sk_mock", session: MockAPI.session)
        let v2 = await ElevenLabsProvider.validate(key: "bad-key", session: MockAPI.session)
        let v3 = await ElevenLabsProvider.validate(key: "restricted-key", session: MockAPI.session)
        ok = check("elevenlabs mock: validate valid / bad / restricted",
                   v1 == .valid && v2 == .invalid("ElevenLabs rejected that key.") && v3 == .validRestricted("Text to speech only"), "\(v1) / \(v2) / \(v3)") && ok

        let voices = await ElevenLabsProvider.voices(key: "sk_mock", session: MockAPI.session)
        ok = check("elevenlabs mock: voices = free American premade only (no clones), built-ins first",
                   voices.count == 10 && voices.map(\.id) == ElevenLabsProvider.freeDefaults.map(\.id) && !voices.contains { $0.name == "My Voice" }
                   && !voices.contains { $0.name.hasPrefix("George") }, "\(voices.count) voices") && ok
        let fallback = await ElevenLabsProvider.voices(key: "restricted-key", session: MockAPI.session)
        ok = check("elevenlabs mock: voices fall back to built-ins on error", fallback.map(\.id) == ElevenLabsProvider.freeDefaults.map(\.id)) && ok
        ok = check("elevenlabs: voices(key: nil) = built-ins", await p.voices(key: nil).map(\.id) == p.builtInVoices.map(\.id)) && ok

        // Cancel mid-stream.
        let cancelledBefore = MockAPI.cancelledLoads
        let start = Date()
        var got = 0
        do {
            for try await _ in p.synthesize("This sentence is long enough to need several chunks of audio to say.", voiceID: p.defaultVoiceID,
                                            modelID: p.defaultModelID, speed: 1, key: nil) {
                got += 1
                if got == 2 { break }
            }
        } catch {}
        try? await Task.sleep(for: .milliseconds(100))
        ok = check("elevenlabs mock: consumer can stop mid-stream (request cancelled)",
                   got == 2 && Date().timeIntervalSince(start) < 5 && MockAPI.cancelledLoads > cancelledBefore) && ok
        return ok
    }

    static func elevenLabsReal() async -> Bool {
        guard let key = ProcessInfo.processInfo.environment["HD_TEST_ELEVENLABS_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            print("SKIP  elevenlabs real: HD_TEST_ELEVENLABS_KEY not set")
            return true
        }
        let p = ElevenLabsProvider()
        var ok = true
        let validity = await p.validate(key: key)
        if case .unreachable(let m) = validity {
            print("SKIP  elevenlabs real: offline (\(m))")
            return true
        }
        ok = check("elevenlabs real: key validates as usable", validity.isUsable, "\(validity)") && ok
        let wrong = await p.validate(key: "sk_" + String(repeating: "0", count: 45) + "bad")
        ok = check("elevenlabs real: a wrong key → .invalid", wrong == .invalid("ElevenLabs rejected that key."), "\(wrong)") && ok

        let voices = await p.voices(key: key)
        ok = check("elevenlabs real: voices(key:) returns American voices",
                   !voices.isEmpty && voices.contains { $0.id == p.defaultVoiceID }, "\(voices.count) voices: \(voices.prefix(4).map(\.name).joined(separator: ", "))…") && ok

        let text = "Hi! I'm your little buddy up in the notch."
        let run = await collect(p.synthesize(text, voiceID: p.defaultVoiceID, modelID: "eleven_flash_v2", speed: 1.0, key: key))
        if let error = run.error {
            // The API reached and answered; account-level blocks (credits, free tier disabled) aren't code bugs.
            if case .unavailable(let m) = error {
                print("SKIP  elevenlabs real: synthesis blocked for this account — \(m)")
                return ok
            }
            return check("elevenlabs real: synthesize", false, "\(error)") && ok
        }
        let firstMs = Int(run.firstChunkMs ?? -1)
        print("INFO  elevenlabs real: time to first chunk \(firstMs) ms, \(run.chunks.count) chunks, \(String(format: "%.2f", run.audioSeconds)) s audio")
        ok = check("elevenlabs real: synthesize returns PCM", run.pcm.count > 24_000 && run.chunks.allSatisfy { $0.pcm.count % 2 == 0 }) && ok
        let (tOK, tDetail) = timingsOK(run, text: text)
        ok = check("elevenlabs real: monotonic timings cover the text", tOK, tDetail) && ok
        return ok
    }

    // MARK: Helpers

    static func makePNG(width: Int, height: Int) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}
