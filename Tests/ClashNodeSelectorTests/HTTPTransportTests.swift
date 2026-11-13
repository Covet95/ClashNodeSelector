import XCTest
@testable import ClashNodeSelectorCore

final class HTTPTransportTests: XCTestCase {
    func testParseContentLengthCompleteAndIncomplete() throws {
        let partial = Data("HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\nhello".utf8)
        XCTAssertEqual(try HTTPResponseParser.parse(buffer: partial, connectionClosed: false), .incomplete)

        let complete = Data("HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\nhello world".utf8)
        let result = try HTTPResponseParser.parse(buffer: complete, connectionClosed: false)
        guard case .complete(let response) = result else {
            return XCTFail("Expected complete response")
        }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(data: response.body, encoding: .utf8), "hello world")
    }

    func testParseChunkedTransferEncoding() throws {
        let chunked = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;ext=1\r\n world\r\n0\r\n\r\n".utf8)
        let result = try HTTPResponseParser.parse(buffer: chunked, connectionClosed: false)
        guard case .complete(let response) = result else {
            return XCTFail("Expected complete chunked response")
        }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(data: response.body, encoding: .utf8), "hello world")

        let incompleteChunk = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n wo".utf8)
        XCTAssertEqual(try HTTPResponseParser.parse(buffer: incompleteChunk, connectionClosed: false), .incomplete)
    }

    func testParse204NoContentWithoutContentLength() throws {
        let raw = Data("HTTP/1.1 204 No Content\r\nServer: mihomo\r\n\r\n".utf8)
        let result = try HTTPResponseParser.parse(buffer: raw, connectionClosed: false)
        guard case .complete(let response) = result else {
            return XCTFail("Expected 204 complete immediately")
        }
        XCTAssertEqual(response.statusCode, 204)
        XCTAssertTrue(response.body.isEmpty)
    }

    func testControllerEndpointResolution() throws {
        let settingsHTTP = ControllerSettings(
            mode: .httpController,
            httpAddress: "127.0.0.1:9090",
            secret: "my-secret"
        )
        let httpEndpoint = try ControllerEndpoint.resolve(settings: settingsHTTP, fileExists: { _ in false })
        XCTAssertEqual(httpEndpoint, .http(baseURL: URL(string: "http://127.0.0.1:9090")!, secret: "my-secret"))

        let autoEnvEndpoint = try ControllerEndpoint.resolve(
            settings: ControllerSettings(mode: .auto),
            environment: ["CLASH_SOCK": "/custom/verge.sock", "CLASH_SECRET": "env-sec"],
            fileExists: { $0 == "/custom/verge.sock" }
        )
        XCTAssertEqual(autoEnvEndpoint, .unixSocket(path: "/custom/verge.sock", secret: "env-sec"))

        let envHTTPEndpoint = try ControllerEndpoint.resolve(
            settings: ControllerSettings(mode: .auto),
            environment: ["CLASH_CONTROLLER": "127.0.0.1:9097"],
            fileExists: { _ in false }
        )
        XCTAssertEqual(envHTTPEndpoint, .http(baseURL: URL(string: "http://127.0.0.1:9097")!, secret: nil))
    }

    func testParseEOFAndInvalidHTTPResponses() throws {
        let eofBody = Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"version\":\"1.19\"}".utf8)
        XCTAssertEqual(try HTTPResponseParser.parse(buffer: eofBody, connectionClosed: false), .incomplete)
        guard case .complete(let resp) = try HTTPResponseParser.parse(buffer: eofBody, connectionClosed: true) else {
            return XCTFail("Expected EOF response to complete on connection close")
        }
        XCTAssertEqual(resp.statusCode, 200)
        XCTAssertEqual(String(data: resp.body, encoding: .utf8), "{\"version\":\"1.19\"}")

        let truncatedHeader = Data("HTTP/1.1 200 OK\r\nContent-Length: 5".utf8)
        XCTAssertThrowsError(try HTTPResponseParser.parse(buffer: truncatedHeader, connectionClosed: true))
    }
}
