import Foundation

public enum ReportExporter {
    public static func makeMarkdownReport(
        activeGroupName: String,
        currentNodeName: String,
        coreVersion: String,
        coreMode: String,
        profile: ScenarioProfile,
        bestNode: NodeResult?,
        nodes: [NodeResult]
    ) -> String {
        var lines: [String] = [
            "# Clash 节点智能选优报告",
            "",
            "- 评估场景：**\(profile.rawValue)**",
            "- 出站组：\(activeGroupName)",
            "- 当前节点：\(currentNodeName)",
            "- 内核：\(coreVersion) (\(coreMode))",
            ""
        ]
        if let best = bestNode {
            let scoreText = best.score(for: profile).map { "\($0) 分" } ?? "—"
            let speedText = best.medianSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—"
            lines.append("- 场景最佳推荐：**\(best.name)**（\(scoreText) · \(speedText)）")
            lines.append("")
        }

        lines.append("| 排名 | 节点 | 倍率 | 场景分 | 延迟 | 抖动 | 满载膨胀 | 单连接 | 4路并发 | 服务连通 | 状态 |")
        lines.append("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |")

        for (idx, node) in nodes.enumerated() {
            let mult = node.metadata.formattedMultiplierText
            let score = node.score(for: profile).map { "\($0)" } ?? "—"
            let delay = node.delayMs.map { String(format: "%.0f ms", $0) } ?? (node.isTimedOut ? "超时" : "—")
            let jitter = node.jitterMs.map { String(format: "%.1f ms", $0) } ?? "—"
            let bloat = node.bufferbloatDeltaMs.map { String(format: "+%.0f ms", $0) } ?? "—"
            let single = node.singleMedianSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—"
            let parallel = node.parallelSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—"
            let services = formatServiceSummary(for: node, profile: profile)
            lines.append("| \(idx + 1) | \(node.name) | \(mult) | \(score) | \(delay) | \(jitter) | \(bloat) | \(single) | \(parallel) | \(services) | \(node.stabilityLabel) |")
        }
        return lines.joined(separator: "\n")
    }

    public static func makeCSVReport(
        profile: ScenarioProfile,
        nodes: [NodeResult]
    ) -> String {
        var rows = [
            "Rank,Name,Type,Region,Multiplier,ScenarioScore,DelayMs,JitterMs,LoadedDelayMs,BufferbloatDeltaMs,TTFBMs,SingleMBps,ParallelMBps,SpreadPercent,PhysicalBytes,BilledBytes,ServicesUnlocked,RouteVerified,Status"
        ]
        for (idx, node) in nodes.enumerated() {
            let escapedName = "\"\(node.name.replacingOccurrences(of: "\"", with: "\"\""))\""
            let region = node.metadata.regionCode ?? ""
            let mult = String(format: "%.2f", node.metadata.multiplier)
            let score = node.score(for: profile).map(String.init) ?? ""
            let delay = node.delayMs.map { String(format: "%.1f", $0) } ?? (node.isTimedOut ? "TIMEOUT" : "")
            let jitter = node.jitterMs.map { String(format: "%.1f", $0) } ?? ""
            let loaded = node.loadedDelayMs.map { String(format: "%.1f", $0) } ?? ""
            let bloat = node.bufferbloatDeltaMs.map { String(format: "%.1f", $0) } ?? ""
            let ttfb = node.ttfbMs.map { String(format: "%.0f", $0) } ?? ""
            let single = node.singleMedianSpeed.map { String(format: "%.2f", $0) } ?? ""
            let parallel = node.parallelSpeed.map { String(format: "%.2f", $0) } ?? ""
            let spread = node.spreadPercent.map { String(format: "%.1f", $0) } ?? ""
            let services = "\"\(formatServiceSummary(for: node, profile: profile))\""
            let verified = node.routeVerified.map { $0 ? "true" : "false" } ?? ""
            let status = "\"\(node.stabilityLabel)\""

            rows.append(
                "\(idx + 1),\(escapedName),\(node.type),\(region),\(mult),\(score),\(delay),\(jitter),\(loaded),\(bloat),\(ttfb),\(single),\(parallel),\(spread),\(Int(node.bytesDownloaded)),\(Int(node.billedBytesDownloaded)),\(services),\(verified),\(status)"
            )
        }
        return rows.joined(separator: "\n")
    }

    public static func formatServiceSummary(for node: NodeResult, profile: ScenarioProfile) -> String {
        let relevant = ServiceProbeID.weightedProbes(for: profile).map(\.probe)
        let badges = relevant.compactMap { probe -> String? in
            guard let ok = node.serviceProbes[probe] else { return nil }
            return "\(probe.shortBadge):\(ok ? "OK" : "NO")"
        }
        return badges.isEmpty ? "—" : badges.joined(separator: " ")
    }
}
