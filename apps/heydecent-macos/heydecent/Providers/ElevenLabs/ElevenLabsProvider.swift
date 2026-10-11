import Foundation

// STUB — replaced by the real implementation (stream-with-timestamps, mocked when key == nil).
nonisolated struct ElevenLabsProvider: TTSProvider {
    var info: ProviderInfo {
        ProviderInfo(id: .elevenLabs, name: "ElevenLabs", role: .voice, blurb: "Natural voices, streamed.", needsKey: true,
                     keyPlaceholder: "sk_…", keyURL: URL(string: "https://elevenlabs.io/app/settings/api-keys"), host: "api.elevenlabs.io")
    }
    var models: [TTSModel] { [TTSModel(id: "eleven_flash_v2", name: "Flash v2", detail: "English, fastest")] }
    var defaultModelID: String { "eleven_flash_v2" }
    var builtInVoices: [TTSVoice] { [TTSVoice(id: "cgSgspJ2msm6clMCkdW9", name: "Jessica", detail: "Playful, warm")] }
    var defaultVoiceID: String { "cgSgspJ2msm6clMCkdW9" }
    func voices(key: String?) async -> [TTSVoice] { builtInVoices }
    func synthesize(_ text: String, voiceID: String, modelID: String, speed: Double, key: String?) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func validate(key: String) async -> KeyCheck { .valid }
}
