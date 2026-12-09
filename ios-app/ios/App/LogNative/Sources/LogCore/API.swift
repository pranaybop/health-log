import Foundation

public enum LogError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden
    case server(String)
    /// Transient server error (5xx or 429): safe to retry later instead of dropping queued writes.
    case transientServer(String)
    case network(String)
    case decoding(String)

    public var message: String {
        switch self {
        case .unauthorized: return "Sign in again."
        case .forbidden: return "Access denied."
        case .server(let m), .transientServer(let m): return m
        case .network(let m): return m
        case .decoding(let m): return "Couldn’t read the log: \(m)"
        }
    }
}

/// The two Edge Functions. Auth is a signed-in session (Authorization: Bearer) or the owner's
/// passcode (x-log-passcode); nothing else is sent. Writes are the log-write actions documented
/// in the root README (insert-only rules apply).
public enum LogAPI {
    public static let dashboardURL = URL(string: "https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/log-dashboard")!
    public static let writeURL = URL(string: "https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/log-write")!
    public static let officeURL = URL(string: "https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/office-report")!

    static var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    public enum DashboardFetch: Sendable {
        case updated(Dashboard, Data, etag: String?)
        case notModified
    }

    /// The dashboard payload, and its raw JSON (kept as the on-device cache).
    public static func fetchDashboard(passcode: String) async throws -> (Dashboard, Data) {
        try await fetchDashboard(.passcode(passcode))
    }

    public static func fetchDashboard(_ credential: LogCredential) async throws -> (Dashboard, Data) {
        switch try await fetchDashboard(credential, ifNoneMatch: nil) {
        case .updated(let d, let data, _): return (d, data)
        case .notModified: throw LogError.server("Unexpected 304 without If-None-Match.")
        }
    }

    public static func fetchDashboard(_ credential: LogCredential, ifNoneMatch: String?) async throws -> DashboardFetch {
        let result: (Data?, String?) = try await withRetry(credential) { cred in
            var req = URLRequest(url: dashboardURL)
            authorize(&req, cred)
            if let ifNoneMatch, !ifNoneMatch.isEmpty {
                req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
            }
            let (data, response) = try await send(req)
            if let http = response as? HTTPURLResponse, http.statusCode == 304 {
                return (nil, http.value(forHTTPHeaderField: "ETag"))
            }
            try check(response, data)
            let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
            return (data, etag)
        }
        guard let data = result.0 else { return .notModified }
        do { return .updated(try Dashboard.decode(data), data, etag: result.1) }
        catch { throw LogError.decoding(String(describing: error)) }
    }

    /// The owner's office visits (read-only). Anyone else gets 401/403, which the store treats as
    /// "no office card". 403 is non-retryable (never calls `forceRefresh()`).
    public static func fetchOfficeReport(_ credential: LogCredential) async throws -> OfficeReport {
        let data = try await withRetry(credential) { cred in
            var req = URLRequest(url: officeURL)
            authorize(&req, cred)
            let (data, response) = try await send(req)
            if let http = response as? HTTPURLResponse, http.statusCode == 403 {
                throw LogError.forbidden
            }
            try check(response, data)
            return data
        }
        do { return try OfficeReport.decode(data) }
        catch { throw LogError.decoding(String(describing: error)) }
    }

    static func authorize(_ req: inout URLRequest, _ credential: LogCredential) {
        switch credential {
        case .session(let token): req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .passcode(let code): req.setValue(code, forHTTPHeaderField: "x-log-passcode")
        }
    }

    /// A session that comes back 401 gets one refresh and one more try.
    private static func withRetry<T>(_ credential: LogCredential, _ run: (LogCredential) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do { return try await run(credential) }
        catch LogError.unauthorized {
            try Task.checkCancellation()
            guard case .session = credential, let fresh = await LogCredentials.shared.forceRefresh() else { throw LogError.unauthorized }
            try Task.checkCancellation()
            return try await run(fresh)
        }
    }

    /// PUT bytes to a signed Storage URL. The URL already carries its own token.
    public static func putSigned(_ url: URL, body: Data, contentType: String) async throws {
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.timeoutInterval = 60
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        req.setValue("max-age=3600", forHTTPHeaderField: "cache-control")
        req.httpBody = body
        let (data, response) = try await send(req)
        guard let http = response as? HTTPURLResponse else { throw LogError.network("No response.") }
        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            let snippet = bodyText.count > 180 ? String(bodyText.prefix(180)) : bodyText
            throw LogError.server(snippet.isEmpty ? "The photo upload returned \(http.statusCode)." : snippet)
        }
    }

    /// POST {action, payload} to log-write. Returns the response JSON (counts, ok, etc.).
    @discardableResult
    public static func write(_ action: String, payload: [String: Any], credential: LogCredential) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["action": action, "payload": payload])
        let data = try await withRetry(credential) { cred in
            var req = URLRequest(url: writeURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authorize(&req, cred)
            req.httpBody = body
            let (data, response) = try await send(req)
            try check(response, data)
            return data
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static let healthMealsURL = URL(string: "https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/health-meals")!

    /// Merge visible Apple Health meals. PATCH requires a server that supports non-destructive sync.
    @discardableResult
    public static func syncHealthMeals(_ payload: [String: Any], credential: LogCredential) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await withRetry(credential) { cred in
            var req = URLRequest(url: healthMealsURL)
            req.httpMethod = "PATCH"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authorize(&req, cred)
            req.httpBody = body
            let (data, response) = try await send(req)
            try check(response, data)
            return data
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        do { return try await session.data(for: req) }
        catch where Task.isCancelled { throw CancellationError() }
        catch { throw LogError.network("Couldn’t reach the log. Check your connection.") }
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw LogError.network("No response.") }
        if http.statusCode == 401 { throw LogError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let msg = (body?["error"] as? String) ?? "The log returned \(http.statusCode)."
            if http.statusCode >= 500 || http.statusCode == 429 {
                throw LogError.transientServer(msg)
            }
            throw LogError.server(msg)
        }
    }
}
