import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ClashNodeSelectorCore

@MainActor
private final class ContentViewUIState: ObservableObject {
    @Published var showSettings = false
    @Published var showOptionsPopover = false
    @Published var selectedNodeForDetail: NodeResult?
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @StateObject private var uiState = ContentViewUIState()

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.55)

            VStack(spacing: 12) {
                if let undo = model.undoSwitchState {
                    undoSwitchBanner(undo)
                }
                if let warning = model.directRuleWarning {
                    warningBanner(warning)
                }

                summaryStrip
                nodeListSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            if !model.isConnected && !model.isLoading {
                await model.refresh()
            }
        }
        .sheet(isPresented: $uiState.showSettings) {
            SettingsView(model: model)
        }
        .sheet(item: $uiState.selectedNodeForDetail) { detailNode in
            let latest = model.nodes.first(where: { $0.id == detailNode.id }) ?? detailNode
            NodeDetailSheet(
                node: latest,
                profile: model.scenarioProfile,
                currentNodeName: model.currentNodeName,
                isBusy: model.isLoading || model.isTesting,
                onTestSingle: { model.triggerSingleNodeTest(latest.name) },
                onSwitch: { model.switchNodeInstant(latest.name) }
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

    // MARK: - 1. Single-Row Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                    .help(model.isConnected ? "已连接 Mihomo \(model.coreVersion) (\(model.coreMode.uppercased()))" : "未连接 Mihomo")

                if !model.groups.isEmpty {
                    Picker("分组", selection: Binding(
                        get: { model.activeGroupName },
                        set: { model.selectGroup($0) }
                    )) {
                        ForEach(model.groups) { group in
                            let tag = group.isDedicatedSubGroup ? " · 分流" : ""
                            Text("\(group.name) (\(group.leafCount))\(tag)").tag(group.name)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 165)
                    .disabled(model.isLoading || model.isTesting)
                } else {
                    Text("Clash 测速助手")
                        .font(.system(size: 13, weight: .semibold))
                }
            }

            Picker("场景", selection: Binding(
                get: { model.scenarioProfile },
                set: { newProfile in
                    model.scenarioProfile = newProfile
                    if model.sortMode != .scenarioScore {
                        model.sortMode = .scenarioScore
                    }
                }
            )) {
                ForEach(ScenarioProfile.allCases) { profile in
                    Text(profile.shortTitle).tag(profile)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
            .help("切换评估场景：流媒体重下载带宽、AI 办公重服务解锁、低延迟重抖动与抗膨胀")

            Spacer(minLength: 8)

            if model.isTesting || model.isLoading {
                Button(role: .destructive) {
                    model.requestStop()
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    model.triggerSmartTest()
                } label: {
                    Label("开始测速", systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.isConnected || model.nodes.isEmpty)
                .help("执行延迟筛选、解锁探测与真实下载测速")
            }

            Button {
                uiState.showOptionsPopover.toggle()
            } label: {
                Label("选项", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .popover(isPresented: $uiState.showOptionsPopover, arrowEdge: .bottom) {
                optionsPopoverContent
            }

            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(model.isLoading || model.isTesting)
            .help("刷新节点列表")

            Button {
                uiState.showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.bordered)
            .disabled(model.isTesting)
            .help("设置")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Options Popover

    private var optionsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("测速选项")
                .font(.system(size: 13, weight: .semibold))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("测试范围")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $model.testScope) {
                        ForEach(TestScope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(model.isTesting)
                }

                if model.testScope != .allAvailable {
                    GridRow {
                        Text("候选数量")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $model.candidateLimit) {
                            Text("前 5 个").tag(5)
                            Text("前 8 个").tag(8)
                            Text("前 12 个").tag(12)
                            Text("前 20 个").tag(20)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .disabled(model.isTesting)
                    }
                }

                GridRow {
                    Text("下载源")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { model.settings.speedPreset == .appleCDN ? SpeedTargetPreset.appleCDN : SpeedTargetPreset.cloudflare },
                        set: { model.settings.speedPreset = $0 }
                    )) {
                        Text("Cloudflare").tag(SpeedTargetPreset.cloudflare)
                        Text("Apple CDN").tag(SpeedTargetPreset.appleCDN)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(model.isTesting)
                }
            }

            Toggle("包含当前节点作为对比基准", isOn: $model.includeCurrentNodeBaseline)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .disabled(model.isTesting || model.testScope == .allAvailable)

            Text("预计物理下载最多约 \(model.estimatedMaxTrafficMB) MB（折算倍率约 \(model.estimatedBilledTrafficMB) MB，\(model.previewCandidateCount) 个候选）\(model.protectedHighMultiplierCount > 0 ? "；已保护跳过 \(model.protectedHighMultiplierCount) 个高倍率节点" : "")。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 8) {
                Button {
                    uiState.showOptionsPopover = false
                    model.startLatencyOnlyTask()
                } label: {
                    Label("仅测延迟与解锁", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isLoading || model.isTesting || !model.isConnected || model.nodes.isEmpty)

                Spacer()

                Menu {
                    Button("复制 Markdown 报告") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.exportMarkdownReport(), forType: .string)
                        model.statusText = "已复制 Markdown 测速报告到剪贴板"
                        uiState.showOptionsPopover = false
                    }
                    Button("导出 CSV 文件…") {
                        uiState.showOptionsPopover = false
                        saveCSVReport()
                    }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.nodes.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    // MARK: - Banners

    private func undoSwitchBanner(_ undo: UndoSwitchState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("已切换至 **\(undo.activeNode)**（原节点：\(undo.previousNode)）")
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("撤销") {
                model.undoLastSwitch()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                model.dismissUndoBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.25))
        }
    }

    private func warningBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 11, weight: .medium))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.3))
        }
    }

    // MARK: - 2. Current vs Recommended Summary Strip

    private var summaryStrip: some View {
        Group {
            if model.isTesting || model.isLoading {
                testingProgressStrip
            } else {
                idleComparisonStrip
            }
        }
        .padding(13)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        }
    }

    private var testingProgressStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.statusText)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if let live = model.liveSpeedMBps {
                    Text(String(format: "%.1f MB/s", live))
                        .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
            }
            if model.isTesting {
                ProgressView(value: model.progress)
                    .progressViewStyle(.linear)
                    .tint(Color.accentColor)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(Color.accentColor)
            }
        }
    }

    private var idleComparisonStrip: some View {
        HStack(spacing: 14) {
            // Left: Current Active Node
            let currentNode = model.nodes.first(where: { $0.name == model.currentNodeName })
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("当前节点")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let group = model.activeGroup, group.isDedicatedSubGroup {
                        Text("分流组")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if !model.currentNodeName.isEmpty {
                        Button("测当前") {
                            model.triggerSingleNodeTest(model.currentNodeName)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(!model.isConnected || model.isTesting || model.isLoading)
                        .help("仅对当前正在使用的节点测真实下载速度与解锁")
                    }
                }

                Text(model.currentNodeName.isEmpty ? "未连接节点" : model.currentNodeName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    if let speed = currentNode?.medianSpeed {
                        Text(String(format: "%.1f MB/s", speed))
                            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("未测下载")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Text("·")
                        .foregroundStyle(.tertiary)
                    if let delay = currentNode?.delayMs {
                        Text(String(format: "%.0f ms", delay))
                            .font(.system(size: 11, design: .rounded).monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(currentNode?.isTimedOut == true ? "超时" : "延迟 —")
                            .font(.system(size: 11))
                            .foregroundStyle(currentNode?.isTimedOut == true ? Color.orange : Color.secondary)
                    }
                    if let currentNode, !currentNode.serviceProbes.isEmpty {
                        ServiceBadgesRow(node: currentNode, profile: model.scenarioProfile)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()
                .frame(height: 46)

            // Right: Recommended Best Node
            if let best = model.bestNode, let score = best.score(for: model.scenarioProfile) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("「\(model.scenarioProfile.shortTitle)」推荐")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("\(score)分")
                                .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.13), in: Capsule())
                            if let delta = baselineComparisonText(best: best) {
                                Text(delta)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.green)
                                    .lineLimit(1)
                            }
                        }

                        Text(best.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: 8) {
                            if let speed = best.medianSpeed {
                                Text(String(format: "%.1f MB/s", speed))
                                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.green)
                            } else {
                                Text("仅测延迟")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(best.delayMs.map { String(format: "%.0f ms", $0) } ?? "—")
                                .font(.system(size: 11, design: .rounded).monospacedDigit())
                                .foregroundStyle(.secondary)
                            if !best.serviceProbes.isEmpty {
                                ServiceBadgesRow(node: best, profile: model.scenarioProfile)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if best.name == model.currentNodeName {
                        Text("已是最优")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    } else {
                        Button("一键切换") {
                            model.switchNodeInstant(best.name)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(model.isTesting)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("尚未测出推荐节点")
                            .font(.system(size: 12, weight: .semibold))
                        Text("点击右上角「开始测速」测下载速度与解锁，或先快速筛一遍延迟。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Button("先测延迟") {
                        model.startLatencyOnlyTask()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!model.isConnected || model.nodes.isEmpty)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func baselineComparisonText(best: NodeResult) -> String? {
        if best.name == model.currentNodeName {
            return "当前即最优"
        }
        guard let baseline = model.currentBaselineNode else { return nil }
        if let bestSpeed = best.medianSpeed, let baseSpeed = baseline.medianSpeed, bestSpeed - baseSpeed > 0.2, baseSpeed > 0 {
            return String(format: "快 %.1fx", bestSpeed / baseSpeed)
        }
        if let bs = best.score(for: model.scenarioProfile),
           let cs = baseline.score(for: model.scenarioProfile),
           bs > cs {
            return "+\(bs - cs) 分"
        }
        return nil
    }

    // MARK: - 3. High-Signal 5-Column Node List

    private var nodeListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("节点列表")
                    .font(.system(size: 14, weight: .semibold))

                Text(model.latencyTested ? "\(model.availableCount)/\(model.nodes.count) 可用" : "\(model.nodes.count) 个节点")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                if model.protectedHighMultiplierCount > 0 {
                    Text("高倍保护 \(model.protectedHighMultiplierCount)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                        .help("批量测速自动跳过 \(model.settings.multiplierThreshold.rawValue) 节点下载，点击行右侧测速图标可单独轻测")
                }

                Spacer()

                Picker("排序", selection: $model.sortMode) {
                    Text("评分").tag(SortMode.scenarioScore)
                    Text("速度").tag(SortMode.speed)
                    Text("延迟").tag(SortMode.latency)
                    Text("稳定").tag(SortMode.stability)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 196)

                TextField("搜索节点 / 地区", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 155)
            }

            // 5-column table header
            HStack(spacing: 10) {
                Text("节点").frame(maxWidth: .infinity, alignment: .leading)
                Text("评分 / 解锁").frame(width: 122, alignment: .leading)
                Text("下载速度").frame(width: 92, alignment: .trailing)
                Text("延迟").frame(width: 78, alignment: .trailing)
                Text("操作").frame(width: 92, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)

            Divider().opacity(0.5)

            if model.filteredNodes.isEmpty {
                ContentUnavailableView(
                    model.nodes.isEmpty ? "当前分组没有可测速节点" : "没有匹配的节点",
                    systemImage: "network.slash",
                    description: Text(model.nodes.isEmpty ? "请确认 Clash Verge 已运行，或在左上角切换包含具体节点的分组。" : "试试其他关键词或地区代码（如 HK、JP、SG、US）。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.filteredNodes.enumerated()), id: \.element.id) { index, node in
                            CompactNodeRow(
                                rank: index + 1,
                                node: node,
                                profile: model.scenarioProfile,
                                currentNode: model.currentNodeName,
                                isBusy: model.isLoading || model.isTesting,
                                onInspect: { uiState.selectedNodeForDetail = node },
                                onTestSingle: { model.triggerSingleNodeTest(node.name) },
                                onSwitch: { model.switchNodeInstant(node.name) }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(model.statusText)
                .lineLimit(1)
                .truncationMode(.tail)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Text("点击任意节点查看详情与速度曲线 · 测速源：\(model.settings.speedPreset.rawValue) · v\(appVersion)")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.0"
    }

    private func saveCSVReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "clash-node-advisor-\(Int(Date().timeIntervalSince1970)).csv"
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

struct ServiceBadgesRow: View {
    let node: NodeResult
    let profile: ScenarioProfile

    var body: some View {
        let items = ServiceProbeID.weightedProbes(for: profile).map(\.probe)
        HStack(spacing: 3) {
            ForEach(items) { probe in
                if let passed = node.serviceProbes[probe] {
                    Text(probe.shortBadge)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(passed ? Color.green : Color.red)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(
                            (passed ? Color.green : Color.red).opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .help("\(probe.rawValue): \(passed ? "可达" : "受限或超时")")
                }
            }
        }
    }
}

private struct CompactNodeRow: View {
    let rank: Int
    let node: NodeResult
    let profile: ScenarioProfile
    let currentNode: String
    let isBusy: Bool
    let onInspect: () -> Void
    let onTestSingle: () -> Void
    let onSwitch: () -> Void

    private var scoreBreakdown: ScenarioScoreBreakdown? {
        node.scoreBreakdown(for: profile)
    }

    private var scoreColor: Color {
        guard let score = scoreBreakdown?.totalScore else { return .secondary }
        if score >= 78 { return .green }
        if score >= 55 { return .accentColor }
        return .orange
    }

    private var primarySpeedText: String {
        if let speed = node.medianSpeed {
            return String(format: "%.1f MB/s", speed)
        }
        return "—"
    }

    private var speedSubLabel: String? {
        if node.skippedDownloadDueToMultiplier {
            return "高倍跳过"
        }
        if node.routeVerified == false {
            return "路由异常"
        }
        if node.parallelSpeed != nil {
            return "4路并发"
        }
        if node.singleMedianSpeed != nil || node.pilotSpeed != nil {
            return "单流稳态"
        }
        return nil
    }

    private var primaryLatencyText: String {
        if let delay = node.delayMs {
            return String(format: "%.0f ms", delay)
        }
        return node.isTimedOut ? "超时" : "—"
    }

    private var latencySubLabel: String? {
        if let bloat = node.bufferbloatDeltaMs {
            return String(format: "满载+%.0f", bloat)
        }
        if let jitter = node.jitterMs {
            return String(format: "±%.0f ms", jitter)
        }
        return nil
    }

    private var hasIssue: Bool {
        node.routeVerified == false || node.errorMessage != nil || node.warningMessage != nil || scoreBreakdown?.gateReason != nil
    }

    var body: some View {
        HStack(spacing: 10) {
            // 1. Node Name + Rank + Important Tags
            HStack(spacing: 7) {
                Text(String(format: "%02d", rank))
                    .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(rank <= 3 ? Color.accentColor : Color.secondary)
                    .frame(width: 20, alignment: .leading)

                Text(node.name)
                    .font(.system(size: 12, weight: node.name == currentNode ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if node.name == currentNode {
                    Text("当前")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }

                if node.metadata.isHighMultiplier || node.metadata.isLowMultiplier,
                   let badge = node.metadata.badgeLabel {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(node.metadata.isLowMultiplier ? Color.green : Color.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (node.metadata.isLowMultiplier ? Color.green : Color.orange).opacity(0.12),
                            in: Capsule()
                        )
                }

                if hasIssue {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .help([scoreBreakdown?.gateReason, node.errorMessage, node.warningMessage].compactMap { $0 }.joined(separator: "\n"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 2. Score & Service Unlock
            HStack(spacing: 6) {
                if let bd = scoreBreakdown {
                    Text("\(bd.totalScore)\(bd.isStage0Estimate ? "*" : "")")
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(scoreColor)
                        .frame(minWidth: 32)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(scoreColor.opacity(0.13), in: Capsule())
                        .help(bd.isStage0Estimate ? "仅基于延迟与解锁的预估分（尚未跑下载）" : "综合实测评分")
                } else {
                    Text("—")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .frame(width: 32, alignment: .center)
                }

                ServiceBadgesRow(node: node, profile: profile)
            }
            .frame(width: 122, alignment: .leading)

            // 3. Download Speed
            VStack(alignment: .trailing, spacing: 1) {
                Text(primarySpeedText)
                    .font(.system(size: 12, weight: node.medianSpeed != nil ? .semibold : .regular, design: .rounded).monospacedDigit())
                    .foregroundStyle(node.medianSpeed != nil ? Color.primary : Color.secondary)
                if let sub = speedSubLabel {
                    Text(sub)
                        .font(.system(size: 9))
                        .foregroundStyle(node.routeVerified == false || node.skippedDownloadDueToMultiplier ? Color.orange : Color.secondary)
                }
            }
            .frame(width: 92, alignment: .trailing)

            // 4. Latency & Jitter/Bloat
            VStack(alignment: .trailing, spacing: 1) {
                Text(primaryLatencyText)
                    .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(node.isTimedOut ? Color.orange : (node.isAvailable ? Color.primary : Color.secondary))
                if let sub = latencySubLabel {
                    Text(sub)
                        .font(.system(size: 9, design: .rounded).monospacedDigit())
                        .foregroundStyle((node.bufferbloatDeltaMs ?? 0) >= 150 ? Color.orange : Color.secondary)
                }
            }
            .frame(width: 78, alignment: .trailing)

            // 5. Actions (Single-test icon + Switch)
            HStack(spacing: 6) {
                Button {
                    onTestSingle()
                } label: {
                    Image(systemName: "speedometer")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(isBusy)
                .help("单独测速此节点")

                if node.name == currentNode {
                    Text("使用中")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .center)
                } else {
                    Button("切换", action: onSwitch)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .frame(width: 52)
                        .disabled(isBusy || node.isTimedOut)
                }
            }
            .frame(width: 92, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            onInspect()
        }
        .contextMenu {
            Button("查看评分拆解与速度曲线") { onInspect() }
            Button("单独测速此节点") { onTestSingle() }
                .disabled(isBusy)
            if node.name != currentNode {
                Button("立即切换到此节点") { onSwitch() }
                    .disabled(isBusy || node.isTimedOut)
            }
            Divider()
            Button("复制节点名称") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.name, forType: .string)
            }
        }
        .background(
            node.name == currentNode ? Color.accentColor.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}
