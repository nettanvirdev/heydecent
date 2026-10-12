import Foundation

/// Product switches. Hidden features keep all their code and design; flip a flag to bring one back.
enum Features {
    /// Background agents ("Buddies"): the top-right stack and toasts, the notch peek, Home's agent
    /// list and chats, the onboarding interview and Agents/Integrations settings.
    /// Off until agents are real. QA: launch with `-buddies` to see them.
    static let buddies = ProcessInfo.processInfo.arguments.contains("-buddies")
    /// Sign-in, plans/Upgrade, usage limits and Invite & Earn. The product has no accounts.
    static let accounts = false
}
