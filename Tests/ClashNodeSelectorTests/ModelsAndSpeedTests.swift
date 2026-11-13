import XCTest
@testable import ClashNodeSelectorCore

final class ModelsAndSpeedTests: XCTestCase {
    func testSpeedTargetResolution() throws {
        let cf = try SpeedTarget.resolve(preset: .cloudflare, customURL: "")
        XCTAssertEqual(cf.host, "speed.cloudflare.com")
        XCTAssertTrue(cf.makeDownloadURL(bytes: 5_000_000, nonce: "abc").contains("bytes=5000000"))

        let custom = try SpeedTarget.resolve(preset: .custom, customURL: "https://cdn.example.com/100mb.bin?sig=abc")
        XCTAssertEqual(custom.host, "cdn.example.com")
        XCTAssertFalse(custom.isCloudflareEndpoint)
        XCTAssertEqual(custom.makeDownloadURL(bytes: 5_000_000, nonce: "n1"), "https://cdn.example.com/100mb.bin?sig=abc")

        XCTAssertThrowsError(try SpeedTarget.resolve(preset: .custom, customURL: "ftp://bad.example.com/file"))
    }

    func testSingleStreamWarmupTrimmingExcludesSlowStart() {
        // Launch at 0.0, TTFB at 0.50 (slow TLS handshake), slow ramp 0.5..1.3 (4 MB), steady 1.3..3.5 (10 MB/s -> 22 MB)
        let trace = StreamTrace(
            launchTime: 0.0,
            firstByteTime: 0.50,
            endTime: 3.50,
            totalBytes: 26_000_000,
            ticks: [
                ThroughputTick(time: 0.50, bytes: 100_000),
                ThroughputTick(time: 0.90, bytes: 1_500_000),
                ThroughputTick(time: 1.25, bytes: 4_000_000),
                ThroughputTick(time: 2.00, bytes: 11_500_000),
                ThroughputTick(time: 3.50, bytes: 26_500_000)
            ]
        )

        let sample = ThroughputCalculator.calculateSingleStream(trace: trace)
        // activeDuration = 3.0s, warmup = min(0.8, 0.75) = 0.75s -> steadyStart = 1.25s, steadyEnd = 3.50s
        // steadyBytes = 26_500_000 - 4_000_000 = 22_500_000 over 2.25s = 10_000_000 B/s
        XCTAssertEqual(sample.steadyDuration, 2.25, accuracy: 0.001)
        XCTAssertEqual(sample.megabytesPerSecond, 10.0, accuracy: 0.05)
    }

    func testParallelStreamsExcludeHandshakeOverhead() {
        // 4 streams each take 0.8s to handshake, then deliver 5 MB/s each (20 MB/s aggregate).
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
        XCTAssertEqual(result.successfulStreams, 4)
        // steadyWindow is [0.80 + 0.75 = 1.55, 3.80] = 2.25s, each stream +11.25 MB -> 45 MB / 2.25s = 20 MB/s
        XCTAssertEqual(result.megabytesPerSecond, 20.0, accuracy: 0.2)
    }

    func testNodeResultStatusAndStabilityQualification() {
        var slowButFlat = NodeResult(
            name: "Slow",
            type: "SS",
            latencyStatus: .measured(40),
            speedSamples: [0.20, 0.20],
            routeVerified: true
        )
        XCTAssertFalse(slowButFlat.isQualifiedForStabilitySort)
        XCTAssertEqual(slowButFlat.stabilityLabel, "低速")

        slowButFlat.speedSamples = [25.0, 26.0]
        XCTAssertTrue(slowButFlat.isQualifiedForStabilitySort)
        XCTAssertEqual(slowButFlat.stabilityLabel, "稳定")

        let timedOut = NodeResult(name: "Dead", type: "VMess", latencyStatus: .timeout)
        XCTAssertTrue(timedOut.isTimedOut)
        XCTAssertFalse(timedOut.isAvailable)
        XCTAssertNil(timedOut.delayMs)
    }
}
