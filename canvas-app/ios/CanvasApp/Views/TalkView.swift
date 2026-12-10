import SwiftUI

struct TalkView: View {
    @Environment(AppModel.self) private var model
    @State private var ledgerFor: Message?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if model.messages.isEmpty && model.transcriber.phase == .idle && !model.isProcessing {
                            EmptyTalk()
                        }
                        ForEach(model.messages) { message in
                            MessageRow(message: message, showLedger: { ledgerFor = message })
                                .id(message.id)
                        }
                        if model.transcriber.phase != .idle {
                            LiveTranscript().id("live")
                        }
                        if let pending = model.pendingTranscript {
                            PendingTranscript(text: pending)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 12)
                    // A readable column on iPad and Mac, like Messages; the scroll bar stays at the window edge.
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: model.messages.count) { withAnimation { proxy.scrollTo("bottom") } }
                .onChange(of: model.transcriber.text) { proxy.scrollTo("bottom") }
            }
            .navigationTitle("Talk")
            #if os(macOS)
            .toolbarBackground(.visible, for: .windowToolbar)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) { PrivacyMenu() }
            }
            .sheet(item: $ledgerFor) { LedgerSheet(message: $0).sheetSize(height: 480) }
        }
    }
}

private struct EmptyTalk: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.red.gradient)
                .padding(.bottom, 4)
            Text("Say everything on your mind")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Ramble for as long as you like. Canvas App pulls out every task, merges repeats, and links them to your school work and other apps.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Label(model.settings.privacyMode == .onDevice ? "Transcribed and processed on this \(Device.name)" : "Transcribed on this \(Device.name) · student data hidden before AI",
                  systemImage: "lock.shield.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            if !model.isProcessing {
                VStack(spacing: 8) {
                    ForEach(["I have a quiz Friday", "Plan my week", "Move gym to 6pm"], id: \.self) { text in
                        Button(text) { Task { await model.submit(text) } }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .padding(.horizontal, 24)
    }
}

private struct MessageRow: View {
    @Environment(AppModel.self) private var model
    let message: Message
    let showLedger: () -> Void
    @State private var expanded = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(message.text)
                        .lineLimit(expanded ? nil : 6)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.accentColor, in: .rect(cornerRadius: 18))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        if message.text.count > 280 {
                            Button(expanded ? "Show less" : "Show all") { withAnimation(.snappy) { expanded.toggle() } }
                                .buttonStyle(.borderless)
                        }
                        Text(Date(timeIntervalSince1970: TimeInterval(message.createdAt)), format: .dateTime.hour().minute())
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(message.text).font(.body).textSelection(.enabled)
                } icon: {
                    Image(systemName: "sparkles").foregroundStyle(.purple)
                }
                if let id = message.changeSetId, let set = model.changeSets[id], !set.changes.isEmpty {
                    ChangeCard(set: set)
                }
                HStack(spacing: 16) {
                    if message.sentPayload != nil {
                        Button("What was sent", systemImage: "lock.shield", action: showLedger)
                    }
                    if let model = message.model {
                        Text(model).foregroundStyle(.tertiary)
                    }
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { copy(message.text) }
            }
        case .system:
            VStack(alignment: .leading, spacing: 6) {
                Label(message.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                // Only the newest failure is retryable.
                if model.lastFailedText != nil, message.id == model.messages.last?.id {
                    Button("Retry", systemImage: "arrow.clockwise") { Task { await model.retryLast() } }
                        .buttonStyle(.bordered)
                        .disabled(model.isProcessing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private func copy(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

struct ChangeCard: View {
    @Environment(AppModel.self) private var model
    let set: ChangeSet
    @State private var expanded = false

    var body: some View {
        let collapsed = set.changes.count > 4 && !expanded
        let shown = collapsed ? Array(set.changes.prefix(3)) : set.changes
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, change in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: change.kind.symbol)
                        .foregroundStyle(change.kind.tint)
                        .frame(width: 22)
                        .accessibilityLabel(change.kind.verb)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(change.title)
                            .strikethrough(set.undone)
                        if let task = model.tasks.first(where: { $0.id == change.taskId }) {
                            ChangeSubtitle(change: change, task: task)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                if index < shown.count - 1 { Divider().padding(.leading, 40) }
            }
            if set.changes.count > 4 {
                Divider()
                Button(expanded ? "Show less" : "Show \(set.changes.count - 3) more") { withAnimation(.snappy) { expanded.toggle() } }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .frame(minHeight: 36)
                    .padding(.horizontal, 12)
            }
            Divider()
            HStack {
                Text(set.undone ? "Undone" : "\(set.changes.count) change\(set.changes.count == 1 ? "" : "s")")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if !set.undone {
                    Button("Undo", systemImage: "arrow.uturn.backward") {
                        withAnimation { model.undo(set.id) }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 12)
        }
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .opacity(set.undone ? 0.6 : 1)
    }
}

private struct ChangeSubtitle: View {
    @Environment(AppModel.self) private var model
    let change: Change
    let task: TaskItem

    var body: some View {
        var parts = Text(task.list).foregroundColor(ListStyle.color(task.list))
        if let due = Due.label(task.due) {
            parts = parts + Text(" · ") + Text(due).foregroundColor(Due.isOverdue(task.due) ? .red : .secondary)
        }
        if let ref = model.reference(task.refId) {
            parts = parts + Text(" · \(Image(systemName: "link")) \(SourceStyle.name(ref.source))")
        }
        if !change.detail.isEmpty { parts = parts + Text(" · \(change.detail)") }
        return parts.font(.caption).foregroundStyle(.secondary).lineLimit(2)
    }
}

private struct LiveTranscript: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let t = model.transcriber
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                Text("\(t.finalized)\(t.finalized.isEmpty ? "" : " ")\(Text(t.volatile).foregroundStyle(.white.opacity(0.7)))")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minWidth: 60, alignment: .trailing)
                    .background(Color.accentColor.opacity(0.85), in: .rect(cornerRadius: 18))
                    .overlay {
                        if t.text.isEmpty {
                            Image(systemName: "ellipsis").symbolEffect(.variableColor.iterative, options: .repeating).foregroundStyle(.white)
                        }
                    }
                Label(status(t), systemImage: "mic.fill")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live transcript: \(t.text)")
    }

    private func status(_ t: Transcriber) -> String {
        switch t.phase {
        case .preparing: "Getting the microphone ready…"
        case .finishing: "Finishing what you said…"
        default: t.hint ?? "Listening · on this \(Device.name)"
        }
    }
}

private struct PendingTranscript: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).foregroundStyle(.secondary)
            HStack {
                Button("Discard", role: .destructive) { model.pendingTranscript = nil }
                Spacer()
                Button("Update my list") { Task { await model.submit(text) } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 14))
    }
}

struct PrivacyMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Menu {
            Picker("Processing", selection: $settings.privacyMode) {
                ForEach(PrivacyMode.allCases) { mode in
                    Label(mode.title, systemImage: mode == .onDevice ? Device.symbol : "lock.icloud").tag(mode)
                }
            }
        } label: {
            Image(systemName: settings.privacyMode == .onDevice ? Device.symbol : "lock.icloud")
                .accessibilityLabel("Processing: \(settings.privacyMode.title)")
        }
    }
}

struct LedgerSheet: View {
    let message: Message
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Label("This is exactly what left your \(Device.name) for this update. Names, courses, grades and IDs in brackets were concealed on the device and restored after the answer came back.",
                          systemImage: "lock.shield.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(message.sentPayload ?? "Nothing was sent.")
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.background.secondary, in: .rect(cornerRadius: 12))
                }
                .padding()
            }
            .navigationTitle("What was sent")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Typed fallback for when talking isn't possible.
struct TypeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .padding(.horizontal)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Type everything on your mind…")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 21)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                }
                .navigationTitle("Type Instead")
                .inlineTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Update List") {
                            let t = text
                            dismiss()
                            Task { await model.submit(t) }
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}
