import Foundation

/// Notion database as a task source and destination, using an internal
/// integration token (notion.so/my-integrations) shared with one database.
struct NotionClient {
    let token: String
    let databaseID: String

    private struct Schema {
        var title = "Name"
        var date: String?
        var checkbox: String?
        var status: String?
        var doneOption: String?
        var todoOption: String?
    }

    init?(token: String?, databaseID: String) {
        // Accept a full database URL or a bare id.
        let raw = databaseID.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = raw.split(separator: "/").last.map { String($0.split(separator: "?").first ?? "") } ?? raw
        let hex = id.replacingOccurrences(of: "-", with: "").suffix(32)
        guard let token, !token.isEmpty, hex.count == 32 else { return nil }
        self.token = token
        self.databaseID = String(hex)
    }

    private var headers: [String: String] {
        ["Authorization": "Bearer \(token)", "Notion-Version": "2022-06-28"]
    }

    private static let schemas = TTLCache<Schema>(ttl: 600)

    private func schema() async throws -> Schema {
        if let cached = await Self.schemas.get(databaseID) { return cached }
        let db = try await HTTP.json(URL(string: "https://api.notion.com/v1/databases/\(databaseID)")!, headers: headers) as? [String: Any]
        var s = Schema()
        var dates: [String] = []
        // Dictionary order changes per launch; sort so the same property is used every time.
        for (name, value) in (db?["properties"] as? [String: [String: Any]] ?? [:]).sorted(by: { $0.key < $1.key }) {
            switch value["type"] as? String {
            case "title": s.title = name
            case "date": dates.append(name)
            case "checkbox": s.checkbox = s.checkbox ?? name
            case "status":
                s.status = name
                let options = ((value["status"] as? [String: Any])?["options"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                s.doneOption = options.first { ["done", "complete", "completed"].contains($0.lowercased()) }
                // Re-opening a task goes back to "Not started", or the first option of the To-do group.
                let status = value["status"] as? [String: Any]
                let byID = Dictionary(uniqueKeysWithValues: (status?["options"] as? [[String: Any]] ?? []).compactMap { o in
                    (o["id"] as? String).flatMap { id in (o["name"] as? String).map { (id, $0) } }
                })
                let todoGroup = (status?["groups"] as? [[String: Any]] ?? []).first { ($0["name"] as? String)?.lowercased().replacingOccurrences(of: "-", with: "") == "todo" }
                s.todoOption = options.first { $0.lowercased() == "not started" }
                    ?? (todoGroup?["option_ids"] as? [String])?.compactMap { byID[$0] }.first
            default: break
            }
        }
        s.date = dates.first { $0.lowercased().contains("due") } ?? dates.first { $0.lowercased().contains("date") } ?? dates.first
        await Self.schemas.put(databaseID, s)
        return s
    }

    func databaseTitle() async throws -> String {
        let db = try await HTTP.json(URL(string: "https://api.notion.com/v1/databases/\(databaseID)")!, headers: headers) as? [String: Any]
        let parts = db?["title"] as? [[String: Any]] ?? []
        return parts.compactMap { $0["plain_text"] as? String }.joined().nilIfEmpty ?? "Notion database"
    }

    func openItems() async throws -> [Reference] {
        let s = try await schema()
        // Only open items, soonest first, so a big database doesn't crowd them out.
        var filters: [[String: Any]] = []
        if let box = s.checkbox { filters.append(["property": box, "checkbox": ["equals": false]]) }
        if let status = s.status, let done = s.doneOption { filters.append(["property": status, "status": ["does_not_equal": done]]) }
        var query: [String: Any] = ["page_size": 100]
        if filters.count == 1 { query["filter"] = filters[0] } else if filters.count > 1 { query["filter"] = ["and": filters] }
        if let date = s.date { query["sorts"] = [["property": date, "direction": "ascending"]] }
        var pages: [[String: Any]] = []
        for _ in 0..<5 {
            let result = try await HTTP.json(URL(string: "https://api.notion.com/v1/databases/\(databaseID)/query")!,
                                             method: "POST", headers: headers, body: query) as? [String: Any]
            pages += result?["results"] as? [[String: Any]] ?? []
            guard result?["has_more"] as? Bool == true, let cursor = result?["next_cursor"] as? String else { break }
            query["start_cursor"] = cursor
        }
        return pages.compactMap { page in
            guard let id = page["id"] as? String,
                  let props = page["properties"] as? [String: [String: Any]] else { return nil }
            let title = (props[s.title]?["title"] as? [[String: Any]] ?? []).compactMap { $0["plain_text"] as? String }.joined()
            let due = s.date.flatMap { (props[$0]?["date"] as? [String: Any])?["start"] as? String }
            let checked = s.checkbox.flatMap { props[$0]?["checkbox"] as? Bool } ?? false
            let status = s.status.flatMap { (props[$0]?["status"] as? [String: Any])?["name"] as? String }
            let done = checked || (status != nil && status == s.doneOption)
            return Reference(id: "notion:\(id)", source: "notion", kind: "task",
                             title: title.isEmpty ? "Untitled" : title, course: "Notion",
                             due: due.flatMap { $0.count > 10 ? Due.fromISO8601($0) : $0 },
                             url: page["url"] as? String, points: nil, submitted: done)
        }
    }

    func push(_ task: TaskItem) async throws -> String {
        let s = try await schema()
        let page = try await HTTP.json(URL(string: "https://api.notion.com/v1/pages")!, method: "POST", headers: headers,
                                       body: ["parent": ["database_id": databaseID], "properties": properties(task, s, reopen: true)]) as? [String: Any]
        guard let id = page?["id"] as? String else { throw AIError("Notion did not return a page id.") }
        return "notion:\(id)"
    }

    func update(_ externalID: String, from task: TaskItem) async throws {
        let s = try await schema()
        let id = externalID.dropFirst("notion:".count)
        let url = URL(string: "https://api.notion.com/v1/pages/\(id)")!
        // Only reopen a Done page; an "In progress" one keeps its status.
        var reopen = false
        if task.status != .done, let status = s.status, s.doneOption != nil {
            let page = try await HTTP.json(url, headers: headers) as? [String: Any]
            let current = (((page?["properties"] as? [String: Any])?[status] as? [String: Any])?["status"] as? [String: Any])?["name"] as? String
            reopen = current == s.doneOption
        }
        _ = try await HTTP.json(url, method: "PATCH", headers: headers,
                                body: ["properties": properties(task, s, reopen: reopen)])
    }

    private func properties(_ task: TaskItem, _ s: Schema, reopen: Bool) -> [String: Any] {
        var p: [String: Any] = [s.title: ["title": [["text": ["content": task.title]]]]]
        if let date = s.date {
            // A removed due date has to be sent as null, or Notion keeps the old one.
            if let due = task.due {
                p[date] = ["date": ["start": Due.hasTime(due) ? (Due.date(due).map { ISO8601DateFormatter().string(from: $0) } ?? due) : due]]
            } else {
                p[date] = ["date": NSNull()]
            }
        }
        if let box = s.checkbox { p[box] = ["checkbox": task.status == .done] }
        if let status = s.status, let option = task.status == .done ? s.doneOption : (reopen ? s.todoOption : nil) { p[status] = ["status": ["name": option]] }
        return p
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
