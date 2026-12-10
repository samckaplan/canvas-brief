import Foundation
import SwiftUI
import Observation

enum PrivacyMode: String, Codable, CaseIterable, Identifiable {
    /// Apple's on-device model. Nothing leaves the phone.
    case onDevice
    /// OpenRouter, zero-data-retention endpoints only, identifiers removed on device first.
    case privateCloud

    var id: String { rawValue }
    var title: String {
        switch self {
        case .onDevice: "On-device only"
        case .privateCloud: "Private cloud"
        }
    }
    var summary: String {
        switch self {
        case .onDevice: "Apple Intelligence runs on this \(Device.name). Nothing is sent anywhere."
        case .privateCloud: "Names, courses, grades, student IDs and contact details are replaced on this \(Device.name) before any model sees them."
        }
    }
}

/// Where cloud requests go in Private cloud mode.
enum CloudProvider: String, Codable, CaseIterable, Identifiable {
    /// Kilo Gateway's free models: no account, no key, no cost.
    case kilo
    case openRouter
    /// Any OpenAI-compatible server you run, such as free-model-provider on your Mac.
    case ownServer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .kilo: "Kilo (free)"
        case .openRouter: "OpenRouter"
        case .ownServer: "Your server"
        }
    }
}

/// Apps that new spoken tasks are copied into.
enum PushTarget: String, Codable, CaseIterable, Identifiable {
    case reminders, googleTasks, notion
    var id: String { rawValue }
    var title: String {
        switch self {
        case .reminders: "Apple Reminders"
        case .googleTasks: "Google Tasks"
        case .notion: "Notion"
        }
    }
}

struct MCPServer: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var enabled = true
}

/// App-wide tint. Lists keep their own colours.
enum Accent: String, Codable, CaseIterable, Identifiable {
    case blue, indigo, purple, pink, red, orange, green, teal, graphite
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .teal: .teal
        case .graphite: .gray
        }
    }
}

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The daily rings and the evening streak reminder.
struct Goals: Codable, Equatable {
    var tasks = 3
    var minutes = 30
    var streakReminder = false
}

/// Non-secret preferences. Secrets (API keys, tokens) are in `Keychain`.
@Observable
final class AppSettings {
    /// A Mac is already behind its login, and asking for the password at every launch and wake made
    /// the app feel broken; the vault stays encrypted either way. Phones lock by default.
    #if os(macOS)
    static let lockByDefault = false
    #else
    static let lockByDefault = true
    #endif

    private struct Stored: Codable {
        var privacyMode: PrivacyMode = .privateCloud
        var modelID: String = AppSettings.defaultModel
        var canvasBaseURL: String = ""
        var mcpServers: [MCPServer] = []
        var lockEnabled: Bool = AppSettings.lockByDefault
        var processOnStop: Bool = true
        var useReminders: Bool = false
        var useCalendar: Bool = false
        var notionDatabase: String = ""
        var googleClientID: String = ""
        var pushTargets: Set<PushTarget> = []
        var cloudProvider: CloudProvider = .kilo
        var serverURL: String = "http://127.0.0.1:8787/v1"
        var serverModel: String = ""
        var kiloModel: String = AppSettings.kiloModels[0]
        var talkBack: Bool = true
        var moodleSite: String = ""
        var useClassroom: Bool = true
        var dueReminders: Bool = false
        var morningSummary: Bool = false
        var accent: Accent = .blue
        var appearance: Appearance = .system
        var goals = Goals()
    }

    static let defaultModel = "anthropic/claude-haiku-5.5"
    /// Free Kilo models that follow the JSON format well, fastest first; the rest are fallbacks when one is rate-limited.
    static let kiloModels = ["nvidia/nemotron-3.5-super-vl:free", "baidu/ernie-5.5-flash-preview:free", "nvidia/nemotron-3.5-lightning:free"]
    static let suggestedModels = [
        "anthropic/claude-haiku-5.5",
        "anthropic/claude-sonnet-5.5",
        "google/gemini-3.8-flash",
        "openai/gpt-5-mini",
    ]

    private static let defaultsKey = "settings.v1"

    var privacyMode: PrivacyMode { didSet { save() } }
    var modelID: String { didSet { save() } }
    var canvasBaseURL: String { didSet { save() } }
    var mcpServers: [MCPServer] { didSet { save() } }
    var lockEnabled: Bool { didSet { save() } }
    var processOnStop: Bool { didSet { save() } }
    var useReminders: Bool { didSet { save() } }
    var useCalendar: Bool { didSet { save() } }
    var notionDatabase: String { didSet { save() } }
    var googleClientID: String { didSet { save() } }
    var pushTargets: Set<PushTarget> { didSet { save() } }
    var cloudProvider: CloudProvider { didSet { save() } }
    var serverURL: String { didSet { save() } }
    var serverModel: String { didSet { save() } }
    var kiloModel: String { didSet { save() } }
    /// Speak replies to spoken updates aloud, with an on-device voice.
    var talkBack: Bool { didSet { save() } }
    var moodleSite: String { didSet { save() } }
    var useClassroom: Bool { didSet { save() } }
    var dueReminders: Bool { didSet { save() } }
    var morningSummary: Bool { didSet { save() } }
    var accent: Accent { didSet { save() } }
    var appearance: Appearance { didSet { save() } }
    var goals: Goals { didSet { save() } }

