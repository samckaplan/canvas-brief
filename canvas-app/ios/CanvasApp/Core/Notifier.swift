import Foundation
import UserNotifications

/// Due-date reminders, a morning summary and the app badge, all scheduled
/// locally. Nothing goes through a push server.
enum Notifier {
    private static let prefix = "canvasapp."

    /// Idempotent: the delegate must be set before a tap or a foreground delivery, and the due category carries the actions.
    static func setup() {
        let center = UNUserNotificationCenter.current()
        center.delegate = NotifierDelegate.shared
        center.setNotificationCategories([UNNotificationCategory(identifier: "due", actions: [
            UNNotificationAction(identifier: "done", title: "Done", options: [.foreground]),
            UNNotificationAction(identifier: "snooze1h", title: "Snooze 1 hour", options: [.foreground]),
            UNNotificationAction(identifier: "tomorrow", title: "Tomorrow", options: [.foreground]),
        ], intentIdentifiers: [])])
    }

    static func requestPermission() async -> Bool {
        setup()
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func reschedule(tasks: [TaskItem], dueReminders: Bool, morningSummary: Bool, streak: DailyProgress? = nil) async {
        setup()
        let center = UNUserNotificationCenter.current()
        let ours = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        guard !Task.isCancelled else { return }
        center.removePendingNotificationRequests(withIdentifiers: ours)
        let open = tasks.filter { $0.status == .open }
        let cal = Calendar.current
        try? await center.setBadgeCount(dueReminders ? open.filter { Due.isToday($0.due) || Due.isOverdue($0.due) }.count : 0)

        var requests: [UNNotificationRequest] = []
        if dueReminders {
            // 30 minutes before timed tasks, 9:00 on the day for date-only ones; iOS keeps at most 64 pending.
            let upcoming = open.compactMap { t -> (TaskItem, Date)? in
                guard let due = Due.date(t.due) else { return nil }
                // Inside the 30-minute lead the reminder fires at the due time instead of being dropped.
                let lead = due.addingTimeInterval(-30 * 60)
                let fire = Due.hasTime(t.due) ? (lead > .now ? lead : due) : cal.date(bySettingHour: 9, minute: 0, second: 0, of: due)!
                return fire > .now && fire < .now.addingTimeInterval(14 * 86_400) ? (t, fire) : nil
            }
            for (t, fire) in upcoming.sorted(by: { $0.1 < $1.1 }).prefix(50) {
                let c = UNMutableNotificationContent()
                c.title = t.title
                c.subtitle = t.list
                c.body = Due.date(t.due).map { Due.hasTime(t.due) ? "Due at \($0.formatted(date: .omitted, time: .shortened))" : "Due today" } ?? "Due soon"
                c.sound = .default
                c.threadIdentifier = "due." + t.list
                c.categoryIdentifier = "due"
                c.userInfo = ["id": t.id]
                requests.append(UNNotificationRequest(identifier: prefix + "due." + t.id, content: c, trigger: trigger(fire)))
            }
        }
        if morningSummary {
            // One summary per morning for the next week, with that day's counts and no task names.
            for offset in 0..<7 {
                let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: .now))!
                let fire = cal.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
                guard fire > .now else { continue }
                let dueToday = open.filter { Due.date($0.due).map { cal.isDate($0, inSameDayAs: day) } ?? false }.count
                let overdue = open.filter { Due.date($0.due).map { $0 < day } ?? false }.count
                guard dueToday + overdue > 0 else { continue }
                let c = UNMutableNotificationContent()
                c.title = "Today in Canvas App"
                c.body = [dueToday > 0 ? "\(dueToday) due today" : nil, overdue > 0 ? "\(overdue) overdue" : nil]
                    .compactMap { $0 }.joined(separator: " · ")
                c.threadIdentifier = "summary"
                requests.append(UNNotificationRequest(identifier: prefix + "summary.\(offset)", content: c, trigger: trigger(fire)))
            }
        }
        if let streak, let fire = streakReminderDate(streak, now: .now, calendar: cal) {
            let c = UNMutableNotificationContent()
            c.title = "Keep your \(streak.streak)-day streak"
            c.body = "One finished task or a few minutes of study keeps it going."
            c.threadIdentifier = "streak"
            requests.append(UNNotificationRequest(identifier: prefix + "streak", content: c, trigger: trigger(fire)))
        }
        for r in requests {
            guard !Task.isCancelled else { return }
            try? await center.add(r)
        }
    }

    /// The end of a focus session. Kept apart from the rescheduled set, and names no task.
    static func focusEnds(at date: Date, minutes: Int) {
        setup()
        focusTask?.cancel()
        focusTask = Task {
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined { _ = await requestPermission(); status = await center.notificationSettings().authorizationStatus }
            // cancelFocus may have run while we waited; a prompt answered after the end must not fire at once.
            guard !Task.isCancelled, date > .now, status != .denied, status != .notDetermined else { return }
            await add(focusRequest(at: date, minutes: minutes))
        }
    }

    nonisolated(unsafe) private static var focusTask: Task<Void, Never>?

    private static func add(_ r: UNNotificationRequest) async { try? await UNUserNotificationCenter.current().add(r) }

    private static func focusRequest(at date: Date, minutes: Int) -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        c.title = "Focus session done"
        c.body = "\(minutes) minutes. Open Canvas App to log the time."
        c.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        return UNNotificationRequest(identifier: focusID, content: c, trigger: trigger)
    }

    static func cancelFocus() {
        focusTask?.cancel()
        focusTask = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [focusID])
    }

    private static let focusID = "focus.end"

    static func streakReminderDate(_ streak: DailyProgress, now: Date, calendar: Calendar) -> Date? {
        guard streak.streak > 0,
              let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now) else { return nil }
        if !streak.activeToday && tonight > now { return tonight }
        guard streak.activeToday || streak.freezes > 0,
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return nil }
        return calendar.date(bySettingHour: 20, minute: 0, second: 0, of: tomorrow)
    }

    private static func trigger(_ date: Date) -> UNCalendarNotificationTrigger {
        UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date), repeats: false)
    }
}

/// Shows banners while the app is frontmost (Focus is full screen) and runs the due-reminder actions.
final class NotifierDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotifierDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["id"] as? String else { return }
        let action = response.actionIdentifier
        // The actions open the app; wait (up to a minute) for the vault to be unlocked and loaded instead of dropping the tap.
        for _ in 0..<60 {
            if await MainActor.run(body: { AppModel.shared.store != nil && AppModel.shared.tasks.contains { $0.id == id } }) { break }
            try? await Task.sleep(for: .seconds(1))
        }
        await MainActor.run {
            let model = AppModel.shared
            guard model.store != nil, var task = model.tasks.first(where: { $0.id == id }) else { return }
            switch action {
            case "done": if task.status == .open { model.toggleDone(task) }
            case "snooze1h": task.due = Due.string(.now.addingTimeInterval(3600), hasTime: true); model.save(task)
            case "tomorrow": model.snooze(task, days: 1)
            default: break
            }
        }
    }
}

/// Small time-limited cache, safe to share across concurrent tasks.
actor TTLCache<Value> {
    private var items: [String: (at: Date, value: Value)] = [:]
    private let ttl: TimeInterval

    init(ttl: TimeInterval) { self.ttl = ttl }

    func get(_ key: String) -> Value? {
        guard let item = items[key], Date.now.timeIntervalSince(item.at) < ttl else { return nil }
        return item.value
    }

    func put(_ key: String, _ value: Value) { items[key] = (.now, value) }
}
