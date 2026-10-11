import SwiftUI

struct TourView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 30)
                .padding(.top, 24)
            ZStack {
                switch app.tourStep {
                case .hear: HearStep().transition(.stepTransition)
                case .talk: TalkStep().transition(.stepTransition)
                case .curious: CuriousStep().transition(.stepTransition)
                case .draw: DrawStep().transition(.stepTransition)
                case .circle: CircleStep().transition(.stepTransition)
                case .type: TypeStep().transition(.stepTransition)
                case .oneMore: OneMoreStep().transition(.stepTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.easeInOut(duration: 0.3), value: app.tourStep)
    }

    private var header: some View {
        ZStack {
            ProgressDots(count: app.tourSteps.count, current: app.tourStepIndex)
            HStack(spacing: 14) {
                if app.tourStepIndex > 0 {
                    TextLinkButton(title: "Back", systemImage: "chevron.left", fontSize: 13) { app.tourBack() }
                }
                Spacer()
                if app.tourStepIndex > 0 {
                    Button { app.musicOn.toggle() } label: {
                        Image(systemName: app.musicOn ? "music.note" : "speaker.slash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(app.musicOn ? "Mute music" : "Play music")
                }
                if !app.isLastTourStep {
                    TextLinkButton(title: "Skip demo", fontSize: 13) { app.skipTour() }
                }
            }
            .padding(.horizontal, 22)
        }
    }
}

// MARK: - Shared pieces

private struct TourTitle: View {
    let title: String
    let subtitle: String
    var maxWidth: CGFloat = 372

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: maxWidth)
        }
        .padding(.top, 36)
    }
}

private struct ContinueButton: View {
    var enabled = true
    private var app: AppState { AppState.shared }

    var body: some View {
        // On the last step tourNext() finishes the tour.
        Button(app.isLastTourStep && app.tourStep != .oneMore ? "Finish" : "Continue") { app.tourNext() }
            .buttonStyle(CandyButtonStyle(height: 40, fontSize: 15, horizontalPadding: 24))
            .disabled(!enabled)
            .padding(.bottom, 24)
    }
}

private struct HoldKeysRow: View {
    var trailing = "and say"
    private var app: AppState { AppState.shared }

    var body: some View {
        HStack(spacing: 10) {
            Text("Hold")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.trailing, 2)
            KeyCap(symbol: "⌃", label: "control", pressed: app.heldControl)
            KeyCap(symbol: "⌥", label: "option", pressed: app.heldOption)
            Text(trailing)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 2)
        }
    }
}

// MARK: - Steps

private struct HearStep: View {
    @Bindable private var app = AppState.shared
    /// Mirrors `MicMonitor.shared.selectedDeviceUID` so the label redraws right away.
    @State private var selectedUID: String? = MicMonitor.shared.selectedDeviceUID

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "First, can I hear you?", subtitle: "Say anything out loud. If the bars dance, your mic works. I hear best on built-in or wired mics: Bluetooth ones get flaky.")
            MicMeter(level: app.micLevel)
                .padding(.top, 64)
            SpeechChip(text: "Testing, testing, 1, 2, 3", active: app.micLevel > 0.3)
                .padding(.top, 44)
            Menu {
                ForEach(MicChoices.all) { choice in
                    Button {
                        MicMonitor.shared.selectedDeviceUID = choice.uid
                        selectedUID = choice.uid
                    } label: {
                        if MicChoices.effectiveUID(selectedUID) == choice.uid { Label(choice.name, systemImage: "checkmark") } else { Text(choice.name) }
                    }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "mic").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
                    Text(MicChoices.name(for: selectedUID)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0x1C1D24)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.top, 14)
            Spacer(minLength: 0)
            ContinueButton()
        }
        .onAppear { selectedUID = MicMonitor.shared.selectedDeviceUID }
    }
}

private struct TalkStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "This is how you talk to me", subtitle: "Hold the keys down, say hi or tell me your name, then let go. I'm listening the whole time you hold them.")
            HoldKeysRow()
                .padding(.top, 70)
            SpeechChip(text: Features.accounts ? "My name is \(DemoData.firstName)" : "Hi! Nice to meet you", active: app.voice == .listening)
                .padding(.top, 14)
            Text(app.tourStatus)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 14)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            ContinueButton(enabled: app.tourCompleted.contains(.talk))
        }
    }
}

