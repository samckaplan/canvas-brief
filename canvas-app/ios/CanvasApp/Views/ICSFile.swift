import SwiftUI
import UniformTypeIdentifiers

/// Study blocks as an iCalendar file (RFC 5545), shared on demand. Mirrors canvas_brief/ics.py.
struct ICSFile: Transferable {
    let blocks: [StudyBlock]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .calendarEvent) { Data($0.text().utf8) }
            .suggestedFileName("study-plan.ics")
    }

    func text(now: Date = .now) -> String {
        let stamp = Self.utc(now.timeIntervalSince1970)
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//canvas-app//study sessions//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH"]
        for b in blocks where b.end > b.start {
            lines += ["BEGIN:VEVENT", "UID:\(b.itemId)-\(Self.utc(TimeInterval(b.start)))@canvas-app", "DTSTAMP:\(stamp)",
                      "DTSTART:\(Self.utc(TimeInterval(b.start)))", "DTEND:\(Self.utc(TimeInterval(b.end)))",
                      "SUMMARY:\(Self.escape(b.title))", "DESCRIPTION:Suggested study time from Canvas App.", "TRANSP:OPAQUE", "END:VEVENT"]
        }
        lines.append("END:VCALENDAR")
        return lines.map(Self.fold).joined(separator: "\r\n") + "\r\n"
    }

    private static func utc(_ t: TimeInterval) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
    }

    /// Fold at 75 octets; continuation lines start with a space. Splits between characters only.
    static func fold(_ line: String) -> String {
        var out: [String] = [], cur = "", size = 0, limit = 75
        for ch in line {
            let n = String(ch).utf8.count
            if size + n > limit { out.append(cur); cur = ""; size = 0; limit = 74 }
            cur.append(ch); size += n
        }
        out.append(cur)
        return out.joined(separator: "\r\n ")
    }
}
