import Foundation
import SwiftUI

public enum ConfirmationAction: Equatable {
    case smartTest
    case singleNodeTest(String)
    case switchNode(String)
}

@MainActor
public final class AppModel: ObservableObject {
    @Published public var coreVersion = "未连接"
    @Published public var coreMode = "rule"
    @Published public var controllerDescription = ""
    @Published public var directRuleWarning: String?
    @Published public var isConnected = false
    @Published public var isLoading = false
    @Published public var isTesting = false
    @Published public var progress = 0.0
    @Published public var statusText = "正在连接 Clash Verge…"
    @Published public var liveSpeedMBps: Double?
    @Published public var groups: [ProxyGroup] = []
    @Published public var nodes: [NodeResult] = []
    @Published public var activeGroupName = ""
    @Published public var proxyAddress = ""
    @Published public var lastTestedAt: Date?

    @Published public var candidateLimit: Int = 5 {
        didSet { savePreferences() }
    }
    @Published public var testScope: TestScope = .topByLatency {
        didSet { savePreferences() }
    }
    @Published public var includeCurrentNodeBaseline: Bool = true {
        didSet { savePreferences() }
    }
    @Published public var sortMode: SortMode = .speed {
        didSet { savePreferences() }
    }
    @Published public var settings: ControllerSettings = ControllerSettings() {
        didSet { saveSettings() }
    }
    @Published public var searchText = ""
    @Published public var showConfirmation = false
    @Published public var confirmationAction: ConfirmationAction?
    @Published public var showError = false
    @Published public var errorMessage = ""

    private let client: MihomoControlling
    private let defaults: UserDefaults
    private var lastSnapshot: CoreSnapshot?
    private var stopRequested = false
    private var activeTask: Task<Void, Never>?
    private var pendingRestoration: (group: String, originalNode: String)?

    private enum Keys {
        static let candidateLimit = "cns.candidateLimit"
        static let testScope = "cns.testScope"
        static let includeBaseline = "cns.includeBaseline"
        static let sortMode = "cns.sortMode"
        static let activeGroupName = "cns.activeGroupName"
        static let settings = "cns.controllerSettings"
        static let cachedResultsPrefix = "cns.cachedResults."
    }

    public init(
        client: MihomoControlling = MihomoClient(),
        userDefaults: UserDefaults = .standard
    ) {
        self.client = client
        self.defaults = userDefaults
        loadPreferences()
    }

    public var activeGroup: ProxyGroup? {
        groups.first(where: { $0.name == activeGroupName })
    }

    public var currentNodeName: String {
        activeGroup?.current ?? ""
    }

    public var latencyTested: Bool {
        nodes.contains { $0.latencyStatus != .untested }
    }

    public var availableCount: Int {
        nodes.filter(\.isAvailable).count
    }

    public var testedSpeedCount: Int {
        nodes.filter { $0.singleMedianSpeed != nil && $0.routeVerified == true }.count
    }

    public var bestNode: NodeResult? {
        nodes
            .filter { $0.routeVerified == true && $0.medianSpeed != nil }
            .max { ($0.medianSpeed ?? 0) < ($1.medianSpeed ?? 0) }
    }

    public var currentBaselineNode: NodeResult? {
        guard !currentNodeName.isEmpty else { return nil }
        return nodes.first(where: { $0.name == currentNodeName && $0.routeVerified == true && $0.medianSpeed != nil })
    }

