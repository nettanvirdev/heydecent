import Foundation

/// Every provider the app knows about. To add one: implement `LLMProvider`, `TTSProvider`
/// or `STTProvider` and append an instance here. Settings, the Keychain UI and the voice
/// pipeline pick it up automatically.
enum ProviderCatalog {
    static let brains: [any LLMProvider] = [AnthropicProvider()]
    /// ElevenLabs only: the built-in Mac voices sounded too robotic to ship (`AppleVoiceProvider` stays for self-tests).
    static let voices: [any TTSProvider] = [ElevenLabsProvider()]
    static let ears: [any STTProvider] = [AppleSpeechProvider()]

    static func brain(_ id: ProviderID) -> (any LLMProvider)? { brains.first { $0.info.id == id } }
    static func voice(_ id: ProviderID) -> (any TTSProvider)? { voices.first { $0.info.id == id } }
    static func ears(_ id: ProviderID) -> (any STTProvider)? { ears.first { $0.info.id == id } }

    static var all: [ProviderInfo] { brains.map(\.info) + voices.map(\.info) + ears.map(\.info) }
    static func info(_ id: ProviderID) -> ProviderInfo? { all.first { $0.id == id } }
    /// Providers that take an API key, in display order.
    static var keyed: [ProviderInfo] { all.filter(\.needsKey) }
}

/// Which provider and model/voice the user picked, persisted in UserDefaults.
/// Secrets never live here; see `KeyStore`.
@Observable
final class ProviderSettings {
    static let shared = ProviderSettings()

    var brainID: ProviderID { didSet { save() } }
    /// Model per brain provider.
    var brainModels: [ProviderID: String] { didSet { save() } }
    var voiceID: ProviderID { didSet { save() } }
    /// Voice per voice provider.
    var voiceChoices: [ProviderID: String] { didSet { save() } }
    /// Speech model per voice provider.
    var voiceModels: [ProviderID: String] { didSet { save() } }
    var speechSpeed: Double { didSet { save() } }
    var earsID: ProviderID { didSet { save() } }
    /// Words to spell right (names, jargon); biases speech recognition and the brain.
    var vocabulary: [String] { didSet { save() } }
    /// Use the in-process mock APIs even when keys exist (debugging / demos).
    var forceMock: Bool { didSet { save() } }

    private let defaults = UserDefaults.standard
    private static let prefix = "providers."

    init() {
        let d = UserDefaults.standard
        let p = Self.prefix
        brainID = ProviderID(rawValue: d.string(forKey: p + "brain") ?? ProviderID.anthropic.rawValue)
        brainModels = Self.decodeMap(d.dictionary(forKey: p + "brainModels"))
        voiceID = ProviderID(rawValue: d.string(forKey: p + "voice") ?? ProviderID.elevenLabs.rawValue)
        voiceChoices = Self.decodeMap(d.dictionary(forKey: p + "voiceChoices"))
        voiceModels = Self.decodeMap(d.dictionary(forKey: p + "voiceModels"))
        speechSpeed = d.object(forKey: p + "speed") as? Double ?? 1.0
        earsID = ProviderID(rawValue: d.string(forKey: p + "ears") ?? ProviderID.appleSpeech.rawValue)
        vocabulary = d.stringArray(forKey: p + "vocabulary") ?? []
        forceMock = d.bool(forKey: p + "forceMock") || ProcessInfo.processInfo.arguments.contains("-mockAPI")
    }

    private func save() {
        let p = Self.prefix
        defaults.set(brainID.rawValue, forKey: p + "brain")
        defaults.set(Dictionary(uniqueKeysWithValues: brainModels.map { ($0.key.rawValue, $0.value) }), forKey: p + "brainModels")
        defaults.set(voiceID.rawValue, forKey: p + "voice")
        defaults.set(Dictionary(uniqueKeysWithValues: voiceChoices.map { ($0.key.rawValue, $0.value) }), forKey: p + "voiceChoices")
        defaults.set(Dictionary(uniqueKeysWithValues: voiceModels.map { ($0.key.rawValue, $0.value) }), forKey: p + "voiceModels")
        defaults.set(speechSpeed, forKey: p + "speed")
        defaults.set(earsID.rawValue, forKey: p + "ears")
        defaults.set(vocabulary, forKey: p + "vocabulary")
        defaults.set(forceMock && !ProcessInfo.processInfo.arguments.contains("-mockAPI"), forKey: p + "forceMock")
    }

    private static func decodeMap(_ raw: [String: Any]?) -> [ProviderID: String] {
        var out: [ProviderID: String] = [:]
        for (k, v) in raw ?? [:] { if let s = v as? String { out[ProviderID(rawValue: k)] = s } }
        return out
    }

    // MARK: Resolved choices

    var brain: any LLMProvider { ProviderCatalog.brain(brainID) ?? ProviderCatalog.brains[0] }

    var brainModel: LLMModel {
        let provider = brain
        let id = brainModels[provider.info.id] ?? provider.defaultModelID
        return provider.models.first { $0.id == id } ?? provider.models.first { $0.id == provider.defaultModelID } ?? provider.models[0]
    }

    /// The voice provider the user picked.
    var voice: any TTSProvider { ProviderCatalog.voice(voiceID) ?? ProviderCatalog.voices[0] }

    /// True when the voice can actually be used: it has a key (or needs none), or mocks are forced.
    /// Without one, replies show as text in the bubble instead of being spoken.
    var voiceAvailable: Bool {
        let v = voice
        return !v.info.needsKey || forceMock || KeyStore.shared.hasKey(v.info.id)
    }

    func voiceChoice(for provider: any TTSProvider) -> String {
        voiceChoices[provider.info.id] ?? provider.defaultVoiceID
    }

    func voiceModel(for provider: any TTSProvider) -> TTSModel {
        let id = voiceModels[provider.info.id] ?? provider.defaultModelID
        return provider.models.first { $0.id == id } ?? provider.models[0]
    }

    var ears: any STTProvider { ProviderCatalog.ears(earsID) ?? ProviderCatalog.ears[0] }

    /// True when calls to this provider go to the in-process mock instead of the real API.
    func usesMock(_ id: ProviderID) -> Bool {
        guard ProviderCatalog.info(id)?.needsKey == true else { return false }
        return forceMock || !KeyStore.shared.hasKey(id)
    }

    /// The key to send, or nil when the provider is mocked (the mock accepts any key).
    func key(for id: ProviderID) -> String? {
        usesMock(id) ? nil : KeyStore.shared.key(for: id)
    }
}
