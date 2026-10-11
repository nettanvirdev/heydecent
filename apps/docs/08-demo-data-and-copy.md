# 08 — Demo data & copy

All content shown before a backend exists (`App/DemoData.swift`, `App/Models.swift`). `{Brand}` = HeyDecent, `{Agents}` = Buddies, `{Agent}` = Buddy. Demo user: **Tanvir** / "Tanvir A." / tanvir@example.com (replace with the signed-in user's name; first name is used in "Hi, Tanvir." and "My name is Tanvir").

## Buddies (in list order)

| id | Name | Role | Palette / avatar bg | Time | Unread | Status | Summary (list subtitle) |
|---|---|---|---|---|---|---|---|
| suggestions | Suggestions | Ideas | sparkle gradient | 7:34 AM | — (badge 3) | — | I'll study 10 assistant app personas and draft your friendly professional voice |
| build-desk | Build Desk | Builder | blue / `#F7EDB8` | — | no | working | Turns your {Brand} remix idea into a concrete first build plan |
| market-radar | Market Radar | Analyst | green / `#F3D3E0` | — | no | working | Maps the AI assistant and agent tools already out there |
| vibe-lab | Vibe Lab | Voice & tone | blue / `#F7EDB8` | — | no | idle | Shapes the friendly and professional voice and personality |
| shippy | Shippy | Ship helper | pink / `#CDE6F7` | 7:25 AM | **yes** | done | What name should I put in the hero to make the welcome page personal? |
| research-buddy | Research Buddy | Researcher | peach / `#CDE6F7` | 7:26 AM | **yes** | done | Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo. |

Descriptions (profile panel):
- Suggestions — Fresh ideas from your {Agents}, ready when you are.
- Build Desk — Breaks a fuzzy idea into a first version you can actually ship this week.
- Market Radar — Keeps an eye on the market so you know what's already been built.
- Vibe Lab — Finds the voice that makes your product feel like a friend who's good at their job.
- Shippy — Gets landing pages and launch assets out the door.
- Research Buddy — Digs into companies, markets, and competitors and hands you a tidy report.

Messages / next steps / latest update / run time:
- **Build Desk:** agent "Hey! I took what you said about remixing {Brand} and I'm turning it into a first build plan." · activity "Read your interview answers" · activity "Drafting milestones for week one". Next: "Turn the plan into a checklist", "Estimate each milestone". Latest: "Drafting milestones for week one." 1m 05s.
- **Market Radar:** agent "I'm mapping the AI assistant and agent tools already out there, grouped by who they're for." · activity "Collected 18 products". Next: "Add pricing for each product". Latest: "Collected 18 products so far." 2m 41s.
- **Vibe Lab:** agent "You said you want it to feel friendly but professional. I can help you nail that voice." Next: "Draft 5 sample greetings". Latest: "Waiting for your go-ahead."
- **Shippy:** agent "I drafted two hero sections for your welcome page." · agent "Here's the first draft." + file Welcome_Hero_Draft.png (meta "2m 10s · 7:25 AM") · agent "What name should I put in the hero to make the welcome page personal?". Files: Welcome_Hero_Draft.png (webHero), Hello_Friend_Card.png (musicCard). Next: "Use my first name", "Try a darker version".
- **Research Buddy:** user "I saw you had SpaceX open. Can you make me a one-page brief on who can compete with them?" · activity "Read 9 sources · Picked a launch photo" · agent "Your one-page SpaceX competitor brief is ready with a NASA SLS launch photo." + file SpaceX_Competitor_Snapshot.pdf (meta "3m 23s · 7:26 AM"). Next: "Add a launch-market share comparison".

Files: `SpaceX_Competitor_Snapshot.pdf` → short "Space...shot.pdf" (brief) · `Welcome_Hero_Draft.png` → "Welco...raft.png" · `Hello_Friend_Card.png` → "Hello...Card.png" · `First_Build_Plan.pdf` → "First...Plan.pdf" (notes).

Spawn order: Shippy at intro 6 s, Research Buddy at 9 s; Build Desk, Market Radar, Vibe Lab when the interview ends; Suggestions and anything missing when the tour finishes.

## Suggestions (pager 1 of 3)

1. **Vibe Lab** · Safari — "I'll study 10 assistant app personas and draft your friendly professional voice" — "You want your {Brand} remix to feel friendly and professional but haven't locked the voice yet. I'll read through how 10 popular AI assistants write their greetings and tone, then draft 5 sample messages in your target voice."
2. **Market Radar** · Safari — "I'll compare the pricing pages of 8 AI assistants and flag a gap you can own" — "You're figuring out where {Brand} fits. I'll pull the plans, limits, and prices from 8 assistants you'd be compared with and point out the one tier nobody is serving well."
3. **Build Desk** · Notes — "I'll turn your first-run flow into a clickable checklist" — "You described the onboarding you want in your answers. I'll turn it into a step-by-step checklist with the copy for each screen, so you can build it one screen at a time."

## Interview

Intro bubbles: "So, I'm {Brand}!" · "I'm here to help you make your first business, launch that side project, or just help out with your job." · "I'm totally just curious, I have four quick questions." · then question 1.

| # | Question | Demo answer | Acknowledgement |
|---|---|---|---|
| 1 | What are you working on these days? | I'm remixing {Brand} to see how far the vibe goes. | That sounds fun, like you're remixing {Brand} to test its vibe. |
| 2 | What's the one thing you want this version to do really well? | Feel friendly but still professional. | Friendly and professional, got it. That's a strong compass. |
| 3 | Who are you building it for? | Solo founders who are juggling everything. | Solo founders, nice. They need a buddy more than anyone. |
| 4 | What would make this week a great week for you? | Shipping the onboarding and getting ten people to try it. | Love that. Ten real people is a great first goal. |

Closing: "Nice, you've got a remix mindset." · "You keep aiming for a friendly and professional feel, which is a strong compass." · "Thanks for sharing this." · "I'll set things up in the background while you explore the rest."

## Founder intro captions (one per 3 s)
1. (=^·^=) good morning! today's to-do list doesn't stand a chance.
2. hi, i'm the founder. thanks for giving this little buddy a home.
3. it lives in your notch and listens while you hold two keys.
4. it can see your screen, point at things, and draw on it.
5. and while we talk, it's already spinning up a few helpers for you.

## Cursor bubble lines
- Main replies (rotating): "on it. i'll keep it short and sweet (ˆ▽ˆ)" · "done! i put a note in your Research Buddy so you don't lose it." · "good question. short answer: yes, and i can show you where (^_^)v" · "i'll ask Build Desk to take a look and ping you when it's ready."
- After the tour: "(^_^)v hold control + option and i'll help you with anything"
- Talk step: "nice to meet you, tanvir (^‿^)"
- Draw step: "found something. watch this (ˆ▽ˆ)" · drawing demo: "here! watch this (ˆ▽ˆ)"
- Circle step: "nice circle! that's how you point at anything and ask about it." / "try drawing a little loop with the mouse while you hold the keys"
- Circle in main: "got it. that circled bit looks like a good place to start (ˆ▽ˆ)"
- Other tour holds: "i heard you! hit continue when you're ready (^_^)"
- Text mode found: "found it. that box is always a double-tap away (ˆ▽ˆ)"
- Suggestion accepted: "on it! i'll ping you when it's done (ˆ▽ˆ)"
- Voice preview: "hi! i'm cedar (ˆ▽ˆ)" (voice name lowercased)
- Copy: "copied!" · Follow up: "hold control + option and talk to {agent name lowercased}" · Delete demo: "demo mode: nothing was deleted (ˆ▽ˆ)" · Preview open: "opening it in Preview… (demo)"
- Annotation labels: "you are here", "your buddies", "i live up here", "photos app" (scene `draw`).

## Voices
Cedar (Warm default, tree, `#6FCF7F`) · Marin (Bright & natural, waves, `#6EA8FF`) · Alloy (Balanced, `#B9BCC6`) · Ash (Calm & even, cloud, `#9EA3AE`) · Ballad (Expressive, music note, `#B57CF2`) · Coral (Friendly, heart, `#F26B6B`) · Echo (Crisp, radio waves, `#6EA8FF`) · Sage (Measured, leaf, `#7ED38B`) · Shimmer (Light & airy, sparkle, `#F2D16B`) · Verse (Lively, speech bubble, `#F5A04B`). Speeds: 0.5x, 0.75x, 1x, 1.25x, 1.5x.

## Languages (name / native)
English, Spanish/Español, French/Français, German/Deutsch, Hindi/हिन्दी, Chinese/中文, Japanese/日本語, Korean/한국어, Portuguese/Português, Russian/Русский, Arabic/العربية, Italian/Italiano, Belarusian/Беларуская, Bengali/বাংলা, Bosnian/Bosanski, Bulgarian/Български, Catalan/Català, Croatian/Hrvatski, Czech/Čeština, Danish/Dansk, Dutch/Nederlands, Finnish/Suomi, Greek/Ελληνικά, Hebrew/עברית, Indonesian/Bahasa Indonesia, Polish/Polski, Swedish/Svenska, Turkish/Türkçe.

## Integrations
| Name | Description |
|---|---|
| Notion | Search Notion pages and databases, read content, then create, update, comment on, organize, or attach uploaded files to pages, blocks, and rows. |
| Linear | Search Linear issues, teams, projects, cycles, labels, and users, then create or update issues, comments, projects, and milestones. |
| GitHub | Search repositories, inspect issues, PRs, commits, releases, and Actions, then create or update repo work with approval. |
| Google Docs | Search Docs, create documents, read or export content, insert text, images, and tables, and update document sections. |
| Google Calendar | List calendars and events, find free time, then create, move, update, or delete Google Calendar events. |
| LinkedIn | Read your profile and posts, draft new posts, and look up people and companies you mention. |
| Gmail | Search threads, read messages, draft replies, and label or archive mail with your approval. |
| Slack | Search channels and DMs, summarize threads, and draft or send messages with your approval. |
| Figma | Read frames and components, export assets, and leave comments on files you share. |
| Google Drive | Search, read, and organize files in your Drive, and save new work into the folders you choose. |

## Plans (Upgrade modal)
- **Free** $0 — 25 talks / month · 25 agent messages · 3 {Agents} (current plan)
- **Plus** $12 yearly / $15 monthly — 500 talks / month · 500 agent messages · Unlimited {Agents} · Routines
- **Pro** $29 yearly / $36 monthly — Unlimited talks · Unlimited agent messages · Computer use · Priority models
Segment: "Monthly" / "Yearly · save 20%". Choose → "Checkout for {plan} isn't connected in this demo."

## What's new
- 1.0.0 (1) · Today — Quick peek on notch hover · Circle anything and ask about it · Voice speed control
- 0.9.0 · Last week — {Agents} can run routines · New voices: Marin and Cedar · Text mode with a double-tap of control

## Invite & Earn
Link `heydecent.app/r/tanvir` (copies `https://heydecent.app/r/tanvir`). Stats: Friends invited 0 · Paying friends 0 · You've earned $0.00. Steps: 1 Share your link — "Send it to friends, post it, put it in your bio." · 2 They try {Brand} — "Anyone who signs up with your link is yours for good." · 3 You get paid — "Earn 30% of every payment they make, every month, for as long as they stay."

## Misc copy
- Peek / sidebar footer: "Apps +", "Invite & Earn". Upgrade button: "✦ Upgrade". Search placeholder: "Search".
- Text mode placeholder: "ask {Brand}...". Chat type placeholder: "Type…". Composer caption: "Release to send".
- Routines empty: "No routines yet. Ask this {Agent} to do something “every morning”, “every few hours”, or “every Monday” and it will run here on repeat." Artifacts empty: "Files this {Agent} makes will show up here."
- Agents footnote: "{Brand} stays quiet while you're on a call or sharing your screen, and in Do Not Disturb your scheduled routines finish quietly. Finished work waits in the chat and the notch shows how many {Agents} have something new."
- Confirm dialogs: "Log out?" — "You'll go back to the welcome screen. Your {Agents} stay on this Mac." · "Delete your account?" — "This permanently erases your account and all its data. This is a demo, so nothing is actually deleted." · Community: "This opens in your browser in the full version."
- New Buddy: "Give it a name and a job. It starts working right away." Fields "Name" (e.g. Inbox Zero), "What should it do?" (e.g. Every morning, summarize my unread email). Greeting: "Hi! I'm {name}. I'll get started on that now." / "Tell me what you need."
- Chat send reply: "Got it. I'll take care of “{text}” and drop the result here when it's ready."
- Custom connector: "Connect any MCP server your {Agents} should reach." Fields Name ("My tools"), Server URL ("https://example.com/mcp").
- Feedback: "Request a feature" — "Tell us what would make {Brand} better." · "Report a bug" — "Sends diagnostics along so we can actually fix it." · sent: "Thanks! We read every one of these."
