import Foundation

public enum LatencyStatus: Hashable, Codable, Sendable {
    case untested
    case timeout
    case measured(Double)
}

public enum ScenarioProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case streaming = "流媒体 / 下载"
    case aiProductivity = "AI / 研发办公"
    case realtime = "低延迟会议 / 游戏"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .streaming: return "流媒体"
        case .aiProductivity: return "AI 办公"
        case .realtime: return "会议游戏"
        }
    }

    public var symbolName: String {
        switch self {
        case .streaming: return "play.tv.fill"
        case .aiProductivity: return "sparkles"
        case .realtime: return "waveform.badge.mic"
        }
    }

    public var subtitle: String {
        switch self {
        case .streaming:
            return "重单流稳态与并发吞吐 · 探测 YouTube / TikTok / Disney+"
        case .aiProductivity:
            return "重服务解锁与首包响应 · 探测 OpenAI / Gemini / GitHub / TG"
        case .realtime:
            return "重低延迟、低抖动与抗满载队列膨胀 (Anti-Bufferbloat)"
        }
    }

    /// Approximate maximum physical download budget per candidate node in MB.
    public var estimatedPerNodePhysicalMB: Int {
        switch self {
        case .streaming: return 48
        case .aiProductivity: return 8
        case .realtime: return 28
        }
    }
}

public enum ServiceProbeID: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case youtube = "YouTube"
    case tiktok = "TikTok"
    case disneyPlus = "Disney+"
    case openai = "OpenAI"
    case gemini = "Gemini"
    case github = "GitHub"
    case telegram = "Telegram"

    public var id: String { rawValue }

    public var shortBadge: String {
        switch self {
        case .youtube: return "YT"
        case .tiktok: return "TK"
        case .disneyPlus: return "D+"
        case .openai: return "GPT"
        case .gemini: return "Gem"
        case .github: return "GH"
        case .telegram: return "TG"
        }
    }

    public var probeURL: String {
        switch self {
        case .youtube:
            return "https://www.youtube.com/generate_204"
        case .tiktok:
            return "https://www.tiktok.com/robots.txt"
        case .disneyPlus:
            return "https://www.disneyplus.com"
        case .openai:
            // Unauthenticated requests from supported clean exit IPs return 401; blocked regions/WAF return 403.
            return "https://api.openai.com/v1/models"
        case .gemini:
            // Supported regions return 200; unsupported regions redirect (302) to FAQ.
            return "https://gemini.google.com/app"
        case .github:
            // /rate_limit does not consume GitHub's 60/hr unauthenticated IP quota.
            return "https://api.github.com/rate_limit"
        case .telegram:
            return "https://api.telegram.org"
        }
    }

    /// Mihomo `expected` HTTP status range syntax (uses `/` for multiple codes and `-` for ranges).
    public var expectedStatus: String {
        switch self {
        case .youtube:
            return "204"
        case .tiktok:
            return "200-299"
        case .disneyPlus:
            return "200-399"
        case .openai:
            return "401"
        case .gemini:
            return "200"
        case .github:
            return "200"
        case .telegram:
            return "200-399"
        }
    }

    public var timeoutMs: Int {
        switch self {
        case .youtube: return 3500
        case .tiktok, .disneyPlus, .github, .telegram: return 4000
        case .openai, .gemini: return 4500
        }
    }

    public static func weightedProbes(for profile: ScenarioProfile) -> [(probe: ServiceProbeID, weight: Double)] {
        switch profile {
        case .streaming:
            return [
                (.youtube, 0.45),
                (.tiktok, 0.30),
                (.disneyPlus, 0.25)
            ]
        case .aiProductivity:
            return [
                (.openai, 0.35),
                (.gemini, 0.30),
                (.github, 0.20),
                (.telegram, 0.15)
            ]
        case .realtime:
            return [
                (.telegram, 1.0)
            ]
        }
    }
}

