import AVFoundation
import Foundation

/// Fake Groq (OpenAI-compatible audio API): `GET /openai/v1/models` and
/// `POST /openai/v1/audio/transcriptions`. Transcribes the uploaded WAV with the on-device
/// recognizer, so the Groq code path returns real text without a key.
nonisolated enum MockGroq {
    static func handle(_ req: MockRequest, _ c: MockConnection) {
        guard let auth = req.header("authorization"), auth.hasPrefix("Bearer "), auth.count > 8 else {
            return c.json(401, ["error": ["message": "Invalid API Key", "type": "invalid_request_error", "code": "invalid_api_key"]])
        }
        if auth.hasPrefix("Bearer bad") {
            return c.json(401, ["error": ["message": "Invalid API Key", "type": "invalid_request_error", "code": "invalid_api_key"]])
        }
        switch (req.method, req.path) {
        case ("HEAD", _):
            c.respond(405); c.finish()
        case ("GET", "/openai/v1/models"):
            c.json(200, ["object": "list", "data": [["id": "whisper-large-v3-turbo", "object": "model"], ["id": "whisper-large-v3", "object": "model"]]])
        case ("POST", "/openai/v1/audio/transcriptions"):
            guard let wav = filePart(req) else {
                return c.json(400, ["error": ["message": "file is required", "type": "invalid_request_error"]])
            }
            let sem = DispatchSemaphore(value: 0)
            var text = ""
            Task.detached {
                text = await transcribe(wav)
                sem.signal()
            }
            sem.wait()
            c.json(200, ["text": " " + text, "x_groq": ["id": "req_mock"]])
        default:
            c.json(404, ["error": ["message": "Unknown request URL", "type": "invalid_request_error"]])
        }
    }

    /// Pulls the `file` part out of a multipart body.
    private static func filePart(_ req: MockRequest) -> Data? {
        guard let type = req.header("content-type"), let range = type.range(of: "boundary=") else { return nil }
        let boundary = Data(("--" + type[range.upperBound...]).utf8)
        let body = req.body
        var parts: [Data] = []
        var start = body.startIndex
        while let r = body.range(of: boundary, in: start..<body.endIndex) {
            if start < r.lowerBound { parts.append(body[start..<r.lowerBound]) }
            start = r.upperBound
        }
        for part in parts {
            guard let headerEnd = part.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let header = String(decoding: part[part.startIndex..<headerEnd.lowerBound], as: UTF8.self)
            guard header.contains("name=\"file\"") else { continue }
            var content = part[headerEnd.upperBound...]
            if content.suffix(2) == Data("\r\n".utf8) { content = content.dropLast(2) }
            return Data(content)
        }
        return nil
    }

    private static func transcribe(_ wav: Data) async -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mock-groq-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? wav.write(to: url)) != nil, let file = try? AVAudioFile(forReading: url) else { return "" }
        let provider = AppleSpeechProvider()
        guard let session = try? await provider.startSession(vocabulary: []) else { return "" }
        let format = file.processingFormat
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
                  (try? file.read(into: buffer, frameCount: 4096)) != nil, buffer.frameLength > 0 else { break }
            session.append(buffer)
        }
        return await session.finish()
    }
}
