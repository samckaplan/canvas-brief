import SwiftUI

/// Reminders-style list colours: stable per list name, from the system palette.
enum ListStyle {
    private static let palette: [Color] = [.blue, .red, .orange, .green, .purple, .pink, .teal, .indigo, .brown, .mint, .cyan, .yellow]

    static func color(_ list: String) -> Color {
        switch list {
        case "Inbox": return .gray
        case "Health": return .pink
        case "People": return .orange
        case "Errands": return .green
        case "Home": return .brown
        case "Work": return .indigo
        case "Money": return .mint
        default:
            let sum = list.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            return palette[sum % palette.count]
        }
    }

    static func symbol(_ list: String) -> String {
        switch list {
        case "Inbox": "tray.fill"
        case "Health": "heart.fill"
        case "People": "person.2.fill"
        case "Errands": "cart.fill"
        case "Home": "house.fill"
        case "Work": "briefcase.fill"
        case "Money": "dollarsign"
        default: list.range(of: #"^[A-Z]{2,5}\s?\d{2,4}"#, options: .regularExpression) != nil ? "graduationcap.fill" : "list.bullet"
        }
    }
}

enum SourceStyle {
    static func symbol(_ source: String) -> String {
        switch source {
        case "canvas": "graduationcap.fill"
        case "classroom": "studentdesk"
        case "moodle": "building.columns.fill"
        case "reminders": "checklist"
        case "calendar": "calendar"
        case "notion": "doc.text.fill"
        case "google tasks": "checkmark.circle.fill"
        default: "link"
        }
    }

    static func name(_ source: String) -> String {
        switch source {
        case "canvas": "Canvas"
        case "classroom": "Classroom"
        case "moodle": "Moodle"
        case "reminders": "Reminders"
        case "calendar": "Calendar"
        case "notion": "Notion"
        case "google tasks": "Google Tasks"
        default: source.capitalized
        }
    }
}

extension ChangeKind {
    var symbol: String {
        switch self {
        case .added: "plus.circle.fill"
        case .updated: "pencil.circle.fill"
        case .merged: "arrow.triangle.merge"
        case .completed: "checkmark.circle.fill"
        case .reopened: "arrow.uturn.backward.circle.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .added: .blue
        case .updated: .orange
        case .merged: .purple
        case .completed: .green
        case .reopened: .teal
        case .cancelled: .gray
        }
    }

    var verb: String {
        switch self {
        case .added: "Added"
        case .updated: "Updated"
        case .merged: "Merged"
        case .completed: "Completed"
        case .reopened: "Reopened"
        case .cancelled: "Cancelled"
        }
    }
}

extension TaskItem: Identifiable {}
extension Reference: Identifiable {}
extension Message: Identifiable {}
