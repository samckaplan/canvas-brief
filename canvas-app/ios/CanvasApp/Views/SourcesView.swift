import AuthenticationServices
import SwiftUI

struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @State private var editingServer: MCPServer?
    /// Lower-cased source name → why its last sync failed (read from the sync's own error lines).
    @State private var failures: [String: String] = [:]

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    Button {
                        Task { await sync() }
                    } label: {
                        HStack {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if model.isSyncing { ProgressView() }
                            else if let last = model.lastSync {
                                Text("Last synced \(last.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary).font(.footnote)
                            }
                        }
                    }
                    .rowButton()
                    .disabled(model.isSyncing)
                    NavigationLink {
                        ReferencesView()
                    } label: {
                        LabeledContent("Items from your apps", value: "\(model.references.count)")
                    }
                } footer: {
                    Text("Spoken tasks are matched against these items, so “finish the bio lab” links to the real assignment and its due date.")
                }

                Section {
                    NavigationLink { CanvasSetup() } label: {
                        SourceLabel(name: "Canvas", symbol: "graduationcap.fill", color: .red,
                                    health: health("canvas", connected: settings.canvas != nil))
                    }
                    NavigationLink { GoogleSetup() } label: {
                        SourceLabel(name: "Google Classroom", symbol: "studentdesk", color: .green,
                                    health: health("classroom", connected: settings.classroom != nil))
                    }
                    NavigationLink { MoodleSetup() } label: {
                        SourceLabel(name: "Moodle", symbol: "building.columns.fill", color: .orange,
                                    health: health("moodle", connected: settings.moodle != nil))
                    }
                } header: {
                    Text("School")
                } footer: {
                    Text("All optional. Connect any, all or none.")
                }

                Section {
                    PermissionToggle(name: "Reminders", symbol: "checklist", color: .orange, isOn: $settings.useReminders,
                                     status: "\(count("reminders")) open") { await EventKitBridge.shared.requestReminders() }
                    PermissionToggle(name: "Calendar", symbol: "calendar", color: .red, isOn: $settings.useCalendar,
                                     status: "\(count("calendar")) upcoming") { await EventKitBridge.shared.requestCalendar() }
                } header: {
                    Text("On this \(Device.name)")
                } footer: {
                    Text("Google Calendar and Notion Calendar appear here once their Google account is added in Settings › Apps › Calendar › Calendar Accounts. Nothing leaves your \(Device.name).")
                }

                Section("Other apps") {
                    NavigationLink { NotionSetup() } label: {
                        SourceLabel(name: "Notion", symbol: "doc.text.fill", color: .black,
                                    health: health("notion", connected: settings.notion != nil))
                    }
                    NavigationLink { GoogleSetup() } label: {
                        SourceLabel(name: "Google Tasks", symbol: "checkmark.circle.fill", color: .blue,
                                    health: health("google tasks", connected: Google.isConnected, unit: "open"))
                    }
                }

                Section {
                    ForEach(settings.mcpServers) { server in
                        Button { editingServer = server } label: {
                            SourceLabel(name: server.name, symbol: "server.rack", color: .indigo,
                                        status: server.enabled ? (URL(string: server.url)?.host() ?? server.url) : "Off")
                        }
                        .tint(.primary)
                    }
                    .onDelete { offsets in
                        for i in offsets { Keychain.setString(nil, Keychain.Account.mcpToken(settings.mcpServers[i].id)) }
                        settings.mcpServers.remove(atOffsets: offsets)
                    }
                    Button("Add MCP Server", systemImage: "plus") {
                        editingServer = MCPServer(name: "Canvas MCP", url: "")
                    }
                } header: {
                    Text("MCP servers")
                } footer: {
                    Text("Remote MCP servers (Streamable HTTP) give the cloud model live, read-only tools, for example a hosted Canvas MCP. Write tools are never offered.")
                }

                CourseFilesSection()

                Section {
                    ForEach(PushTarget.allCases) { target in
                        Toggle(target.title, isOn: Binding(
                            get: { settings.pushTargets.contains(target) },
                            set: { on in
                                if on { settings.pushTargets.insert(target) } else { settings.pushTargets.remove(target) }
                            }
                        ))
                        .disabled(!connected(target))
                    }
                } header: {
                    Text("Copy new tasks to")
                } footer: {
                    Text("New tasks are copied, and completing one here completes the copy.")
                }
            }
            .navigationTitle("Sources")
            .refreshable { await sync() }
            // Fresh data when you open Sources, at most every 15 minutes.
            .task {
                if model.lastSync.map({ Date.now.timeIntervalSince($0) > 900 }) ?? true { await sync() }
            }
            .sheet(item: $editingServer) { MCPServerEditor(server: $0).sheetSize() }
        }
    }

    private func count(_ source: String) -> Int { model.references.filter { $0.source == source }.count }

    /// Syncs, then reads which sources failed from the error lines `syncSources` reports ("Canvas: …").
    private func sync() async {
        // A sync already running reports its own errors; running ours would be a no-op that reads as success.
        guard !model.isSyncing else { return }
        let pending = model.errorMessage
        model.errorMessage = nil
        await model.syncSources()
        var found: [String: String] = [:]
        for line in (model.errorMessage ?? "").split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            found[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        failures = found
        if found.isEmpty { model.errorMessage = pending }
    }

    private func health(_ source: String, connected: Bool, unit: String = "items") -> SourceHealth {
        guard connected else { return .init(text: "Not connected", state: .off) }
        if let error = failures[source] {
            // Only an auth failure needs a new sign-in; offline or a server error just needs a retry.
            let auth = ["401", "403", "unauthor", "token", "sign in", "sign-in", "expired", "forbidden", "invalid"].contains { error.lowercased().contains($0) }
            return .init(text: auth ? "Reconnect" : "Sync failed", state: .failed)
        }
        guard let last = model.lastSync else { return .init(text: "Connected", state: .ok) }
        let ago = last.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        return .init(text: "Synced \(ago) · \(count(source)) \(unit)", state: .ok)
    }

    private func connected(_ target: PushTarget) -> Bool {
        switch target {
        case .reminders: model.settings.useReminders
        case .googleTasks: Google.isConnected
        case .notion: model.settings.notion != nil
        }
    }
}

