import Foundation
import FoundationModels

/// What Apple's on-device model says about one candidate moment.
@Generable
struct ClipReview {
    @Guide(description: "A punchy title for the short video, under 60 characters, no hashtags")
    var title: String

    @Guide(description: "The most attention-grabbing sentence of the excerpt, quoted exactly")
    var hook: String

    @Guide(description: "One sentence: why this does or doesn't work as a standalone short")
    var reason: String

    @Guide(description: "How well this would do as a short video, from 0 (boring, needs context) to 100 (exceptional)")
    var score: Int

    @Guide(description: "Three to five relevant hashtags, without the # sign")
    var hashtags: [String]
}

/// Ranks moments with the on-device Apple Intelligence model. It has a small context window,
/// so each candidate (about a minute of speech) is reviewed on its own.
enum AIReviewer {
    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    static var status: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Ready: Apple Intelligence ranks and titles your clips."
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return "This iPhone doesn't support Apple Intelligence (iPhone 15 Pro or newer). The offline scorer is used instead."
            case .appleIntelligenceNotEnabled:
                return "Turn on Apple Intelligence in the Settings app to use it. Until then the offline scorer is used."
            case .modelNotReady:
                return "Apple Intelligence is still downloading. The offline scorer is used until it's ready."
            @unknown default:
                return "Apple Intelligence isn't available. The offline scorer is used instead."
            }
        }
    }

    static let instructions = """
    You are a senior short-form video editor. You judge whether an excerpt from a long video \
    (podcast, interview, talk, stream) will work as a standalone vertical short on TikTok, YouTube Shorts \
    or Instagram Reels. Great shorts open with a strong hook, make sense without context, have a payoff \
    (punchline, insight, story resolution or quotable line) and carry energy or emotion. Score honestly: \
    reserve 90 and above for exceptional moments, and score low when the excerpt needs context or starts mid-thought.
    """

    static func review(text: String, duration: Double, focus: String) async throws -> ClipReview {
        let session = LanguageModelSession(instructions: instructions)
        var prompt = "Excerpt (\(Int(duration)) seconds):\n\"\"\"\n\(text.prefix(3000))\n\"\"\""
        if !focus.isEmpty {
            prompt += "\n\nThe creator wants clips about: \(focus). Score excerpts that don't match that lower."
        }
        let response = try await session.respond(to: prompt, generating: ClipReview.self)
        return response.content
    }
}
