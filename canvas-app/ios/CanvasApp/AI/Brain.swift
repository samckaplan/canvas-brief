import Foundation

/// Turns one transcript into change-engine ops, enforcing the privacy mode.
@MainActor
enum Brain {
    struct Output {
        let opsJSON: String
        /// Exactly what left the phone (already de-identified); nil on device.
        let sentPayload: String?
        let modelLabel: String
    }

    static func run(transcript: String, store: Store, settings: AppSettings) async throws -> Output {
        switch settings.privacyMode {
        case .onDevice:
            if let edit = try localEdit(transcript, store: store) { return edit }
            return try await onDevice(transcript, store: store)
        case .privateCloud:
            do {
                return try await cloud(transcript: transcript, store: store, settings: settings)
            } catch let error as AIError where error.retryable {
                // Every model is rate-limited or down: handle edits locally and list new items here rather than lose them.
                if let edit = try localEdit(transcript, store: store) { return edit }
                guard OnDeviceModel.availabilityMessage == nil else { throw error }
                return try await onDevice(transcript, store: store, note: "The free cloud models are busy, so this \(Device.name) listed")
            }
        }
    }

    // MARK: Local edits (no model)

    private static let commandStart = try! NSRegularExpression(pattern: #"^(?:please )?(mark|move|push|delete|remove|cancel|reschedule|change|set|make|snooze|undo|finish|complete|check off|postpone)\b|\b(?:is|are) (?:done|finished)\b"#, options: .caseInsensitive)
    private static let commandShape = try! NSRegularExpression(pattern: #"^(?:please )?(mark|finish|complete|check off|delete|remove|cancel|move|push|reschedule|postpone|make) (?:the |my )?(.+?)(?: (?:task|one))?(?: (?:as )?(done|finished|complete|to (.+)|high priority|important|urgent))?$"#, options: .caseInsensitive)
    private static let doneShape = try! NSRegularExpression(pattern: #"^(?:the |my )?(.+?)(?: (?:task|one))? (?:is|are) (?:done|finished)$"#, options: .caseInsensitive)

    private static func group(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String? {
        Range(m.range(at: i), in: s).map { String(s[$0]) }
    }

    /// "mark the dentist one done", "move essay to Friday": done, cancel, move and priority edits by fuzzy
    /// title match, without any model. nil when the words are not an edit of an open task (the text is then a new task).
    static func localEdit(_ transcript: String, store: Store) throws -> Output? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters)
        let whole = NSRange(text.startIndex..., in: text)
        guard text.count <= 80, commandStart.firstMatch(in: text, range: whole) != nil else { return nil }
        var verb = "", target = "", tail = "", moveTo: String?
        if let m = doneShape.firstMatch(in: text, range: whole), let t = group(m, 1, in: text) {
            verb = "complete"; target = t
        } else if let m = commandShape.firstMatch(in: text, range: whole), let v = group(m, 1, in: text), let t = group(m, 2, in: text) {
            verb = v.lowercased(); target = t; tail = group(m, 3, in: text)?.lowercased() ?? ""; moveTo = group(m, 4, in: text)
        } else {
            return nil // "set up my laptop", "make dinner": a task, not an edit
        }
        let scored = store.tasks().filter { $0.status == .open }
            .map { ($0, titleSimilarity(a: target, b: $0.title)) }.filter { $0.1 >= 0.5 }.sorted { $0.1 > $1.1 }
        guard let best = scored.first else { return nil } // "cancel my gym membership": no such task, so a new one
        func reply(_ text: String, _ op: [String: Any]?) throws -> Output {
            let data = try JSONSerialization.data(withJSONObject: ["reply": text, "ops": op.map { [$0] } ?? []] as [String: Any])
            return Output(opsJSON: String(decoding: data, as: UTF8.self), sentPayload: nil, modelLabel: "On this \(Device.name)")
        }
        if scored.count > 1, scored[1].1 >= best.1 - 0.05 {
            // An error, not a question: the next utterance would reach the model with no memory of it.
            throw AIError("Two tasks match: \"\(best.0.title)\" and \"\(scored[1].0.title)\". Say the full title, or tap the task.")
        }
        let title = best.0.title, id = best.0.id
        switch verb {
        case "mark", "finish", "complete", "check off":
            // "Finish history essay" is a to-do; only "check off X" or an explicit "done" is an edit.
            guard ["done", "finished", "complete"].contains(tail) || (verb == "check off" && tail.isEmpty) else { return nil }
            return try reply("Marked \"\(title)\" done.", ["op": "complete", "id": id])
        case "delete", "remove", "cancel":
            return try reply("Removed \"\(title)\".", ["op": "cancel", "id": id])
        case "move", "push", "reschedule", "postpone":
            guard let moveTo, let due = QuickAdd.parse(moveTo).due else { return nil }
            return try reply("Moved \"\(title)\" to \(Due.label(due) ?? due).", ["op": "update", "id": id, "due": due])
        case "make" where ["high priority", "important", "urgent"].contains(tail):
            return try reply("Made \"\(title)\" high priority.", ["op": "update", "id": id, "priority": 3])
        default:
            return nil
        }
    }

    // MARK: Cleanup shared by the cloud and on-device paths

    private static let weekday = #"(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?"#
    private static let dateTail = try! NSRegularExpression(
        pattern: #"\s+(?:(?:due|by|on|before|until|for|at)\s+)?(?:today|tonight|tomorrow|this (?:morning|afternoon|evening|week|weekend)|next (?:week|month|"# + weekday + #")|the (?:first|1st)|"# + weekday
            + #"|(?:on )?(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? \d{1,2}(?:st|nd|rd|th)?|\d{1,2}/\d{1,2})(?:\s+(?:at|@)\s+\d{1,2}(?::\d\d)?\s?(?:am|pm)?)?\s*$"#,
        options: .caseInsensitive)
    private static let schoolWord = try! NSRegularExpression(
        pattern: #"\b(homework|hw|exam|midterm|final|quiz|essay|lab|readings?|chapter|problem set|assignment|paper|study|project)\b"#, options: .caseInsensitive)
    private static let subjects = ["math", "calculus", "algebra", "statistics", "history", "chemistry", "biology", "physics", "english", "economics", "psychology", "spanish"]

    /// Date words already in `due` do not belong in a title; school work does not belong in Home.
    static func tidy(_ json: String, store: Store) -> String {
        guard var root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              var ops = root["ops"] as? [[String: Any]] else { return json }
        let courses = courseNames(store: store, limit: 200)
        for i in ops.indices {
            guard ["add", "update"].contains(ops[i]["op"] as? String), var title = ops[i]["title"] as? String else { continue }
            if let due = ops[i]["due"] as? String, !due.isEmpty, due != "none" {
                let r = dateTail.firstMatch(in: title, range: NSRange(title.startIndex..., in: title))
                if let r, let range = Range(r.range, in: title) {
                    let cut = String(title[..<range.lowerBound])
                    if !cut.trimmingCharacters(in: .whitespaces).isEmpty { title = cut; ops[i]["title"] = cut }
                }
            }
            guard ops[i]["op"] as? String == "add" else { continue }
            let list = (ops[i]["list"] as? String) ?? "Inbox"
            let generic = ["inbox", "home", "work", "errands"].contains(list.lowercased())
            // Course names reach the model as [COURSE_n] tokens it cannot read, so it guesses; a subject
            // word in the title ("math", "chem") is better evidence than that guess.
            guard generic || courses.contains(list) else { continue }
            let words = title.lowercased().split { !$0.isLetter }.map { $0 == "calc" ? "math" : $0 == "bio" ? "biology" : String($0) }
            // Whole words only, and only for school work: "check package" is not Chemistry, "state tax" is not Statistics.
            guard schoolWord.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil else { continue }
            let raw = title.lowercased().split { !$0.isLetter }.map(String.init)
            let course = courses.first { c in
                let key = String(c.lowercased().prefix { $0.isLetter })
                return key.count >= 3 && raw.contains(key)
            }
            if let course { ops[i]["list"] = course }
            else if let subject = words.first(where: subjects.contains), generic || !(list.lowercased().hasPrefix(subject.prefix(3))) { ops[i]["list"] = subject.capitalized }
        }
        root["ops"] = ops
        if let heard = root["heard"] as? [Any] {
            if heard.count > ops.count { root["reply"] = ((root["reply"] as? String) ?? "") + " (I may have missed some items)" }
            root["heard"] = nil
        }
        return (try? JSONSerialization.data(withJSONObject: root)).map { String(decoding: $0, as: UTF8.self) } ?? json
    }

    /// Short stretches, one at a time, so each answer fits the on-device context; a stretch that
    /// still overflows is halved and tried again.
    static func onDevice(_ transcript: String, store: Store? = nil, note: String = "Added") async throws -> Output {
        var parts = chunks(transcript, limit: 150) // longer stretches lose items in the middle
        var ops: [[String: Any]] = []
        var seen = Set<String>()
        while !parts.isEmpty {
            let part = parts.removeFirst()
            do {
                for var item in try await OnDeviceModel.items(in: part) {
                    // The model keeps the spoken date words; the date parser turns them into a clean title and due.
                    let parsed = QuickAdd.parse(item["title"] as? String ?? "")
                    guard parsed.title.filter(\.isLetter).count >= 2, seen.insert("\(parsed.title.lowercased())|\(parsed.due ?? "")").inserted else { continue }
                    item["title"] = parsed.title
                    if let due = parsed.due { item["due"] = due }
                    ops.append(item)
                }
            }
            catch where OnDeviceModel.isTooLong(error) {
                let halves = chunks(part, limit: part.count / 2 + 1)
                guard halves.count > 1 else { throw error }
                parts.insert(contentsOf: halves, at: 0)
            }
        }
        let reply = ops.isEmpty ? "I didn't catch anything to add." : "\(note) \(ops.count == 1 ? "one item" : "\(ops.count) items")."
        let data = try JSONSerialization.data(withJSONObject: ["reply": reply, "ops": ops])
        let json = String(decoding: data, as: UTF8.self)
        return Output(opsJSON: store.map { tidy(json, store: $0) } ?? json, sentPayload: nil, modelLabel: "Apple on-device model")
    }

    private static func cloud(transcript: String, store: Store, settings: AppSettings) async throws -> Output {
        let client: OpenRouter
        let destination: String
        switch settings.cloudProvider {
        case .kilo:
            client = OpenRouter(apiKey: "", model: settings.kiloModel, baseURL: OpenRouter.kiloURL,
                                fallbacks: AppSettings.kiloModels.filter { $0 != settings.kiloModel })
            destination = "free models via Kilo Gateway, \(settings.kiloModel) first (free providers may keep what they receive)"
        case .openRouter:
            guard let key = settings.openRouterKey else {
                throw AIError("Add your OpenRouter API key in Settings › AI, or switch to On-device only.")
            }
            client = OpenRouter(apiKey: key, model: settings.modelID)
            destination = "\(settings.modelID) via OpenRouter (zero-data-retention endpoints only)"
        case .ownServer:
            guard let url = URL(string: settings.serverURL), url.host() != nil, !settings.serverModel.isEmpty else {
                throw AIError("Set your server address and pick a model in Settings › AI.")
            }
            client = OpenRouter(apiKey: settings.serverKey ?? "local", model: settings.serverModel, baseURL: url)
            destination = "\(settings.serverModel) on your server at \(url.host() ?? "")"
        }
        // One redactor per request: the same name gets the same token in the
        // transcript, the task list and tool results, so cross-referencing still works.
        let redactor = Redactor()
        let courses = courseEntities(store: store)
        func hide(_ text: String) -> String {
            redactor.redact(text: text, entities: EntityDetector.entities(in: text) + courses)
        }

        // Kilo, free-model-provider and similar gateways: no MCP tools (they may keep what they receive).
        let enabled = settings.cloudProvider == .openRouter ? settings.mcpServers.filter(\.enabled) : []
        let hub = enabled.isEmpty ? nil : await connectedHub(enabled)
        let tools = hub?.toolDefinitions ?? []
        let context = store.contextForModel(maxTasks: 300, today: Prompts.today())
        // The model needs the last few turns, or "BIO 201" is a stranger answering its own question.
        var turns = store.recentMessages(limit: 8).filter { $0.role != .system }
        if let i = turns.lastIndex(where: { $0.role == .user && $0.text == transcript }) { turns.remove(at: i) }
        let history = turns.suffix(6).map { "\($0.role == .user ? "user" : "assistant"): \($0.text.prefix(300))" }.joined(separator: "\n")
        let lists = Set(store.tasks().map(\.list)).subtracting(courseNames(store: store, limit: 200)).sorted()
        // Course names stay redacted (education records): as tokens they would only mislead the model,
        // so it sees the plain lists and the local classifier in tidy() maps school work to real courses.
        let known = lists.isEmpty ? "" : "EXISTING LISTS: " + lists.prefix(20).joined(separator: ", ")
        let user = Prompts.user(context: hide(known.isEmpty ? context : known + "\n" + context),
                                history: history.isEmpty ? "" : "RECENT CONVERSATION (oldest first):\n" + hide(history) + "\n\n",
                                transcript: hide(transcript))

        var ledger = ["To \(destination), after the fixed instructions:", user]
        var messages: [[String: Any]] = [
            ["role": "system", "content": Prompts.system + (tools.isEmpty ? "" : Prompts.tools)],
            ["role": "user", "content": user],
        ]

        for _ in 0..<5 {
            let reply = try await client.complete(messages: messages, tools: tools)
            if let hub, !reply.toolCalls.isEmpty {
                messages.append(reply.raw)
                for call in reply.toolCalls {
                    // Tool calls go to your own MCP servers, so originals are restored for them;
                    // the result is de-identified again before the model sees it.
                    let args = (try? redactor.restoreJson(text: call.arguments)) ?? redactor.restore(text: call.arguments)
                    // LMS records are scrubbed field by field (names, IDs, grades, courses), then as text.
                    let raw = await hub.call(call.name, argumentsJSON: args)
                    let result = String(redactor.redactJson(text: raw, entities: EntityDetector.entities(in: raw) + courses).prefix(15_000))
                    ledger.append("Tool result \(call.name):\n\(result)")
                    messages.append(["role": "tool", "tool_call_id": call.id, "content": result])
                }
                continue
            }
            var content = reply.content ?? ""
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw AIError("The model sent an empty answer, try again.", retryable: true) }
            // A model that answers in prose (chat, a question) is still a reply, not a failure.
            if !content.contains("{") { content = (try? String(decoding: JSONSerialization.data(withJSONObject: ["reply": String(content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)), "ops": [Any]()] as [String: Any]), as: UTF8.self)) ?? content }
            guard let restored = try? redactor.restoreJson(text: content) else {
                throw AIError("The model's answer was garbled, try again.", retryable: true)
            }
            let json = tidy(restored, store: store)
            let hidden = redactor.findings().count
            ledger.insert("\(hidden) identifier\(hidden == 1 ? "" : "s") replaced on this \(Device.name).", at: 1)
            return Output(opsJSON: json, sentPayload: ledger.joined(separator: "\n\n"), modelLabel: reply.model)
        }
        throw AIError("The model kept calling tools without answering. Try again or turn off MCP servers.")
    }

    private static var hubCache: (servers: [MCPServer], at: Date, hub: MCPHub)?

    private static func connectedHub(_ servers: [MCPServer]) async -> MCPHub {
        if let c = hubCache, c.servers == servers, Date.now.timeIntervalSince(c.at) < 300, c.hub.problems.isEmpty { return c.hub }
        let hub = await MCPHub.connect(servers)
        hubCache = (servers, .now, hub)
        return hub
    }

    /// Every course name and code the app knows (school lists and items from
    /// Canvas, Classroom and Moodle), so education records are concealed even
    /// when they don't look like "BIO 201".
    static func courseEntities(store: Store) -> [Entity] {
        var names = Set(courseNames(store: store, limit: 10_000))
        for r in store.references() where ["canvas", "classroom", "moodle"].contains(r.source) {
            for part in r.course.components(separatedBy: CharacterSet(charactersIn: ":–-")) { names.insert(part.trimmingCharacters(in: .whitespaces)) }
        }
        return names.filter { $0.count >= 3 && $0 != "Inbox" }.map { Entity(text: $0, kind: .course) }
    }

    /// School list names and course names from connected apps, most useful first.
    static func courseNames(store: Store, limit: Int) -> [String] {
        var names: [String] = []
        for t in store.tasks() where ListStyle.symbol(t.list) == "graduationcap.fill" { names.append(t.list) }
        for r in store.references() where ["canvas", "classroom", "moodle"].contains(r.source) { names.append(r.course) }
        var seen = Set<String>()
        return Array(names.filter { $0.count >= 3 && $0 != "Inbox" && seen.insert($0).inserted }.prefix(limit))
    }

    /// Splits long monologues for the small on-device context window, at sentences, or at words
    /// when speech came through without punctuation.
    static func chunks(_ text: String, limit: Int = 2_000) -> [String] {
        var out: [String] = []
        var current = ""
        func add(_ piece: String) {
            if current.count + piece.count > limit, !current.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(current)
                current = ""
            }
            current += piece
        }
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence else { return }
            if sentence.count <= limit { add(sentence) } else { sentence.split(separator: " ").forEach { add($0 + " ") } }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(current) }
        return out.isEmpty ? [text] : out
    }
}
