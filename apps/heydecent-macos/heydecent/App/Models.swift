import SwiftUI

enum AgentStatus: Equatable {
    case done, working, idle

    var label: String {
        switch self {
        case .done: "Done"
        case .working: "Working"
        case .idle: "Idle"
        }
    }

    var color: Color {
        switch self {
        case .done: Theme.doneDot
        case .working: Theme.cursorBlue
        case .idle: Theme.textTertiary
        }
    }
}

enum ArtifactKind: Equatable {
    case brief      // the one-page competitor PDF
    case webHero    // a landing page mock
    case musicCard  // colorful app card
    case notes      // plain text doc

    var label: String {
        switch self {
        case .brief, .notes: "PDF"
        case .webHero, .musicCard: "PNG"
        }
    }
}

struct Artifact: Identifiable, Equatable {
    let id: String
    var fileName: String
    var shortName: String
    var kind: ArtifactKind
}

enum ChatRole: Equatable {
    case user, agent, activity
}

struct ChatMessage: Identifiable, Equatable {
    let id = UUID()
    var role: ChatRole
    var text: String
    var artifact: Artifact? = nil
    var meta: String? = nil
}

struct Agent: Identifiable, Equatable {
    let id: String
    var name: String
    var role: String
    var summary: String
    var description: String
    var palette: CloudPalette
    var background: Color
    var time: String?
    var unread: Bool
    var badge: Int? = nil
    var isSuggestions = false
    var status: AgentStatus = .idle
    var artifacts: [Artifact] = []
    var messages: [ChatMessage] = []
    var nextSteps: [String] = []
    var latestUpdate: String = ""
    var runTime: String = ""
}

struct Suggestion: Identifiable, Equatable {
    let id = UUID()
    var agentName: String
    var palette: CloudPalette
    var source: String
    var title: String
    var body: String
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case account, general, invite, models, memory, tools, skills, control, voice, microphone, dictation, shortcuts, cursor, agents, integrations
    var id: String { rawValue }

    /// Sections shown right now (hidden features drop theirs).
    var isVisible: Bool {
        switch self {
        case .account, .invite: Features.accounts
        case .agents, .integrations: Features.buddies
        default: true
        }
    }

    var title: String {
        switch self {
        case .account: "Account"
        case .general: "General"
        case .invite: "Invite & Earn"
        case .models: "Models & Keys"
        case .memory: "Memory"
        case .tools: "Tools"
        case .skills: "Skills"
        case .control: "Control"
        case .voice: "Voice"
        case .microphone: "Microphone"
        case .dictation: "Dictation"
        case .shortcuts: "Shortcuts"
        case .cursor: "Cursor"
        case .agents: "Agents"
        case .integrations: "Integrations"
        }
    }

    /// Each page gets its own color, like the setup steps.
    var accent: Color {
        switch self {
        case .account, .invite: Accent.peach
        case .general: Accent.lavender
        case .models: Accent.mint
        case .memory: Accent.peach
        case .tools: Accent.teal
        case .skills: Accent.amber
        case .control: Accent.blue
        case .voice: Accent.pink
        case .microphone: Accent.amber
        case .dictation: Accent.teal
        case .shortcuts: Accent.blue
        case .cursor: Accent.blue
        case .agents, .integrations: Accent.lavender
        }
    }

    var icon: String {
        switch self {
        case .account: "person.crop.circle.fill"
        case .general: "gearshape.fill"
        case .invite: "gift.fill"
        case .models: "key.fill"
        case .memory: "brain.head.profile"
        case .tools: "wrench.and.screwdriver.fill"
        case .skills: "sparkles.rectangle.stack.fill"
        case .control: "cursorarrow.click.2"
        case .voice: "waveform"
        case .microphone: "mic.fill"
        case .dictation: "character.cursor.ibeam"
        case .shortcuts: "command"
        case .cursor: "cursorarrow"
        case .agents: "circle.hexagongrid.fill"
        case .integrations: "puzzlepiece.extension.fill"
        }
    }
}

struct VoiceOption: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var detail: String
    var symbol: String
    var color: Color

    static let all: [VoiceOption] = [
        VoiceOption(name: "Cedar", detail: "Warm default", symbol: "tree.fill", color: Color(hex: 0x6FCF7F)),
        VoiceOption(name: "Marin", detail: "Bright & natural", symbol: "water.waves", color: Color(hex: 0x6EA8FF)),
        VoiceOption(name: "Alloy", detail: "Balanced", symbol: "circle.grid.cross.fill", color: Color(hex: 0xB9BCC6)),
        VoiceOption(name: "Ash", detail: "Calm & even", symbol: "cloud.fill", color: Color(hex: 0x9EA3AE)),
        VoiceOption(name: "Ballad", detail: "Expressive", symbol: "music.note", color: Color(hex: 0xB57CF2)),
        VoiceOption(name: "Coral", detail: "Friendly", symbol: "heart.fill", color: Color(hex: 0xF26B6B)),
        VoiceOption(name: "Echo", detail: "Crisp", symbol: "dot.radiowaves.left.and.right", color: Color(hex: 0x6EA8FF)),
        VoiceOption(name: "Sage", detail: "Measured", symbol: "leaf.fill", color: Color(hex: 0x7ED38B)),
        VoiceOption(name: "Shimmer", detail: "Light & airy", symbol: "sparkle", color: Color(hex: 0xF2D16B)),
        VoiceOption(name: "Verse", detail: "Lively", symbol: "text.bubble.fill", color: Color(hex: 0xF5A04B)),
    ]
}

struct LanguageOption: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var native: String

    static let all: [LanguageOption] = [
        .init(name: "English", native: "English"), .init(name: "Spanish", native: "Español"),
        .init(name: "French", native: "Français"), .init(name: "German", native: "Deutsch"),
        .init(name: "Hindi", native: "हिन्दी"), .init(name: "Chinese", native: "中文"),
        .init(name: "Japanese", native: "日本語"), .init(name: "Korean", native: "한국어"),
        .init(name: "Portuguese", native: "Português"), .init(name: "Russian", native: "Русский"),
        .init(name: "Arabic", native: "العربية"), .init(name: "Italian", native: "Italiano"),
        .init(name: "Belarusian", native: "Беларуская"), .init(name: "Bengali", native: "বাংলা"),
        .init(name: "Bosnian", native: "Bosanski"), .init(name: "Bulgarian", native: "Български"),
        .init(name: "Catalan", native: "Català"), .init(name: "Croatian", native: "Hrvatski"),
        .init(name: "Czech", native: "Čeština"), .init(name: "Danish", native: "Dansk"),
        .init(name: "Dutch", native: "Nederlands"), .init(name: "Finnish", native: "Suomi"),
        .init(name: "Greek", native: "Ελληνικά"), .init(name: "Hebrew", native: "עברית"),
        .init(name: "Indonesian", native: "Bahasa Indonesia"), .init(name: "Polish", native: "Polski"),
        .init(name: "Swedish", native: "Svenska"), .init(name: "Turkish", native: "Türkçe"),
    ]
}
