import Foundation

public struct Stage0NodeOutcome: Sendable {
    public let nodeName: String
    public let latencySamples: [Double]
    public let lossRate: Double
    public let serviceProbes: [ServiceProbeID: Bool]
    public let serviceProbeDelays: [ServiceProbeID: Double]

    public var medianDelayMs: Double? {
        guard !latencySamples.isEmpty else { return nil }
        let sorted = latencySamples.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }
}

public enum BenchmarkRunner {
    private static let gstatic204 = "https://www.gstatic.com/generate_204"
    private static let cloudflare204 = "https://cp.cloudflare.com/generate_204"

    /// Zero-switch Stage 0 health & service reachability probe for a set of nodes with bounded concurrency.
    public static func runStage0Probes(
        nodeNames: [String],
        profile: ScenarioProfile,
        initialDelays: [String: Double] = [:],
        client: MihomoControlling,
        settings: ControllerSettings,
        maxConcurrency: Int = 6,
        onNodeCompleted: @escaping @Sendable (Stage0NodeOutcome) -> Void
    ) async throws {
        guard !nodeNames.isEmpty else { return }
        let serviceTargets = ServiceProbeID.weightedProbes(for: profile).map(\.probe)
        let latencySampleTargetCount = (profile == .realtime) ? 4 : 2

        try await withThrowingTaskGroup(of: Stage0NodeOutcome.self) { group in
            var iterator = nodeNames.makeIterator()

            func enqueueNext() -> Bool {
                guard !Task.isCancelled, let nextName = iterator.next() else { return false }
                let seedDelay = initialDelays[nextName]
                group.addTask {
                    await probeSingleNodeStage0(
                        nodeName: nextName,
                        seedDelay: seedDelay,
                        sampleCount: latencySampleTargetCount,
                        serviceTargets: serviceTargets,
                        client: client,
                        settings: settings
                    )
                }
                return true
            }

            for _ in 0..<min(maxConcurrency, nodeNames.count) {
                _ = enqueueNext()
            }

            while let outcome = try await group.next() {
                try Task.checkCancellation()
                onNodeCompleted(outcome)
                _ = enqueueNext()
            }
        }
    }

    private static func probeSingleNodeStage0(
        nodeName: String,
        seedDelay: Double?,
        sampleCount: Int,
        serviceTargets: [ServiceProbeID],
        client: MihomoControlling,
        settings: ControllerSettings
    ) async -> Stage0NodeOutcome {
        var samples: [Double] = []
        var totalAttempts = 0
        var failedAttempts = 0

        if let seedDelay, seedDelay > 0 {
            samples.append(seedDelay)
            totalAttempts += 1
        }

        for idx in 0..<sampleCount {
            if Task.isCancelled { break }
            totalAttempts += 1
            let probeURL = (idx % 2 == 0) ? gstatic204 : cloudflare204
            if let ms = try? await client.testNodeDelay(
                nodeName,
                url: probeURL,
                expectedStatus: "204",
                timeoutMs: 3000,
                settings: settings
            ), ms > 0 {
                samples.append(ms)
            } else {
                failedAttempts += 1
            }
            if idx + 1 < sampleCount {
                try? await Task.sleep(nanoseconds: 70_000_000)
            }
        }

        // Only probe scenario services if the node responded to at least one basic delay check.
        var probes: [ServiceProbeID: Bool] = [:]
        var probeDelays: [ServiceProbeID: Double] = [:]

        if !samples.isEmpty && !Task.isCancelled {
            await withTaskGroup(of: (ServiceProbeID, Double?).self) { serviceGroup in
                for probe in serviceTargets {
                    serviceGroup.addTask {
                        let ms = await client.testServiceProbe(node: nodeName, probe: probe, settings: settings)
                        return (probe, ms)
                    }
                }
                for await (probe, ms) in serviceGroup {
                    if let ms, ms > 0 {
                        probes[probe] = true
                        probeDelays[probe] = ms
                    } else {
                        probes[probe] = false
                    }
                }
            }
        }

        let lossRate = totalAttempts > 0 ? Double(failedAttempts) / Double(totalAttempts) : 1.0
        return Stage0NodeOutcome(
            nodeName: nodeName,
            latencySamples: samples,
            lossRate: lossRate,
            serviceProbes: probes,
            serviceProbeDelays: probeDelays
        )
    }
}
