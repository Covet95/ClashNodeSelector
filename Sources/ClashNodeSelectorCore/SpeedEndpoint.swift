import Foundation

public struct SpeedTarget: Equatable, Sendable {
    public let preset: SpeedTargetPreset
    public let baseURLString: String
    public let host: String
    public let isCloudflareEndpoint: Bool

    public static let cloudflare = SpeedTarget(
        preset: .cloudflare,
        baseURLString: "https://speed.cloudflare.com/__down",
        host: "speed.cloudflare.com",
        isCloudflareEndpoint: true
    )

    public static func resolve(preset: SpeedTargetPreset, customURL: String) throws -> SpeedTarget {
        switch preset {
        case .cloudflare:
            return .cloudflare
        case .custom:
            let trimmed = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: trimmed),
                  let scheme = components.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  let host = components.host,
                  !host.isEmpty else {
                throw MihomoError.invalidResponse("自定义测速 URL 无效，请输入完整的 http:// 或 https:// 下载地址")
            }
            let isCloudflare = host.caseInsensitiveCompare("speed.cloudflare.com") == .orderedSame
                && components.path.contains("__down")
            return SpeedTarget(
                preset: .custom,
                baseURLString: trimmed,
                host: host,
                isCloudflareEndpoint: isCloudflare
            )
        }
    }

    public func makeProbeURL(nonce: String) -> String {
        if isCloudflareEndpoint {
            return makeDownloadURL(bytes: 1_000_000, nonce: nonce, extraQueryName: "routeprobe")
        }
        return makeDownloadURL(bytes: nil, nonce: nonce, extraQueryName: "routeprobe")
    }

    public func makeDownloadURL(bytes: Int?, nonce: String, extraQueryName: String = "nonce") -> String {
        guard isCloudflareEndpoint, var components = URLComponents(string: baseURLString) else {
            return baseURLString
        }
        var items = components.queryItems ?? []
        if let bytes {
            items.removeAll { $0.name == "bytes" }
            items.append(URLQueryItem(name: "bytes", value: String(bytes)))
        }
        items.removeAll { $0.name == extraQueryName }
        items.append(URLQueryItem(name: extraQueryName, value: nonce))
        components.queryItems = items
        return components.string ?? baseURLString
    }
}

public struct ThroughputTick: Equatable, Sendable {
    public let time: Double
    public let bytes: Double

    public init(time: Double, bytes: Double) {
        self.time = time
        self.bytes = bytes
    }
}

public struct StreamTrace: Equatable, Sendable {
    public let launchTime: Double
    public let firstByteTime: Double
    public let endTime: Double
    public let totalBytes: Double
    public let ticks: [ThroughputTick]

    public init(
        launchTime: Double,
        firstByteTime: Double,
        endTime: Double,
        totalBytes: Double,
        ticks: [ThroughputTick]
    ) {
        self.launchTime = launchTime
        self.firstByteTime = firstByteTime
        self.endTime = endTime
        self.totalBytes = totalBytes
        self.ticks = ticks
    }
}

public enum ThroughputCalculator {
    public static func calculateSingleStream(trace: StreamTrace) -> DownloadSample {
        let totalDuration = max(trace.endTime - trace.launchTime, 0.001)
        let activeDuration = max(trace.endTime - trace.firstByteTime, 0.005)

        if activeDuration >= 1.2, trace.ticks.count >= 3 {
            let warmup = min(0.8, activeDuration * 0.25)
            let steadyStart = trace.firstByteTime + warmup
            let steadyEnd = trace.endTime
            let steadyDuration = steadyEnd - steadyStart

            if steadyDuration >= 0.5 {
                let startBytes = interpolatedBytes(at: steadyStart, in: trace.ticks)
                let endBytes = max(trace.totalBytes, interpolatedBytes(at: steadyEnd, in: trace.ticks))
                let steadyBytes = max(0, endBytes - startBytes)

                if steadyBytes >= trace.totalBytes * 0.25, steadyBytes > 0 {
                    return DownloadSample(
                        bytes: trace.totalBytes,
                        totalDuration: totalDuration,
                        steadyDuration: steadyDuration,
                        bytesPerSecond: steadyBytes / steadyDuration
                    )
                }
            }
        }

        return DownloadSample(
            bytes: trace.totalBytes,
            totalDuration: totalDuration,
            steadyDuration: activeDuration,
            bytesPerSecond: trace.totalBytes / activeDuration
        )
    }

    public static func calculateParallelStreams(
        traces: [StreamTrace],
        expectedStreams: Int
    ) -> ParallelDownloadResult {
        let totalBytes = traces.reduce(0) { $0 + $1.totalBytes }
        guard !traces.isEmpty, totalBytes > 0 else {
            return ParallelDownloadResult(
                bytes: 0,
                steadyDuration: 0.001,
                bytesPerSecond: 0,
                successfulStreams: 0,
                totalStreams: expectedStreams
            )
        }

        let earliestFirstByte = traces.map(\.firstByteTime).min() ?? 0
        let earliestEnd = traces.map(\.endTime).min() ?? earliestFirstByte
        let latestEnd = traces.map(\.endTime).max() ?? earliestFirstByte

        let commonSpan = earliestEnd - earliestFirstByte
        if commonSpan >= 1.2, traces.allSatisfy({ $0.ticks.count >= 2 }) {
            let warmup = min(0.8, commonSpan * 0.25)
            let steadyStart = earliestFirstByte + warmup
            let steadyEnd = earliestEnd
            let steadyDuration = steadyEnd - steadyStart

            if steadyDuration >= 0.5 {
                let steadyBytes = traces.reduce(0.0) { sum, trace in
                    let startB = interpolatedBytes(at: steadyStart, in: trace.ticks)
                    let endB = interpolatedBytes(at: steadyEnd, in: trace.ticks)
                    return sum + max(0, endB - startB)
                }

                if steadyBytes >= totalBytes * 0.2, steadyBytes > 0 {
                    return ParallelDownloadResult(
                        bytes: totalBytes,
                        steadyDuration: steadyDuration,
                        bytesPerSecond: steadyBytes / steadyDuration,
                        successfulStreams: traces.count,
                        totalStreams: expectedStreams
                    )
                }
            }
        }

        let activeSpan = max(latestEnd - earliestFirstByte, 0.005)
        return ParallelDownloadResult(
            bytes: totalBytes,
            steadyDuration: activeSpan,
            bytesPerSecond: totalBytes / activeSpan,
            successfulStreams: traces.count,
            totalStreams: expectedStreams
        )
    }

    public static func interpolatedBytes(at targetTime: Double, in ticks: [ThroughputTick]) -> Double {
        guard let first = ticks.first, let last = ticks.last else { return 0 }
        if targetTime < first.time { return 0 }
        if targetTime == first.time { return first.bytes }
        if targetTime >= last.time { return last.bytes }

        for index in 1..<ticks.count {
            let prev = ticks[index - 1]
            let next = ticks[index]
            if targetTime <= next.time {
                let dt = next.time - prev.time
                guard dt > 0 else { return next.bytes }
                let ratio = (targetTime - prev.time) / dt
                return prev.bytes + ratio * (next.bytes - prev.bytes)
            }
        }
        return last.bytes
    }
}
