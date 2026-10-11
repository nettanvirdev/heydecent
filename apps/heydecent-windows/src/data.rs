//! Everything the UI shows before a backend exists (apps/docs/08-demo-data-and-copy.md; macOS
//! App/DemoData.swift). Product naming lives in `BRAND` so it changes in one place.

pub struct Brand {
    pub name: &'static str,
    pub agent: &'static str,
    pub agents: &'static str,
    pub version: &'static str,
}

pub const BRAND: Brand = Brand {
    name: "HeyDecent",
    agent: "Buddy",
    agents: "Buddies",
    version: "1.0.0 (1)",
};

#[derive(Clone, Debug, PartialEq)]
pub struct Art {
    pub id: &'static str,
    pub file_name: &'static str,
    pub short_name: &'static str,
    pub kind: i32, // 0 brief, 1 web hero, 2 music card, 3 notes
}

pub const BRIEF: Art = Art { id: "brief", file_name: "SpaceX_Competitor_Snapshot.pdf", short_name: "Space...shot.pdf", kind: 0 };
pub const HERO: Art = Art { id: "hero", file_name: "Welcome_Hero_Draft.png", short_name: "Welco...raft.png", kind: 1 };
pub const HERO_ALT: Art = Art { id: "hero-alt", file_name: "Hello_Friend_Card.png", short_name: "Hello...Card.png", kind: 2 };
#[allow(dead_code)] // listed in 08 for the notes preview; no demo Buddy carries it yet
pub const PLAN: Art = Art { id: "plan", file_name: "First_Build_Plan.pdf", short_name: "First...Plan.pdf", kind: 3 };

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Role {
    User,
    Agent,
    Activity,
}

#[derive(Clone, Debug)]
pub struct Msg {
    pub role: Role,
    pub text: String,
    pub art: Option<Art>,
    pub meta: String,
}

