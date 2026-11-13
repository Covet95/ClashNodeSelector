import Foundation

public protocol MihomoControlling: Sendable {
    func fetchSnapshot(settings: ControllerSettings) async throws -> CoreSnapshot
    func currentSelection(group: String, settings: ControllerSettings) async throws -> String
    func selectNode(_ node: String, in group: String, settings: ControllerSettings) async throws
    func restoreNodeSync(_ node: String, in group: String, settings: ControllerSettings) throws
    func testAllDelays(in group: String, settings: ControllerSettings) async throws -> [String: Double]
    func testNodeDelay(_ node: String, settings: ControllerSettings) async throws -> Double
    func verifyRoute(
        for node: String,
        through proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings
    ) async throws -> RouteVerification
    func adaptiveSpeedTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> AdaptiveSpeedResult
}

public enum SnapshotParser {
    private static let nonLeafTypes: Set<String> = [
        "direct", "reject", "rejectdrop", "pass", "compatible",
        "selector", "urltest", "fallback", "loadbalance"
    ]
    private static let groupTypes: Set<String> = [
        "selector", "urltest", "fallback", "loadbalance"
    ]

    public static func buildSnapshot(
        versionObject: [String: Any],
        configObject: [String: Any],
        proxiesObject: [String: Any],
        rulesObject: [String: Any]?,
        speedHost: String,
        controllerDescription: String
    ) throws -> CoreSnapshot {
        let version = versionObject["version"] as? String ?? "Mihomo"
        let proxyAddress = try extractProxyAddress(from: configObject)
        let coreMode = (configObject["mode"] as? String ?? "rule").lowercased()

        guard let proxyMap = proxiesObject["proxies"] as? [String: [String: Any]] else {
            throw MihomoError.invalidResponse("缺少 proxies 字段")
        }

        var nodesByGroup: [String: [NodeDescriptor]] = [:]
        let groups = proxyMap.compactMap { name, value -> ProxyGroup? in
            guard let members = value["all"] as? [String],
                  (value["type"] as? String) == "Selector" else { return nil }

            var seen = Set<String>()
            var leafNodes: [NodeDescriptor] = []
            var subGroups: [String] = []

            for memberName in members where seen.insert(memberName).inserted {
                guard let info = proxyMap[memberName] else { continue }
                let type = info["type"] as? String ?? "Unknown"
                let normalized = type.lowercased()
                if groupTypes.contains(normalized) {
                    subGroups.append(memberName)
                } else if !nonLeafTypes.contains(normalized) {
                    leafNodes.append(NodeDescriptor(name: memberName, type: type))
                }
            }

            nodesByGroup[name] = leafNodes
            return ProxyGroup(
                name: name,
                type: "Selector",
                current: value["now"] as? String ?? "",
                members: members,
                leafCount: leafNodes.count,
                subGroupNames: subGroups
            )
        }.sorted { lhs, rhs in
            if lhs.name == "PROXY" { return true }
            if rhs.name == "PROXY" { return false }
            if lhs.leafCount != rhs.leafCount {
                if lhs.leafCount == 0 { return false }
                if rhs.leafCount == 0 { return true }
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        guard !groups.isEmpty else {
            throw MihomoError.noUsableGroup
        }

        let rules = rulesObject?["rules"] as? [[String: Any]] ?? []
        let ruleMatch = matchRule(forHost: speedHost, in: rules)

        var directRuleWarning: String?
        if coreMode == "direct" {
            directRuleWarning = "当前 Clash 处于 Direct（直连）模式，测速流量不会经过代理节点；请先切换为 Rule 或 Global 模式。"
        } else if let ruleMatch, ["direct", "reject", "reject-drop"].contains(ruleMatch.proxy.lowercased()) {
            directRuleWarning = "规则「\(ruleMatch.type) \(ruleMatch.payload)」将 \(speedHost) 定向到 \(ruleMatch.proxy)，测速流量可能绕过候选节点。"
        }

        let initialCandidate = (coreMode == "global" && groups.contains(where: { $0.name == "GLOBAL" }))
            ? "GLOBAL"
            : (ruleMatch.flatMap { match in groups.first(where: { $0.name == match.proxy })?.name }
                ?? groups.first(where: { $0.name == "PROXY" })?.name
                ?? groups.first?.name)

        let activeGroup = resolveEffectiveSelectorGroup(
            startingAt: initialCandidate,
            groups: groups,
            nodesByGroup: nodesByGroup
        ) ?? groups.first?.name

        guard let activeGroup else {
            throw MihomoError.noUsableGroup
        }

        return CoreSnapshot(
            version: version,
            coreMode: coreMode,
            groups: groups,
            nodesByGroup: nodesByGroup,
            activeGroupName: activeGroup,
            proxyAddress: proxyAddress,
            controllerDescription: controllerDescription,
            directRuleWarning: directRuleWarning
        )
    }

    public static func extractProxyAddress(from config: [String: Any]) throws -> String {
        let mixedPort = config["mixed-port"] as? Int ?? 0
        let httpPort = config["port"] as? Int ?? 0
        let socksPort = config["socks-port"] as? Int ?? 0

        let authPrefix: String
        if let authList = config["authentication"] as? [String],
           let first = authList.first,
           let colon = first.firstIndex(of: ":") {
            let user = String(first[..<colon])
            let pass = String(first[first.index(after: colon)...])
            let encodedUser = user.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? user
            let encodedPass = pass.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? pass
            authPrefix = "\(encodedUser):\(encodedPass)@"
        } else {
            authPrefix = ""
        }

        if mixedPort > 0 {
            return "http://\(authPrefix)127.0.0.1:\(mixedPort)"
        }
        if httpPort > 0 {
            return "http://\(authPrefix)127.0.0.1:\(httpPort)"
        }
        if socksPort > 0 {
            return "socks5h://\(authPrefix)127.0.0.1:\(socksPort)"
        }
        throw MihomoError.invalidResponse("没有找到可用于下载测速的本地 HTTP/SOCKS 代理端口")
    }

    private static func resolveEffectiveSelectorGroup(
        startingAt startName: String?,
        groups: [ProxyGroup],
        nodesByGroup: [String: [NodeDescriptor]]
    ) -> String? {
        var currentName = startName
        var visited = Set<String>()

        while let name = currentName, visited.insert(name).inserted {
            guard let group = groups.first(where: { $0.name == name }) else { break }
            if (nodesByGroup[name]?.count ?? 0) > 0 {
                return name
            }
            if groups.contains(where: { $0.name == group.current }) {
                currentName = group.current
            } else if let firstSubSelector = group.subGroupNames.first(where: { sub in
                (nodesByGroup[sub]?.count ?? 0) > 0
            }) {
                return firstSubSelector
            } else {
                break
            }
        }

        return groups.first(where: { ($0.leafCount) > 0 })?.name ?? startName
    }

    private static func matchRule(
        forHost host: String,
        in rules: [[String: Any]]
    ) -> (type: String, payload: String, proxy: String)? {
        let lowerHost = host.lowercased()
        for rule in rules {
            guard let type = rule["type"] as? String,
                  let proxy = rule["proxy"] as? String else { continue }
            let payload = (rule["payload"] as? String ?? "").lowercased()
            let upperType = type.uppercased()

            switch upperType {
            case "DOMAIN":
                if payload == lowerHost {
                    return (type, payload, proxy)
                }
            case "DOMAIN-SUFFIX":
                if lowerHost == payload || lowerHost.hasSuffix(".\(payload)") {
                    return (type, payload, proxy)
                }
            case "DOMAIN-KEYWORD":
                if !payload.isEmpty && lowerHost.contains(payload) {
                    return (type, payload, proxy)
                }
            case "MATCH":
                return (type, payload, proxy)
            default:
                continue
            }
        }
        return nil
    }
}

public struct MihomoClient: MihomoControlling, Sendable {
    private let transport: HTTPTransport
    private let downloader: DownloadRunner
    private let delayURL = "https://www.gstatic.com/generate_204"

    public init(
        transport: HTTPTransport = HTTPTransport(),
        downloader: DownloadRunner = DownloadRunner()
    ) {
        self.transport = transport
        self.downloader = downloader
    }

    public func fetchSnapshot(settings: ControllerSettings) async throws -> CoreSnapshot {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let speedTarget = (try? SpeedTarget.resolve(preset: settings.speedPreset, customURL: settings.customSpeedURL)) ?? .cloudflare

        async let versionData = transport.request(endpoint: endpoint, pathAndQuery: "/version")
        async let configData = transport.request(endpoint: endpoint, pathAndQuery: "/configs")
        async let proxiesData = transport.request(endpoint: endpoint, pathAndQuery: "/proxies")
        async let rulesData = try? transport.request(endpoint: endpoint, pathAndQuery: "/rules")

        let versionObj = try jsonObject(await versionData)
        let configObj = try jsonObject(await configData)
        let proxiesObj = try jsonObject(await proxiesData)
        let rulesObj = await rulesData.flatMap { try? jsonObject($0) }

        return try SnapshotParser.buildSnapshot(
            versionObject: versionObj,
            configObject: configObj,
            proxiesObject: proxiesObj,
            rulesObject: rulesObj,
            speedHost: speedTarget.host,
            controllerDescription: endpoint.displayDescription
        )
    }

    public func currentSelection(group: String, settings: ControllerSettings) async throws -> String {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let data = try await transport.request(endpoint: endpoint, pathAndQuery: "/proxies/\(pathSegment(group))")
        let object = try jsonObject(data)
        guard let name = object["now"] as? String else {
            throw MihomoError.invalidResponse("节点组没有返回当前选择")
        }
        return name
    }

    public func selectNode(_ node: String, in group: String, settings: ControllerSettings) async throws {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let body = try JSONSerialization.data(withJSONObject: ["name": node])
        _ = try await transport.request(
            endpoint: endpoint,
            method: "PUT",
            pathAndQuery: "/proxies/\(pathSegment(group))",
            body: body,
            timeoutSeconds: 8
        )
    }

    public func restoreNodeSync(_ node: String, in group: String, settings: ControllerSettings) throws {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let body = try JSONSerialization.data(withJSONObject: ["name": node])
        _ = try transport.requestSync(
            endpoint: endpoint,
            method: "PUT",
            pathAndQuery: "/proxies/\(pathSegment(group))",
            body: body,
            timeoutSeconds: 1.5
        )
    }

    public func testAllDelays(in group: String, settings: ControllerSettings) async throws -> [String: Double] {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let path = makePath(
            "/group/\(group)/delay",
            query: [
                URLQueryItem(name: "url", value: delayURL),
                URLQueryItem(name: "timeout", value: "6000")
            ]
        )
        let data = try await transport.request(endpoint: endpoint, pathAndQuery: path, timeoutSeconds: 30)
        let object = try JSONSerialization.jsonObject(with: data)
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

    public func testNodeDelay(_ node: String, settings: ControllerSettings) async throws -> Double {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let path = makePath(
            "/proxies/\(node)/delay",
            query: [
                URLQueryItem(name: "url", value: delayURL),
                URLQueryItem(name: "timeout", value: "5000")
            ]
        )
        let data = try await transport.request(endpoint: endpoint, pathAndQuery: path, timeoutSeconds: 8)
        let object = try jsonObject(data)
        guard let delay = object["delay"] as? NSNumber, delay.doubleValue > 0 else {
            throw MihomoError.invalidResponse("节点没有返回有效延迟")
        }
        return delay.doubleValue
    }

    public func verifyRoute(
        for node: String,
        through proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings
    ) async throws -> RouteVerification {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let baseline = try await connectionIDs(endpoint: endpoint)
        let nonce = UUID().uuidString
        let url = target.makeProbeURL(nonce: nonce)

        let (process, readStderr) = try downloader.startRouteProbeProcess(url: url, proxyAddress: proxyAddress)

        let terminateProbe: @Sendable () -> Void = {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        return try await withTaskCancellationHandler {
            defer { terminateProbe() }

            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                try Task.checkCancellation()

                if let connections = try? await fetchConnections(endpoint: endpoint),
                   let matched = try matchObservedConnection(
                       in: connections,
                       baseline: baseline,
                       targetHost: target.host,
                       candidateNode: node
                   ) {
                    terminateProbe()
                    return matched
                }

                if !process.isRunning {
                    if let connections = try? await fetchConnections(endpoint: endpoint),
                       let matched = try matchObservedConnection(
                           in: connections,
                           baseline: baseline,
                           targetHost: target.host,
                           candidateNode: node
                       ) {
                        return matched
                    }
                    let errDetail = readStderr()
                    throw MihomoError.routeNotVerified(errDetail.isEmpty ? nil : errDetail)
                }

                try await Task.sleep(nanoseconds: 50_000_000)
            }

            let errDetail = readStderr()
            throw MihomoError.routeNotVerified(errDetail.isEmpty ? nil : errDetail)
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    public func adaptiveSpeedTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> AdaptiveSpeedResult {
        onProgress("1 MB 预热估算", nil)
        let pilotURL = target.makeDownloadURL(bytes: 2_000_000, nonce: UUID().uuidString)
        let pilotTrace = try await downloader.streamDownload(
            url: pilotURL,
            proxyAddress: proxyAddress,
            targetActiveDuration: 1.5,
            maxBytes: 2_000_000,
            maxWallTime: 12
        ) { _, rate in
            onProgress("预热探测中", rate)
        }
        let pilot = ThroughputCalculator.calculateSingleStream(trace: pilotTrace)

        let adaptiveCap = min(32_000_000, max(3_000_000, Int(pilot.bytesPerSecond * 4.0)))
        let singleURL1 = target.makeDownloadURL(bytes: adaptiveCap, nonce: UUID().uuidString)
        let singleURL2 = target.makeDownloadURL(bytes: adaptiveCap, nonce: UUID().uuidString)

        onProgress("单连接第 1 轮", pilot.bytesPerSecond)
        let firstTrace = try await downloader.streamDownload(
            url: singleURL1,
            proxyAddress: proxyAddress,
            targetActiveDuration: 3.5,
            maxBytes: Double(adaptiveCap),
            maxWallTime: 20
        ) { _, rate in
            onProgress("单连接第 1 轮", rate)
        }
        let first = ThroughputCalculator.calculateSingleStream(trace: firstTrace)

        onProgress("单连接第 2 轮", first.bytesPerSecond)
        let secondTrace = try await downloader.streamDownload(
            url: singleURL2,
            proxyAddress: proxyAddress,
            targetActiveDuration: 3.5,
            maxBytes: Double(adaptiveCap),
            maxWallTime: 20
        ) { _, rate in
            onProgress("单连接第 2 轮", rate)
        }
        let second = ThroughputCalculator.calculateSingleStream(trace: secondTrace)

        let sampleSpeeds = [first.megabytesPerSecond, second.megabytesPerSecond]

        let perConnectionCap = min(12_000_000, max(3_000_000, Int(pilot.bytesPerSecond * 1.1)))
        var parallelSpeed: Double?
        var parallelError: String?
        var parallelBytes = 0.0
        var loadedDelayMs: Double?

        onProgress("4 路并发与满载延迟", second.bytesPerSecond)
        do {
            let (parallel, loadedDelay) = try await parallelDownloadWithLoadedLatency(
                nodeName: nodeName,
                perConnectionBytes: perConnectionCap,
                connections: 4,
                throughProxy: proxyAddress,
                target: target,
                settings: settings,
                onProgress: onProgress
            )
            parallelSpeed = parallel.megabytesPerSecond
            parallelBytes = parallel.bytes
            loadedDelayMs = loadedDelay
            if parallel.successfulStreams < parallel.totalStreams {
                parallelError = "并发仅 \(parallel.successfulStreams)/\(parallel.totalStreams) 路完成"
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            parallelError = error.localizedDescription
        }

        return AdaptiveSpeedResult(
            pilot: pilot,
            sampleSpeeds: sampleSpeeds,
            parallelSpeed: parallelSpeed,
            loadedDelayMs: loadedDelayMs,
            adaptiveBytes: adaptiveCap,
            totalBytes: pilot.bytes + first.bytes + second.bytes + parallelBytes,
            parallelError: parallelError
        )
    }

    private func parallelDownloadWithLoadedLatency(
        nodeName: String,
        perConnectionBytes: Int,
        connections: Int,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> (ParallelDownloadResult, Double?) {
        final class AggregateProgress: @unchecked Sendable {
            let lock = NSLock()
            let startTime = ProcessInfo.processInfo.systemUptime
            var streamBytes: [Int: Double] = [:]
            var firstDataTime: Double?
            var lastReportTime: Double = 0

            func update(streamIndex: Int, bytes: Double) -> Double? {
                let now = ProcessInfo.processInfo.systemUptime
                return lock.withLock {
                    streamBytes[streamIndex] = bytes
                    if firstDataTime == nil && bytes > 0 {
                        firstDataTime = now
                    }
                    guard let first = firstDataTime,
                          now - first >= 0.25,
                          now - lastReportTime >= 0.2 else {
                        return nil
                    }
                    lastReportTime = now
                    let total = streamBytes.values.reduce(0, +)
                    let dt = now - first
                    return total / dt
                }
            }
        }

        let progressTracker = AggregateProgress()
        let loadedLatencyTask = Task<Double?, Never> {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return nil }
            return try? await self.testNodeDelay(nodeName, settings: settings)
        }
        defer { loadedLatencyTask.cancel() }

        let streamResults: [Result<StreamTrace, Error>] = await withTaskGroup(
            of: Result<StreamTrace, Error>.self
        ) { group in
            for streamIndex in 0..<connections {
                group.addTask {
                    do {
                        let url = target.makeDownloadURL(bytes: perConnectionBytes, nonce: UUID().uuidString)
                        let trace = try await self.downloader.streamDownload(
                            url: url,
                            proxyAddress: proxyAddress,
                            targetActiveDuration: 3.5,
                            maxBytes: Double(perConnectionBytes),
                            maxWallTime: 22
                        ) { bytes, _ in
                            if let aggRate = progressTracker.update(streamIndex: streamIndex, bytes: bytes) {
                                onProgress("4 路并发测速中", aggRate)
                            }
                        }
                        return .success(trace)
                    } catch {
                        return .failure(error)
                    }
                }
            }

            var outcomes: [Result<StreamTrace, Error>] = []
            for await item in group {
                outcomes.append(item)
            }
            return outcomes
        }

        try Task.checkCancellation()

        var traces: [StreamTrace] = []
        var firstError: Error?
        for item in streamResults {
            switch item {
            case .success(let trace):
                traces.append(trace)
            case .failure(let error):
                if error is CancellationError {
                    throw error
                }
                if firstError == nil {
                    firstError = error
                }
            }
        }

        guard !traces.isEmpty else {
            throw firstError ?? MihomoError.invalidDownloadResponse
        }

        let parallelResult = ThroughputCalculator.calculateParallelStreams(
            traces: traces,
            expectedStreams: connections
        )
        let loadedDelay = await loadedLatencyTask.value
        return (parallelResult, loadedDelay)
    }

    private func matchObservedConnection(
        in connections: [[String: Any]],
        baseline: Set<String>,
        targetHost: String,
        candidateNode: String
    ) throws -> RouteVerification? {
        for connection in connections {
            let identifier = connection["id"] as? String ?? ""
            guard !baseline.contains(identifier) else { continue }

            let metadata = connection["metadata"] as? [String: Any] ?? [:]
            let host = Self.extractObservedHost(from: metadata)
            guard host.localizedCaseInsensitiveContains(targetHost) else { continue }

            let chains = connection["chains"] as? [String] ?? []
            let rule = connection["rule"] as? String ?? ""
            guard chains.contains(candidateNode) else {
                throw MihomoError.routeMismatch(chains)
            }
            return RouteVerification(host: host, chains: chains, rule: rule)
        }
        return nil
    }

    private static func extractObservedHost(from metadata: [String: Any]) -> String {
        let host = (metadata["host"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty { return host }
        return (metadata["sniffHost"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func connectionIDs(endpoint: ControllerEndpoint) async throws -> Set<String> {
        Set(try await fetchConnections(endpoint: endpoint).compactMap { $0["id"] as? String })
    }

    private func fetchConnections(endpoint: ControllerEndpoint) async throws -> [[String: Any]] {
        let data = try await transport.request(endpoint: endpoint, pathAndQuery: "/connections", timeoutSeconds: 2)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let connections = object["connections"] as? [[String: Any]] else {
            throw MihomoError.invalidResponse("connections 接口结构不正确")
        }
        return connections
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
}
