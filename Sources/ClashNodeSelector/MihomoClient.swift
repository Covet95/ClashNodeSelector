import Foundation
import Darwin

enum MihomoError: LocalizedError {
    case socketUnavailable(String)
    case commandFailed(String)
    case invalidResponse(String)
    case noUsableGroup
    case invalidDownloadResponse
    case routeNotVerified
    case routeMismatch([String])

    var errorDescription: String? {
        switch self {
        case .socketUnavailable(let path):
            return "找不到 Clash Verge 本地控制接口：\(path)"
        case .commandFailed(let message):
            return message.isEmpty ? "本地测速命令执行失败" : message
        case .invalidResponse(let message):
            return "无法解析 Mihomo 返回的数据：\(message)"
        case .noUsableGroup:
            return "没有找到当前规则实际使用的 Selector 节点组"
        case .invalidDownloadResponse:
            return "测速服务器没有返回完整的测试文件"
        case .routeNotVerified:
            return "没有观察到测速连接，无法确认流量经过目标节点；本次不记录速度"
        case .routeMismatch(let chains):
            let actual = chains.isEmpty ? "未知出口" : chains.joined(separator: " → ")
            return "测速请求实际经过「\(actual)」，不是当前候选节点；已跳过速度记录"
        }
    }
}

struct MihomoClient: Sendable {
    private let socketPath: String
    private let delayURL = "https://www.gstatic.com/generate_204"
    private let downloadHost = "speed.cloudflare.com"
    private let downloadURL = "https://speed.cloudflare.com/__down"

    init() {
        let uid = getuid()
        let currentPath = "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock"
        let candidates = [
            ProcessInfo.processInfo.environment["CLASH_SOCK"],
            currentPath,
            "/tmp/verge/verge-mihomo.sock"
        ].compactMap { $0 }
        socketPath = candidates.first(where: { FileManager.default.fileExists(atPath: $0) })
            ?? currentPath
    }

    func fetchSnapshot() async throws -> CoreSnapshot {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw MihomoError.socketUnavailable(socketPath)
        }

        let versionObject = try jsonObject(await apiRequest("/version"))
        let version = versionObject["version"] as? String ?? "Mihomo"

        let config = try jsonObject(await apiRequest("/configs"))
        let mixedPort = config["mixed-port"] as? Int ?? 0
        let httpPort = config["port"] as? Int ?? 0
        let socksPort = config["socks-port"] as? Int ?? 0

        let proxyAddress: String
        if mixedPort > 0 {
            proxyAddress = "http://127.0.0.1:\(mixedPort)"
        } else if httpPort > 0 {
            proxyAddress = "http://127.0.0.1:\(httpPort)"
        } else if socksPort > 0 {
            proxyAddress = "socks5h://127.0.0.1:\(socksPort)"
        } else {
            throw MihomoError.invalidResponse("没有找到可用于下载测速的本地 HTTP/SOCKS 代理端口")
        }
        let mode = (config["mode"] as? String ?? "rule").lowercased()

        let root = try jsonObject(await apiRequest("/proxies"))
        guard let proxyMap = root["proxies"] as? [String: [String: Any]] else {
            throw MihomoError.invalidResponse("缺少 proxies 字段")
        }

