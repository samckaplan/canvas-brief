import SwiftUI

/// Fits due work into free study time around the calendar. Planning runs in
/// the Rust core on this iPhone; nothing is sent anywhere.
struct StudyPlanView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("study.start") private var startMinute = 16 * 60
    @AppStorage("study.end") private var endMinute = 21 * 60
    @AppStorage("study.session") private var session = 50
    @AppStorage("study.break") private var pause = 10
    @AppStorage("study.days") private var days = 7
    @AppStorage("study.weekends") private var weekends = true
    @AppStorage("study.allTasks") private var allTasks = false
    @State private var estimates: [String: Int] = [:]
    @State private var showOptions = false
    @State private var saved: String?
    @State private var busy: [DateInterval] = []

    var body: some View {
        let items = candidates
        let plan = makePlan(items)
        List {
            if items.isEmpty {
                ContentUnavailableView("Nothing to plan", systemImage: "book.closed",
                                       description: Text(allTasks ? "Tasks with due dates in the next \(days) days show up here."
                                                                  : "School tasks with due dates show up here. Turn on All Tasks in options to plan everything."))
            }
            if !plan.atRisk.isEmpty {
                Section {
                    ForEach(plan.atRisk, id: \.itemId) { risk in
                        Label {
                            VStack(alignment: .leading) {
                                Text(risk.title)
                                Text("Needs \(Self.duration(Int(risk.unscheduledMinutes))) more before it's due")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                    }
                } header: {
                    Text("Not enough time")
                } footer: {
                    Text("Add study hours in Options, ask for an extension, or start sooner.")
                }
            }
            ForEach(byDay(plan.blocks), id: \.0) { day, blocks in
                Section {
                    ForEach(blocks, id: \.start) { b in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Self.clock(b.start)).font(.subheadline.weight(.semibold))
                                Text(Self.clock(b.end)).font(.caption).foregroundStyle(.secondary)
                            }
                            .monospacedDigit()
                            .frame(minWidth: 64, alignment: .trailing)
                            Circle().fill(ListStyle.color(b.list)).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.title).lineLimit(2)
                                Text("\(b.list) · \(Self.duration(Int(b.end - b.start) / 60))").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                        .swipeActions {
                            let minutes = Int(b.end - b.start) / 60
                            Button("Log \(Self.duration(minutes))", systemImage: "checkmark") {
                                model.logStudy(b.itemId, minutes: minutes)
                            }
                            .tint(.green)
                        }
                        .contextMenu {
                            if let task = model.tasks.first(where: { $0.id == b.itemId }) {
                                Button("Start Timer", systemImage: "timer") { model.startTimer(task) }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(day)
                        Spacer()
                        Text(Self.duration(blocks.reduce(0) { $0 + Int($1.end - $1.start) / 60 }))
                    }
                }
            }
            if !items.isEmpty {
                Section {
                    ForEach(items, id: \.id) { item in
                        Stepper(value: binding(item), in: 5...600, step: 5) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).lineLimit(1)
                                Text("\(Self.duration(Int(item.minutes))) left · due \(Due.label(Due.string(Date(timeIntervalSince1970: TimeInterval(item.due)), hasTime: true)) ?? "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Time needed")
                } footer: {
                    let learned = Int(items.compactMap { i in model.tasks.first { $0.id == i.id }.flatMap { model.estimate($0)?.learnedFrom } }.max() ?? 0)
                    Text("\(learned == 0 ? "Estimates start as guesses from each task's wording." : "Estimates have learned from \(learned) finished task\(learned == 1 ? "" : "s").") Log time with the timer or by swiping a block, and they adapt to how long things really take you. \(Self.duration(model.studiedThisWeek)) studied this week.")
                }
            }
        }
        .navigationTitle("Study Plan")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Options", systemImage: "slider.horizontal.3") { showOptions = true }
            }
            ToolbarItem(placement: .primaryAction) {
                ShareLink("Export .ics", item: ICSFile(blocks: plan.blocks), preview: SharePreview("study-plan.ics"))
                    .disabled(plan.blocks.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Add to Calendar", systemImage: "calendar.badge.plus") { Task { await addToCalendar(plan.blocks) } }
                    .disabled(plan.blocks.isEmpty)
            }
        }
        .sheet(isPresented: $showOptions) { options.sheetSize(height: 440) }
        .task(id: days) {
            busy = EventKitBridge.shared.busy(from: .now, to: Calendar.current.date(byAdding: .day, value: days, to: .now)!)
        }
        .alert(saved ?? "", isPresented: Binding(get: { saved != nil }, set: { if !$0 { saved = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    // MARK: Inputs

    private var candidates: [StudyItem] {
        let end = Calendar.current.date(byAdding: .day, value: days, to: .now)!
        return model.tasks.compactMap { t in
            guard t.status == .open, let due = Due.date(t.due), due > .now, due <= end else { return nil }
            let school = ListStyle.symbol(t.list) == "graduationcap.fill"
                || ["canvas:", "classroom:", "moodle:"].contains { t.refId?.hasPrefix($0) == true }
            guard allTasks || school else { return nil }
            let dueAt = Due.hasTime(t.due) ? due : Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: due)!
            return StudyItem(id: t.id, title: t.title, list: t.list, due: Int64(dueAt.timeIntervalSince1970),
                             minutes: UInt32(estimates[t.id] ?? Int(model.estimate(t)?.remainingMinutes ?? 45)), priority: t.priority)
        }
        .sorted { $0.due < $1.due }
    }

    private func binding(_ item: StudyItem) -> Binding<Int> {
        Binding(get: { estimates[item.id] ?? Int(item.minutes) }, set: { estimates[item.id] = $0 })
    }

    private func makePlan(_ items: [StudyItem]) -> StudyPlan {
        let cal = Calendar.current
        var windows: [StudyWindow] = []
        for offset in 0..<days {
            guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: .now)) else { continue }
            if !weekends && cal.isDateInWeekend(day) { continue }
            // Start on the next quarter hour, never in the past.
            let quarter = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 900).rounded(.up) * 900)
            let from = max(day.addingTimeInterval(TimeInterval(startMinute * 60)), quarter)
            let to = day.addingTimeInterval(TimeInterval(endMinute * 60))
            guard from < to else { continue }
            var free = [DateInterval(start: from, end: to)]
            for b in busy {
                free = free.flatMap { f -> [DateInterval] in
                    guard f.intersects(b) else { return [f] }
                    return [DateInterval(start: f.start, end: max(f.start, b.start)),
                            DateInterval(start: min(f.end, b.end), end: f.end)].filter { $0.duration >= 15 * 60 }
                }
            }
            windows += free.map { StudyWindow(start: Int64($0.start.timeIntervalSince1970), end: Int64($0.end.timeIntervalSince1970)) }
        }
        return planStudy(items: items, windows: windows, maxSessionMinutes: UInt32(session), breakMinutes: UInt32(pause))
    }

    private func addToCalendar(_ blocks: [StudyBlock]) async {
        if !EventKitBridge.shared.calendarAuthorized, !(await EventKitBridge.shared.requestCalendar()) {
            saved = "Allow Calendar access in Settings to add study blocks."
            return
        }
        do {
            let n = try EventKitBridge.shared.saveStudyBlocks(blocks)
            saved = "Added \(n) study block\(n == 1 ? "" : "s") to the Study Plan calendar."
        } catch {
            saved = error.localizedDescription
        }
    }

    // MARK: Options

    private var options: some View {
        NavigationStack {
            Form {
                Section("Study hours") {
                    DatePicker("From", selection: time($startMinute), displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: time($endMinute), displayedComponents: .hourAndMinute)
                    Toggle("Weekends", isOn: $weekends)
                }
                Section {
                    Stepper("Sessions up to \(session) min", value: $session, in: 20...120, step: 5)
                    Stepper("Breaks of \(pause) min", value: $pause, in: 0...30, step: 5)
                    Stepper("Plan \(days) days ahead", value: $days, in: 2...21)
                }
                Section {
                    Toggle("All tasks, not just school", isOn: $allTasks)
                } footer: {
                    Text("Busy times from your calendars are skipped automatically when Calendar access is on.")
                }
            }
            .navigationTitle("Options")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showOptions = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(TimeInterval(minutes.wrappedValue * 60)) },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }

    // MARK: Formatting

    private func byDay(_ blocks: [StudyBlock]) -> [(String, [StudyBlock])] {
        var out: [(String, [StudyBlock])] = []
        for b in blocks {
            let date = Date(timeIntervalSince1970: TimeInterval(b.start))
            let key = Due.label(Due.string(date, hasTime: false)) ?? ""
            if let i = out.firstIndex(where: { $0.0 == key }) { out[i].1.append(b) } else { out.append((key, [b])) }
        }
        return out
    }

    private static func clock(_ t: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .omitted, time: .shortened)
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h\(minutes % 60 == 0 ? "" : " \(minutes % 60) min")" : "\(minutes) min"
    }
}
