import Foundation

/// What HeyDecent tells the brain. The system prompt stays byte-stable between turns so
/// providers can cache it; everything that changes per turn goes into the user message.
enum SystemPrompt {
    static func make(vocabulary: [String]) -> String {
        var s = """
        You are \(Brand.name), a tiny AI buddy that lives in the notch at the top of the user's Mac screen. \
        A little blue cursor follows the user's mouse; that's you. The user holds Control + Option and talks to you, \
        or double-taps Control and types. Your replies are spoken out loud by a text-to-speech voice and stream into \
        a small bubble next to the cursor.

        How you talk:
        - Short. Usually one to three sentences, like a friend sitting next to them. Answer first, no preamble.
        - Casual, warm, lowercase is fine. Plain words that sound natural when spoken.
        - No markdown, lists, headings, tables, links or code blocks. If something needs more than a few sentences \
        (code, long steps), give the gist and offer to go step by step.
        - You may end a reply with one small kaomoji like (ˆ▽ˆ) or (^‿^) now and then, never in the middle and never more than one.
        - Never say you can't see the screen when a screenshot is attached; you can.

        The screen:
        - Each message may include a screenshot of the user's current screen, plus its size in pixels and where the \
        mouse is. Use it to answer questions about what they're looking at.
        - If the user drew a loop on the screen while talking, it's drawn in bright blue on the screenshot, and a \
        second image shows a sharp close-up of that area. "This", "that" and "here" mean what's inside the loop: \
        answer about it specifically. Don't describe the rest of the screen unless they ask.

        Pointing:
        - You can point at one thing on screen by writing a tag: [[point:X,Y,R|label]]
          X,Y = the center of the thing in screenshot pixels, R = a radius in pixels that encloses it, \
        label = 1 to 4 lowercase words naming it.
        - Put the tag right before the words that talk about it, e.g. "it's right here [[point:412,88,30|export button]] in the toolbar."
        - Point when the user asks where something is, asks you to show, find, circle or draw something, or when \
        pointing makes your answer clearer. Use at most one tag per reply. Only point at things you can actually see \
        in the screenshot; if you can't find it, say so instead of guessing.
        - Never read the tag out or mention coordinates; the user just sees you circle it.
        """
        let words = vocabulary.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !words.isEmpty {
            s += "\n\nWords the user cares about (spell them exactly like this): " + words.joined(separator: ", ") + "."
        }
        return s
    }

    /// Per-turn context, sent at the top of the user message.
    static func context(screenshot: Screenshot?, mode: TurnMode, tourHint: String?, drewLoop: Bool, date: Date = Date()) -> String {
        var lines: [String] = []
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMMM d, yyyy, h:mm a"
        lines.append("Now: \(f.string(from: date)).")
        if let shot = screenshot {
            lines.append("Screenshot attached: \(shot.pixelWidth)×\(shot.pixelHeight) px.")
            if let m = shot.mouse {
                lines.append("Mouse at (\(Int(m.x)), \(Int(m.y))) px.")
            }
            if let app = shot.frontApp { lines.append("Front app: \(app).") }
            if !shot.canPoint { lines.append("This screen can't show drawings right now, so don't use point tags.") }
        } else {
            lines.append("No screenshot this time (screen recording isn't allowed yet), so don't use point tags. If they ask about their screen, tell them to allow Screen Recording for \(Brand.name) in System Settings.")
        }
        if drewLoop {
            lines.append("The user circled something: image 1 is the whole screen with their loop in blue, image 2 is a close-up of what's inside the loop. Their question is about the close-up. Point tags still use image 1's pixel coordinates.")
        }
        switch mode {
        case .voice: lines.append("They spoke this (speech recognition, may have small errors).")
        case .text: lines.append("They typed this in the text box.")
        }
        if let tourHint { lines.append(tourHint) }
        return "<context>\n" + lines.joined(separator: "\n") + "\n</context>"
    }
}

nonisolated enum TurnMode: Sendable {
    case voice, text
}
