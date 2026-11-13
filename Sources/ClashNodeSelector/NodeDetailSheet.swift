import SwiftUI
import AppKit
import ClashNodeSelectorCore

struct NodeDetailSheet: View {
    let node: NodeResult
    let currentNodeName: String
    let isBusy: Bool
    let onTestSingle: () -> Void
    let onSwitch: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                        if node.name == currentNodeName {
                            Text("当前节点")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }
                    if let testedAt = node.lastTestedAt {
                        Text("最近测试：\(testedAt.formatted(date: .abbreviated, time: .standard))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("关闭") { dismiss() }
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    detailItem("延迟（中位数）", value: latencyText)
                    detailItem("延迟抖动", value: node.jitterMs.map { String(format: "%.1f ms", $0) } ?? "—")
                    detailItem("满载延迟", value: node.loadedDelayMs.map { String(format: "%.0f ms", $0) } ?? "—")
                }
                GridRow {
                    detailItem("单连接（中位数）", value: node.singleMedianSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—")
                    detailItem("4 路并发", value: node.parallelSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—")
                    detailItem("速度波动", value: node.spreadPercent.map { String(format: "%.1f%%", $0) } ?? "—")
                }
                GridRow {
                    detailItem("预热参考", value: node.pilotSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—")
                    detailItem("自适应分块上限", value: node.adaptiveBytes.map { "\($0 / 1_000_000) MB" } ?? "—")
                    detailItem("本节点总流量", value: node.bytesDownloaded > 0 ? String(format: "%.1f MB", node.bytesDownloaded / 1_000_000) : "—")
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

            if !node.latencySamples.isEmpty || !node.speedSamples.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if !node.latencySamples.isEmpty {
                        let samples = node.latencySamples.map { String(format: "%.0f ms", $0) }.joined(separator: " / ")
                        Text("延迟采样：\(samples)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    if !node.speedSamples.isEmpty {
                        let speeds = node.speedSamples.map { String(format: "%.2f MB/s", $0) }.joined(separator: " / ")
                        Text("单连接各轮：\(speeds)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let route = node.routeDescription {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已验证路由链\(node.routeRule.map { $0.isEmpty ? "" : "（规则：\($0)）" } ?? "")")
                        .font(.system(size: 11, weight: .semibold))
                    Text(route)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if let warning = node.warningMessage {
                messageBox(title: "注意事项", text: warning, color: .orange)
            }

            if let error = node.errorMessage {
                messageBox(title: "错误详情", text: error, color: .red)
            }

            Spacer()

            HStack {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(node.name, forType: .string)
                } label: {
                    Label("复制节点名称", systemImage: "doc.on.doc")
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
                    Label("切换到此节点", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy || node.name == currentNodeName)
            }
        }
        .padding(20)
        .frame(width: 560, height: 470)
    }

    private var latencyText: String {
        if let delay = node.delayMs {
            return String(format: "%.0f ms", delay)
        }
        return node.isTimedOut ? "超时" : "待检测"
    }

    private func detailItem(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func messageBox(title: String, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11))
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