private struct CuriousStep: View {
    @Bindable private var app = AppState.shared
    @FocusState private var typingFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "I'm curious about you.", subtitle: "Four quick questions about you, so I can make this whole thing actually useful for you.", maxWidth: 480)
            ZStack(alignment: .topLeading) {
                // Bubbles anchored above the mascot's head.
                VStack(alignment: .leading, spacing: 8) {
                    Spacer(minLength: 0)
                    ForEach(Array(app.interviewBubbles.enumerated()), id: \.element) { index, line in
                        PeachBubble(text: line, tail: index == app.interviewBubbles.count - 1)
                            .transition(.asymmetric(insertion: .scale(scale: 0.85, anchor: .bottomLeading).combined(with: .opacity), removal: .opacity))
                    }
                }
                .frame(width: 382, height: 200, alignment: .bottomLeading)
                .offset(x: 290, y: 0)

                // Thought dots.
                Circle().fill(Theme.peachBottom).overlay(Circle().strokeBorder(Theme.peachBorder, lineWidth: 0.8)).frame(width: 7, height: 7).offset(x: 284, y: 210)
                Circle().fill(Theme.peachBottom).overlay(Circle().strokeBorder(Theme.peachBorder, lineWidth: 0.8)).frame(width: 4.5, height: 4.5).offset(x: 278, y: 218)

                CloudMascot(palette: .blue, width: 158, showPaws: !app.interviewFinished, bob: true)
                    .offset(x: 106, y: app.interviewFinished ? 190 : 176)
                    .animation(.spring(response: 0.5, dampingFraction: 0.75), value: app.interviewFinished)

                if !app.interviewFinished {
                    HStack(spacing: 18) {
                        answerButton
                            .frame(width: 330)
                        HStack(spacing: 9) {
                            Image(systemName: "keyboard").font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
                            TextField("", text: $app.interviewTyped, prompt: Text("Or type here").foregroundStyle(Theme.textTertiary))
                                .textFieldStyle(.plain)
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.textPrimary)
                                .focused($typingFocused)
                                .onSubmit { app.answerInterview(app.interviewTyped) }
                                .disabled(app.interviewSpeaking)
                        }
                        .padding(.horizontal, 16)
                        .frame(width: 198, height: 52)
                        .background(Capsule().fill(Color(hex: 0x1C1D22)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    }
                    .offset(x: 106, y: 284)
                    .transition(.opacity)
                }
            }
            .frame(width: 760, height: 360, alignment: .topLeading)
            .padding(.top, 18)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.interviewBubbles)

            Spacer(minLength: 0)
            if app.interviewFinished {
                ContinueButton()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: app.interviewFinished)
    }

    private var answerButton: some View {
        let label: String
        let icon: String
        if app.voice == .listening {
            label = "Listening… let go to send"
            icon = "waveform"
        } else if app.interviewSpeaking || app.voice == .thinking {
            label = "\(Brand.name) is speaking..."
            icon = "waveform"
        } else {
            label = "Hold Control + Option to answer"
            icon = "mic.fill"
        }
        return HStack(spacing: 9) {
            if icon == "waveform" {
                BarsGlyph(color: .black, levels: app.voiceLevels.map { $0 * 0.9 + 0.1 }, barWidth: 2.5, spacing: 2, maxHeight: 14)
            } else {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            }
            Text(label)
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.black)
        .shadow(color: .white.opacity(0.65), radius: 0, y: 1)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(CandyCapsule(pressed: app.voice == .listening))
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1).padding(-4))
        .contentShape(Capsule())
        .onTapGesture {
            // Clicking answers with a demo reply so the flow works without the keys.
            if !app.interviewSpeaking { app.answerInterview(DemoData.interviewDemoAnswers[min(app.interviewIndex, DemoData.interviewDemoAnswers.count - 1)]) }
        }
    }
}

private struct DrawStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "I can draw on your screen", subtitle: "I see what you see. Hold the keys, ask me to draw, and watch your screen.")
            HoldKeysRow()
                .padding(.top, 62)
            SpeechChip(text: "Find and draw something interesting on my screen", active: app.voice == .listening)
                .frame(maxWidth: 300)
                .padding(.top, 14)
            Text(app.tourStatus)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 14)
            Spacer(minLength: 0)
            ContinueButton(enabled: app.tourCompleted.contains(.draw))
        }
    }
}

