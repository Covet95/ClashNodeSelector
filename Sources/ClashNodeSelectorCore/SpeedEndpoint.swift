import Foundation

public struct SpeedTarget: Equatable, Sendable {
    public let preset: SpeedTargetPreset
    public let baseURLString: String
    public let host: String
    public let isCloudflareEndpoint: Bool
    public let isAppleCDNEndpoint: Bool

    public static let cloudflare = SpeedTarget(
        preset: .cloudflare,
        baseURLString: "https://speed.cloudflare.com/__down",
        host: "speed.cloudflare.com",
        isCloudflareEndpoint: true,
        isAppleCDNEndpoint: false
    )

    /// Apple's official `networkQuality` high-bandwidth streaming CDN endpoint.
    public static let appleCDN = SpeedTarget(
        preset: .appleCDN,
        baseURLString: "https://mensura.cdn-apple.com/api/v1/gm/large",
        host: "mensura.cdn-apple.com",
        isCloudflareEndpoint: false,
        isAppleCDNEndpoint: true
    )

    public static func resolve(preset: SpeedTargetPreset, customURL: String) throws -> SpeedTarget {
        switch preset {
        case .cloudflare:
            return .cloudflare
        case .appleCDN:
            return .appleCDN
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
            let isApple = host.caseInsensitiveCompare("mensura.cdn-apple.com") == .orderedSame
            return SpeedTarget(
                preset: .custom,
                baseURLString: trimmed,
                host: host,
                isCloudflareEndpoint: isCloudflare,
                isAppleCDNEndpoint: isApple
            )
        }
    }

    public func makeProbeURL(nonce: String) -> String {
        if isCloudflareEndpoint {
            return makeDownloadURL(bytes: 1_000_000, nonce: nonce, extraQueryName: "routeprobe")
        }
        if isAppleCDNEndpoint {
            return "\(baseURLString)?routeprobe=\(nonce)"
        }
        return makeDownloadURL(bytes: nil, nonce: nonce, extraQueryName: "routeprobe")
    }

    public func makeDownloadURL(bytes: Int?, nonce: String, extraQueryName: String = "nonce") -> String {
        if isAppleCDNEndpoint {
            return "\(baseURLString)?\(extraQueryName)=\(nonce)"
        }
        guard isCloudflareEndpoint, var components = URLComponents(string: baseURLString) else {
            // Preserve signed query parameters on custom URLs untouched.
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

    public var ttfbMs: Double {
        max(0, (firstByteTime - launchTime) * 1000.0)
    }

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
        let sparkline = buildSparklineMBps(from: trace, bucketCount: 14)

        if activeDuration >= 1.1, trace.ticks.count >= 3 {
            let warmup = min(0.8, activeDuration * 0.25)
            let steadyStart = trace.firstByteTime + warmup
            let steadyEnd = trace.endTime
            let steadyDuration = steadyEnd - steadyStart

            if steadyDuration >= 0.45 {
                let startBytes = interpolatedBytes(at: steadyStart, in: trace.ticks)
                let endBytes = max(trace.totalBytes, interpolatedBytes(at: steadyEnd, in: trace.ticks))
                let steadyBytes = max(0, endBytes - startBytes)

                if steadyBytes >= trace.totalBytes * 0.25, steadyBytes > 0 {
                    return DownloadSample(
                        bytes: trace.totalBytes,
                        totalDuration: totalDuration,
                        steadyDuration: steadyDuration,
                        bytesPerSecond: steadyBytes / steadyDuration,
                        ttfbMs: trace.ttfbMs,
                        sparklineMBps: sparkline
                    )
                }
            }
        }

        return DownloadSample(
            bytes: trace.totalBytes,
            totalDuration: totalDuration,
            steadyDuration: activeDuration,
            bytesPerSecond: trace.totalBytes / activeDuration,
            ttfbMs: trace.ttfbMs,
            sparklineMBps: sparkline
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
        if commonSpan >= 1.1, traces.allSatisfy({ $0.ticks.count >= 2 }) {
            let warmup = min(0.8, commonSpan * 0.25)
            let steadyStart = earliestFirstByte + warmup
            let steadyEnd = earliestEnd
            let steadyDuration = steadyEnd - steadyStart

            if steadyDuration >= 0.45 {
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

    public static func buildSparklineMBps(from trace: StreamTrace, bucketCount: Int = 14) -> [Double] {
        let span = trace.endTime - trace.firstByteTime
        guard span >= 0.3, trace.ticks.count >= 2, bucketCount >= 2 else { return [] }
        let step = span / Double(bucketCount)
        var rates: [Double] = []
        rates.reserveCapacity(bucketCount)

        for i in 0..<bucketCount {
            let t0 = trace.firstByteTime + Double(i) * step
            let t1 = t0 + step
            let b0 = interpolatedBytes(at: t0, in: trace.ticks)
            let b1 = interpolatedBytes(at: t1, in: trace.ticks)
            let rateMBps = max(0, (b1 - b0) / max(step, 0.01)) / 1_000_000.0
            rates.append(rateMBps)
        }
        return rates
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
