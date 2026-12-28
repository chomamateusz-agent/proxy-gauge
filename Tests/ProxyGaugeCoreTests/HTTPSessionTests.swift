#if canImport(Network)
import Foundation
import Testing
@testable import ProxyGaugeCore

@Suite("Shared HTTP session")
struct HTTPSessionTests {
    static let placeholderAuthorization = ["Authorization": "Bearer not-a-real-key"]
    static let cookieName = "probe-\(UUID().uuidString)"

    static let cacheable = LoopbackResponse(
        headers: [
            "Content-Type": "application/json",
            "Cache-Control": "public, max-age=86400",
            "Set-Cookie": "\(cookieName)=tracked; Path=/"
        ],
        body: #"{"files":[]}"#
    )

    @Test func keepsNoResponseCacheCookiesOrCredentials() {
        let configuration = HTTPSession.shared.configuration
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func aCacheableAuthorizedResponseNeverReachesTheSharedCache() async throws {
        let server = try await LoopbackServer.start { _, _ in Self.cacheable }
        defer { server.stop() }
        let url = server.url("/v8/management/credentials?probe=\(UUID().uuidString)")
        let request = HTTPRequest(url: url, headers: Self.placeholderAuthorization)

        let response = try await URLSessionTransport().send(request)
        #expect(response.statusCode == 200)

        let controlCache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0, directory: nil)
        let control = URLSessionConfiguration.default
        control.urlCache = controlCache
        control.httpCookieStorage = nil
        _ = try await URLSessionTransport(session: URLSession(configuration: control)).send(request)
        await waitUntil { controlCache.cachedResponse(for: URLRequest(url: url)) != nil }

        #expect(controlCache.cachedResponse(for: URLRequest(url: url)) != nil)
        #expect(URLCache.shared.cachedResponse(for: URLRequest(url: url)) == nil)
        #expect(!(HTTPCookieStorage.shared.cookies(for: url) ?? []).contains { $0.name == Self.cookieName })
    }

    @Test func aRedirectIsHandedBackInsteadOfFollowed() async throws {
        let server = try await LoopbackServer.start { path, server in
            path == "/redirect"
                ? LoopbackResponse(status: "302 Found", headers: ["Location": server.url("/target").absoluteString])
                : Self.cacheable
        }
        defer { server.stop() }

        let response = try await URLSessionTransport().send(HTTPRequest(url: server.url("/redirect"), headers: Self.placeholderAuthorization))

        #expect(response.statusCode == 302)
        #expect(server.requestedPaths == ["/redirect"])
    }
}
#endif
