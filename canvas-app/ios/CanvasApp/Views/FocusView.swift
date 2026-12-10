import SwiftUI

/// One task, a countdown ring and a way out that logs the time. Shown over every tab
/// while `showFocus` is on; minimizing keeps the timer running in the talk bar.
struct FocusView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var digits: CGFloat = 76

    var body: some View {
        if let task = model.timerTask, let start = model.timerStart {
            TimelineView(.periodic(from: start, by: 1)) { context in
                session(task, start: start, now: context.date)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Rectangle().fill(.background).ignoresSafeArea() }
            .contentShape(.rect)
            // Pull down to minimize, like a sheet.
            .gesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.height > 120 { minimize() } })
            .accessibilityAddTraits(.isModal)
            #if os(macOS)
            .onExitCommand(perform: minimize)
            #endif
        } else {
            // The timed task vanished (deleted, stale timer after relaunch): end the orphaned session.
            Color.clear.task { model.stopTimer() }
        }
    }

    private func session(_ task: TaskItem, start: Date, now: Date) -> some View {
        let elapsed = max(0, Int(now.timeIntervalSince(start)))
        let goal = model.timerGoal.map { $0 * 60 }
        let over = goal.map { elapsed >= $0 } ?? false
        // Open-ended sessions sweep the ring once an hour, like a minute hand.
        let fraction = goal.map { min(1, Double(elapsed) / Double($0)) } ?? Double(elapsed % 3600) / 3600
        let shown = goal.map { abs($0 - elapsed) } ?? elapsed
        // At accessibility sizes the ring keeps only the time; the caption is still read by VoiceOver.
        let large = typeSize.isAccessibilitySize

        return VStack(spacing: 0) {
            header
            // The bar spans the window; the session itself stays a phone-sized column, centred on iPad and Mac.
            VStack(spacing: 0) {
                Spacer(minLength: 16)
                VStack(spacing: 8) {
                    Text(task.title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    Label(task.list, systemImage: ListStyle.symbol(task.list))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ListStyle.color(task.list))
                    if let left = model.estimate(task)?.remainingMinutes, left > 0 {
                        Text("\(StudyPlanView.duration(Int(left))) left")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 24)
                Spacer(minLength: 24)
                ZStack {
                    Circle().stroke(RingStyle.focus.opacity(0.2), lineWidth: 14)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(RingStyle.focus.gradient, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .linear(duration: 1), value: fraction)
                    VStack(spacing: 6) {
                        Text((over ? "+" : "") + Self.clock(shown))
                            .font(.system(size: large ? min(digits, 64) : digits, weight: .light, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText(countsDown: goal != nil && !over))
                            .lineLimit(1)
                            .minimumScaleFactor(0.3)
                        if !large {
                            Text(caption(start: start, goal: goal, over: over))
                                .font(.subheadline)
                                .foregroundStyle(over ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.7)
                        }
                    }
                    .padding(large ? 16 : 28)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 300)
                .padding(.horizontal, 40)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Focus timer")
                .accessibilityValue(accessibilityValue(shown: shown, goal: goal, over: over) + ". " + caption(start: start, goal: goal, over: over))
                Spacer(minLength: 24)
                actions(task, elapsed: elapsed, over: over)
                if !large {
                    Label("Logged time fills today's focus ring.", systemImage: "circle.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                }
                Spacer().frame(height: 8)
            }
            .frame(maxWidth: 460, maxHeight: 760)
            .frame(maxHeight: .infinity)
        }
        .sensoryFeedback(.success, trigger: over)
    }

    private var header: some View {
        HStack {
            Button(action: minimize) {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Minimize")
            .accessibilityHint("The timer keeps running")
            Spacer()
            Text("Focus").font(.headline)
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func actions(_ task: TaskItem, elapsed: Int, over: Bool) -> some View {
        let minutes = Int((Double(elapsed) / 60).rounded())
        VStack(spacing: 12) {
            if over, let goal = model.timerGoal {
                Button { model.stopTimer(logging: goal) } label: {
                    Text("Log \(goal) Minutes").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if minutes > goal {
                    // Overtime may be real work or a forgotten phone; let the student say which.
                    Button { model.stopTimer() } label: {
                        Text("Log All \(minutes) Minutes").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button { model.stopTimer() } label: {
                    Text("End Session").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            Button {
                model.stopTimer(logging: over ? model.timerGoal : nil)
                if task.status == .open { model.toggleDone(task) }
            } label: {
                Label(task.status == .open ? "Complete Task" : "Done", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 24)
    }

    private func minimize() {
        model.showFocus = false
    }

    private func caption(start: Date, goal: Int?, over: Bool) -> String {
        guard let goal else { return "No time limit" }
        if over { return "Time's up" }
        return "Ends at \(start.addingTimeInterval(TimeInterval(goal)).formatted(date: .omitted, time: .shortened))"
    }

    private func accessibilityValue(shown: Int, goal: Int?, over: Bool) -> String {
        let time = Duration.seconds(shown).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        guard goal != nil else { return "\(time) elapsed" }
        return over ? "Time's up, \(time) over" : "\(time) left"
    }

    /// 1500 → "25:00", 3725 → "1:02:05".
    static func clock(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Start Focus with the last length on tap; pick another length from the menu.
struct FocusMenu: View {
    @Environment(AppModel.self) private var model
    let start: (Int?) -> Void

    var body: some View {
        Menu {
            ForEach([15, 25, 45, 60, 90], id: \.self) { m in
                Button("\(m) Minutes") { start(m) }
            }
            Divider()
            Button("No Time Limit", systemImage: "infinity") { start(nil) }
        } label: {
            Label("Start Focus · \(model.lastFocusLength) min", systemImage: "timer")
        } primaryAction: {
            start(model.lastFocusLength)
        }
        .accessibilityHint("Hold for other lengths")
    }
}
