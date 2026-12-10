import Foundation
import NaturalLanguage

/// Apple's on-device NER and data detectors find what regexes cannot
/// (personal names, places, organisations, free-form addresses). The Rust
/// `Redactor` merges these with its own detectors and does the replacing.
enum EntityDetector {
    static func entities(in text: String) -> [Entity] {
        guard !text.isEmpty else { return [] }
        var out: [Entity] = []

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            let kind: EntityKind? = switch tag {
            case .personalName?: .person
            case .placeName?: .place
            case .organizationName?: .organization
            default: nil
            }
            if let kind, keep(String(text[range]), kind) { out.append(Entity(text: String(text[range]), kind: kind)) }
            return true
        }

        let types: NSTextCheckingResult.CheckingType = [.phoneNumber, .address, .link]
        if let detector = try? NSDataDetector(types: types.rawValue) {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                // Without a street the detector grabs task text like "101 and email Dr.".
                if match.resultType == .address, !isRealAddress(match, text[range]) { continue }
                let kind: EntityKind = switch match.resultType {
                case .phoneNumber: .phone
                case .address: .address
                default: match.url?.scheme == "mailto" ? .email : .url
                }
                out.append(Entity(text: String(text[range]), kind: kind))
            }
        }
        return out
    }

    /// Course and school words the tagger mistakes for names; redacting them blinds the model.
    private static let academic: Set<String> = [
        "grade", "grades", "unit", "bio", "biology", "english", "canvas", "quiz", "chapter", "lab", "exam", "test",
        "midterm", "final", "essay", "ap", "calc", "calculus", "math", "history", "chem", "chemistry", "physics",
        "econ", "psych", "stats", "spanish", "french", "moodle", "classroom", "google", "notion", "homework",
        "assignment", "project", "report", "class", "course", "week", "semester", "announcements", "romeo", "juliet",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    /// A city or zip, or "12 Main Street"; a bare number plus words is just a task ("101 and email Dr.").
    private static func isRealAddress(_ match: NSTextCheckingResult, _ text: Substring) -> Bool {
        guard text.count >= 6, let c = match.components else { return false }
        if c[.zip] != nil || c[.city] != nil { return true }
        guard let street = c[.street] else { return false }
        // Bias toward redacting: any "<number> <word>…" street counts, unless the word after the
        // number is glue ("101 and email Dr. Lee", "5 for history"), which is a task, not an address.
        if street.range(of: #"\b(po|p\.o\.)\s*box\s+\d"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return street.range(of: #"^\d+[a-z]?\s+(?!(?:and|or|for|to|of|at|in|by|on|with|the|a|an|is|are|more|less|times|minutes|hours|pages|problems|questions)\b)[\w.']+"#,
                            options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func keep(_ word: String, _ kind: EntityKind) -> Bool {
        // Names are always redacted ("April Chen"); only a whole-entity course word is let through.
        kind == .person || !academic.contains(word.lowercased())
    }
}