private struct SourceHealth {
    enum State { case ok, failed, off }
    let text: String
    let state: State
}

private struct SourceLabel: View {
    let name: String
    let symbol: String
    let color: Color
    var status = ""
    var health: SourceHealth?

    var body: some View {
        LabeledContent {
            if let health {
                HStack(spacing: 5) {
                    if health.state != .off {
                        Circle().fill(health.state == .ok ? Color.green : Color.orange).frame(width: 7, height: 7)
                    }
                    Text(health.text).foregroundStyle(health.state == .failed ? Color.orange : Color.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(status)
            }
        } label: {
            Label(name, systemImage: symbol).labelStyle(TintedIcon(color: color))
        }
    }
}

private struct PermissionToggle: View {
    @Environment(AppModel.self) private var model
    let name: String
    let symbol: String
    let color: Color
    @Binding var isOn: Bool
    let status: String
    let request: () async -> Bool

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in
            guard on else { isOn = false; return }
            Task {
                isOn = await request()
                if !isOn { model.errorMessage = "Allow \(name) access in Settings › Privacy & Security › \(name)." }
                else { await model.syncSources() }
            }
        })) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    if isOn { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
            } icon: {
                Image(systemName: symbol)
            }
            .labelStyle(TintedIcon(color: color))
        }
    }
}

struct ReferencesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sources = Array(Set(model.references.map(\.source))).sorted()
        List {
            ForEach(sources, id: \.self) { source in
                Section(SourceStyle.name(source)) {
                    ForEach(model.references.filter { $0.source == source && !$0.submitted }) { ReferenceRow(ref: $0) }
                }
            }
        }
        .overlay {
            if model.references.isEmpty {
                ContentUnavailableView("No connected items", systemImage: "square.stack.3d.up.slash",
                                       description: Text("Connect a school, Reminders, Calendar, Notion or Google Tasks, then sync."))
            }
        }
        .navigationTitle("From Your Apps")
    }
}

// MARK: - Setup screens

struct CanvasSetup: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var token = ""
    @State private var result: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                TextField("school.instructure.com", text: $url)
                    .textContentType(.URL).urlInput().autocorrectionDisabled()
                SecureField("Access token", text: $token)
            } footer: {
                Text("In Canvas, open Account › Settings › Approved Integrations › New Access Token. The token is stored in the Keychain and only sent to your school's Canvas.")
            }
            Section {
                Button(working ? "Connecting…" : "Connect and Sync") { Task { await connect() } }
                    .disabled(working || url.isEmpty || (token.isEmpty && model.settings.canvasToken == nil))
                if let result { Text(result).foregroundStyle(.secondary) }
            }
            if model.settings.canvas != nil {
                Section {
                    Button("Disconnect Canvas", role: .destructive) {
                        model.settings.canvasToken = nil
                        try? model.store?.replaceReferences(source: "canvas", refs: [])
                        model.reload()
                        result = "Disconnected."
                    }
                }
            }
        }
        .navigationTitle("Canvas LMS")
        .onAppear { url = model.settings.canvasBaseURL }
    }

    private func connect() async {
        working = true
        defer { working = false }
        // Check the typed values first; only a working login is saved.
        guard let canvas = CanvasLMS(baseURL: url, token: token.isEmpty ? model.settings.canvasToken : token) else { result = "Check the address."; return }
        do {
            let name = try await canvas.userName()
            model.settings.canvasBaseURL = url
            if !token.isEmpty { model.settings.canvasToken = token; token = "" }
            await model.syncSources()
            result = "Connected as \(name). \(model.references.filter { $0.source == "canvas" }.count) items synced."
        } catch {
            result = error.localizedDescription
        }
    }
}

