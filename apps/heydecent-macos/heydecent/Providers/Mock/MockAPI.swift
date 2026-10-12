import Foundation

/// In-process fake of the provider APIs. `MockAPI.session` answers api.anthropic.com and
/// api.elevenlabs.io with the same wire formats as the real services (status codes, headers,
/// SSE, JSON object streams, error JSON), so the real clients run end to end without a key or
/// a network. Requests to any other host fall through to the network as usual.
nonisolated enum MockAPI {
    static let hosts: Set<String> = ["api.anthropic.com", "api.elevenlabs.io", "api.groq.com"]

    /// A URLSession whose requests to the mocked hosts are answered in-process.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self] + (config.protocolClasses ?? [])
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// A request the mock received (kept for the self-test; the last 32).
    struct Captured: Sendable {
        var method: String
        var url: URL
        /// Header names lowercased.
        var headers: [String: String]
        var body: Data

        var json: [String: Any]? { HTTP.json(body) }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [Captured] = []

    static func record(_ request: Captured) {
        lock.withLock {
            log.append(request)
            if log.count > 32 { log.removeFirst(log.count - 32) }
        }
    }

    /// Requests received so far, oldest first, optionally only those whose path contains `path`.
    static func captured(path: String? = nil) -> [Captured] {
        lock.withLock { log.filter { path == nil || $0.url.path.contains(path!) } }
    }

    static func clearCaptured() { lock.withLock { log.removeAll() } }

    nonisolated(unsafe) private static var cancelled = 0
    /// How many mocked loads the client cancelled before they finished (URLProtocol.stopLoading).
    static var cancelledLoads: Int { lock.withLock { cancelled } }
    static func noteCancelled() { lock.withLock { cancelled += 1 } }
}

// MARK: - Request / connection plumbing

/// What a mock handler sees.
nonisolated struct MockRequest: Sendable {
    var method: String
    var url: URL
    var headers: [String: String]
    var body: Data

    var path: String { url.path }
    func header(_ name: String) -> String? { headers[name.lowercased()] }
    var json: [String: Any]? { HTTP.json(body) }
    func query(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// Thread-safe handle a handler writes its response through. All writes after the client cancels
/// are dropped; `sleep` returns false once cancelled so handlers can stop early.
nonisolated final class MockConnection: @unchecked Sendable {
    private let lock = NSLock()
    private weak var proto: MockURLProtocol?
    private var cancelled = false
    private var finished = false
    private var responded = false

    init(_ proto: MockURLProtocol) { self.proto = proto }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let wasActive = lock.withLock { () -> Bool in
            defer { cancelled = true }
            return !cancelled && !finished
        }
        if wasActive { MockAPI.noteCancelled() }
    }

    /// Calls `body` with the client unless cancelled/finished. `mark` runs under the lock first
    /// (to flip state flags) and can veto the call by returning false. The client itself is called
    /// outside the lock so a re-entrant `stopLoading` can never deadlock.
    private func withClient(mark: (MockConnection) -> Bool = { _ in true }, _ body: (URLProtocol, URLProtocolClient) -> Void) {
        let target: (MockURLProtocol, URLProtocolClient)? = lock.withLock {
            guard !cancelled, !finished, let proto, let client = proto.client, mark(self) else { return nil }
            return (proto, client)
        }
        guard let target else { return }
        body(target.0, target.1)
    }

    func respond(_ status: Int, headers: [String: String] = [:]) {
        withClient(mark: { c in
            if c.responded { return false }
            c.responded = true
            return true
        }) { proto, client in
            guard let url = proto.request.url else { return }
            var h = headers
            h["request-id"] = h["request-id"] ?? "req_mock_\(UUID().uuidString.prefix(12).lowercased())"
            h["date"] = HTTPDateFormatter.string(Date())
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: h)!
            client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
    }

    func send(_ data: Data) {
        guard !data.isEmpty else { return }
        withClient { proto, client in client.urlProtocol(proto, didLoad: data) }
    }

    func send(_ string: String) { send(Data(string.utf8)) }

    func finish() {
        withClient(mark: { c in c.finished = true; return true }) { proto, client in
            client.urlProtocolDidFinishLoading(proto)
        }
    }

    func fail(_ error: Error) {
        withClient(mark: { c in c.finished = true; return true }) { proto, client in
            client.urlProtocol(proto, didFailWithError: error)
        }
    }

    /// One-shot JSON response.
    func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) {
        var h = headers
        h["content-type"] = "application/json"
        respond(status, headers: h)
        send(HTTP.jsonData(object))
        finish()
    }

    /// Sleeps in small steps; false if the request was cancelled meanwhile.
    @discardableResult
    func sleep(_ seconds: Double) -> Bool {
        var remaining = seconds
        while remaining > 0 {
            if isCancelled { return false }
            let step = min(remaining, 0.01)
            Thread.sleep(forTimeInterval: step)
            remaining -= step
        }
        return !isCancelled
    }
}

nonisolated private enum HTTPDateFormatter {
    static func string(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: date)
    }
}

/// Routes requests for the mocked hosts to their handlers, each on its own thread so pacing
/// (sleeps between SSE events) never blocks the loading thread.
nonisolated final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    private var connection: MockConnection?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host?.lowercased() else { return false }
        return MockAPI.hosts.contains(host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let connection = MockConnection(self)
        self.connection = connection
        var headers: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = v }
        let mock = MockRequest(method: request.httpMethod ?? "GET", url: request.url!, headers: headers,
                               body: Self.body(of: request))
        MockAPI.record(MockAPI.Captured(method: mock.method, url: mock.url, headers: headers, body: mock.body))
        let thread = Thread {
            switch mock.url.host?.lowercased() {
            case "api.anthropic.com": MockAnthropic.handle(mock, connection)
            case "api.elevenlabs.io": MockElevenLabs.handle(mock, connection)
            case "api.groq.com": MockGroq.handle(mock, connection)
            default: connection.fail(URLError(.unsupportedURL))
            }
        }
        thread.name = "MockAPI \(mock.method) \(mock.path)"
        thread.start()
    }

    override func stopLoading() {
        connection?.cancel()
    }

    /// URLSession moves `httpBody` into `httpBodyStream` before protocols see it.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}