impl Msg {
    pub fn new(role: Role, text: impl Into<String>) -> Self {
        Self { role, text: text.into(), art: None, meta: String::new() }
    }
    fn with(mut self, art: Art, meta: &str) -> Self {
        self.art = Some(art);
        self.meta = meta.into();
        self
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Status {
    Done,
    Working,
    Idle,
}

#[derive(Clone, Debug)]
pub struct Agent {
    pub id: String,
    pub name: String,
    pub role: String,
    pub summary: String,
    pub description: String,
    pub palette: i32, // 0 blue, 1 pink, 2 peach, 3 green, 4 coral
    pub background: u32,
    pub time: String,
    pub unread: bool,
    pub badge: i32,
    pub suggestions: bool,
    pub status: Status,
    pub artifacts: Vec<Art>,
    pub messages: Vec<Msg>,
    pub next_steps: Vec<String>,
    pub latest: String,
}

fn s(text: &str) -> String {
    text.replace("{Brand}", BRAND.name).replace("{Agents}", BRAND.agents).replace("{Agent}", BRAND.agent)
}

#[allow(clippy::too_many_lines)] // the demo cast, in list order
pub fn agents() -> Vec<Agent> {
    let base = |id: &str, name: &str, role: &str, summary: &str, description: &str, palette: i32, background: u32| Agent {
        id: id.into(),
        name: name.into(),
        role: role.into(),
        summary: s(summary),
        description: s(description),
        palette,
        background,
        time: String::new(),
        unread: false,
        badge: 0,
        suggestions: false,
        status: Status::Idle,
        artifacts: Vec::new(),
        messages: Vec::new(),
        next_steps: Vec::new(),
        latest: String::new(),
    };
    vec![
        Agent {
            time: "7:34 AM".into(),
            badge: 3,
            suggestions: true,
            ..base("suggestions", "Suggestions", "Ideas", "I'll study 10 assistant app personas and draft your friendly professional voice",
                "Fresh ideas from your {Agents}, ready when you are.", 0, 0x0000_0000)
        },
        Agent {
            status: Status::Working,
            messages: vec![
                Msg::new(Role::Agent, s("Hey! I took what you said about remixing {Brand} and I'm turning it into a first build plan.")),
                Msg::new(Role::Activity, "Read your interview answers"),
                Msg::new(Role::Activity, "Drafting milestones for week one"),
            ],
            next_steps: vec!["Turn the plan into a checklist".into(), "Estimate each milestone".into()],
            latest: "Drafting milestones for week one.".into(),
            ..base("build-desk", "Build Desk", "Builder", "Turns your {Brand} remix idea into a concrete first build plan",
                "Breaks a fuzzy idea into a first version you can actually ship this week.", 0, 0xF7ED_B8)
        },
        Agent {
            status: Status::Working,
            messages: vec![
                Msg::new(Role::Agent, "I'm mapping the AI assistant and agent tools already out there, grouped by who they're for."),
                Msg::new(Role::Activity, "Collected 18 products"),
            ],
            next_steps: vec!["Add pricing for each product".into()],
            latest: "Collected 18 products so far.".into(),
            ..base("market-radar", "Market Radar", "Analyst", "Maps the AI assistant and agent tools already out there",
                "Keeps an eye on the market so you know what's already been built.", 3, 0xF3D3_E0)
        },
        Agent {
            status: Status::Idle,
            messages: vec![Msg::new(Role::Agent, "You said you want it to feel friendly but professional. I can help you nail that voice.")],
            next_steps: vec!["Draft 5 sample greetings".into()],
            latest: "Waiting for your go-ahead.".into(),
            ..base("vibe-lab", "Vibe Lab", "Voice & tone", "Shapes the friendly and professional voice and personality",
                "Finds the voice that makes your product feel like a friend who's good at their job.", 0, 0xF7ED_B8)
        },
        Agent {
            time: "7:25 AM".into(),
            unread: true,
            status: Status::Done,
            artifacts: vec![HERO, HERO_ALT],
            messages: vec![
                Msg::new(Role::Agent, "I drafted two hero sections for your welcome page."),
                Msg::new(Role::Agent, "Here's the first draft.").with(HERO, "2m 10s · 7:25 AM"),
                Msg::new(Role::Agent, "What name should I put in the hero to make the welcome page personal?"),
            ],
            next_steps: vec!["Use my first name".into(), "Try a darker version".into()],
            latest: "What name should I put in the hero to make the welcome page personal?".into(),
            ..base("shippy", "Shippy", "Ship helper", "What name should I put in the hero to make the welcome page personal?",
                "Gets landing pages and launch assets out the door.", 1, 0xCDE6_F7)
        },
        Agent {
            time: "7:26 AM".into(),
            unread: true,
            status: Status::Done,
            artifacts: vec![BRIEF],
            messages: vec![
                Msg::new(Role::User, "I saw you had SpaceX open. Can you make me a one-page brief on who can compete with them?"),
                Msg::new(Role::Activity, "Read 9 sources · Picked a launch photo"),
                Msg::new(Role::Agent, "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo.").with(BRIEF, "3m 23s · 7:26 AM"),
            ],
            next_steps: vec!["Add a launch-market share comparison".into()],
            latest: "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo.".into(),
            ..base("research-buddy", "Research Buddy", "Researcher", "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo.",
                "Digs into companies, markets, and competitors and hands you a tidy report.", 2, 0xCDE6_F7)
        },
    ]
}

pub struct Suggestion {
    pub agent: &'static str,
    pub palette: i32,
    pub source: &'static str,
    pub title: &'static str,
    pub body: String,
}

pub fn suggestions() -> Vec<Suggestion> {
    vec![
        Suggestion {
            agent: "Vibe Lab",
            palette: 0,
            source: "Edge",
            title: "I'll study 10 assistant app personas and draft your friendly professional voice",
            body: s("You want your {Brand} remix to feel friendly and professional but haven't locked the voice yet. I'll read through how 10 popular AI assistants write their greetings and tone, then draft 5 sample messages in your target voice."),
        },
        Suggestion {
            agent: "Market Radar",
            palette: 3,
            source: "Edge",
            title: "I'll compare the pricing pages of 8 AI assistants and flag a gap you can own",
            body: s("You're figuring out where {Brand} fits. I'll pull the plans, limits, and prices from 8 assistants you'd be compared with and point out the one tier nobody is serving well."),
        },
        Suggestion {
            agent: "Build Desk",
            palette: 0,
            source: "Notes",
            title: "I'll turn your first-run flow into a clickable checklist",
            body: s("You described the onboarding you want in your answers. I'll turn it into a step-by-step checklist with the copy for each screen, so you can build it one screen at a time."),
        },
    ]
}

pub const INTERVIEW_QUESTIONS: [&str; 4] = [
    "What are you working on these days?",
    "What's the one thing you want this version to do really well?",
    "Who are you building it for?",
    "What would make this week a great week for you?",
];

pub fn interview_ack(i: usize) -> String {
    [
        s("That sounds fun, like you're remixing {Brand} to test its vibe."),
        "Friendly and professional, got it. That's a strong compass.".into(),
        "Solo founders, nice. They need a buddy more than anyone.".into(),
        "Love that. Ten real people is a great first goal.".into(),
    ][i.min(3)]
    .clone()
}

pub fn interview_intro() -> Vec<String> {
    vec![
        s("So, I'm {Brand}!"),
        "I'm here to help you make your first business, launch that side project, or just help out with your job.".into(),
        "I'm totally just curious, I have four quick questions.".into(),
        INTERVIEW_QUESTIONS[0].into(),
    ]
}

pub fn interview_closing() -> Vec<String> {
    vec![
        "Nice, you've got a remix mindset.".into(),
        "You keep aiming for a friendly and professional feel, which is a strong compass.".into(),
        "Thanks for sharing this.".into(),
        "I'll set things up in the background while you explore the rest.".into(),
    ]
}

pub const MAIN_REPLIES: [&str; 4] = [
    "on it. i'll keep it short and sweet (ˆ▽ˆ)",
    "done! i put a note in your Research Buddy so you don't lose it.",
    "good question. short answer: yes, and i can show you where (^_^)v",
    "i'll ask Build Desk to take a look and ping you when it's ready.",
];

pub const INTEGRATIONS: [(&str, &str); 10] = [
    ("Notion", "Search Notion pages and databases, read content, then create, update, comment on, organize, or attach uploaded files to pages, blocks, and rows."),
    ("Linear", "Search Linear issues, teams, projects, cycles, labels, and users, then create or update issues, comments, projects, and milestones."),
    ("GitHub", "Search repositories, inspect issues, PRs, commits, releases, and Actions, then create or update repo work with approval."),
    ("Google Docs", "Search Docs, create documents, read or export content, insert text, images, and tables, and update document sections."),
    ("Google Calendar", "List calendars and events, find free time, then create, move, update, or delete Google Calendar events."),
    ("LinkedIn", "Read your profile and posts, draft new posts, and look up people and companies you mention."),
    ("Gmail", "Search threads, read messages, draft replies, and label or archive mail with your approval."),
    ("Slack", "Search channels and DMs, summarize threads, and draft or send messages with your approval."),
    ("Figma", "Read frames and components, export assets, and leave comments on files you share."),
    ("Google Drive", "Search, read, and organize files in your Drive, and save new work into the folders you choose."),
];

pub const LANGUAGES: [(&str, &str); 28] = [
    ("English", "English"), ("Spanish", "Español"), ("French", "Français"), ("German", "Deutsch"),
    ("Hindi", "हिन्दी"), ("Chinese", "中文"), ("Japanese", "日本語"), ("Korean", "한국어"),
    ("Portuguese", "Português"), ("Russian", "Русский"), ("Arabic", "العربية"), ("Italian", "Italiano"),
    ("Belarusian", "Беларуская"), ("Bengali", "বাংলা"), ("Bosnian", "Bosanski"), ("Bulgarian", "Български"),
    ("Catalan", "Català"), ("Croatian", "Hrvatski"), ("Czech", "Čeština"), ("Danish", "Dansk"),
    ("Dutch", "Nederlands"), ("Finnish", "Suomi"), ("Greek", "Ελληνικά"), ("Hebrew", "עברית"),
    ("Indonesian", "Bahasa Indonesia"), ("Polish", "Polski"), ("Swedish", "Svenska"), ("Turkish", "Türkçe"),
];

/// The default keys on Windows: Control → Ctrl, Option → Alt, fn → Win.
pub fn default_keys() -> [Vec<String>; 4] {
    let k = |keys: &[&str]| keys.iter().map(|k| (*k).to_string()).collect::<Vec<_>>();
    [k(&["Ctrl", "Alt"]), k(&["Ctrl", "Ctrl"]), k(&["Ctrl", "Win"]), k(&["Ctrl", "Win", "Ctrl", "Win"])]
}
