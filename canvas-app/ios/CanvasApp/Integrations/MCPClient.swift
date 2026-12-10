import Foundation

/// Model Context Protocol client over Streamable HTTP (JSON-RPC 2.0).
/// Works with remote servers such as github.com/boyuchengz/canvas-mcp, or
/// github.com/vishalsachdev/canvas-mcp running in HTTP mode.
final class MCPClient {
    struct Tool {
        let name: String
        let description: String
        let inputSchema: [String: Any]
    }

    let url: URL
    private let token: String?
    private let lock = NSLock()
    private var _sessionID: String?
    private var _nextID = 1
    private var sessionID: String? {
        get { lock.withLock { _sessionID } }
        set { lock.withLock { _sessionID = newValue } }
    }
    private var protocolVersion = "2025-06-18"
    private struct SessionExpired: Error {}
    private(set) var serverName = ""

    init(url: URL, token: String?) {
        self.url = url
        self.token = token
    }

    func connect() async throws {
        let result = try await rpc("initialize", [
            "protocolVersion": protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "canvas-app", "version": "1.0"],
        ])
        if let v = result["protocolVersion"] as? String { protocolVersion = v }
        serverName = (result["serverInfo"] as? [String: Any])?["name"] as? String ?? url.host() ?? "MCP"
        _ = try? await send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    func listTools() async throws -> [Tool] {
        var tools: [Tool] = []
        var cursor: String?
        repeat {
            let result = try await rpc("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            for t in result["tools"] as? [[String: Any]] ?? [] {
                guard let name = t["name"] as? String else { continue }
                tools.append(Tool(name: name, description: t["description"] as? String ?? "",
                                  inputSchema: t["inputSchema"] as? [String: Any] ?? ["type": "object"]))
            }
            cursor = result["nextCursor"] as? String
        } while cursor != nil && tools.count < 500
        return tools
    }

    /// Returns the tool's text content (structured content is serialised).
    func callTool(_ name: String, arguments: [String: Any]) async throws -> String {
        let result = try await rpc("tools/call", ["name": name, "arguments": arguments], timeout: 60)
        var parts: [String] = []
        for item in result["content"] as? [[String: Any]] ?? [] {
            if let text = item["text"] as? String { parts.append(text) }
        }
        if parts.isEmpty, let structured = result["structuredContent"],
           let data = try? JSONSerialization.data(withJSONObject: structured) {
            parts.append(String(decoding: data, as: UTF8.self))
        }
        let text = parts.joined(separator: "\n")
        if result["isError"] as? Bool == true { throw AIError("\(name) failed: \(text)") }
        return text
    }

    // MARK: - Transport

    /// `timeout` is short for the handshake and tool list, so a dead server fails fast.
    private func rpc(_ method: String, _ params: [String: Any], timeout: TimeInterval = 10, retry: Bool = true) async throws -> [String: Any] {
        let id = lock.withLock { () -> Int in _nextID += 1; return _nextID - 1 }
        let messages: [[String: Any]]
        do {
            messages = try await send(["jsonrpc": "2.0", "id": id, "method": method, "params": params], timeout: timeout)
        } catch is SessionExpired where retry {
            // The server forgot our session: start a new one and repeat the call once.
            try await connect()
            return try await rpc(method, params, timeout: timeout, retry: false)
        } catch is SessionExpired {
            throw AIError("The MCP session expired. Try again.")
        }
        guard let reply = messages.first(where: { ($0["id"] as? Int) == id }) else {
            throw AIError("MCP server sent no reply to \(method).")
        }
        if let error = reply["error"] as? [String: Any] {
            throw AIError("MCP \(method): \(error["message"] as? String ?? "error")")
        }
        return reply["result"] as? [String: Any] ?? [:]
    }

