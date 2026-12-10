import SwiftUI

enum TaskFilter: Hashable {
    case today, scheduled, all, important, completed, linked
    case list(String)

    var title: String {
        switch self {
        case .today: "Today"
        case .scheduled: "Scheduled"
        case .all: "All"
        case .important: "Important"
        case .completed: "Completed"
        case .linked: "Linked"
        case .list(let name): name
        }
    }

    var symbol: String {
        switch self {
        case .today: "calendar"
        case .scheduled: "calendar.badge.clock"
        case .all: "tray.fill"
        case .important: "flag.fill"
        case .completed: "checkmark"
        case .linked: "link"
        case .list(let name): ListStyle.symbol(name)
        }
    }

    var color: Color {
        switch self {
        case .today: .indigo
        case .scheduled: .red
        case .all: .blue
        case .important: .orange
        case .completed: .gray
        case .linked: .purple
        case .list(let name): ListStyle.color(name)
        }
    }

    func includes(_ t: TaskItem) -> Bool {
        switch self {
        case .completed: return t.status == .done
        default: guard t.status == .open else { return false }
        }
        switch self {
        case .today: return Due.isToday(t.due) || Due.isOverdue(t.due)
        case .scheduled: return t.due != nil
        case .important: return t.priority >= 3
        case .linked: return t.refId != nil
        case .list(let name): return t.list == name
        default: return true
        }
    }
}

