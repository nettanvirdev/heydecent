import AVFoundation
import Foundation

// The seams between HeyDecent and the services behind it. Every brain (LLM), voice (TTS)
// and ear (STT) is a provider: adding one means writing a type that conforms to the
// protocol below and listing it in `ProviderCatalog`. Nothing else in the app changes.
//
// Everything runs on device. Providers that need a cloud API call it directly with the
// user's own key, which lives in the macOS Keychain (`KeyStore`). Without a key, cloud
// providers talk to an in-process mock of their API (`MockAPI`), so every flow works.

// MARK: - Identity

nonisolated struct ProviderID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }

    static let anthropic: ProviderID = "anthropic"
    static let elevenLabs: ProviderID = "elevenlabs"
    static let appleVoice: ProviderID = "apple-voice"
    static let appleSpeech: ProviderID = "apple-speech"
    static let groq: ProviderID = "groq"
}

nonisolated enum ProviderRole: String, Codable, Sendable {
    case brain   // LLM
    case voice   // text to speech
    case ears    // speech to text
}

nonisolated struct ProviderInfo: Sendable {
    var id: ProviderID
    var name: String
    var role: ProviderRole
    /// Short line under the name in Settings.
    var blurb: String
    /// Cloud providers need an API key; on-device ones don't.
    var needsKey: Bool
    /// Placeholder shown in the key field, e.g. "sk-ant-…".
    var keyPlaceholder: String = ""
    /// Where the user creates a key.
    var keyURL: URL? = nil
    /// The API host this provider talks to (mocked when there's no key).
    var host: String? = nil
}

// MARK: - Brain (LLM)

nonisolated struct LLMModel: Identifiable, Hashable, Sendable {
    enum Speed: String, Sendable { case fastest, fast, balanced, slow }

    /// The provider's model ID, sent on the wire.
    var id: String
    var name: String
    var detail: String
    var speed: Speed
    var supportsImages = true
    /// Tokens the model can take in one request.
    var contextWindow = 1_000_000
}

nonisolated enum LLMRole: String, Sendable { case user, assistant }

nonisolated enum LLMPart: Sendable {
    case text(String)
    /// Encoded image bytes (JPEG or PNG).
    case image(Data, mediaType: String)
    /// Content blocks as JSON (an array), sent as they are: an answer with its tool calls, or tool results.
    case blocks(Data)
}

nonisolated struct LLMMessage: Sendable {
    var role: LLMRole
    var parts: [LLMPart]

    static func user(_ text: String) -> LLMMessage { LLMMessage(role: .user, parts: [.text(text)]) }
    static func assistant(_ text: String) -> LLMMessage { LLMMessage(role: .assistant, parts: [.text(text)]) }
}

nonisolated struct LLMRequest: Sendable {
    var model: String
    /// Stable instructions; providers that support prompt caching cache this.
    var system: String
    var messages: [LLMMessage]
    var maxTokens: Int = 1024
    /// Memory (notes and conversation summary): a second system block, cached on its own since it
    /// changes rarely.
    var memory: String = ""
    /// Index of the last message of the stable history; cached so long conversations stay fast.
    var cacheThrough: Int?
    /// Tools the model may call (the user's MCP/OpenAPI tools).
    var tools: [AgentTool] = []
    /// This round must call one of the tools (ignored when the model is thinking, which doesn't allow it).
    var forceTool = false
    /// This round must call this one tool (same thinking caveat).
    var forceToolName: String?
    /// Tools kept out of the model's view until it finds them with the provider's tool search
    /// (for big tool sets: the request stays small, so answers stay fast).
    var deferredTools: Set<String> = []
}

nonisolated enum LLMEvent: Sendable {
    /// A piece of the visible reply, in order.
    case text(String)
    /// The model declined to answer.
    case refusal
    /// The model wants a tool run (arrives once its input is complete).
    case toolUse(id: String, name: String, input: Data)
    /// Every content block of the answer as JSON, to send back with tool results. Comes just before `done`.
    case assistantContent(Data)
    /// The reply is complete. `stopReason` is the provider's raw value.
    case done(stopReason: String?, inputTokens: Int?, outputTokens: Int?)
}

