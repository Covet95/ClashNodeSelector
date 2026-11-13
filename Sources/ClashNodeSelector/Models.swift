import Foundation

struct ProxyGroup: Identifiable, Hashable {
    let name: String
    let type: String
    var current: String
    let members: [String]

    var id: String { name }
}

struct NodeDescriptor: Identifiable, Hashable {
    let name: String
    let type: String

    var id: String { name }
}

struct CoreSnapshot {
    let version: String
    let groups: [ProxyGroup]
    let nodes: [NodeDescriptor]
    let activeGroupName: String
    let proxyAddress: String
}

struct DownloadSample: Sendable {
    let bytes: Double
    let totalDuration: Double
    let bodyDuration: Double
    let bytesPerSecond: Double

    var megabytesPerSecond: Double {
        bytesPerSecond / 1_000_000
    }
}

struct ParallelDownloadResult: Sendable {
    let bytes: Double
    let duration: Double
    let bytesPerSecond: Double

    var megabytesPerSecond: Double {
        bytesPerSecond / 1_000_000
    }
}

struct AdaptiveSpeedResult: Sendable {
    let pilot: DownloadSample
    let sampleSpeeds: [Double]
    let parallelSpeed: Double?
    let adaptiveBytes: Int
    let totalBytes: Double
    let parallelError: String?
}

struct RouteVerification: Sendable {
    let host: String
    let chains: [String]
    let rule: String
}

struct NodeResult: Identifiable, Hashable {
    var name: String
    var type: String
    var delayMs: Double?
    var latencySamples: [Double] = []
    var speedSamples: [Double] = []
    var parallelSpeed: Double?
    var adaptiveBytes: Int?
    var bytesDownloaded: Double = 0
    var routeVerified: Bool?
    var routeDescription: String?
    var errorMessage: String?
    var warningMessage: String?

    var id: String { name }

    var singleMedianSpeed: Double? {
        guard !speedSamples.isEmpty else { return nil }
        let values = speedSamples.sorted()
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2
        }
        return values[middle]
    }

    var medianSpeed: Double? {
        parallelSpeed ?? singleMedianSpeed
    }

    var spreadPercent: Double? {
        guard speedSamples.count >= 2 else { return nil }
        let average = speedSamples.reduce(0, +) / Double(speedSamples.count)
        guard average > 0 else { return nil }
        return ((speedSamples.max() ?? average) - (speedSamples.min() ?? average)) / average * 100
    }

    var jitterMs: Double? {
        guard latencySamples.count >= 2 else { return nil }
        let differences = zip(latencySamples, latencySamples.dropFirst()).map { abs($0 - $1) }
        guard !differences.isEmpty else { return nil }
        return differences.reduce(0, +) / Double(differences.count)
    }

    var isAvailable: Bool {
        (delayMs ?? 0) > 0
    }

    var stabilityLabel: String {
        guard let spreadPercent else { return speedSamples.isEmpty ? "待测速" : "样本不足" }
        if spreadPercent <= 15 { return "稳定" }
        if spreadPercent <= 35 { return "一般" }
        return "波动较大"
    }
}

enum SortMode: String, CaseIterable, Identifiable {
    case speed = "下载速度"
    case latency = "低延迟"
    case stability = "稳定性"

    var id: String { rawValue }
}
