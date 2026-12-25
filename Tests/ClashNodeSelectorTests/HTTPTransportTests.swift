import Foundation
import Testing
@testable import ClashNodeSelectorCore

@Suite("HTTP Transport & Endpoint Resolution Tests")
struct HTTPTransportTests {
    @Test func parseContentLengthCompleteAndIncomplete() throws {
        let partial = Data("HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\nhello".utf8)
        #expect(try HTTPResponseParser.parse(buffer: partial, connectionClosed: false) == .incomplete)

        let complete = Data("HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\nhello world".utf8)
        let result = try HTTPResponseParser.parse(buffer: complete, connectionClosed: false)
        guard case .complete(let response) = result else {
            Issue.record("Expected complete response")
            return
        }
        #expect(response.statusCode == 200)
        #expect(String(data: response.body, encoding: .utf8) == "hello world")
    }

    @Test func parseChunkedTransferEncoding() throws {
        let chunked = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;ext=1\r\n world\r\n0\r\n\r\n".utf8)
        let result = try HTTPResponseParser.parse(buffer: chunked, connectionClosed: false)
        guard case .complete(let response) = result else {
            Issue.record("Expected complete chunked response")
            return
        }
        #expect(response.statusCode == 200)
        #expect(String(data: response.body, encoding: .utf8) == "hello world")

        let incompleteChunk = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n wo".utf8)
        #expect(try HTTPResponseParser.parse(buffer: incompleteChunk, connectionClosed: false) == .incomplete)
    }

    @Test func parse204NoContentWithoutContentLength() throws {
        let raw = Data("HTTP/1.1 204 No Content\r\nServer: mihomo\r\n\r\n".utf8)
        let result = try HTTPResponseParser.parse(buffer: raw, connectionClosed: false)
        guard case .complete(let response) = result else {
            Issue.record("Expected 204 complete immediately")
            return
        }
        #expect(response.statusCode == 204)
        #expect(response.body.isEmpty)
    }

    @Test func controllerEndpointResolution() throws {
        let settingsHTTP = ControllerSettings(
            mode: .httpController,
            httpAddress: "127.0.0.1:9090",
            secret: "my-secret"
        )
        let httpEndpoint = try ControllerEndpoint.resolve(settings: settingsHTTP, fileExists: { _ in false })
        #expect(httpEndpoint == .http(baseURL: URL(string: "http://127.0.0.1:9090")!, secret: "my-secret"))

        let autoEnvEndpoint = try ControllerEndpoint.resolve(
            settings: ControllerSettings(mode: .auto),
            environment: ["CLASH_SOCK": "/custom/verge.sock", "CLASH_SECRET": "env-sec"],
            fileExists: { $0 == "/custom/verge.sock" }
        )
        #expect(autoEnvEndpoint == .unixSocket(path: "/custom/verge.sock", secret: "env-sec"))

        let envHTTPEndpoint = try ControllerEndpoint.resolve(
            settings: ControllerSettings(mode: .auto),
            environment: ["CLASH_CONTROLLER": "127.0.0.1:9097"],
            fileExists: { _ in false }
        )
        #expect(envHTTPEndpoint == .http(baseURL: URL(string: "http://127.0.0.1:9097")!, secret: nil))
    }

    @Test func parseEOFAndInvalidHTTPResponses() throws {
        let eofBody = Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"version\":\"1.19\"}".utf8)
        #expect(try HTTPResponseParser.parse(buffer: eofBody, connectionClosed: false) == .incomplete)
        guard case .complete(let resp) = try HTTPResponseParser.parse(buffer: eofBody, connectionClosed: true) else {
            Issue.record("Expected EOF response to complete on connection close")
            return
        }
        #expect(resp.statusCode == 200)
        #expect(String(data: resp.body, encoding: .utf8) == "{\"version\":\"1.19\"}")

        let truncatedHeader = Data("HTTP/1.1 200 OK\r\nContent-Length: 5".utf8)
        #expect(throws: (any Error).self) {
            try HTTPResponseParser.parse(buffer: truncatedHeader, connectionClosed: true)
        }
    }
}
