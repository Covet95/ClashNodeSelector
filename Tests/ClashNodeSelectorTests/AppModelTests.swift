import Foundation
import Testing
@testable import ClashNodeSelectorCore

private final class MockMihomoClient: MihomoControlling, @unchecked Sendable {
    private let lock = NSLock()
    var snapshot: CoreSnapshot
    var currentSelections: [String: String]
    var allDelays: [String: Double]
    var isolatedDelays: [String: [Double]] = [:]
    var serviceProbeResults: [String: [ServiceProbeID: Double?]] = [:]
    var burstRunner: (String, Int) async throws -> BurstProbeResult
    var speedRunner: (String, ScenarioProfile) async throws -> AdaptiveSpeedResult
    var burstVisitedNodes: [String] = []
    var stage2VisitedNodes: [String] = []
    var syncRestored: [(group: String, node: String)] = []

    init(
        snapshot: CoreSnapshot,
        currentSelections: [String: String],
        allDelays: [String: Double],
        burstRunner: ((String, Int) async throws -> BurstProbeResult)? = nil,
        speedRunner: ((String, ScenarioProfile) async throws -> AdaptiveSpeedResult)? = nil
    ) {
        self.snapshot = snapshot
        self.currentSelections = currentSelections
        self.allDelays = allDelays
        self.burstRunner = burstRunner ?? { node, _ in
            BurstProbeResult(
                sample: DownloadSample(
                    bytes: 4_000_000,
                    totalDuration: 0.4,
                    steadyDuration: 0.3,
                    bytesPerSecond: 18_000_000,
                    ttfbMs: 95,
                    sparklineMBps: [10, 15, 18, 18]
                ),
                route: RouteVerification(host: "speed.cloudflare.com", chains: [node, "PROXY"], rule: "MATCH")
            )
        }
        self.speedRunner = speedRunner ?? { _, _ in
            AdaptiveSpeedResult(
                pilot: DownloadSample(bytes: 4_000_000, totalDuration: 0.4, steadyDuration: 0.3, bytesPerSecond: 18_000_000),
                sampleSpeeds: [20.0, 22.0],
                parallelSpeed: 42.0,
                loadedDelayMs: 75.0,
                adaptiveBytes: 24_000_000,
                totalBytes: 48_000_000,
                parallelError: nil
            )
        }
    }

    func fetchSnapshot(settings: ControllerSettings) async throws -> CoreSnapshot {
        snapshot
    }

    func currentSelection(group: String, settings: ControllerSettings) async throws -> String {
        lock.withLock {
            currentSelections[group] ?? ""
        }
    }

    func selectNode(_ node: String, in group: String, settings: ControllerSettings) async throws {
        lock.withLock {
            currentSelections[group] = node
        }
    }

    func restoreNodeSync(_ node: String, in group: String, settings: ControllerSettings) throws {
        lock.withLock {
            currentSelections[group] = node
            syncRestored.append((group, node))
        }
    }

    func testAllDelays(in group: String, settings: ControllerSettings) async throws -> [String: Double] {
        allDelays
    }

    func testNodeDelay(_ node: String, settings: ControllerSettings) async throws -> Double {
        popIsolatedDelay(for: node)
    }

    func testNodeDelay(
        _ node: String,
        url: String,
        expectedStatus: String?,
        timeoutMs: Int,
        settings: ControllerSettings
    ) async throws -> Double {
        if let matchedProbe = ServiceProbeID.allCases.first(where: { $0.probeURL == url }) {
            let configured = lock.withLock { serviceProbeResults[node]?[matchedProbe] }
            if let configured {
                if let ms = configured {
                    return ms
                }
                throw MihomoError.invalidResponse("Blocked or status mismatch")
            }
            return allDelays[node] ?? 60.0
        }
        return popIsolatedDelay(for: node)
    }

    private func popIsolatedDelay(for node: String) -> Double {
        lock.withLock {
            if var list = isolatedDelays[node], !list.isEmpty {
                let first = list.removeFirst()
                isolatedDelays[node] = list
                return first
            }
            return allDelays[node] ?? 50.0
        }
    }

