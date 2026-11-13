import Foundation
import Darwin

public enum MihomoError: LocalizedError, Equatable {
    case socketUnavailable(String)
    case unauthorized
    case commandFailed(String)
    case httpStatus(Int, String)
    case invalidResponse(String)
    case noUsableGroup
    case invalidDownloadResponse
    case routeNotVerified(String?)
    case routeMismatch([String])

    public var errorDescription: String? {
        switch self {
        case .socketUnavailable(let path):
            return "找不到 Clash Verge / Mihomo 本地控制接口：\(path)"
        case .unauthorized:
            return "Mihomo 控制接口鉴权失败（401），请在「连接设置」中填写正确的 Secret"
        case .commandFailed(let message):
            return message.isEmpty ? "本地测速命令执行失败" : message
        case .httpStatus(let code, let body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Mihomo API 返回状态码 \(code)" : "Mihomo API 错误 (\(code))：\(trimmed)"
        case .invalidResponse(let message):
            return "无法解析 Mihomo 返回的数据：\(message)"
        case .noUsableGroup:
            return "没有找到可用于测速的 Selector 节点组"
        case .invalidDownloadResponse:
            return "测速服务器没有返回有效测试数据"
        case .routeNotVerified(let detail):
            if let detail, !detail.isEmpty {
                return "路由验证请求失败：\(detail)"
            }
            return "没有观察到测速连接，无法确认流量经过目标节点；本次不记录速度"
        case .routeMismatch(let chains):
            let actual = chains.isEmpty ? "未知出口" : chains.joined(separator: " → ")
            return "测速请求实际经过「\(actual)」，不是当前候选节点；已跳过速度记录"
        }
    }
}

public enum ControllerEndpoint: Equatable, Sendable {
    case unixSocket(path: String, secret: String?)
    case http(baseURL: URL, secret: String?)

    public var displayDescription: String {
        switch self {
        case .unixSocket(let path, _):
            return "Unix Socket: \(path)"
        case .http(let url, _):
            return "HTTP: \(url.absoluteString)"
        }
    }

    public var secret: String? {
        switch self {
        case .unixSocket(_, let secret), .http(_, let secret):
            guard let secret, !secret.isEmpty else { return nil }
            return secret
        }
    }

