import SwiftUI
import AppKit

struct ContentView: View {
    @StateObject private var model = AppModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    overview
                    testControls
                    bestNodePanel
                    nodeList
                }
                .padding(22)
            }

            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 1160, minHeight: 800)
        .task { await model.refresh() }
        .confirmationDialog(
            model.confirmationTitle,
            isPresented: $model.showConfirmation,
            titleVisibility: .visible
        ) {
            Button(model.confirmationButtonTitle) {
                model.confirmAction()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.confirmationMessage)
        }
        .alert("操作未完成", isPresented: $model.showError) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(model.errorMessage)
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.regularMaterial)
                    .frame(width: 42, height: 42)
                Image(systemName: "speedometer")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Clash 节点测速")
                    .font(.system(size: 20, weight: .semibold))
                Text("真实下载速度 · 路由验证 · 稳定性")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 7) {
                Circle()
                    .fill(model.isConnected ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(model.isConnected ? "Mihomo \(model.coreVersion)" : "未连接")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.quaternary, in: Capsule())

            Button {
                Task { await model.refresh() }
            } label: {
                Label("刷新节点", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(model.isLoading || model.isTesting)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 15)
    }

    private var overview: some View {
        HStack(spacing: 12) {
            MetricCard(
                title: "订阅节点",
                value: "\(model.nodes.count)",
                subtitle: "出站组 \(model.activeGroupName.isEmpty ? "—" : model.activeGroupName)",
                symbol: "point.3.connected.trianglepath.dotted"
            )
            MetricCard(
                title: "可用节点",
                value: model.latencyTested ? "\(model.availableCount)" : "—",
                subtitle: model.latencyTested ? "延迟探测成功" : "尚未执行延迟检测",
                symbol: "checkmark.shield"
            )
            MetricCard(
                title: "最佳下载速度",
                value: model.bestNode?.medianSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—",
                subtitle: model.bestNode?.name ?? "完成实际下载测速后显示",
                symbol: "arrow.down.circle"
            )
            MetricCard(
                title: "节点延迟中位数",
                value: model.medianLatency.map { String(format: "%.0f ms", $0) } ?? "—",
                subtitle: "仅反映响应时间",
                symbol: "timer"
            )
        }
    }

    private var testControls: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("智能测速")
                        .font(.system(size: 15, weight: .semibold))
                    Text("先筛选可用节点，再通过真实文件下载测量吞吐量")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Label("测速路由组：\(model.activeGroupName.isEmpty ? "读取中" : model.activeGroupName)", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.quaternary, in: Capsule())
            }

            HStack(spacing: 12) {
                Picker("速度复测数量", selection: $model.candidateLimit) {
                    Text("前 5 个").tag(5)
                    Text("前 8 个").tag(8)
                    Text("前 12 个").tag(12)
                }
                .pickerStyle(.menu)
                .frame(width: 145)

                Button {
                    Task { await model.runLatencyOnly() }
                } label: {
                    Label("仅测延迟", systemImage: "waveform.path")
                }
                .buttonStyle(.bordered)
                .disabled(model.isLoading || model.isTesting || !model.isConnected)

                Button {
                    model.askForSmartTest()
                } label: {
                    Label("开始智能测速", systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isLoading || model.isTesting || !model.isConnected)

                if model.isTesting {
                    Button(role: .destructive) {
                        model.requestStop()
                    } label: {
                        Label("停止测速", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Text("1MB 预热 · 自适应单连接 ×2 · 4 路并发")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            if model.isTesting {
                ProgressView(value: model.progress)
                    .progressViewStyle(.linear)
                    .tint(Color.accentColor)
            }

            Text("说明：先验证下载请求确实经过候选节点，再测自适应单连接与 4 路并发速度。每个节点完成后自动恢复原节点；本轮最多约 \(model.estimatedMaxTrafficMB) MB，实际流量通常更少。UDP 丢包和上传速度暂未纳入本轮。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(17)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        }
    }

    @ViewBuilder
    private var bestNodePanel: some View {
        if let best = model.bestNode, let speed = best.medianSpeed {
            HStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.green.opacity(0.12))
                        .frame(width: 48, height: 48)
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.green)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("本轮速度最佳")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(best.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("延迟 \(best.delayMs.map { String(format: "%.0f ms", $0) } ?? "—") · 抖动 \(best.jitterMs.map { String(format: "%.1f ms", $0) } ?? "—") · \(best.stabilityLabel)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.2f", speed))
                        .font(.system(size: 27, weight: .bold, design: .rounded).monospacedDigit())
                    Text(best.parallelSpeed != nil ? "MB/s · 4 路并发" : "MB/s · 单连接")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let single = best.singleMedianSpeed {
                        Text("单连接 \(String(format: "%.2f", single)) MB/s")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    model.askToSwitch(best.name)
                } label: {
                    Label("切换为最佳节点", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(best.name == model.currentNodeName || model.isTesting)
            }
            .padding(17)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.2))
            }
        } else {
            HStack(spacing: 14) {
                Image(systemName: "speedometer")
                    .font(.system(size: 23))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 46, height: 46)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("还没有真实速度数据")
                        .font(.system(size: 14, weight: .semibold))
                    Text("延迟低不代表下载快。点击「开始智能测速」，用实际下载速度比较候选节点。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(17)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var nodeList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("节点排名")
                        .font(.system(size: 15, weight: .semibold))
                    Text("默认按实测下载速度排序；未测速节点不会被误判为慢节点")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("排序", selection: $model.sortMode) {
                    ForEach(SortMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 230)

                TextField("搜索节点", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
            }

            HStack(spacing: 10) {
                Text("排名").frame(width: 38, alignment: .leading)
                Text("节点名称").frame(maxWidth: .infinity, alignment: .leading)
                Text("延迟").frame(width: 72, alignment: .trailing)
                Text("抖动").frame(width: 70, alignment: .trailing)
                Text("单连接").frame(width: 100, alignment: .trailing)
                Text("4 路并发").frame(width: 105, alignment: .trailing)
                Text("波动").frame(width: 75, alignment: .trailing)
                Text("状态").frame(width: 88, alignment: .center)
                Text("").frame(width: 70)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            if model.filteredNodes.isEmpty {
                ContentUnavailableView(
                    model.nodes.isEmpty ? "没有读取到节点" : "没有匹配的节点",
                    systemImage: "network.slash",
                    description: Text(model.nodes.isEmpty ? "检查 Clash Verge 是否正在运行，然后点击刷新节点。" : "试试其他搜索关键词。")
                )
                .frame(height: 190)
            } else {
                LazyVStack(spacing: 3) {
                    ForEach(Array(model.filteredNodes.enumerated()), id: \.element.id) { index, node in
                        NodeRow(
                            rank: index + 1,
                            node: node,
                            currentNode: model.currentNodeName,
                            onSwitch: { model.askToSwitch(node.name) }
                        )
                    }
                }
            }
        }
        .padding(17)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: model.isConnected ? "checkmark.circle.fill" : "info.circle")
                .foregroundStyle(model.isConnected ? Color.green : Color.secondary)
            Text(model.statusText)
                .lineLimit(1)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Text("本地测速 · 不读取或上传订阅凭据")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 11)
        .background(.bar)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
            }
            Text(value)
                .font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05))
        }
    }
}

