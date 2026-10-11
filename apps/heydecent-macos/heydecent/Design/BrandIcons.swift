import SwiftUI

/// Lightweight stand-ins for third-party marks used in the "How'd you find this?" chips
/// and the integrations list. Drawn from SF Symbols and shapes, not real logos.
enum SourceKind: String, CaseIterable, Identifiable {
    case instagramAd = "Instagram Ad"
    case instagram = "Instagram"
    case youtubeAd = "YouTube Ad"
    case youtube = "YouTube"
    case tiktok = "TikTok"
    case x = "X/Twitter"
    case linkedin = "LinkedIn"
    case reddit = "Reddit"
    case chatgpt = "ChatGPT"
    case claude = "Claude"
    case google = "Google"
    case friend = "A friend"
    case other = "Other"

    var id: String { rawValue }

    /// Row layout matching the reference: 3, 3, 3, 3, 1.
    static let rows: [[SourceKind]] = [
        [.instagramAd, .instagram, .youtubeAd],
        [.youtube, .tiktok, .x],
        [.linkedin, .reddit, .chatgpt],
        [.claude, .google, .friend],
        [.other],
    ]
}

struct SourceIcon: View {
    let kind: SourceKind
    var size: CGFloat = 20

    var body: some View {
        Group {
            switch kind {
            case .instagramAd, .instagram:
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [Color(hex: 0xFEDA75), Color(hex: 0xFA7E1E), Color(hex: 0xD62976), Color(hex: 0x962FBF), Color(hex: 0x4F5BD5)],
                                       startPoint: .bottomLeading, endPoint: .topTrailing),
                        lineWidth: size * 0.12
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(LinearGradient(colors: [Color(hex: 0xFA7E1E), Color(hex: 0xD62976), Color(hex: 0x962FBF)], startPoint: .bottomLeading, endPoint: .topTrailing), lineWidth: size * 0.11)
                            .padding(size * 0.26)
                    )
            case .youtubeAd, .youtube:
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(Color(hex: 0xFF0033))
                    .frame(height: size * 0.72)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: size * 0.34))
                            .foregroundStyle(.white)
                    )
            case .tiktok:
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.9, weight: .heavy))
                    .foregroundStyle(.white)
                    .shadow(color: Color(hex: 0x25F4EE), radius: 0, x: -1.2, y: -1)
                    .shadow(color: Color(hex: 0xFE2C55), radius: 0, x: 1.2, y: 1)
            case .x:
                Text("𝕏")
                    .font(.system(size: size * 0.95, weight: .bold))
                    .foregroundStyle(.white)
            case .linkedin:
                RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
                    .fill(Color(hex: 0x0A66C2))
                    .overlay(Text("in").font(.system(size: size * 0.62, weight: .heavy)).foregroundStyle(.white))
            case .reddit:
                Circle()
                    .fill(Color(hex: 0xFF4500))
                    .overlay(
                        Image(systemName: "face.smiling.inverse")
                            .font(.system(size: size * 0.6, weight: .bold))
                            .foregroundStyle(.white)
                    )
            case .chatgpt:
                Image(systemName: "circle.hexagonpath")
                    .font(.system(size: size * 0.9, weight: .regular))
                    .foregroundStyle(.white)
            case .claude:
                Image(systemName: "asterisk")
                    .font(.system(size: size * 0.95, weight: .black))
                    .foregroundStyle(Color(hex: 0xD97757))
            case .google:
                Text("G")
                    .font(.system(size: size * 0.95, weight: .heavy))
                    .foregroundStyle(
                        AngularGradient(colors: [Color(hex: 0x4285F4), Color(hex: 0x34A853), Color(hex: 0xFBBC05), Color(hex: 0xEA4335), Color(hex: 0x4285F4)], center: .center)
                    )
            case .friend:
                Image(systemName: "person.2.fill")
                    .font(.system(size: size * 0.72))
                    .foregroundStyle(Color(hex: 0xA6A6AE))
            case .other:
                Image(systemName: "ellipsis")
                    .font(.system(size: size * 0.7, weight: .bold))
                    .foregroundStyle(Color(hex: 0xA6A6AE))
            }
        }
        .frame(width: size, height: size)
    }
}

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
