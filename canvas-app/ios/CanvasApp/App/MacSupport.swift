#if os(macOS)
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Mac-only plumbing: the global Quick Capture shortcut, locking with the screen, export and login item.
@MainActor
enum MacSupport {
    private static var hotKey: HotKey?

    static func start() {
        #if DEBUG
        if Snapshot.isRunning { Task { await Snapshot.run() }; return }
        #endif
        // ⌃⌥Space from any app opens Quick Capture.
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) {
            QuickCapturePanel.shared.toggle()
        }
        // The vault key stays in memory while the app runs, so lock the UI whenever the Mac does.
        let lock: (Notification) -> Void = { _ in MainActor.assumeIsolated { AppModel.shared.lockIfNeeded() } }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main, using: lock)
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock)
    }

    static func export(_ markdown: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Canvas App Tasks.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try markdown.write(to: url, atomically: true, encoding: .utf8) } catch {
            AppModel.shared.errorMessage = "Couldn't save the export: \(error.localizedDescription)"
        }
    }

    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func setOpensAtLogin(_ on: Bool) {
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch {
            AppModel.shared.errorMessage = "Couldn't change Open at Login: \(error.localizedDescription) Move Canvas App to Applications and try again."
        }
    }
}

/// A system-wide shortcut through Carbon, the only public API that works inside the App Sandbox.
private final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4341_4E56), id: 1), GetApplicationEventTarget(), 0, &ref)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: Quick Capture panel

/// A Spotlight-style floating field. Built on demand and released when closed, so it costs no memory while hidden.
@MainActor
final class QuickCapturePanel {
    static let shared = QuickCapturePanel()
    private var panel: NSPanel?
    private var resignObserver: NSObjectProtocol?

    func toggle() {
        if panel != nil { close(); return }
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
                             styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: QuickCaptureView { [weak self] in self?.close() }
            .environment(AppModel.shared)
            .tint(AppModel.shared.settings.accent.color))
        panel.setContentSize(panel.contentView?.fittingSize ?? panel.frame.size)
        panel.center()
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: panel.frame.minY + 160))
        panel.makeKeyAndOrderFront(nil)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated { QuickCapturePanel.shared.close() }
        }
        self.panel = panel
    }

    func close() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

struct QuickCaptureView: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isLocked {
                HStack {
                    Label("Canvas App is locked", systemImage: "lock.fill").font(.title3)
                    Spacer()
                    Button("Unlock") { Task { await model.unlock() } }.keyboardShortcut(.defaultAction)
                }
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "plus.circle.fill").font(.title).foregroundStyle(.tint)
                    CaptureField(text: $text, large: true, onDone: close)
                        .focused($focused)
                }
                Text("Return adds it · ⌘Return sorts it with AI · Esc closes")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 640)
        .glassEffect(in: .rect(cornerRadius: 22))
        .onExitCommand(perform: close)
        .onAppear { focused = true }
    }
}

/// One line that becomes a task. Dates in the text are understood ("essay Friday 5pm").
struct CaptureField: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    var large = false
    var onDone: () -> Void = {}

    var body: some View {
        TextField("Add a task, like “essay draft Friday 5pm”", text: $text)
            .textFieldStyle(.plain)
            .font(large ? .title2 : .body)
            .onSubmit(add)
            .background {
                // ⌘Return: send the line through the AI pipeline instead (de-identified first, as always).
                Button("Sort with AI", action: sortWithAI)
                    .keyboardShortcut(.return, modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }

    private func add() {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        let (title, due) = QuickAdd.parse(line)
        _ = model.addTask(title: title, due: due)
        text = ""
        onDone()
    }

    private func sortWithAI() {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        text = ""
        Task { await model.submit(line) }
        onDone()
    }
}

// MARK: Main window

/// The Mac window: a Mail-style sidebar that's always there, the section on the right,
/// and Talk as a Messages-style conversation with a composer at the bottom.
struct MacShell: View {
    @Environment(AppModel.self) private var model
    /// Open on every launch; a restored collapsed state left the window with no visible navigation.
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
                .safeAreaInset(edge: .bottom) { SidebarProgress() }
        } detail: {
            RootView.section(model.tab)
                .safeAreaInset(edge: .bottom) {
                    if model.tab == .talk {
                        MacComposer()
                    } else if model.transcriber.phase != .idle || model.isProcessing || model.timerTask != nil {
                        // Listening, thinking or timing elsewhere: keep it visible on every section.
                        RecordAccessory(tab: Binding(get: { model.tab }, set: { model.tab = $0 }))
                            .padding(.vertical, 4)
                            .frame(maxWidth: 560)
                            .frame(maxWidth: .infinity)
                            .background(.bar)
                            .overlay(alignment: .top) { Divider() }
                    }
                }
                // An opaque bar: lists and chat no longer scroll visibly under the title and buttons.
                .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
                .toolbar {
                    if model.tab != .talk {
                    ToolbarSpacer(.flexible) // Tasks has no toolbar title; this keeps the buttons on the right
                    ToolbarItem(placement: .primaryAction) {
                        let listening = model.transcriber.phase == .listening
                        Button(listening ? "Stop" : "Talk", systemImage: listening ? "stop.circle.fill" : "mic") {
                            model.tab = .talk
                            Task { await model.toggleRecording() }
                        }
                        .help(listening ? "Stop and update your list (⌘R)" : "Talk to add tasks (⌘R)")
                    }
                    }
                }
        }
    }
}

