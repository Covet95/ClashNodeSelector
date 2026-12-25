import Foundation

public struct ScenarioScoreBreakdown: Equatable, Sendable {
    public let profile: ScenarioProfile
    public let totalScore: Int
    public let singleScore: Int
    public let parallelScore: Int
    public let latencyScore: Int
    public let jitterScore: Int
    public let bloatScore: Int
    public let reachabilityScore: Int
    public let gateMultiplier: Double
    public let gateReason: String?
    public let isStage0Estimate: Bool

    public init(
        profile: ScenarioProfile,
        totalScore: Int,
        singleScore: Int,
        parallelScore: Int,
        latencyScore: Int,
        jitterScore: Int,
        bloatScore: Int,
        reachabilityScore: Int,
        gateMultiplier: Double,
        gateReason: String?,
        isStage0Estimate: Bool
    ) {
        self.profile = profile
        self.totalScore = totalScore
        self.singleScore = singleScore
        self.parallelScore = parallelScore
        self.latencyScore = latencyScore
        self.jitterScore = jitterScore
        self.bloatScore = bloatScore
        self.reachabilityScore = reachabilityScore
        self.gateMultiplier = gateMultiplier
        self.gateReason = gateReason
        self.isStage0Estimate = isStage0Estimate
    }
}

public enum ScenarioScorer {
    public static func evaluate(_ node: NodeResult, profile: ScenarioProfile) -> ScenarioScoreBreakdown? {
        if node.routeVerified == false {
            return zeroBreakdown(profile: profile, reason: "路由校验未通过")
        }
        if node.isTimedOut {
            return zeroBreakdown(profile: profile, reason: "节点超时不可用")
        }

        let hasSpeedSample = (node.singleMedianSpeed ?? node.pilotSpeed) != nil
        let hasLatencySample = node.delayMs != nil
        let hasServiceProbes = !node.serviceProbes.isEmpty

        guard hasSpeedSample || hasLatencySample || hasServiceProbes else {
            return nil
        }

        if node.errorMessage != nil && !hasSpeedSample {
            return zeroBreakdown(profile: profile, reason: "测速请求异常")
        }

        let v1 = node.singleMedianSpeed ?? node.pilotSpeed ?? 0
        let v4 = node.parallelSpeed

        let sSingle = hasSpeedSample ? 100.0 * (1.0 - exp(-max(0, v1) / 10.0)) : 0.0
        let sParallel: Double
        if let v4, v4 > 0 {
            sParallel = 100.0 * (1.0 - exp(-v4 / 22.0))
        } else {
            // In lightweight AI mode or Stage 1 burst where 4-way download is intentionally skipped, close weights smoothly.
            sParallel = sSingle
        }

        let idleLatency = node.delayMs ?? 180.0
        let sLatency = 100.0 * exp(-max(0.0, idleLatency - 30.0) / 140.0)

        let jitter = node.jitterMs ?? 6.0
        let loss = min(1.0, max(0.0, node.probeLossRate))
        let spread = node.spreadPercent ?? 0.0
        let sJitter = 100.0
            * exp(-max(0.0, jitter) / 25.0)
            * (1.0 - 0.7 * loss)
            * exp(-max(0.0, spread - 15.0) / 80.0)

        let sBloat: Double
        if let delta = node.bufferbloatDeltaMs {
            sBloat = 100.0 * exp(-max(0.0, delta - 20.0) / 130.0)
        } else {
            sBloat = 65.0
        }

        let sReach = computeReachabilityScore(for: node, profile: profile)

        let (gate, gateReason) = computeGate(
            for: node,
            profile: profile,
            hasSpeedSample: hasSpeedSample,
            singleSpeed: v1
        )

        let isStage0Only = !hasSpeedSample
        let rawComposite: Double

        if isStage0Only {
            // Before download throughput is measured (Stage 0 only or high-multiplier skip),
            // normalize across Stage 0 observables and cap at 82 so verified throughput winners stay on top.
            switch profile {
            case .streaming:
                rawComposite = min(82.0, 0.35 * sLatency + 0.30 * sJitter + 0.35 * sReach)
            case .aiProductivity:
                rawComposite = min(85.0, 0.38 * sLatency + 0.20 * sJitter + 0.42 * sReach)
            case .realtime:
                rawComposite = min(84.0, 0.46 * sLatency + 0.44 * sJitter + 0.10 * sReach)
            }
        } else {
            switch profile {
            case .streaming:
                rawComposite = 0.35 * sSingle
                    + 0.25 * sParallel
                    + 0.10 * sLatency
                    + 0.10 * sJitter
                    + 0.05 * sBloat
                    + 0.15 * sReach
            case .aiProductivity:
                rawComposite = 0.15 * sSingle
                    + 0.05 * sParallel
                    + 0.25 * sLatency
                    + 0.15 * sJitter
                    + 0.05 * sBloat
                    + 0.35 * sReach
            case .realtime:
                rawComposite = 0.10 * sSingle
                    + 0.05 * sParallel
                    + 0.30 * sLatency
                    + 0.30 * sJitter
                    + 0.20 * sBloat
                    + 0.05 * sReach
            }
        }

        let gated = max(0.0, min(100.0, gate * rawComposite))
        return ScenarioScoreBreakdown(
            profile: profile,
            totalScore: Int(gated.rounded()),
            singleScore: Int(sSingle.rounded()),
            parallelScore: Int(sParallel.rounded()),
            latencyScore: Int(sLatency.rounded()),
            jitterScore: Int(sJitter.rounded()),
            bloatScore: Int(sBloat.rounded()),
            reachabilityScore: Int(sReach.rounded()),
            gateMultiplier: gate,
            gateReason: gateReason,
            isStage0Estimate: isStage0Only
        )
    }

