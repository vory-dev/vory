import Foundation
import Testing
@testable import VoryCore

/// The redirect rule's table, and the words for each refusal, on URLs and responses built by hand: nothing connects
/// (PAPER-REDIRECTS r5, 2.6). Green only: it uses the fix's types.
@Suite struct RedirectRuleTests {
    static let copy2 = "Your gateway redirected to an unencrypted (http) address, so Vory stopped to keep your sign-in private."
    static let copy3 = "Your gateway's sign-in redirected to a different address, so Vory stopped. Check the gateway's address and any proxy in front of it."
    static let accessWords = "Cloudflare Access asked for a sign-in in a browser, which Vory can't do. Check the tunnel's Access settings, or add an Access service token to this gateway in Vory."

    struct Row: Sendable, CustomTestStringConvertible {
        let original: String?
        let current: String?
        let to: String
        /// A relative `to` is resolved against this.
        let base: String?
        let allowed: Bool
        var testDescription: String { "\(original ?? "nil") | \(current ?? "nil") -> \(to)\(base.map { " from \($0)" } ?? "")" }

        /// One hop: the same URL as original and current.
        static func hop(_ from: String, _ to: String, _ allowed: Bool, base: String? = nil) -> Row {
            Row(original: from, current: from, to: to, base: base, allowed: allowed)
        }
    }

    static let rows: [Row] = [
        // Hosts and paths
        .hop("http://h/a", "http://h/b", true),
        .hop("http://h/a", "http://h/a/", true),
        .hop("http://h/a", "/login", true, base: "http://h/a"),
        .hop("http://h/a", "http://other/a", false),
        .hop("http://localhost:9/a", "http://127.0.0.1:9/a", false),
        .hop("http://H/a", "http://h/b", true),
        // Schemes and ports
        .hop("http://h/", "https://h/", true),
        .hop("http://h:80/", "https://h:443/", true),
        .hop("http://h/", "http://h:80/", true),
        .hop("https://h/", "https://h:443/", true),
        .hop("http://h:9119/", "https://h:8443/", false),
        .hop("http://h:9119/", "https://h/", false),
        .hop("http://h/", "https://h:8443/", false),
        .hop("http://h:9119/", "http://h:9120/", false),
        .hop("https://h/", "http://h/", false),
        .hop("ws://h/", "wss://h/", true),
        .hop("wss://h/", "ws://h/", false),
        .hop("ws://h:9119/api/ws", "http://h:9119/x", true),
        // Only http and https, after ws and wss are mapped
        .hop("http://h/", "ftp://h/", false),
        .hop("http://h/", "file:///x", false),
        .hop("http://h/", "data:text/plain,x", false),
        .hop("http://h/", "vory://h/", false),
        // Userinfo (an empty "@": anEmptyUserIsRefused)
        .hop("http://h/", "http://u:p@h/x", false),
        .hop("http://h/", "http://u@h/x", false),
        // A trailing dot is compared as written
        .hop("http://h./", "http://h/", false),
        .hop("http://h/", "http://h./", false),
        .hop("http://h./", "http://h./", true),
        .hop("http://h./a", "/login", true, base: "http://h./a"),
        // IPv6
        .hop("http://[::1]:9/a", "http://[::1]:9/b", true),
        .hop("http://[::1]:9/", "http://127.0.0.1:9/", false),
        .hop("http://[::1]:9/", "http://[0:0:0:0:0:0:0:1]:9/", false),
        // IDN: the same punycode host on both sides (the Unicode form: aUnicodeHostAndItsPunycode)
        .hop("http://xn--mller-kva.test/a", "http://xn--mller-kva.test/b", true),
        // The chain
        Row(original: "http://h/", current: "https://h/", to: "http://h/", base: nil, allowed: false),
        Row(original: nil, current: "http://h/", to: "http://h/b", base: nil, allowed: false),
        Row(original: "http://h/", current: nil, to: "https://h/", base: nil, allowed: false),
        Row(original: "http://h/", current: "http://h/", to: "https://h/", base: nil, allowed: true),
    ]

    @Test(arguments: rows) func rule(_ row: Row) throws {
        let to: URL? = if let base = row.base { URL(string: row.to, relativeTo: URL(string: base)) } else { URL(string: row.to) }
        let target = try #require(to, "the test's own URL didn't parse: \(row.to)")
        let allowed = RedirectRule.allows(original: row.original.flatMap { URL(string: $0) },
                                          current: row.current.flatMap { URL(string: $0) }, to: target)
        #expect(allowed == row.allowed)
    }