struct MoodleSetup: View {
    @Environment(AppModel.self) private var model
    @State private var site = ""
    @State private var token = ""
    @State private var result: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                TextField("moodle.school.edu", text: $site)
                    .textContentType(.URL).urlInput().autocorrectionDisabled()
                SecureField("Mobile web service key", text: $token)
            } footer: {
                Text("In Moodle, open your profile › Preferences › Security keys and copy the “Moodle mobile web service” key. Your password is never needed or stored.")
            }
            Section {
                Button(working ? "Connecting…" : "Connect and Sync") { Task { await connect() } }
                    .disabled(working || site.isEmpty || (token.isEmpty && model.settings.moodleToken == nil))
                if let result { Text(result).foregroundStyle(.secondary) }
            }
            if model.settings.moodle != nil {
                Section {
                    Button("Disconnect Moodle", role: .destructive) {
                        model.settings.moodleToken = nil
                        try? model.store?.replaceReferences(source: "moodle", refs: [])
                        model.reload()
                        result = "Disconnected."
                    }
                }
            }
        }
        .navigationTitle("Moodle")
        .onAppear { site = model.settings.moodleSite }
    }

    private func connect() async {
        working = true
        defer { working = false }
        guard let moodle = Moodle(site: site, token: token.isEmpty ? model.settings.moodleToken : token) else { result = "Check the address."; return }
        do {
            let info = try await moodle.siteInfo()
            model.settings.moodleSite = site
            if !token.isEmpty { model.settings.moodleToken = token; token = "" }
            await model.syncSources()
            result = "Connected to \(info.name)."
        } catch {
            result = error.localizedDescription
        }
    }
}

private struct NotionSetup: View {
    @Environment(AppModel.self) private var model
    @State private var token = ""
    @State private var database = ""
    @State private var result: String?

    var body: some View {
        Form {
            Section {
                SecureField("Internal integration secret", text: $token)
                TextField("Database link or ID", text: $database)
                    .noAutocapitalization().autocorrectionDisabled()
            } footer: {
                Text("Create an internal integration at notion.so/my-integrations, then open your tasks database › ··· › Connections and add it. Paste the database link here.")
            }
            Section {
                Button("Connect and Sync") { Task { await connect() } }
                if let result { Text(result).foregroundStyle(.secondary) }
            }
            if model.settings.notion != nil {
                Section {
                    Button("Disconnect Notion", role: .destructive) {
                        model.settings.notionToken = nil
                        model.settings.pushTargets.remove(.notion)
                        try? model.store?.replaceReferences(source: "notion", refs: [])
                        model.reload()
                        result = "Disconnected."
                    }
                }
            }
        }
        .navigationTitle("Notion")
        .onAppear { database = model.settings.notionDatabase }
    }

    private func connect() async {
        if !token.isEmpty { model.settings.notionToken = token; token = "" }
        model.settings.notionDatabase = database
        guard let notion = model.settings.notion else { result = "Add the secret and a database link."; return }
        do {
            let title = try await notion.databaseTitle()
            await model.syncSources()
            result = "Connected to “\(title)”."
        } catch {
            result = error.localizedDescription
        }
    }
}

