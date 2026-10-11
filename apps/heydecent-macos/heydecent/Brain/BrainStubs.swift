import Foundation

/// Result of Settings → Models & Keys → Test latency.
nonisolated struct LatencyReport: Sendable {
    /// Seconds from request to the brain's first word.
    var brainFirstWord: Double?
    /// Seconds from sending text to the voice's first audio.
    var voiceFirstAudio: Double?
    var mocked: Bool = false
    var error: String?
}

/// Times one tiny brain request and one sentence of voice with the current settings.
enum LatencyProbe {
    static func run() async -> LatencyReport {
        let settings = ProviderSettings.shared
        var report = LatencyReport()
        let brain = settings.brain
        report.mocked = settings.usesMock(brain.info.id)

        let request = LLMRequest(model: settings.brainModel.id, system: SystemPrompt.make(vocabulary: []),
                                 messages: [.user("Say hi in three words.")], maxTokens: 64)
        let start = Date()
        do {
            for try await event in brain.stream(request, key: settings.key(for: brain.info.id)) {
                if case .text(let t) = event, !t.trimmingCharacters(in: .whitespaces).isEmpty, report.brainFirstWord == nil {
                    report.brainFirstWord = Date().timeIntervalSince(start)
                }
            }
        } catch {
            report.error = (error as? ProviderError)?.userMessage ?? error.localizedDescription
            return report
        }

        let voice = settings.voice
        let voiceStart = Date()
        do {
            for try await chunk in voice.synthesize("Hi there, this is a quick test.", voiceID: settings.voiceChoice(for: voice),
                                                    modelID: settings.voiceModel(for: voice).id, speed: settings.speechSpeed,
                                                    key: settings.key(for: voice.info.id)) where !chunk.pcm.isEmpty {
                report.voiceFirstAudio = Date().timeIntervalSince(voiceStart)
                break
            }
        } catch {
            report.error = "Voice: " + ((error as? ProviderError)?.userMessage ?? error.localizedDescription)
        }
        return report
    }
}

/// Speaks a sample line with the current voice settings (Settings → Voice).
enum VoicePreview {
    static func play(_ text: String) {
        Brain.shared.say(text)
    }
}
