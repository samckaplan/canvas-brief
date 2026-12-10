import EventKit
import Foundation

/// Apple Reminders and Calendar, entirely on device. Calendar includes any
/// Google Calendar (and therefore Notion Calendar) account added in iOS
/// Settings › Calendar › Accounts.
final class EventKitBridge {
    static let shared = EventKitBridge()
    private let store = EKEventStore()
    private static let listName = "Canvas App"

    var remindersAuthorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }
    var calendarAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestReminders() async -> Bool { (try? await store.requestFullAccessToReminders()) ?? false }
    func requestCalendar() async -> Bool { (try? await store.requestFullAccessToEvents()) ?? false }

    /// Open reminders from every list except the one this app writes to.
    func openReminders() async -> [Reference] {
        guard remindersAuthorized else { return [] }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                let refs = (reminders ?? []).filter { $0.calendar?.title != Self.listName }.prefix(200).map { r in
                    Reference(
                        id: "reminders:\(r.calendarItemIdentifier)",
                        source: "reminders",
                        kind: "reminder",
                        title: r.title ?? "Untitled",
                        course: r.calendar?.title ?? "Reminders",
                        due: r.dueDateComponents?.date.map { Due.string($0, hasTime: r.dueDateComponents?.hour != nil) },
                        url: nil,
                        points: nil,
                        submitted: false
                    )
                }
                continuation.resume(returning: Array(refs))
            }
        }
    }

    /// Upcoming events (context for due dates, e.g. "before my exam").
    func upcomingEvents(days: Int = 14) -> [Reference] {
        guard calendarAuthorized else { return [] }
        let end = Calendar.current.date(byAdding: .day, value: days, to: .now)!
        let predicate = store.predicateForEvents(withStart: .now, end: end, calendars: nil)
        return store.events(matching: predicate).prefix(150).map { e in
            Reference(
                id: "calendar:\(e.calendarItemIdentifier)",
                source: "calendar",
                kind: "event",
                title: e.title ?? "Event",
                course: e.calendar?.title ?? "Calendar",
                due: Due.string(e.startDate, hasTime: !e.isAllDay),
                url: nil,
                points: nil,
                submitted: false
            )
        }
    }

    /// Timed events between two dates (all-day events and earlier study blocks don't block time).
    func busy(from: Date, to: Date) -> [DateInterval] {
        guard calendarAuthorized else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
            .filter { !$0.isAllDay && $0.calendar?.title != Self.studyCalendar && $0.endDate > $0.startDate }
            .map { DateInterval(start: $0.startDate, end: $0.endDate) }
    }

    private static let studyCalendar = "Study Plan"

    /// Replace future study blocks in the "Study Plan" calendar with these.
    func saveStudyBlocks(_ blocks: [StudyBlock]) throws -> Int {
        let calendar: EKCalendar
        if let existing = store.calendars(for: .event).first(where: { $0.title == Self.studyCalendar }) {
            calendar = existing
        } else {
            calendar = EKCalendar(for: .event, eventStore: store)
            calendar.title = Self.studyCalendar
            calendar.cgColor = CGColor(red: 0.35, green: 0.34, blue: 0.84, alpha: 1)
            guard let source = store.defaultCalendarForNewEvents?.source ?? store.sources.first(where: { $0.sourceType == .local }) else {
                throw AIError("No calendar account is available on this \(Device.name).")
            }
            calendar.source = source
            try store.saveCalendar(calendar, commit: true)
        }
        let future = store.predicateForEvents(withStart: .now, end: .now.addingTimeInterval(60 * 86_400), calendars: [calendar])
        for old in store.events(matching: future) { try store.remove(old, span: .thisEvent, commit: false) }
        for b in blocks {
            let e = EKEvent(eventStore: store)
            e.calendar = calendar
            e.title = "Study: \(b.title)"
            e.notes = b.list
            e.startDate = Date(timeIntervalSince1970: TimeInterval(b.start))
            e.endDate = Date(timeIntervalSince1970: TimeInterval(b.end))
            try store.save(e, span: .thisEvent, commit: false)
        }
        try store.commit()
        return blocks.count
    }

    /// Mirror a task into the "Canvas App" list in Reminders.
    func push(_ task: TaskItem) throws -> String {
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = try appList()
        apply(task, to: reminder)
        try store.save(reminder, commit: true)
        return "reminders:\(reminder.calendarItemIdentifier)"
    }

    func update(_ externalID: String, from task: TaskItem) throws {
        guard let reminder = store.calendarItem(withIdentifier: String(externalID.dropFirst("reminders:".count))) as? EKReminder else { return }
        apply(task, to: reminder)
        try store.save(reminder, commit: true)
    }

    private func apply(_ task: TaskItem, to reminder: EKReminder) {
        reminder.title = task.title
        reminder.notes = task.notes.isEmpty ? nil : task.notes
        reminder.priority = [0, 9, 5, 1][Int(min(task.priority, 3))]
        reminder.isCompleted = task.status == .done
        if let date = Due.date(task.due) {
            let fields: Set<Calendar.Component> = Due.hasTime(task.due) ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            reminder.dueDateComponents = Calendar.current.dateComponents(fields, from: date)
        } else {
            reminder.dueDateComponents = nil
        }
    }

    private func appList() throws -> EKCalendar {
        if let existing = store.calendars(for: .reminder).first(where: { $0.title == Self.listName }) { return existing }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = Self.listName
        list.cgColor = CGColor(red: 1, green: 0.58, blue: 0, alpha: 1)
        guard let source = store.defaultCalendarForNewReminders()?.source ?? store.sources.first(where: { $0.sourceType == .local }) else {
            throw AIError("No Reminders account is available on this \(Device.name).")
        }
        list.source = source
        try store.saveCalendar(list, commit: true)
        return list
    }
}