    init() {
        let s = Self.load()
        privacyMode = s.privacyMode
        modelID = s.modelID
        canvasBaseURL = s.canvasBaseURL
        mcpServers = s.mcpServers
        lockEnabled = s.lockEnabled
        processOnStop = s.processOnStop
        useReminders = s.useReminders
        useCalendar = s.useCalendar
        notionDatabase = s.notionDatabase
        googleClientID = s.googleClientID
        pushTargets = s.pushTargets
        cloudProvider = s.cloudProvider
        serverURL = s.serverURL
        serverModel = s.serverModel
        kiloModel = s.kiloModel
        talkBack = s.talkBack
        moodleSite = s.moodleSite
        useClassroom = s.useClassroom
        dueReminders = s.dueReminders
        morningSummary = s.morningSummary
        accent = s.accent
        appearance = s.appearance
        goals = s.goals
    }

    /// Back to first-launch defaults (used by Erase All Data).
    func reset() {
        let s = Stored()
        privacyMode = s.privacyMode
        modelID = s.modelID
        canvasBaseURL = s.canvasBaseURL
        mcpServers = s.mcpServers
        lockEnabled = s.lockEnabled
        processOnStop = s.processOnStop
        useReminders = s.useReminders
        useCalendar = s.useCalendar
        notionDatabase = s.notionDatabase
        googleClientID = s.googleClientID
        pushTargets = s.pushTargets
        cloudProvider = s.cloudProvider
        serverURL = s.serverURL
        serverModel = s.serverModel
        kiloModel = s.kiloModel
        talkBack = s.talkBack
        moodleSite = s.moodleSite
        useClassroom = s.useClassroom
        dueReminders = s.dueReminders
        morningSummary = s.morningSummary
        accent = s.accent
        appearance = s.appearance
        goals = s.goals
    }

    /// Saved settings over the defaults, so a setting added in a later version doesn't reset the rest.
    private static func load() -> Stored {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Stored())) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: defaults.merging(saved) { _, new in new })
        else { return Stored() }
        return (try? JSONDecoder().decode(Stored.self, from: merged)) ?? Stored()
    }

    private func save() {
        let s = Stored(privacyMode: privacyMode, modelID: modelID, canvasBaseURL: canvasBaseURL,
                       mcpServers: mcpServers, lockEnabled: lockEnabled, processOnStop: processOnStop,
                       useReminders: useReminders, useCalendar: useCalendar, notionDatabase: notionDatabase,
                       googleClientID: googleClientID, pushTargets: pushTargets, cloudProvider: cloudProvider,
                       serverURL: serverURL, serverModel: serverModel, kiloModel: kiloModel, talkBack: talkBack,
                       moodleSite: moodleSite, useClassroom: useClassroom,
                       dueReminders: dueReminders, morningSummary: morningSummary,
                       accent: accent, appearance: appearance, goals: goals)
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.defaultsKey)
    }

    var openRouterKey: String? {
        get { Keychain.string(Keychain.Account.openRouterKey) }
        set { Keychain.setString(newValue, Keychain.Account.openRouterKey) }
    }

    var canvasToken: String? {
        get { Keychain.string(Keychain.Account.canvasToken) }
        set { Keychain.setString(newValue, Keychain.Account.canvasToken) }
    }

    var notionToken: String? {
        get { Keychain.string(Keychain.Account.notionToken) }
        set { Keychain.setString(newValue, Keychain.Account.notionToken) }
    }

    var serverKey: String? {
        get { Keychain.string(Keychain.Account.serverKey) }
        set { Keychain.setString(newValue, Keychain.Account.serverKey) }
    }

    /// The model label shown in the UI for the active provider.
    var activeModel: String {
        switch (privacyMode, cloudProvider) {
        case (.onDevice, _): "Apple on-device"
        case (_, .kilo): kiloModel
        case (_, .openRouter): modelID
        case (_, .ownServer): serverModel.isEmpty ? "No model picked" : serverModel
        }
    }

    var canvas: CanvasLMS? { CanvasLMS(baseURL: canvasBaseURL, token: canvasToken) }
    var notion: NotionClient? { NotionClient(token: notionToken, databaseID: notionDatabase) }
    var google: Google? { Google(clientID: googleClientID) }

    var moodleToken: String? {
        get { Keychain.string(Keychain.Account.moodleToken) }
        set { Keychain.setString(newValue, Keychain.Account.moodleToken) }
    }

    var moodle: Moodle? { Moodle(site: moodleSite, token: moodleToken) }
    var classroom: GoogleClassroom? {
        guard useClassroom, Google.isConnected, let google else { return nil }
        return GoogleClassroom(google: google)
    }

    /// Every connected learning platform; the app works with none of them.
    var schoolSources: [any SchoolSource] {
        var out: [any SchoolSource] = []
        if let canvas { out.append(canvas) }
        if let classroom { out.append(classroom) }
        if let moodle { out.append(moodle) }
        return out
    }
}
