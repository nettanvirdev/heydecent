import Foundation

// STUB — replaced by the real implementation (Messages API over SSE, mocked when key == nil).
nonisolated struct AnthropicProvider: LLMProvider {
    var info: ProviderInfo {
        ProviderInfo(id: .anthropic, name: "Anthropic", role: .brain, blurb: "Claude models.", needsKey: true,
                     keyPlaceholder: "sk-ant-…", keyURL: URL(string: "https://console.anthropic.com/settings/keys"), host: "api.anthropic.com")
    }
    var models: [LLMModel] { [LLMModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", detail: "Fastest", speed: .fastest)] }
    var defaultModelID: String { "claude-haiku-5-5" }
    func stream(_ request: LLMRequest, key: String?) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { c in c.yield(.text("stub reply")); c.yield(.done(stopReason: "end_turn", inputTokens: nil, outputTokens: nil)); c.finish() }
    }
    func validate(key: String) async -> KeyCheck { .valid }
}