/// Like Reminders: Talk, smart-list tiles with counts, your lists, then School and Sources.
private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: String?
    @State private var newName = ""

    enum Item: Hashable { case tab(AppTab), list(String) }

    var body: some View {
        let selection = Binding<Item?>(
            get: {
                guard model.tab == .tasks else { return .tab(model.tab) }
                if case .list(let name) = model.taskScope { return .list(name) }
                return nil // a smart list: its tile shows the selection
            },
            set: { item in
                switch item {
                case .tab(let tab): model.tab = tab
                case .list(let name): model.tab = .tasks; model.taskScope = .list(name)
                case nil: break
                }
            })
        List(selection: selection) {
            Label("Talk", systemImage: AppTab.talk.symbol).tag(Item.tab(.talk))
            Section { SmartTiles() }
            if !model.lists.isEmpty {
                Section("My Lists") {
                    ForEach(model.lists, id: \.self) { name in
                        Label {
                            Text(name)
                        } icon: {
                            Image(systemName: ListStyle.symbol(name)).foregroundStyle(ListStyle.color(name))
                        }
                        .badge(model.tasks.filter { $0.status == .open && $0.list == name }.count)
                        .tag(Item.list(name))
                        .contextMenu {
                            Button("Rename…", systemImage: "pencil") { renaming = name; newName = name }
                        }
                    }
                }
            }
            Section("School & Apps") {
                Label("School", systemImage: AppTab.school.symbol).tag(Item.tab(.school))
                Label("Sources", systemImage: AppTab.sources.symbol).tag(Item.tab(.sources))
            }
        }
        .alert("Rename List", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let from = renaming else { return }
                let to = newName.trimmingCharacters(in: .whitespaces)
                guard !to.isEmpty, to != from else { return }
                model.renameList(from, to: to)
                if model.taskScope == .list(from) { model.taskScope = .list(to) }
            }
        } message: {
            Text("Using the name of an existing list merges the two.")
        }
    }
}

/// Today, Scheduled, All, Important, Linked and Completed as tiles with counts.
private struct SmartTiles: View {
    @Environment(AppModel.self) private var model
    private static let filters: [TaskFilter] = [.today, .scheduled, .all, .important, .linked, .completed]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(Self.filters, id: \.self) { filter in
                let selected = model.tab == .tasks && model.taskScope == filter
                let count = model.tasks.filter(filter.includes).count
                Button {
                    model.tab = .tasks
                    model.taskScope = filter
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top) {
                            Image(systemName: filter.symbol)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(selected ? filter.color : .white)
                                .frame(width: 26, height: 26)
                                .background(selected ? Color.white : filter.color, in: .circle)
                            Spacer(minLength: 4)
                            Text("\(count)").font(.title2.weight(.bold)).fontDesign(.rounded).monospacedDigit()
                        }
                        Text(filter.title).font(.callout.weight(.semibold))
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                            .lineLimit(1)
                    }
                    .padding(8)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? AnyShapeStyle(filter.color) : AnyShapeStyle(.quaternary.opacity(0.7)), in: .rect(cornerRadius: 10))
                    .contentShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(filter.title), \(count) tasks")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