struct GoogleSetup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var clientID = ""
    @State private var result: String?
    @State private var connected = Google.isConnected

    var body: some View {
        Form {
            Section {
                TextField("…apps.googleusercontent.com", text: $clientID)
                    .noAutocapitalization().autocorrectionDisabled()
            } header: {
                Text("OAuth client ID")
            } footer: {
                Text("One sign-in covers Google Tasks and Google Classroom. In Google Cloud Console, enable the Tasks and Classroom APIs, then create an OAuth client of type iOS with bundle ID \(Bundle.main.bundleIdentifier ?? "app.canvas.CanvasApp"). Your token stays in this \(Device.name)'s Keychain.")
            }
            Section {
                Toggle("Use Google Classroom", isOn: Bindable(model.settings).useClassroom)
                    .onChange(of: model.settings.useClassroom) { _, on in
                        // Classroom items are only refreshed while it is on, so clear them when it is turned off.
                        if !on { try? model.store?.replaceReferences(source: "classroom", refs: []); model.reload() }
                        else if connected { Task { await model.syncSources() } }
                    }
            }
            Section {
                if connected {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Disconnect", role: .destructive) {
                        Google.disconnect()
                        model.settings.pushTargets.remove(.googleTasks)
                        try? model.store?.replaceReferences(source: "google tasks", refs: [])
                        try? model.store?.replaceReferences(source: "classroom", refs: [])
                        model.reload()
                        connected = false
                    }
                } else {
                    Button("Sign in with Google") { Task { await signIn() } }
                        .disabled(Google(clientID: clientID) == nil)
                }
                if let result { Text(result).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Google")
        .onAppear { clientID = model.settings.googleClientID }
    }

    private func signIn() async {
        model.settings.googleClientID = clientID
        guard let google = Google(clientID: clientID) else { return }
        let auth = google.authorization()
        do {
            let callback = try await webAuth.authenticate(using: auth.url, callbackURLScheme: google.callbackScheme,
                                                          preferredBrowserSession: .ephemeral)
            try await google.complete(callback: callback, verifier: auth.verifier)
            connected = true
            await model.syncSources()
            result = "Connected. \(model.references.filter { $0.source == "google tasks" || $0.source == "classroom" }.count) items synced."
        } catch {
            result = error.localizedDescription
        }
    }
}

private struct MCPServerEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var server: MCPServer
    @State private var token = ""
    @State private var tools: [String] = []
    @State private var result: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $server.name)
                    TextField("https://…/mcp", text: $server.url)
                        .textContentType(.URL).urlInput().autocorrectionDisabled()
                    SecureField("Bearer token (optional)", text: $token)
                    Toggle("Enabled", isOn: $server.enabled)
                } footer: {
                    Text("Works with vishalsachdev/canvas-mcp in HTTP mode (turn on its ENABLE_DATA_ANONYMIZATION=true too) or boyuchengz/canvas-mcp. Every tool result is also scrubbed on this \(Device.name): names, student IDs, grades and courses become placeholders before the model sees them.")
                }
                Section {
                    Button(testing ? "Connecting…" : "Test Connection") { Task { await test() } }.disabled(testing || URL(string: server.url) == nil)
                    if let result { Text(result).foregroundStyle(.secondary) }
                    ForEach(tools, id: \.self) { name in
                        Label(name, systemImage: MCPHub.isReadOnly(name) ? "eye" : "pencil.slash")
                            .foregroundStyle(MCPHub.isReadOnly(name) ? .primary : .secondary)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(server.name.isEmpty ? "MCP Server" : server.name)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(URL(string: server.url)?.host() == nil) }
            }
        }
    }

    private func save() {
        if !token.isEmpty { Keychain.setString(token, Keychain.Account.mcpToken(server.id)) }
        if let i = model.settings.mcpServers.firstIndex(where: { $0.id == server.id }) {
            model.settings.mcpServers[i] = server
        } else {
            model.settings.mcpServers.append(server)
        }
        dismiss()
    }

    private func test() async {
        testing = true
        defer { testing = false }
        guard let url = URL(string: server.url) else { return }
        let client = MCPClient(url: url, token: token.isEmpty ? Keychain.string(Keychain.Account.mcpToken(server.id)) : token)
        do {
            try await client.connect()
            let list = try await client.listTools()
            tools = list.map(\.name)
            let readable = list.filter { MCPHub.isReadOnly($0.name) }.count
            result = "Connected to \(client.serverName): \(list.count) tools, \(readable) read-only offered to the model."
        } catch {
            result = error.localizedDescription
        }
    }
}

private struct CourseFilesSection: View {
    @State private var picking = false
    @State private var query = ""
    private var files: CourseFiles { .shared }

    var body: some View {
        Section {
            Button(files.hasFolder ? "Change folder" : "Choose folder", systemImage: "folder") { picking = true }.rowButton()
            if files.hasFolder {
                LabeledContent("Indexed") {
                    if files.indexing { ProgressView().controlSize(.small) } else { Text("\(files.entries.count) files") }
                }
                Button("Stop using folder", role: .destructive) { files.clear() }.rowButton()
                TextField("Find in your files", text: $query)
                ForEach(files.search(query), id: \.url) { Text($0.name).lineLimit(1).font(.footnote) }
            }
        } header: {
            Text("Course files folder")
        } footer: {
            Text("File names only are indexed on this \(Device.name), never read or sent. Files whose path has a course code and words from the title show as DOC chips.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { r in
            if case .success(let url) = r { files.setFolder(url) }
        }
        .task { if files.entries.isEmpty { await files.refresh() } }
    }
}
