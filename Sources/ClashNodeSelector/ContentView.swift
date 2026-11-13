import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ClashNodeSelectorCore

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showSettings = false
    @State private var selectedNodeForDetail: NodeResult?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let warning = model.directRuleWarning {
                        warningBanner(warning)
                    }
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
        .task { await model.refresh() }
        .sheet(isPresented: $showSettings) {
            SettingsView(model: model)
        }
        .sheet(item: $selectedNodeForDetail) { detailNode in
            let latest = model.nodes.first(where: { $0.id == detailNode.id }) ?? detailNode
            NodeDetailSheet(
                node: latest,
                currentNodeName: model.currentNodeName,
                isBusy: model.isLoading || model.isTesting,
                onTestSingle: { model.askForSingleNodeTest(latest.name) },
                onSwitch: { model.askToSwitch(latest.name) }
            )
        }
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
        HStack(spacing: 12) {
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
                Text("真实稳态吞吐 · 路由链验证 · 满载延迟")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if model.isConnected {
                Text(model.coreMode.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(model.coreMode == "direct" ? Color.orange : Color.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        (model.coreMode == "direct" ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.1)),
                        in: Capsule()
                    )
            }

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

            Menu {
                Button("复制 Markdown 报告") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.exportMarkdownReport(), forType: .string)
                    model.statusText = "已复制 Markdown 测速报告到剪贴板"
                }
                Button("导出 CSV 文件…") {
                    saveCSVReport()
                }
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.nodes.isEmpty)

            Button {
                showSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            .buttonStyle(.bordered)
            .disabled(model.isTesting)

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

    private func warningBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 12, weight: .medium))
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.3))
        }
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
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("智能测速")
                        .font(.system(size: 15, weight: .semibold))
                    Text("先验证真实出站路由，再以稳态时间窗对比单连接与 4 路并发吞吐量")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !model.groups.isEmpty {
                    Picker("测速出站组", selection: Binding(
                        get: { model.activeGroupName },
                        set: { model.selectGroup($0) }
                    )) {
                        ForEach(model.groups) { group in
                            Text("\(group.name) (\(group.leafCount))").tag(group.name)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 220)
                    .disabled(model.isLoading || model.isTesting)
                }
            }

            HStack(spacing: 12) {
                Picker("范围", selection: $model.testScope) {
                    ForEach(TestScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 150)
                .disabled(model.isTesting)

                if model.testScope != .allAvailable {
                    Picker("数量", selection: $model.candidateLimit) {
                        Text("前 5 个").tag(5)
                        Text("前 8 个").tag(8)
                        Text("前 12 个").tag(12)
                        Text("前 20 个").tag(20)
                    }
                    .pickerStyle(.menu)
                    .frame(width: 115)
                    .disabled(model.isTesting)
                }

                Toggle("含当前节点对比", isOn: $model.includeCurrentNodeBaseline)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .disabled(model.isTesting || model.testScope == .allAvailable)

                Spacer()

                Button {
                    model.startLatencyOnlyTask()
                } label: {
                    Label("仅测延迟", systemImage: "waveform.path")
                }
                .buttonStyle(.bordered)
                .disabled(model.isLoading || model.isTesting || !model.isConnected || model.nodes.isEmpty)

                Button {
                    model.askForSmartTest()
                } label: {
                    Label("开始智能测速", systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isLoading || model.isTesting || !model.isConnected || model.nodes.isEmpty)

                if model.isTesting || model.isLoading {
                    Button(role: .destructive) {
                        model.requestStop()
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                }
            }

            if model.isTesting {
                HStack(spacing: 12) {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(Color.accentColor)
                    if let live = model.liveSpeedMBps {
                        Text(String(format: "%.1f MB/s", live))
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 72, alignment: .trailing)
                    }
                }
            }

            HStack {
                Text("说明：剔除握手与预热后按稳态窗口计速；每节点后自动恢复原节点。本轮最多约 \(model.estimatedMaxTrafficMB) MB（预计 \(model.previewCandidateCount) 个候选）。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text("测速源：\(model.settings.speedPreset.rawValue)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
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
                    HStack(spacing: 8) {
                        Text("本轮速度最佳")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        if let comparison = baselineComparisonText(best: best, bestSpeed: speed) {
                            Text(comparison)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(best.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("延迟 \(best.delayMs.map { String(format: "%.0f ms", $0) } ?? "—") · 抖动 \(best.jitterMs.map { String(format: "%.1f ms", $0) } ?? "—") · 满载 \(best.loadedDelayMs.map { String(format: "%.0f ms", $0) } ?? "—") · \(best.stabilityLabel)")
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
                    Text("延迟低不代表下载快。点击「开始智能测速」，或点击任意节点行单独测速。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(17)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func baselineComparisonText(best: NodeResult, bestSpeed: Double) -> String? {
        guard let baseline = model.currentBaselineNode, let baseSpeed = baseline.medianSpeed else {
            return nil
        }
        if baseline.name == best.name {
            return "当前节点即本轮最快"
        }
        let diff = bestSpeed - baseSpeed
        guard diff > 0.05, baseSpeed > 0 else { return nil }
        let ratio = bestSpeed / baseSpeed
        return String(format: "比当前节点快 %.1fx (+%.1f MB/s)", ratio, diff)
    }

    private var nodeList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("节点排名")
                            .font(.system(size: 15, weight: .semibold))
                        if let testedAt = model.lastTestedAt {
                            Text("最近测速 \(testedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("点击任意行查看详细样本、路由链或错误信息；右键可单独测速")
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
                Text("协议").frame(width: 72, alignment: .center)
                Text("延迟").frame(width: 68, alignment: .trailing)
                Text("抖动").frame(width: 64, alignment: .trailing)
                Text("单连接").frame(width: 96, alignment: .trailing)
                Text("4 路并发").frame(width: 98, alignment: .trailing)
                Text("波动").frame(width: 58, alignment: .trailing)
                Text("状态").frame(width: 88, alignment: .center)
                Text("").frame(width: 72)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            if model.filteredNodes.isEmpty {
                ContentUnavailableView(
                    model.nodes.isEmpty ? "当前出站组没有直接可测速节点" : "没有匹配的节点",
                    systemImage: "network.slash",
                    description: Text(model.nodes.isEmpty ? "请检查 Clash Verge 是否运行，或在上方切换包含具体节点的出站组。" : "试试其他搜索关键词。")
                )
                .frame(height: 190)
            } else {
                LazyVStack(spacing: 3) {
                    ForEach(Array(model.filteredNodes.enumerated()), id: \.element.id) { index, node in
                        NodeRow(
                            rank: index + 1,
                            node: node,
                            currentNode: model.currentNodeName,
                            isBusy: model.isLoading || model.isTesting,
                            onInspect: { selectedNodeForDetail = node },
                            onTestSingle: { model.askForSingleNodeTest(node.name) },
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
            Text("v\(appVersion) · 本地测速 · 不读取或上传订阅凭据")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 11)
        .background(.bar)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0"
    }

    private func saveCSVReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "clash-node-speed-\(Int(Date().timeIntervalSince1970)).csv"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try model.exportCSVReport().write(to: url, atomically: true, encoding: .utf8)
                model.statusText = "已导出 CSV：\(url.lastPathComponent)"
            } catch {
                model.errorMessage = "保存文件失败：\(error.localizedDescription)"
                model.showError = true
            }
        }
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
    let isBusy: Bool
    let onInspect: () -> Void
    let onTestSingle: () -> Void
    let onSwitch: () -> Void

    private var latencyText: String {
        if let delay = node.delayMs {
            return String(format: "%.0f ms", delay)
        }
        return node.isTimedOut ? "超时" : "—"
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
        if node.isTimedOut { return "超时不可用" }
        if node.isAvailable { return "待测速" }
        return "待检测"
    }

    private var hasIssue: Bool {
        node.routeVerified == false || node.errorMessage != nil || node.warningMessage != nil || node.isTimedOut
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

            Text(node.type)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.6), in: Capsule())
                .frame(width: 72, alignment: .center)

            Text(latencyText)
                .font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(node.isTimedOut ? Color.orange : (node.isAvailable ? Color.primary : Color.secondary))
                .frame(width: 68, alignment: .trailing)

            Text(jitterText)
                .font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)

            Text(singleSpeedText)
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(node.singleMedianSpeed == nil ? Color.secondary : Color.primary)
                .frame(width: 96, alignment: .trailing)

            Text(parallelSpeedText)
                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(node.parallelSpeed == nil ? Color.secondary : Color.primary)
                .frame(width: 98, alignment: .trailing)

            Text(variationText)
                .font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)

            HStack(spacing: 4) {
                if node.warningMessage != nil && node.errorMessage == nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                Text(statusText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(hasIssue ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }
            .frame(width: 88, alignment: .center)
            .help([node.routeDescription, node.errorMessage, node.warningMessage].compactMap { $0 }.joined(separator: "\n"))

            if node.name == currentNode {
                Text("正在使用")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 72)
            } else {
                Button("切换", action: onSwitch)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 72)
                    .disabled(isBusy || node.isTimedOut)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            onInspect()
        }
        .contextMenu {
            Button("查看详情") { onInspect() }
            Button("单独测速此节点") { onTestSingle() }
                .disabled(isBusy)
            if node.name != currentNode {
                Button("切换到此节点") { onSwitch() }
                    .disabled(isBusy || node.isTimedOut)
            }
            Divider()
            Button("复制节点名称") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.name, forType: .string)
            }
        }
        .background(
            node.name == currentNode ? Color.accentColor.opacity(0.07) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }
}