/// Today's rings and streak at the foot of the sidebar; click for the details.
private struct SidebarProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let p = model.progress {
            Button { model.tab = .tasks; model.showProgress = true } label: {
                HStack(spacing: 10) {
                    Rings(progress: p, goals: model.settings.goals, size: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(p.goalMetToday ? "Rings closed" : "Today").font(.callout.weight(.semibold))
                        Text("\(p.todayTasks) of \(model.settings.goals.tasks)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    StreakBadge(progress: p)
                }
                .padding(10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
            .padding(10)
            .help("Streak, goals and awards (⇧⌘P)")
        }
    }
}

/// Type or talk, like Messages: Return sends, the mic records on this Mac.
struct MacComposer: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let phase = model.transcriber.phase
        Group {
            switch phase {
            case .listening: VoiceCard()
            case .preparing: StatusRow(text: "Getting the microphone ready…")
            case .finishing: StatusRow(text: "Finishing what you said…")
            case .idle: idle
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background, in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.separator))
        .frame(maxWidth: 720)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        // Solid, like Messages: the chat ends above it instead of showing through a glass panel.
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .animation(.snappy(duration: 0.2), value: phase)
        .onAppear { focused = true }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isProcessing {
                StatusRow(text: model.status ?? "Working…")
            }
            if model.isSpeaking {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint).symbolEffect(.variableColor.iterative, options: .repeating)
                    Text("Reading the reply aloud").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Stop", action: model.stopSpeaking).controlSize(.small)
                }
                .font(.callout)
                .padding(.horizontal, 6)
            }
            HStack(alignment: .center, spacing: 10) {
                Button { Task { await model.toggleRecording() } } label: {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(.red.gradient))
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help("Talk: click, say everything on your mind, then click Done (⌘R)")
                .accessibilityLabel("Talk")
                TextField("Type a task, or click the mic and talk", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(send)
                    .accessibilityLabel("Message")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                }
                .buttonStyle(.plain)
                .foregroundStyle(trimmed.isEmpty ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.tint))
                .disabled(trimmed.isEmpty)
                .help("Send (Return)")
                .accessibilityLabel("Send")
            }
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        let line = trimmed
        guard !line.isEmpty else { return }
        text = ""
        Task { await model.submit(line) }
    }
}

/// What the mic is doing while it listens: level, time, and the two ways out.
private struct VoiceCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let t = model.transcriber
        HStack(spacing: 14) {
            LevelMeter(level: t.level)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.listeningForAnswer ? "Listening for your answer" : "Listening").font(.headline)
                HStack(spacing: 4) {
                    if let start = t.startedAt { Text(start, style: .timer).monospacedDigit() }
                    Text(t.hint.map { "· \($0)" } ?? (model.listeningForAnswer ? "· pause when you're done" : "· your words appear above"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            // No Esc shortcut: a stray key press shouldn't throw a recording away.
            Button("Cancel") { Task { await model.cancelRecording() } }
                .help("Throw this recording away")
            Button { Task { await model.toggleRecording() } } label: {
                Label("Done", systemImage: "checkmark").padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .help("Stop and update your list (Return or ⌘R)")
        }
        .controlSize(.large)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }
}

private struct LevelMeter: View {
    let level: Float
    private static let weights: [CGFloat] = [0.45, 0.8, 1, 0.8, 0.45]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.weights.indices, id: \.self) { i in
                Capsule()
                    .fill(.red.gradient)
                    .frame(width: 4, height: 6 + 24 * CGFloat(level) * Self.weights[i])
            }
        }
        .frame(width: 34, height: 34)
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }
}

private struct StatusRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 6)
        .frame(minHeight: 28)
    }
}

// MARK: Menu bar