struct TasksHomeView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var grouping: Grouping = .date
    @State private var showCompleted = false
    @State private var newTask = false
    /// Mac: rows picked with click, ⇧/⌘-click, for the keyboard and right-click actions.
    @State private var selection = Set<String>()
    @State private var confirmDelete = false
    private let trash = TrashBin.shared
    @FocusState private var adding: Bool

    private var scope: TaskFilter { model.taskScope }

    enum Grouping: String, CaseIterable, Identifiable {
        case date = "Due Date", list = "List"
        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var model = model
        // Searching looks at every task, finished ones too, like Reminders.
        let open = model.tasks.filter { search.isEmpty ? scope.includes($0) : ($0.status != .cancelled && matches($0)) }
        let live = open.filter { $0.status != .done }
        let finished = open.filter { $0.status == .done }.sorted { ($0.completedAt ?? 0) > ($1.completedAt ?? 0) }
        NavigationStack {
            List(selection: selectable) {
                if search.isEmpty {
                    #if os(macOS)
                    // The sidebar has the smart lists, lists and rings; here the list's name and a field to add to it.
                    Section { ListHeader(scope: scope, count: open.count, adding: $adding) }
                        .listRowSeparator(.hidden)
                    #else
                    if let progress = model.progress {
                        Section {
                            Button { model.showProgress = true } label: { ProgressSummaryRow(progress: progress) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Shows your streak, goals and awards")
                        }
                    }
                    Section { FilterChips(scope: $model.taskScope) }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    #endif
                    // In the list, not over it: an overlay drew on top of "Due soon in your apps".
                    if open.isEmpty && !showCompleted {
                        Section {
                            let e = emptyState
                            ContentUnavailableView {
                                Label(e.title, systemImage: e.symbol)
                            } description: {
                                Text(e.text)
                            } actions: {
                                if scope != .completed && scope != .linked { Button("New Task", action: startNewTask) }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
                switch grouping {
                case .date:
                    ForEach(DateBucket.allCases) { bucket in
                        let rows = live.filter { DateBucket.of($0.due) == bucket }.sorted(by: Self.order)
                        if !rows.isEmpty {
                            Section {
                                ForEach(rows) { TaskRow(task: $0, showList: !isList) }
                            } header: {
                                Text(bucket.title).foregroundStyle(bucket == .overdue ? .red : .secondary)
                            }
                        }
                    }
                case .list:
                    ForEach(Array(Set(live.map(\.list))).sorted(), id: \.self) { list in
                        Section {
                            ForEach(live.filter { $0.list == list }.sorted(by: Self.order)) { TaskRow(task: $0, showList: false) }
                        } header: {
                            Label(list, systemImage: ListStyle.symbol(list)).foregroundStyle(ListStyle.color(list))
                        }
                    }
                }
                if search.isEmpty && (scope == .all || scope == .today) { UpcomingFromApps() }
                if scope == .completed || !search.isEmpty {
                    // Finished tasks never sit under a red "Overdue"; newest first.
                    if !finished.isEmpty {
                        Section("Completed") { ForEach(finished) { TaskRow(task: $0, showList: !isList) } }
                    }
                }
                if showCompleted && search.isEmpty && scope != .completed {
                    let done = model.tasks.filter { $0.status == .done && matches($0) && (isList ? scope.includes(TaskItem.reopened($0)) : true) }
                    if !done.isEmpty {
                        Section("Completed") { ForEach(done.sorted { ($0.completedAt ?? 0) > ($1.completedAt ?? 0) }) { TaskRow(task: $0) } }
                    }
                }
            }
            .groupedListStyle()
            .overlay {
                if open.isEmpty && !showCompleted && !search.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .navigationTitle(scope.title)
            #if os(macOS)
            .toolbar(removing: .title) // the big coloured title in the list says it, like Reminders
            .contextMenu(forSelectionType: String.self) { ids in
                TaskActions(ids: ids)
            } primaryAction: { ids in
                // Double-click or Return opens the task.
                model.editingTask = model.tasks.first { ids.contains($0.id) }
            }
            .onDeleteCommand {
                if selection.count > 1 { confirmDelete = true } else { deleteSelection() }
            }
            .confirmationDialog("Delete \(selection.count) tasks?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete \(selection.count) Tasks", role: .destructive, action: deleteSelection)
            } message: { Text("You can undo this for a few seconds.") }
            .onKeyPress(.space) {
                let picked = model.tasks.filter { selection.contains($0.id) }
                guard !picked.isEmpty else { return .ignored }
                withAnimation(.snappy) { picked.forEach(model.toggleDone) }
                selection = []
                return .handled
            }
            #endif
            .overlay(alignment: .bottom) {
                if !trash.items.isEmpty {
                    Button("Undo Delete (\(trash.items.count))", systemImage: "arrow.uturn.backward") { trash.undo(model) }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: .capsule)
                        .shadow(radius: 4, y: 1)
                        .padding(.bottom, 16)
                        .buttonStyle(.plain)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: trash.items.count)
            .searchable(text: $search, prompt: "Search tasks")
            // Drop text from any app (a selection, an email, a list) to add one task per line.
            .dropDestination(for: String.self) { items, _ in
                let lines = items.flatMap { $0.split(whereSeparator: \.isNewline) }
                    .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "-•*·")) }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                for line in lines.prefix(50) {
                    let (title, due) = QuickAdd.parse(line)
                    _ = model.addTask(title: title, due: due)
                }
                return !lines.isEmpty
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Group By", selection: $grouping) {
                            ForEach(Grouping.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Show Completed", systemImage: "checkmark.circle", isOn: $showCompleted)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease").accessibilityLabel("View options")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Task", systemImage: "plus", action: startNewTask)
                }
            }
            .sheet(isPresented: $model.showProgress) { ProgressSheet().sheetSize() }
            .sheet(item: $model.editingTask) { TaskDetailView(task: $0).sheetSize(height: 560) }
            .sheet(isPresented: $newTask) {
                NewTaskSheet(list: { if case .list(let n) = scope { return n } else { return "Inbox" } }(),
                             due: scope == .today ? Due.string(.now, hasTime: false) : nil)
                .sheetSize(height: 320)
            }
            // ⌘N from the menu bar; runs on appear too, in case this tab was just opened for it.
            .task(id: model.newTaskRequested) {
                if model.newTaskRequested { model.newTaskRequested = false; startNewTask() }
            }
        }
    }

    /// Mac: the add field at the top of the list. iPhone: a sheet.
    private func startNewTask() {
        #if os(macOS)
        // The add field only exists on a plain list: leave search / Completed / Linked first.
        if !search.isEmpty || scope == .completed || scope == .linked {
            search = ""
            if scope == .completed || scope == .linked { model.taskScope = .all }
        }
        DispatchQueue.main.async { adding = true }
        #else
        newTask = true
        #endif
    }

    private func deleteSelection() {
        trash.delete(model.tasks.filter { selection.contains($0.id) }, model)
        selection = []
    }

    private var emptyState: (title: String, symbol: String, text: String) {
        switch scope {
        case .completed: ("Nothing completed yet", "checkmark.circle", "Tasks you finish show up here.")
        case .important: ("No flagged tasks", "flag", "Flag a task and it stays here.")
        case .linked: ("Nothing linked", "link", "Add an item from \"Due soon in your apps\" to link it to a task.")
        case .scheduled: ("Nothing scheduled", "calendar.badge.clock", "Tasks with a due date show up here.")
        case .today: ("Nothing due today", "sun.max", "Add a task, or \(Device.tap.lowercased()) Talk and say what's on your plate.")
        case .list(let name): ("\(name) is empty", "tray", "Add a task to this list.")
        case .all: ("All clear", "checkmark.seal", "\(Device.tap) Talk and say what's on your plate.")
        }
    }

    private var selectable: Binding<Set<String>>? {
        #if os(macOS)
        $selection
        #else
        nil // iPhone rows open on tap; selection is only for edit mode, which this list doesn't use
        #endif
    }

    private var isList: Bool { if case .list = scope { true } else { false } }

    private func matches(_ t: TaskItem) -> Bool {
        search.isEmpty || t.title.localizedCaseInsensitiveContains(search) || t.notes.localizedCaseInsensitiveContains(search)
    }

    static func order(_ a: TaskItem, _ b: TaskItem) -> Bool {
        switch (Due.date(a.due), Due.date(b.due)) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.priority != b.priority ? a.priority > b.priority : a.createdAt < b.createdAt
        }
    }
}