    func verifyRoute(
        for node: String,
        through proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings
    ) async throws -> RouteVerification {
        RouteVerification(host: target.host, chains: [node, "PROXY"], rule: "MATCH")
    }

    func fastBurstTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        durationSeconds: Double,
        maxBytes: Int,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ liveBytesPerSecond: Double?) -> Void
    ) async throws -> BurstProbeResult {
        lock.withLock { burstVisitedNodes.append(nodeName) }
        onProgress(18_000_000)
        return try await burstRunner(nodeName, maxBytes)
    }

    func adaptiveSpeedTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        pilotHint: DownloadSample?,
        profile: ScenarioProfile,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> AdaptiveSpeedResult {
        lock.withLock { stage2VisitedNodes.append(nodeName) }
        onProgress("稳态压测中", 35_000_000)
        return try await speedRunner(nodeName, profile)
    }
}

@Suite("AppModel Funnel, Multiplier Guard & Undo Tests")
@MainActor
struct AppModelTests {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "ClashNodeSelectorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeSampleSnapshot() -> CoreSnapshot {
        let nodes = [
            NodeDescriptor(name: "HK-01", type: "SS"),
            NodeDescriptor(name: "HK-02", type: "VLESS"),
            NodeDescriptor(name: "SG-01", type: "Trojan"),
            NodeDescriptor(name: "JP-01", type: "VLESS"),
            NodeDescriptor(name: "VIP-IPLC [3x]", type: "VLESS"),
            NodeDescriptor(name: "US-Current", type: "Hysteria2"),
            NodeDescriptor(name: "Dead-Node", type: "VMess")
        ]
        let group = ProxyGroup(
            name: "PROXY",
            type: "Selector",
            current: "US-Current",
            members: nodes.map(\.name),
            leafCount: nodes.count
        )
        return CoreSnapshot(
            version: "1.19",
            coreMode: "rule",
            groups: [group],
            nodesByGroup: ["PROXY": nodes],
            activeGroupName: "PROXY",
            proxyAddress: "http://127.0.0.1:7897"
        )
    }

    @Test func latencyOnlyPerformsZeroSwitchStage0AndMarksTimeouts() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 35, "SG-01": 65]
        )
        client.serviceProbeResults["HK-01"] = [.openai: nil, .gemini: nil, .github: 55, .telegram: 40]
        client.serviceProbeResults["SG-01"] = [.openai: 110, .gemini: 95, .github: 80, .telegram: 70]

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        model.scenarioProfile = .aiProductivity
        await model.refresh()
        await model.runLatencyOnly()

        let dead = model.nodes.first(where: { $0.name == "Dead-Node" })
        #expect(dead?.latencyStatus == .timeout)
        #expect(dead?.isTimedOut == true)

        #expect(client.currentSelections["PROXY"] == "US-Current")
        #expect(model.bestNode?.name == "SG-01")
    }

    @Test func funnelSkipsHighMultiplierInBatchAndPrunesToTop3Finalists() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: [
                "VIP-IPLC [3x]": 22,
                "HK-01": 30,
                "HK-02": 40,
                "SG-01": 55,
                "JP-01": 70,
                "US-Current": 160
            ]
        )
        client.burstRunner = { node, _ in
            let speedMB: Double
            switch node {
            case "HK-01": speedMB = 30
            case "HK-02": speedMB = 25
            case "SG-01": speedMB = 20
            case "JP-01": speedMB = 2
            default: speedMB = 8
            }
            return BurstProbeResult(
                sample: DownloadSample(bytes: 3_000_000, totalDuration: 0.4, steadyDuration: 0.3, bytesPerSecond: speedMB * 1_000_000),
                route: RouteVerification(host: "speed.cloudflare.com", chains: [node, "PROXY"], rule: "MATCH")
            )
        }

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        model.scenarioProfile = .streaming
        model.candidateLimit = 5
        model.includeCurrentNodeBaseline = true
        await model.refresh()
        await model.runSmartTest()

        let vip = model.nodes.first(where: { $0.name == "VIP-IPLC [3x]" })
        #expect(vip?.skippedDownloadDueToMultiplier == true)
        #expect(!client.burstVisitedNodes.contains("VIP-IPLC [3x]"))

        #expect(client.burstVisitedNodes.contains("JP-01"))
        #expect(!client.stage2VisitedNodes.contains("JP-01"))
        #expect(model.nodes.first(where: { $0.name == "JP-01" })?.funnelStageReached == 1)

        #expect(client.stage2VisitedNodes.contains("HK-01"))
        #expect(client.stage2VisitedNodes.contains("US-Current"))
        #expect(client.currentSelections["PROXY"] == "US-Current")
    }

    @Test func manualSingleTestOnHighMultiplierNodeCapsAt8MBLightBurst() async {
        var observedMaxBytes = 0
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["VIP-IPLC [3x]": 25]
        )
        client.burstRunner = { node, maxBytes in
            observedMaxBytes = maxBytes
            return BurstProbeResult(
                sample: DownloadSample(bytes: 5_000_000, totalDuration: 0.4, steadyDuration: 0.3, bytesPerSecond: 25_000_000),
                route: RouteVerification(host: "speed.cloudflare.com", chains: [node, "PROXY"], rule: "MATCH")
            )
        }

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()

        model.triggerSingleNodeTest("VIP-IPLC [3x]")
        #expect(model.showConfirmation)
        #expect(model.estimatedBilledTrafficMB == 24)

        await model.runSmartTest(singleTargetNode: "VIP-IPLC [3x]")
        #expect(observedMaxBytes == 8_000_000)
        #expect(client.stage2VisitedNodes.isEmpty)
        #expect(client.currentSelections["PROXY"] == "US-Current")
    }

    @Test func externalSwitchDuringDownloadDiscardsPollutedResultAndStops() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 30, "HK-02": 40, "US-Current": 150]
        )
        client.burstRunner = { node, _ in
            if node == "HK-01" {
                client.currentSelections["PROXY"] = "SG-01"
            }
            return BurstProbeResult(
                sample: DownloadSample(bytes: 4_000_000, totalDuration: 0.3, steadyDuration: 0.2, bytesPerSecond: 40_000_000),
                route: RouteVerification(host: "speed.cloudflare.com", chains: [node, "PROXY"], rule: "MATCH")
            )
        }

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()
        await model.runSmartTest()

        let hk01 = model.nodes.first(where: { $0.name == "HK-01" })
        #expect(hk01?.pilotSpeed == nil)
        #expect(hk01?.errorMessage != nil)
        #expect(client.currentSelections["PROXY"] == "SG-01")
    }

    @Test func instantSwitchAndOneClickUndo() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 30]
        )
        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()

        model.switchNodeInstant("HK-01")
        try? await Task.sleep(nanoseconds: 120_000_000)
        #expect(model.currentNodeName == "HK-01")
        #expect(model.undoSwitchState?.previousNode == "US-Current")

        model.undoLastSwitch()
        try? await Task.sleep(nanoseconds: 120_000_000)
        #expect(model.currentNodeName == "US-Current")
        #expect(model.undoSwitchState == nil)
    }

    @Test func terminationRestorerWorksMidFlight() async throws {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 30, "US-Current": 120]
        )
        final class Flag: @unchecked Sendable {
            let lock = NSLock()
            var entered = false
        }
        let flag = Flag()
        client.burstRunner = { node, _ in
            flag.lock.withLock { flag.entered = true }
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return BurstProbeResult(
                sample: DownloadSample(bytes: 1_000_000, totalDuration: 0.2, steadyDuration: 0.1, bytesPerSecond: 10_000_000),
                route: RouteVerification(host: "speed.cloudflare.com", chains: [node, "PROXY"], rule: "MATCH")
            )
        }

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()
        model.startSmartTestTask(singleTarget: "HK-01")

        for _ in 0..<40 {
            if flag.lock.withLock({ flag.entered }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(flag.lock.withLock { flag.entered })

        let restorer = model.makeTerminationRestorer()
        #expect(restorer != nil)
        restorer?()
        #expect(client.currentSelections["PROXY"] == "US-Current")
        #expect(client.syncRestored.last?.node == "US-Current")
    }
}