public enum MultiplierGuardThreshold: String, CaseIterable, Identifiable, Codable, Sendable {
    case gt1_0 = "高于 1.0x 自动跳过下载"
    case gt1_5 = "高于 1.5x 自动跳过下载（推荐）"
    case gt2_0 = "高于 2.0x 自动跳过下载"
    case unlimited = "不跳过高倍率节点"

    public var id: String { rawValue }

    public var maxAllowedMultiplier: Double? {
        switch self {
        case .gt1_0: return 1.0
        case .gt1_5: return 1.5
        case .gt2_0: return 2.0
        case .unlimited: return nil
        }
    }

    public func shouldSkipAutoDownload(for multiplier: Double) -> Bool {
        guard let cap = maxAllowedMultiplier else { return false }
        return multiplier > cap + 0.0001
    }
}

public struct NodeMetadata: Hashable, Codable, Sendable {
    public var multiplier: Double
    public var hasExplicitMultiplier: Bool
    public var hasPremiumLineHint: Bool
    public var regionCode: String?

    public init(
        multiplier: Double = 1.0,
        hasExplicitMultiplier: Bool = false,
        hasPremiumLineHint: Bool = false,
        regionCode: String? = nil
    ) {
        self.multiplier = multiplier
        self.hasExplicitMultiplier = hasExplicitMultiplier
        self.hasPremiumLineHint = hasPremiumLineHint
        self.regionCode = regionCode
    }

    public var isLowMultiplier: Bool {
        multiplier <= 0.9
    }

    public var isHighMultiplier: Bool {
        multiplier > 1.5
    }

    public var formattedMultiplierText: String {
        if abs(multiplier.rounded() - multiplier) < 0.01 {
            return String(format: "%.0fx", multiplier)
        }
        return String(format: "%.1fx", multiplier)
    }

    public var badgeLabel: String? {
        if isLowMultiplier {
            return "\(formattedMultiplierText) 省流"
        }
        if multiplier > 1.01 {
            return "\(formattedMultiplierText)"
        }
        if hasPremiumLineHint {
            return "专线"
        }
        return nil
    }
}

public struct ProxyGroup: Identifiable, Hashable, Codable, Sendable {
    public let name: String
    public let type: String
    public var current: String
    public let members: [String]
    public let leafCount: Int
    public let subGroupNames: [String]
    public let resolvedChain: [String]
    public let isDedicatedSubGroup: Bool

    public var id: String { name }

    public init(
        name: String,
        type: String,
        current: String,
        members: [String],
        leafCount: Int = 0,
        subGroupNames: [String] = [],
        resolvedChain: [String] = [],
        isDedicatedSubGroup: Bool = false
    ) {
        self.name = name
        self.type = type
        self.current = current
        self.members = members
        self.leafCount = leafCount
        self.subGroupNames = subGroupNames
        self.resolvedChain = resolvedChain
        self.isDedicatedSubGroup = isDedicatedSubGroup
    }
}

public struct NodeDescriptor: Identifiable, Hashable, Codable, Sendable {
    public let name: String
    public let type: String

    public var id: String { name }

    public init(name: String, type: String) {
        self.name = name
        self.type = type
    }
}

public struct CoreSnapshot: Sendable {
    public let version: String
    public let coreMode: String
    public let groups: [ProxyGroup]
    public let nodesByGroup: [String: [NodeDescriptor]]
    public let activeGroupName: String
    public let defaultMatchGroupName: String?
    public let proxyAddress: String
    public let controllerDescription: String
    public let directRuleWarning: String?

    public var nodes: [NodeDescriptor] {
        nodesByGroup[activeGroupName] ?? []
    }

    public init(
        version: String,
        coreMode: String = "rule",
        groups: [ProxyGroup],
        nodesByGroup: [String: [NodeDescriptor]],
        activeGroupName: String,
        defaultMatchGroupName: String? = nil,
        proxyAddress: String,
        controllerDescription: String = "",
        directRuleWarning: String? = nil
    ) {
        self.version = version
        self.coreMode = coreMode
        self.groups = groups
        self.nodesByGroup = nodesByGroup
        self.activeGroupName = activeGroupName
        self.defaultMatchGroupName = defaultMatchGroupName
        self.proxyAddress = proxyAddress
        self.controllerDescription = controllerDescription
        self.directRuleWarning = directRuleWarning
    }
}

