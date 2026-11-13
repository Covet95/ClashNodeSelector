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

struct DownloadSample {
    let bytes: Double
    let duration: Double
    let bytesPerSecond: Double

    var megabytesPerSecond: Double {
        bytesPerSecond / 1_000_000
    }
}

struct NodeResult: Identifiable, Hashable {
    var name: String
    var type: String
    var delayMs: Double?
    var speedSamples: [Double] = []
    var errorMessage: String?

    var id: String { name }

    var medianSpeed: Double? {
        guard !speedSamples.isEmpty else { return nil }
        let values = speedSamples.sorted()
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2
        }
        return values[middle]
    }

    var spreadPercent: Double? {
        guard speedSamples.count >= 2 else { return nil }
        let average = speedSamples.reduce(0, +) / Double(speedSamples.count)
        guard average > 0 else { return nil }
        return ((speedSamples.max() ?? average) - (speedSamples.min() ?? average)) / average * 100
    }

    var isAvailable: Bool {
        (delayMs ?? 0) > 0
    }

    var stabilityLabel: String {
        guard let spreadPercent else { return speedSamples.isEmpty ? "待测速" : "样本不足" }
        if spreadPercent <= 15 { return "波动较小" }
        if spreadPercent <= 35 { return "波动一般" }
        return "波动较大"
    }
}

enum SortMode: String, CaseIterable, Identifiable {
    case speed = "下载速度"
    case latency = "低延迟"
    case stability = "稳定性"

    var id: String { rawValue }
}
