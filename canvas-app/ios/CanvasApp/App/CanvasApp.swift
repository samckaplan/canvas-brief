import SwiftUI

@main
struct CanvasApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Notifier.setup() // before launch finishes, so a tapped notification action reaches the delegate
        #if os(macOS)
        MacSupport.start()
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        // One main window on the Mac: the store is shared anyway, and a second copy of every view only costs memory.
        Window("Canvas App", id: "main") { root.frame(minWidth: 720, minHeight: 480) }
            .defaultSize(width: 1100, height: 760)
            .commands { commands }
        Settings {
            SettingsView()
                .formStyle(.grouped)
                .frame(minWidth: 520, minHeight: 620)
                .environment(model)
                .tint(model.settings.accent.color)
                .preferredColorScheme(model.settings.appearance.scheme)
        }
        MenuBarExtra {
            MenuBarContent()
                .environment(model)
                .tint(model.settings.accent.color)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup { root }
            .commands { commands }
        #endif
    }

    private var root: some View {
        // Locked means not rendered at all: nothing for VoiceOver, window snapshots or memory to hold on to.
        Group {
            if model.isLocked { LockView() } else { RootView() }
        }
            .onChange(of: scenePhase) { _, phase in
                // Lock on leaving the app, but keep listening if a recording is running.
                if phase == .background, model.transcriber.phase == .idle { model.lockIfNeeded() }
                if phase == .active { model.refreshProgress() }
                #if os(iOS)
                if phase == .active { Task { await model.syncIfStale() } }
                #endif
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.refreshProgress() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in model.refreshProgress() }
            .task(id: model.isLocked) {
                // Runs at launch and again after unlocking; on the Mac it keeps repeating while the app runs.
                await model.syncIfStale()
                #if os(macOS)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3 * 3600))
                    await model.syncIfStale()
                }
                #endif
            }
            .tint(model.settings.accent.color)
            .onChange(of: model.settings.accent, initial: true) { _, accent in
                #if os(iOS)
                // Menus and other UIKit-backed controls read the window's tint, not SwiftUI's.
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    scene.windows.forEach { $0.tintColor = UIColor(accent.color) }
                }
                #endif
            }
            .preferredColorScheme(model.settings.appearance.scheme)
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .environment(model)
    }

    @CommandsBuilder private var commands: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task") { model.newTaskRequested = true }
                .keyboardShortcut("n")
            #if os(macOS)
            Button("Quick Capture") { QuickCapturePanel.shared.toggle() }
                .keyboardShortcut(.space, modifiers: [.control, .option])
            Divider()
            Button("Export Tasks…") { MacSupport.export(model.exportMarkdown()) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.isLocked)
            #endif
        }
        CommandGroup(after: .undoRedo) {
            Button("Undo Last Update") { model.undoLast() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(model.isLocked || model.lastUndoable == nil)
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(AppTab.sections.enumerated()), id: \.offset) { index, item in
                Button(item.title) { model.tab = item }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
        }
        CommandGroup(after: .sidebar) {
            ForEach(Array([TaskFilter.today, .scheduled, .all, .important, .completed].enumerated()), id: \.offset) { index, filter in
                Button("Go to \(filter.title)") { model.tab = .tasks; model.taskScope = filter }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
            }
        }
        CommandMenu("Capture") {
            Button(model.transcriber.phase == .idle ? "Start Listening" : "Stop and Update List") {
                model.tab = .talk // the voice card and live words are on Talk
                Task { await model.toggleRecording() }
            }
            .keyboardShortcut("r")
            .disabled(model.isLocked)
            Button("Show Progress") { model.tab = .tasks; model.showProgress = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("Lock Canvas App") { model.lockIfNeeded() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!model.settings.lockEnabled)
        }
    }
}

enum AppTab: Hashable {
    case talk, tasks, school, sources, settings

    /// Sections reachable with ⌘1…⌘4 (Settings has its own window on the Mac and ⌘,).
    static let sections: [AppTab] = [.talk, .tasks, .school, .sources]

