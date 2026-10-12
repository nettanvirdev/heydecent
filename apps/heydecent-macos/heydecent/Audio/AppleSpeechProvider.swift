import AVFoundation
import Foundation
import Speech
import os

/// On-device speech recognition (en-US).
///
/// Primary path: the Speech framework's `SpeechAnalyzer` + `SpeechTranscriber` (macOS 26+), which runs
/// entirely on device, needs no speech-recognition authorization prompt, streams volatile (partial)
/// results and finalizes in well under 100 ms. Fallback (locale/model unavailable): `SFSpeechRecognizer`
/// with `requiresOnDeviceRecognition`, which does need the user's speech-recognition authorization.
nonisolated struct AppleSpeechProvider: STTProvider {
    var info: ProviderInfo { ProviderInfo(id: .appleSpeech, name: "Apple Speech", role: .ears, blurb: "On-device speech recognition. Nothing leaves your Mac.", needsKey: false) }

    /// Installs the en-US model if needed (first run downloads it) and warms the recognizer.
    /// Cheap after the first call.
    func prepare() async throws { try await engine.prepare() }

    /// Returns immediately once prepared; audio appended before the analyzer is running is queued.
    func startSession(vocabulary: [String]) async throws -> STTSession {
        try await engine.startSession(vocabulary: vocabulary)
    }

    var engine: AppleSpeechEngine = .shared

    /// A provider with its own engine (no shared warm analyzer) — for benchmarking settings.
    static func fresh() -> AppleSpeechProvider {
        var p = AppleSpeechProvider()
        p.engine = AppleSpeechEngine()
        return p
    }
}

/// Owns model installation, the analyzer audio format and a pre-warmed analyzer for the next session.
actor AppleSpeechEngine {
    static let shared = AppleSpeechEngine()
    static let locale = Locale(identifier: "en-US")

    enum Mode { case analyzer, legacy }

    private(set) var mode: Mode?
    private var analyzerLocale: Locale?
    private var analyzerFormat: AVAudioFormat?
    private var spare: (SpeechTranscriber, SpeechAnalyzer)?
    private var preparing: Task<Void, Error>?

    func prepare() async throws {
        if mode != nil { return }
        if let preparing { return try await preparing.value }
        let task = Task { try await self.doPrepare() }
        preparing = task
        defer { preparing = nil }
        try await task.value
    }

    private func doPrepare() async throws {
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Self.locale) {
            let probe = Self.makeTranscriber(locale)
            // First run downloads the en-US model (system-managed, shared with other apps). A failed
            // download throws and leaves `mode` unset so the next prepare() retries.
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                    try await request.downloadAndInstall()
                }
            } catch {
                throw ProviderError.unavailable("i couldn't download the speech model. check your connection and try again")
            }
            if !(await AssetInventory.reservedLocales).contains(where: { $0.identifier == locale.identifier }) {
                _ = try? await AssetInventory.reserve(locale: locale)
            }
            if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe]) {
                analyzerLocale = locale
                analyzerFormat = format
                mode = .analyzer
                spare = try? await makeAnalyzer()
                return
            }
        }
        try await LegacySpeechSession.prepare(locale: Self.locale)
        mode = .legacy
    }

    func startSession(vocabulary: [String]) async throws -> STTSession {
        try await prepare()
        switch mode {
        case .analyzer:
            guard let analyzerFormat else { throw ProviderError.unavailable("speech recognition isn't ready yet") }
            let pair: (SpeechTranscriber, SpeechAnalyzer)
            if let spare {
                pair = spare
                self.spare = nil
            } else {
                pair = try await makeAnalyzer()
            }
            let session = AnalyzerSession(transcriber: pair.0, analyzer: pair.1, format: analyzerFormat, vocabulary: vocabulary)
            // Warm the next one while this session runs.
            Task { await self.refillSpare() }
            return session
        case .legacy, nil:
            return try LegacySpeechSession(locale: Self.locale, vocabulary: vocabulary)
        }
    }

    private func refillSpare() async {
        guard spare == nil else { return }
        spare = try? await makeAnalyzer()
    }

    private func makeAnalyzer() async throws -> (SpeechTranscriber, SpeechAnalyzer) {
        guard let analyzerLocale else { throw ProviderError.unavailable("speech recognition isn't ready yet") }
        let transcriber = Self.makeTranscriber(analyzerLocale)
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
        return (transcriber, analyzer)
    }

    /// `.fastResults` streams partials sooner and finalizes quickly, possibly at some cost in accuracy.
    /// Settable for benchmarking (`-selftest stt-bench`).
    /// Off by default: on our benchmark it cut word errors by about a third at the same finish time.
    nonisolated(unsafe) static var useFastResults = false

    private static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [],
                          reportingOptions: useFastResults ? [.volatileResults, .fastResults] : [.volatileResults],
                          attributeOptions: [])
    }
}

// MARK: - SpeechAnalyzer session

