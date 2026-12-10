import SwiftUI

extension Award: Identifiable {}

/// Ring colours are fixed so they mean the same thing under every theme:
/// orange for finished tasks (and the streak), cyan for focus time.
enum RingStyle {
    static let tasks = Color.orange
    static let focus = Color.cyan
}

// MARK: Rings

/// Apple Fitness–style daily rings: tasks outside, focus minutes inside (when that goal is on).
struct Rings: View {
    let progress: DailyProgress
    let goals: Goals
    var size: CGFloat = 120

    var body: some View {
        let line = size * 0.15
        ZStack {
            ring(Double(progress.todayTasks) / Double(max(1, goals.tasks)), RingStyle.tasks, inset: 0, line: line)
            if goals.minutes > 0 {
                ring(Double(progress.todayMinutes) / Double(goals.minutes), RingStyle.focus, inset: line + size * 0.02, line: line)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Today")
        .accessibilityValue(goals.minutes > 0
            ? "\(progress.todayTasks) of \(goals.tasks) tasks, \(progress.todayMinutes) of \(goals.minutes) minutes of focus"
            : "\(progress.todayTasks) of \(goals.tasks) tasks")
    }

    private func ring(_ value: Double, _ color: Color, inset: CGFloat, line: CGFloat) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: line)
            Circle()
                .trim(from: 0, to: min(max(value, 0), 1))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(inset + line / 2)
        .animation(.smooth, value: value)
    }
}

/// Top of the Tasks list: today's rings and the streak, one tap from the details.
struct ProgressSummaryRow: View {
    @Environment(AppModel.self) private var model
    let progress: DailyProgress