private struct CircleStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "Circle anything, ask about it", subtitle: "Hold the keys, circle something on your screen with the cursor, and ask about it. Like this:")
            CircleDemoClip()
                .frame(width: 320, height: 194)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .padding(.top, 26)
            HStack(spacing: 7) {
                Text("Hold").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
                KeyCap(symbol: "⌃", label: "control", pressed: app.heldControl, size: 43)
                KeyCap(symbol: "⌥", label: "option", pressed: app.heldOption, size: 43)
                Text("and").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
                Image(systemName: "scribble")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.cursorBlue)
                    .frame(width: 43, height: 43)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(LinearGradient(colors: [Color(hex: 0x2B2B30), Color(hex: 0x1D1D21)], startPoint: .top, endPoint: .bottom)))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
                Text("highlight anything, then ask").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
            }
            .padding(.top, 14)
            Spacer(minLength: 0)
            ContinueButton(enabled: app.tourCompleted.contains(.circle))
        }
    }
}

/// Looping clip: a cursor loops around a detail in an illustration.
private struct CircleDemoClip: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.0)
            let progress = CGFloat(min(1, max(0, (t - 0.6) / 1.6)))
            let fade = t > 3.4 ? CGFloat(1 - (t - 3.4) / 0.6) : 1
            ZStack {
                // Illustration: soft paper with a botanical study.
                LinearGradient(colors: [Color(hex: 0xE9E4D6), Color(hex: 0xD8D2C1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(0..<7, id: \.self) { i in
                    Ellipse()
                        .fill(Color(hex: 0xB65F55).opacity(0.75))
                        .frame(width: 70, height: 22)
                        .rotationEffect(.degrees(Double(i) * 26 - 20))
                        .offset(x: 50 + CGFloat(i) * 6, y: -10 + CGFloat(i) * 9)
                }
                Capsule().fill(Color(hex: 0x6E7B4B)).frame(width: 4, height: 150).rotationEffect(.degrees(18)).offset(x: 40, y: 20)
                Circle().fill(Color(hex: 0xC9893F)).frame(width: 26, height: 26).offset(x: -70, y: -40)
                Ellipse().fill(Color(hex: 0x8C9B66).opacity(0.8)).frame(width: 60, height: 26).rotationEffect(.degrees(-30)).offset(x: -40, y: 40)

                LoopPath()
                    .trim(from: 0, to: progress)
                    .stroke(Theme.cursorBlue.opacity(0.9 * fade), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(width: 80, height: 62)
                    .offset(x: -70, y: -40)
                Image(systemName: "cursorarrow")
                    .font(.system(size: 14))
                    .foregroundStyle(.black)
                    .offset(LoopPath.point(at: progress, in: CGSize(width: 80, height: 62), origin: CGPoint(x: -70, y: -40)))
                    .offset(x: 5, y: 7)
            }
        }
    }
}

nonisolated private struct LoopPath: Shape {
    static func point(at t: CGFloat, in size: CGSize, origin: CGPoint) -> CGSize {
        let angle = -.pi / 2 + t * 2.15 * .pi
        let wobble = 1 + 0.06 * sin(t * 9)
        return CGSize(width: origin.x + cos(angle) * size.width / 2 * wobble, height: origin.y + sin(angle) * size.height / 2 * wobble)
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0...80 {
            let t = CGFloat(i) / 80
            let angle = -.pi / 2 + t * 2.15 * .pi
            let wobble = 1 + 0.06 * sin(t * 9)
            let pt = CGPoint(x: r.midX + cos(angle) * r.width / 2 * wobble, y: r.midY + sin(angle) * r.height / 2 * wobble)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

private struct TypeStep: View {
    private var app: AppState { AppState.shared }

    /// "Claude" for Anthropic, otherwise the brain provider's name.
    private var brainName: String {
        let settings = ProviderSettings.shared
        return settings.brainID == .anthropic ? "Claude" : settings.brain.info.name
    }

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "Not in the mood to talk? Type", subtitle: "Double-tap control and you can just talk to me ChatGPT style. But, just a note I use \(brainName) in the background!")
            KeyCap(symbol: "⌃", label: "control", pressed: app.heldControl)
                .padding(.top, 84)
            Text(app.tourCompleted.contains(.type) ? "nice, that's it!" : "tap it twice, quickly")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 16)
            Spacer(minLength: 0)
            ContinueButton()
        }
    }
}

private struct OneMoreStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "There's one more thing...", subtitle: "Voice, drawing, text mode, agents: you've seen it all. But, hey, can I show you one more thing?")
            HeroTriangle(size: 78, glowRadius: 66)
                .frame(height: 120)
                .padding(.top, 44)
            Button("Show me") { app.finishTour() }
                .buttonStyle(CandyButtonStyle(height: 40, fontSize: 15, horizontalPadding: 22))
                .padding(.top, 22)
            Spacer(minLength: 0)
        }
    }
}
