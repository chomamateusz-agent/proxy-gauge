import Foundation
import Testing
@testable import ProxyGaugeCore

@Suite("Server error messages")
struct ServerErrorMessageTests {
    @Test func anHTMLErrorPageIsNotShownAsTheMessage() {
        let page = HTTPResponse(statusCode: 502, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html><body><h1>502 Bad Gateway</h1></body></html>".utf8))
        #expect(APIError.from(page) == .server(status: 502, message: nil))
    }

    @Test func aBodyWithoutAContentTypeIsNotShownAsTheMessage() {
        let response = HTTPResponse(statusCode: 500, body: Data("upstream connect error or disconnect/reset before headers".utf8))
        #expect(APIError.from(response) == .server(status: 500, message: nil))
    }

    @Test(arguments: ["text/plain", "text/plain; charset=utf-8", "Text/Plain;charset=UTF-8", "application/json", "application/problem+json"])
    func plainTextAndJSONBodiesAreShown(contentType: String) {
        let response = HTTPResponse(statusCode: 404, headers: ["Content-Type": contentType], body: Data("404 page not found".utf8))
        #expect(APIError.from(response) == .notFound("404 page not found"))
    }

    @Test func controlCharactersAreStrippedFromTheSnippet() {
        let response = HTTPResponse(statusCode: 500, headers: ["Content-Type": "text/plain"], body: Data("first line\r\n\tsecond\u{0}line \u{1B}[2Jcleared \u{202E}reversed".utf8))
        #expect(APIError.from(response) == .server(status: 500, message: "first line second line [2Jcleared reversed"))
    }

    @Test func controlCharactersAreStrippedFromAJSONMessage() {
        #expect(APIError.from(.json(#"{"error":"bad\nrequest\u0007 \u202Eeslaf"}"#, status: 400)) == .server(status: 400, message: "bad request eslaf"))
    }

    @Test func aJSONBodyWithoutAnErrorFieldIsShownAsASnippet() {
        let response = HTTPResponse(statusCode: 500, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(#"["quota","exceeded"]"#.utf8))
        #expect(APIError.from(response) == .server(status: 500, message: #"["quota","exceeded"]"#))
    }

    @Test func aLongSnippetIsCut() {
        let response = HTTPResponse(statusCode: 500, headers: ["Content-Type": "text/plain"], body: Data(String(repeating: "x", count: 500).utf8))
        #expect(APIError.from(response).serverMessage?.count == 200)
    }

    @Test func aBlankBodyLeavesNoMessage() {
        let response = HTTPResponse(statusCode: 503, headers: ["Content-Type": "text/plain"], body: Data(" \r\n\t\u{0}".utf8))
        #expect(APIError.from(response) == .server(status: 503, message: nil))
    }
}
