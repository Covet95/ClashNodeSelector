import XCTest
@testable import ClashNodeSelectorCore

private final class MockMihomoClient: MihomoControlling, @unchecked Sendable {
    private let lock = NSLock()
    var snapshot: CoreSnapshot
    var currentSelections: [String: String]
    var allDelays: [String: Double]
    var isolatedDelays: [String: [Double]] = [:]
    var routeVerifier: (String) throws -> RouteVerification
    var speedRunner: (String) async throws -> AdaptiveSpeedResult
    var onSelectNode: ((String, String) -> Void)?
    var selectHistory: [(group: String, node: String)] = []
    var syncRestored: [(group: String, node: String)] = []

    init(
        snapshot: CoreSnapshot,
        currentSelections: [String: String],
        allDelays: [String: Double],
        routeVerifier: @escaping (String) throws -> RouteVerification = { node in
            RouteVerification(host: "speed.cloudflare.com", chains: [node, "PROXY"], rule: "MATCH")
        },
        speedRunner: @escaping (String) async throws -> AdaptiveSpeedResult = { _ in
            AdaptiveSpeedResult(
                pilot: DownloadSample(bytes: 1_000_000, totalDuration: 0.2, steadyDuration: 0.1, bytesPerSecond: 10_000_000),
                sampleSpeeds: [20.0, 22.0],
                parallelSpeed: 35.0,
                loadedDelayMs: 90.0,
                adaptiveBytes: 24_000_000,
                totalBytes: 60_000_000,
                parallelError: nil
            )
        }
    ) {
        self.snapshot = snapshot
        self.currentSelections = currentSelections
        self.allDelays = allDelays
        self.routeVerifier = routeVerifier
        self.speedRunner = speedRunner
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
        let hook: ((String, String) -> Void)? = lock.withLock {
            currentSelections[group] = node
            selectHistory.append((group, node))
            return onSelectNode
        }
        hook?(group, node)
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
        try routeVerifier(node)
    }

    func adaptiveSpeedTest(
        nodeName: String,
        throughProxy proxyAddress: String,
        target: SpeedTarget,
        settings: ControllerSettings,
        onProgress: @escaping @Sendable (_ phase: String, _ liveBytesPerSecond: Double?) -> Void
    ) async throws -> AdaptiveSpeedResult {
        onProgress("测速中", 25_000_000)
        return try await speedRunner(nodeName)
    }
}

@MainActor
final class AppModelTests: XCTestCase {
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

