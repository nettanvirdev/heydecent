import AppKit
import AVFoundation
import CryptoKit
import SwiftUI

/// What the caller wants to hear back about a turn (used by the tour to tick off steps).
struct TurnObserver {
    var onHeard: (String) -> Void = { _ in }
    var onPointed: () -> Void = {}
    /// `ok` is false when the turn failed (error shown in the bubble) or nothing was heard.
    var onFinished: (_ ok: Bool, _ pointed: Bool) -> Void = { _, _ in }
}

/// Runs a conversation turn end to end, entirely from this Mac:
/// mic → on-device speech recognition → screenshot → brain (streamed) → voice (streamed,
/// sentence by sentence) → bubble text in sync with the voice → cursor flies and circles things.
@Observable
final class Brain {
    static let shared = Brain()

    /// Live transcript while the talk keys are held.
    private(set) var liveTranscript = ""
    /// The last thing the user said or typed.
    private(set) var lastHeard = ""
    /// Recent questions and answers, newest first (shown in the notch hover panel).
    private(set) var recent: [RecentTurn] = []
    @ObservationIgnored private var replyText = ""

    @ObservationIgnored private let relay = AudioRelay()
    @ObservationIgnored private var sessionTask: Task<STTSession?, Never>?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<RawCapture?, Never>?
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var history: [LLMMessage] = []
    @ObservationIgnored private var lastTurnAt = Date.distantPast
    @ObservationIgnored private var lastFrontApp: String?
    @ObservationIgnored private var turnGeneration = 0
    @ObservationIgnored private let synthGate = AsyncGate(limit: 2)

    // Bubble sync for the reply being spoken.
    @ObservationIgnored private var utteranceCounter = 0
    @ObservationIgnored private var utterances: [Int: (display: String, spokenLength: Int)] = [:]
    @ObservationIgnored private var spokenSoFar = ""
    @ObservationIgnored private var currentPartial = ""
    @ObservationIgnored private var dictating = false

    private var settings: ProviderSettings { ProviderSettings.shared }

    // Turn timing (printed to stderr; also kept for diagnostics).
    @ObservationIgnored private var turnStart: Date?
    @ObservationIgnored private var firstAudioLogged = false
    private func mark(_ what: String) {
        guard let t = turnStart else { return }
        let ms = Int(Date().timeIntervalSince(t) * 1000)
        FileHandle.standardError.write(Data("turn +\(ms) ms  \(what)\n".utf8))
    }

    // MARK: Setup

