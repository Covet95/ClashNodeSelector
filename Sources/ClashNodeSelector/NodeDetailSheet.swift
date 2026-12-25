import SwiftUI
import AppKit
import ClashNodeSelectorCore

struct NodeDetailSheet: View {
    let node: NodeResult
    let profile: ScenarioProfile
    let currentNodeName: String
    let isBusy: Bool
    let onTestSingle: () -> Void
    let onSwitch: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var breakdown: ScenarioScoreBreakdown? {
        node.scoreBreakdown(for: profile)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            Divider()

            if let bd = breakdown {
                scoreBreakdownSection(bd)
            }

            metricsGrid

            if !node.serviceProbes.isEmpty {
                serviceMatrixSection
            }

            if !node.throughputSparkline.isEmpty {
                sparklineSection
            }

            if let route = node.routeDescription {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已验证真实出站路由链\(node.routeRule.map { $0.isEmpty ? "" : "（命中规则：\($0)）" } ?? "")")
                        .font(.system(size: 11, weight: .semibold))
                    Text(route)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if let gateReason = breakdown?.gateReason, breakdown?.gateMultiplier ?? 1 < 1 {
                messageBox(title: "场景短板门控触发", text: gateReason, color: .orange)
            } else if let warning = node.warningMessage {
                messageBox(title: "注意事项", text: warning, color: .orange)
            }

            if let error = node.errorMessage {
                messageBox(title: "错误详情", text: error, color: .red)
            }

            Spacer(minLength: 0)

            footerButtons
        }
        .padding(20)
        .frame(width: 600, height: 560)
    }

    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(node.name)
                        .font(.system(size: 17, weight: .semibold))
                        .textSelection(.enabled)
                    Text(node.type)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                    Text("倍率 \(node.metadata.formattedMultiplierText)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(node.metadata.isHighMultiplier ? .orange : (node.metadata.isLowMultiplier ? .green : .secondary))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background((node.metadata.isHighMultiplier ? Color.orange : Color.secondary).opacity(0.12), in: Capsule())
                    if node.name == currentNodeName {
                        Text("当前节点")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                }
                HStack(spacing: 12) {
                    if let testedAt = node.lastTestedAt {
                        Text("最近测试：\(testedAt.formatted(date: .abbreviated, time: .standard))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    if node.recentScores.count >= 2 {
                        let trend = node.recentScores.map(String.init).joined(separator: " → ")
                        Text("近期评分轨迹：\(trend)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button("关闭") { dismiss() }
        }
    }

    private func scoreBreakdownSection(_ bd: ScenarioScoreBreakdown) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 2) {
                Text("\(bd.totalScore)")
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(bd.totalScore >= 78 ? .green : (bd.totalScore >= 55 ? Color.accentColor : .orange))
                Text(profile.shortTitle)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 58, height: 50)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                subScorePill("单流", bd.singleScore)
                subScorePill("并发", bd.parallelScore)
                subScorePill("延迟", bd.latencyScore)
                subScorePill("抗抖动", bd.jitterScore)
                subScorePill("抗膨胀", bd.bloatScore)
                subScorePill("服务可达", bd.reachabilityScore)
            }
        }
    }

    private func subScorePill(_ label: String, _ val: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(val)")
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var metricsGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
            GridRow {
                detailItem("空载延迟", value: latencyText)
                detailItem("延迟抖动 / 丢包", value: jitterAndLossText)
                detailItem("满载延迟 / 增量", value: loadedAndBloatText)
            }
            GridRow {
                detailItem("单连接稳态", value: (node.singleMedianSpeed ?? node.pilotSpeed).map { String(format: "%.2f MB/s", $0) } ?? "—")
                detailItem("4 路并发吞吐", value: node.parallelSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—")
                detailItem("首包响应 (TTFB)", value: node.ttfbMs.map { String(format: "%.0f ms", $0) } ?? "—")
            }
            GridRow {
                detailItem("物理下载流量", value: node.bytesDownloaded > 0 ? String(format: "%.1f MB", node.bytesDownloaded / 1_000_000) : "—")
                detailItem("折算订阅计费流量", value: node.billedBytesDownloaded > 0 ? String(format: "%.1f MB", node.billedBytesDownloaded / 1_000_000) : "—")
                detailItem("漏斗到达阶段", value: stageLabel)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var serviceMatrixSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Stage 0 零切流目标服务连通性")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(ServiceProbeID.allCases) { probe in
                    if let passed = node.serviceProbes[probe] {
                        let msText = node.serviceProbeDelays[probe].map { String(format: " %.0fms", $0) } ?? ""
                        Text("\(probe.rawValue) \(passed ? "✓\(msText)" : "✕")")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(passed ? Color.green : Color.red)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background((passed ? Color.green : Color.red).opacity(0.11), in: Capsule())
                    }
                }
            }
        }
    }

    private var sparklineSection: some View {
        let maxRate = max(node.throughputSparkline.max() ?? 1.0, 1.0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("单流吞吐爬升与稳态曲线（峰值 \(String(format: "%.1f MB/s", maxRate))）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(node.throughputSparkline.enumerated()), id: \.offset) { idx, rate in
                    let heightRatio = max(0.10, rate / maxRate)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(idx < 3 ? Color.secondary.opacity(0.35) : Color.accentColor.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .frame(height: CGFloat(36.0 * heightRatio))
                        .help(String(format: "%.2f MB/s", rate))
                }
            }
            .frame(height: 38, alignment: .bottom)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private var footerButtons: some View {
        HStack {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.name, forType: .string)
            } label: {
                Label("复制节点名", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)

            Spacer()

            Button {
                dismiss()
                onTestSingle()
            } label: {
                Label("单独测速", systemImage: "speedometer")
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)

            Button {
                dismiss()
                onSwitch()
            } label: {
                Label("立即切换到此节点", systemImage: "arrow.left.arrow.right")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy || node.name == currentNodeName)
        }
    }

    private var latencyText: String {
        if let delay = node.delayMs {
            return String(format: "%.0f ms", delay)
        }
        return node.isTimedOut ? "超时" : "待检测"
    }

    private var jitterAndLossText: String {
        let j = node.jitterMs.map { String(format: "%.1f ms", $0) } ?? "—"
        if node.probeLossRate > 0 {
            return "\(j) (丢包 \(Int((node.probeLossRate * 100).rounded()))%)"
        }
        return j
    }

    private var loadedAndBloatText: String {
        guard let loaded = node.loadedDelayMs else { return "—" }
        if let delta = node.bufferbloatDeltaMs {
            return String(format: "%.0f ms (+%.0f)", loaded, delta)
        }
        return String(format: "%.0f ms", loaded)
    }

    private var stageLabel: String {
        if node.skippedDownloadDueToMultiplier { return "高倍率保护跳过下载" }
        switch node.funnelStageReached {
        case 2: return "Stage 2 决赛圈完整压测"
        case 1: return "Stage 1 极速摸底与路由验真"
        default: return node.isAvailable ? "Stage 0 零切流连通探测" : "未完成"
        }
    }

    private func detailItem(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func messageBox(title: String, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11))
                .textSelection(.enabled)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
