import Foundation

public enum LatencyStatus: Hashable, Codable, Sendable {
    case untested
    case timeout
    case measured(Double)
}

public struct ProxyGroup: Identifiable, Hashable, Codable, Sendable {
    public let name: String
    public let type: String
    public var current: String
    public let members: [String]
    public let leafCount: Int
    public let subGroupNames: [String]

    public var id: String { name }

    public init(
        name: String,
        type: String,
        current: String,
        members: [String],
        leafCount: Int = 0,
        subGroupNames: [String] = []
    ) {
        self.name = name
        self.type = type
        self.current = current
        self.members = members
        self.leafCount = leafCount
        self.subGroupNames = subGroupNames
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
        proxyAddress: String,
        controllerDescription: String = "",
        directRuleWarning: String? = nil
    ) {
        self.version = version
        self.coreMode = coreMode
        self.groups = groups
        self.nodesByGroup = nodesByGroup
        self.activeGroupName = activeGroupName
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

    public var megabytesPerSecond: Double {
        bytesPerSecond / 1_000_000
    }

    public init(bytes: Double, totalDuration: Double, steadyDuration: Double, bytesPerSecond: Double) {
        self.bytes = bytes
        self.totalDuration = totalDuration
        self.steadyDuration = steadyDuration
        self.bytesPerSecond = bytesPerSecond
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

    public init(
        pilot: DownloadSample,
        sampleSpeeds: [Double],
        parallelSpeed: Double?,
        loadedDelayMs: Double? = nil,
        adaptiveBytes: Int,
        totalBytes: Double,
        parallelError: String?
    ) {
        self.pilot = pilot
        self.sampleSpeeds = sampleSpeeds
        self.parallelSpeed = parallelSpeed
        self.loadedDelayMs = loadedDelayMs
        self.adaptiveBytes = adaptiveBytes
        self.totalBytes = totalBytes
        self.parallelError = parallelError
    }
}

public struct RouteVerification: Sendable {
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
    public var latencyStatus: LatencyStatus = .untested
    public var latencySamples: [Double] = []
    public var loadedDelayMs: Double?
    public var pilotSpeed: Double?
    public var speedSamples: [Double] = []
    public var parallelSpeed: Double?
    public var adaptiveBytes: Int?
    public var bytesDownloaded: Double = 0
    public var routeVerified: Bool?
    public var routeDescription: String?
    public var routeRule: String?
    public var errorMessage: String?
    public var warningMessage: String?
    public var lastTestedAt: Date?

    public var id: String { name }

    public init(
        name: String,
        type: String,
        latencyStatus: LatencyStatus = .untested,
        latencySamples: [Double] = [],
        loadedDelayMs: Double? = nil,
        pilotSpeed: Double? = nil,
        speedSamples: [Double] = [],
        parallelSpeed: Double? = nil,
        adaptiveBytes: Int? = nil,
        bytesDownloaded: Double = 0,
        routeVerified: Bool? = nil,
        routeDescription: String? = nil,
        routeRule: String? = nil,
        errorMessage: String? = nil,
        warningMessage: String? = nil,
        lastTestedAt: Date? = nil
    ) {
        self.name = name
        self.type = type
        self.latencyStatus = latencyStatus
        self.latencySamples = latencySamples
        self.loadedDelayMs = loadedDelayMs
        self.pilotSpeed = pilotSpeed
        self.speedSamples = speedSamples
        self.parallelSpeed = parallelSpeed
        self.adaptiveBytes = adaptiveBytes
        self.bytesDownloaded = bytesDownloaded
        self.routeVerified = routeVerified
        self.routeDescription = routeDescription
        self.routeRule = routeRule
        self.errorMessage = errorMessage
        self.warningMessage = warningMessage
        self.lastTestedAt = lastTestedAt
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
        parallelSpeed ?? singleMedianSpeed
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
            && speedSamples.count >= 2
            && (singleMedianSpeed ?? 0) >= 0.5
    }

    public var stabilityLabel: String {
        if routeVerified == false { return "路由未通过" }
        if errorMessage != nil { return "测速失败" }
        guard let spreadPercent else {
            return speedSamples.isEmpty ? "待测速" : "样本不足"
        }
        if (singleMedianSpeed ?? 0) < 0.5 {
            return "低速"
        }
        if spreadPercent <= 15 { return "稳定" }
        if spreadPercent <= 35 { return "一般" }
        return "波动较大"
    }
}

public enum SortMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case speed = "下载速度"
    case latency = "低延迟"
    case stability = "稳定性"

    public var id: String { rawValue }
}

public enum TestScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case topByLatency = "延迟前 N 个"
    case filteredTop = "筛选前 N 个"
    case allAvailable = "全部可用"

    public var id: String { rawValue }
}

public enum SpeedTargetPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case cloudflare = "Cloudflare"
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

    public init(
        mode: ControllerConnectionMode = .auto,
        unixSocketPath: String = "",
        httpAddress: String = "127.0.0.1:9090",
        secret: String = "",
        speedPreset: SpeedTargetPreset = .cloudflare,
        customSpeedURL: String = ""
    ) {
        self.mode = mode
        self.unixSocketPath = unixSocketPath
        self.httpAddress = httpAddress
        self.secret = secret
        self.speedPreset = speedPreset
        self.customSpeedURL = customSpeedURL
    }
}