    public static func defaultSocketCandidates(
        uid: uid_t = getuid(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        [
            environment["CLASH_SOCK"],
            "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock",
            "/tmp/verge/verge-mihomo.sock"
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
         .filter { !$0.isEmpty }
    }

    public static func resolve(
        settings: ControllerSettings,
        uid: uid_t = getuid(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> ControllerEndpoint {
        let trimmedSecret = settings.secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let envSecret = environment["CLASH_SECRET"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSecret = trimmedSecret.isEmpty ? envSecret : trimmedSecret

        switch settings.mode {
        case .unixSocket:
            let custom = settings.unixSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = custom.isEmpty ? (defaultSocketCandidates(uid: uid, environment: environment).first(where: fileExists) ?? defaultSocketCandidates(uid: uid, environment: environment)[0]) : custom
            guard fileExists(path) else {
                throw MihomoError.socketUnavailable(path)
            }
            return .unixSocket(path: path, secret: effectiveSecret)

        case .httpController:
            let url = try parseHTTPAddress(settings.httpAddress)
            return .http(baseURL: url, secret: effectiveSecret)

        case .auto:
            let candidates = defaultSocketCandidates(uid: uid, environment: environment)
            if let existing = candidates.first(where: fileExists) {
                return .unixSocket(path: existing, secret: effectiveSecret)
            }
            if let envController = environment["CLASH_CONTROLLER"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !envController.isEmpty {
                let url = try parseHTTPAddress(envController)
                return .http(baseURL: url, secret: effectiveSecret)
            }
            var httpCandidates = [settings.httpAddress]
            for defaultAddr in ["127.0.0.1:9097", "127.0.0.1:9090"] where !httpCandidates.contains(defaultAddr) {
                httpCandidates.append(defaultAddr)
            }
            for rawAddr in httpCandidates {
                if let fallbackHTTP = try? parseHTTPAddress(rawAddr),
                   isTCPReachable(url: fallbackHTTP, timeoutMs: 250) {
                    return .http(baseURL: fallbackHTTP, secret: effectiveSecret)
                }
            }
            throw MihomoError.socketUnavailable(candidates.first ?? "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock")
        }
    }

    public static func parseHTTPAddress(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MihomoError.invalidResponse("HTTP 控制地址不能为空")
        }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let url = URL(string: withScheme),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            throw MihomoError.invalidResponse("HTTP 控制地址格式无效：\(raw)")
        }
        return url
    }

    private static func isTCPReachable(url: URL, timeoutMs: Int32) -> Bool {
        guard let host = url.host else { return false }
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
            return false
        }
        defer { freeaddrinfo(first) }

        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let info = ptr {
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                defer { Darwin.close(fd) }
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                let rc = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
                if rc == 0 { return true }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if Darwin.poll(&pfd, 1, timeoutMs) > 0 {
                        var err: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 {
                            return true
                        }
                    }
                }
            }
            ptr = info.pointee.ai_next
        }
        return false
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
}

public enum HTTPResponseParseResult: Equatable, Sendable {
    case incomplete
    case complete(HTTPResponse)
}

public enum HTTPResponseParser {
    public static func parse(buffer: Data, connectionClosed: Bool) throws -> HTTPResponseParseResult {
        let separatorCRLF = Data("\r\n\r\n".utf8)
        let separatorLF = Data("\n\n".utf8)

        let headerRange: Range<Data.Index>
        let lineBreak: String
        if let range = buffer.range(of: separatorCRLF) {
            headerRange = range
            lineBreak = "\r\n"
        } else if let range = buffer.range(of: separatorLF) {
            headerRange = range
            lineBreak = "\n"
        } else {
            if connectionClosed, !buffer.isEmpty {
                throw MihomoError.invalidResponse("HTTP 响应头不完整")
            }
            return .incomplete
        }

        let headerData = buffer[..<headerRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw MihomoError.invalidResponse("无法解码 HTTP 响应头")
        }

        let lines = headerString.components(separatedBy: lineBreak)
        guard let statusLine = lines.first else {
            throw MihomoError.invalidResponse("缺少 HTTP 状态行")
        }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else {
            throw MihomoError.invalidResponse("无效 HTTP 状态行：\(statusLine)")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIndex].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[key] = value
        }

        let bodySlice = Data(buffer[headerRange.upperBound...])

        if statusCode == 204 || statusCode == 304 {
            return .complete(HTTPResponse(statusCode: statusCode, headers: headers, body: Data()))
        }

        if let transferEncoding = headers["transfer-encoding"]?.lowercased(),
           transferEncoding.contains("chunked") {
            if let decoded = try decodeChunked(bodySlice) {
                return .complete(HTTPResponse(statusCode: statusCode, headers: headers, body: decoded))
            }
            if connectionClosed {
                throw MihomoError.invalidResponse("Chunked 响应体提前结束")
            }
            return .incomplete
        }

        if let contentLengthText = headers["content-length"],
           let contentLength = Int(contentLengthText), contentLength >= 0 {
            if bodySlice.count >= contentLength {
                return .complete(
                    HTTPResponse(
                        statusCode: statusCode,
                        headers: headers,
                        body: bodySlice.prefix(contentLength)
                    )
                )
            }
            if connectionClosed {
                throw MihomoError.invalidResponse("HTTP 响应体长度不足（期望 \(contentLength)，实际 \(bodySlice.count)）")
            }
            return .incomplete
        }

        if connectionClosed {
            return .complete(HTTPResponse(statusCode: statusCode, headers: headers, body: bodySlice))
        }
        return .incomplete
    }

    private static func decodeChunked(_ data: Data) throws -> Data? {
        var result = Data()
        var index = data.startIndex
        let crlf = Data("\r\n".utf8)
        let lf = Data("\n".utf8)

        while true {
            let lineEnd: Range<Data.Index>
            let terminatorLength: Int
            if let range = data[index...].range(of: crlf) {
                lineEnd = range
                terminatorLength = 2
            } else if let range = data[index...].range(of: lf) {
                lineEnd = range
                terminatorLength = 1
            } else {
                return nil
            }

            let sizeLineData = data[index..<lineEnd.lowerBound]
            guard let sizeLine = String(data: sizeLineData, encoding: .utf8) else {
                throw MihomoError.invalidResponse("Chunk 长度行无法解码")
            }
            let hexPart = sizeLine.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else {
                throw MihomoError.invalidResponse("无效的 Chunk 长度：\(sizeLine)")
            }

            index = lineEnd.upperBound
            if chunkSize == 0 {
                let remaining = data[index...]
                if remaining.starts(with: crlf) || remaining.starts(with: lf) {
                    return result
                }
                if remaining.range(of: Data("\r\n\r\n".utf8)) != nil
                    || remaining.range(of: Data("\n\n".utf8)) != nil {
                    return result
                }
                // Mihomo normally terminates with 0\r\n\r\n; wait only if trailing CRLF hasn't arrived yet.
                return remaining.isEmpty ? nil : result
            }

            guard data.distance(from: index, to: data.endIndex) >= chunkSize + terminatorLength else {
                return nil
            }
            let chunkEnd = data.index(index, offsetBy: chunkSize)
            result.append(data[index..<chunkEnd])
            index = chunkEnd

            if data[index...].starts(with: crlf) {
                index = data.index(index, offsetBy: 2)
            } else if data[index...].starts(with: lf) {
                index = data.index(index, offsetBy: 1)
            } else {
                throw MihomoError.invalidResponse("Chunk 数据结尾缺少换行符")
            }
        }
    }
}

public final class HTTPTransport: @unchecked Sendable {
    private let urlSession: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: config)
    }