        let groups = proxyMap.compactMap { name, value -> ProxyGroup? in
            guard let members = value["all"] as? [String],
                  (value["type"] as? String) == "Selector" else { return nil }
            return ProxyGroup(
                name: name,
                type: "Selector",
                current: value["now"] as? String ?? "",
                members: members
            )
        }.sorted { lhs, rhs in
            if lhs.name == "PROXY" { return true }
            if rhs.name == "PROXY" { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let rulesRoot = try? jsonObject(await apiRequest("/rules"))
        let rules = rulesRoot?["rules"] as? [[String: Any]] ?? []
        let matchGroup = rules.first {
            ($0["type"] as? String)?.lowercased() == "match"
        }?["proxy"] as? String

        let observedRoute = try? await observeRoute(throughProxy: proxyAddress)
        let routeNode = observedRoute?.chains.first(where: { name in
            guard let info = proxyMap[name] else { return false }
            return (info["type"] as? String)?.lowercased() != "selector"
        })
        let routeGroup = observedRoute?.chains.first(where: { groupName in
            guard let group = groups.first(where: { $0.name == groupName }),
                  let routeNode else { return false }
            return group.members.contains(routeNode)
        })

        let activeGroup = routeGroup
            ?? (mode == "global" ? groups.first(where: { $0.name == "GLOBAL" })?.name : nil)
            ?? groups.first(where: { $0.name == matchGroup })?.name
            ?? groups.first(where: { $0.name == "PROXY" })?.name
            ?? groups.first?.name

        guard let activeGroup else {
            throw MihomoError.noUsableGroup
        }

        let members = groups.first(where: { $0.name == activeGroup })?.members ?? []
        var seen = Set<String>()
        let nodes = members.compactMap { name -> NodeDescriptor? in
            guard seen.insert(name).inserted,
                  let info = proxyMap[name] else { return nil }
            let type = info["type"] as? String ?? "Unknown"
            let normalized = type.lowercased()
            if ["direct", "reject", "rejectdrop", "pass", "selector", "urltest", "fallback", "loadbalance"].contains(normalized) {
                return nil
            }
            return NodeDescriptor(name: name, type: type)
        }

        return CoreSnapshot(
            version: version,
            groups: groups,
            nodes: nodes,
            activeGroupName: activeGroup,
            proxyAddress: proxyAddress
        )
    }

    func currentSelection(group: String) async throws -> String {
        let object = try jsonObject(await apiRequest("/proxies/\(pathSegment(group))"))
        guard let name = object["now"] as? String else {
            throw MihomoError.invalidResponse("节点组没有返回当前选择")
        }
        return name
    }

    func selectNode(_ node: String, in group: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": node])
        let bodyString = String(decoding: body, as: UTF8.self)
        _ = try await curl([
            "--silent", "--show-error", "--fail",
            "--max-time", "8",
            "--unix-socket", socketPath,
            "--request", "PUT",
            "--header", "Content-Type: application/json",
            "--data", bodyString,
            "http://localhost/proxies/\(pathSegment(group))"
        ])
    }

    func testAllDelays(in group: String) async throws -> [String: Double] {
        let path = makePath(
            "/group/\(group)/delay",
            query: [
                URLQueryItem(name: "url", value: delayURL),
                URLQueryItem(name: "timeout", value: "6000")
            ]
        )
        let object = try JSONSerialization.jsonObject(with: await apiRequest(path))
        guard let values = object as? [String: Any] else {
            throw MihomoError.invalidResponse("延迟测试结果不是对象")
        }

        var results: [String: Double] = [:]
        for (name, value) in values {
            if let number = value as? NSNumber {
                results[name] = number.doubleValue
            }
        }
        return results
    }

    func testNodeDelay(_ node: String) async throws -> Double {
        let path = makePath(
            "/proxies/\(node)/delay",
            query: [
                URLQueryItem(name: "url", value: delayURL),
                URLQueryItem(name: "timeout", value: "5000")
            ]
        )
        let object = try jsonObject(await apiRequest(path))
        guard let delay = object["delay"] as? NSNumber, delay.doubleValue > 0 else {
            throw MihomoError.invalidResponse("节点没有返回有效延迟")
        }
        return delay.doubleValue
    }

    func verifyRoute(for node: String, through proxyAddress: String) async throws -> RouteVerification {
        let route = try await observeRoute(throughProxy: proxyAddress)
        guard route.chains.contains(node) else {
            throw MihomoError.routeMismatch(route.chains)
        }
        return route
    }

    private func observeRoute(throughProxy proxyAddress: String) async throws -> RouteVerification {
        let baseline = try await connectionIDs()
        let nonce = UUID().uuidString
        let url = "\(downloadURL)?bytes=1000000&routeprobe=\(nonce)"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "--silent", "--show-error", "--location",
            "--noproxy", "",
            "--proxy", proxyAddress,
            "--limit-rate", "32K",
            "--connect-timeout", "5",
            "--max-time", "10",
            "--output", "/dev/null",
            url
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw MihomoError.commandFailed("无法启动路由验证请求：\(error.localizedDescription)")
        }
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && process.isRunning {
            if let connections = try? await fetchConnections() {
                for connection in connections {
                    let identifier = connection["id"] as? String ?? ""
                    guard !baseline.contains(identifier) else { continue }

                    let metadata = connection["metadata"] as? [String: Any] ?? [:]
                    let host = metadata["host"] as? String
                        ?? metadata["sniffHost"] as? String
                        ?? ""
                    guard host.localizedCaseInsensitiveContains(downloadHost) else { continue }

                    let chains = connection["chains"] as? [String] ?? []
                    let rule = connection["rule"] as? String ?? ""
                    process.terminate()
                    process.waitUntilExit()
                    return RouteVerification(host: host, chains: chains, rule: rule)
                }
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        throw MihomoError.routeNotVerified
    }

    func adaptiveSpeedTest(throughProxy proxyAddress: String) async throws -> AdaptiveSpeedResult {
        let pilot = try await downloadTest(bytes: 1_000_000, throughProxy: proxyAddress)

        let estimatedBytes = pilot.bodyDuration < 0.08
            ? 32_000_000
            : Int(pilot.bytesPerSecond * 1.0)
        let adaptiveBytes = min(32_000_000, max(2_000_000, estimatedBytes))

        let first = try await downloadTest(bytes: adaptiveBytes, throughProxy: proxyAddress)
        let second = try await downloadTest(bytes: adaptiveBytes, throughProxy: proxyAddress)
        let sampleSpeeds = [first.megabytesPerSecond, second.megabytesPerSecond]

        let perConnectionBytes = min(8_000_000, max(2_000_000, adaptiveBytes / 4))
        var parallelSpeed: Double?
        var parallelError: String?
        var parallelBytes = 0.0

        do {
            let parallel = try await parallelDownloadTest(
                perConnectionBytes: perConnectionBytes,
                connections: 4,
                throughProxy: proxyAddress
            )
            parallelSpeed = parallel.megabytesPerSecond
            parallelBytes = parallel.bytes
        } catch {
            parallelError = error.localizedDescription
        }

        return AdaptiveSpeedResult(
            pilot: pilot,
            sampleSpeeds: sampleSpeeds,
            parallelSpeed: parallelSpeed,
            adaptiveBytes: adaptiveBytes,
            totalBytes: pilot.bytes + first.bytes + second.bytes + parallelBytes,
            parallelError: parallelError
        )
    }

    func downloadTest(bytes: Int, throughProxy proxyAddress: String) async throws -> DownloadSample {
        let nonce = UUID().uuidString
        let url = "\(downloadURL)?bytes=\(bytes)&nonce=\(nonce)"
        let format = "%{http_code}\n%{size_download}\n%{time_total}\n%{time_starttransfer}\n"
        let output = try await curl([
            "--silent", "--show-error", "--location",
            "--noproxy", "",
            "--proxy", proxyAddress,
            "--connect-timeout", "8",
            "--max-time", "25",
            "--output", "/dev/null",
            "--write-out", format,
            url
        ])

        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.count >= 4,
              let status = Int(lines[0]),
              let received = Double(lines[1]),
              let totalDuration = Double(lines[2]),
              let startTransfer = Double(lines[3]),
              status == 200,
              received >= Double(bytes) * 0.95,
              totalDuration > 0,
              totalDuration >= startTransfer else {
            throw MihomoError.invalidDownloadResponse
        }

        let bodyDuration = max(totalDuration - startTransfer, 0.001)
        return DownloadSample(
            bytes: received,
            totalDuration: totalDuration,
            bodyDuration: bodyDuration,
            bytesPerSecond: received / bodyDuration
        )
    }

    private func parallelDownloadTest(
        perConnectionBytes: Int,
        connections: Int,
        throughProxy proxyAddress: String
    ) async throws -> ParallelDownloadResult {
        let start = ProcessInfo.processInfo.systemUptime
        let samples = try await withThrowingTaskGroup(of: DownloadSample.self) { group in
            for _ in 0..<connections {
                group.addTask {
                    try await self.downloadTest(bytes: perConnectionBytes, throughProxy: proxyAddress)
                }
            }

            var values: [DownloadSample] = []
            for try await sample in group {
                values.append(sample)
            }
            return values
        }

        let elapsed = max(ProcessInfo.processInfo.systemUptime - start, 0.001)
        let totalBytes = samples.reduce(0) { $0 + $1.bytes }
        return ParallelDownloadResult(
            bytes: totalBytes,
            duration: elapsed,
            bytesPerSecond: totalBytes / elapsed
        )
    }

    private func connectionIDs() async throws -> Set<String> {
        Set(try await fetchConnections().compactMap { $0["id"] as? String })
    }

    private func fetchConnections() async throws -> [[String: Any]] {
        let data = try await apiRequest("/connections", timeout: 2)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let connections = object["connections"] as? [[String: Any]] else {
            throw MihomoError.invalidResponse("connections 接口结构不正确")
        }
        return connections
    }

    private func apiRequest(_ path: String, timeout: Int = 10) async throws -> Data {
        let output = try await curl([
            "--silent", "--show-error", "--fail",
            "--max-time", String(timeout),
            "--unix-socket", socketPath,
            "http://localhost\(path)"
        ])
        return Data(output.utf8)
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MihomoError.invalidResponse("JSON 顶层结构不正确")
        }
        return object
    }

    private func pathSegment(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func makePath(_ path: String, query: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "localhost"
        components.path = path
        components.queryItems = query
        return components.percentEncodedPath + "?" + (components.percentEncodedQuery ?? "")
    }

    private func curl(_ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let stdout = Pipe()
                let stderr = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                process.arguments = arguments
                process.standardOutput = stdout
                process.standardError = stderr

                do {
                    try process.run()
                    let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
                    let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()

                    let output = String(decoding: outputData, as: UTF8.self)
                    let error = String(decoding: errorData, as: UTF8.self)
                    guard process.terminationStatus == 0 else {
                        continuation.resume(
                            throwing: MihomoError.commandFailed(
                                error.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                        )
                        return
                    }
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
