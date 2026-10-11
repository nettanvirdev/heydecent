import SwiftUI

/// Miniature rendering of an artifact, drawn in SwiftUI so no assets are needed.
struct ArtifactThumbnail: View {
    let kind: ArtifactKind

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            switch kind {
            case .brief, .notes:
                ZStack(alignment: .topLeading) {
                    Color.white
                    VStack(alignment: .leading, spacing: w * 0.035) {
                        Capsule().fill(Color(hex: 0x1F3A68)).frame(width: w * 0.5, height: max(1, w * 0.04))
                        HStack(alignment: .top, spacing: w * 0.04) {
                            VStack(alignment: .leading, spacing: w * 0.025) {
                                ForEach(0..<5, id: \.self) { _ in Capsule().fill(Color(hex: 0xB9C1CF)).frame(height: max(0.6, w * 0.022)) }
                            }
                            if kind == .brief {
                                LinearGradient(colors: [Color(hex: 0x6C7FA8), Color(hex: 0x1C2335)], startPoint: .top, endPoint: .bottom)
                                    .overlay(Image(systemName: "airplane.departure").font(.system(size: w * 0.12)).foregroundStyle(.white.opacity(0.8)))
                                    .frame(width: w * 0.38, height: w * 0.26)
                            }
                        }
                        HStack(spacing: w * 0.03) {
                            ForEach(0..<2, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 1).strokeBorder(Color(hex: 0xC9D0DC), lineWidth: 0.5).frame(height: w * 0.2)
                            }
                        }
                        HStack(spacing: w * 0.03) {
                            ForEach(0..<2, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 1).strokeBorder(Color(hex: 0xC9D0DC), lineWidth: 0.5).frame(height: w * 0.2)
                            }
                        }
                        RoundedRectangle(cornerRadius: 1).fill(Color(hex: 0x1B2A44)).frame(height: w * 0.14)
                    }
                    .padding(w * 0.07)
                }
            case .webHero:
                ZStack {
                    LinearGradient(colors: [Color(hex: 0xFFF6EC), Color(hex: 0xFFE3CB)], startPoint: .top, endPoint: .bottom)
                    VStack(spacing: w * 0.05) {
                        Text("hello,\nfriend")
                            .font(.system(size: max(5, w * 0.17), weight: .black))
                            .foregroundStyle(Color(hex: 0xE8562A))
                            .multilineTextAlignment(.center)
                            .lineSpacing(-w * 0.04)
                        Capsule().fill(Color(hex: 0x1D1D1D)).frame(width: w * 0.42, height: w * 0.08)
                        ForEach(0..<3, id: \.self) { _ in Capsule().fill(Color(hex: 0xE2C9B4)).frame(width: w * 0.6, height: max(0.6, w * 0.025)) }
                    }
                }
            case .musicCard:
                ZStack {
                    LinearGradient(colors: [Color(hex: 0xF27A3D), Color(hex: 0xD9472B)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(Color(hex: 0x1ED760)).frame(width: w * 0.55)
                        .overlay(
                            VStack(spacing: w * 0.05) {
                                ForEach(0..<3, id: \.self) { i in
                                    Capsule().fill(.black.opacity(0.8)).frame(width: w * (0.34 - CGFloat(i) * 0.05), height: max(1, w * 0.05))
                                }
                            }
                            .rotationEffect(.degrees(-8))
                        )
                }
            }
        }
    }
}

/// The big tilted file card shown in chats ("Space...shot.pdf · PDF · Open").
struct ArtifactCard: View {
    let artifact: Artifact
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ArtifactThumbnail(kind: artifact.kind)
                    .frame(width: 112, height: 86)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
                VStack(alignment: .leading, spacing: 1) {
                    Text(artifact.shortName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x16161A))
                    Text("\(artifact.kind.label) · Open")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(hex: 0x6B6B78))
                }
            }
            .padding(10)
            .frame(width: 134)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0xF4F1FF), Color(hex: 0xE2DCF7)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            .rotationEffect(.degrees(hovering ? 0 : -2.5))
            .scaleEffect(hovering ? 1.03 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Full document preview pane (right side of Home).
struct DocumentPreview: View {
    let artifact: Artifact
    var onClose: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(artifact.fileName.count > 22 ? String(artifact.fileName.prefix(9)) + "..." + String(artifact.fileName.suffix(10)) : artifact.fileName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text("· \(artifact.kind.label)")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                IconButton(systemName: "arrow.up.forward.app", size: 13, frame: 26) {
                    CursorModel.shared.say("opening it in Preview… (demo)", hold: 2)
                }
                .help("Open in Preview")
                IconButton(systemName: "folder", size: 13, frame: 26) {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
                }
                .help("Show in Finder")
                IconButton(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", size: 13, frame: 26) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { expanded.toggle() }
                }
                .help(expanded ? "Shrink" : "Expand")
                IconButton(systemName: "xmark", size: 13, frame: 26, action: onClose)
                    .help("Close preview")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 50)

            ScrollView {
                page
                    .padding(.horizontal, 2)
            }
            .scrollIndicators(.never)
            .background(Color.white)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous))
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0x111113)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .frame(width: expanded ? 560 : 430)
    }

    @ViewBuilder
    private var page: some View {
        switch artifact.kind {
        case .brief: BriefPage()
        case .notes: NotesPage()
        case .webHero, .musicCard:
            ArtifactThumbnail(kind: artifact.kind)
                .aspectRatio(0.8, contentMode: .fit)
                .padding(20)
        }
    }
}