    func testLatencyOnlyMarksMissingNodesAsTimeout() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 35, "SG-01": 65]
        )
        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()
        await model.runLatencyOnly()

        let dead = model.nodes.first(where: { $0.name == "Dead-Node" })
        XCTAssertEqual(dead?.latencyStatus, .timeout)
        XCTAssertTrue(dead?.isTimedOut ?? false)

        let hk = model.nodes.first(where: { $0.name == "HK-01" })
        XCTAssertEqual(hk?.delayMs, 35)
    }

    func testSmartTestIncludesCurrentNodeBaselineAndRestoresOriginal() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: [
                "HK-01": 30,
                "HK-02": 40,
                "SG-01": 70,
                "US-Current": 160
            ]
        )
        client.isolatedDelays["HK-01"] = [31, 33, 35]

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        model.candidateLimit = 2
        model.includeCurrentNodeBaseline = true
        await model.refresh()
        await model.runSmartTest()

        // Top 2 by latency: HK-01 (30), HK-02 (40), plus baseline US-Current (160)
        XCTAssertEqual(model.testedSpeedCount, 3)
        XCTAssertNotNil(model.nodes.first(where: { $0.name == "US-Current" })?.parallelSpeed)
        XCTAssertNil(model.nodes.first(where: { $0.name == "SG-01" })?.parallelSpeed)

        // Original node restored at end
        XCTAssertEqual(client.currentSelections["PROXY"], "US-Current")
        XCTAssertEqual(model.currentNodeName, "US-Current")

        // Isolated latency samples replaced burst sample
        let hk01 = model.nodes.first(where: { $0.name == "HK-01" })
        XCTAssertEqual(hk01?.latencySamples, [31, 33, 35])
        XCTAssertEqual(hk01?.delayMs, 33)
        XCTAssertEqual(hk01?.jitterMs, 2.0)
    }

    func testExternalSwitchDuringDownloadDiscardsPollutedResultAndStops() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 30, "HK-02": 40, "US-Current": 150]
        )
        client.speedRunner = { node in
            if node == "HK-01" {
                // Simulate user switching to SG-01 manually during HK-01's download
                client.currentSelections["PROXY"] = "SG-01"
            }
            return AdaptiveSpeedResult(
                pilot: DownloadSample(bytes: 1_000_000, totalDuration: 0.2, steadyDuration: 0.1, bytesPerSecond: 10_000_000),
                sampleSpeeds: [50.0, 52.0],
                parallelSpeed: 80.0,
                adaptiveBytes: 24_000_000,
                totalBytes: 60_000_000,
                parallelError: nil
            )
        }

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        model.candidateLimit = 5
        await model.refresh()
        await model.runSmartTest()

        let hk01 = model.nodes.first(where: { $0.name == "HK-01" })
        XCTAssertNil(hk01?.parallelSpeed, "Polluted speed sample must not be saved")
        XCTAssertNotNil(hk01?.errorMessage)
        XCTAssertEqual(client.currentSelections["PROXY"], "SG-01", "Must preserve user's external selection")
    }

    func testStabilitySortingPrioritizesQualifiedFastStableOverSlowFlat() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: ["HK-01": 30, "HK-02": 40, "SG-01": 50]
        )
        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()

        model.nodes = [
            NodeResult(name: "SlowFlat", type: "SS", latencyStatus: .measured(20), speedSamples: [0.1, 0.1], parallelSpeed: 0.1, routeVerified: true),
            NodeResult(name: "FastStable", type: "SS", latencyStatus: .measured(40), speedSamples: [30.0, 31.0], parallelSpeed: 40.0, routeVerified: true),
            NodeResult(name: "Untested", type: "SS", latencyStatus: .measured(10))
        ]
        model.sortMode = .stability

        XCTAssertEqual(model.filteredNodes.map(\.name), ["FastStable", "SlowFlat", "Untested"])
    }

    func testFilteredTopScopeRespectsSearchTextAndTerminationRestoresOriginal() async {
        let client = MockMihomoClient(
            snapshot: makeSampleSnapshot(),
            currentSelections: ["PROXY": "US-Current"],
            allDelays: [
                "HK-01": 30,
                "HK-02": 40,
                "SG-01": 70,
                "US-Current": 150
            ]
        )
        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        model.testScope = .filteredTop
        model.candidateLimit = 5
        model.includeCurrentNodeBaseline = false
        model.searchText = "SG"
        await model.refresh()
        await model.runSmartTest()

        XCTAssertEqual(model.testedSpeedCount, 1)
        XCTAssertNotNil(model.nodes.first(where: { $0.name == "SG-01" })?.parallelSpeed)
        XCTAssertNil(model.nodes.first(where: { $0.name == "HK-01" })?.parallelSpeed)

        // Verify termination restorer works when test is mid-flight
        let startedExpectation = expectation(description: "entered download")
        client.speedRunner = { _ in
            startedExpectation.fulfill()
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return AdaptiveSpeedResult(
                pilot: DownloadSample(bytes: 1_000_000, totalDuration: 0.2, steadyDuration: 0.1, bytesPerSecond: 10_000_000),
                sampleSpeeds: [10.0, 10.0],
                parallelSpeed: 10.0,
                adaptiveBytes: 10_000_000,
                totalBytes: 30_000_000,
                parallelError: nil
            )
        }
        model.searchText = "HK"
        model.startSmartTestTask(singleTarget: nil)
        await fulfillment(of: [startedExpectation], timeout: 3.0)

        let restorer = model.makeTerminationRestorer()
        XCTAssertNotNil(restorer)
        restorer?()
        XCTAssertEqual(client.currentSelections["PROXY"], "US-Current")
        XCTAssertEqual(client.syncRestored.last?.node, "US-Current")
    }

    func testGroupSwitchingDoesNotLeakRouteDescriptionAcrossGroups() async {
        let hkNodes = [NodeDescriptor(name: "Shared-01", type: "SS")]
        let streamingNodes = [NodeDescriptor(name: "Shared-01", type: "SS")]
        let snapshot = CoreSnapshot(
            version: "1.19",
            coreMode: "rule",
            groups: [
                ProxyGroup(name: "PROXY", type: "Selector", current: "Shared-01", members: ["Shared-01"], leafCount: 1),
                ProxyGroup(name: "Streaming", type: "Selector", current: "Shared-01", members: ["Shared-01"], leafCount: 1)
            ],
            nodesByGroup: ["PROXY": hkNodes, "Streaming": streamingNodes],
            activeGroupName: "PROXY",
            proxyAddress: "http://127.0.0.1:7897"
        )
        let client = MockMihomoClient(
            snapshot: snapshot,
            currentSelections: ["PROXY": "Shared-01", "Streaming": "Shared-01"],
            allDelays: ["Shared-01": 45]
        )

        let model = AppModel(client: client, userDefaults: makeIsolatedDefaults())
        await model.refresh()
        await model.runSmartTest()
        XCTAssertEqual(model.nodes.first?.routeDescription, "Shared-01 → PROXY")

        model.selectGroup("Streaming")
        XCTAssertEqual(model.activeGroupName, "Streaming")
        XCTAssertNil(model.nodes.first?.routeDescription)
    }
}
