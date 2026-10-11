import AVFoundation

// STUB — replaced by the real implementation (SpeechAnalyzer + SpeechTranscriber, en-US, on device).
nonisolated struct AppleSpeechProvider: STTProvider {
    var info: ProviderInfo { ProviderInfo(id: .appleSpeech, name: "Apple Speech", role: .ears, blurb: "On-device speech recognition. Nothing leaves your Mac.", needsKey: false) }
    func prepare() async throws {}
    func startSession(vocabulary: [String]) async throws -> STTSession { StubSTTSession() }
}

nonisolated final class StubSTTSession: STTSession, @unchecked Sendable {
    let updates = AsyncStream<String> { $0.finish() }
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish() async -> String { "" }
    func cancel() {}
}