    public var medianLatency: Double? {
        let values = nodes.compactMap(\.delayMs).filter { $0 > 0 }.sorted()
        guard !values.isEmpty else { return nil }
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2
        }
        return values[middle]
    }

    public var previewCandidateCount: Int {
        let baseCount: Int
        switch testScope {
        case .topByLatency:
            baseCount = min(nodes.count, candidateLimit)
        case .filteredTop:
            let matching = nodes.filter {
                searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText)
            }
            baseCount = min(matching.count, candidateLimit)
        case .allAvailable:
            return nodes.count
        }
        if includeCurrentNodeBaseline, !currentNodeName.isEmpty, nodes.count > baseCount {
            return min(nodes.count, baseCount + 1)
        }
        return baseCount
    }

    public var estimatedMaxTrafficMB: Int {
        switch confirmationAction {
        case .singleNodeTest:
            return 114
        default:
            return previewCandidateCount * 114
        }
    }

    public var hasPendingRestoration: Bool {
        pendingRestoration != nil
    }

    public var filteredNodes: [NodeResult] {
        let filtered = nodes.filter {
            searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText)
        }
        switch sortMode {
        case .speed:
            return filtered.sorted {
                if $0.medianSpeed != $1.medianSpeed {
                    return ($0.medianSpeed ?? -1) > ($1.medianSpeed ?? -1)
                }
                return ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity)
            }
        case .latency:
            return filtered.sorted { lhs, rhs in
                switch (lhs.latencyStatus, rhs.latencyStatus) {
                case (.measured(let l), .measured(let r)):
                    return l < r
                case (.measured, _):
                    return true
                case (_, .measured):
                    return false
                case (.timeout, .untested):
                    return true
                case (.untested, .timeout):
                    return false
                default:
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
            }
        case .stability:
            return filtered.sorted { lhs, rhs in
                if lhs.isQualifiedForStabilitySort != rhs.isQualifiedForStabilitySort {
                    return lhs.isQualifiedForStabilitySort
                }
                if lhs.isQualifiedForStabilitySort && rhs.isQualifiedForStabilitySort {
                    let ls = lhs.spreadPercent ?? .infinity
                    let rs = rhs.spreadPercent ?? .infinity
                    if ls != rs { return ls < rs }
                    let lj = lhs.jitterMs ?? .infinity
                    let rj = rhs.jitterMs ?? .infinity
                    if lj != rj { return lj < rj }
                    return (lhs.medianSpeed ?? 0) > (rhs.medianSpeed ?? 0)
                }
                let ls = lhs.spreadPercent ?? .infinity
                let rs = rhs.spreadPercent ?? .infinity
                if ls != rs { return ls < rs }
                return (lhs.delayMs ?? .infinity) < (rhs.delayMs ?? .infinity)
            }
        }
    }

    public var confirmationTitle: String {
        switch confirmationAction {
        case .smartTest:
            return "开始智能测速？"
        case .singleNodeTest(let name):
            return "测速节点「\(name)」？"
        case .switchNode:
            return "确认切换节点？"
        case nil:
            return "请确认操作"
        }
    }

    public var confirmationButtonTitle: String {
        switch confirmationAction {
        case .smartTest, .singleNodeTest: return "开始测速"
        case .switchNode: return "确认切换"
        case nil: return "确定"
        }
    }

    public var confirmationMessage: String {
        switch confirmationAction {
        case .smartTest:
            let baselineText = includeCurrentNodeBaseline && testScope != .allAvailable
                ? "（含当前节点对比）"
                : ""
            let scopeText: String
            switch testScope {
            case .topByLatency:
                scopeText = "筛选全部 \(nodes.count) 个节点延迟后，对延迟最低的前 \(candidateLimit) 个\(baselineText)逐一测试"
            case .filteredTop:
                scopeText = "筛选后对匹配条件的前 \(candidateLimit) 个可用节点\(baselineText)逐一测试"
            case .allAvailable:
                scopeText = "对全部可用节点（最多 \(nodes.count) 个）逐一测试"
            }
            return """
            \(scopeText)：
            • 验证测速流量确实经过目标节点
            • 3 次独立延迟采样，计算中位数与抖动
            • 预热估算后，执行两轮稳态单连接（最多 32 MB/轮）
            • 4 路并发稳态下载，并同步探测满载延迟

            本轮最多约 \(estimatedMaxTrafficMB) MB 下载流量，实际通常更少。测速会临时切换「\(activeGroupName)」，完成后自动恢复原节点。
            """
        case .singleNodeTest(let name):
            return "将临时切换到「\(name)」执行完整路由验证、3 次延迟抖动采样及单连接/4 路并发下载测试（最多约 114 MB），完成后自动恢复原节点。"
        case .switchNode(let name):
            return "将把当前出站组 \(activeGroupName) 切换到「\(name)」。这会立即影响经过 Clash 的网络连接。"
        case nil:
            return ""
        }
    }

    public func refresh() async {
        guard !isLoading, !isTesting else { return }
        isLoading = true
        statusText = "正在读取 Clash 节点…"
        defer { isLoading = false }

        do {
            let snapshot = try await client.fetchSnapshot(settings: settings)
            lastSnapshot = snapshot

            let savedGroup = defaults.string(forKey: Keys.activeGroupName)
            let chosenGroup: String
            if !activeGroupName.isEmpty, snapshot.groups.contains(where: { $0.name == activeGroupName }) {
                chosenGroup = activeGroupName
            } else if let savedGroup, snapshot.groups.contains(where: { $0.name == savedGroup }) {
                chosenGroup = savedGroup
            } else {
                chosenGroup = snapshot.activeGroupName
            }

            groups = snapshot.groups
            proxyAddress = snapshot.proxyAddress
            coreVersion = snapshot.version
            coreMode = snapshot.coreMode
            controllerDescription = snapshot.controllerDescription
            directRuleWarning = snapshot.directRuleWarning
            isConnected = true

            applyGroupSelection(chosenGroup, from: snapshot)

            if let warning = snapshot.directRuleWarning {
                statusText = warning
            } else {
                statusText = "已连接 · \(nodes.count) 个节点 · 当前出站组 \(chosenGroup)"
            }
        } catch {
            isConnected = false
            coreVersion = "未连接"
            statusText = "无法连接 Clash Verge / Mihomo"
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    public func selectGroup(_ groupName: String) {
        guard !isLoading, !isTesting, groupName != activeGroupName, let snapshot = lastSnapshot else { return }
        guard snapshot.groups.contains(where: { $0.name == groupName }) else { return }
        applyGroupSelection(groupName, from: snapshot)
        if let group = activeGroup, group.leafCount == 0 && !group.subGroupNames.isEmpty {
            statusText = "分组「\(groupName)」仅包含子策略组（\(group.subGroupNames.joined(separator: "、"))），请切换至包含具体节点的分组"
        } else {
            statusText = "已切换测速组：\(groupName) · \(nodes.count) 个可用节点"
        }
    }

    public func askForSmartTest() {
        guard isConnected, !nodes.isEmpty else {
            errorMessage = "当前出站组没有可测速的节点，请先连接或切换到包含具体节点的分组"
            showError = true
            return
        }
        confirmationAction = .smartTest
        showConfirmation = true
    }

    public func askForSingleNodeTest(_ nodeName: String) {
        guard isConnected, !isLoading, !isTesting else { return }
        confirmationAction = .singleNodeTest(nodeName)
        showConfirmation = true
    }

    public func askToSwitch(_ nodeName: String) {
        confirmationAction = .switchNode(nodeName)
        showConfirmation = true
    }

    public func confirmAction() {
        let action = confirmationAction
        showConfirmation = false
        switch action {
        case .smartTest:
            startSmartTestTask(singleTarget: nil)
        case .singleNodeTest(let name):
            startSmartTestTask(singleTarget: name)
        case .switchNode(let name):
            Task { await switchNode(name) }
        case nil:
            break
        }
    }

    public func startLatencyOnlyTask() {
        guard !isLoading, !isTesting else { return }
        stopRequested = false
        activeTask = Task {
            await runLatencyOnly()
        }
    }

    public func startSmartTestTask(singleTarget: String?) {
        guard !isLoading, !isTesting else { return }
        stopRequested = false
        activeTask = Task {
            await runSmartTest(singleTargetNode: singleTarget)
        }
    }

    public func runLatencyOnly() async {
        guard !isLoading, !isTesting, let group = activeGroup else { return }
        isLoading = true
        statusText = "正在测试 \(nodes.count) 个节点的延迟…"
        defer {
            isLoading = false
            activeTask = nil
        }

        do {
            let delays = try await client.testAllDelays(in: group.name, settings: settings)
            applyAllDelays(delays)
            saveResultsCache(for: group.name)
            statusText = "延迟测试完成 · 可用 \(availableCount)/\(nodes.count)"
        } catch is CancellationError {
            statusText = "已取消延迟测试"
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            statusText = "延迟测试失败"
        }
    }

    public func runSmartTest(singleTargetNode: String? = nil) async {
        guard !isLoading, !isTesting, let group = activeGroup else { return }

        let target: SpeedTarget
        do {
            target = try SpeedTarget.resolve(preset: settings.speedPreset, customURL: settings.customSpeedURL)
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            return
        }

        if coreMode == "direct" {
            errorMessage = "当前 Clash 处于 Direct（直连）模式，测速请求不会经过代理节点。请先切换为 Rule 或 Global 模式并刷新。"
            showError = true
            return
        }

        isTesting = true
        stopRequested = false
        progress = 0
        liveSpeedMBps = nil

        defer {
            isTesting = false
            progress = 0
            liveSpeedMBps = nil
            pendingRestoration = nil
            activeTask = nil
        }

        var stopMessage: String?
        do {
            let originalNode = try await client.currentSelection(group: group.name, settings: settings)
            updateGroupSelection(originalNode)

            let candidateList: [NodeResult]
            if let singleTargetNode {
                guard let single = nodes.first(where: { $0.name == singleTargetNode }) else {
                    statusText = "找不到目标节点 \(singleTargetNode)"
                    return
                }
                resetSpeedFields(for: singleTargetNode)
                candidateList = [single]
            } else {
                statusText = "第一阶段：筛选全部节点延迟…"
                let delays = try await client.testAllDelays(in: group.name, settings: settings)
                applyAllDelays(delays, resetSpeedFields: true)

                candidateList = selectCandidates(originalNode: originalNode)
                guard !candidateList.isEmpty else {
                    statusText = "没有找到可用节点，请检查订阅、筛选条件或网络"
                    return
                }
            }

            for (index, candidate) in candidateList.enumerated() {
                if stopRequested || Task.isCancelled { break }

                let observed = try await client.currentSelection(group: group.name, settings: settings)
                if observed != originalNode {
                    stopRequested = true
                    stopMessage = "检测到你在 Clash 中手动切换了节点，已停止测速并保留你的选择"
                    break
                }

                let baseFraction = Double(index) / Double(candidateList.count)
                let stepSpan = 1.0 / Double(candidateList.count)
                progress = baseFraction
                statusText = "第二阶段：验证路由 \(index + 1)/\(candidateList.count) · \(candidate.name)"

                var routePassed = false
                pendingRestoration = (group: group.name, originalNode: originalNode)

                do {
                    if candidate.name != originalNode {
                        try await client.selectNode(candidate.name, in: group.name, settings: settings)
                        updateGroupSelection(candidate.name)
                        try await Task.sleep(nanoseconds: 300_000_000)
                    }

                    let selected = try await client.currentSelection(group: group.name, settings: settings)
                    guard selected == candidate.name else {
                        throw MihomoError.invalidResponse("节点切换后，Mihomo 返回的当前节点与候选节点不一致")
                    }

                    let route = try await client.verifyRoute(
                        for: candidate.name,
                        through: proxyAddress,
                        target: target,
                        settings: settings
                    )
                    routePassed = true
                    updateNode(candidate.name) {
                        $0.routeVerified = true
                        $0.routeDescription = route.chains.joined(separator: " → ")
                        $0.routeRule = route.rule
                        $0.errorMessage = nil
                    }
                    progress = baseFraction + stepSpan * 0.15

                    statusText = "第三阶段：独立延迟与抖动 \(index + 1)/\(candidateList.count) · \(candidate.name)"
                    var isolatedSamples: [Double] = []
                    for _ in 0..<3 {
                        if stopRequested || Task.isCancelled { break }
                        if let delay = try? await client.testNodeDelay(candidate.name, settings: settings) {
                            isolatedSamples.append(delay)
                        }
                    }

                    if isolatedSamples.count >= 2 {
                        updateNode(candidate.name) {
                            $0.latencySamples = isolatedSamples
                            $0.latencyStatus = .measured(median(isolatedSamples))
                        }
                    } else if let existing = nodes.first(where: { $0.name == candidate.name })?.delayMs {
                        let combined = [existing] + isolatedSamples
                        updateNode(candidate.name) {
                            $0.latencySamples = combined
                            $0.latencyStatus = .measured(median(combined))
                        }
                    } else if let only = isolatedSamples.first {
                        updateNode(candidate.name) {
                            $0.latencySamples = [only]
                            $0.latencyStatus = .measured(only)
                        }
                    }
                    progress = baseFraction + stepSpan * 0.30

                    if !stopRequested && !Task.isCancelled {
                        let speed = try await client.adaptiveSpeedTest(
                            nodeName: candidate.name,
                            throughProxy: proxyAddress,
                            target: target,
                            settings: settings
                        ) { [weak self] phase, bytesPerSec in
                            Task { @MainActor [weak self] in
                                guard let self, self.isTesting else { return }
                                self.liveSpeedMBps = bytesPerSec.map { $0 / 1_000_000 }
                                let rateSuffix = bytesPerSec.map { String(format: " · %.1f MB/s", $0 / 1_000_000) } ?? ""
                                self.statusText = "第四阶段：\(phase) (\(index + 1)/\(candidateList.count)) · \(candidate.name)\(rateSuffix)"
                            }
                        }

                        // Verify no external switch occurred during the download before committing results.
                        let postSpeedSelection = try await client.currentSelection(group: group.name, settings: settings)
                        guard postSpeedSelection == candidate.name else {
                            stopRequested = true
                            stopMessage = "测速期间检测到外部切换节点，已丢弃当前污染样本并保留你的选择"
                            updateGroupSelection(postSpeedSelection)
                            updateNode(candidate.name) {
                                $0.errorMessage = "测速期间检测到外部切节点，已放弃记录"
                            }
                            pendingRestoration = nil
                            break
                        }

                        updateNode(candidate.name) {
                            $0.pilotSpeed = speed.pilot.megabytesPerSecond
                            $0.speedSamples = speed.sampleSpeeds
                            $0.parallelSpeed = speed.parallelSpeed
                            $0.loadedDelayMs = speed.loadedDelayMs
                            $0.adaptiveBytes = speed.adaptiveBytes
                            $0.bytesDownloaded = speed.totalBytes
                            $0.warningMessage = speed.parallelError
                            $0.lastTestedAt = Date()
                        }
                    }
                } catch is CancellationError {
                    stopRequested = true
                    stopMessage = stopMessage ?? "已手动停止测速，正在恢复原节点"
                } catch {
                    updateNode(candidate.name) {
                        $0.routeVerified = routePassed ? true : false
                        $0.errorMessage = error.localizedDescription
                        $0.lastTestedAt = Date()
                    }
                }

                liveSpeedMBps = nil

                // Restore original node using an uncancelled detached task so stop/cancel never blocks restoration.
                let restoreOutcome = await restoreOriginalNodeIfNotExternallyChanged(
                    group: group.name,
                    candidate: candidate.name,
                    originalNode: originalNode
                )
                switch restoreOutcome {
                case .restored:
                    pendingRestoration = nil
                case .externalChange:
                    pendingRestoration = nil
                    stopRequested = true
                    stopMessage = stopMessage ?? "检测到外部节点切换，已停止测速并保留当前选择"
                case .failed(let message):
                    stopRequested = true
                    stopMessage = message
                }

                progress = Double(index + 1) / Double(candidateList.count)
                if stopRequested || Task.isCancelled { break }
            }

            let now = Date()
            lastTestedAt = now
            saveResultsCache(for: group.name, testedAt: now)

            if stopRequested || Task.isCancelled {
                statusText = stopMessage ?? "测速已停止 · 已恢复原节点"
            } else if let singleTargetNode {
                statusText = "单节点测速完成 · \(singleTargetNode) · 已恢复原节点"
            } else {
                statusText = "智能测速完成 · 路由验证通过 \(testedSpeedCount)/\(candidateList.count) 个 · 已恢复原节点"
            }
        } catch is CancellationError {
            await forceRestorePendingNodeAsync()
            statusText = stopMessage ?? "测速已取消 · 已恢复原节点"
        } catch {
            await forceRestorePendingNodeAsync()
            errorMessage = error.localizedDescription
            showError = true
            statusText = "智能测速失败"
        }
    }

    public func requestStop() {
        stopRequested = true
        statusText = "正在停止：立即终止请求并恢复原节点…"
        activeTask?.cancel()
    }

    public func makeTerminationRestorer() -> (@Sendable () -> Void)? {
        stopRequested = true
        activeTask?.cancel()
        guard let pending = pendingRestoration else { return nil }
        pendingRestoration = nil
        let client = self.client
        let settings = self.settings
        return {
            try? client.restoreNodeSync(pending.originalNode, in: pending.group, settings: settings)
        }
    }

    public func switchNode(_ name: String) async {
        guard let group = activeGroup else { return }
        do {
            try await client.selectNode(name, in: group.name, settings: settings)
            updateGroupSelection(name)
            statusText = "已切换到 \(name)"
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    public func exportMarkdownReport() -> String {
        var lines: [String] = [
            "# Clash 节点测速报告",
            "",
            "- 出站组：\(activeGroupName)",
            "- 当前节点：\(currentNodeName)",
            "- 内核：\(coreVersion) (\(coreMode))",
            ""
        ]
        if let best = bestNode, let speed = best.medianSpeed {
            lines.append("- 本轮最佳：**\(best.name)**（\(String(format: "%.2f MB/s", speed))）")
            lines.append("")
        }
        lines.append("| 排名 | 节点 | 类型 | 延迟 | 抖动 | 单连接 | 4路并发 | 波动 | 状态 |")
        lines.append("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- |")
        for (idx, node) in filteredNodes.enumerated() {
            let delay = node.delayMs.map { String(format: "%.0f ms", $0) } ?? (node.isTimedOut ? "超时" : "—")
            let jitter = node.jitterMs.map { String(format: "%.1f ms", $0) } ?? "—"
            let single = node.singleMedianSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—"
            let parallel = node.parallelSpeed.map { String(format: "%.2f MB/s", $0) } ?? "—"
            let spread = node.spreadPercent.map { String(format: "%.0f%%", $0) } ?? "—"
            lines.append("| \(idx + 1) | \(node.name) | \(node.type) | \(delay) | \(jitter) | \(single) | \(parallel) | \(spread) | \(node.stabilityLabel) |")
        }
        return lines.joined(separator: "\n")
    }

    public func exportCSVReport() -> String {
        var rows = ["Rank,Name,Type,DelayMs,JitterMs,LoadedDelayMs,SingleMBps,ParallelMBps,SpreadPercent,BytesDownloaded,RouteVerified,Status"]
        for (idx, node) in filteredNodes.enumerated() {
            let escapedName = "\"\(node.name.replacingOccurrences(of: "\"", with: "\"\""))\""
            let delay = node.delayMs.map { String(format: "%.1f", $0) } ?? (node.isTimedOut ? "TIMEOUT" : "")
            let jitter = node.jitterMs.map { String(format: "%.1f", $0) } ?? ""
            let loaded = node.loadedDelayMs.map { String(format: "%.1f", $0) } ?? ""
            let single = node.singleMedianSpeed.map { String(format: "%.2f", $0) } ?? ""
            let parallel = node.parallelSpeed.map { String(format: "%.2f", $0) } ?? ""
            let spread = node.spreadPercent.map { String(format: "%.1f", $0) } ?? ""
            let verified = node.routeVerified.map { $0 ? "true" : "false" } ?? ""
            let status = "\"\(node.stabilityLabel)\""
            rows.append("\(idx + 1),\(escapedName),\(node.type),\(delay),\(jitter),\(loaded),\(single),\(parallel),\(spread),\(Int(node.bytesDownloaded)),\(verified),\(status)")
        }
        return rows.joined(separator: "\n")
    }

    // MARK: - Helpers

    private enum RestoreOutcome {
        case restored
        case externalChange
        case failed(String)
    }

    private func restoreOriginalNodeIfNotExternallyChanged(
        group: String,
        candidate: String,
        originalNode: String
    ) async -> RestoreOutcome {
        let client = self.client
        let settings = self.settings
        return await Task.detached(priority: .userInitiated) { () -> RestoreOutcome in
            do {
                let current = try await client.currentSelection(group: group, settings: settings)
                if current == candidate && current != originalNode {
                    try await client.selectNode(originalNode, in: group, settings: settings)
                    try? await Task.sleep(nanoseconds: 250_000_000)
                } else if current != originalNode {
                    await MainActor.run { self.updateGroupSelection(current) }
                    return .externalChange
                }

                let verified = try await client.currentSelection(group: group, settings: settings)
                await MainActor.run { self.updateGroupSelection(verified) }
                if verified != originalNode {
                    return .failed("无法确认原节点已恢复，请在 Clash Verge 中检查当前选择")
                }
                return .restored
            } catch {
                do {
                    try await client.selectNode(originalNode, in: group, settings: settings)
                    await MainActor.run { self.updateGroupSelection(originalNode) }
                    return .failed("测速期间连接异常，已尝试恢复原节点")
                } catch {
                    await MainActor.run {
                        self.errorMessage = "自动恢复原节点失败：\(error.localizedDescription)"
                        self.showError = true
                    }
                    return .failed("原节点恢复失败，请在 Clash Verge 中手动检查")
                }
            }
        }.value
    }

    private func forceRestorePendingNodeAsync() async {
        guard let pending = pendingRestoration else { return }
        let client = self.client
        let settings = self.settings
        await Task.detached(priority: .userInitiated) {
            try? await client.selectNode(pending.originalNode, in: pending.group, settings: settings)
        }.value
        updateGroupSelection(pending.originalNode)
        pendingRestoration = nil
    }

    private func applyGroupSelection(_ groupName: String, from snapshot: CoreSnapshot) {
        let isSameGroup = (activeGroupName == groupName)
        activeGroupName = groupName
        defaults.set(groupName, forKey: Keys.activeGroupName)

        let descriptors = snapshot.nodesByGroup[groupName] ?? []
        let cached = loadResultsCache(for: groupName)
        let currentByName = isSameGroup
            ? Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
            : [:]

        nodes = descriptors.map { descriptor in
            var result = currentByName[descriptor.name]
                ?? cached.results[descriptor.name]
                ?? NodeResult(name: descriptor.name, type: descriptor.type)
            result.type = descriptor.type
            return result
        }
        lastTestedAt = cached.testedAt
    }

    private func applyAllDelays(_ delays: [String: Double], resetSpeedFields: Bool = false) {
        for index in nodes.indices {
            let name = nodes[index].name
            if let delay = delays[name], delay > 0 {
                nodes[index].latencyStatus = .measured(delay)
                nodes[index].latencySamples = [delay]
            } else {
                nodes[index].latencyStatus = .timeout
                nodes[index].latencySamples = []
            }
            if resetSpeedFields {
                nodes[index].pilotSpeed = nil
                nodes[index].speedSamples = []
                nodes[index].parallelSpeed = nil
                nodes[index].loadedDelayMs = nil
                nodes[index].adaptiveBytes = nil
                nodes[index].bytesDownloaded = 0
                nodes[index].routeVerified = nil
                nodes[index].routeDescription = nil
                nodes[index].routeRule = nil
                nodes[index].errorMessage = nil
                nodes[index].warningMessage = nil
            }
        }
    }

    private func resetSpeedFields(for nodeName: String) {
        updateNode(nodeName) {
            $0.pilotSpeed = nil
            $0.speedSamples = []
            $0.parallelSpeed = nil
            $0.loadedDelayMs = nil
            $0.adaptiveBytes = nil
            $0.bytesDownloaded = 0
            $0.routeVerified = nil
            $0.routeDescription = nil
            $0.routeRule = nil
            $0.errorMessage = nil
            $0.warningMessage = nil
        }
    }

    private func selectCandidates(originalNode: String) -> [NodeResult] {
        let available = nodes.filter { $0.isAvailable }
        var selected: [NodeResult]

        switch testScope {
        case .topByLatency:
            selected = Array(
                available
                    .sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
                    .prefix(candidateLimit)
            )
        case .filteredTop:
            selected = Array(
                available
                    .filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText) }
                    .sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
                    .prefix(candidateLimit)
            )
        case .allAvailable:
            selected = available.sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
        }

        if includeCurrentNodeBaseline,
           !originalNode.isEmpty,
           !selected.contains(where: { $0.name == originalNode }),
           let currentNode = nodes.first(where: { $0.name == originalNode && $0.isAvailable }) {
            selected.append(currentNode)
        }
        return selected
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    private func updateGroupSelection(_ name: String) {
        guard let index = groups.firstIndex(where: { $0.name == activeGroupName }) else { return }
        groups[index].current = name
    }

    private func updateNode(_ name: String, change: (inout NodeResult) -> Void) {
        guard let index = nodes.firstIndex(where: { $0.name == name }) else { return }
        change(&nodes[index])
    }

    // MARK: - Persistence

    private struct CachedGroupResults: Codable {
        let testedAt: Date?
        let results: [String: NodeResult]
    }

    private func loadPreferences() {
        let limit = defaults.integer(forKey: Keys.candidateLimit)
        if [5, 8, 12, 20].contains(limit) {
            candidateLimit = limit
        }
        if let rawScope = defaults.string(forKey: Keys.testScope),
           let scope = TestScope(rawValue: rawScope) {
            testScope = scope
        }
        if defaults.object(forKey: Keys.includeBaseline) != nil {
            includeCurrentNodeBaseline = defaults.bool(forKey: Keys.includeBaseline)
        }
        if let rawSort = defaults.string(forKey: Keys.sortMode),
           let mode = SortMode(rawValue: rawSort) {
            sortMode = mode
        }
        if let data = defaults.data(forKey: Keys.settings),
           let decoded = try? JSONDecoder().decode(ControllerSettings.self, from: data) {
            settings = decoded
        }
    }

    private func savePreferences() {
        defaults.set(candidateLimit, forKey: Keys.candidateLimit)
        defaults.set(testScope.rawValue, forKey: Keys.testScope)
        defaults.set(includeCurrentNodeBaseline, forKey: Keys.includeBaseline)
        defaults.set(sortMode.rawValue, forKey: Keys.sortMode)
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Keys.settings)
        }
    }

    private func saveResultsCache(for groupName: String, testedAt: Date = Date()) {
        let map = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
        let payload = CachedGroupResults(testedAt: testedAt, results: map)
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: Keys.cachedResultsPrefix + groupName)
        }
    }

    private func loadResultsCache(for groupName: String) -> CachedGroupResults {
        guard let data = defaults.data(forKey: Keys.cachedResultsPrefix + groupName),
              let payload = try? JSONDecoder().decode(CachedGroupResults.self, from: data) else {
            return CachedGroupResults(testedAt: nil, results: [:])
        }
        return payload
    }
}
