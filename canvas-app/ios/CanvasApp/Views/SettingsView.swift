import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var keySaved = false
    @State private var confirmErase = false
    @State private var confirmClear = false
    #if os(macOS)
    private let lockTitle = "Require Password or Touch ID", lockSymbol = "touchid"
    #else
    private let lockTitle = "Require Face ID or Passcode", lockSymbol = "faceid"
    #endif

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        Text("Coming Soon").foregroundStyle(.secondary)
                    } label: {
                        Label("Account & Sync", systemImage: "person.crop.circle").labelStyle(TintedIcon(color: .gray))
                    }
                } footer: {
                    Text("Sign in with a passkey to sync end-to-end encrypted across iPhone, iPad, Mac and the web, and share lists with your study group. Until then, everything stays on this \(Device.name).")
                }
                #if os(macOS)
                MacSection()
                #endif
                Section("Appearance") {
                    AccentPicker(selection: $settings.accent)
                    Picker(selection: $settings.appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Label("Mode", systemImage: "circle.lefthalf.filled").labelStyle(TintedIcon(color: .gray))
                    }
                }
                Section {
                    Picker(selection: $settings.privacyMode) {
                        ForEach(PrivacyMode.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Label("Processing", systemImage: "cpu").labelStyle(TintedIcon(color: .purple))
                    }
                    if settings.privacyMode == .privateCloud {
                        Picker(selection: $settings.cloudProvider) {
                            ForEach(CloudProvider.allCases) { Text($0.title).tag($0) }
                        } label: {
                            Label("Provider", systemImage: "network").labelStyle(TintedIcon(color: .teal))
                        }
                    }
                    if settings.privacyMode == .privateCloud && settings.cloudProvider == .kilo {
                        NavigationLink { ServerModelPicker(kilo: true) } label: {
                            LabeledContent {
                                Text(model.shortModel)
                            } label: {
                                Label("Model", systemImage: "sparkles").labelStyle(TintedIcon(color: .indigo))
                            }
                        }
                    } else if settings.privacyMode == .privateCloud && settings.cloudProvider == .ownServer {
                        Label {
                            TextField("http://127.0.0.1:8787/v1", text: $settings.serverURL)
                                .urlInput().autocorrectionDisabled()
                        } icon: { Image(systemName: "desktopcomputer") }
                            .labelStyle(TintedIcon(color: .gray))
                        NavigationLink { ServerModelPicker() } label: {
                            LabeledContent {
                                Text(settings.serverModel.isEmpty ? "Choose" : model.shortModel)
                            } label: {
                                Label("Model", systemImage: "sparkles").labelStyle(TintedIcon(color: .indigo))
                            }
                        }
                    } else if settings.privacyMode == .privateCloud {
                        HStack {
                            Label {
                                SecureField(keySaved ? "Saved in Keychain" : "OpenRouter API key", text: $apiKey)
                                    .textContentType(.password)
                                    .onSubmit(saveKey)
                            } icon: { Image(systemName: "key.fill") }
                                .labelStyle(TintedIcon(color: .gray))
                            if !apiKey.isEmpty { Button("Save", action: saveKey).buttonStyle(.borderless) }
                        }
                        NavigationLink { ModelPicker() } label: {
                            LabeledContent {
                                Text(model.shortModel)
                            } label: {
                                Label("Model", systemImage: "sparkles").labelStyle(TintedIcon(color: .indigo))
                            }
                        }
                    } else if let problem = OnDeviceModel.availabilityMessage {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.footnote)
                    }
                    Toggle(isOn: $settings.processOnStop) {
                        Label("Update list when I stop", systemImage: "wand.and.stars").labelStyle(TintedIcon(color: .blue))
                    }
                    Toggle(isOn: $settings.talkBack) {
                        Label("Speak replies", systemImage: "speaker.wave.2.fill").labelStyle(TintedIcon(color: .pink))
                    }
                } header: {
                    Text("AI")
                } footer: {
                    if settings.privacyMode == .privateCloud && settings.cloudProvider == .kilo {
                        Text("Free models through Kilo Gateway: no account, no key, no cost. Names and identifiers are removed on this \(Device.name) first, but free providers may keep what they receive, and MCP tools are off for this provider. If a model is rate-limited or down, the next free model answers; if all are busy, Apple's on-device model lists your items instead. Spoken replies use an on-device voice; when a reply asks you something, it listens for your answer.")
                    } else if settings.privacyMode == .privateCloud && settings.cloudProvider == .ownServer {
                        Text("Works with free-model-provider (github.com/OLLAMA123/free-model-provider) and any OpenAI-compatible server, including Kilo and OpenCode free models. Names and identifiers are still removed on this \(Device.name), but free providers may keep what they receive, and MCP tools are off for this provider.")
                    } else {
                        Text(settings.privacyMode.summary)
                    }
                }

                Section {
                    NavigationLink { LedgerList() } label: {
                        Label("What Was Sent", systemImage: "lock.shield.fill").labelStyle(TintedIcon(color: .green))
                    }
                    Toggle(isOn: $settings.lockEnabled) {
                        Label(lockTitle, systemImage: lockSymbol).labelStyle(TintedIcon(color: .green))
                    }
                    NavigationLink { PrivacyDetails() } label: {
                        Label("How Your Data Is Protected", systemImage: "hand.raised.fill").labelStyle(TintedIcon(color: .blue))
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Speech is transcribed on this \(Device.name). Tasks are encrypted with AES-256-GCM using a key that never leaves this device.")
                }

                Section {
                    NotificationToggle(title: "Due Reminders", symbol: "bell.badge.fill", color: .red, isOn: $settings.dueReminders)
                    NotificationToggle(title: "Morning Summary", symbol: "sun.horizon.fill", color: .orange, isOn: $settings.morningSummary)
                    NotificationToggle(title: "Streak Reminder", symbol: "flame.fill", color: .orange, isOn: $settings.goals.streakReminder)
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Reminders arrive 30 minutes before timed tasks and at 9 AM for date-only ones. The 8 AM summary shows counts only, never task names. The streak reminder comes at 8 PM, only on days you haven't finished anything yet. Everything is scheduled on this \(Device.name).")
                }

                Section("Data") {
                    ShareLink(item: model.exportMarkdown(), preview: SharePreview("Canvas App tasks")) {
                        Label("Export Tasks", systemImage: "square.and.arrow.up")
                    }
                    Button("Clear Conversation", systemImage: "bubble.left.and.text.bubble.right") { confirmClear = true }
                    Button("Erase All Data", systemImage: "trash", role: .destructive) { confirmErase = true }
                    #if DEBUG
                    Button("Load Sample Data", systemImage: "wand.and.rays") {
                        if let store = model.store { DemoData.load(into: store); model.reload() }
                    }
                    #endif
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                    LabeledContent("Privacy core", value: "Rust \(coreVersion())")
                }
            }
            .navigationTitle("Settings")
            .onAppear { keySaved = settings.openRouterKey != nil }
            .confirmationDialog("Clear the conversation?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Conversation", role: .destructive) { model.clearConversation() }
            } message: {
                Text("Your tasks stay. Transcripts, replies and undo history are deleted.")
            }
            .confirmationDialog("Erase all data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase Everything", role: .destructive) { model.eraseEverything() }
            } message: {
                Text("Deletes every task, transcript, study log, connected-app item, setting, API key and token on this \(Device.name), and destroys the encryption key. This can't be undone.")
            }
        }
    }

    private func saveKey() {
        guard !apiKey.isEmpty else { return }
        model.settings.openRouterKey = apiKey
        apiKey = ""
        keySaved = true
    }
}

