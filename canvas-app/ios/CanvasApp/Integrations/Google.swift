import CryptoKit
import Foundation

/// One Google sign-in (OAuth 2.0 + PKCE) for Google Tasks and Google
/// Classroom. Uses your own iOS OAuth client id, so no third-party server
/// ever sees the token.
struct Google {
    let clientID: String

    static let scopes = [
        "https://www.googleapis.com/auth/tasks",
        "https://www.googleapis.com/auth/classroom.courses.readonly",
        "https://www.googleapis.com/auth/classroom.coursework.me.readonly",
        "https://www.googleapis.com/auth/classroom.announcements.readonly",
    ].joined(separator: " ")
    private static let refreshAccount = "google-refresh-token"

    /// Access tokens live in memory only, until shortly before they expire.
    private static var cached: (token: String, expires: Date)?

    init?(clientID: String) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        self.clientID = id
    }

    /// "com.googleusercontent.apps.<id>" — Google's redirect scheme for iOS clients.
    var callbackScheme: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    private var redirectURI: String { "\(callbackScheme):/oauth2redirect" }

    static var isConnected: Bool { Keychain.string(refreshAccount) != nil }
    static func disconnect() {
        Keychain.setString(nil, refreshAccount)
        cached = nil
    }

    struct Authorization {
        let url: URL
        let verifier: String
    }

    func authorization() -> Authorization {
        let verifier = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            // Without these Google only returns a refresh token on the very first consent.
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return Authorization(url: c.url!, verifier: verifier)
    }

    /// Finish sign-in with the callback URL from the web authentication session.
    func complete(callback: URL, verifier: String) async throws {
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw AIError("Google sign-in was cancelled.")
        }
        let token = try await HTTP.json(URL(string: "https://oauth2.googleapis.com/token")!, method: "POST", form: [
            "code": code, "client_id": clientID, "redirect_uri": redirectURI,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ]) as? [String: Any]
        guard let refresh = token?["refresh_token"] as? String else { throw AIError("Google did not return a refresh token.") }
        Keychain.setString(refresh, Self.refreshAccount)
        Self.cached = nil
    }

    func accessToken() async throws -> String {
        if let c = Self.cached, c.expires > .now { return c.token }
        guard let refresh = Keychain.string(Self.refreshAccount) else { throw AIError("Google is not connected.") }
        let token = try await HTTP.json(URL(string: "https://oauth2.googleapis.com/token")!, method: "POST", form: [
            "client_id": clientID, "refresh_token": refresh, "grant_type": "refresh_token",
        ]) as? [String: Any]
        guard let access = token?["access_token"] as? String else { throw AIError("Google sign-in expired. Reconnect in Sources.") }
        let ttl = (token?["expires_in"] as? Double ?? 3_600) - 120
        Self.cached = (access, Date.now.addingTimeInterval(ttl))
        return access
    }

    func get(_ url: String) async throws -> [String: Any] {
        try await HTTP.json(URL(string: url)!, headers: ["Authorization": "Bearer \(try await accessToken())"]) as? [String: Any] ?? [:]
    }

    // MARK: Google Tasks

    func openTasks() async throws -> [Reference] {
        let base = "https://tasks.googleapis.com/tasks/v1"
        let lists = try await get("\(base)/users/@me/lists?maxResults=50")["items"] as? [[String: Any]] ?? []
        var refs: [Reference] = []
        for list in lists {
            guard let listID = list["id"] as? String else { continue }
            let items = try await get("\(base)/lists/\(listID)/tasks?showCompleted=false&maxResults=100")["items"] as? [[String: Any]] ?? []
            for t in items {
                guard let id = t["id"] as? String, let title = t["title"] as? String, !title.isEmpty else { continue }
                refs.append(Reference(id: "gtasks:\(listID)/\(id)", source: "google tasks", kind: "task", title: title,
                                      course: list["title"] as? String ?? "Google Tasks",
                                      due: (t["due"] as? String).map { String($0.prefix(10)) },
                                      url: t["webViewLink"] as? String, points: nil, submitted: false))
            }
        }
        return refs
    }

    func push(_ task: TaskItem) async throws -> String {
        let headers = ["Authorization": "Bearer \(try await accessToken())"]
        let created = try await HTTP.json(URL(string: "https://tasks.googleapis.com/tasks/v1/lists/@default/tasks")!,
                                          method: "POST", headers: headers, body: body(task)) as? [String: Any]
        guard let id = created?["id"] as? String else { throw AIError("Google Tasks did not return an id.") }
        return "gtasks:@default/\(id)"
    }

    func update(_ externalID: String, from task: TaskItem) async throws {
        let parts = externalID.dropFirst("gtasks:".count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return }
        let headers = ["Authorization": "Bearer \(try await accessToken())"]
        _ = try await HTTP.json(URL(string: "https://tasks.googleapis.com/tasks/v1/lists/\(parts[0])/tasks/\(parts[1])")!,
                                method: "PATCH", headers: headers, body: body(task))
    }

    private func body(_ task: TaskItem) -> [String: Any] {
        var b: [String: Any] = ["title": task.title, "notes": task.notes,
                                "status": task.status == .done ? "completed" : "needsAction"]
        // Google Tasks stores dates only (time is ignored by the API).
        if let due = task.due { b["due"] = "\(due.prefix(10))T00:00:00.000Z" }
        return b
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
