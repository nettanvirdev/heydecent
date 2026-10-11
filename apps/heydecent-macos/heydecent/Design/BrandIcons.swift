import SwiftUI

/// Lightweight stand-ins for third-party marks used in the integrations list.
/// Drawn from SF Symbols and shapes, not real logos.
enum IntegrationKind: String, CaseIterable, Identifiable {
    case notion = "Notion"
    case linear = "Linear"
    case github = "GitHub"
    case googleDocs = "Google Docs"
    case googleCalendar = "Google Calendar"
    case linkedin = "LinkedIn"
    case gmail = "Gmail"
    case slack = "Slack"
    case figma = "Figma"
    case googleDrive = "Google Drive"

    var id: String { rawValue }

    var blurb: String {
        switch self {
        case .notion: "Search Notion pages and databases, read content, then create, update, comment on, organize, or attach uploaded files to pages, blocks, and rows."
        case .linear: "Search Linear issues, teams, projects, cycles, labels, and users, then create or update issues, comments, projects, and milestones."
        case .github: "Search repositories, inspect issues, PRs, commits, releases, and Actions, then create or update repo work with approval."
        case .googleDocs: "Search Docs, create documents, read or export content, insert text, images, and tables, and update document sections."
        case .googleCalendar: "List calendars and events, find free time, then create, move, update, or delete Google Calendar events."
        case .linkedin: "Read your profile and posts, draft new posts, and look up people and companies you mention."
        case .gmail: "Search threads, read messages, draft replies, and label or archive mail with your approval."
        case .slack: "Search channels and DMs, summarize threads, and draft or send messages with your approval."
        case .figma: "Read frames and components, export assets, and leave comments on files you share."
        case .googleDrive: "Search, read, and organize files in your Drive, and save new work into the folders you choose."
        }
    }
}

struct IntegrationIcon: View {
    let kind: IntegrationKind
    var size: CGFloat = 26

    var body: some View {
        Group {
            switch kind {
            case .notion:
                RoundedRectangle(cornerRadius: size * 0.18).fill(.white)
                    .overlay(Text("N").font(.system(size: size * 0.66, weight: .black, design: .serif)).foregroundStyle(.black))
            case .linear:
                Circle().fill(LinearGradient(colors: [Color(hex: 0x8E95F2), Color(hex: 0x5E6AD2)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(
                        VStack(spacing: size * 0.08) {
                            ForEach(0..<3, id: \.self) { _ in Capsule().fill(.white.opacity(0.85)).frame(height: size * 0.07) }
                        }
                        .rotationEffect(.degrees(-45))
                        .padding(size * 0.22)
                    )
            case .github:
                Circle().fill(Color(hex: 0x24292F))
                    .overlay(Image(systemName: "cat.fill").font(.system(size: size * 0.5)).foregroundStyle(.white))
            case .googleDocs:
                RoundedRectangle(cornerRadius: size * 0.12).fill(Color(hex: 0x4285F4))
                    .frame(width: size * 0.74)
                    .overlay(Image(systemName: "text.alignleft").font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(.white))
            case .googleCalendar:
                RoundedRectangle(cornerRadius: size * 0.18).fill(Color(hex: 0x1A73E8))
                    .overlay(Text("31").font(.system(size: size * 0.48, weight: .bold)).foregroundStyle(.white))
            case .linkedin:
                RoundedRectangle(cornerRadius: size * 0.16).fill(Color(hex: 0x0A66C2))
                    .overlay(Text("in").font(.system(size: size * 0.6, weight: .heavy)).foregroundStyle(.white))
            case .gmail:
                RoundedRectangle(cornerRadius: size * 0.16).fill(.white)
                    .overlay(Image(systemName: "envelope.fill").font(.system(size: size * 0.5)).foregroundStyle(Color(hex: 0xEA4335)))
            case .slack:
                RoundedRectangle(cornerRadius: size * 0.2).fill(Color(hex: 0x4A154B))
                    .overlay(Image(systemName: "number").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white))
            case .figma:
                RoundedRectangle(cornerRadius: size * 0.2).fill(Color(hex: 0x1E1E1E))
                    .overlay(
                        VStack(spacing: 0) {
                            HStack(spacing: 0) { Circle().fill(Color(hex: 0xF24E1E)); Circle().fill(Color(hex: 0xFF7262)) }
                            HStack(spacing: 0) { Circle().fill(Color(hex: 0xA259FF)); Circle().fill(Color(hex: 0x1ABCFE)) }
                            HStack(spacing: 0) { Circle().fill(Color(hex: 0x0ACF83)); Color.clear }
                        }
                        .padding(size * 0.2)
                    )
            case .googleDrive:
                Triangle()
                    .fill(AngularGradient(colors: [Color(hex: 0x0F9D58), Color(hex: 0xF4B400), Color(hex: 0x4285F4), Color(hex: 0x0F9D58)], center: .center))
                    .padding(size * 0.08)
            }
        }
        .frame(width: size, height: size)
    }
}