/// Deleted tasks kept for a few seconds so the Undo button can bring them back.
@Observable @MainActor final class TrashBin {
    static let shared = TrashBin()
    private(set) var items: [TaskItem] = []
    private var expiry: Task<Void, Never>?

    func delete(_ tasks: [TaskItem], _ model: AppModel) {
        guard !tasks.isEmpty else { return }
        tasks.forEach(model.delete)
        items += tasks
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { items = [] }
        }
    }

    func undo(_ model: AppModel) {
        items.forEach(model.restore)
        items = []
        expiry?.cancel()
    }
}

extension TaskItem {
    /// The same task as if it were open, for filtering completed ones by list.
    static func reopened(_ t: TaskItem) -> TaskItem {
        var copy = t
        copy.status = .open
        return copy
    }
}

enum DateBucket: Int, CaseIterable, Identifiable {
    case overdue, today, tomorrow, week, later, someday
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .overdue: "Overdue"
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .week: "Next 7 Days"
        case .later: "Later"
        case .someday: "No Date"
        }
    }

    static func of(_ due: String?) -> DateBucket {
        guard let date = Due.date(due) else { return .someday }
        if Due.isOverdue(due) { return .overdue }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return .today }
        if cal.isDateInTomorrow(date) { return .tomorrow }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: date).day ?? 99
        return days <= 7 ? .week : .later
    }
}

/// Scope chips: smart filters, then one chip per list in its colour.
private struct FilterChips: View {
    /// White cards on the grouped iPhone background; a light fill on the Mac's white list.
    #if os(macOS)
    static let chip = AnyShapeStyle(.fill.quaternary)
    #else
    static let chip = AnyShapeStyle(Color.groupedCard)
    #endif

    @Environment(AppModel.self) private var model
    @Binding var scope: TaskFilter
    @State private var renaming: String?
    @State private var newName = ""

    var body: some View {
        let filters: [TaskFilter] = [.all, .today, .important, .linked] + model.lists.map { .list($0) }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    let count = model.tasks.filter(filter.includes).count
                    let selected = filter == scope
                    Button {
                        withAnimation(.snappy) { scope = filter }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: filter.symbol).font(.caption.weight(.semibold))
                            Text(filter.title)
                            Text("\(count)").monospacedDigit().opacity(0.7)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .foregroundStyle(selected ? Color.white : filter.color)
                        .background(selected ? AnyShapeStyle(filter.color) : Self.chip, in: .capsule)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if case .list(let name) = filter {
                            Button("Rename List", systemImage: "pencil") { renaming = name; newName = name }
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityLabel("\(filter.title), \(count) tasks")
                }
            }
            .padding(.vertical, 4) // no side padding: the list section already insets it, so chips line up with the cards
        }
        #if os(iOS)
        .scrollClipDisabled() // chips run to the screen edge on a phone; on a Mac they'd spill over the margin
        #endif
        .alert("Rename List", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let to = newName.trimmingCharacters(in: .whitespaces)
                if let from = renaming, !to.isEmpty, to != from {
                    model.renameList(from, to: to)
                    if scope == .list(from) { scope = .list(to) }
                }
            }
        } message: {
            Text("Using the name of an existing list merges the two.")
        }
    }
}

