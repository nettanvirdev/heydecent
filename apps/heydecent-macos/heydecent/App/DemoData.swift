import SwiftUI

/// Everything the UI shows before a backend exists.
enum DemoData {
    static let firstName = "Tanvir"
    static let shortName = "Tanvir A."
    static let email = "tanvir@example.com"

    static let competitorBrief = Artifact(id: "brief", fileName: "SpaceX_Competitor_Snapshot.pdf", shortName: "Space...shot.pdf", kind: .brief)
    static let heroDraft = Artifact(id: "hero", fileName: "Welcome_Hero_Draft.png", shortName: "Welco...raft.png", kind: .webHero)
    static let heroAlt = Artifact(id: "hero-alt", fileName: "Hello_Friend_Card.png", shortName: "Hello...Card.png", kind: .musicCard)
    static let buildPlan = Artifact(id: "plan", fileName: "First_Build_Plan.pdf", shortName: "First...Plan.pdf", kind: .notes)

    static func agents() -> [Agent] {
        [
            Agent(
                id: "suggestions",
                name: "Suggestions",
                role: "Ideas",
                summary: "I'll study 10 assistant app personas and draft your friendly professional voice",
                description: "Fresh ideas from your \(Brand.agents), ready when you are.",
                palette: .blue,
                background: .clear,
                time: "7:34 AM",
                unread: false,
                badge: 3,
                isSuggestions: true
            ),
            Agent(
                id: "build-desk",
                name: "Build Desk",
                role: "Builder",
                summary: "Turns your \(Brand.name) remix idea into a concrete first build plan",
                description: "Breaks a fuzzy idea into a first version you can actually ship this week.",
                palette: .blue,
                background: Color(hex: 0xF7EDB8),
                time: nil,
                unread: false,
                status: .working,
                messages: [
                    ChatMessage(role: .agent, text: "Hey! I took what you said about remixing \(Brand.name) and I'm turning it into a first build plan."),
                    ChatMessage(role: .activity, text: "Read your interview answers"),
                    ChatMessage(role: .activity, text: "Drafting milestones for week one"),
                ],
                nextSteps: ["Turn the plan into a checklist", "Estimate each milestone"],
                latestUpdate: "Drafting milestones for week one.",
                runTime: "1m 05s"
            ),
            Agent(
                id: "market-radar",
                name: "Market Radar",
                role: "Analyst",
                summary: "Maps the AI assistant and agent tools already out there",
                description: "Keeps an eye on the market so you know what's already been built.",
                palette: .green,
                background: Color(hex: 0xF3D3E0),
                time: nil,
                unread: false,
                status: .working,
                messages: [
                    ChatMessage(role: .agent, text: "I'm mapping the AI assistant and agent tools already out there, grouped by who they're for."),
                    ChatMessage(role: .activity, text: "Collected 18 products"),
                ],
                nextSteps: ["Add pricing for each product"],
                latestUpdate: "Collected 18 products so far.",
                runTime: "2m 41s"
            ),
            Agent(
                id: "vibe-lab",
                name: "Vibe Lab",
                role: "Voice & tone",
                summary: "Shapes the friendly and professional voice and personality",
                description: "Finds the voice that makes your product feel like a friend who's good at their job.",
                palette: .blue,
                background: Color(hex: 0xF7EDB8),
                time: nil,
                unread: false,
                status: .idle,
                messages: [
                    ChatMessage(role: .agent, text: "You said you want it to feel friendly but professional. I can help you nail that voice."),
                ],
                nextSteps: ["Draft 5 sample greetings"],
                latestUpdate: "Waiting for your go-ahead."
            ),
            Agent(
                id: "shippy",
                name: "Shippy",
                role: "Ship helper",
                summary: "What name should I put in the hero to make the welcome page personal?",
                description: "Gets landing pages and launch assets out the door.",
                palette: .pink,
                background: Color(hex: 0xCDE6F7),
                time: "7:25 AM",
                unread: true,
                status: .done,
                artifacts: [heroDraft, heroAlt],
                messages: [
                    ChatMessage(role: .agent, text: "I drafted two hero sections for your welcome page."),
                    ChatMessage(role: .agent, text: "Here's the first draft.", artifact: heroDraft, meta: "2m 10s · 7:25 AM"),
                    ChatMessage(role: .agent, text: "What name should I put in the hero to make the welcome page personal?"),
                ],
                nextSteps: ["Use my first name", "Try a darker version"],
                latestUpdate: "What name should I put in the hero to make the welcome page personal?",
                runTime: "2m 10s"
            ),
            Agent(
                id: "research-buddy",
                name: "Research Buddy",
                role: "Researcher",
                summary: "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo.",
                description: "Digs into companies, markets, and competitors and hands you a tidy report.",
                palette: .peach,
                background: Color(hex: 0xCDE6F7),
                time: "7:26 AM",
                unread: true,
                status: .done,
                artifacts: [competitorBrief],
                messages: [
                    ChatMessage(role: .user, text: "I saw you had SpaceX open. Can you make me a one-page brief on who can compete with them?"),
                    ChatMessage(role: .activity, text: "Read 9 sources · Picked a launch photo"),
                    ChatMessage(role: .agent, text: "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo.", artifact: competitorBrief, meta: "3m 23s · 7:26 AM"),
                ],
                nextSteps: ["Add a launch-market share comparison"],
                latestUpdate: "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo.",
                runTime: "3m 23s"
            ),
        ]
    }