public struct DownloadSample: Sendable {
    public let bytes: Double
    public let totalDuration: Double
    public let steadyDuration: Double
    public let bytesPerSecond: Double
    public let ttfbMs: Double?
    public let sparklineMBps: [Double]

    public var megabytesPerSecond: Double {
        bytesPerSecond / 1_000_000
    }

    public init(
        bytes: Double,
        totalDuration: Double,
        steadyDuration: Double,
        bytesPerSecond: Double,
        ttfbMs: Double? = nil,
        sparklineMBps: [Double] = []
    ) {
        self.bytes = bytes
        self.totalDuration = totalDuration
        self.steadyDuration = steadyDuration
        self.bytesPerSecond = bytesPerSecond
        self.ttfbMs = ttfbMs
        self.sparklineMBps = sparklineMBps
    }
}

public struct ParallelDownloadResult: Sendable {
    public let bytes: Double
    public let steadyDuration: Double
    public let bytesPerSecond: Double
    public let successfulStreams: Int
    public let totalStreams: Int

    public var megabytesPerSecond: Double {
        bytesPerSecond / 1_000_000
    }

    public init(
        bytes: Double,
        steadyDuration: Double,
        bytesPerSecond: Double,
        successfulStreams: Int,
        totalStreams: Int
    ) {
        self.bytes = bytes
        self.steadyDuration = steadyDuration
        self.bytesPerSecond = bytesPerSecond
        self.successfulStreams = successfulStreams
        self.totalStreams = totalStreams
    }
}

public struct AdaptiveSpeedResult: Sendable {
    public let pilot: DownloadSample
    public let sampleSpeeds: [Double]
    public let parallelSpeed: Double?
    public let loadedDelayMs: Double?
    public let adaptiveBytes: Int
    public let totalBytes: Double
    public let parallelError: String?
    public let inlineRoute: RouteVerification?
    public let sparklineMBps: [Double]

    public init(
        pilot: DownloadSample,
        sampleSpeeds: [Double],
        parallelSpeed: Double?,
        loadedDelayMs: Double? = nil,
        adaptiveBytes: Int,
        totalBytes: Double,
        parallelError: String?,
        inlineRoute: RouteVerification? = nil,
        sparklineMBps: [Double] = []
    ) {
        self.pilot = pilot
        self.sampleSpeeds = sampleSpeeds
        self.parallelSpeed = parallelSpeed
        self.loadedDelayMs = loadedDelayMs
        self.adaptiveBytes = adaptiveBytes
        self.totalBytes = totalBytes
        self.parallelError = parallelError
        self.inlineRoute = inlineRoute
        self.sparklineMBps = sparklineMBps
    }
}

public struct RouteVerification: Sendable, Equatable {
    public let host: String
    public let chains: [String]
    public let rule: String

    public init(host: String, chains: [String], rule: String) {
        self.host = host
        self.chains = chains
        self.rule = rule
    }
}

public struct NodeResult: Identifiable, Hashable, Codable, Sendable {
    public var name: String
    public var type: String
    public var metadata: NodeMetadata
    public var latencyStatus: LatencyStatus = .untested
    public var latencySamples: [Double] = []
    public var probeLossRate: Double = 0
    public var ttfbMs: Double?
    public var loadedDelayMs: Double?
    public var pilotSpeed: Double?
    public var speedSamples: [Double] = []
    public var parallelSpeed: Double?
    public var throughputSparkline: [Double] = []
    public var serviceProbes: [ServiceProbeID: Bool] = [:]
    public var serviceProbeDelays: [ServiceProbeID: Double] = [:]
    public var adaptiveBytes: Int?
    public var bytesDownloaded: Double = 0
    public var skippedDownloadDueToMultiplier: Bool = false
    public var funnelStageReached: Int = 0
    public var routeVerified: Bool?
    public var routeDescription: String?
    public var routeRule: String?
    public var errorMessage: String?
    public var warningMessage: String?
    public var recentScores: [Int] = []
    public var lastTestedAt: Date?

