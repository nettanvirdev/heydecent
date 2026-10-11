import Foundation

/// Measures one real round trip with the current providers (Settings → Models & Keys → Test latency).
/// STUB — replaced by the real implementation.
nonisolated struct LatencyReport: Sendable {
    /// Seconds from request to the brain's first word.
    var brainFirstWord: Double?
    /// Seconds from sending text to the voice's first audio.
    var voiceFirstAudio: Double?
    var mocked: Bool = false
    var error: String?
}

enum LatencyProbe {
    static func run() async -> LatencyReport { LatencyReport(error: "Not implemented yet") }
}

/// Speaks a sample line with the current voice settings (Settings → Voice). STUB.
enum VoicePreview {
    static func play(_ text: String) {}
}
