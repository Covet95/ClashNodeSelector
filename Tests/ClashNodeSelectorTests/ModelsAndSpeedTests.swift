import Foundation
import Testing
@testable import ClashNodeSelectorCore

@Suite("Models, Metadata Parser, Scorer & Throughput Tests")
struct ModelsAndSpeedTests {
    @Test func speedTargetResolutionIncludingAppleCDN() throws {
        let cf = try SpeedTarget.resolve(preset: .cloudflare, customURL: "")
        #expect(cf.host == "speed.cloudflare.com")
        #expect(cf.makeDownloadURL(bytes: 5_000_000, nonce: "abc").contains("bytes=5000000"))

        let apple = try SpeedTarget.resolve(preset: .appleCDN, customURL: "")
        #expect(apple.host == "mensura.cdn-apple.com")
        #expect(apple.isAppleCDNEndpoint)
        #expect(apple.makeDownloadURL(bytes: 5_000_000, nonce: "xyz").contains("nonce=xyz"))

        let custom = try SpeedTarget.resolve(preset: .custom, customURL: "https://cdn.example.com/100mb.bin?sig=abc")
        #expect(custom.host == "cdn.example.com")
        #expect(!custom.isCloudflareEndpoint)
        #expect(custom.makeDownloadURL(bytes: 5_000_000, nonce: "n1") == "https://cdn.example.com/100mb.bin?sig=abc")

        #expect(throws: (any Error).self) {
            try SpeedTarget.resolve(preset: .custom, customURL: "ftp://bad.example.com/file")
        }
    }

    @Test func proxyConfigurationParsingHTTPAndSOCKS5() throws {
        let httpAuth = try ProxyConfiguration.parse("http://alice:p%40ss@127.0.0.1:7897")
        #expect(httpAuth.scheme == .http)
        #expect(httpAuth.host == "127.0.0.1")
        #expect(httpAuth.port == 7897)
        #expect(httpAuth.username == "alice")
        #expect(httpAuth.password == "p@ss")
        #expect(httpAuth.basicProxyAuthorizationHeader != nil)
        #expect(httpAuth.connectionProxyDictionary["HTTPPort"] as? Int == 7897)

        let socks = try ProxyConfiguration.parse("socks5h://127.0.0.1:7898")
        #expect(socks.scheme == .socks5)
        #expect(socks.port == 7898)
        #expect(socks.basicProxyAuthorizationHeader == nil)
        #expect(socks.connectionProxyDictionary["SOCKSPort"] as? Int == 7898)
    }

    @Test func multiplierAndRegionParserStripsProtocolNoise() {
        let noisyNormal = NodeMetadataParser.parse(name: "🇭🇰 香港 Hysteria2 IPv6 HTTP/2 10Gbps #02")
        #expect(abs(noisyNormal.multiplier - 1.0) < 0.001)
        #expect(!noisyNormal.hasExplicitMultiplier)
        #expect(noisyNormal.regionCode == "HK")

        let serial01x = NodeMetadataParser.parse(name: "SG-01x Hy2")
        #expect(abs(serial01x.multiplier - 1.0) < 0.001)
        #expect(serial01x.regionCode == "SG")

        let economy = NodeMetadataParser.parse(name: "🇯🇵 日本下载节点 | 0.2x")
        #expect(abs(economy.multiplier - 0.2) < 0.001)
        #expect(economy.isLowMultiplier)
        #expect(economy.regionCode == "JP")

        let highChinese = NodeMetadataParser.parse(name: "🇺🇸 美国 IPLC 专线 [倍率:2.5]")
        #expect(abs(highChinese.multiplier - 2.5) < 0.001)
        #expect(highChinese.isHighMultiplier)
        #expect(highChinese.hasPremiumLineHint)
        #expect(highChinese.regionCode == "US")

        let highPrefix = NodeMetadataParser.parse(name: "TW 家宽原生 [×3]")
        #expect(abs(highPrefix.multiplier - 3.0) < 0.001)
        #expect(highPrefix.hasPremiumLineHint)
        #expect(highPrefix.regionCode == "TW")
    }

    @Test func scenarioScorerPenalizesBlockedAIAndBufferbloat() {
        let balanced = NodeResult(
            name: "SG-Pro",
            type: "VLESS",
            latencyStatus: .measured(45),
            latencySamples: [43, 45, 47],
            loadedDelayMs: 70,
            speedSamples: [22.0, 22.0],
            parallelSpeed: 52.0,
            serviceProbes: [
                .youtube: true, .tiktok: true, .disneyPlus: true,
                .openai: true, .gemini: true, .github: true, .telegram: true
            ],
            routeVerified: true
        )
        #expect(balanced.score(for: .streaming) == 92)
        #expect(balanced.score(for: .aiProductivity) == 94)
        #expect(balanced.score(for: .realtime) == 92)

        let cfBoostAIBlocked = NodeResult(
            name: "HK-CF-Boost",
            type: "SS",
            latencyStatus: .measured(50),
            latencySamples: [44, 56],
            loadedDelayMs: 145,
            speedSamples: [38.0],
            parallelSpeed: 78.0,
            serviceProbes: [
                .youtube: true, .tiktok: false, .disneyPlus: true,
                .openai: false, .gemini: false, .github: true, .telegram: true
            ],
            routeVerified: true
        )
        let streamScore = cfBoostAIBlocked.score(for: .streaming) ?? 0
        let aiBreakdown = cfBoostAIBlocked.scoreBreakdown(for: .aiProductivity)
        #expect(streamScore > 80)
        #expect(abs((aiBreakdown?.gateMultiplier ?? 1.0) - 0.45) < 0.01)
        #expect((aiBreakdown?.totalScore ?? 100) < 40)

        let bloated = NodeResult(
            name: "JP-Bloated",
            type: "Trojan",
            latencyStatus: .measured(40),
            latencySamples: [35, 65],
            loadedDelayMs: 360,
            speedSamples: [20.0],
            parallelSpeed: 45.0,
            serviceProbes: [.telegram: true],
            routeVerified: true
        )
        #expect((bloated.score(for: .realtime) ?? 100) < (balanced.score(for: .realtime) ?? 0))
    }

    @Test func singleStreamWarmupTrimmingExcludesSlowStart() {
        let trace = StreamTrace(
            launchTime: 0.0,
            firstByteTime: 0.50,
            endTime: 3.50,
            totalBytes: 26_500_000,
            ticks: [
                ThroughputTick(time: 0.50, bytes: 100_000),
                ThroughputTick(time: 0.90, bytes: 1_500_000),
                ThroughputTick(time: 1.25, bytes: 4_000_000),
                ThroughputTick(time: 2.00, bytes: 11_500_000),
                ThroughputTick(time: 3.50, bytes: 26_500_000)
            ]
        )

        let sample = ThroughputCalculator.calculateSingleStream(trace: trace)
        #expect(abs(sample.steadyDuration - 2.25) < 0.001)
        #expect(abs(sample.megabytesPerSecond - 10.0) < 0.05)
        #expect(abs((sample.ttfbMs ?? 0) - 500.0) < 1.0)
        #expect(sample.sparklineMBps.count == 14)
    }

    @Test func parallelStreamsExcludeHandshakeOverhead() {
        let traces = (0..<4).map { idx in
            let fb = 0.80 + Double(idx) * 0.02
            return StreamTrace(
                launchTime: 0.0,
                firstByteTime: fb,
                endTime: 3.80,
                totalBytes: 15_000_000,
                ticks: [
                    ThroughputTick(time: fb, bytes: 100_000),
                    ThroughputTick(time: 1.55, bytes: 3_750_000),
                    ThroughputTick(time: 2.55, bytes: 8_750_000),
                    ThroughputTick(time: 3.80, bytes: 15_000_000)
                ]
            )
        }

        let result = ThroughputCalculator.calculateParallelStreams(traces: traces, expectedStreams: 4)
        #expect(result.successfulStreams == 4)
        #expect(abs(result.megabytesPerSecond - 20.0) < 0.2)
    }
}