enum Recurrence {
    static let rules = ["daily", "weekdays", "weekly", "biweekly", "monthly"]
    static func title(_ rule: String) -> String {
        switch rule {
        case "daily": "Daily"
        case "weekdays": "Weekdays"
        case "weekly": "Weekly"
        case "biweekly": "Every 2 Weeks"
        case "monthly": "Monthly"
        default: rule.capitalized
        }
    }
}

/// "read ch. 5 tomorrow at 3pm" → title "read ch. 5", due tomorrow 15:00.
enum QuickAdd {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    static func parse(_ text: String) -> (title: String, due: String?) {
        guard let detector,
              let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let date = match.date, let range = Range(match.range, in: text) else { return (text, nil) }
        let phrase = String(text[range])
        let hasTime = phrase.range(of: #"\d{1,2}(:\d{2})?\s?(am|pm)|\d{1,2}:\d{2}|noon|midnight|tonight"#,
                                   options: [.regularExpression, .caseInsensitive]) != nil
        var title = text
        title.removeSubrange(range)
        title = title.replacingOccurrences(of: #"\s+(by|on|at|due)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return (title.isEmpty ? text : title, Due.string(date, hasTime: hasTime))
    }

    #if DEBUG
    /// Cheap self-check, run once in debug builds.
    static func selfCheck() {
        let p = parse("read ch. 5 tomorrow at 3pm")
        assert(p.title == "read ch. 5", "quick add title: \(p.title)")
        assert(Due.isToday(p.due) == false && Due.hasTime(p.due) && p.due?.hasSuffix("T15:00") == true, "quick add due: \(p.due ?? "nil")")
        assert(parse("buy milk").due == nil)
    }
    #endif
}

struct ListIcon: View {
    let list: String
    var body: some View {
        Image(systemName: ListStyle.symbol(list))
            .font(.system(.footnote, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(ListStyle.color(list), in: .circle)
    }
}

/// Items from connected apps due soon that are not on the list yet.
private struct UpcomingFromApps: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let linked = Set(model.tasks.compactMap(\.refId))
        let soon = Calendar.current.date(byAdding: .day, value: 3, to: .now)!
        let refs = model.references
            .filter { !$0.submitted && $0.source != "calendar" && !linked.contains($0.id) }
            .filter { (Due.date($0.due) ?? .distantFuture) < soon }
            .sorted { (Due.date($0.due) ?? .distantFuture) < (Due.date($1.due) ?? .distantFuture) }
        if !refs.isEmpty {
            Section("Due soon in your apps") {
                ForEach(refs.prefix(8)) { ref in
                    ReferenceRow(ref: ref)
                }
            }
        }
    }
}

struct ReferenceRow: View {
    @Environment(AppModel.self) private var model
    let ref: Reference

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: SourceStyle.symbol(ref.source)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(ref.title)
                HStack(spacing: 6) {
                    Text(ref.course)
                    if let due = Due.label(ref.due) { Text("·"); Text(due).foregroundStyle(Due.isOverdue(ref.due) ? .red : .secondary) }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if ref.source != "calendar" {
                Button("Add", systemImage: "plus.circle.fill") {
                    model.addTask(title: ref.title, list: courseCode(ref.course), due: ref.due, ref: ref.id)
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 44, height: 44)
                .buttonStyle(.borderless)
                .accessibilityLabel("Add \(ref.title) to tasks")
            }
        }
    }

    /// "BIO 201: Cell Biology" → "BIO 201".
    private func courseCode(_ course: String) -> String {
        if let r = course.range(of: #"^[A-Z]{2,5}\s?\d{2,4}[A-Z]?"#, options: .regularExpression) { return String(course[r]) }
        return course.isEmpty ? "Inbox" : course
    }
}

struct TaskRow: View {
    @Environment(AppModel.self) private var model
    let task: TaskItem
    var showList = true
    /// Ticked but still on screen for a moment, like Reminders, so a mis-tap can be taken back.
    @State private var completing: Task<Void, Never>?

