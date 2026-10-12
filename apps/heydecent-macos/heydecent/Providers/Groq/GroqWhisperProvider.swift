import AVFoundation
import Foundation
import os

/// Speech to text with Whisper on Groq (cloud). The session records while the keys are held and
/// uploads the clip when they're released; Groq transcribes it in a fraction of a second.
/// No live partials (Whisper isn't streaming). `key == nil` talks to the in-process mock.
nonisolated struct GroqWhisperProvider: STTProvider, Preconnectable {
    static let endpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
    static let defaultModel = "whisper-large-v3-turbo"

    var info: ProviderInfo {
        ProviderInfo(id: .groq, name: "Groq Whisper", role: .ears,
                     blurb: "Whisper large-v3 turbo in the cloud. Very accurate; adds a short upload after you let go.",
                     needsKey: true, keyPlaceholder: "gsk_…", keyURL: URL(string: "https://console.groq.com/keys"),
                     host: "api.groq.com")
    }

    /// The key to send, or nil for the mock. Read when a session starts.
    var keyProvider: @Sendable () -> String? = { nil }
    var model = Self.defaultModel

    func prepare() async throws {}

    func startSession(vocabulary: [String]) async throws -> STTSession {
        GroqSession(key: keyProvider(), model: model, vocabulary: vocabulary)
    }

    func preconnect(key: String?) {
        guard key != nil else { return }
        HTTP.warm(URL(string: "https://api.groq.com/openai/v1/models")!)
    }

    /// Checks a key with a free call (`GET /openai/v1/models`).
    static func validate(key: String, session: URLSession = HTTP.session) async -> KeyCheck {
        var r = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/models")!)
        r.timeoutInterval = 15
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await session.data(for: r)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: return .valid
            case 401: return .invalid("Groq rejected that key.")
            case 403: return .validRestricted("Limited key")
            case 429, 500...599: return .unreachable("Groq is busy right now. Try again in a moment.")
            default: return .invalid(Self.errorMessage(data) ?? "Groq didn't accept that key.")
            }
        } catch {
            return .unreachable("Couldn't reach Groq. Check your internet connection.")
        }
    }

    /// Uploads a 16 kHz mono WAV and returns the text.
    static func transcribe(wav: Data, key: String?, model: String, prompt: String?, session: URLSession? = nil) async throws -> String {
        let boundary = "hd-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("language", "en")
        field("response_format", "json")
        field("temperature", "0")
        if let prompt, !prompt.isEmpty { field("prompt", prompt) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.timeoutInterval = 20
        r.setValue("Bearer \(key ?? "mock-key")", forHTTPHeaderField: "Authorization")
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        let s = session ?? HTTP.session(for: key)
        for attempt in 0..<2 {
            do {
                let (data, response) = try await s.data(for: r)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    let e = HTTP.providerError(status: status, message: errorMessage(data) ?? "HTTP \(status)")
                    if attempt == 0, HTTP.isRetryable(e) { try await Task.sleep(for: .milliseconds(300)); continue }
                    throw e
                }
                return ((HTTP.json(data)?["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            } catch let e as ProviderError {
                throw e
            } catch {
                let e = HTTP.providerError(error)
                if attempt == 0, HTTP.isRetryable(e) { continue }
                throw e
            }
        }
        throw ProviderError.network("no response")
    }

    static func errorMessage(_ data: Data) -> String? {
        (HTTP.json(data)?["error"] as? [String: Any])?["message"] as? String
    }

    /// 16-bit PCM mono WAV container.
    static func wav(pcm: Data, sampleRate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(Data("RIFF".utf8)); u32(UInt32(36 + pcm.count)); d.append(Data("WAVE".utf8))
        d.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }
}

/// Collects the clip as 16 kHz mono 16-bit PCM, then transcribes it on `finish()`.
nonisolated final class GroqSession: STTSession, @unchecked Sendable {
    static let sampleRate = 16_000
    let updates: AsyncStream<String>
    private let updatesContinuation: AsyncStream<String>.Continuation
    private let key: String?
    private let model: String
    private let prompt: String?

    private struct State {
        var converter: PCMStreamConverter
        var pcm = Data()
        var finished = false
    }
    private let state: OSAllocatedUnfairLock<State>

    init(key: String?, model: String, vocabulary: [String]) {
        self.key = key
        self.model = model
        let words = vocabulary.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // Whisper's prompt biases spelling of names and jargon.
        prompt = words.isEmpty ? nil : words.joined(separator: ", ") + "."
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Self.sampleRate), channels: 1, interleaved: true)!
        state = OSAllocatedUnfairLock(initialState: State(converter: PCMStreamConverter(outputFormat: format)))
        (updates, updatesContinuation) = AsyncStream<String>.makeStream()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        state.withLock { s in
            guard !s.finished, let out = s.converter.convert(buffer) else { return }
            s.pcm.append(Self.bytes(out))
        }
    }

    func finish() async -> String {
        let pcm: Data? = state.withLock { s in
            guard !s.finished else { return nil }
            s.finished = true
            if let tail = s.converter.flush() { s.pcm.append(Self.bytes(tail)) }
            return s.pcm
        }
        updatesContinuation.finish()
        // Under ~0.3 s of audio there's nothing to send (a tap, not a question).
        guard let pcm, pcm.count > Self.sampleRate * 2 * 3 / 10 else { return "" }
        do {
            let text = try await GroqWhisperProvider.transcribe(wav: GroqWhisperProvider.wav(pcm: pcm, sampleRate: Self.sampleRate),
                                                               key: key, model: model, prompt: prompt)
            return Self.dropHallucination(text)
        } catch {
            FileHandle.standardError.write(Data("ears: groq failed: \(error)\n".utf8))
            return ""
        }
    }

    func cancel() {
        state.withLock { $0.finished = true }
        updatesContinuation.finish()
    }

    private static func bytes(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let ch = buffer.int16ChannelData else { return Data() }
        return Data(bytes: ch[0], count: Int(buffer.frameLength) * 2)
    }

    /// Whisper sometimes "hears" stock phrases in silence.
    private static func dropHallucination(_ text: String) -> String {
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        let stock = ["thank you", "thanks for watching", "thank you for watching", "you", "bye", "subtitles by the amara.org community"]
        return stock.contains(t) ? "" : text
    }
}