private struct NodeRow: View {
    let rank: Int
    let node: NodeResult
    let currentNode: String
    let onSwitch: () -> Void

    private var latencyText: String {
        guard let delay = node.delayMs else { return "—" }
        guard delay > 0 else { return "超时" }
        return String(format: "%.0f ms", delay)
    }

    private var jitterText: String {
        guard let jitter = node.jitterMs else { return "—" }
        return String(format: "%.1f ms", jitter)
    }

    private var singleSpeedText: String {
        guard let speed = node.singleMedianSpeed else { return "—" }
        return String(format: "%.2f MB/s", speed)
    }

    private var parallelSpeedText: String {
        guard let speed = node.parallelSpeed else { return "—" }
        return String(format: "%.2f MB/s", speed)
    }

    private var variationText: String {
        guard let spread = node.spreadPercent else { return "—" }
        return String(format: "%.0f%%", spread)
    }

    private var statusText: String {
        if node.routeVerified == false { return "路由未通过" }
        if node.errorMessage != nil { return "测速失败" }
        if node.parallelSpeed != nil { return node.stabilityLabel }
        if node.singleMedianSpeed != nil { return "单连接完成" }
        if node.routeVerified == true { return "路由已验证" }
        if node.delayMs == nil { return "待检测" }
        if node.isAvailable { return "待测速" }
        return "不可用"
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(String(format: "%02d", rank))
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(rank <= 3 ? Color.accentColor : Color.secondary)
                .frame(width: 38, alignment: .leading)

            HStack(spacing: 7) {
                Text(node.name)
                    .font(.system(size: 11, weight: node.name == currentNode ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if node.name == currentNode {
                    Text("当前")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.1), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(latencyText)
                .font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(node.isAvailable ? Color.primary : Color.secondary)
                .frame(width: 72, alignment: .trailing)

            Text(jitterText)
                .font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .trailing)

            Text(singleSpeedText)
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(node.singleMedianSpeed == nil ? Color.secondary : Color.primary)
                .frame(width: 100, alignment: .trailing)

            Text(parallelSpeedText)
                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(node.parallelSpeed == nil ? Color.secondary : Color.primary)
                .frame(width: 105, alignment: .trailing)

            Text(variationText)
                .font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 75, alignment: .trailing)

            Text(statusText)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(node.routeVerified == false || node.errorMessage != nil ? Color.orange : Color.secondary)
                .frame(width: 88, alignment: .center)
                .help([node.routeDescription, node.errorMessage, node.warningMessage].compactMap { $0 }.joined(separator: "\n"))

            if node.name == currentNode {
                Text("正在使用")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 70)
            } else {
                Button("切换", action: onSwitch)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 70)
                    .disabled(!node.isAvailable)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            node.name == currentNode ? Color.accentColor.opacity(0.07) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }
}
