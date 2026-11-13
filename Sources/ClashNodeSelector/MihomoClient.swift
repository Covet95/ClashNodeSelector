import Foundation
import Darwin

enum MihomoError: LocalizedError {
    case socketUnavailable(String)
    case commandFailed(String)
    case invalidResponse(String)
    case noUsableGroup
    case invalidDownloadResponse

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
            return "下载测速服务没有返回完整的测试文件"
        }
    }
}

struct MihomoClient {
    private let socketPath: String
    private let delayURL = "https://www.gstatic.com/generate_204"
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

        let versionData = try await apiRequest("/version")
        let versionObject = try jsonObject(versionData)
        let version = versionObject["version"] as? String ?? "Mihomo"

        let configData = try await apiRequest("/configs")
        let config = try jsonObject(configData)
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

        let proxyData = try await apiRequest("/proxies")
        let root = try jsonObject(proxyData)
        guard let proxyMap = root["proxies"] as? [String: [String: Any]] else {
            throw MihomoError.invalidResponse("缺少 proxies 字段")
        }

        let groups = proxyMap.compactMap { name, value -> ProxyGroup? in
            guard let members = value["all"] as? [String] else { return nil }
            let type = value["type"] as? String ?? "Unknown"
            guard type == "Selector" else { return nil }
            return ProxyGroup(
                name: name,
                type: type,
                current: value["now"] as? String ?? "",
                members: members
            )
        }.sorted { lhs, rhs in
            if lhs.name == "PROXY" { return true }
            if rhs.name == "PROXY" { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let rulesData = try? await apiRequest("/rules")
        let rulesRoot = rulesData.flatMap { try? jsonObject($0) }
        let rules = rulesRoot?["rules"] as? [[String: Any]] ?? []
        let matchGroup = rules.first {
            ($0["type"] as? String)?.lowercased() == "match"
        }?["proxy"] as? String

        let activeGroup = groups.first(where: { $0.name == matchGroup })?.name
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
        let data = try await apiRequest("/proxies/\(pathSegment(group))")
        let object = try jsonObject(data)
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
        let data = try await apiRequest(path)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MihomoError.invalidResponse("延迟测试结果不是对象")
        }

        var results: [String: Double] = [:]
        for (name, value) in object {
            if let number = value as? NSNumber {
                results[name] = number.doubleValue
            }
        }
        return results
    }

    func downloadTest(bytes: Int, throughProxy proxyAddress: String) async throws -> DownloadSample {
        let nonce = UUID().uuidString
        let url = "\(downloadURL)?bytes=\(bytes)&nonce=\(nonce)"
        let format = "%{http_code}\\n%{size_download}\\n%{time_total}\\n%{speed_download}\\n"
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
              let duration = Double(lines[2]),
              let bytesPerSecond = Double(lines[3]),
              status == 200,
              received >= Double(bytes) * 0.95,
              duration > 0,
              bytesPerSecond > 0 else {
            throw MihomoError.invalidDownloadResponse
        }

        return DownloadSample(
            bytes: received,
            duration: duration,
            bytesPerSecond: bytesPerSecond
        )
    }

    private func apiRequest(_ path: String) async throws -> Data {
        let output = try await curl([
            "--silent", "--show-error", "--fail",
            "--max-time", "10",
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
        try await withCheckedThrowingContinuation { continuation in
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
                        continuation.resume(throwing: MihomoError.commandFailed(error.trimmingCharacters(in: .whitespacesAndNewlines)))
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