nonisolated protocol LLMProvider: Sendable {
    var info: ProviderInfo { get }
    var models: [LLMModel] { get }
    var defaultModelID: String { get }
    /// Streams one reply. The stream finishes after `.done` / `.refusal`, or throws a `ProviderError`.
    /// `key == nil` means "talk to the in-process mock of this API" (see `MockAPI`).
    func stream(_ request: LLMRequest, key: String?) -> AsyncThrowingStream<LLMEvent, Error>
    /// Cheap check that a key works (no tokens spent where the API allows it).
    func validate(key: String) async -> KeyCheck
}

// MARK: - Voice (TTS)

nonisolated struct TTSModel: Identifiable, Hashable, Sendable {
    /// The provider's model ID, sent on the wire.
    var id: String
    var name: String
    var detail: String
}

nonisolated struct TTSVoice: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// e.g. "Warm, playful".
    var detail: String
}

/// Start/end time of one character of the spoken text, relative to the start of that utterance.
nonisolated struct CharTiming: Sendable {
    var character: Character
    var start: Double
    var end: Double
}

/// A piece of synthesized speech: mono 16-bit little-endian PCM plus optional character timings.
nonisolated struct TTSChunk: Sendable {
    var pcm: Data
    var sampleRate: Double
    /// Timings for characters covered by this chunk (empty if the provider has none).
    var timings: [CharTiming] = []
}

nonisolated protocol TTSProvider: Sendable {
    var info: ProviderInfo { get }
    var models: [TTSModel] { get }
    var defaultModelID: String { get }
    /// Voices offered before (or without) asking the service.
    var builtInVoices: [TTSVoice] { get }
    var defaultVoiceID: String { get }
    /// Voices available right now (may hit the network; falls back to `builtInVoices`).
    func voices(key: String?) async -> [TTSVoice]
    /// Synthesizes one sentence or phrase. `speed` is 0.5…1.5 (1 = normal).
    /// For keyed providers, `key == nil` means "use the in-process mock API".
    func synthesize(_ text: String, voiceID: String, modelID: String, speed: Double, key: String?) -> AsyncThrowingStream<TTSChunk, Error>
    func validate(key: String) async -> KeyCheck
}

// MARK: - Ears (STT)

nonisolated protocol STTSession: AnyObject, Sendable {
    /// Feed microphone audio (any format; the session converts). Safe to call from the audio thread.
    func append(_ buffer: AVAudioPCMBuffer)
    /// Live transcript so far (partial + final), delivered as it changes.
    var updates: AsyncStream<String> { get }
    /// Stop listening and return the final transcript.
    func finish() async -> String
    func cancel()
}

nonisolated protocol STTProvider: Sendable {
    var info: ProviderInfo { get }
    /// Prepares models/permissions (may download on-device assets the first time).
    func prepare() async throws
    /// `vocabulary` biases recognition toward these words (names, jargon).
    func startSession(vocabulary: [String]) async throws -> STTSession
}

// MARK: - Errors & key checks

nonisolated enum ProviderError: Error, Equatable, Sendable {
    case missingKey
    case unauthorized          // 401: bad key
    case forbidden             // 403: key lacks permission
    case rateLimited           // 429
    case overloaded            // 529 / 503
    case badRequest(String)    // 400 with the API's message
    case server(Int, String)
    case network(String)
    case unavailable(String)   // e.g. on-device model missing
    case cancelled

    var userMessage: String {
        switch self {
        case .missingKey: "i need an API key for that. add one in Settings → Models & Keys"
        case .unauthorized: "that API key didn't work. check it in Settings → Models & Keys"
        case .forbidden: "that API key isn't allowed to do this. check its permissions"
        case .rateLimited: "slow down a sec, i'm being rate limited. try again in a moment"
        case .overloaded: "the model is busy right now. try again in a moment"
        case .badRequest(let m): "the request didn't go through: \(m)"
        case .server(let code, _): "the service hiccuped (\(code)). try again"
        case .network: "i can't reach the internet right now"
        case .unavailable(let m): m
        case .cancelled: ""
        }
    }
}

nonisolated enum KeyCheck: Equatable, Sendable {
    case valid
    /// The key works but is restricted (e.g. text-to-speech only). Still usable.
    case validRestricted(String)
    case invalid(String)
    case unreachable(String)

    var isUsable: Bool {
        switch self {
        case .valid, .validRestricted: true
        default: false
        }
    }
}