    public var id: String { name }

    public init(
        name: String,
        type: String,
        metadata: NodeMetadata? = nil,
        latencyStatus: LatencyStatus = .untested,
        latencySamples: [Double] = [],
        probeLossRate: Double = 0,
        ttfbMs: Double? = nil,
        loadedDelayMs: Double? = nil,
        pilotSpeed: Double? = nil,
        speedSamples: [Double] = [],
        parallelSpeed: Double? = nil,
        throughputSparkline: [Double] = [],
        serviceProbes: [ServiceProbeID: Bool] = [:],
        serviceProbeDelays: [ServiceProbeID: Double] = [:],
        adaptiveBytes: Int? = nil,
        bytesDownloaded: Double = 0,
        skippedDownloadDueToMultiplier: Bool = false,
        funnelStageReached: Int = 0,
        routeVerified: Bool? = nil,
        routeDescription: String? = nil,
        routeRule: String? = nil,
        errorMessage: String? = nil,
        warningMessage: String? = nil,
        recentScores: [Int] = [],
        lastTestedAt: Date? = nil
    ) {
        self.name = name
        self.type = type
        self.metadata = metadata ?? NodeMetadataParser.parse(name: name)
        self.latencyStatus = latencyStatus
        self.latencySamples = latencySamples
        self.probeLossRate = probeLossRate
        self.ttfbMs = ttfbMs
        self.loadedDelayMs = loadedDelayMs
        self.pilotSpeed = pilotSpeed
        self.speedSamples = speedSamples
        self.parallelSpeed = parallelSpeed
        self.throughputSparkline = throughputSparkline
        self.serviceProbes = serviceProbes
        self.serviceProbeDelays = serviceProbeDelays
        self.adaptiveBytes = adaptiveBytes
        self.bytesDownloaded = bytesDownloaded
        self.skippedDownloadDueToMultiplier = skippedDownloadDueToMultiplier
        self.funnelStageReached = funnelStageReached
        self.routeVerified = routeVerified
        self.routeDescription = routeDescription
        self.routeRule = routeRule
        self.errorMessage = errorMessage
        self.warningMessage = warningMessage
        self.recentScores = recentScores
        self.lastTestedAt = lastTestedAt
    }

    enum CodingKeys: String, CodingKey {
        case name, type, metadata, latencyStatus, latencySamples, probeLossRate, ttfbMs, loadedDelayMs
        case pilotSpeed, speedSamples, parallelSpeed, throughputSparkline, serviceProbes, serviceProbeDelays
        case adaptiveBytes, bytesDownloaded, skippedDownloadDueToMultiplier, funnelStageReached
        case routeVerified, routeDescription, routeRule, errorMessage, warningMessage, recentScores, lastTestedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try c.decode(String.self, forKey: .name)
        self.name = decodedName
        self.type = try c.decode(String.self, forKey: .type)
        self.metadata = try c.decodeIfPresent(NodeMetadata.self, forKey: .metadata) ?? NodeMetadataParser.parse(name: decodedName)
        self.latencyStatus = try c.decodeIfPresent(LatencyStatus.self, forKey: .latencyStatus) ?? .untested
        self.latencySamples = try c.decodeIfPresent([Double].self, forKey: .latencySamples) ?? []
        self.probeLossRate = try c.decodeIfPresent(Double.self, forKey: .probeLossRate) ?? 0
        self.ttfbMs = try c.decodeIfPresent(Double.self, forKey: .ttfbMs)
        self.loadedDelayMs = try c.decodeIfPresent(Double.self, forKey: .loadedDelayMs)
        self.pilotSpeed = try c.decodeIfPresent(Double.self, forKey: .pilotSpeed)
        self.speedSamples = try c.decodeIfPresent([Double].self, forKey: .speedSamples) ?? []
        self.parallelSpeed = try c.decodeIfPresent(Double.self, forKey: .parallelSpeed)
        self.throughputSparkline = try c.decodeIfPresent([Double].self, forKey: .throughputSparkline) ?? []
        self.serviceProbes = try c.decodeIfPresent([ServiceProbeID: Bool].self, forKey: .serviceProbes) ?? [:]
        self.serviceProbeDelays = try c.decodeIfPresent([ServiceProbeID: Double].self, forKey: .serviceProbeDelays) ?? [:]
        self.adaptiveBytes = try c.decodeIfPresent(Int.self, forKey: .adaptiveBytes)
        self.bytesDownloaded = try c.decodeIfPresent(Double.self, forKey: .bytesDownloaded) ?? 0
        self.skippedDownloadDueToMultiplier = try c.decodeIfPresent(Bool.self, forKey: .skippedDownloadDueToMultiplier) ?? false
        self.funnelStageReached = try c.decodeIfPresent(Int.self, forKey: .funnelStageReached) ?? 0
        self.routeVerified = try c.decodeIfPresent(Bool.self, forKey: .routeVerified)
        self.routeDescription = try c.decodeIfPresent(String.self, forKey: .routeDescription)
        self.routeRule = try c.decodeIfPresent(String.self, forKey: .routeRule)
        self.errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        self.warningMessage = try c.decodeIfPresent(String.self, forKey: .warningMessage)
        self.recentScores = try c.decodeIfPresent([Int].self, forKey: .recentScores) ?? []
        self.lastTestedAt = try c.decodeIfPresent(Date.self, forKey: .lastTestedAt)
    }