    var title: String {
        switch self {
        case .talk: "Talk"
        case .tasks: "Tasks"
        case .school: "School"
        case .sources: "Sources"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .talk: "waveform"
        case .tasks: "checklist"
        case .school: "graduationcap"
        case .sources: "square.stack.3d.up"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        shell
        .onChange(of: model.newTaskRequested) { _, requested in if requested { model.tab = .tasks } }
        .sheet(isPresented: $model.showTyping) { TypeSheet().sheetSize(height: 360) }
        .sensoryFeedback(.success, trigger: model.appliedCount)
        .sensoryFeedback(trigger: model.celebration) { _, new in
            switch new {
            case .goal, .award: .success
            case .streak: .impact(weight: .light)
            case nil: nil
            }
        }
        .overlay {
            if model.showFocus { FocusView().transition(reduceMotion ? .opacity : .move(edge: .bottom)) }
        }
        .animation(.smooth, value: model.showFocus)
        .overlay(alignment: .top) {
            if case .streak(let days) = model.celebration { StreakToast(days: days) }
        }
        .overlay {
            if let c = model.celebration, c.isFullScreen { CelebrationOverlay(celebration: c) }
        }
        .animation(.smooth, value: model.celebration)
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            // Only for the transcriber's own error, not an unrelated one raised later.
            let ownError = model.errorMessage == model.transcriber.errorMessage
            if ownError, model.transcriber.micDenied {
                Button("Open Settings") { model.transcriber.openMicSettings() }
            }
            if ownError, !model.transcriber.recoverable.isEmpty, model.transcriber.phase == .idle, model.pendingTranscript == nil {
                Button("Keep What I Said") { model.pendingTranscript = model.transcriber.recoverable }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        // A recording that dies mid-way (engine or recognizer error) only tells the transcriber.
        .onChange(of: model.transcriber.errorMessage) { _, error in
            if let error { model.errorMessage = error }
        }
    }
}

extension RootView {
    @ViewBuilder private var shell: some View {
        #if os(macOS)
        MacShell()
        #else
        @Bindable var model = model
        TabView(selection: $model.tab) {
            ForEach(AppTab.sections + [.settings], id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) { Self.section(tab) }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewBottomAccessory { RecordAccessory(tab: $model.tab) }
        #endif
    }

    @ViewBuilder static func section(_ tab: AppTab) -> some View {
        switch tab {
        case .talk: TalkView()
        case .tasks: TasksHomeView()
        case .school: SchoolView()
        case .sources: SourcesView()
        case .settings: SettingsView()
        }
    }
}

/// The talk control, always one tap away above the tab bar.
struct RecordAccessory: View {
    @Environment(AppModel.self) private var model
    @Binding var tab: AppTab

    var body: some View {
        let t = model.transcriber
        HStack(spacing: 12) {
            switch (t.phase, model.isProcessing) {
            case (.listening, _):
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, options: .repeating)
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    if let start = t.startedAt {
                        Text(start, style: .timer).font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    Text(t.volatile.isEmpty ? "Listening on this \(Device.name)" : t.volatile)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { Task { await model.toggleRecording() } } label: {
                    Image(systemName: "stop.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Stop and update list")
            case (.preparing, _), (.finishing, _), (_, true):
                ProgressView().controlSize(.small)
                Text(model.status ?? (t.phase == .preparing ? "Starting microphone…" : "Finishing transcript…"))
                    .font(.subheadline).lineLimit(1)
                Spacer(minLength: 0)
            case (.idle, false) where model.timerTask != nil:
                Button { model.showFocus = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "timer").foregroundStyle(RingStyle.focus).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            if let start = model.timerStart {
                                Group {
                                    if let goal = model.timerGoal {
                                        Text(timerInterval: start...start.addingTimeInterval(TimeInterval(goal * 60)), countsDown: true)
                                    } else {
                                        Text(start, style: .timer)
                                    }
                                }
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                            }
                            Text(model.timerTask?.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Focus")
                Button { model.stopTimer() } label: {
                    Image(systemName: "stop.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Stop timer and log time")
                Button {
                    tab = .talk
                    Task { await model.toggleRecording() }
                } label: {
                    Image(systemName: "mic.fill").foregroundStyle(.red).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Talk to add tasks")
            default:
                Button {
                    tab = .talk
                    Task { await model.toggleRecording() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mic.fill").foregroundStyle(.red)
                        Text("Talk to add tasks").font(.subheadline.weight(.medium))
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Starts on-device transcription")
                Button {
                    tab = .talk
                    model.showTyping = true
                } label: {
                    Image(systemName: "keyboard").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Type instead")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
    }
}

struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill").font(.system(.largeTitle)).foregroundStyle(.secondary)
                Text("Canvas App is locked").font(.title2.weight(.semibold))
                Text("Your tasks are encrypted on this \(Device.name).").font(.subheadline).foregroundStyle(.secondary)
                Button("Unlock") { Task { await model.unlock() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 8)
            }
            .padding()
        }
        .task { await model.unlock() }
    }
}