private struct BriefPage: View {
    private let navy = Color(hex: 0x1F3A68)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Capsule().fill(navy).frame(width: 18, height: 2.5)
                Text("SPACE LAUNCH / COMPETITOR SNAPSHOT").font(.system(size: 6.5, weight: .bold)).foregroundStyle(navy)
                Spacer()
                Text("11 OCTOBER 2026").font(.system(size: 6.5, weight: .semibold)).foregroundStyle(Color(hex: 0x6B7280))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("SpaceX: who can compete?").font(.system(size: 17, weight: .bold)).foregroundStyle(Color(hex: 0x111827))
                Text("A quick read on commercial launch rivals and adjacent pressure").font(.system(size: 8)).foregroundStyle(Color(hex: 0x6B7280))
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("THE SHORT VERSION").font(.system(size: 6.5, weight: .bold)).foregroundStyle(Color(hex: 0x2563EB))
                    Text("SpaceX's strongest moat is the operating model: reusable boosters, frequent flights and demand from its own satellite network. Rivals attack different slices: government heavy lift, new reusable capacity, smaller payloads and European institutional missions.")
                        .font(.system(size: 7.5)).foregroundStyle(Color(hex: 0x374151))
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0xF3F5F9)))
                VStack(alignment: .leading, spacing: 3) {
                    LinearGradient(colors: [Color(hex: 0x9FB3D9), Color(hex: 0x2A3550), Color(hex: 0x0F1424)], startPoint: .top, endPoint: .bottom)
                        .overlay(
                            VStack(spacing: 0) {
                                Image(systemName: "flame.fill").font(.system(size: 16)).foregroundStyle(Color(hex: 0xFFC46B)).rotationEffect(.degrees(180))
                            }
                            .offset(y: 18)
                        )
                        .overlay(Capsule().fill(.white).frame(width: 5, height: 34).offset(y: -6))
                        .frame(height: 74)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    Text("NASA SLS — LAUNCH PHOTO").font(.system(size: 5.5, weight: .bold)).foregroundStyle(Color(hex: 0x374151))
                }
                .frame(width: 130)
            }
            Text("Four competitors, four different pressure points").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Color(hex: 0x111827))
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    competitor("Blue Origin · New Glenn", "EMERGING HEAVY-LIFT CHALLENGER", "Reusable first-stage design and large-payload capacity make New Glenn the closest new heavy-lift entrant.")
                    competitor("ULA · Vulcan", "GOVERNMENT AND HIGH-ENERGY MISSIONS", "Vulcan brings an established national-security launch provider and access to demanding orbits.")
                }
                GridRow {
                    competitor("Rocket Lab · Electron / Neutron", "SMALL LAUNCH NOW, MEDIUM LIFT NEXT", "Electron serves the dedicated small-payload niche. Neutron is the planned medium-lift expansion.")
                    competitor("Arianespace · Ariane 6", "EUROPEAN INSTITUTIONAL DEMAND", "Ariane 6 gives Europe an independent heavy-launch option for public and commercial missions.")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("WHAT TO WATCH").font(.system(size: 6.5, weight: .bold)).foregroundStyle(Color(hex: 0x93C5FD))
                Text("The near-term contest is segmented, not one-for-one. Track New Glenn's repeatability, ULA's national-security share and Neutron's transition from development to service.")
                    .font(.system(size: 7.5)).foregroundStyle(.white)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0x1B2A44)))
            Text("SOURCES & IMAGE CREDIT").font(.system(size: 5.5, weight: .bold)).foregroundStyle(Color(hex: 0x6B7280))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func competitor(_ name: String, _ tag: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.system(size: 7.5, weight: .bold)).foregroundStyle(Color(hex: 0x111827))
            Text(tag).font(.system(size: 5.5, weight: .bold)).foregroundStyle(Color(hex: 0x2563EB))
            Text(text).font(.system(size: 6.5)).foregroundStyle(Color(hex: 0x4B5563))
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(Rectangle().fill(navy).frame(width: 2), alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(hex: 0xE5E7EB), lineWidth: 0.6))
    }
}

private struct NotesPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("First build plan").font(.system(size: 17, weight: .bold)).foregroundStyle(Color(hex: 0x111827))
            ForEach(["Week 1 · Notch + voice states", "Week 2 · Onboarding tour", "Week 3 · Buddies and Home", "Week 4 · Polish and invite 10 people"], id: \.self) { line in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "circle").font(.system(size: 9)).foregroundStyle(Color(hex: 0x2563EB)).padding(.top, 2)
                    Text(line).font(.system(size: 10)).foregroundStyle(Color(hex: 0x374151))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
