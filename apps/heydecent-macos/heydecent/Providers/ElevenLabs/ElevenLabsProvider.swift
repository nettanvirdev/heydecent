import Foundation

/// ElevenLabs text to speech, streamed with character timestamps as raw 24 kHz PCM.
/// `key == nil` sends the same requests to the in-process mock (`MockAPI`).
nonisolated struct ElevenLabsProvider: TTSProvider, Preconnectable {
    static let baseURL = URL(string: "https://api.elevenlabs.io")!
    static let sampleRate = 24_000
    static let mockKey = "mock-key"
    /// ElevenLabs accepts voice_settings.speed in 0.7…1.2 (our app range is 0.5…1.5, so we clamp).
    static let speedRange: ClosedRange<Double> = 0.7...1.2

    var info: ProviderInfo {
        ProviderInfo(id: .elevenLabs, name: "ElevenLabs", role: .voice, blurb: "Natural voices, streamed as they're written.", needsKey: true,
                     keyPlaceholder: "sk_…", keyURL: URL(string: "https://elevenlabs.io/app/settings/api-keys"), host: "api.elevenlabs.io")
    }

    var models: [TTSModel] {
        [
            // v4 Turbo measured as fast as Flash (≈250 ms to first sound, warm) and sounds more natural.
            TTSModel(id: "eleven_v4_turbo", name: "v4 Turbo", detail: "Most natural. Fast."),
            TTSModel(id: "eleven_flash_v2", name: "Flash v2", detail: "English only. Fast."),
            TTSModel(id: "eleven_flash_v2_5", name: "Flash v2.5", detail: "32 languages. Fast."),
        ]
    }
    var defaultModelID: String { "eleven_v4_turbo" }

    /// The team's voices (paid plan, so any voice works). More can be added by ID in Settings → Voice.
    static let builtIn: [TTSVoice] = [
        TTSVoice(id: "yj30vwTGJxSHezdAGsv9", name: "Jessa", detail: "Female"),
        TTSVoice(id: "WtA85syCrJwasGeHGH2p", name: "Ember", detail: "Female"),
        TTSVoice(id: "tQ4MEZFJOzsahSEEZtHK", name: "Ivana", detail: "Female"),
        TTSVoice(id: "cjVigY5qzO86Huf0OWal", name: "Eric", detail: "Male"),
        TTSVoice(id: "bIHbv24MWmeRgasZH58o", name: "Will", detail: "Male"),
    ]
    /// ElevenLabs' free default American voices (used before the paid voices; kept for reference/tests).
    static let freeDefaults: [TTSVoice] = [
        TTSVoice(id: "cgSgspJ2msm6clMCkdW9", name: "Jessica", detail: "Playful, bright, warm"),
        TTSVoice(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", detail: "Reassuring, confident"),
        TTSVoice(id: "FGY2WhTYpPnrIDTdsKH5", name: "Laura", detail: "Quirky, enthusiastic"),
        TTSVoice(id: "hpp4J3VqNfWAUOO0d1Us", name: "Bella", detail: "Bright, professional"),
        TTSVoice(id: "XrExE9yKIg1WjnnlVkGX", name: "Matilda", detail: "Upbeat, knowledgeable"),
        TTSVoice(id: "SAz9YHcvj6GT2YYXdXww", name: "River", detail: "Relaxed, neutral"),
        TTSVoice(id: "bIHbv24MWmeRgasZH58o", name: "Will", detail: "Chill optimist"),
        TTSVoice(id: "iP95p4xoKVk53GoZ742B", name: "Chris", detail: "Charming, down-to-earth"),
        TTSVoice(id: "cjVigY5qzO86Huf0OWal", name: "Eric", detail: "Smooth, trustworthy"),
        TTSVoice(id: "nPczCjzI2devNBz1zQrb", name: "Brian", detail: "Deep, comforting"),
    ]
    var builtInVoices: [TTSVoice] { Self.builtIn }
    var defaultVoiceID: String { "yj30vwTGJxSHezdAGsv9" }

    // MARK: Voices

    /// The voices offered in Settings: the built-ins (the user adds more by ID).
    func voices(key: String?) async -> [TTSVoice] {
        builtInVoices
    }

    /// ElevenLabs' free default ("premade") American voices on an account, or `freeDefaults` on any failure.
    /// Library and cloned voices are left out: free plans can't use them through the API.
    static func voices(key: String, session: URLSession) async -> [TTSVoice] {
        var r = URLRequest(url: URL(string: "https://api.elevenlabs.io/v2/voices?page_size=100")!)
        r.timeoutInterval = 15
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        guard let (data, response) = try? await session.data(for: r),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = HTTP.json(data)?["voices"] as? [[String: Any]]
        else { return freeDefaults }

        var out: [TTSVoice] = []
        for v in list {
            guard let id = v["voice_id"] as? String, let rawName = v["name"] as? String else { continue }
            let labels = v["labels"] as? [String: Any] ?? [:]
            guard (labels["accent"] as? String)?.lowercased().contains("american") == true,
                  (v["category"] as? String ?? "premade") == "premade" else { continue }
            if let known = freeDefaults.first(where: { $0.id == id }) { out.append(known); continue }
            // Premade names look like "Bella - Professional, Bright, Warm".
            let pieces = rawName.components(separatedBy: " - ")
            let name = pieces[0].trimmingCharacters(in: .whitespaces)
            var detail = pieces.count > 1 ? pieces.dropFirst().joined(separator: " - ") : ""
            if detail.isEmpty {
                detail = [labels["descriptive"], labels["use_case"]].compactMap { $0 as? String }
                    .map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")
            }
            if detail.isEmpty { detail = (v["category"] as? String) == "premade" ? "American" : "Your voice" }
            out.append(TTSVoice(id: id, name: name.isEmpty ? rawName : name, detail: detail.prefix(1).uppercased() + detail.dropFirst().lowercased()))
        }
        guard !out.isEmpty else { return freeDefaults }
        // Built-ins first in our order, then the rest as the API listed them.
        let order = Dictionary(uniqueKeysWithValues: freeDefaults.enumerated().map { ($1.id, $0) })
        return out.enumerated().sorted { a, b in
            (order[a.element.id] ?? 1000 + a.offset) < (order[b.element.id] ?? 1000 + b.offset)
        }.map(\.element)
    }

    // MARK: Synthesis

    func synthesize(_ text: String, voiceID: String, modelID: String, speed: Double, key: String?) -> AsyncThrowingStream<TTSChunk, Error> {
        Self.synthesize(text, voiceID: voiceID, modelID: modelID, speed: speed, key: key ?? Self.mockKey, session: HTTP.session(for: key))
    }

    static func urlRequest(text: String, voiceID: String, modelID: String, speed: Double, key: String) -> URLRequest {
        let voice = voiceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? voiceID
        var r = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)/stream/with-timestamps?output_format=pcm_\(sampleRate)")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 30
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue("application/json", forHTTPHeaderField: "accept")
        let clamped = min(max(speed.isFinite ? speed : 1, speedRange.lowerBound), speedRange.upperBound)
        r.httpBody = HTTP.jsonData([
            "text": text,
            "model_id": modelID,
            "voice_settings": ["stability": 0.5, "similarity_boost": 0.75, "speed": (clamped * 100).rounded() / 100],
        ])
        return r
    }

    static func synthesize(_ text: String, voiceID: String, modelID: String, speed: Double, key: String,
                           session: URLSession) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { continuation in
            let request = urlRequest(text: text, voiceID: voiceID, modelID: modelID, speed: speed, key: key)
            let task = Task {
                var yieldedAudio = false
                var attempt = 0
                while true {
                    do {
                        try await runOnce(request, session: session) { chunk in
                            yieldedAudio = true
                            continuation.yield(chunk)
                        }
                        continuation.finish()
                        return
                    } catch {
                        let e = HTTP.providerError(error)
                        if e != .cancelled, attempt == 0, !yieldedAudio, HTTP.isRetryable(e) {
                            attempt += 1
                            try? await Task.sleep(for: .milliseconds(400))
                            if !Task.isCancelled { continue }
                        }
                        continuation.finish(throwing: Task.isCancelled ? ProviderError.cancelled : e)
                        return
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func runOnce(_ request: URLRequest, session: URLSession, emit: (TTSChunk) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.network("No HTTP response.") }
        guard http.statusCode == 200 else {
            throw apiError(status: http.statusCode, body: await HTTP.readBody(bytes))
        }
        var splitter = JSONObjectSplitter()
        var decoder = ChunkDecoder(sampleRate: sampleRate)
        for try await byte in bytes {
            guard let object = splitter.push(byte) else { continue }
            guard let json = HTTP.json(object) else { continue }
            if json["detail"] != nil { throw apiError(status: 500, body: object) }
            if let chunk = decoder.decode(json) { emit(chunk) }
        }
        try Task.checkCancellation()
        if splitter.hasPartialObject { throw ProviderError.network("The audio stream was cut off.") }
    }

    /// Turns the API's JSON chunks into PCM + utterance-relative timings.
    /// - Audio: base64 → s16le mono. A trailing odd byte is carried into the next chunk so a
    ///   sample is never split.
    /// - Timings: the API's times are normally measured from the start of the utterance; if a
    ///   chunk's times restart near zero instead, they are treated as relative to that chunk's
    ///   audio and offset by the audio already received. Output timings are always monotonic.
    nonisolated struct ChunkDecoder {
        let sampleRate: Int
        private var leftover: UInt8?
        private(set) var samplesSoFar = 0
        private var lastStart = 0.0
        private var lastEnd = 0.0
        private var sawAlignment = false
        /// nil until the second aligned chunk tells us which way the API counts.
        private(set) var relativeTimings: Bool?

        init(sampleRate: Int) { self.sampleRate = sampleRate }

        mutating func decode(_ json: [String: Any]) -> TTSChunk? {
            var pcm = Data()
            if let leftover { pcm.append(leftover); self.leftover = nil }
            if let b64 = json["audio_base64"] as? String, let audio = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                pcm.append(audio)
            }
            if pcm.count % 2 == 1 { leftover = pcm.removeLast() }
            let chunkStart = Double(samplesSoFar) / Double(sampleRate)
            samplesSoFar += pcm.count / 2

            var timings: [CharTiming] = []
            let alignment = (json["alignment"] as? [String: Any]) ?? (json["normalized_alignment"] as? [String: Any])
            if let alignment,
               let chars = alignment["characters"] as? [String],
               let starts = (alignment["character_start_times_seconds"] as? [NSNumber])?.map(\.doubleValue),
               let ends = (alignment["character_end_times_seconds"] as? [NSNumber])?.map(\.doubleValue),
               !chars.isEmpty {
                let n = min(chars.count, starts.count, ends.count)
                if n > 0 {
                    if sawAlignment, relativeTimings == nil { relativeTimings = starts[0] + 0.05 < lastEnd }
                    let offset = relativeTimings == true ? chunkStart : 0
                    for i in 0..<n {
                        let start = max(starts[i] + offset, lastStart)
                        let end = max(ends[i] + offset, start)
                        lastStart = start
                        lastEnd = max(lastEnd, end)
                        timings.append(CharTiming(character: chars[i].first ?? " ", start: start, end: end))
                    }
                    sawAlignment = true
                }
            }
            if pcm.isEmpty && timings.isEmpty { return nil }
            return TTSChunk(pcm: pcm, sampleRate: Double(sampleRate), timings: timings)
        }
    }

    // MARK: Errors

    /// ElevenLabs errors look like `{"detail":{"status":…,"code":…,"type":…,"message":…}}`,
    /// `{"detail":"…"}` or (422) `{"detail":[{"loc":…,"msg":…}]}`. Badly formed or unknown keys
    /// come back as 400 `authentication_error` / `invalid_api_key`, not 401.
    static func apiError(status: Int, body: Data) -> ProviderError {
        let d = detail(body)
        let code = d.code
        if code.contains("invalid_api_key") || d.type == "authentication_error" && code != "missing_permissions" {
            return .unauthorized
        }
        switch code {
        case "missing_permissions": return .forbidden
        case "quota_exceeded": return .unavailable("you're out of ElevenLabs credits for now. top up, or switch to the built-in voice in Settings")
        case "detected_unusual_activity":
            return .unavailable("ElevenLabs turned off free-tier speech for this account. upgrade it, or switch to the built-in voice in Settings")
        case "voice_not_found": return .badRequest("that ElevenLabs voice isn't available. pick another in Settings")
        case "too_many_concurrent_requests", "rate_limit_exceeded": return .rateLimited
        case "system_busy": return .overloaded
        default: break
        }
        return HTTP.providerError(status: status, message: d.message)
    }

    nonisolated struct Detail { var code: String; var type: String; var message: String }

    static func detail(_ body: Data) -> Detail {
        let raw = HTTP.json(body)?["detail"]
        if let d = raw as? [String: Any] {
            let status = d["status"] as? String ?? ""
            let code = d["code"] as? String ?? ""
            // `status` is the specific reason (e.g. missing_permissions); `code` is sometimes broader.
            return Detail(code: status.isEmpty ? code : status, type: d["type"] as? String ?? "",
                          message: d["message"] as? String ?? "ElevenLabs error")
        }
        if let s = raw as? String { return Detail(code: "", type: "", message: s) }
        if let list = raw as? [[String: Any]], let first = list.first {
            return Detail(code: "validation_error", type: "", message: first["msg"] as? String ?? "Invalid request")
        }
        return Detail(code: "", type: "", message: String(decoding: body.prefix(300), as: UTF8.self))
    }

    // MARK: Key check & preconnect

    func validate(key: String) async -> KeyCheck { await Self.validate(key: key, session: HTTP.session) }

    /// Looks up a voice by ID (name and a short description), or nil if the key can't see it.
    static func lookUpVoice(id: String, key: String?, session: URLSession = HTTP.session) async -> TTSVoice? {
        guard let key, let url = URL(string: "https://api.elevenlabs.io/v1/voices/\(id)") else { return nil }
        var r = URLRequest(url: url)
        r.timeoutInterval = 10
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        guard let (data, response) = try? await session.data(for: r),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = HTTP.json(data), let rawName = json["name"] as? String else { return nil }
        let labels = json["labels"] as? [String: Any] ?? [:]
        let name = rawName.components(separatedBy: " - ")[0].trimmingCharacters(in: .whitespaces)
        let detail = [labels["gender"], labels["accent"], labels["descriptive"]].compactMap { $0 as? String }
            .map { $0.replacingOccurrences(of: "_", with: " ").capitalized }.joined(separator: ", ")
        return TTSVoice(id: id, name: name.isEmpty ? rawName : name, detail: detail.isEmpty ? "Custom" : detail)
    }

    static func validate(key: String, session: URLSession) async -> KeyCheck {
        var r = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/user")!)
        r.timeoutInterval = 15
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        do {
            let (data, response) = try await session.data(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return .valid }
            switch apiError(status: status, body: data) {
            case .unauthorized: return .invalid("ElevenLabs rejected that key.")
            // A key scoped to text to speech can't read /v1/user, but it can still speak.
            case .forbidden: return .validRestricted("Text to speech only")
            case .rateLimited, .overloaded, .server: return .unreachable("ElevenLabs is busy right now. Try again in a moment.")
            case .unavailable(let m): return .invalid(m)
            default: return .invalid(detail(data).message)
            }
        } catch {
            return .unreachable("Couldn't reach ElevenLabs. Check your internet connection.")
        }
    }

    func preconnect(key: String?) {
        guard key != nil else { return }
        HTTP.warm(Self.baseURL.appendingPathComponent("v1/models"))
    }
}
