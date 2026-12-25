import Foundation

public struct BurstProbeResult: Sendable {
    public let sample: DownloadSample
    public let route: RouteVerification

    public init(sample: DownloadSample, route: RouteVerification) {
        self.sample = sample
        self.route = route
    }
}

public protocol MihomoControlling: Sendable {
    func fetchSnapshot(settings: ControllerSettings) async throws -> CoreSnapshot
    func currentSelection(group: String, settings: ControllerSettings) async throws -> String
    func selectNode(_ node: String, in group: String, settings: ControllerSettings) async throws
    func restoreNodeSync(_ node: String, in group: String, settings: ControllerSettings) throws
    func testAllDelays(in group: String, settings: ControllerSettings) async throws -> [String: Double]
    func testNodeDelay(_ node: String, settings: ControllerSettings) async throws -> Double
    func testNodeDelay(
        _ node: String,
        url: String,
        expectedStatus: String?,
        timeoutMs: Int,
        settings: ControllerSettings
    ) async throws -> Double
    func verifyRoute(
        for node: String,
        through proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings
    ) async throws -> RouteVerification
    func fastBurstTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        durationSeconds: Double,
        maxBytes: Int,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ liveBytesPerSecond: Double?) -> Void
    ) async throws -> BurstProbeResult
    func adaptiveSpeedTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        pilotHint: DownloadSample?,
        profile: ScenarioProfile,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> AdaptiveSpeedResult
}

public extension MihomoControlling {
    func testNodeDelay(
        _ node: String,
        url: String,
        expectedStatus: String?,
        timeoutMs: Int,
        settings: ControllerSettings
    ) async throws -> Double {
        try await testNodeDelay(node, settings: settings)
    }

    func testServiceProbe(
        node: String,
        probe: ServiceProbeID,
        settings: ControllerSettings
    ) async -> Double? {
        try? await testNodeDelay(
            node,
            url: probe.probeURL,
            expectedStatus: probe.expectedStatus,
            timeoutMs: probe.timeoutMs,
            settings: settings
        )
    }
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

        let rules = rulesObject?["rules"] as? [[String: Any]] ?? []
        let defaultMatchGroup = rules.first(where: { ($0["type"] as? String)?.uppercased() == "MATCH" })?["proxy"] as? String

        var nodesByGroup: [String: [NodeDescriptor]] = [:]
        var rawGroups: [(name: String, current: String, members: [String], leafCount: Int, subGroups: [String])] = []

        for (name, value) in proxyMap {
            guard let members = value["all"] as? [String],
                  (value["type"] as? String) == "Selector" else { continue }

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
            rawGroups.append((
                name: name,
                current: value["now"] as? String ?? "",
                members: members,
                leafCount: leafNodes.count,
                subGroups: subGroups
            ))
        }

        // Compute main default route chain from MATCH / GLOBAL so we know which sub-groups are isolated (non-disruptive)
        let mainEntry = (coreMode == "global") ? "GLOBAL" : (defaultMatchGroup ?? "PROXY")
        let mainChainSet = Set(traceChain(startingAt: mainEntry, proxyMap: proxyMap))

        let groups: [ProxyGroup] = rawGroups.map { item in
            let chain = traceChain(startingAt: item.name, proxyMap: proxyMap)
            let isDedicated = coreMode == "rule"
                && !mainChainSet.contains(item.name)
                && item.name != "GLOBAL"
                && item.name != "PROXY"
            return ProxyGroup(
                name: item.name,
                type: "Selector",
                current: item.current,
                members: item.members,
                leafCount: item.leafCount,
                subGroupNames: item.subGroups,
                resolvedChain: chain,
                isDedicatedSubGroup: isDedicated
            )
        }.sorted { lhs, rhs in
            if coreMode == "rule" {
                if lhs.name == "GLOBAL" && rhs.name != "GLOBAL" { return false }
                if rhs.name == "GLOBAL" && lhs.name != "GLOBAL" { return true }
            }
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
                ?? groups.first(where: { $0.name != "GLOBAL" && $0.leafCount > 0 })?.name
                ?? groups.first?.name)

        let activeGroup = resolveEffectiveSelectorGroup(
            startingAt: initialCandidate,
            coreMode: coreMode,
            groups: groups,
            nodesByGroup: nodesByGroup
        ) ?? groups.first?.name

        if coreMode == "rule", activeGroup == "GLOBAL", directRuleWarning == nil {
            directRuleWarning = "当前处于 RULE 模式，修改 GLOBAL 分组不会影响实际代理流量；请先在左上角切换为实际生效的代理分组，或在 Clash 中切为 Global 模式。"
        }

        guard let activeGroup else {
            throw MihomoError.noUsableGroup
        }

