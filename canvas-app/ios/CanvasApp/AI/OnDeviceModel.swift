import Foundation
import FoundationModels

/// Apple's on-device model. Nothing leaves the phone in this mode.
enum OnDeviceModel {
    static var availabilityMessage: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "This \(Device.name) doesn't support Apple Intelligence. Use Private cloud instead."
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in Settings to use on-device mode."
        case .unavailable(.modelNotReady): "Apple Intelligence is still downloading. Try again in a few minutes."
        case .unavailable: "Apple Intelligence is unavailable right now."
        }
    }

    /// The ~3B on-device model loses items, invents ids and fakes completions with the full cloud
    /// prompt and the task list in context. Given only the words and a calendar it keeps every item,
    /// so here it just lists them; the change engine merges repeats into existing tasks.
    // shortcut: completing or cancelling by voice needs a cloud model; revisit when the on-device model handles ids.
    static let instructions = """
    List every separate thing the student says they need to do, in the order said. The text comes from speech recognition: expect sound-alike mistakes, missing punctuation, filler and self-corrections ("Tuesday, no wait, Wednesday" means Wednesday; "scratch that" removes the item just said). Use what they meant.
    Items that differ by day, number, class or person are separate items. Titles are short imperatives. Keep the day or time words as spoken in the title.
    Do not list the intro or small talk. A shopping list is one item.
    """

    @Generable
    struct Output {
        @Guide(description: "Every separate thing to do, in the order said; never skip one", .maximumCount(15))
        var items: [Item]
    }

    @Generable
    enum Repeat {
        case never, daily, weekdays, weekly, monthly
    }

    @Generable
    struct Item {
        @Guide(description: "Short imperative keeping what tells similar items apart and the spoken day or time, e.g. Read history chapter 6 on Thursday")
        var title: String
        @Guide(description: "For class work the school subject (Math, History, Chemistry); otherwise one of Home, Work, Errands, Health, Money, People")
        var list: String
        @Guide(description: "never unless the student said it happens every day, weekday, week or month")
        var repeats: Repeat
    }

    static func isTooLong(_ error: Error) -> Bool {
        if case .exceededContextWindowSize = error as? LanguageModelSession.GenerationError { return true }
        return false
    }

    /// One short stretch of speech as add ops, shaped like the cloud models' JSON.
    static func items(in transcript: String) async throws -> [[String: Any]] {
        if let problem = availabilityMessage { throw AIError(problem) }
        let session = LanguageModelSession(instructions: instructions)
        let calendar = Prompts.today().replacingOccurrences(of: "\nNEXT DAYS:", with: "; next days:")
        let prompt = "CALENDAR: today is \(calendar)\n\nSTUDENT SAID:\n\(transcript)"
        return try await session.respond(to: prompt, generating: Output.self).content.items.map { item in
            // Dates are parsed from the spoken words by the caller: the small model gets them wrong.
            var op: [String: Any] = ["op": "add", "title": item.title]
            if !item.list.isEmpty { op["list"] = item.list }
            if item.repeats != .never { op["repeat"] = "\(item.repeats)" }
            return op
        }
    }
}
