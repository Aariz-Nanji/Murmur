import Foundation

/// Reads the URL the server's OAuth callback redirects to: `murmur://google/done?session=…&result=…`.
///
/// **A convenience, not an authority.** The URL arrives from a browser, and anything on the device
/// could open a `murmur://` URL, so the apps always follow it with `GET /api/google/sessions/:id`
/// and act on that authenticated answer. What this does is make sure only our own return URL is
/// recognised at all, and that the session id it hands back is a uuid, which is safe to put in a
/// request path.
public enum GoogleCallback {

    /// The scheme the server redirects to, and what a web auth session should listen for.
    public static let scheme = "murmur"

    public enum Result: Equatable, Sendable {
        case ok
        case cancelled
        /// The code, when the server gave one. An unrecognised code is `.unknownValue`.
        case error(ExportErrorCode?)
    }

    /// The session id (lowercased) and the result, or nil for any URL that is not exactly
    /// `murmur://google/done` with a uuid session and a known result.
    public static func parse(_ url: URL) -> (sessionId: String, result: Result)? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == "google",
              components.path == "/done"
        else { return nil }

        let query = components.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }

        guard let rawSession = value("session"), let uuid = UUID(uuidString: rawSession) else {
            return nil
        }

        let result: Result
        switch value("result") {
        case "ok": result = .ok
        case "cancelled": result = .cancelled
        case "error":
            result = .error(value("code").map { ExportErrorCode(rawValue: $0) ?? .unknownValue })
        default: return nil
        }
        return (uuid.uuidString.lowercased(), result)
    }
}