private struct ModelPicker: View {
    @Environment(AppModel.self) private var model
    @State private var available: [String] = []
    @State private var search = ""
    @State private var loading = true

    var body: some View {
        @Bindable var settings = model.settings
        List {
            Section("Suggested") {
                ForEach(AppSettings.suggestedModels, id: \.self) { row($0) }
            }
            Section {
                if loading { ProgressView() }
                ForEach(available.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { row($0) }
            } header: {
                Text("All zero-retention models")
            } footer: {
                Text("Only models with a zero-data-retention endpoint on OpenRouter are listed.")
            }
        }
        .searchable(text: $search)
        .navigationTitle("Model")
        .task {
            available = (try? await OpenRouter.zeroRetentionModels()) ?? []
            loading = false
        }
    }

    private func row(_ id: String) -> some View {
        Button {
            model.settings.modelID = id
        } label: {
            HStack {
                Text(id).foregroundStyle(.primary)
                Spacer()
                if model.settings.modelID == id { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }
}

private struct ServerModelPicker: View {
    @Environment(AppModel.self) private var model
    /// Kilo Gateway's free catalog instead of your own server's.
    var kilo = false
    @State private var models: [String] = []
    @State private var problem: String?
    @State private var loading = true

    var body: some View {
        List {
            if loading { ProgressView() }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            ForEach(models, id: \.self) { id in
                Button {
                    if kilo { model.settings.kiloModel = id } else { model.settings.serverModel = id }
                } label: {
                    HStack {
                        Text(id).foregroundStyle(.primary)
                        Spacer()
                        if (kilo ? model.settings.kiloModel : model.settings.serverModel) == id {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        .navigationTitle(kilo ? "Free Models" : "Server Models")
        .task {
            defer { loading = false }
            do {
                models = try await load()
                if models.isEmpty { problem = kilo ? "Kilo lists no free models right now." : "The server lists no models." }
            } catch {
                problem = kilo
                    ? "Couldn't reach Kilo Gateway: \(error.localizedDescription)"
                    : "Couldn't reach \(model.settings.serverURL): \(error.localizedDescription). Start it on your Mac with python3 gateway.py."
            }
        }
        .refreshable { models = (try? await load()) ?? models }
    }

    private func load() async throws -> [String] {
        if kilo { return try await OpenRouter.kiloFreeModels() }
        guard let url = URL(string: model.settings.serverURL) else { throw AIError("Check the server address.") }
        return try await OpenRouter.models(at: url, apiKey: model.settings.serverKey)
    }
}

private struct LedgerList: View {
    @Environment(AppModel.self) private var model
    @State private var selected: Message?

    var body: some View {
        let sent = model.messages.filter { $0.sentPayload != nil }.reversed()
        List(Array(sent)) { message in
            Button { selected = message } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(message.text).foregroundStyle(.primary).lineLimit(2)
                    Text("\(message.model ?? "") · \(Date(timeIntervalSince1970: TimeInterval(message.createdAt)).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .overlay {
            if sent.isEmpty {
                ContentUnavailableView("Nothing sent yet", systemImage: "lock.shield",
                                       description: Text("Every cloud request is recorded here, exactly as it left your \(Device.name)."))
            }
        }
        .navigationTitle("What Was Sent")
        .sheet(item: $selected) { LedgerSheet(message: $0).sheetSize(height: 480) }
    }
}

private struct PrivacyDetails: View {
    var body: some View {
        List {
            Section("On this \(Device.name)") {
                Text("Speech is transcribed by Apple's on-device SpeechAnalyzer. Audio is never stored or uploaded.")
                Text("Tasks, transcripts and connected-app items are sealed with AES-256-GCM by the Rust privacy core. The key is kept in the Keychain, readable only while this \(Device.name) is unlocked, and is never backed up or synced.")
                Text("Files use iOS Data Protection (Complete), so they are unreadable while the phone is locked.")
            }
            Section("Before anything reaches an AI") {
                Text("Student and personal data is concealed on this \(Device.name) first: names (yours, classmates', instructors'), your school, course names and codes, grades and scores, student and account numbers, emails, phone numbers, addresses, birth dates, card numbers and links all become placeholders such as [COURSE_1], [GRADE_1] or [PERSON_1]. The originals are put back on this \(Device.name) after the answer arrives.")
                Text("Grades, missing work and announcements from Canvas, Classroom or Moodle are shown on this \(Device.name) only. They are never sent to an AI and never stored on disk.")
                Text("Cloud requests go only to OpenRouter endpoints with zero data retention, and providers that store or train on prompts are excluded. On-device mode uses Apple's model and sends nothing.")
                Text("Settings › What Was Sent shows every request exactly as it left your \(Device.name), so you can check that nothing identifying went out.")
            }
            Section("Student privacy (FERPA)") {
                Text("Canvas App is built around FERPA's idea that education records stay with the student: grades, scores, course enrollment, student IDs and school details are never disclosed to an AI provider, only concealed placeholders are. Nothing is sold, used for advertising, or used to train models, and you can erase everything at any time.")
                Text("FERPA itself governs schools, not apps you choose to use, so this is a design commitment rather than a certification. Your school's Canvas, Classroom or Moodle connection uses your own token and talks only to your school.")
            }
        }
        .navigationTitle("Data Protection")
    }
}

private struct NotificationToggle: View {
    @Environment(AppModel.self) private var model
    let title: String
    let symbol: String
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in
            guard on else { isOn = false; model.scheduleNotifications(); return }
            Task {
                isOn = await Notifier.requestPermission()
                if !isOn { model.errorMessage = "Allow notifications for Canvas App in Settings › Notifications." }
                model.scheduleNotifications()
            }
        })) {
            Label(title, systemImage: symbol).labelStyle(TintedIcon(color: color))
        }
    }
}

/// A row of colour swatches for the app tint.
private struct AccentPicker: View {
    @Binding var selection: Accent

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(Accent.allCases) { accent in
                    Button { selection = accent } label: {
                        Circle()
                            .fill(accent.color.gradient)
                            .frame(width: 30, height: 30)
                            .overlay {
                                if accent == selection {
                                    Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.white)
                                }
                            }
                            .padding(7)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accent.title)
                    .accessibilityAddTraits(accent == selection ? .isSelected : [])
                }
            }
            .padding(.horizontal, -7)
        }
        .scrollClipDisabled()
    }
}

#if os(macOS)
/// Mac-only options: login item and the global capture shortcut.
private struct MacSection: View {
    @State private var opensAtLogin = MacSupport.opensAtLogin

    var body: some View {
        Section {
            Toggle(isOn: $opensAtLogin) {
                Label("Open at Login", systemImage: "power").labelStyle(TintedIcon(color: .gray))
            }
            .onChange(of: opensAtLogin) { _, on in
                MacSupport.setOpensAtLogin(on)
                opensAtLogin = MacSupport.opensAtLogin
            }
            LabeledContent {
                Text("⌃⌥Space")
            } label: {
                Label("Quick Capture", systemImage: "plus.magnifyingglass").labelStyle(TintedIcon(color: .blue))
            }
        } header: {
            Text("Mac")
        } footer: {
            Text("Quick Capture works from any app. Canvas App also lives in the menu bar, and locks when your Mac sleeps or its screen locks.")
        }
    }
}
#endif