nonisolated final class AnalyzerSession: STTSession, @unchecked Sendable {
    let updates: AsyncStream<String>

    private struct State {
        var converter: PCMStreamConverter
        var finished = false
        var finalized = ""
        var volatile = ""
        var lastYielded = ""
    }

    private let state: OSAllocatedUnfairLock<State>
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let updatesContinuation: AsyncStream<String>.Continuation
    private let analyzer: SpeechAnalyzer
    private var setupTask: Task<Void, Error>!
    private var resultsTask: Task<Void, Never>!

    init(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer, format: AVAudioFormat, vocabulary: [String]) {
        self.analyzer = analyzer
        state = OSAllocatedUnfairLock(initialState: State(converter: PCMStreamConverter(outputFormat: format)))
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        (updates, updatesContinuation) = AsyncStream<String>.makeStream()

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.handle(text: String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {}
        }
        setupTask = Task {
            let words = vocabulary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !words.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = words
                try? await analyzer.setContext(context)
            }
            try await analyzer.start(inputSequence: stream)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let converted: AVAudioPCMBuffer? = state.withLock { s in
            guard !s.finished else { return nil }
            return s.converter.convert(buffer)
        }
        if let converted { input.yield(AnalyzerInput(buffer: converted)) }
    }

    func finish() async -> String {
        let tail: AVAudioPCMBuffer?? = state.withLock { s in
            guard !s.finished else { return .none }
            s.finished = true
            return .some(s.converter.flush())
        }
        guard case .some(let flushed) = tail else { return transcript() }
        if let flushed { input.yield(AnalyzerInput(buffer: flushed)) }
        input.finish()

        let analyzer = self.analyzer
        let setupTask = self.setupTask!
        let resultsTask = self.resultsTask!
        let completed = await AudioAsync.withTimeout(seconds: 3) {
            _ = try? await setupTask.value
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            await resultsTask.value
        }
        if !completed { await analyzer.cancelAndFinishNow() }
        updatesContinuation.finish()
        return transcript()
    }

    func cancel() {
        let wasRunning = state.withLock { s in
            defer { s.finished = true }
            return !s.finished
        }
        guard wasRunning else { return }
        input.finish()
        updatesContinuation.finish()
        let analyzer = self.analyzer
        setupTask.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }

    private func transcript() -> String {
        state.withLock { Self.join($0.finalized, $0.volatile) }
    }

    /// Joins transcript pieces with a single space where neither side brings its own.
    private static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }

    private func handle(text: String, isFinal: Bool) {
        let update: String? = state.withLock { s in
            if isFinal {
                s.finalized = Self.join(s.finalized, text)
                s.volatile = ""
            } else {
                s.volatile = text
            }
            let full = Self.join(s.finalized, s.volatile)
            guard full != s.lastYielded else { return nil }
            s.lastYielded = full
            return full
        }
        if let update { updatesContinuation.yield(update) }
    }
}

// MARK: - SFSpeechRecognizer fallback

nonisolated final class LegacySpeechSession: STTSession, @unchecked Sendable {
    let updates: AsyncStream<String>

    private struct State {
        var latest = ""
        var finished = false
        var done = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let recognizer: SFSpeechRecognizer
    private var task: SFSpeechRecognitionTask?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let updatesContinuation: AsyncStream<String>.Continuation

    static func prepare(locale: Locale) async throws {
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            status = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
            }
        }
        guard status == .authorized else {
            throw ProviderError.unavailable("i need Speech Recognition access. turn it on in System Settings → Privacy & Security → Speech Recognition")
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw ProviderError.unavailable("on-device speech recognition isn't available on this Mac")
        }
    }

    init(locale: Locale, vocabulary: [String]) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw ProviderError.unavailable("speech recognition isn't available right now")
        }
        self.recognizer = recognizer
        (updates, updatesContinuation) = AsyncStream<String>.makeStream()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = vocabulary
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handle(result: result, error: error)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !state.withLock({ $0.finished }), let copy = PCMStreamConverter.copy(buffer) else { return }
        request.append(copy)
    }

    func finish() async -> String {
        let first = state.withLock { s in
            defer { s.finished = true }
            return !s.finished
        }
        if first { request.endAudio() }
        _ = await AudioAsync.withTimeout(seconds: 3) {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let resumeNow = self.state.withLock { s in
                    if s.done { return true }
                    s.waiters.append(cont)
                    return false
                }
                if resumeNow { cont.resume() }
            }
        }
        task?.cancel()
        markDone()
        return state.withLock { $0.latest }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        state.withLock { $0.finished = true }
        task?.cancel()
        markDone()
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
            state.withLock { $0.latest = text }
            updatesContinuation.yield(text)
            if result.isFinal { markDone() }
        }
        if error != nil { markDone() }
    }

    private func markDone() {
        let waiters: [CheckedContinuation<Void, Never>]? = state.withLock { s in
            guard !s.done else { return nil }
            s.done = true
            defer { s.waiters = [] }
            return s.waiters
        }
        guard let waiters else { return }
        updatesContinuation.finish()
        waiters.forEach { $0.resume() }
    }
}

// MARK: - Helpers

nonisolated enum AudioAsync {
    /// Runs `operation`, giving up waiting after `seconds` (the operation is cancelled but not awaited).
    /// Returns true if it completed in time.
    static func withTimeout(seconds: Double, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: nil)
        @Sendable func resolve(_ value: Bool) {
            let cont = gate.withLock { c -> CheckedContinuation<Bool, Never>? in
                defer { c = nil }
                return c
            }
            cont?.resume(returning: value)
        }
        return await withCheckedContinuation { cont in
            gate.withLock { $0 = cont }
            let work = Task { await operation(); resolve(true) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                resolve(false)
                work.cancel()
            }
        }
    }
}