    private static func computeReachabilityScore(for node: NodeResult, profile: ScenarioProfile) -> Double {
        let targets = ServiceProbeID.weightedProbes(for: profile)
        var measuredWeight = 0.0
        var passedWeight = 0.0

        for item in targets {
            if let ok = node.serviceProbes[item.probe] {
                measuredWeight += item.weight
                if ok {
                    passedWeight += item.weight
                }
            }
        }

        guard measuredWeight > 0 else {
            return node.isAvailable ? 75.0 : 0.0
        }
        return 100.0 * (passedWeight / measuredWeight)
    }

    private static func computeGate(
        for node: NodeResult,
        profile: ScenarioProfile,
        hasSpeedSample: Bool,
        singleSpeed: Double
    ) -> (Double, String?) {
        switch profile {
        case .streaming:
            if hasSpeedSample && singleSpeed <= 1.5 {
                return (0.50, "单连接低于 1.5 MB/s，触发流媒体低速降权")
            }
            return (1.0, nil)

        case .aiProductivity:
            let openaiKnown = node.serviceProbes[.openai]
            let geminiKnown = node.serviceProbes[.gemini]
            if openaiKnown == false && geminiKnown == false {
                return (0.45, "OpenAI 与 Gemini 均不可达，触发 AI 受限门控")
            }
            return (1.0, nil)

        case .realtime:
            if node.probeLossRate >= 0.40 {
                return (0.40, "连续探测超时率 ≥ 40%，实时通话易断流")
            }
            return (1.0, nil)
        }
    }

    private static func zeroBreakdown(profile: ScenarioProfile, reason: String) -> ScenarioScoreBreakdown {
        ScenarioScoreBreakdown(
            profile: profile,
            totalScore: 0,
            singleScore: 0,
            parallelScore: 0,
            latencyScore: 0,
            jitterScore: 0,
            bloatScore: 0,
            reachabilityScore: 0,
            gateMultiplier: 0,
            gateReason: reason,
            isStage0Estimate: false
        )
    }
}
