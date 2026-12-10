import AppIntents

/// Siri, Shortcuts, Spotlight and the Action Button.
struct StartTalkingIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Canvas App"
    static let description = IntentDescription("Opens Canvas App and starts listening.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = AppModel.shared
        if model.transcriber.phase == .idle { await model.toggleRecording() }
        return .result()
    }
}

struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Task"
    static let description = IntentDescription("Adds a task to Canvas App. Dates like “tomorrow at 3pm” are understood.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Task", requestValueDialog: "What do you need to do?")
    var task: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let parsed = QuickAdd.parse(task)
        guard let added = AppModel.shared.addTask(title: parsed.title, due: parsed.due) else {
            throw AIError("Couldn't add that task.")
        }
        let when = Due.label(added.due).map { ", due \($0)" } ?? ""
        return .result(dialog: IntentDialog(stringLiteral: "Added \(added.title)\(when)."))
    }
}

struct DueTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Due Today"
    static let description = IntentDescription("Tells you what's due today and overdue.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        let due = model.tasks.filter { $0.status == .open && (Due.isToday($0.due) || Due.isOverdue($0.due)) }
        let text: String
        if due.isEmpty {
            text = "Nothing is due today."
        } else if model.settings.lockEnabled {
            // The in-app lock is on: give the count, not the titles.
            text = "You have \(due.count) task\(due.count == 1 ? "" : "s") due today. Open Canvas App to see them."
        } else {
            text = "\(due.count) due today: \(due.prefix(5).map(\.title).joined(separator: ", "))."
        }
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

struct CanvasShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartTalkingIntent(),
                    phrases: ["Talk to \(.applicationName)", "Brain dump in \(.applicationName)"],
                    shortTitle: "Talk", systemImageName: "waveform")
        AppShortcut(intent: AddTaskIntent(),
                    phrases: ["Add a task in \(.applicationName)", "Add to \(.applicationName)"],
                    shortTitle: "Add Task", systemImageName: "plus.circle")
        AppShortcut(intent: DueTodayIntent(),
                    phrases: ["What's due today in \(.applicationName)", "What do I have due in \(.applicationName)"],
                    shortTitle: "Due Today", systemImageName: "calendar")
    }
}
