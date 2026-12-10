import Foundation

/// Small JSON-over-HTTP helper shared by the integrations.
enum HTTP {
    static func json(_ url: URL, method: String = "GET", headers: [String: String] = [:],
                     body: Any? = nil, form: [String: String]? = nil) async throws -> Any {
        try await send(url, method: method, headers: headers, body: body, form: form).json
    }

    /// GET every page of a list API that paginates with `Link: <…>; rel="next"` (Canvas does).
    static func jsonPages(_ url: URL, headers: [String: String] = [:], maxPages: Int = 10) async throws -> [Any] {
        var items: [Any] = []
        var next: URL? = url
        for _ in 0..<maxPages {
            guard let page = next else { break }
            let (json, response) = try await send(page, method: "GET", headers: headers, body: nil, form: nil)
            items += json as? [Any] ?? []
            next = nextLink(response.value(forHTTPHeaderField: "Link"))
        }
        return items
    }

    static func nextLink(_ header: String?) -> URL? {
        header?.split(separator: ",").first { $0.contains("rel=\"next\"") }
            .flatMap { $0.split(separator: ";").first }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " <>")) }
            .flatMap(URL.init(string:))
    }

    private static func send(_ url: URL, method: String, headers: [String: String],
                             body: Any?, form: [String: String]?) async throws -> (json: Any, response: HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = method
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var c = URLComponents()
            c.queryItems = form.map { URLQueryItem(name: $0, value: $1) }
            request.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        }
        let (data, urlResponse) = try await URLSession.shared.data(for: request)
        guard let response = urlResponse as? HTTPURLResponse else { throw AIError("No response from \(url.host() ?? "server").") }
        let status = response.statusCode
        let json = data.isEmpty ? [String: Any]() : (try? JSONSerialization.jsonObject(with: data)) ?? [String: Any]()
        guard (200..<300).contains(status) else {
            let dict = json as? [String: Any]
            let message = (dict?["message"] as? String)
                ?? ((dict?["error"] as? [String: Any])?["message"] as? String)
                ?? (dict?["error_description"] as? String)
                ?? (dict?["errors"] as? [[String: Any]])?.first?["message"] as? String
                ?? "HTTP \(status)"
            throw AIError(status == 401 ? "Not authorised (\(message)). Reconnect in Sources." : message)
        }
        return (json, response)
    }
}

/// Due dates are stored as local ISO strings: "2026-12-05" or "2026-12-05T23:59".
enum Due {
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    static func string(_ date: Date, hasTime: Bool) -> String {
        (hasTime ? timeFormat : dayFormat).string(from: date)
    }

    /// Parsed once per string and time zone: lists sort, group and label by due date on every
    /// redraw, and DateFormatter parsing was the biggest cost of switching to Tasks.
    private static let parsed = NSCache<NSString, NSDate>()

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let key = "\(TimeZone.current.identifier)|\(s)" as NSString
        if let hit = parsed.object(forKey: key) { return hit as Date }
        guard let d = timeFormat.date(from: String(s.prefix(16))) ?? dayFormat.date(from: String(s.prefix(10))) else { return nil }
        parsed.setObject(d as NSDate, forKey: key)
        return d
    }

    static func hasTime(_ s: String?) -> Bool { (s?.count ?? 0) >= 16 }

    /// RFC 3339 from web APIs (UTC) to a local due string.
    static func fromISO8601(_ s: String?) -> String? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let d = f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        return d.map { string($0, hasTime: true) }
    }

    /// "Today, 11:59 PM", "Tomorrow", "Fri", "Dec 9".
    static func label(_ s: String?) -> String? {
        guard let date = date(s) else { return nil }
        let cal = Calendar.current
        let time = hasTime(s) ? date.formatted(date: .omitted, time: .shortened) : nil
        let day: String
        if cal.isDateInToday(date) { day = "Today" }
        else if cal.isDateInTomorrow(date) { day = "Tomorrow" }
        else if cal.isDateInYesterday(date) { day = "Yesterday" }
        else if let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: date).day, (2..<7).contains(days) {
            day = date.formatted(.dateTime.weekday(.wide))
        } else {
            day = date.formatted(.dateTime.month(.abbreviated).day())
        }
        return [day, time].compactMap { $0 }.joined(separator: ", ")
    }

    static func isOverdue(_ s: String?) -> Bool {
        guard let d = date(s) else { return false }
        return hasTime(s) ? d < .now : d < Calendar.current.startOfDay(for: .now)
    }

    static func isToday(_ s: String?) -> Bool {
        guard let d = date(s) else { return false }
        return Calendar.current.isDateInToday(d)
    }
}