    var body: some View {
        let checked = task.status == .done || completing != nil
        let overdue = task.status == .open && Due.isOverdue(task.due)
        HStack(alignment: .top, spacing: 12) {
            Button(action: tick) {
                Image(systemName: checked ? "largecircle.fill.circle" : "circle")
                    .font(.title2)
                    .foregroundStyle(checked ? ListStyle.color(task.list) : overdue ? Color.red : ListStyle.color(task.list).opacity(0.7))
                    .symbolEffect(.bounce, value: checked)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(checked ? "Mark as not done" : "Mark as done")
            .sensoryFeedback(.selection, trigger: checked)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(Text(task.priority >= 3 ? "!!! " : "").foregroundStyle(.orange).fontWeight(.semibold))\(task.title)")
                    .strikethrough(completing != nil, color: .secondary)
                    .foregroundStyle(checked ? .secondary : .primary)
                    .accessibilityLabel(task.priority >= 3 ? "Important: \(task.title)" : task.title)
                if !task.notes.isEmpty {
                    Text(task.notes).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                meta
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        #if os(iOS)
        .onTapGesture { model.editingTask = task }
        #endif
        .swipeActions(edge: .leading) {
            if task.status == .open {
                Button("Tomorrow", systemImage: "sunrise") { model.snooze(task, days: 1) }.tint(.indigo)
                Button("Next Week", systemImage: "calendar.badge.clock") { model.snooze(task, days: 7) }.tint(.purple)
                Button("Focus", systemImage: "timer") { model.startFocus(task, minutes: model.lastFocusLength) }.tint(RingStyle.focus)
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive) { TrashBin.shared.delete([task], model) }
            Button(task.priority >= 3 ? "Unflag" : "Flag", systemImage: "flag", action: flag).tint(.orange)
        }
        #if os(iOS)
        .contextMenu { TaskActions(ids: [task.id]) } // the Mac list has one for the whole selection
        #endif
        .accessibilityAction(named: "Edit") { model.editingTask = task }
    }

    private func flag() {
        var t = task
        t.priority = task.priority >= 3 ? 0 : 3
        model.save(t)
    }

    private func tick() {
        if let completing {
            completing.cancel()
            withAnimation(.snappy) { self.completing = nil }
        } else if task.status == .done {
            withAnimation(.snappy) { model.toggleDone(task) }
        } else {
            withAnimation(.snappy) {
                completing = Task {
                    try? await Task.sleep(for: .milliseconds(800))
                    guard !Task.isCancelled else { return }
                    withAnimation(.snappy) { model.toggleDone(task) }
                    completing = nil
                }
            }
        }
    }

    @ViewBuilder private var meta: some View {
        let ref = model.reference(task.refId)
        let due = Due.label(task.due)
        if showList || due != nil || ref != nil || task.mentions > 1 || task.recurrence != nil {
            HStack(spacing: 6) {
                if let due {
                    if task.status == .open && Due.isOverdue(task.due) {
                        Text("\(Image(systemName: "exclamationmark.circle.fill")) Overdue · \(due)").foregroundStyle(.red)
                    } else {
                        Text(due)
                    }
                }
                if showList { Text(task.list).foregroundStyle(ListStyle.color(task.list)) }
                if let ref { Text("\(Image(systemName: "link")) \(SourceStyle.name(ref.source))") }
                if let rule = task.recurrence { Text("\(Image(systemName: "repeat")) \(Recurrence.title(rule))") }
                if task.mentions > 1 {
                    Text("\(Image(systemName: "arrow.triangle.merge")) \(task.mentions)×")
                        .accessibilityLabel("Mentioned \(task.mentions) times")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

/// Right-click actions for one task or a whole selection.
struct TaskActions: View {
    @Environment(AppModel.self) private var model
    let ids: Set<String>

    var body: some View {
        let picked = model.tasks.filter { ids.contains($0.id) }
        if !picked.isEmpty {
            let one = picked.count == 1 ? picked.first : nil
            if let one { Button("Open", systemImage: "info.circle") { model.editingTask = one } }
            let allDone = picked.allSatisfy { $0.status == .done }
            Button(allDone ? "Mark as Not Done" : "Mark as Done", systemImage: "checkmark.circle") {
                withAnimation(.snappy) { picked.filter { ($0.status == .done) == allDone }.forEach(model.toggleDone) }
            }
            if !allDone {
                Button("Do Tomorrow", systemImage: "sunrise") { picked.forEach { model.snooze($0, days: 1) } }
                Button("Do Next Week", systemImage: "calendar.badge.clock") { picked.forEach { model.snooze($0, days: 7) } }
            }
            let flagged = picked.allSatisfy { $0.priority >= 3 }
            Button(flagged ? "Unflag" : "Flag", systemImage: "flag") {
                for var t in picked { t.priority = flagged ? 0 : 3; model.save(t) }
            }
            Menu("Move to List", systemImage: "folder") {
                ForEach(Array(Set(model.lists + ["Inbox"])).sorted(), id: \.self) { name in
                    Button(name) { for var t in picked where t.list != name { t.list = name; model.save(t) } }
                }
            }
            if let one, one.status == .open {
                Button("Start Focus", systemImage: "timer") { model.startFocus(one, minutes: model.lastFocusLength) }
            }
            Divider()
            Button(one == nil ? "Delete \(picked.count) Tasks" : "Delete", systemImage: "trash", role: .destructive) {
                TrashBin.shared.delete(picked, model)
            }
        }
    }
}

#if os(macOS)
/// Reminders-style: the list's name big in its colour, its count, and a field that adds to it.
private struct ListHeader: View {
    @Environment(AppModel.self) private var model
    let scope: TaskFilter
    let count: Int
    var adding: FocusState<Bool>.Binding
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label(scope.title, systemImage: scope.symbol)
                    .labelStyle(.titleOnly)
                    .font(.largeTitle.bold())
                    .foregroundStyle(scope.color)
                Spacer()
                Text("\(count)")
                    .font(.largeTitle.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(count) tasks")
            }
            if scope != .completed && scope != .linked {
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint)
                    TextField("Add a task, like “essay outline Friday 4pm”", text: $text)
                        .textFieldStyle(.plain)
                        .focused(adding)
                        .onSubmit(add)
                    if let label = Due.label(QuickAdd.parse(text).due) {
                        Label(label, systemImage: "calendar").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    /// Adds to the list on screen (Today: due today; Important: flagged) and keeps the field ready for the next one.
    private func add() {
        let parsed = QuickAdd.parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !parsed.title.isEmpty else { return }
        let list = if case .list(let name) = scope { name } else { "Inbox" }
        let due = parsed.due ?? (scope == .today || scope == .scheduled ? Due.string(.now, hasTime: false) : nil)
        if var task = model.addTask(title: parsed.title, list: list, due: due), scope == .important {
            task.priority = 3
            model.save(task)
        }
        text = ""
        adding.wrappedValue = true
    }
}
#endif

struct NewTaskSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var list: String
    var due: String? = nil
    @State private var title = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title, prompt: Text("Title")).labelsHidden().focused($focused).submitLabel(.done).onSubmit(add)
                } footer: {
                    if let due = QuickAdd.parse(title).due, let label = Due.label(due) {
                        Label("Due \(label)", systemImage: "calendar").font(.footnote)
                    } else {
                        Text("Tip: type a date, like “read ch. 5 tomorrow at 3pm”.")
                    }
                }
                ListPicker(list: $list)
            }
            .navigationTitle("New Task")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add", action: add).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }

    private func add() {
        let parsed = QuickAdd.parse(title)
        model.addTask(title: parsed.title, list: list, due: parsed.due ?? due)
        dismiss()
    }
}

struct ListPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var list: String
    @State private var custom = ""
    @State private var before: String?

    var body: some View {
        let options = Array(Set(model.lists + ["Inbox", list])).sorted()
        Picker("List", selection: $list) {
            ForEach(options, id: \.self) { name in
                Label(name, systemImage: ListStyle.symbol(name)).tag(name)
            }
        }
        // Typing a name picks it right away: it used to be lost unless Return was pressed before Done.
        TextField("New list", text: $custom, prompt: Text("Or new list (e.g. CHEM 110)"))
            .labelsHidden()
            .onChange(of: custom) {
                let name = custom.trimmingCharacters(in: .whitespaces)
                if before == nil { before = list }
                list = name.isEmpty ? (before ?? list) : name
            }
            .onSubmit { before = list; custom = "" }
    }
}

struct TaskDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TaskItem
    @State private var hasDue: Bool
    @State private var hasTime: Bool
    @State private var dueDate: Date
    @State private var confirmDelete = false

    init(task: TaskItem) {
        _draft = State(initialValue: task)
        _hasDue = State(initialValue: task.due != nil)
        _hasTime = State(initialValue: Due.hasTime(task.due))
        _dueDate = State(initialValue: Due.date(task.due) ?? Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: .now)!)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title, prompt: Text("Title"), axis: .vertical)
                        .labelsHidden()
                        .font(.title3.weight(.semibold))
                    TextField("Notes", text: $draft.notes, prompt: Text("Notes"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(3...8)
                }
                Section {
                    Toggle(isOn: $hasDue.animation()) { Label("Date", systemImage: "calendar").labelStyle(TintedIcon(color: .red)) }
                    if hasDue {
                        DatePicker("Due", selection: $dueDate, displayedComponents: hasTime ? [.date, .hourAndMinute] : [.date])
                        Toggle(isOn: $hasTime) { Label("Time", systemImage: "clock").labelStyle(TintedIcon(color: .blue)) }
                        Picker(selection: $draft.recurrence) {
                            Text("Never").tag(String?.none)
                            ForEach(Recurrence.rules, id: \.self) { Text(Recurrence.title($0)).tag(String?.some($0)) }
                        } label: {
                            Label("Repeat", systemImage: "repeat").labelStyle(TintedIcon(color: .gray))
                        }
                    }
                }
                Section {
                    Picker(selection: $draft.priority) {
                        Text("None").tag(UInt8(0))
                        Text("Low").tag(UInt8(1))
                        Text("Medium").tag(UInt8(2))
                        Text("High").tag(UInt8(3))
                    } label: { Label("Priority", systemImage: "exclamationmark").labelStyle(TintedIcon(color: .red)) }
                    ListPicker(list: $draft.list)
                }
                StudyTimeSection(task: draft) { minutes in
                    save()
                    model.startFocus(draft, minutes: minutes)
                }
                if let ref = model.reference(draft.refId) {
                    Section("Linked") {
                        LabeledContent {
                            if let url = ref.url.flatMap(URL.init(string:)) { Link("Open", destination: url) }
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(ref.title)
                                    Text([ref.course, Due.label(ref.due)].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: SourceStyle.symbol(ref.source)) }
                        }
                        Button("Unlink", role: .destructive) { draft.refId = nil }
                    }
                }
                Section {
                    LabeledContent("Mentioned", value: "\(draft.mentions)×")
                    LabeledContent("Created", value: Date(timeIntervalSince1970: TimeInterval(draft.createdAt)).formatted(date: .abbreviated, time: .shortened))
                    if !draft.externalIds.isEmpty {
                        LabeledContent("Copied to", value: draft.externalIds.map { id in
                            id.hasPrefix("reminders:") ? "Reminders" : id.hasPrefix("gtasks:") ? "Google Tasks" : "Notion"
                        }.joined(separator: ", "))
                    }
                }
                Section {
                    Button("Delete Task", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle("Details")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: save).keyboardShortcut(.return, modifiers: .command) }
            }
            .confirmationDialog("Delete this task?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Task", role: .destructive) { TrashBin.shared.delete([draft], model); dismiss() }
            }
        }
    }

    private func save() {
        draft.due = hasDue ? Due.string(dueDate, hasTime: hasTime) : nil
        if !hasDue { draft.recurrence = nil } // a repeat needs a first date
        model.save(draft)
        dismiss()
    }
}

