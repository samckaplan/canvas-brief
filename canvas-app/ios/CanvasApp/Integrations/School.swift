import Foundation

/// One shape for every learning platform (Canvas, Google Classroom, Moodle).
/// Ids carry their source prefix ("canvas:…", "classroom:…", "moodle:…") so
/// several platforms can be connected at once without collisions.
struct SchoolCourse: Identifiable, Hashable {
    let id: String
    let source: String
    let name: String
    let code: String
    /// Percentage, when the platform reports one.
    let score: Double?
    let grade: String?
}

struct SchoolAssignment: Identifiable, Hashable {
    /// Also the task link id (`TaskItem.refId`).
    let id: String
    let courseID: String
    let name: String
    let due: String?
    let points: Double?
    let score: Double?
    let submitted: Bool
    let graded: Bool
    let missing: Bool
    let late: Bool
    let url: String?
}

struct SchoolAnnouncement: Identifiable, Hashable {
    let id: String
    let title: String
    let courseID: String
    let posted: Date?
    let text: String
    let url: String?
}

protocol SchoolSource {
    var sourceName: String { get }
    func courses() async throws -> [SchoolCourse]
    func missing(in courses: [SchoolCourse]) async throws -> [SchoolAssignment]
    func announcements(in courses: [SchoolCourse]) async throws -> [SchoolAnnouncement]
    func assignments(in course: SchoolCourse) async throws -> [SchoolAssignment]
    /// Open work as references for cross-referencing spoken tasks.
    func references() async throws -> [Reference]
}

extension SchoolAssignment {
    var asReference: Reference {
        Reference(id: id, source: String(id.prefix { $0 != ":" }), kind: "assignment", title: name,
                  course: courseID, due: due, url: url, points: points, submitted: submitted)
    }
}

/// "BIO 201: Cell Biology" → "BIO 201".
func courseCode(_ course: String) -> String {
    if let r = course.range(of: #"^[A-Z]{2,5}\s?\d{2,4}[A-Z]?"#, options: .regularExpression) { return String(course[r]) }
    return course.isEmpty ? "Inbox" : course
}
