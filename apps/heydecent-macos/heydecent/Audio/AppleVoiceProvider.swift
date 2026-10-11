import AVFoundation

// STUB — replaced by the real implementation (AVSpeechSynthesizer.write with word markers → PCM chunks).
nonisolated struct AppleVoiceProvider: TTSProvider {
    var info: ProviderInfo { ProviderInfo(id: .appleVoice, name: "Mac voices", role: .voice, blurb: "Built into macOS. Free, offline, instant.", needsKey: false) }
    var models: [TTSModel] { [TTSModel(id: "system", name: "macOS speech", detail: "On device")] }
    var defaultModelID: String { "system" }
    var builtInVoices: [TTSVoice] { [TTSVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", detail: "Standard")] }
    var defaultVoiceID: String { "com.apple.voice.compact.en-US.Samantha" }
    func voices(key: String?) async -> [TTSVoice] { builtInVoices }
    func synthesize(_ text: String, voiceID: String, modelID: String, speed: Double, key: String?) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func validate(key: String) async -> KeyCheck { .valid }
}

extension AppleVoiceProvider {
    /// Opens System Settings where the user downloads better (Enhanced / Premium) voices.
    static func openVoiceSettings() {}
}
