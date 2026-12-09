import Foundation

/// Which redirects a call that carries a gateway credential may follow: the same host only, never down from https to
/// http, and no port change except http's 80 to https's 443. Anything else is refused, and the caller gets the 3xx
/// itself (PAPER-REDIRECTS r5, 3.1).
public enum RedirectRule {
    /// `original`: the task's first request. `current`: the response that redirects. `to`: where it points. A nil
    /// original or current fails closed, and the hop must pass against both, so a second hop can't step back down.
    public static func allows(original: URL?, current: URL?, to: URL) -> Bool {
        guard let original, let current else { return false }
        return step(from: original, to: to) && step(from: current, to: to)
    }

    static func step(from: URL, to: URL) -> Bool {
        guard let a = Side(from), let b = Side(to), !b.hasUserInfo, a.host == b.host else { return false }
        switch (a.scheme, b.scheme) {
        case ("http", "http"), ("https", "https"): return a.port == b.port
        case ("http", "https"): return a.port == 80 && b.port == 443
        default: return false
        }
    }

    private struct Side {
        let scheme: String
        let host: String
        let port: Int
        let hasUserInfo: Bool

        init?(_ url: URL) {
            guard let c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
            switch c.scheme?.lowercased() {
            case "http", "ws": scheme = "http"
            case "https", "wss": scheme = "https"
            default: return nil
            }
            guard let h = c.percentEncodedHost?.lowercased(), !h.isEmpty, !h.hasSuffix(".") else { return nil }
            host = h
            port = c.port ?? (scheme == "http" ? 80 : 443)
            hasUserInfo = c.percentEncodedUser != nil || c.percentEncodedPassword != nil || Self.authorityHasAt(url)
        }

        /// An "@" anywhere before the path: an empty user ("http://@h/") may parse with no user at all.
        static func authorityHasAt(_ url: URL) -> Bool {
            let s = url.absoluteString
            guard let r = s.range(of: "://") else { return false }
            let rest = s[r.upperBound...]
            let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
            return rest[..<end].contains("@")
        }
    }
}

/// The rule as a task delegate: one shared, stateless instance, set on a session or passed per call.
public final class SameHostRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    public static let shared = SameHostRedirects()

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        guard let to = request.url else { return nil }
        return RedirectRule.allows(original: task.originalRequest?.url, current: response.url, to: to) ? request : nil
    }
}
