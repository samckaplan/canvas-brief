import Foundation

/// OpenAI-compatible chat-completions client. Against OpenRouter every
/// request asks for zero-data-retention endpoints and providers that do not
/// store prompts; against your own server (e.g. github.com/OLLAMA123/free-model-provider)
/// only the minimal body is sent.
struct OpenRouter {
    /// Empty for Kilo's free models, which take no key (a placeholder key is rejected).
    let apiKey: String
    let model: String
    var baseURL = URL(string: "https://openrouter.ai/api/v1")!
    /// Tried in order when the model is rate-limited, missing or down.
    var fallbacks: [String] = []

    static let kiloURL = URL(string: "https://ai-gateway.kilo.ai/api/v1")!

    private var isOpenRouter: Bool { baseURL.host() == "openrouter.ai" }
    private var isKilo: Bool { baseURL.host() == Self.kiloURL.host() }

    struct ToolCall {
        let id: String
        let name: String
        let arguments: String
    }

    struct Reply {
        /// The model that answered.
        let model: String
        let content: String?
        let toolCalls: [ToolCall]
        /// The assistant message as sent back in the next round.
        let raw: [String: Any]
    }

    /// Asks the chosen model, then each fallback. A model that is rate-limited, down or too slow
    /// sits out for a while so later requests go straight to one that answers. On Kilo, when the
    /// whole list is out, other models that are free right now get a turn.
    func complete(messages: [[String: Any]], tools: [[String: Any]] = []) async throws -> Reply {
        var last = AIError("Every model is busy right now. Try again in a minute.", retryable: true)
        var listed: [String] = []
        for m in [model] + fallbacks where !listed.contains(m) { listed.append(m) }
        let start = Date.now // past 75 s the caller falls back to the on-device model instead of waiting out every model
        var ready: [String] = []
        for m in listed where await !ModelBench.shared.isOut(m) { ready.append(m) }
        for candidate in ready.isEmpty ? listed : ready {
            if Date.now.timeIntervalSince(start) > 75 { throw last }
            do { return try await complete(model: candidate, messages: messages, tools: tools) }
            catch let error as AIError where error.retryable {
                last = error
                await ModelBench.shared.bench(candidate, for: error.retryAfter ?? 120)
            }
        }
        if isKilo, tools.isEmpty, let live = try? await Self.kiloFreeModels() {
            var tries = 0
            for candidate in live where !listed.contains(candidate) && tries < 4 {
                guard await !ModelBench.shared.isOut(candidate) else { continue }
                if Date.now.timeIntervalSince(start) > 75 { throw last }
                tries += 1
                do { return try await complete(model: candidate, messages: messages, tools: tools) }
                catch {
                    // Extra models may not fit this app at all (tool-only, no JSON): bench them longer.
                    await ModelBench.shared.bench(candidate, for: (error as? AIError)?.retryAfter ?? 600)
                }
            }
        }
        throw last
    }

    private func complete(model: String, messages: [[String: Any]], tools: [[String: Any]]) async throws -> Reply {
        var body: [String: Any] = ["model": model, "messages": messages]
        if isOpenRouter || isKilo {
            body["temperature"] = 0.3
            if tools.isEmpty { body["response_format"] = ["type": "json_object"] }
            // Free models think for 40-110 s by default and give the same ops in about 5 s without it.
            body["reasoning"] = ["enabled": false]
        }
        if isOpenRouter {
            // Privacy: only zero-data-retention endpoints, never providers that keep or train on data.
            body["provider"] = ["zdr": true, "data_collection": "deny"]
        }
        if !tools.isEmpty { body["tools"] = tools }

        // Without reasoning a free model answers in seconds; one that takes a minute is stuck.
        var request = URLRequest(url: baseURL.appending(path: "chat/completions"), timeoutInterval: isKilo ? 25 : 180)
        request.httpMethod = "POST"
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Canvas App", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await Self.fetch(request, model: model)
        let status = response?.statusCode ?? 0
        if status == 400, body["reasoning"] != nil || body["response_format"] != nil {
            // Some models must reason, or can't do JSON mode: ask again plainly (the prompt still asks for JSON).
            var plain = request
            body["reasoning"] = nil
            body["response_format"] = nil
            plain.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await send(plain, model: model)
        }
        return try read(data: data, response: response, model: model)
    }

    private func send(_ request: URLRequest, model: String) async throws -> Reply {
        let (data, response) = try await Self.fetch(request, model: model)
        return try read(data: data, response: response, model: model)
    }