    var body: some View {
        let goals = model.settings.goals
        let left = max(0, goals.tasks - Int(progress.todayTasks))
        HStack(spacing: 14) {
            Rings(progress: progress, goals: goals, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(progress.goalMetToday ? "Rings closed" : left > 0 ? "\(left) more \(left == 1 ? "task" : "tasks") today" : "\(goals.minutes - Int(progress.todayMinutes)) more minutes of focus")
                    .font(.headline)
                Text(goals.minutes > 0
                     ? "\(progress.todayTasks)/\(goals.tasks) tasks · \(progress.todayMinutes)/\(goals.minutes) min"
                     : "\(progress.todayTasks)/\(goals.tasks) tasks")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            StreakBadge(progress: progress)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}

/// Flame and day count; grey until today's streak day is done.
struct StreakBadge: View {
    let progress: DailyProgress

    var body: some View {
        Label("\(progress.streak)", systemImage: "flame.fill")
            .labelStyle(.titleAndIcon)
            .font(.title3.weight(.semibold).monospacedDigit())
            .foregroundStyle(progress.activeToday ? RingStyle.tasks : .secondary)
            .accessibilityLabel("\(progress.streak)-day streak\(progress.activeToday ? ", done for today" : "")")
    }
}

// MARK: Progress sheet

struct ProgressSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Group {
                if let p = model.progress {
                    content(p, goals: $settings.goals)
                } else {
                    ContentUnavailableView("No progress yet", systemImage: "flame")
                }
            }
            .navigationTitle("Progress")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .onChange(of: model.settings.goals) { model.reload() }
    }

    private static func hours(_ m: Int) -> String { m < 60 ? "\(m) min" : String(format: "%.1f h", Double(m) / 60) }

    private func content(_ p: DailyProgress, goals: Binding<Goals>) -> some View {
        List {
            Section {
                HStack(spacing: 24) {
                    Rings(progress: p, goals: goals.wrappedValue, size: 128)
                    VStack(alignment: .leading, spacing: 14) {
                        RingLegend(title: "Tasks", value: "\(p.todayTasks)/\(goals.wrappedValue.tasks)", color: RingStyle.tasks)
                        if goals.wrappedValue.minutes > 0 {
                            RingLegend(title: "Focus", value: "\(p.todayMinutes)/\(goals.wrappedValue.minutes) min", color: RingStyle.focus)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                HStack(spacing: 14) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(p.activeToday ? RingStyle.tasks.gradient : Color.secondary.gradient)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(p.streak)-day streak").font(.title2.bold())
                        Text(p.activeToday ? "Done for today." : "Finish a task or log study time today to keep it going.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                WeekStrip(week: p.week)
                LabeledContent("Best Streak", value: "\(p.bestStreak) \(p.bestStreak == 1 ? "day" : "days")")
                LabeledContent("Streak Freezes") {
                    HStack(spacing: 4) {
                        ForEach(0..<2, id: \.self) { i in
                            Image(systemName: "snowflake").foregroundStyle(i < p.freezes ? Color.cyan : Color.secondary.opacity(0.35))
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("\(p.freezes) of 2")
                }
                LabeledContent("This Week", value: "\(p.week.reduce(0) { $0 + Int($1.tasks) }) done · \(Self.hours(p.week.reduce(0) { $0 + Int($1.minutes) }))")
                // A row, not a footer: Mac grouped-list footers cut to one line.
                Text("A freeze covers one missed day. You earn one for every 7 days in a row, and can hold 2.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Streak")
            }

            Section("Daily Goals") {
                Stepper("Tasks: \(goals.wrappedValue.tasks)", value: goals.tasks, in: 1...12)
                Picker("Focus", selection: goals.minutes) {
                    Text("Off").tag(0)
                    ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) min").tag($0) }
                }
            }

            Section {
                AwardsGrid(awards: p.awards)
                    .padding(.vertical, 8)
            } header: {
                Text("Awards")
            } footer: {
                Text("\(p.awards.filter { $0.earnedDay != nil }.count) of \(p.awards.count) earned · \(p.totalTasks) \(p.totalTasks == 1 ? "task" : "tasks") done\(p.totalMinutes > 0 ? " · \(StudyPlanView.duration(Int(p.totalMinutes))) of focus" : "")")
            }
        }
        .groupedListStyle()
    }
}

private struct RingLegend: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The last seven days: filled when something was done, a snowflake when a freeze covered it.
struct WeekStrip: View {
    let week: [DayActivity]

    var body: some View {
        HStack {
            ForEach(week, id: \.day) { d in
                let date = Self.date(d.day)
                let today = d.day == week.last?.day
                VStack(spacing: 6) {
                    Text(date.formatted(.dateTime.weekday(.narrow)))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(today ? .primary : .secondary)
                    ZStack {
                        Circle().fill(d.active ? AnyShapeStyle(RingStyle.tasks.gradient) : AnyShapeStyle(.quaternary))
                        if d.active {
                            Image(systemName: d.goalMet ? "star.fill" : "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                        } else if d.frozen {
                            Image(systemName: "snowflake").font(.caption.weight(.bold)).foregroundStyle(.cyan)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .overlay { if today { Circle().strokeBorder(.tint, lineWidth: 2).padding(-4) } }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel(date.formatted(.dateTime.weekday(.wide)))
                .accessibilityValue(d.active ? "\(d.tasks) tasks, \(d.minutes) minutes\(d.goalMet ? ", rings closed" : "")" : d.frozen ? "Streak freeze" : "Nothing done")
            }
        }
        .padding(.vertical, 4)
    }

    /// Local day number to a date at local noon.
    static func date(_ day: Int64) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let noon = Date(timeIntervalSince1970: TimeInterval(day * 86_400 + 43_200))
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: noon)
        calendar.timeZone = .current
        return calendar.date(from: components) ?? noon
    }
}

// MARK: Awards

private struct AwardsGrid: View {
    let awards: [Award]
    @ScaledMetric(relativeTo: .footnote) private var cellWidth: CGFloat = 96

    var body: some View {
        ViewThatFits(in: .horizontal) {
            rows(columns: 5)
            rows(columns: 4)
            rows(columns: 3)
            rows(columns: 2)
            VStack(spacing: 18) {
                ForEach(awards) { AwardCell(award: $0) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func rows(columns: Int) -> some View {
        VStack(spacing: 18) {
            ForEach(Array(stride(from: 0, to: awards.count, by: columns)), id: \.self) { start in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(awards[start..<min(start + columns, awards.count)]) { award in
                        AwardCell(award: award).frame(width: cellWidth)
                    }
                }
            }
        }
    }
}

struct AwardCell: View {
    let award: Award

    var body: some View {
        VStack(spacing: 8) {
            AwardBadge(award: award, size: 76)
            Text(award.title).font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
            Group {
                if let day = award.earnedDay {
                    Text(WeekStrip.date(day).formatted(.dateTime.month(.abbreviated).day().year()))
                } else {
                    ProgressView(value: award.progress).tint(.secondary).frame(width: 56)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(award.title)
        .accessibilityValue(award.earnedDay != nil ? "Earned" : "\(Int(award.progress * 100)) percent. \(award.detail)")
        .help(award.detail)
    }
}

/// Badge artwork from the asset catalog ("award-<id>") when present, otherwise a medallion with the award's symbol.
struct AwardBadge: View {
    let award: Award
    var size: CGFloat = 76

    var body: some View {
        let earned = award.earnedDay != nil
        Group {
            if Self.hasArt(award.id) {
                Image("award-\(award.id)").resizable().scaledToFit()
            } else {
                ZStack {
                    Circle().fill(Self.color(award.id).gradient)
                    Circle().strokeBorder(.white.opacity(0.35), lineWidth: size * 0.04).padding(size * 0.06)
                    Image(systemName: award.symbol)
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .saturation(earned ? 1 : 0)
        .opacity(earned ? 1 : 0.35)
        .accessibilityHidden(true)
    }

    static func color(_ id: String) -> Color {
        switch id {
        case "first-task": .green
        case "streak-7", "streak-30", "streak-100", "early-bird": .orange
        case "perfect-week": .yellow
        case "ahead": .mint
        case "focus-10", "focus-50": .cyan
        default: .indigo
        }
    }

    private static func hasArt(_ id: String) -> Bool {
        #if canImport(UIKit)
        UIImage(named: "award-\(id)") != nil
        #else
        NSImage(named: "award-\(id)") != nil
        #endif
    }
}

// MARK: Celebrations

/// Full-screen moment for closed rings or a new award.
struct CelebrationOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let celebration: Celebration

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            if !reduceMotion { Confetti() }
            VStack(spacing: 18) {
                switch celebration {
                case .goal(let p):
                    Rings(progress: p, goals: model.settings.goals, size: 150)
                    Text("Rings Closed").font(.largeTitle.bold())
                    Text(p.streak > 1 ? "You hit today's goal. That's day \(p.streak) of your streak." : "You hit today's goal, and your streak starts today.")
                case .award(let award):
                    AwardBadge(award: award, size: 150)
                    Text(award.title).font(.largeTitle.bold())
                    Text("New award. \(award.detail)")
                case .streak:
                    EmptyView()
                }
                Button("Continue") { model.celebration = nil }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .font(.title3)
            .padding(32)
            .frame(maxWidth: 480)
        }
        .transition(.opacity)
    }
}

/// Small banner when the first thing done today extends the streak.
struct StreakToast: View {
    @Environment(AppModel.self) private var model
    let days: Int

    var body: some View {
        Label(days == 1 ? "Streak started" : "\(days)-day streak", systemImage: "flame.fill")
            .font(.headline)
            .foregroundStyle(RingStyle.tasks)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .glassEffect(in: .capsule)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task {
                try? await Task.sleep(for: .seconds(2.5))
                if model.celebration == .streak(days) { model.celebration = nil }
            }
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// One short burst of falling confetti; the timeline stops when it's over.
struct Confetti: View {
    private struct Piece {
        let x = Double.random(in: 0...1)
        let delay = Double.random(in: 0...0.5)
        let speed = Double.random(in: 0.75...1.25)
        let spin = Double.random(in: -8...8)
        let drift = Double.random(in: -0.12...0.12)
        let size = CGFloat.random(in: 7...12)
        let color = [Color.orange, .pink, .yellow, .green, .cyan, .purple, .blue].randomElement()!
    }

    @State private var start = Date.now
    @State private var done = false
    private let pieces = (0..<80).map { _ in Piece() }
    private let duration = 2.8

    var body: some View {
        TimelineView(.animation(paused: done)) { timeline in
            let t = timeline.date.timeIntervalSince(start)
            Canvas { ctx, size in
                for p in pieces {
                    let life = (t - p.delay) * p.speed / duration
                    guard life > 0, life < 1 else { continue }
                    var c = ctx
                    c.translateBy(x: (p.x + p.drift * life) * size.width, y: -20 + life * life * (size.height + 40))
                    c.rotate(by: .radians(p.spin * life))
                    c.fill(Path(CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2)),
                           with: .color(p.color.opacity(1 - life * life)))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            try? await Task.sleep(for: .seconds(duration + 0.6))
            done = true
        }
    }
}