    deinit {
        urlSession.invalidateAndCancel()
    }

    public func request(
        endpoint: ControllerEndpoint,
        method: String = "GET",
        pathAndQuery: String,
        body: Data? = nil,
        timeoutSeconds: TimeInterval = 10
    ) async throws -> Data {
        switch endpoint {
        case .unixSocket(let socketPath, let secret):
            let response = try await unixSocketRequest(
                socketPath: socketPath,
                method: method,
                pathAndQuery: pathAndQuery,
                secret: secret,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
            return try validateHTTPResponse(response)

        case .http(let baseURL, let secret):
            let response = try await httpRequest(
                baseURL: baseURL,
                method: method,
                pathAndQuery: pathAndQuery,
                secret: secret,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
            return try validateHTTPResponse(response)
        }
    }

    public func requestSync(
        endpoint: ControllerEndpoint,
        method: String,
        pathAndQuery: String,
        body: Data? = nil,
        timeoutSeconds: TimeInterval = 1.5
    ) throws -> Data {
        switch endpoint {
        case .unixSocket(let socketPath, let secret):
            let response = try Self.performUnixSocketBlocking(
                socketPath: socketPath,
                method: method,
                pathAndQuery: pathAndQuery,
                secret: secret,
                body: body,
                timeoutSeconds: timeoutSeconds,
                isCancelled: { false }
            )
            return try validateHTTPResponse(response)

        case .http(let baseURL, let secret):
            let urlRequest = try buildURLRequest(
                baseURL: baseURL,
                method: method,
                pathAndQuery: pathAndQuery,
                secret: secret,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
            let semaphore = DispatchSemaphore(value: 0)
            var result: Result<HTTPResponse, Error>?
            let task = urlSession.dataTask(with: urlRequest) { data, response, error in
                if let error {
                    result = .failure(error)
                } else if let http = response as? HTTPURLResponse {
                    result = .success(HTTPResponse(statusCode: http.statusCode, headers: [:], body: data ?? Data()))
                } else {
                    result = .failure(MihomoError.invalidResponse("非 HTTP 响应"))
                }
                semaphore.signal()
            }
            task.resume()
            if semaphore.wait(timeout: .now() + timeoutSeconds) == .timedOut {
                task.cancel()
                throw MihomoError.commandFailed("恢复原节点请求超时")
            }
            switch result {
            case .success(let response):
                return try validateHTTPResponse(response)
            case .failure(let error):
                throw error
            case .none:
                throw MihomoError.commandFailed("恢复原节点失败")
            }
        }
    }

    private func validateHTTPResponse(_ response: HTTPResponse) throws -> Data {
        if response.statusCode == 401 || response.statusCode == 403 {
            throw MihomoError.unauthorized
        }
        guard (200..<300).contains(response.statusCode) else {
            let text = String(decoding: response.body, as: UTF8.self)
            throw MihomoError.httpStatus(response.statusCode, text)
        }
        return response.body
    }

    private func buildURLRequest(
        baseURL: URL,
        method: String,
        pathAndQuery: String,
        secret: String?,
        body: Data?,
        timeoutSeconds: TimeInterval
    ) throws -> URLRequest {
        let baseString = baseURL.absoluteString.hasSuffix("/")
            ? String(baseURL.absoluteString.dropLast())
            : baseURL.absoluteString
        let normalizedPath = pathAndQuery.hasPrefix("/") ? pathAndQuery : "/\(pathAndQuery)"
        guard let url = URL(string: baseString + normalizedPath) else {
            throw MihomoError.invalidResponse("无效 API 路径：\(pathAndQuery)")
        }
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let secret, !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func httpRequest(
        baseURL: URL,
        method: String,
        pathAndQuery: String,
        secret: String?,
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> HTTPResponse {
        let request = try buildURLRequest(
            baseURL: baseURL,
            method: method,
            pathAndQuery: pathAndQuery,
            secret: secret,
            body: body,
            timeoutSeconds: timeoutSeconds
        )
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MihomoError.invalidResponse("控制接口未返回有效 HTTP 响应")
        }
        return HTTPResponse(statusCode: http.statusCode, headers: [:], body: data)
    }

    private func unixSocketRequest(
        socketPath: String,
        method: String,
        pathAndQuery: String,
        secret: String?,
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> HTTPResponse {
        final class CancelFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var cancelled = false

            func cancel() {
                lock.lock()
                cancelled = true
                lock.unlock()
            }

            var isCancelled: Bool {
                lock.lock()
                defer { lock.unlock() }
                return cancelled
            }
        }

        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let response = try Self.performUnixSocketBlocking(
                            socketPath: socketPath,
                            method: method,
                            pathAndQuery: pathAndQuery,
                            secret: secret,
                            body: body,
                            timeoutSeconds: timeoutSeconds,
                            isCancelled: { flag.isCancelled || Task.isCancelled }
                        )
                        continuation.resume(returning: response)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    private static func performUnixSocketBlocking(
        socketPath: String,
        method: String,
        pathAndQuery: String,
        secret: String?,
        body: Data?,
        timeoutSeconds: TimeInterval,
        isCancelled: () -> Bool
    ) throws -> HTTPResponse {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw MihomoError.commandFailed("无法创建 Unix Socket：\(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let existingFlags = fcntl(fd, F_GETFL, 0)
        if existingFlags >= 0 {
            _ = fcntl(fd, F_SETFL, existingFlags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxPathLen else {
            throw MihomoError.socketUnavailable(socketPath)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in pathBytes.enumerated() {
                rawBuffer[i] = byte
            }
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let connectResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if connectResult != 0 {
            if errno == EINPROGRESS {
                try waitSocket(fd: fd, events: Int16(POLLOUT), deadline: deadline, isCancelled: isCancelled)
                var socketErr: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketErr, &len) != 0 || socketErr != 0 {
                    throw MihomoError.socketUnavailable(socketPath)
                }
            } else if errno == ENOENT || errno == ECONNREFUSED {
                throw MihomoError.socketUnavailable(socketPath)
            } else {
                throw MihomoError.commandFailed("连接 Unix Socket 失败：\(String(cString: strerror(errno)))")
            }
        }

        let normalizedPath = pathAndQuery.hasPrefix("/") ? pathAndQuery : "/\(pathAndQuery)"
        var requestText = "\(method) \(normalizedPath) HTTP/1.1\r\n"
        requestText += "Host: localhost\r\n"
        requestText += "Accept: application/json\r\n"
        requestText += "Connection: close\r\n"
        if let secret, !secret.isEmpty {
            requestText += "Authorization: Bearer \(secret)\r\n"
        }
        if let body {
            requestText += "Content-Type: application/json\r\n"
            requestText += "Content-Length: \(body.count)\r\n"
        }
        requestText += "\r\n"

        var requestData = Data(requestText.utf8)
        if let body {
            requestData.append(body)
        }

        try sendAll(fd: fd, data: requestData, deadline: deadline, isCancelled: isCancelled)

        var responseBuffer = Data()
        var chunkBuffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            if isCancelled() {
                throw CancellationError()
            }
            let bytesRead = chunkBuffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, 0)
            }

            if bytesRead > 0 {
                responseBuffer.append(chunkBuffer, count: bytesRead)
                if case .complete(let response) = try HTTPResponseParser.parse(buffer: responseBuffer, connectionClosed: false) {
                    return response
                }
            } else if bytesRead == 0 {
                switch try HTTPResponseParser.parse(buffer: responseBuffer, connectionClosed: true) {
                case .complete(let response):
                    return response
                case .incomplete:
                    throw MihomoError.invalidResponse("控制接口连接异常关闭")
                }
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    try waitSocket(fd: fd, events: Int16(POLLIN), deadline: deadline, isCancelled: isCancelled)
                    continue
                }
                if errno == EINTR { continue }
                throw MihomoError.commandFailed("读取控制接口响应失败：\(String(cString: strerror(errno)))")
            }
        }
    }

    private static func sendAll(
        fd: Int32,
        data: Data,
        deadline: Date,
        isCancelled: () -> Bool
    ) throws {
        var offset = 0
        while offset < data.count {
            if isCancelled() { throw CancellationError() }
            let written = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                try waitSocket(fd: fd, events: Int16(POLLOUT), deadline: deadline, isCancelled: isCancelled)
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                throw MihomoError.commandFailed("发送控制接口请求失败：\(String(cString: strerror(errno)))")
            }
        }
    }

    private static func waitSocket(
        fd: Int32,
        events: Int16,
        deadline: Date,
        isCancelled: () -> Bool
    ) throws {
        while true {
            if isCancelled() { throw CancellationError() }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw MihomoError.commandFailed("Mihomo 控制接口请求超时")
            }
            let sliceMs = Int32(min(100, max(10, remaining * 1000)))
            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let rc = Darwin.poll(&pfd, 1, sliceMs)
            if rc > 0 {
                return
            }
            if rc < 0 && errno != EINTR {
                throw MihomoError.commandFailed("Socket 等待失败：\(String(cString: strerror(errno)))")
            }
        }
    }
}