/// Settings-style white glyph on a coloured rounded square.
struct TintedIcon: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: .rect(cornerRadius: 7))
        }
    }
}

/// Estimate, logged time and the study timer for one task.
private struct StudyTimeSection: View {
    @Environment(AppModel.self) private var model
    let task: TaskItem
    let focus: (Int?) -> Void

    var body: some View {
        Section {
            if let e = model.estimate(task) {
                LabeledContent {
                    Text(StudyPlanView.duration(Int(e.totalMinutes)))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Estimate")
                        Text(e.learnedFrom == 0 ? "First guess from the wording" : "Learned from \(e.learnedFrom) finished task\(e.learnedFrom == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Logged", value: StudyPlanView.duration(Int(e.loggedMinutes)))
            }
            if model.timerTaskID == task.id, let start = model.timerStart {
                Button { model.stopTimer() } label: {
                    HStack {
                        Label("Stop and Log", systemImage: "stop.circle.fill")
                        Spacer()
                        Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.red)
            } else {
                FocusMenu(start: focus)
            }
            Menu {
                ForEach([15, 30, 45, 60, 90, 120], id: \.self) { m in
                    Button(StudyPlanView.duration(m)) { model.logStudy(task.id, minutes: m) }
                }
            } label: {
                Label("Log Time Manually", systemImage: "plus.circle")
            }
        } header: {
            Text("Study time")
        } footer: {
            Text("When you complete a task, its logged time teaches the estimator on this \(Device.name).")
        }
    }
}