    public var delayMs: Double? {
        if case .measured(let ms) = latencyStatus, ms > 0 {
            return ms
        }
        return nil
    }

    public var isTimedOut: Bool {
        latencyStatus == .timeout
    }

    public var isAvailable: Bool {
        (delayMs ?? 0) > 0
    }

    public var singleMedianSpeed: Double? {
        guard !speedSamples.isEmpty else { return nil }
        let values = speedSamples.sorted()
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2
        }
        return values[middle]
    }

    public var medianSpeed: Double? {
        parallelSpeed ?? singleMedianSpeed ?? pilotSpeed
    }

    public var bufferbloatDeltaMs: Double? {
        guard let loaded = loadedDelayMs, let idle = delayMs else { return nil }
        return max(0, loaded - idle)
    }

    public var billedBytesDownloaded: Double {
        bytesDownloaded * metadata.multiplier
    }

    public var spreadPercent: Double? {
        guard speedSamples.count >= 2 else { return nil }
        let average = speedSamples.reduce(0, +) / Double(speedSamples.count)
        guard average > 0 else { return nil }
        return ((speedSamples.max() ?? average) - (speedSamples.min() ?? average)) / average * 100
    }

    public var jitterMs: Double? {
        guard latencySamples.count >= 2 else { return nil }
        let differences = zip(latencySamples, latencySamples.dropFirst()).map { abs($0 - $1) }
        guard !differences.isEmpty else { return nil }
        return differences.reduce(0, +) / Double(differences.count)
    }

    public var isQualifiedForStabilitySort: Bool {
        routeVerified == true
            && errorMessage == nil
            && !speedSamples.isEmpty
            && (singleMedianSpeed ?? 0) >= 0.5
    }

    public var stabilityLabel: String {
        if routeVerified == false { return "路由未通过" }
        if errorMessage != nil { return "测速失败" }
        if skippedDownloadDueToMultiplier {
            return "\(metadata.formattedMultiplierText) 保护跳过"
        }
        if let bloat = bufferbloatDeltaMs, bloat >= 220 {
            return "满载拥塞"
        }
        if let spreadPercent {
            if (singleMedianSpeed ?? 0) < 0.5 { return "低速" }
            if spreadPercent <= 15 { return "稳定" }
            if spreadPercent <= 35 { return "一般" }
            return "波动较大"
        }
        if let single = singleMedianSpeed {
            return single < 0.5 ? "低速" : (funnelStageReached >= 2 ? "稳定" : "摸底完成")
        }
        if isTimedOut { return "超时不可用" }
        if isAvailable { return "连通正常" }
        return "待检测"
    }

    public func score(for profile: ScenarioProfile) -> Int? {
        ScenarioScorer.evaluate(self, profile: profile)?.totalScore
    }

    public func scoreBreakdown(for profile: ScenarioProfile) -> ScenarioScoreBreakdown? {
        ScenarioScorer.evaluate(self, profile: profile)
    }

    public mutating func recordHistoricalScore(_ score: Int, limit: Int = 5) {
        recentScores.append(score)
        if recentScores.count > limit {
            recentScores.removeFirst(recentScores.count - limit)
        }
    }
}