/// Today at a glance from the menu bar: rings, streak, capture and what's due.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isLocked {
                Label("Canvas App is locked", systemImage: "lock.fill").font(.headline)
                Button("Unlock") { Task { await model.unlock() } }
                    .keyboardShortcut(.defaultAction)
            } else {
                if let p = model.progress {
                    HStack(spacing: 12) {
                        Rings(progress: p, goals: model.settings.goals, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.goalMetToday ? "Rings closed" : "Today").font(.headline)
                            Text("\(p.todayTasks)/\(model.settings.goals.tasks) tasks" + (model.settings.goals.minutes > 0 ? " · \(p.todayMinutes)/\(model.settings.goals.minutes) min" : ""))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        StreakBadge(progress: p)
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                    CaptureField(text: $text)
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                Divider()
                let due = Self.dueNow(model.tasks)
                if due.isEmpty {
                    Text("Nothing due today.").foregroundStyle(.secondary)
                } else {
                    ForEach(due.prefix(8)) { MenuTaskRow(task: $0) }
                    if due.count > 8 {
                        Text("\(due.count - 8) more due").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack {
                Button(model.transcriber.phase == .idle ? "Listen" : "Stop", systemImage: model.transcriber.phase == .idle ? "mic.fill" : "stop.fill") {
                    Task { await model.toggleRecording() }
                }
                .disabled(model.isLocked)
                Spacer()
                Button("Open Canvas App") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                SettingsLink { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 340)
    }

    static func dueNow(_ tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { $0.status == .open && (Due.isToday($0.due) || Due.isOverdue($0.due)) }
            .sorted { ($0.due ?? "") < ($1.due ?? "") }
    }
}

private struct MenuTaskRow: View {
    @Environment(AppModel.self) private var model
    let task: TaskItem

    var body: some View {
        Button { model.toggleDone(task) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "circle").foregroundStyle(ListStyle.color(task.list))
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title).lineLimit(1)
                    Text([Due.label(task.due), task.list].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Due.isOverdue(task.due) ? .red : .secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Complete \(task.title)")
    }
}

/// Menu bar icon: a checklist with today's count, hidden while locked.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.isLocked ? 0 : MenuBarContent.dueNow(model.tasks).count
        if count > 0 {
            Label("\(count)", systemImage: "checklist").labelStyle(.titleAndIcon)
        } else {
            Image(systemName: model.isLocked ? "lock" : "checklist")
        }
    }
}

#if DEBUG
/// `-snapshot`: photographs each section of the main window into the container's tmp folder, then quits.
/// The app draws its own window, so no screen-recording permission is involved.
@MainActor
enum Snapshot {
    static let isRunning = ProcessInfo.processInfo.arguments.contains("-snapshot")
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "snapshots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func run() async {
        try? await Task.sleep(for: .seconds(2))
        if ProcessInfo.processInfo.arguments.contains("-probe") { return await probe() }
        if ProcessInfo.processInfo.arguments.contains("-perf") { return await perf() }
        let dark = ProcessInfo.processInfo.arguments.contains("-dark")
        if dark { NSApp.appearance = NSAppearance(named: .darkAqua) }
        let window = NSApp.windows.first { $0.isVisible && $0.frame.width > 600 }
        for (size, label) in [(NSSize(width: 760, height: 540), "-small"), (NSSize(width: 1280, height: 820), "")] {
            window?.setContentSize(size)
            for (name, tab) in [("talk", AppTab.talk), ("tasks", .tasks), ("school", .school), ("sources", .sources)] {
                AppModel.shared.tab = tab
                try? await Task.sleep(for: .seconds(1.5))
                capture(directory.appending(path: "\(name)\(label)\(dark ? "-dark" : "").png"))
            }
        }
        // Voice states, which need a microphone or a reply to see otherwise.
        AppModel.shared.tab = .talk
        AppModel.shared.debugSpeaking(true)
        try? await Task.sleep(for: .seconds(1))
        capture(directory.appending(path: "talk-speaking.png"))
        AppModel.shared.debugSpeaking(false)
        AppModel.shared.transcriber.debugListen("Okay so I need to finish the chem lab report by Friday and email the TA about")
        try? await Task.sleep(for: .seconds(1))
        capture(directory.appending(path: "talk-listening.png"))
        window?.setContentSize(NSSize(width: 760, height: 540))
        try? await Task.sleep(for: .seconds(1))
        capture(directory.appending(path: "talk-listening-small.png"))
        Task { await AppModel.shared.cancelRecording() }
        window?.setContentSize(NSSize(width: 1280, height: 820))
        // Sheets and the Settings window are their own windows.
        let model = AppModel.shared
        model.tab = .tasks
        for (name, scope) in [("tasks-today", TaskFilter.today), ("tasks-list", .list(model.lists.first ?? "Inbox"))] {
            model.taskScope = scope
            try? await Task.sleep(for: .seconds(1.2))
            capture(directory.appending(path: "\(name)\(dark ? "-dark" : "").png"))
        }
        model.taskScope = .all
        try? await Task.sleep(for: .seconds(1))
        let sheets: [(String, () -> Void, () -> Void)] = [
            ("task-detail", { model.editingTask = model.tasks.first { $0.status == .open && !$0.notes.isEmpty } ?? model.tasks.first }, { model.editingTask = nil }),
            ("progress", { model.showProgress = true }, { model.showProgress = false }),
            ("type", { model.showTyping = true }, { model.showTyping = false }),
        ]
        for (name, show, hide) in sheets {
            show()
            try? await Task.sleep(for: .seconds(1.5))
            if let sheet = window?.attachedSheet { capture(directory.appending(path: "\(name)\(dark ? "-dark" : "").png"), window: sheet) }
            hide()
            try? await Task.sleep(for: .seconds(1))
        }
        // The sidebar is vibrancy, which a cached image can't draw: render it on a plain background to check it.
        let side = NSWindow(contentViewController: NSHostingController(rootView: Sidebar().listStyle(.inset)
            .safeAreaInset(edge: .bottom) { SidebarProgress() }
            .frame(width: 260, height: 760).environment(model)))
        side.orderFront(nil)
        try? await Task.sleep(for: .seconds(1.5))
        capture(directory.appending(path: "sidebar\(dark ? "-dark" : "").png"), window: side)
        side.close()
        // The Settings scene won't open for a background process; host the same view in a window instead.
        let settings = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().formStyle(.grouped).environment(model)))
        settings.setContentSize(NSSize(width: 560, height: 900))
        settings.orderFront(nil)
        try? await Task.sleep(for: .seconds(1.5))
        capture(directory.appending(path: "settings\(dark ? "-dark" : "").png"), window: settings)
        NSApp.terminate(nil)
    }

    /// Capture checks against real models on the throwaway vault: two lists sent at once (the second
    /// must wait, not vanish), a chain whose first models don't exist, and the on-device fallback.
    private static func probe() async {
        let model = AppModel.shared
        var log: [String] = []
        let list = "Okay so I need to log a bunch of stuff. I have math homework due Monday and another math homework set due Wednesday. Email professor Klein about the lab extension. Buy groceries, milk eggs and bread. Pay rent by the first. Call mom about dinner on Sunday. Study for the bio exam on Thursday. Read chapter 5 for history. Read chapter 6 for history as well. Dentist appointment Tuesday at 3pm. Return library books. Finish the chem lab report by Friday. Gym every weekday morning. Renew my passport. Text Sam back about the group project."
        let garbled = "um okay so uh I need to do the buy oh two oh one lab report do Friday and also email the TA about the the extension. Dentist on Tuesday no wait Wednesday at three. Buy milk scratch that I already have milk. Read chapter for and chapter five for history."
        let before = model.tasks.count
        let start = Date.now
        async let a = model.submit(list)
        async let b = model.submit(garbled)
        let replies = await [a, b]
        log.append(String(format: "queue: %.1fs, replies: %@", Date.now.timeIntervalSince(start), replies.map { $0 ?? "nil" }.description))
        log.append("tasks added: \(model.tasks.count - before)")
        for m in model.messages.suffix(6) { log.append("[\(m.role)] \(m.model ?? "") — \(m.text)") }
        for t in model.tasks.sorted(by: { $0.createdAt < $1.createdAt }).suffix(model.tasks.count - before) { log.append("  \(t.title) | \(t.due ?? "-") | \(t.list) | \(t.recurrence ?? "")") }

        let chain = OpenRouter(apiKey: "", model: "nobody/missing-one:free", baseURL: OpenRouter.kiloURL, fallbacks: ["nobody/missing-two:free"])
        do {
            let reply = try await chain.complete(messages: [["role": "user", "content": "Reply with the JSON {\"ok\": true}"]])
            log.append("fallback chain answered by \(reply.model)")
        } catch { log.append("fallback chain failed: \(error.localizedDescription)") }
        log.append("benched: missing-one \(await ModelBench.shared.isOut("nobody/missing-one:free"))")

        do {
            let out = try await Brain.onDevice(list)
            log.append("on-device: \(out.opsJSON)")
        } catch { log.append("on-device failed: \(error.localizedDescription)") }
        try? log.joined(separator: "\n").write(to: directory.appending(path: "probe.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    /// Main-thread stalls while doing what a user does: a background timer pings the main queue
    /// every 5 ms and keeps the longest wait per step.
    private static func perf() async {
        let model = AppModel.shared
        final class Watch: @unchecked Sendable {
            let lock = NSLock()
            var worst = 0.0
            func take() -> Double { lock.lock(); defer { lock.unlock() }; let w = worst; worst = 0; return w }
            func note(_ v: Double) { lock.lock(); worst = max(worst, v); lock.unlock() }
        }
        let watch = Watch()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler {
            let sent = CACurrentMediaTime()
            DispatchQueue.main.async { watch.note(CACurrentMediaTime() - sent) }
        }
        timer.resume()
        var log: [String] = []
        func step(_ name: String, settle: Double = 0.6, _ work: () async -> Void) async {
            _ = watch.take()
            let t = CACurrentMediaTime()
            await work()
            try? await Task.sleep(for: .seconds(settle))
            log.append(String(format: "%-34@ worst stall %4.0f ms, took %5.0f ms", name as NSString, watch.take() * 1000, (CACurrentMediaTime() - t - settle) * 1000))
        }
        if ProcessInfo.processInfo.arguments.contains("-loopdetail") {
            // For `sample`: open and close a task's details for 10 s.
            model.tab = .tasks
            let end = Date.now.addingTimeInterval(10)
            while Date.now < end {
                model.editingTask = model.tasks.first { $0.status == .open }
                try? await Task.sleep(for: .milliseconds(400))
                model.editingTask = nil
                try? await Task.sleep(for: .milliseconds(300))
            }
            NSApp.terminate(nil)
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-loop") {
            // For `sample`: switch sections for 10 s.
            let end = Date.now.addingTimeInterval(10)
            while Date.now < end {
                for tab in AppTab.sections { model.tab = tab; try? await Task.sleep(for: .milliseconds(120)) }
            }
            NSApp.terminate(nil)
            return
        }
        await step("idle") {}
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { return }
        func typeText(_ text: String) async {
            for ch in text {
                let c = String(ch)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                                                isARepeat: false, keyCode: 0) { window.sendEvent(e) }
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        func scroll(_ times: Int, by dy: Int32) async {
            let mid = NSPoint(x: window.frame.midX + 100, y: window.frame.midY)
            let screenH = NSScreen.screens.first?.frame.height ?? 0
            for _ in 0..<times {
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) {
                    cg.location = CGPoint(x: mid.x, y: screenH - mid.y)
                    if let e = NSEvent(cgEvent: cg) { window.sendEvent(e) }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        model.tab = .talk
        try? await Task.sleep(for: .seconds(0.8))
        await step("type 30 chars in composer") { await typeText("finish the lab report by friday") }
        await step("scroll Talk 60 ticks") { await scroll(30, by: 40); await scroll(30, by: -40) }
        model.tab = .tasks
        try? await Task.sleep(for: .seconds(0.8))
        await step("scroll Tasks 60 ticks") { await scroll(30, by: -40); await scroll(30, by: 40) }
        var stalls: [AppTab: [Double]] = [:]
        for _ in 1...6 {
            for tab in AppTab.sections {
                _ = watch.take()
                model.tab = tab
                try? await Task.sleep(for: .seconds(0.35))
                stalls[tab, default: []].append(watch.take() * 1000)
            }
        }
        for tab in AppTab.sections {
            let v = stalls[tab, default: []].sorted()
            log.append(String(format: "switch to %@: median %.0f ms, worst %.0f ms", tab.title, v[v.count / 2], v.last ?? 0))
        }
        model.tab = .tasks
        try? await Task.sleep(for: .seconds(0.5))
        if let task = model.tasks.first(where: { $0.status == .open }) {
            await step("open task detail") { model.editingTask = task }
            await step("close task detail") { model.editingTask = nil }
            await step("tick task done") { model.toggleDone(task) }
            await step("untick task") { model.toggleDone(model.tasks.first { $0.id == task.id } ?? task) }
        }
        await step("load speech voices") { _ = AVSpeechSynthesisVoice.speechVoices() }
        model.tab = .talk
        await step("submit 15-item list (Kilo)", settle: 1) {
            await model.submit("I need to log a bunch of stuff. Math homework due Monday and another set due Wednesday. Email professor Klein about the extension. Buy groceries. Pay rent by the first. Call mom Sunday. Study for the bio exam Thursday. Read history chapters 5 and 6. Dentist Tuesday at 3. Return library books. Chem lab report by Friday. Gym every weekday morning. Renew passport. Text Sam about the group project.")
        }
        for tab in AppTab.sections { await step("tab \(tab.title) after list") { model.tab = tab } }
        timer.cancel()
        try? log.joined(separator: "\n").write(to: directory.appending(path: "perf.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private static func capture(_ url: URL, window: NSWindow? = nil) {
        guard let window = window ?? NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }),
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        // Glass and vibrancy don't draw into a cached image, so also list what the tables hold.
        func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
        let rows = tables(view).map { t in (0..<t.numberOfRows).compactMap { t.view(atColumn: 0, row: $0, makeIfNecessary: false)?.accessibilityLabel() ?? "row" }.joined(separator: " | ") }
        try? rows.joined(separator: "\n").write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    }
}
#endif
#endif