    func start() {
        let player = SpeechPlayer.shared
        player.onProgress = { [weak self] id, chars in self?.utteranceProgress(id: id, chars: chars) }
        player.onFinished = { [weak self] id in self?.utteranceFinished(id: id) }
        player.onStarted = { [weak self] _ in
            guard let self, !self.firstAudioLogged else { return }
            self.firstAudioLogged = true
            self.mark("first audio playing")
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    Brain.shared.lastFrontApp = app.localizedName
                }
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastFrontApp = front.localizedName
        }
        prepareEars()
        ScreenCapture.warmUp()
        if KeyStore.shared.saved.contains(where: { ProviderCatalog.voice($0)?.info.needsKey == true }) { restoreVoiceChecks() }
    }

    /// Downloads/warms the on-device recognizer (first run may fetch the speech model).
    func prepareEars() {
        let ears = settings.ears
        Task.detached { try? await ears.prepare() }
    }

    // MARK: Voice turn

    /// The talk keys went down: start listening, grab the screen, open connections.
    func beginListening() {
        FileHandle.standardError.write(Data("turn: keys down\n".utf8))
        cancelTurn()
        liveTranscript = ""
        preconnect()
        let front = lastFrontApp
        captureTask = Task { await ScreenCapture.grab(frontApp: front) }
        startEars()
        startMic()
    }

    /// QA (`-pttFile`): audio comes from a file, so keep the real mic out of it.
    @ObservationIgnored var qaFeedingFile = false

    /// Starts the mic, asking for permission the first time it's needed.
    private func startMic() {
        guard !qaFeedingFile else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                if granted { DispatchQueue.main.async { AppState.shared.permissionGranted.insert(.microphone) } }
            }
        default:
            MicMonitor.shared.start()
        }
    }

    /// The talk keys came up: finish the transcript and answer it.
    func endListening(loop: [CGPoint], tourHint: String?, observer: TurnObserver = TurnObserver()) {
        let session = sessionTask
        let updates = updatesTask
        turnGeneration += 1
        let gen = turnGeneration
        turnStart = Date()
        firstAudioLogged = false
        mark("keys released")
        turnTask = Task { [self] in
            let s = await session?.value
            let text = (await s?.finish() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            mark("transcript: \"\(text)\"")
            relay.detach()
            updates?.cancel()
            guard gen == turnGeneration, !Task.isCancelled else { return }
            var said = text
            if said.isEmpty, loop.count > 3 { said = "what's this?" }
            guard !said.isEmpty else {
                observer.onFinished(false, false)
                let line = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                    ? "hmm, i didn't catch that. hold the keys and try again"
                    : "i can't hear you yet. allow the microphone for \(Brand.name) in System Settings"
                showError(line)
                return
            }
            lastHeard = said
            observer.onHeard(said)
            await runTurn(said, mode: .voice, loop: loop, speakAloud: true, tourHint: tourHint, observer: observer)
        }
    }

    /// Typed question from the text box.
    func ask(_ text: String, speakAloud: Bool, tourHint: String? = nil, observer: TurnObserver = TurnObserver()) {
        cancelTurn()
        AppState.shared.voice = .thinking
        CursorModel.shared.mode = .thinking
        CursorModel.shared.showThinking(text)
        preconnect()
        lastHeard = text
        let front = lastFrontApp
        turnStart = Date()
        firstAudioLogged = false
        turnGeneration += 1
        turnTask = Task { [self] in
            captureTask = Task { await ScreenCapture.grab(frontApp: front) }
            await runTurn(text, mode: .text, loop: [], speakAloud: speakAloud, tourHint: tourHint, observer: observer)
        }
    }

    /// Says a fixed line (no brain) with the current voice, synced to the bubble.
    func say(_ text: String, then: (() -> Void)? = nil) {
        cancelTurn()
        turnGeneration += 1
        let gen = turnGeneration
        turnTask = Task { [self] in
            beginReply()
            var parser = ReplyParser()
            for event in parser.feed(text) + parser.finish() {
                if case .segment(let seg) = event { enqueue(seg, speakAloud: true) }
            }
            await SpeechPlayer.shared.waitUntilIdle()
            guard gen == turnGeneration, !Task.isCancelled else { return }
            endReply()
            then?()
        }
    }

    /// Stops whatever is being said or thought.
    func cancelTurn() {
        turnTask?.cancel()
        turnTask = nil
        turnGeneration += 1
        SpeechPlayer.shared.stop()
        utterances = [:]
        if AppState.shared.voice == .thinking || AppState.shared.voice == .speaking {
            AppState.shared.voice = .idle
        }
    }

    /// Stops listening without answering (e.g. the keys were released into another chord).
    func cancelListening() {
        relay.detach()
        updatesTask?.cancel()
        let s = sessionTask
        Task { (await s?.value)?.cancel() }
        sessionTask = nil
        captureTask = nil
    }

    private func startEars() {
        let ears = settings.ears
        let vocabulary = settings.vocabulary
        let relay = relay
        relay.reset()
        MicMonitor.shared.bufferConsumer = { buffer in relay.push(buffer) }
        let task = Task<STTSession?, Never> {
            do {
                let session = try await ears.startSession(vocabulary: vocabulary)
                relay.attach(session)
                return session
            } catch {
                return nil
            }
        }
        sessionTask = task
        updatesTask = Task { [weak self] in
            guard let session = await task.value else { return }
            for await text in session.updates {
                guard !Task.isCancelled else { return }
                self?.liveTranscript = text
            }
        }
    }

    // MARK: QA

    /// Feeds an audio file into the current listening session as if it came from the mic
    /// (QA: `-pttFile <path>`). Plays roughly in real time.
    func feedTestAudio(_ url: URL) async {
        guard let file = try? AVAudioFile(forReading: url) else { print("qa: can't read \(url.path)"); return }
        let format = file.processingFormat
        let frames: AVAudioFrameCount = 4096
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            do { try file.read(into: buffer, frameCount: frames) } catch { return }
            if buffer.frameLength == 0 { break }
            relay.push(buffer)
            try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / format.sampleRate))
        }
    }

    // MARK: Dictation

    func beginDictation() {
        cancelTurn()
        dictating = true
        liveTranscript = ""
        startEars()
        startMic()
    }

    /// Finishes dictation and types the text where the user's cursor is.
    func endDictation(then: @escaping (Bool) -> Void) {
        guard dictating else { return }
        dictating = false
        let session = sessionTask
        let updates = updatesTask
        Task { [self] in
            let text = (await session?.value?.finish() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            relay.detach()
            updates?.cancel()
            guard !text.isEmpty else { then(false); return }
            let ok = TextInserter.insert(text)
            if !ok {
                CursorModel.shared.say("i need accessibility access to type for you. allow it in System Settings", hold: 4)
            }
            then(ok)
        }
    }

    // MARK: The turn

    private func runTurn(_ text: String, mode: TurnMode, loop: [CGPoint], speakAloud: Bool, tourHint: String?, observer: TurnObserver) async {
        let gen = turnGeneration
        let app = AppState.shared
        app.voice = .thinking
        CursorModel.shared.mode = .thinking
        CursorModel.shared.showThinking(loop.count > 3 && text == "what's this?" ? "what's this? (circled)" : text)

        // Screen
        let raw = await captureTask?.value
        captureTask = nil
        var shot: Screenshot?
        if let raw { shot = await ScreenCapture.finalize(raw, loop: loop) }
        mark(shot.map { "screenshot \($0.pixelWidth)×\($0.pixelHeight), \($0.jpeg.count / 1024) KB" } ?? "no screenshot")
        guard gen == turnGeneration, !Task.isCancelled else { return }

        // Request
        if Date().timeIntervalSince(lastTurnAt) > 15 * 60 { history = [] }
        let brain = settings.brain
        let model = settings.brainModel
        let context = SystemPrompt.context(screenshot: shot, mode: mode, tourHint: tourHint, drewLoop: loop.count > 3)
        var parts: [LLMPart] = []
        if let shot, model.supportsImages {
            parts.append(.image(shot.jpeg, mediaType: "image/jpeg"))
            if let closeUp = shot.closeUp { parts.append(.image(closeUp, mediaType: "image/jpeg")) }
        }
        parts.append(.text(context + "\n\n" + text))
        let request = LLMRequest(
            model: model.id,
            system: SystemPrompt.make(vocabulary: settings.vocabulary),
            messages: history + [LLMMessage(role: .user, parts: parts)],
            maxTokens: mode == .voice ? 700 : 1400
        )

        var parser = ReplyParser()
        var started = false
        var pointed = false
        var refused = false
        func handle(_ events: [ReplyEvent]) {
            for event in events {
                switch event {
                case .segment(let seg):
                    if !started {
                        started = true
                        beginReply()
                    }
                    enqueue(seg, speakAloud: speakAloud)
                case .point(let tag):
                    mark("point \(tag.label)")
                    if let shot, shot.canPoint {
                        point(at: tag, in: shot)
                        pointed = true
                        observer.onPointed()
                    }
                }
            }
        }

        do {
            for try await event in brain.stream(request, key: settings.key(for: brain.info.id)) {
                guard gen == turnGeneration, !Task.isCancelled else { return }
                switch event {
                case .text(let t):
                    if !started, parser.raw.isEmpty { mark("first words from \(model.id)") }
                    handle(parser.feed(t))
                case .refusal: refused = true
                case .done: break
                }
            }
            handle(parser.finish())
        } catch {
            guard gen == turnGeneration, !Task.isCancelled else { return }
            let message = (error as? ProviderError)?.userMessage ?? "something went wrong. try again"
            if started { await SpeechPlayer.shared.waitUntilIdle() }
            showError(message.isEmpty ? "stopped" : message)
            observer.onFinished(false, pointed)
            return
        }
        if refused, !started {
            handle([.segment(ReplySegment(display: "i'd rather not help with that one, sorry.", spoken: "i'd rather not help with that one, sorry."))])
        }
        if !started {
            handle([.segment(ReplySegment(display: "hmm, i'm not sure what to say to that.", spoken: "hmm, i'm not sure what to say to that."))])
        }

        recent.insert(RecentTurn(question: text, answer: replyText), at: 0)
        if recent.count > 20 { recent.removeLast(recent.count - 20) }

        // Remember the exchange (text only; screenshots aren't kept).
        history.append(.user(context + "\n\n" + text))
        history.append(.assistant(parser.raw.isEmpty ? "…" : parser.raw))
        if history.count > 16 { history.removeFirst(history.count - 16) }
        lastTurnAt = Date()

        await SpeechPlayer.shared.waitUntilIdle()
        guard gen == turnGeneration, !Task.isCancelled else { return }
        endReply()
        observer.onFinished(true, pointed)
    }

    // MARK: Speaking + bubble

    private func beginReply() {
        replyText = ""
        spokenSoFar = ""
        currentPartial = ""
        utterances = [:]
        AppState.shared.voice = .speaking
        CursorModel.shared.mode = .pointer
    }

    private func enqueue(_ seg: ReplySegment, speakAloud: Bool) {
        replyText = replyText.isEmpty ? seg.display : replyText + " " + seg.display
        utteranceCounter += 1
        let id = utteranceCounter
        utterances[id] = (seg.display, max(1, seg.spoken.count))
        let audio: AsyncThrowingStream<TTSChunk, Error>
        if speakAloud, !seg.spoken.isEmpty, canSpeak {
            audio = synthesize(seg.spoken)
        } else {
            // Silent: reveal at a reading pace instead of a voice.
            audio = Self.silence(seconds: speakAloud && canSpeak ? 0.15 : Self.readingTime(seg.display))
        }
        SpeechPlayer.shared.play(id: id, text: seg.spoken.isEmpty ? seg.display : seg.spoken, audio: audio)
    }

    private func utteranceProgress(id: Int, chars: Int) {
        guard let u = utterances[id] else { return }
        let fraction = min(1, Double(chars) / Double(u.spokenLength))
        // Reveal whole words of the display text in proportion to what's been spoken.
        let words = u.display.split(separator: " ", omittingEmptySubsequences: true)
        let count = Int((Double(words.count) * fraction).rounded(.up))
        currentPartial = words.prefix(count).joined(separator: " ")
        refreshBubble()
    }

    private func utteranceFinished(id: Int) {
        guard let u = utterances.removeValue(forKey: id) else { return }
        spokenSoFar = spokenSoFar.isEmpty ? u.display : spokenSoFar + " " + u.display
        currentPartial = ""
        refreshBubble()
    }

    private func refreshBubble() {
        var text = currentPartial.isEmpty ? spokenSoFar : (spokenSoFar.isEmpty ? currentPartial : spokenSoFar + " " + currentPartial)
        // Keep the bubble small: show the tail once it gets long.
        if text.count > 260, let cut = text.dropFirst(text.count - 240).firstIndex(of: " ") {
            text = "…" + text[cut...]
        }
        guard !text.isEmpty else { return }
        CursorModel.shared.showReply(text)
    }

    private func endReply() {
        if AppState.shared.voice == .speaking || AppState.shared.voice == .thinking { AppState.shared.voice = .idle }
        CursorModel.shared.mode = .pointer
        CursorModel.shared.hideReply(after: 3.5)
    }

    private func showError(_ message: String) {
        CursorModel.shared.hideThinking()
        AppState.shared.voice = .idle
        CursorModel.shared.mode = .pointer
        CursorModel.shared.say(message, hold: 5)
    }

    private func point(at tag: PointTag, in shot: Screenshot) {
        let center = shot.overlayPoint(x: tag.x, y: tag.y)
        let r = min(220, max(14, shot.overlayLength(tag.radius)))
        let label = tag.label.isEmpty ? "here" : tag.label
        CursorModel.shared.draw(around: center, radius: CGSize(width: r * 1.15, height: r * 0.85), label: label)
    }

    /// The voice can speak right now (has a key and isn't known to be failing for it).
    private var canSpeak: Bool {
        let voice = settings.voice
        return settings.voiceAvailable && !voiceIsBroken(voice.info.id, key: settings.key(for: voice.info.id))
    }

    /// How long a piece of text takes to read, for revealing it without a voice.
    private static func readingTime(_ text: String) -> Double {
        min(4, 0.18 + Double(text.split(separator: " ").count) * 0.07)
    }

    /// Voice audio for one segment. If the cloud voice fails before any sound (bad key, no credits,
    /// before producing any sound (no key, out of credits, offline…).
    /// Cloud voices that failed for an account reason (bad key, no credits, blocked), remembered
    /// by a fingerprint of the key (never the key itself) so we stop asking until the key changes.
    @ObservationIgnored private var brokenVoices: [String: String] = UserDefaults.standard.dictionary(forKey: "voice.broken") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(brokenVoices, forKey: "voice.broken") }
    }

    private static func fingerprint(_ id: ProviderID, _ key: String) -> String {
        let digest = SHA256.hash(data: Data((id.rawValue + ":" + key).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func voiceIsBroken(_ id: ProviderID, key: String?) -> Bool {
        guard let key else { return false }
        return brokenVoices[Self.fingerprint(id, key)] != nil
    }

    /// Shows remembered voice failures in Settings (called at launch).
    private func restoreVoiceChecks() {
        for provider in ProviderCatalog.voices where provider.info.needsKey {
            if let key = KeyStore.shared.key(for: provider.info.id), let message = brokenVoices[Self.fingerprint(provider.info.id, key)] {
                KeyStore.shared.checks[provider.info.id] = .invalid(message)
            }
        }
    }

    /// Forget a remembered failure so the next sentence tries the cloud voice again.
    func retryVoice(_ id: ProviderID) {
        if let key = KeyStore.shared.key(for: id) { brokenVoices[Self.fingerprint(id, key)] = nil }
        KeyStore.shared.checks[id] = nil
    }

    private func markVoiceBroken(_ id: ProviderID, key: String?, error: Error) {
        guard let key, let e = error as? ProviderError else { return }
        switch e {
        case .unauthorized, .forbidden, .unavailable:
            brokenVoices[Self.fingerprint(id, key)] = e.userMessage
            KeyStore.shared.checks[id] = .invalid(e.userMessage)
            print("voice: \(id.rawValue) disabled for this key: \(e.userMessage)")
        default:
            break
        }
    }

    private func synthesize(_ text: String) -> AsyncThrowingStream<TTSChunk, Error> {
        let voice = settings.voice
        let key = settings.key(for: voice.info.id)
        let voiceID = settings.voiceChoice(for: voice)
        let modelID = settings.voiceModel(for: voice).id
        let speed = settings.speechSpeed
        let gate = synthGate
        let pause = Self.readingTime(text)
        return AsyncThrowingStream { continuation in
            let task = Task {
                await gate.acquire()
                defer { Task { await gate.release() } }
                var gotAudio = false
                do {
                    for try await chunk in voice.synthesize(text, voiceID: voiceID, modelID: modelID, speed: speed, key: key) {
                        gotAudio = true
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled { continuation.finish(); return }
                    guard !gotAudio else {
                        continuation.finish(throwing: error)
                        return
                    }
                    // No sound at all: remember why (shown in Settings) and let the text read at its own pace.
                    await MainActor.run { Brain.shared.markVoiceBroken(voice.info.id, key: key, error: error) }
                    print("voice: \(voice.info.name) failed (\(error)); showing text only")
                    let rate = 24_000.0
                    continuation.yield(TTSChunk(pcm: Data(count: Int(rate * pause) * 2), sampleRate: rate))
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A short silent clip, used to pace text reveal when not speaking aloud.
    private static func silence(seconds: Double) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { c in
            let rate = 24_000.0
            c.yield(TTSChunk(pcm: Data(count: Int(rate * seconds) * 2), sampleRate: rate))
            c.finish()
        }
    }

    private func preconnect() {
        // Open the output device now; AirPods can take most of a second to start.
        SpeechPlayer.shared.warmUp()
        let brain = settings.brain
        if let p = brain as? Preconnectable { p.preconnect(key: settings.key(for: brain.info.id)) }
        let voice = settings.voice
        if let p = voice as? Preconnectable { p.preconnect(key: settings.key(for: voice.info.id)) }
        let ears = settings.ears
        if let p = ears as? Preconnectable { p.preconnect(key: settings.key(for: ears.info.id)) }
    }
}

// MARK: - Helpers

/// Forwards mic buffers to the speech session, holding the first ones until the session is ready.
nonisolated final class AudioRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var target: STTSession?
    private var pending: [AVAudioPCMBuffer] = []
    private var active = false

    func reset() {
        lock.lock(); defer { lock.unlock() }
        target = nil
        pending = []
        active = true
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard active else { lock.unlock(); return }
        if let target {
            lock.unlock()
            target.append(buffer)
            return
        }
        if pending.count < 400, let copy = buffer.copy() as? AVAudioPCMBuffer { pending.append(copy) }
        lock.unlock()
    }

    func attach(_ session: STTSession) {
        lock.lock()
        guard active else { lock.unlock(); return }
        let early = pending
        pending = []
        target = session
        lock.unlock()
        for b in early { session.append(b) }
    }

    func detach() {
        lock.lock(); defer { lock.unlock() }
        active = false
        target = nil
        pending = []
    }
}

/// A tiny async semaphore (limits how many sentences synthesize at once).
actor AsyncGate {
    private let limit: Int
    private var inUse = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if inUse < limit {
            inUse += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            inUse = max(0, inUse - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// One question and its answer, for the notch hover panel.
struct RecentTurn: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var answer: String
    var date = Date()
}