    private func send(_ body: [String: Any], timeout: TimeInterval = 10) async throws -> [[String: Any]] {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIError("No response from MCP server.") }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = sid }
        switch http.statusCode {
        case 200..<300: break
        case 404 where sessionID != nil:
            sessionID = nil
            throw SessionExpired()
        case 401, 403: throw AIError("The MCP server refused the token (HTTP \(http.statusCode)).")
        default: throw AIError("MCP server error HTTP \(http.statusCode).")
        }
        if http.statusCode == 202 || data.isEmpty { return [] }

        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if type.contains("text/event-stream") { return Self.parseEvents(data) }
        let json = try JSONSerialization.jsonObject(with: data)
        return (json as? [[String: Any]]) ?? [json as? [String: Any]].compactMap { $0 }
    }

    /// Parses an SSE body into the JSON-RPC messages carried by its events.
    static func parseEvents(_ data: Data) -> [[String: Any]] {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        return text.components(separatedBy: "\n\n").compactMap { event in
            let payload = event.split(separator: "\n")
                .filter { $0.hasPrefix("data:") }
                .map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
            guard !payload.isEmpty, let d = payload.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        }
    }
}

/// All enabled MCP servers, exposed to the cloud model as OpenAI-style tools.
final class MCPHub {
    private var routes: [String: (MCPClient, String)] = [:]
    private(set) var toolDefinitions: [[String: Any]] = []
    private(set) var problems: [String] = []

    /// Read-only looking tools only: the model can look things up, never change them.
    static func isReadOnly(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["get", "list", "search", "find", "read", "fetch", "query", "lookup"].contains { n.hasPrefix($0) }
    }

    /// Servers that failed recently are skipped for a few seconds, so a dead one can't delay every submit.
    private static let failures = NSLock()
    private static var failedAt: [String: Date] = [:]

    static func connect(_ servers: [MCPServer]) async -> MCPHub {
        let hub = MCPHub()
        typealias Loaded = (index: Int, server: MCPServer, client: MCPClient?, tools: [MCPClient.Tool], problem: String?)
        // All servers at once; results are merged in the configured order.
        let loaded = await withTaskGroup(of: Loaded?.self) { group -> [Loaded] in
            for (index, server) in servers.enumerated() where server.enabled {
                guard let url = URL(string: server.url) else { continue }
                // Keyed by server and token, so fixing either makes it retry at once.
                let token = Keychain.string(Keychain.Account.mcpToken(server.id))
                let key = "\(server.id)|\(server.url)|\(token ?? "")"
                if let at = failures.withLock({ failedAt[key] }), Date.now.timeIntervalSince(at) < 30 {
                    group.addTask { (index, server, nil, [], "\(server.name): unreachable a moment ago, skipped for a few seconds") }
                    continue
                }
                group.addTask {
                    let client = MCPClient(url: url, token: token)
                    do {
                        try await client.connect()
                        failures.withLock { failedAt[key] = nil }
                        return (index, server, client, try await client.listTools(), nil)
                    } catch {
                        failures.withLock { failedAt[key] = .now }
                        return (index, server, nil, [], "\(server.name): \(error.localizedDescription)")
                    }
                }
            }
            return await group.reduce(into: []) { if let r = $1 { $0.append(r) } }
        }
        for item in loaded.sorted(by: { $0.index < $1.index }) {
            guard let client = item.client else {
                if let p = item.problem { hub.problems.append(p) }
                continue
            }
            let index = item.index, server = item.server
            for tool in item.tools where isReadOnly(tool.name) {
                guard hub.toolDefinitions.count < 40 else { break }
                let fn = "s\(index)_\(tool.name)".replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
                let name = String(fn.prefix(64))
                hub.routes[name] = (client, tool.name)
                hub.toolDefinitions.append([
                    "type": "function",
                    "function": [
                        "name": name,
                        "description": "[\(server.name)] \(tool.description.prefix(400))",
                        "parameters": tool.inputSchema,
                    ] as [String: Any],
                ])
            }
        }
        return hub
    }

    func call(_ name: String, argumentsJSON: String) async -> String {
        guard let (client, tool) = routes[name] else { return "Unknown tool \(name)." }
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        do { return try await client.callTool(tool, arguments: args) } catch { return "Error: \(error.localizedDescription)" }
    }
}