    static let suggestions: [Suggestion] = [
        Suggestion(
            agentName: "Vibe Lab",
            palette: .blue,
            source: "Safari",
            title: "I'll study 10 assistant app personas and draft your friendly professional voice",
            body: "You want your \(Brand.name) remix to feel friendly and professional but haven't locked the voice yet. I'll read through how 10 popular AI assistants write their greetings and tone, then draft 5 sample messages in your target voice."
        ),
        Suggestion(
            agentName: "Market Radar",
            palette: .green,
            source: "Safari",
            title: "I'll compare the pricing pages of 8 AI assistants and flag a gap you can own",
            body: "You're figuring out where \(Brand.name) fits. I'll pull the plans, limits, and prices from 8 assistants you'd be compared with and point out the one tier nobody is serving well."
        ),
        Suggestion(
            agentName: "Build Desk",
            palette: .blue,
            source: "Notes",
            title: "I'll turn your first-run flow into a clickable checklist",
            body: "You described the onboarding you want in your answers. I'll turn it into a step-by-step checklist with the copy for each screen, so you can build it one screen at a time."
        ),
    ]

    static let interviewQuestions = [
        "What are you working on these days?",
        "What's the one thing you want this version to do really well?",
        "Who are you building it for?",
        "What would make this week a great week for you?",
    ]

    static let interviewDemoAnswers = [
        "I'm remixing \(Brand.name) to see how far the vibe goes.",
        "Feel friendly but still professional.",
        "Solo founders who are juggling everything.",
        "Shipping the onboarding and getting ten people to try it.",
    ]

    static let interviewAcks = [
        "That sounds fun, like you're remixing \(Brand.name) to test its vibe.",
        "Friendly and professional, got it. That's a strong compass.",
        "Solo founders, nice. They need a buddy more than anyone.",
        "Love that. Ten real people is a great first goal.",
    ]

    static var mainReplies: [String] {
        Features.buddies ? [
            "on it. i'll keep it short and sweet (ˆ▽ˆ)",
            "done! i put a note in your Research Buddy so you don't lose it.",
            "good question. short answer: yes, and i can show you where (^_^)v",
            "i'll ask Build Desk to take a look and ping you when it's ready.",
        ] : [
            "on it. i'll keep it short and sweet (ˆ▽ˆ)",
            "done! that one was easy.",
            "good question. short answer: yes, and i can show you where (^_^)v",
            "hmm, let me look at your screen and point you to it.",
        ]
    }

    static var introCaptions: [String] {
        Features.buddies ? [
            "(=^·^=) good morning! today's to-do list doesn't stand a chance.",
            "hi, i'm the founder. thanks for giving this little buddy a home.",
            "it lives in your notch and listens while you hold two keys.",
            "it can see your screen, point at things, and draw on it.",
            "and while we talk, it's already spinning up a few helpers for you.",
        ] : [
            "(=^·^=) good morning! today's to-do list doesn't stand a chance.",
            "hi, i'm the founder. thanks for giving this little buddy a home.",
            "it lives in your notch and listens while you hold two keys.",
            "it can see your screen, point at things, and draw on it.",
            "and when you'd rather type, double-tap control and just ask.",
        ]
    }
}
