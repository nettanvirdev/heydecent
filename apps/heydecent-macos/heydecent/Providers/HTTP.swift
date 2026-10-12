import Foundation

// Shared networking for the cloud providers: one long-lived URLSession (so connections opened by
// `preconnect` are reused by the real request), a Server-Sent Events parser, a splitter for
// streams of JSON objects, and helpers that turn HTTP failures into `ProviderError`s.

/// Providers that can open their TLS/HTTP2 connection before the first real request.
/// The app calls this when the user presses the talk keys, so the request that follows a few
/// seconds later skips DNS + TCP + TLS. Fire-and-forget; a no-op when mocked (`key == nil`).
nonisolated protocol Preconnectable {
    func preconnect(key: String?)
}

nonisolated enum HTTP {
    /// The session every real provider request goes through. Ephemeral (no cookies, no disk cache),
    /// keep-alive on, HTTP/2 multiplexing to each host.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        config.httpAdditionalHeaders = ["User-Agent": "HeyDecent/1.0 (macOS)"]
        return URLSession(configuration: config)
    }()

    /// Real session for a key, the in-process mock for `nil`.
    static func session(for key: String?) -> URLSession { key == nil ? MockAPI.session : session }

    /// Opens a connection to `url`'s host on `session` without caring about the answer.
    static func warm(_ url: URL, on session: URLSession = HTTP.session) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        session.dataTask(with: request).resume()
    }

    /// Reads at most `limit` bytes of an error body from a streaming response.
    static func readBody(_ bytes: URLSession.AsyncBytes, limit: Int = 64 * 1024) async -> Data {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
        } catch {}
        return data
    }

    /// Maps a thrown error (URLError, cancellation, ProviderError) to a `ProviderError`.
    static func providerError(_ error: Error) -> ProviderError {
        if let e = error as? ProviderError { return e }
        if error is CancellationError || Task.isCancelled { return .cancelled }
        if let e = error as? URLError {
            if e.code == .cancelled { return .cancelled }
            return .network(e.localizedDescription)
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return ns.code == NSURLErrorCancelled ? .cancelled : .network(ns.localizedDescription)
        }
        return .network(error.localizedDescription)
    }

    /// Generic status → error mapping shared by the providers (they special-case on top of this).
    static func providerError(status: Int, message: String) -> ProviderError {
        switch status {
        case 400, 404, 413, 422: .badRequest(message)
        case 401: .unauthorized
        case 403: .forbidden
        case 429: .rateLimited
        case 503, 529: .overloaded
        default: .server(status, message)
        }
    }

    /// True for errors worth one quick retry (busy server or a dropped connection).
    static func isRetryable(_ error: ProviderError) -> Bool {
        switch error {
        case .overloaded, .network: true
        default: false
        }
    }

    static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func jsonData(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }
}

// MARK: - Server-Sent Events

nonisolated struct SSEEvent: Equatable, Sendable {
    /// The `event:` field, or nil when the event had none (then it's a "message").
    var event: String?
    /// `data:` lines joined with "\n".
    var data: String
}

/// Incremental SSE parser (https://html.spec.whatwg.org/multipage/server-sent-events.html).
/// Feed it bytes in pieces of any size; it returns each event when its terminating blank line
/// arrives. Handles LF, CRLF and CR line endings, comments, multi-line data and a UTF-8 BOM.
nonisolated struct SSEParser {
    private var line: [UInt8] = []
    private var lastWasCR = false
    private var event: String?
    private var dataLines: [String] = []
    private var hasData = false
    private var sawFirstByte = false

    init() {}

    mutating func push(_ byte: UInt8) -> SSEEvent? {
        if lastWasCR {
            lastWasCR = false
            if byte == 0x0A { return nil } // the LF of a CRLF
        }
        switch byte {
        case 0x0A: return endLine()
        case 0x0D: lastWasCR = true; return endLine()
        default:
            line.append(byte)
            return nil
        }
    }

    mutating func push<S: Sequence>(_ bytes: S) -> [SSEEvent] where S.Element == UInt8 {
        var out: [SSEEvent] = []
        for b in bytes { if let e = push(b) { out.append(e) } }
        return out
    }

    /// Call at end of stream: dispatches a final event that wasn't followed by a blank line.
    mutating func finish() -> SSEEvent? {
        if !line.isEmpty { _ = endLine() }
        return dispatch()
    }

    private mutating func endLine() -> SSEEvent? {
        defer { line.removeAll(keepingCapacity: true) }
        if !sawFirstByte {
            sawFirstByte = true
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        if line.isEmpty { return dispatch() }
        if line.first == UInt8(ascii: ":") { return nil } // comment
        let text = String(decoding: line, as: UTF8.self)
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(text)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": dataLines.append(String(value)); hasData = true
        default: break // id, retry: not used by these APIs
        }
        return nil
    }

    private mutating func dispatch() -> SSEEvent? {
        defer { event = nil; dataLines.removeAll(); hasData = false }
        guard hasData || event != nil else { return nil }
        return SSEEvent(event: event, data: dataLines.joined(separator: "\n"))
    }
}

// MARK: - JSON object streams

/// Splits a byte stream of JSON objects into one `Data` per top-level object. Works whether the
/// objects are newline-delimited, concatenated back to back, separated by blank keep-alive lines,
/// or wrapped in a top-level array (`[ {…}, {…} ]`). Braces inside strings are ignored.
nonisolated struct JSONObjectSplitter {
    private var buffer: [UInt8] = []
    private var depth = 0
    private var inString = false
    private var escaped = false

    init() {}

    mutating func push(_ byte: UInt8) -> Data? {
        if depth == 0 {
            // Between objects: skip whitespace, commas, array brackets and anything else stray.
            guard byte == UInt8(ascii: "{") else { return nil }
            depth = 1
            buffer.removeAll(keepingCapacity: true)
            buffer.append(byte)
            return nil
        }
        buffer.append(byte)
        if inString {
            if escaped { escaped = false }
            else if byte == UInt8(ascii: "\\") { escaped = true }
            else if byte == UInt8(ascii: "\"") { inString = false }
            return nil
        }
        switch byte {
        case UInt8(ascii: "\""): inString = true
        case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
        case UInt8(ascii: "}"), UInt8(ascii: "]"):
            depth -= 1
            if depth == 0 { return Data(buffer) }
        default: break
        }
        return nil
    }

    mutating func push<S: Sequence>(_ bytes: S) -> [Data] where S.Element == UInt8 {
        var out: [Data] = []
        for b in bytes { if let d = push(b) { out.append(d) } }
        return out
    }

    /// True if the stream ended in the middle of an object.
    var hasPartialObject: Bool { depth > 0 }
}