    @Test func anEmptyUserIsRefused() {
        guard let to = URL(string: "http://@h/x") else {
            Issue.record("REDIRECT_RULE empty-at: Foundation makes no URL of it, so nothing can point there (NOT TESTED)")
            return
        }
        let user = URLComponents(url: to, resolvingAgainstBaseURL: true)?.percentEncodedUser
        print("REDIRECT_RULE empty-at percentEncodedUser=\(user.map { "\"\($0)\"" } ?? "nil")")
        #expect(!RedirectRule.allows(original: URL(string: "http://h/"), current: URL(string: "http://h/"), to: to))
    }

    @Test func aUnicodeHostAndItsPunycode() {
        let unicode = URL(string: "http://m\u{FC}ller.test/a")
        let puny = URL(string: "http://xn--mller-kva.test/b")!
        let a = unicode.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true)?.percentEncodedHost?.lowercased() }
        let b = URLComponents(url: puny, resolvingAgainstBaseURL: true)?.percentEncodedHost?.lowercased()
        print("REDIRECT_RULE idn unicode=\(a ?? "nil") punycode=\(b ?? "nil")")
        #expect(RedirectRule.allows(original: unicode, current: unicode, to: puny) == (a != nil && a == b))
    }

    // MARK: The words, on responses built by hand

    static func response(_ url: String, _ status: Int, location: String?, extra: [String: String] = [:]) throws -> HTTPURLResponse {
        var fields = extra
        if let location { fields["Location"] = location }
        let u = try #require(URL(string: url))
        return try #require(HTTPURLResponse(url: u, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields))
    }

    @Test func insecureRest() throws {
        let e = HermesAPI.redirectError(try Self.response("https://127.0.0.1:1/api/x", 302, location: "http://127.0.0.1:1/api/x"))
        guard case .insecureRedirect(status: 302) = e else { Issue.record("got \(e)"); return }
        #expect(e.errorDescription == Self.copy2)
        #expect(ConnectProblem.of(e) == .insecureRedirect)
        #expect(ConnectProblem.insecureRedirect.title == "Stopped at an unencrypted address")
        #expect(ConnectProblem.insecureRedirect.detail == Self.copy2)
    }

    @Test func insecureSocket() throws {
        let e = try #require(GatewaySocket.refusal(of: try Self.response("wss://127.0.0.1:1/api/ws", 302, location: "ws://127.0.0.1:1/api/ws")))
        guard case .insecureRedirect(status: 302) = e else { Issue.record("got \(e)"); return }
        #expect(e.errorDescription == Self.copy2)
        #expect(ConnectProblem.of(e) == .insecureRedirect)
    }

    @Test func restAccessWords() throws {
        let e = HermesAPI.redirectError(try Self.response("http://127.0.0.1:1/api/profiles", 302, location: "http://localhost:1/cdn-cgi/access/login/gw?kid=k"))
        guard case .cloudflareAccess(status: 302) = e else { Issue.record("got \(e)"); return }
        #expect(e.errorDescription == Self.accessWords)
        #expect(ConnectProblem.of(e) == .cloudflareSignIn)
    }

    @Test func refusalStripsTheQuery() throws {
        let e = try #require(GatewaySocket.refusal(of: try Self.response(
            "ws://127.0.0.1:1/api/ws?token=test-session-token", 302,
            location: "http://localhost:1/cdn-cgi/access/login/gw?kid=k&redirect_url=%2Fapi%2Fws%3Ftoken%3Dtest-session-token#f")))
        guard case .refused(status: 302, location: let location, cloudflare: _, html: _) = e else { Issue.record("got \(e)"); return }
        #expect(location == "http://localhost:1/cdn-cgi/access/login/gw")
        #expect(ConnectProblem.of(e) == .cloudflareSignIn)
        #expect(!String(describing: e).contains("test-session-token"))
    }

    @Test(arguments: ["ws://127.0.0.1:1/api/ws?token=test-session-token#f", "http://127.0.0.1:1/api/ws?ticket=test-ticket#f"])
    func refusalStripsTheAddress(_ address: String) throws {
        let e = try #require(GatewaySocket.refusal(of: try Self.response(address, 403, location: nil)))
        guard case .refused(status: 403, location: let location, cloudflare: _, html: _) = e else { Issue.record("got \(e)"); return }
        #expect(location == String(address.prefix(while: { $0 != "?" })))
        let text = String(describing: e)
        #expect(!text.contains("test-session-token") && !text.contains("test-ticket"))
    }

    @Test func signInWords() throws {
        let e = NativeAuthClient.signInRedirectError(try Self.response("http://127.0.0.1:1/auth/password-login", 302, location: "http://localhost:1/x"))
        guard case .signInRedirected(status: 302)? = e as? NativeAuthError else { Issue.record("got \(e)"); return }
        #expect(e.localizedDescription == Self.copy3)
    }

    @Test func signInAccessWords() throws {
        let e = NativeAuthClient.signInRedirectError(try Self.response("http://127.0.0.1:1/auth/password-login", 302, location: "http://localhost:1/cdn-cgi/access/login/gw"))
        guard case .cloudflareAccess(status: 302)? = e as? HermesAPIError else { Issue.record("got \(e)"); return }
        #expect(e.localizedDescription == Self.accessWords)
    }

    @Test func whichCodesAreRefusedRedirects() throws {
        for code in [301, 302, 303, 307, 308] {
            #expect(HermesAPI.isRedirect(try Self.response("http://h/", code, location: "http://h/x")), "\(code)")
            #expect(!HermesAPI.isRedirect(try Self.response("http://h/", code, location: nil)), "\(code) with no Location")
        }
        for code in [300, 304] {
            #expect(!HermesAPI.isRedirect(try Self.response("http://h/", code, location: "http://h/x")), "\(code)")
        }
    }
}