public enum SortMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case scenarioScore = "场景推荐"
    case speed = "下载速度"
    case latency = "低延迟"
    case stability = "稳定性"

    public var id: String { rawValue }
}

public enum TestScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case topByLatency = "优选前 N 个"
    case filteredTop = "筛选前 N 个"
    case allAvailable = "全部可用"

    public var id: String { rawValue }
}

public enum SpeedTargetPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case cloudflare = "Cloudflare"
    case appleCDN = "Apple CDN"
    case custom = "自定义 URL"

    public var id: String { rawValue }
}

public enum ControllerConnectionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "自动探测"
    case unixSocket = "Unix Socket"
    case httpController = "HTTP 接口"

    public var id: String { rawValue }
}

public struct ControllerSettings: Equatable, Codable, Sendable {
    public var mode: ControllerConnectionMode = .auto
    public var unixSocketPath: String = ""
    public var httpAddress: String = "127.0.0.1:9090"
    public var secret: String = ""
    public var speedPreset: SpeedTargetPreset = .cloudflare
    public var customSpeedURL: String = ""
    public var multiplierThreshold: MultiplierGuardThreshold = .gt1_5
    public var alwaysConfirmBeforeBatchTest: Bool = false

    public init(
        mode: ControllerConnectionMode = .auto,
        unixSocketPath: String = "",
        httpAddress: String = "127.0.0.1:9090",
        secret: String = "",
        speedPreset: SpeedTargetPreset = .cloudflare,
        customSpeedURL: String = "",
        multiplierThreshold: MultiplierGuardThreshold = .gt1_5,
        alwaysConfirmBeforeBatchTest: Bool = false
    ) {
        self.mode = mode
        self.unixSocketPath = unixSocketPath
        self.httpAddress = httpAddress
        self.secret = secret
        self.speedPreset = speedPreset
        self.customSpeedURL = customSpeedURL
        self.multiplierThreshold = multiplierThreshold
        self.alwaysConfirmBeforeBatchTest = alwaysConfirmBeforeBatchTest
    }

    enum CodingKeys: String, CodingKey {
        case mode, unixSocketPath, httpAddress, secret, speedPreset, customSpeedURL
        case multiplierThreshold, alwaysConfirmBeforeBatchTest
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = try c.decodeIfPresent(ControllerConnectionMode.self, forKey: .mode) ?? .auto
        self.unixSocketPath = try c.decodeIfPresent(String.self, forKey: .unixSocketPath) ?? ""
        self.httpAddress = try c.decodeIfPresent(String.self, forKey: .httpAddress) ?? "127.0.0.1:9090"
        self.secret = try c.decodeIfPresent(String.self, forKey: .secret) ?? ""
        self.speedPreset = try c.decodeIfPresent(SpeedTargetPreset.self, forKey: .speedPreset) ?? .cloudflare
        self.customSpeedURL = try c.decodeIfPresent(String.self, forKey: .customSpeedURL) ?? ""
        self.multiplierThreshold = try c.decodeIfPresent(MultiplierGuardThreshold.self, forKey: .multiplierThreshold) ?? .gt1_5
        self.alwaysConfirmBeforeBatchTest = try c.decodeIfPresent(Bool.self, forKey: .alwaysConfirmBeforeBatchTest) ?? false
    }
}