        return CoreSnapshot(
            version: version,
            coreMode: coreMode,
            groups: groups,
            nodesByGroup: nodesByGroup,
            activeGroupName: activeGroup,
            defaultMatchGroupName: defaultMatchGroup,
            proxyAddress: proxyAddress,
            controllerDescription: controllerDescription,
            directRuleWarning: directRuleWarning
        )
    }

    private static func traceChain(startingAt startName: String, proxyMap: [String: [String: Any]]) -> [String] {
        var chain: [String] = []
        var cursor: String? = startName
        var visited = Set<String>()

        while let name = cursor, visited.insert(name).inserted {
            chain.append(name)
            guard let obj = proxyMap[name],
                  let next = obj["now"] as? String,
                  !next.isEmpty else {
                break
            }
            cursor = next
        }
        return chain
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
        coreMode: String,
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

        if coreMode == "rule",
           let nonGlobal = groups.first(where: { $0.leafCount > 0 && $0.name != "GLOBAL" })?.name {
            return nonGlobal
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
    private let defaultDelayURL = "https://www.gstatic.com/generate_204"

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
                URLQueryItem(name: "url", value: defaultDelayURL),
                URLQueryItem(name: "timeout", value: "5500")
            ]
        )
        let data = try await transport.request(endpoint: endpoint, pathAndQuery: path, timeoutSeconds: 28)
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
        try await testNodeDelay(
            node,
            url: defaultDelayURL,
            expectedStatus: "204",
            timeoutMs: 4000,
            settings: settings
        )
    }

    public func testNodeDelay(
        _ node: String,
        url: String,
        expectedStatus: String?,
        timeoutMs: Int,
        settings: ControllerSettings
    ) async throws -> Double {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        var queryItems = [
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "timeout", value: String(timeoutMs))
        ]
        if let expectedStatus, !expectedStatus.isEmpty {
            queryItems.append(URLQueryItem(name: "expected", value: expectedStatus))
        }
        let path = makePath("/proxies/\(node)/delay", query: queryItems)
        let timeoutSec = max(3.0, Double(timeoutMs) / 1000.0 + 2.0)

        let data: Data
        do {
            data = try await transport.request(endpoint: endpoint, pathAndQuery: path, timeoutSeconds: timeoutSec)
        } catch let MihomoError.httpStatus(code, _) where code == 400 && expectedStatus != nil {
            // Fallback for older Clash cores that do not recognize `expected` query parameter.
            let fallbackPath = makePath("/proxies/\(node)/delay", query: [
                URLQueryItem(name: "url", value: url),
                URLQueryItem(name: "timeout", value: String(timeoutMs))
            ])
            data = try await transport.request(endpoint: endpoint, pathAndQuery: fallbackPath, timeoutSeconds: timeoutSec)
        }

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

        let probeHandle = try downloader.startRouteProbeStream(url: url, proxyAddress: proxyAddress)

        return try await withTaskCancellationHandler {
            defer { probeHandle.cancel() }

            let deadline = Date().addingTimeInterval(4.5)
            while Date() < deadline {
                try Task.checkCancellation()

                if let connections = try? await fetchConnections(endpoint: endpoint),
                   let matched = try matchObservedConnection(
                       in: connections,
                       baseline: baseline,
                       targetHost: target.host,
                       candidateNode: node
                   ) {
                    probeHandle.cancel()
                    return matched
                }

                if !probeHandle.isRunning {
                    if let connections = try? await fetchConnections(endpoint: endpoint),
                       let matched = try matchObservedConnection(
                           in: connections,
                           baseline: baseline,
                           targetHost: target.host,
                           candidateNode: node
                       ) {
                        return matched
                    }
                    let errDetail = probeHandle.latestErrorDescription()
                    throw MihomoError.routeNotVerified(errDetail.isEmpty ? nil : errDetail)
                }

                try await Task.sleep(nanoseconds: 45_000_000)
            }

            let errDetail = probeHandle.latestErrorDescription()
            throw MihomoError.routeNotVerified(errDetail.isEmpty ? nil : errDetail)
        } onCancel: {
            probeHandle.cancel()
        }
    }

    /// Stage 1 Fast Burst: concurrently streams data and verifies the active `/connections` route inline without extra probe requests.
    public func fastBurstTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        durationSeconds: Double = 1.5,
        maxBytes: Int = 8_000_000,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ liveBytesPerSecond: Double?) -> Void
    ) async throws -> BurstProbeResult {
        let endpoint = try ControllerEndpoint.resolve(settings: settings)
        let baseline = (try? await connectionIDs(endpoint: endpoint)) ?? []
        let url = target.makeDownloadURL(bytes: maxBytes, nonce: UUID().uuidString)

        final class RouteBox: @unchecked Sendable {
            private let lock = NSLock()
            private var result: Result<RouteVerification, Error>?

            func store(_ value: Result<RouteVerification, Error>) {
                lock.withLock {
                    if result == nil {
                        result = value
                    }
                }
            }

            func load() -> Result<RouteVerification, Error>? {
                lock.withLock { result }
            }
        }

        let routeBox = RouteBox()

        return try await withThrowingTaskGroup(of: StreamTrace?.self) { group in
            group.addTask {
                let trace = try await self.downloader.streamDownload(
                    url: url,
                    proxyAddress: proxyAddress,
                    targetActiveDuration: durationSeconds,
                    maxBytes: Double(maxBytes),
                    maxWallTime: 12
                ) { _, rate in
                    onProgress(rate)
                }
                return trace
            }

            group.addTask {
                let deadline = Date().addingTimeInterval(durationSeconds + 2.5)
                while Date() < deadline && !Task.isCancelled {
                    if let connections = try? await self.fetchConnections(endpoint: endpoint) {
                        do {
                            if let matched = try self.matchObservedConnection(
                                in: connections,
                                baseline: baseline,
                                targetHost: target.host,
                                candidateNode: nodeName
                            ) {
                                routeBox.store(.success(matched))
                                return nil
                            }
                        } catch {
                            routeBox.store(.failure(error))
                            throw error
                        }
                    }
                    try? await Task.sleep(nanoseconds: 55_000_000)
                }
                return nil
            }

            var capturedTrace: StreamTrace?
            do {
                while let outcome = try await group.next() {
                    if let trace = outcome {
                        capturedTrace = trace
                        // Once the download finishes, stop the route watcher quickly after one final check.
                        if routeBox.load() == nil,
                           let connections = try? await self.fetchConnections(endpoint: endpoint) {
                            if let matched = try self.matchObservedConnection(
                                in: connections,
                                baseline: baseline,
                                targetHost: target.host,
                                candidateNode: nodeName
                            ) {
                                routeBox.store(.success(matched))
                            }
                        }
                        group.cancelAll()
                        break
                    }
                }
            } catch {
                group.cancelAll()
                throw error
            }

            guard let trace = capturedTrace else {
                throw MihomoError.invalidDownloadResponse
            }

            let verifiedRoute: RouteVerification
            switch routeBox.load() {
            case .success(let route):
                verifiedRoute = route
            case .failure(let err):
                throw err
            case .none:
                // Fallback quick route verification if short transfer closed before `/connections` snapshot saw it.
                verifiedRoute = try await self.verifyRoute(
                    for: nodeName,
                    through: proxyAddress,
                    target: target,
                    settings: settings
                )
            }

            let sample = ThroughputCalculator.calculateSingleStream(trace: trace)
            return BurstProbeResult(sample: sample, route: verifiedRoute)
        }
    }

    public func adaptiveSpeedTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        pilotHint: DownloadSample? = nil,
        profile: ScenarioProfile = .streaming,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> AdaptiveSpeedResult {
        let pilot: DownloadSample
        if let pilotHint {
            pilot = pilotHint
        } else {
            onProgress("1.5s 摸底预热", nil)
            let pilotURL = target.makeDownloadURL(bytes: 3_000_000, nonce: UUID().uuidString)
            let pilotTrace = try await downloader.streamDownload(
                url: pilotURL,
                proxyAddress: proxyAddress,
                targetActiveDuration: 1.4,
                maxBytes: 3_000_000,
                maxWallTime: 12
            ) { _, rate in
                onProgress("摸底探测中", rate)
            }
            pilot = ThroughputCalculator.calculateSingleStream(trace: pilotTrace)
        }

        // Realtime profile focuses on Bufferbloat under 4-stream saturation without wasting 2x32MB single-stream transfers.
        if profile == .realtime {
            let perStreamCap = min(7_000_000, max(2_500_000, Int(pilot.bytesPerSecond * 0.9)))
            onProgress("4 路满载抗膨胀压测", pilot.bytesPerSecond)
            let (parallel, loadedDelay) = try await parallelDownloadWithLoadedLatency(
                nodeName: nodeName,
                perConnectionBytes: perStreamCap,
                connections: 4,
                durationSeconds: 2.5,
                probeTwice: true,
                throughProxy: proxyAddress,
                target: target,
                settings: settings,
                onProgress: onProgress
            )
            var parallelErr: String?
            if parallel.successfulStreams < parallel.totalStreams {
                parallelErr = "并发仅 \(parallel.successfulStreams)/\(parallel.totalStreams) 路完成"
            }
            return AdaptiveSpeedResult(
                pilot: pilot,
                sampleSpeeds: [pilot.megabytesPerSecond],
                parallelSpeed: parallel.megabytesPerSecond,
                loadedDelayMs: loadedDelay,
                adaptiveBytes: perStreamCap,
                totalBytes: (pilotHint == nil ? pilot.bytes : 0) + parallel.bytes,
                parallelError: parallelErr,
                sparklineMBps: pilot.sparklineMBps
            )
        }

        // Streaming / Bulk profile: 1 full steady-state single stream (paired with Stage 1 pilot or 2nd stream) + 4-way parallel
        let adaptiveCap = min(28_000_000, max(3_000_000, Int(pilot.bytesPerSecond * 3.6)))
        let singleURL1 = target.makeDownloadURL(bytes: adaptiveCap, nonce: UUID().uuidString)

        onProgress("稳态单连接测速", pilot.bytesPerSecond)
        let firstTrace = try await downloader.streamDownload(
            url: singleURL1,
            proxyAddress: proxyAddress,
            targetActiveDuration: 3.2,
            maxBytes: Double(adaptiveCap),
            maxWallTime: 18
        ) { _, rate in
            onProgress("稳态单连接测速", rate)
        }
        let first = ThroughputCalculator.calculateSingleStream(trace: firstTrace)

        var sampleSpeeds = [pilot.megabytesPerSecond, first.megabytesPerSecond]
        var extraSingleBytes = 0.0
        var chosenSparkline = first.sparklineMBps.isEmpty ? pilot.sparklineMBps : first.sparklineMBps

        // Only run a confirmation 2nd full single-stream round if pilot and steady diverged significantly (>30%)
        let avgFirst = (pilot.megabytesPerSecond + first.megabytesPerSecond) / 2.0
        if avgFirst > 0, abs(first.megabytesPerSecond - pilot.megabytesPerSecond) / avgFirst > 0.30 {
            let singleURL2 = target.makeDownloadURL(bytes: adaptiveCap, nonce: UUID().uuidString)
            onProgress("单连接复核采样", first.bytesPerSecond)
            let secondTrace = try await downloader.streamDownload(
                url: singleURL2,
                proxyAddress: proxyAddress,
                targetActiveDuration: 2.8,
                maxBytes: Double(adaptiveCap),
                maxWallTime: 18
            ) { _, rate in
                onProgress("单连接复核采样", rate)
            }
            let second = ThroughputCalculator.calculateSingleStream(trace: secondTrace)
            sampleSpeeds = [first.megabytesPerSecond, second.megabytesPerSecond]
            extraSingleBytes = second.bytes
            if !second.sparklineMBps.isEmpty {
                chosenSparkline = second.sparklineMBps
            }
        }

        let perConnectionCap = min(10_000_000, max(2_500_000, Int(first.bytesPerSecond * 1.05)))
        var parallelSpeed: Double?
        var parallelError: String?
        var parallelBytes = 0.0
        var loadedDelayMs: Double?

        onProgress("4 路并发与满载延迟", first.bytesPerSecond)
        do {
            let (parallel, loadedDelay) = try await parallelDownloadWithLoadedLatency(
                nodeName: nodeName,
                perConnectionBytes: perConnectionCap,
                connections: 4,
                durationSeconds: 3.0,
                probeTwice: false,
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

        let newBytes = (pilotHint == nil ? pilot.bytes : 0) + first.bytes + extraSingleBytes + parallelBytes
        return AdaptiveSpeedResult(
            pilot: pilot,
            sampleSpeeds: sampleSpeeds,
            parallelSpeed: parallelSpeed,
            loadedDelayMs: loadedDelayMs,
            adaptiveBytes: adaptiveCap,
            totalBytes: newBytes,
            parallelError: parallelError,
            sparklineMBps: chosenSparkline
        )
    }

    private func parallelDownloadWithLoadedLatency(
        nodeName: String,
        perConnectionBytes: Int,
        connections: Int,
        durationSeconds: Double,
        probeTwice: Bool,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> (ParallelDownloadResult, Double?) {
        final class AggregateProgress: @unchecked Sendable {
            let lock = NSLock()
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
                          now - first >= 0.22,
                          now - lastReportTime >= 0.18 else {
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
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return nil }
            let firstSample = try? await self.testNodeDelay(nodeName, settings: settings)
            guard probeTwice, !Task.isCancelled else { return firstSample }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return firstSample }
            let secondSample = try? await self.testNodeDelay(nodeName, settings: settings)
            switch (firstSample, secondSample) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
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
                            targetActiveDuration: durationSeconds,
                            maxBytes: Double(perConnectionBytes),
                            maxWallTime: 20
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
