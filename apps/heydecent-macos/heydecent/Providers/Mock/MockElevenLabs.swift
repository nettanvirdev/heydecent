import Foundation

/// Fake api.elevenlabs.io: /v1/user, /v2/voices, /v1/models and
/// /v1/text-to-speech/{voice}/stream/with-timestamps, which streams real speech (rendered by the
/// system voice) as newline-delimited JSON chunks shaped like the real API's.
///
/// Key hooks: missing → 401 needs_authorization; `bad…` → 400 invalid_api_key (what the real API
/// answers for a wrong key); `restricted…` → works for speech but 401 missing_permissions on
/// /v1/user and /v2/voices (a "text to speech only" key); `quota…` → 401 quota_exceeded on speech.
nonisolated enum MockElevenLabs {
    static let modelIDs = ["eleven_flash_v2", "eleven_flash_v2_5", "eleven_v4_turbo", "eleven_turbo_v2_5", "eleven_multilingual_v2", "eleven_v3"]
    /// Seconds of audio per streamed chunk.
    static let chunkSeconds = 0.25

    static func handle(_ req: MockRequest, _ c: MockConnection) {
        guard let key = req.header("xi-api-key"), !key.isEmpty else {
            return detail(c, 401, ["type": "authentication_error", "code": "unauthorized", "status": "needs_authorization",
                                   "message": "Neither authorization header nor xi-api-key received, please provide one."])
        }
        if key.hasPrefix("bad") {
            return detail(c, 400, ["type": "authentication_error", "code": "invalid_api_key", "status": "invalid_api_key",
                                   "message": "API key is invalid.", "param": "api_key"])
        }
        let restricted = key.hasPrefix("restricted")
        let path = req.path

        switch req.method {
        case "HEAD":
            c.respond(405); c.finish()
        case "GET" where path == "/v1/user" || path == "/v2/voices":
            if restricted { return missingPermission(c, path == "/v1/user" ? "user_read" : "voices_read") }
            if path == "/v1/user" {
                c.json(200, ["user_id": "user_mock", "subscription": ["tier": "free", "character_count": 0, "character_limit": 10_000]])
            } else {
                c.json(200, ["voices": voices(), "has_more": false, "total_count": voices().count])
            }
        case "GET" where path.hasPrefix("/v1/voices/"):
            let id = path.components(separatedBy: "/").last ?? ""
            if let voice = voices().first(where: { $0["voice_id"] as? String == id }) {
                c.json(200, voice)
            } else {
                detail(c, 404, ["status": "voice_not_found", "message": "A voice with the voice_id \(id) was not found."])
            }
        case "GET" where path == "/v1/models":
            c.json(200, modelIDs.map { ["model_id": $0, "name": $0, "can_do_text_to_speech": true] })
        case "POST" where path.hasPrefix("/v1/text-to-speech/") && path.hasSuffix("/stream/with-timestamps"):
            if key.hasPrefix("quota") {
                return detail(c, 401, ["status": "quota_exceeded", "message": "This request exceeds your quota of 10000. You have 0 credits remaining."])
            }
            speech(req, c, voiceID: path.components(separatedBy: "/")[3])
        default:
            c.json(404, ["detail": "Not Found"])
        }
    }

    private static func voices() -> [[String: Any]] {
        var list: [[String: Any]] = ElevenLabsProvider.freeDefaults.map { v in
            ["voice_id": v.id, "name": "\(v.name) - \(v.detail)", "category": "premade",
             "labels": ["accent": "american", "language": "en", "descriptive": v.detail.lowercased()]]
        }
        // The team's own voices (paid plan library voices).
        list += ElevenLabsProvider.builtIn.map { v in
            ["voice_id": v.id, "name": v.name, "category": "professional",
             "labels": ["accent": "american", "gender": "female", "language": "en"]]
        }
        // A non-American premade voice (filtered out by the client) and a user clone (kept).
        list.append(["voice_id": "JBFqnCBsd6RMkjVDRZzb", "name": "George - Warm, Captivating Storyteller", "category": "premade",
                     "labels": ["accent": "british", "language": "en"]])
        list.append(["voice_id": "mockClonedVoice000001", "name": "My Voice", "category": "cloned",
                     "labels": ["accent": "American", "language": "en"]])
        return list
    }

    // MARK: Speech

    private static func speech(_ req: MockRequest, _ c: MockConnection, voiceID: String) {
        guard let body = req.json else {
            return validation(c, ["body"], "Input should be a valid dictionary or object", "dict_type")
        }
        guard let text = body["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return validation(c, ["body", "text"], "Field required", "missing")
        }
        let known = Set(voices().compactMap { $0["voice_id"] as? String })
        guard known.contains(voiceID) else {
            return detail(c, 404, ["status": "voice_not_found", "message": "A voice with the voice_id \(voiceID) was not found."])
        }
        let model = body["model_id"] as? String ?? "eleven_multilingual_v2"
        guard modelIDs.contains(model) else {
            return detail(c, 400, ["status": "model_not_found", "message": "A model with model id \(model) does not exist."])
        }
        let settings = body["voice_settings"] as? [String: Any] ?? [:]
        let speed = (settings["speed"] as? NSNumber)?.doubleValue ?? 1
        guard ElevenLabsProvider.speedRange.contains(speed) else {
            return detail(c, 400, ["status": "invalid_voice_settings", "message": "Speed must be between 0.7 and 1.2."])
        }
        let format = req.query("output_format") ?? "mp3_44100_128"
        guard format.hasPrefix("pcm_"), let rate = Int(format.dropFirst(4)), [8_000, 16_000, 22_050, 24_000, 44_100].contains(rate) else {
            return detail(c, 400, ["status": "invalid_output_format", "message": "The mock only produces PCM output formats."])
        }

        let rendered = MockSpeechRenderer.render(text, speed: speed, sampleRate: rate)
        guard !c.isCancelled else { return }
        c.respond(200, headers: ["content-type": "application/json", "x-character-count": "\(text.count)",
                                 "history-item-id": "mock\(UUID().uuidString.prefix(8))"])

        let pcm = rendered.samples.withUnsafeBufferPointer { Data(buffer: $0) } // s16le on Apple silicon/Intel
        // Odd-sized chunks on purpose: the client must carry a byte across chunk boundaries.
        let chunkBytes = Int(chunkSeconds * Double(rate)) * 2 + 1
        var offset = 0
        var timingIndex = 0
        var n = 0
        while offset < pcm.count {
            let end = min(offset + chunkBytes, pcm.count)
            let chunkEndTime = Double(end / 2) / Double(rate)
            let isLast = end == pcm.count
            var chars: [String] = [], starts: [Double] = [], ends: [Double] = []
            while timingIndex < rendered.timings.count, isLast || rendered.timings[timingIndex].start < chunkEndTime {
                let t = rendered.timings[timingIndex]
                chars.append(String(t.character))
                starts.append((t.start * 1000).rounded() / 1000)
                ends.append((t.end * 1000).rounded() / 1000)
                timingIndex += 1
            }
            // Times are cumulative from the start of the utterance; null when a chunk covers no characters.
            let alignment: Any = chars.isEmpty ? NSNull() : [
                "characters": chars, "character_start_times_seconds": starts, "character_end_times_seconds": ends,
            ]
            let object: [String: Any] = [
                "audio_base64": pcm[offset..<end].base64EncodedString(),
                "alignment": alignment,
                "normalized_alignment": alignment,
            ]
            if n > 0, !c.sleep(0.02) { return }
            c.send(HTTP.jsonData(object) + Data("\n".utf8))
            if n % 3 == 2 { c.send("\n") } // blank keep-alive line, as the real stream sends
            offset = end
            n += 1
        }
        c.finish()
    }

    // MARK: Errors

    private static func detail(_ c: MockConnection, _ status: Int, _ detail: [String: Any]) {
        var d = detail
        d["request_id"] = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        c.json(status, ["detail": d])
    }

    private static func missingPermission(_ c: MockConnection, _ permission: String) {
        detail(c, 401, ["status": "missing_permissions",
                        "message": "The API key you used is missing the permission \(permission) to execute this operation."])
    }

    private static func validation(_ c: MockConnection, _ loc: [String], _ msg: String, _ type: String) {
        c.json(422, ["detail": [["loc": loc, "msg": msg, "type": type]]])
    }
}
