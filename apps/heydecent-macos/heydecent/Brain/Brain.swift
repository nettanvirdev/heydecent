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
    /// Recent questions and answers from the main session, newest first (shown in the notch hover panel).
    var recent: [RecentTurn] { SessionStore.shared.recentTurns(limit: 20) }
    @ObservationIgnored private var replyText = ""
    /// The current reply belongs to a main-session turn (shown live in the conversation view).
    @ObservationIgnored private var recordingTurn = false

    @ObservationIgnored private let relay = AudioRelay()
    @ObservationIgnored private var sessionTask: Task<STTSession?, Never>?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<RawCapture?, Never>?
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var lastFrontApp: String?
    @ObservationIgnored private var turnGeneration = 0
    @ObservationIgnored private let synthGate = AsyncGate(limit: 2)

    // Bubble sync for the reply being spoken.
    @ObservationIgnored private var utteranceCounter = 0
    @ObservationIgnored private var utterances: [Int: (display: String, spokenLength: Int)] = [:]
    /// Marks waiting for their sentence to start playing (a tag comes right before the words about it).
    @ObservationIgnored private var marksForUtterance: [Int: [PointTag]] = [:]
    @ObservationIgnored private var markShot: Screenshot?
    @ObservationIgnored private var lastUtteranceID: Int?
    /// This answer's sentences in order, to match a mark to the sentence that mentions it.
    @ObservationIgnored private var turnSentences: [(id: Int, text: String)] = []
    /// At most this many marks per answer.
    static let maxMarks = 6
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
        // The user's Shortcuts, so the brain knows what it can run.
        UserShortcuts.shared.refreshIfStale()
        // The Mac's specs, read once now so asking about them is instant.
        MacBasics.warmUp()
        // Connect the user's tool servers in the background so voice answers can use them.
        ToolRegistry.shared.connectIdle()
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
        CursorModel.shared.hideBubble()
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
        marksForUtterance = [:]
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
        CursorModel.shared.hideBubble()

        // Screen
        let raw = await captureTask?.value
        captureTask = nil
        var shot: Screenshot?
        if let raw { shot = await ScreenCapture.finalize(raw, loop: loop) }
        mark(shot.map { "screenshot \($0.pixelWidth)×\($0.pixelHeight), \($0.jpeg.count / 1024) KB" } ?? "no screenshot")
        guard gen == turnGeneration, !Task.isCancelled else { return }

        // Request: memory notes + summary, the main session's history (cached), then this turn.
        let store = SessionStore.shared
        let history = Self.wireHistory(store.main.live)
        let memory = SystemPrompt.memory(summary: store.main.summary)
        let brain = settings.brain
        let model = settings.brainModel
        let control = ComputerControl.shared
        control.beginTurn(userText: text, shot: shot)
        let canControl = control.available && shot?.canPoint == true
        let context = SystemPrompt.context(screenshot: shot, mode: mode, tourHint: tourHint, drewLoop: loop.count > 3,
                                           agentTools: ToolRegistry.shared.summary, agentRuns: AgentRunner.shared.contextLines(),
                                           control: canControl ? control.turnContext : nil)
        var parts: [LLMPart] = []
        let lastDid = store.main.live.last(where: { $0.role == .assistant })?.actions ?? []
        if let shot, model.supportsImages {
            parts.append(.image(shot.jpeg, mediaType: "image/jpeg"))
            if let closeUp = shot.closeUp { parts.append(.image(closeUp, mediaType: "image/jpeg")) }
        }
        parts.append(.text(context + "\n\n" + (lastDid.isEmpty ? "" : Self.didLine(lastDid) + "\n") + text))
        var request = LLMRequest(
            model: model.id,
            system: SystemPrompt.make(vocabulary: settings.vocabulary),
            messages: history + [LLMMessage(role: .user, parts: parts)],
            // Room for an agent hand-off tag with a full task description.
            maxTokens: mode == .voice ? 1000 : 1600,
            memory: memory,
            cacheThrough: history.isEmpty ? nil : history.count - 1,
            // The user's connected tools, for quick lookups inside this answer, and the Mac itself.
            tools: ToolRegistry.shared.readyTools() + control.basicTools + (canControl ? control.tools : [])
        )
        // Lots of the user's tools: keep the rarely needed ones out of view until a tool search finds them,
        // so the request stays small and fast. The search tool, skills and the Mac stay loaded.
        let search = Self.searchTool(in: request.tools)
        let optional = request.tools.filter {
            !$0.qualifiedName.hasPrefix("mac__") && $0.serverID != SkillLibrary.serverID && $0.qualifiedName != search?.qualifiedName
        }
        if optional.count > Self.deferAbove {
            // The servers this question is about stay fully loaded (no search step); only the rest wait.
            let relevant = Self.relevantServers(for: text, among: optional)
            request.deferredTools = Set(optional.filter { !relevant.contains($0.serverID) }.map(\.qualifiedName))
        }
        mark("tools offered: \(request.tools.count)\(request.deferredTools.isEmpty ? "" : ", \(request.deferredTools.count) on demand")")
        // How-to for an app, or something that changes (versions, prices): search before answering.
        if Self.needsLookup(text), let search = Self.searchTool(in: request.tools) {
            request.forceToolName = search.qualifiedName
            mark("looking it up first with \(search.qualifiedName)")
        }
        if canControl { mark("mac tools on") } else if ControlSettings.mode != .off {
            mark("mac tools off: \(!AXIsProcessTrusted() ? "no Accessibility" : shot == nil ? "no screenshot" : "screen can't be drawn on")")
        }
        store.appendToMain(ChatEntry(role: .user, text: text, wire: context + "\n\n" + text, via: mode == .voice ? "voice" : "text"))
        recordingTurn = true
        defer { recordingTurn = false; store.streamingReply = nil }

        var parser = ReplyParser()
        var started = false
        var pointed = false
        var pendingMarks: [PointTag] = []
        var markCount = 0
        markShot = shot
        turnSentences = []
        // Marks are placed in order: never on a sentence before the last placed one.
        var markFloor = 0
        var refused = false
        var delegated = 0
        // With the Mac tools on, what's written before the first tool call waits: if it only leads into instant
        // actions ("pausing, then skipping ahead. paused and skipped."), it's dropped and only the result after
        // them is said. A long reply (a real answer) is said as it comes.
        var holding = canControl || !SkillLibrary.shared.enabledSkills.isEmpty
        var held: [ReplySegment] = []
        /// Dropped words' place in the raw reply, to cut them from what's saved.
        var droppedRaw: [Range<Int>] = []
        func flushHeld() {
            holding = false
            let segments = held
            held = []
            for seg in segments { speak(seg) }
        }
        var saidSentences: Set<String> = []
        func speak(_ seg: ReplySegment) {
            // The same sentence again (before and after a tool call): once is enough.
            let key = seg.display.lowercased().filter { $0.isLetter || $0.isNumber }
            if key.count > 12 {
                guard !saidSentences.contains(key) else { mark("skipped repeat: \(seg.display)"); return }
                saidSentences.insert(key)
            }
            if !started {
                started = true
                beginReply()
            }
            let id = enqueue(seg, speakAloud: speakAloud)
            turnSentences.append((id, seg.display.lowercased()))
            // A tag right before these words belongs to them.
            if !pendingMarks.isEmpty {
                marksForUtterance[id, default: []] += pendingMarks
                pendingMarks = []
                markFloor = turnSentences.count - 1
            }
        }
        func handle(_ events: [ReplyEvent]) {
            for event in events {
                switch event {
                case .segment(let seg):
                    if holding {
                        held.append(seg)
                        if held.reduce(0, { $0 + $1.display.count }) > 280 { flushHeld() }
                    } else {
                        speak(seg)
                    }
                case .remember(let file, let note):
                    mark("remember \(file)")
                    MemoryFile(key: file)?.remember(note)
                case .delegate(let title, let task):
                    guard delegated < 2 else { break }
                    delegated += 1
                    mark("agent \(title)")
                    AgentRunner.shared.start(title: title, task: task)
                case .point(let tag):
                    mark("\(tag.shape.rawValue) \(tag.label)")
                    if let shot, shot.canPoint, markCount < Self.maxMarks {
                        markCount += 1
                        // Written after the sentence that names it ("the trash is on the right… [[point]]"):
                        // that sentence. Otherwise it goes with the words that follow.
                        if let i = turnSentences.indices.dropFirst(markFloor).first(where: { Self.mentions(turnSentences[$0].text, tag) }) {
                            attach(tag, to: turnSentences[i].id)
                            markFloor = i
                        } else {
                            pendingMarks.append(tag)
                        }
                        pointed = true
                        observer.onPointed()
                    }
                }
            }
        }

        // A forced lookup can't say anything before it searches: say it for it, so there's no silence.
        if request.forceToolName != nil {
            speak(ReplySegment(display: "one sec, checking.", spoken: "one sec, checking."))
        }
        do {
            // Stream the answer; when it asks for tools, run them and continue the same answer.
            var round = 0
            var usedMac = false
            var nudges = 0
            while true {
                var toolUses: [(id: String, name: String, input: Data)] = []
                var content: Data?
                var stop: String?
                var roundText = ""
                let roundRawStart = parser.raw.count
                for try await event in brain.stream(request, key: settings.key(for: brain.info.id)) {
                    guard gen == turnGeneration, !Task.isCancelled else { return }
                    switch event {
                    case .text(let t):
                        roundText += t
                        if !started, parser.raw.isEmpty { mark("first words from \(model.id)") }
                        handle(parser.feed(t))
                    case .refusal: refused = true
                    case .toolUse(let id, let name, let input): toolUses.append((id, name, input))
                    case .assistantContent(let data): content = data
                    case .done(let reason, let inputTokens, _):
                        stop = reason
                        if round == 0, let inputTokens { store.updateMain { $0.lastPromptTokens = inputTokens } }
                    }
                }
                usedMac = usedMac || toolUses.contains { $0.name.hasPrefix("mac__") }
                // Acting on the Mac takes a round per step.
                let rounds = usedMac || nudges > 0 ? ControlSettings.maxSteps + 2 : Self.maxToolRounds
                // Said "I'll search for it next" and stopped: have it actually do that (twice at most).
                // Asked to do something and answered without a single tool call ("skipped."): that's a claim, not an
                // action. Drop it unsaid and make this round act.
                if stop == "end_turn", canControl, round == 0, nudges < 1, let content, Self.asksForAction(text) {
                    nudges += 1
                    round += 1
                    handle(parser.finish())
                    if !held.isEmpty {
                        mark("dropped unbacked claim: \(held.map(\.display).joined(separator: " "))")
                        droppedRaw.append(roundRawStart..<parser.raw.count)
                        held = []
                    }
                    request.messages.append(LLMMessage(role: .assistant, parts: [.blocks(content)]))
                    request.messages.append(LLMMessage(role: .user, parts: [.text("(Nothing has been done yet: no tool was called. Do it now with the tools, then say the result in a few words.)")]))
                    request.forceTool = true
                    handle(parser.feed(" "))
                    continue
                }
                // This round has to act (a plain "keep going" just gets more talk).
                if stop == "end_turn", canControl, nudges < 1, round < rounds, let content, Self.promisesMore(roundText) {
                    nudges += 1
                    round += 1
                    handle(parser.finish())
                    flushHeld()
                    mark("nudge: keep going")
                    request.messages.append(LLMMessage(role: .assistant, parts: [.blocks(content)]))
                    request.messages.append(LLMMessage(role: .user, parts: [.text("(You said you'd do that next: do it now with a tool call, don't describe it. If it's really all done, call mac__look and say so in one short sentence.)")]))
                    request.forceTool = true
                    handle(parser.feed(" "))
                    continue
                }
                request.forceTool = false
                request.forceToolName = nil
                guard stop == "tool_use", !toolUses.isEmpty, let content, round < rounds else { break }
                round += 1
                // Say what's been written so far ("one sec, checking…") while the tools run; but words that only
                // announce instant Mac actions (music, scripts, shortcuts) are dropped: the result says it.
                handle(parser.finish())
                if holding, round > 1 {
                    // Between tool calls ("got the location. now the weather."): quiet; only the answer is said.
                    if !held.isEmpty {
                        mark("dropped narration: \(held.map(\.display).joined(separator: " "))")
                        droppedRaw.append(roundRawStart..<parser.raw.count)
                        held = []
                    }
                } else if holding {
                    let instant = toolUses.allSatisfy { ["mac__media", "mac__applescript", "mac__shortcut", "mac__info", "mac__apps", "mac__files",
                                                         "mac__convert", "skill__read"].contains($0.name) }
                    if instant, !held.isEmpty {
                        mark("dropped announcement: \(held.map(\.display).joined(separator: " "))")
                        droppedRaw.append(roundRawStart..<parser.raw.count)
                        held = []
                        holding = false
                    } else {
                        flushHeld()
                    }
                }
                // The next round's words wait too: more tool calls (narration) or the answer.
                holding = true
                mark("tools: \(toolUses.map(\.name).joined(separator: ", "))")
                let cursor = CursorModel.shared
                if !started { cursor.mode = .thinking }
                let results = await Self.runTools(toolUses, available: request.tools)
                guard gen == turnGeneration, !Task.isCancelled else { return }
                mark("tool results")
                if let errors = (try? JSONSerialization.jsonObject(with: results)) as? [[String: Any]] {
                    for e in errors where e["is_error"] as? Bool == true { mark("tool error: \(String(describing: e["content"]).prefix(160))") }
                }
                // Drawings from here on are on the screen as it is now.
                if usedMac, let fresh = control.shot { markShot = fresh }
                request.messages.append(LLMMessage(role: .assistant, parts: [.blocks(content)]))
                request.messages.append(LLMMessage(role: .user, parts: [.blocks(results)]))
                handle(parser.feed(" "))
            }
            handle(parser.finish())
            flushHeld()
            // Tags after the last words belong to the last sentence: draw them when it plays,
            // so marks always come in the order they're talked about.
            // Tags bunched after the last words: each goes with the sentence that names it,
            // in order, else the last sentence.
            if !pendingMarks.isEmpty {
                var from = markFloor
                for tag in pendingMarks {
                    if let i = turnSentences[from...].firstIndex(where: { Self.mentions($0.text, tag) }) {
                        attach(tag, to: turnSentences[i].id)
                        from = i
                    } else if let last = turnSentences.last {
                        attach(tag, to: last.id)
                    } else if let shot {
                        point(at: tag, in: shot)
                    }
                }
                pendingMarks = []
            }
        } catch {
            guard gen == turnGeneration, !Task.isCancelled else { return }
            let message = (error as? ProviderError)?.userMessage ?? "something went wrong. try again"
            if started { await SpeechPlayer.shared.waitUntilIdle() }
            showError(message.isEmpty ? "stopped" : message)
            store.appendToMain(ChatEntry(role: .note, text: "Couldn't answer: \(message)", wire: ""))
            observer.onFinished(false, pointed)
            return
        }
        if refused, !started {
            handle([.segment(ReplySegment(display: "i'd rather not help with that one, sorry.", spoken: "i'd rather not help with that one, sorry."))])
        }
        if !started {
            handle([.segment(ReplySegment(display: "hmm, i'm not sure what to say to that.", spoken: "hmm, i'm not sure what to say to that."))])
        }

        // Keep the exchange (text only; screenshots aren't kept), and compact in the background when it's grown.
        // What it really did goes with the words, so later turns don't doubt it when the screen has moved on.
        var kept = Array(parser.raw)
        for range in droppedRaw.reversed() where range.upperBound <= kept.count { kept.removeSubrange(range) }
        let saved = String(kept).trimmingCharacters(in: .whitespacesAndNewlines)
        var entry = ChatEntry(role: .assistant, text: ReplyParser.stripActionNotes(replyText),
                              wire: saved.isEmpty ? "…" : ReplyParser.stripActionNotes(saved))
        if !control.log.isEmpty { entry.actions = control.log }
        store.appendToMain(entry)
        store.streamingReply = nil
        if Compactor.shouldCompact(store.main) {
            Task { await Compactor.compactMain() }
        }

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

    @discardableResult
    private func enqueue(_ seg: ReplySegment, speakAloud: Bool) -> Int {
        replyText = replyText.isEmpty ? seg.display : replyText + " " + seg.display
        if recordingTurn { SessionStore.shared.streamingReply = replyText }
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
        lastUtteranceID = id
        return id
    }

    private func utteranceProgress(id: Int, chars: Int) {
        // The sentence about a mark is starting: draw it.
        if let marks = marksForUtterance.removeValue(forKey: id), let shot = markShot {
            for tag in marks { point(at: tag, in: shot) }
        }
        guard let u = utterances[id] else { return }
        let fraction = min(1, Double(chars) / Double(u.spokenLength))
        // Reveal whole words of the display text in proportion to what's been spoken.
        let words = u.display.split(separator: " ", omittingEmptySubsequences: true)
        let count = Int((Double(words.count) * fraction).rounded(.up))
        currentPartial = words.prefix(count).joined(separator: " ")
        refreshBubble()
    }

    private func utteranceFinished(id: Int) {
        if let marks = marksForUtterance.removeValue(forKey: id), let shot = markShot {
            for tag in marks { point(at: tag, in: shot) }
        }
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
        CursorModel.shared.releaseAnnotation(after: 1.5)
    }

    private func showError(_ message: String) {
        AppState.shared.voice = .idle
        CursorModel.shared.mode = .pointer
        CursorModel.shared.say(message, hold: 5)
    }

    private func point(at original: PointTag, in shot: Screenshot) {
        // Land on the real thing: the label's words on screen, or the button under the guess.
        let tag = MarkSnapper.snap(original, words: shot.text?.words, width: Double(shot.pixelWidth)) { px in
            ControlFinder.control(near: shot.globalPoint(x: px.x, y: px.y)).map { shot.pixelRect(global: $0) }
        }
        if tag != original { mark("snap \(tag.shape) \(Int(original.x)),\(Int(original.y)) → \(Int(tag.x)),\(Int(tag.y))") }
        let a = shot.overlayPoint(x: tag.x, y: tag.y)
        let b = shot.overlayPoint(x: tag.x2, y: tag.y2)
        let rect = CGRect(x: a.x, y: a.y, width: max(0, b.x - a.x), height: max(0, b.y - a.y))
        let r = min(220, max(10, shot.overlayLength(tag.radius)))
        let mark: Mark
        switch tag.shape {
        case .circle:
            if tag.x2 > 0, tag.y2 > 0 {
                // Fitted around a word or button: the smallest oval that holds its box with a little air
                // (the loop is drawn 8 pt outside its radius).
                let half = CGSize(width: shot.overlayLength(tag.x2), height: shot.overlayLength(tag.y2))
                let outerY = half.height + 9
                let outerX = half.width / (1 - pow(half.height / outerY, 2)).squareRoot() + 5
                mark = .circle(center: a, radius: CGSize(width: max(6, outerX - 8), height: max(4, outerY - 8)))
            } else {
                mark = .circle(center: a, radius: CGSize(width: r * 1.15, height: r * 0.85))
            }
        case .box, .highlight, .spotlight:
            // Too small for a box: circle it instead.
            guard rect.width > 12, rect.height > 8 else {
                mark = .circle(center: CGPoint(x: rect.midX, y: rect.midY), radius: CGSize(width: 26, height: 20))
                break
            }
            mark = tag.shape == .box ? .box(rect) : tag.shape == .highlight ? .highlight(rect) : .spotlight(rect)
        case .underline:
            // Along the bottom of the text (y2; the same as y in the older baseline form).
            let y = max(a.y, b.y) + 3
            mark = .underline(from: CGPoint(x: a.x, y: y), to: CGPoint(x: max(b.x, a.x + 20), y: y))
        case .arrow:
            mark = .arrow(from: a, to: b)
        case .cross:
            mark = .cross(center: a, size: min(120, max(18, r * 1.6)))
        case .check:
            mark = .check(center: a, size: min(80, max(18, r * 1.4)))
        case .tap:
            mark = .tap(a)
        case .note:
            mark = .note(a)
        case .path:
            var pts: [CGPoint] = []
            var i = 0
            while i + 1 < tag.points.count {
                pts.append(shot.overlayPoint(x: tag.points[i], y: tag.points[i + 1]))
                i += 2
            }
            guard pts.count >= 2 else { return }
            mark = .path(pts)
        }
        let label = tag.label.isEmpty && tag.shape == .circle ? "here" : tag.label
        CursorModel.shared.draw(mark, label: label, color: Self.markColor(tag), holdUntilReleased: true)
    }

    /// Draws `tag` when sentence `id` plays (now, if it already has).
    private func attach(_ tag: PointTag, to id: Int) {
        if utterances[id] != nil {
            marksForUtterance[id, default: []].append(tag)
        } else if let shot = markShot {
            point(at: tag, in: shot)
        }
    }

    /// Whether a sentence names the thing a mark is about ("trash" in "the trash is on the right").
    static func mentions(_ sentence: String, _ tag: PointTag) -> Bool {
        let generic: Set<String> = ["the", "this", "that", "here", "there", "icon", "button", "app", "one", "your", "and", "with", "for"]
        let words = tag.label.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 3 && !generic.contains($0) }
        return words.contains { sentence.contains($0) }
    }

    /// The brain's color name, or the shape's natural color (✗ red, ✓ green, marker yellow).
    private static func markColor(_ tag: PointTag) -> Color? {
        let name = tag.color ?? {
            switch tag.shape {
            case .cross: "red"
            case .check: "green"
            case .highlight: "yellow"
            default: nil
            }
        }()
        switch name {
        case "red": return Color(hex: 0xF26B6B)
        case "green": return Color(hex: 0x5FD08F)
        case "yellow": return Color(hex: 0xF5C842)
        case "blue": return Color(hex: 0x5894F8)
        case "purple": return Color(hex: 0xA98BF0)
        case "orange": return Color(hex: 0xF59C55)
        case "pink": return Color(hex: 0xF58DC4)
        case "white": return .white
        default: return nil
        }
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
        // Tool servers too, so tools are ready when the question arrives.
        Task { _ = await ToolRegistry.shared.agentTools() }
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
extension Brain {
    /// Tool rounds allowed in one spoken answer.
    static let maxToolRounds = 3
    /// More of the user's tools than this and the extra ones load on demand (tool search).
    static var deferAbove: Int {
        // QA: HD_DEFER_ABOVE=0 tries tool search with a small tool set.
        ProcessInfo.processInfo.environment["HD_DEFER_ABOVE"].flatMap(Int.init) ?? 20
    }

    /// Runs the brain's tool calls at once (each capped so a voice answer never hangs) and returns
    /// the `tool_result` blocks as JSON.
    static func runTools(_ uses: [(id: String, name: String, input: Data)], available: [AgentTool]) async -> Data {
        let registry = ToolRegistry.shared
        var results: [[String: Any]] = []
        // Mac actions one after another, in the order asked (each looks at what the last one did).
        var macResults: [Int: ToolCallResult] = [:]
        for (index, use) in uses.enumerated() where use.name.hasPrefix("mac__") {
            guard !Task.isCancelled else { break }
            macResults[index] = await ComputerControl.shared.run(name: use.name, input: use.input)
        }
        await withTaskGroup(of: (Int, ToolCallResult).self) { group in
            for (index, use) in uses.enumerated() where !use.name.hasPrefix("mac__") {
                let tool = available.first { $0.qualifiedName == use.name }
                group.addTask {
                    guard let tool else { return (index, .error("There's no tool called \(use.name).")) }
                    let result = try? await withTimeout(25, tool.name) { await registry.call(tool, input: use.input) }
                    return (index, result ?? .error("\(tool.name) took too long to answer."))
                }
            }
            var byIndex = macResults
            for await (index, result) in group { byIndex[index] = result }
            for (index, use) in uses.enumerated() {
                results.append(resultBlock(id: use.id, result: byIndex[index] ?? .error("No result.")))
            }
        }
        return HTTP.jsonData(results)
    }

    /// Questions whose answer goes out of date: how to do things in apps and websites, latest versions, prices.
    /// Not questions about what's on screen ("how do I close this?").
    static func needsLookup(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let onScreen = [" this ", " this?", " here ", " here?", " that ", " my screen", " on screen", " these "]
        if onScreen.contains(where: t.contains) { return false }
        return t.range(of: #"\b(how (do|can|should) i|how to|teach me|show me how|walk me through|tutorial|where('s| is) the .* (setting|option|menu)|latest|newest|current version|what version|price of|how much (is|does|are)|release date|is it out)\b"#,
                       options: .regularExpression) != nil
    }

    /// Servers whose name, tool names or descriptions share words with the question (best three), so a
    /// weather question keeps the weather tools loaded.
    static func relevantServers(for text: String, among tools: [AgentTool]) -> Set<UUID> {
        let stop: Set<String> = ["the", "and", "for", "you", "can", "what", "how", "with", "this", "that", "from", "about", "please",
                                 "right", "now", "today", "tell", "show", "get", "find", "want", "need", "like", "some", "into", "your"]
        let words = Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 && !stop.contains($0) })
        guard !words.isEmpty else { return [] }
        var scores: [UUID: Int] = [:]
        for tool in tools {
            let hay = (tool.serverName + " " + tool.name + " " + tool.description).lowercased()
            let hits = words.filter { hay.contains($0) }.count
            if hits > 0 { scores[tool.serverID, default: 0] += hits }
        }
        return Set(scores.sorted { $0.value > $1.value }.prefix(3).map(\.key))
    }

    /// The user's web search tool, if one is attached (Tavily, Firecrawl, Exa…).
    static func searchTool(in tools: [AgentTool]) -> AgentTool? {
        let candidates = tools.filter { $0.name.lowercased().contains("search") && !$0.qualifiedName.hasPrefix("mac__") && $0.serverID != SkillLibrary.serverID }
        return candidates.first { $0.name.lowercased().contains("web") } ?? candidates.first
    }

    /// The user is telling it to do something on the Mac ("skip to the next song", "can you open Finder").
    static func asksForAction(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return t.range(of: #"^(hey |ok |okay |so |now |please |can you |could you |would you |just |and )*(play|pause|stop|resume|skip|next|previous|go back|turn (up|down|on|off)|mute|unmute|open|close|click|press|type|scroll|launch|start|switch|run|set|change|put on|shuffle)\b"#,
                       options: .regularExpression) != nil
    }

    /// For the next turn: what the last answer did on the Mac, so a changed screen isn't mistaken for a mistake.
    static func didLine(_ actions: [String]) -> String {
        "(Your last answer really did this on the Mac, and it worked: \(actions.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.joined(separator: "; ")).)"
    }

    /// The end of a reply says it's about to do more ("I'll search for it next", "now let me open…")
    /// rather than finishing or asking.
    static func promisesMore(_ text: String) -> Bool {
        let tail = String(text.suffix(220)).lowercased().replacingOccurrences(of: "’", with: "'")
        let lastSentence = tail.split(whereSeparator: { ".!?".contains($0) }).last.map(String.init) ?? tail
        if tail.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { return false }
        return lastSentence.range(of: #"\b(i'll|i will|i'm going to|i am going to|let me|next i|now i)\b"#, options: .regularExpression) != nil
    }

    /// One tool_result block. Voice answers only need the gist, so text is capped to keep the follow-up
    /// request small and fast. A screenshot goes with the text; the API only takes text in an error
    /// result, so a failed step that has one is a normal result whose text says it didn't work.
    static func resultBlock(id: String, result: ToolCallResult) -> [String: Any] {
        let text = String(result.text.prefix(12_000))
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": text]
        if let image = result.image {
            block["content"] = [
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]],
                ["type": "text", "text": text],
            ]
        } else if result.isError {
            block["is_error"] = true
        }
        return block
    }

    /// Saved lines as alternating API messages: starts with the user, merges repeats (a turn that
    /// failed leaves a question without an answer), and ends on an answer so the new question follows.
    static func wireHistory(_ entries: [ChatEntry]) -> [LLMMessage] {
        var out: [(role: LLMRole, text: String)] = []
        // What the previous answer really did, told in the next user line (never in the brain's own words,
        // which it would copy).
        var did: [String] = []
        for entry in entries where entry.role != .note {
            let role: LLMRole = entry.role == .user ? .user : .assistant
            if out.isEmpty, role == .assistant { continue }
            var wire = entry.wire
            if role == .user, !did.isEmpty {
                wire = Self.didLine(did) + "\n" + wire
                did = []
            }
            if role == .assistant { did = entry.actions ?? [] }
            if let last = out.last, last.role == role {
                out[out.count - 1].text += "\n\n" + wire
            } else {
                out.append((role, wire))
            }
        }
        if out.last?.role == .user { out.removeLast() }
        return out.map { LLMMessage(role: $0.role, parts: [.text($0.text)]) }
    }
}

struct RecentTurn: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var answer: String
    var date = Date()
}