    /// Network trouble (timeout, dropped connection, offline) is worth handing to the next model
    /// or, past the last one, to the on-device model.
    private static func fetch(_ request: URLRequest, model: String) async throws -> (Data, HTTPURLResponse?) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, response as? HTTPURLResponse)
        } catch let error as URLError {
            let message = error.code == .timedOut ? "\(model) took too long to answer." : error.localizedDescription
            throw AIError(message, retryable: true)
        }
    }

    private func read(data: Data, response: HTTPURLResponse?, model: String) throws -> Reply {
        let status = response?.statusCode ?? 0
        let retryAfter = response?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (json?["error"] as? [String: Any])?["message"] as? String
                ?? String(data: data, encoding: .utf8) ?? "HTTP \(status)"
            throw Self.explain(status: status, message: message, model: model, retryAfter: retryAfter)
        }
        if let err = json?["error"] as? [String: Any] {
            // Gateways report an upstream rate limit inside a 200 response, with the real code in the body.
            throw Self.explain(status: err["code"] as? Int ?? status, message: err["message"] as? String ?? "Unknown error", model: model, retryAfter: retryAfter)
        }
        guard let message = ((json?["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any],
              !(message["content"] as? String ?? "").isEmpty || message["tool_calls"] != nil else {
            throw AIError("\(model) returned an empty answer.", retryable: true)
        }
        let calls = (message["tool_calls"] as? [[String: Any]] ?? []).compactMap { call -> ToolCall? in
            guard let id = call["id"] as? String,
                  let fn = call["function"] as? [String: Any],
                  let name = fn["name"] as? String else { return nil }
            return ToolCall(id: id, name: name, arguments: fn["arguments"] as? String ?? "{}")
        }
        var raw: [String: Any] = ["role": "assistant", "content": message["content"] as? String ?? ""]
        if let tc = message["tool_calls"] { raw["tool_calls"] = tc }
        return Reply(model: model, content: message["content"] as? String, toolCalls: calls, raw: raw)
    }

    private static func explain(status: Int, message: String, model: String, retryAfter: TimeInterval? = nil) -> AIError {
        switch status {
        case 401: AIError("The API key was rejected. Check it in Settings › AI.")
        case 402: AIError("Your OpenRouter account is out of credits.")
        case 404 where message.localizedCaseInsensitiveContains("data policy") || message.localizedCaseInsensitiveContains("endpoints"):
            AIError("\(model) has no zero-retention endpoint right now. Pick another model in Settings › AI & Privacy.")
        case 429: AIError("\(model) is rate-limited right now. Try again in a minute.", retryable: true, retryAfter: retryAfter)
        // A model that is missing, rejects the request or is down: another model may still answer.
        case 400, 404, 408, 500...: AIError(message, retryable: true, retryAfter: retryAfter)
        default: AIError(message)
        }
    }

    /// Model ids served by an OpenAI-compatible server (GET /models).
    static func models(at baseURL: URL, apiKey: String?) async throws -> [String] {
        let json = try await HTTP.json(baseURL.appending(path: "models"), headers: ["Authorization": "Bearer \(apiKey ?? "local")"])
        let rows = (json as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return rows.compactMap { $0["id"] as? String }.sorted()
    }

    /// Kilo Gateway models that are free right now (the same filter as free-model-provider).
    static func kiloFreeModels() async throws -> [String] {
        let json = try await HTTP.json(kiloURL.appending(path: "models"), headers: [:])
        let rows = (json as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return rows.filter { m in
            let id = m["id"] as? String ?? ""
            let pricing = m["pricing"] as? [String: Any] ?? [:]
            let outputs = (m["architecture"] as? [String: Any])?["output_modalities"] as? [String] ?? []
            return m["isFree"] as? Bool == true && m["autoRouting"] as? Bool != true && !id.hasPrefix("kilo-auto/")
                && !id.hasSuffix("/free") && outputs.contains("text")
                && ["prompt", "completion"].allSatisfy { "\(pricing[$0] ?? "")" == "0" }
        }
        .compactMap { $0["id"] as? String }
        .sorted()
    }

    /// Models that currently have at least one zero-data-retention endpoint.
    static func zeroRetentionModels() async throws -> [String] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "https://openrouter.ai/api/v1/endpoints/zdr")!)
        let json = try JSONSerialization.jsonObject(with: data)
        let rows = (json as? [String: Any])?["data"] as? [[String: Any]] ?? json as? [[String: Any]] ?? []
        return Array(Set(rows.compactMap { $0["model_id"] as? String })).sorted()
    }
}

struct AIError: LocalizedError {
    let message: String
    /// Worth asking the next model instead (rate limit, missing model, server error).
    var retryable = false
    /// Seconds the provider asked us to wait (Retry-After).
    var retryAfter: TimeInterval?
    init(_ message: String, retryable: Bool = false, retryAfter: TimeInterval? = nil) {
        self.message = message
        self.retryable = retryable
        self.retryAfter = retryAfter
    }
    var errorDescription: String? { message }
}

/// Models that just failed, and when they may be asked again. Shared by every request this run.
actor ModelBench {
    static let shared = ModelBench()
    private var until: [String: Date] = [:]

    func isOut(_ model: String) -> Bool { (until[model] ?? .distantPast) > .now }

    func bench(_ model: String, for seconds: TimeInterval) {
        until[model] = .now.addingTimeInterval(min(max(seconds, 30), 3600))
    }
}
