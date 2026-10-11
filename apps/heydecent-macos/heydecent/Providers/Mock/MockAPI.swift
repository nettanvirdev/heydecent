import Foundation

// STUB — replaced by the real implementation: a URLProtocol that answers for
// api.anthropic.com and api.elevenlabs.io exactly like the real APIs (SSE / NDJSON).
enum MockAPI {
    /// A URLSession whose requests are answered in-process by the mock.
    static let session: URLSession = URLSession(configuration: .ephemeral)
}
