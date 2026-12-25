import Combine
import Foundation

public enum ConfirmationAction: Equatable {
    case smartTest
    case singleNodeTest(String)
    case switchNode(String)
}

public struct UndoSwitchState: Equatable, Sendable {
    public let groupName: String
    public let previousNode: String
    public let activeNode: String
    public let switchedAt: Date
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
    @Published public var undoSwitchState: UndoSwitchState?

    @Published public var scenarioProfile: ScenarioProfile = .streaming {
        didSet { savePreferences() }
    }
    @Published public var candidateLimit: Int = 8 {
        didSet { savePreferences() }
    }
    @Published public var testScope: TestScope = .topByLatency {
        didSet { savePreferences() }
    }
    @Published public var includeCurrentNodeBaseline: Bool = true {
        didSet { savePreferences() }
    }
    @Published public var sortMode: SortMode = .scenarioScore {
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
        static let scenarioProfile = "cns.scenarioProfile"
        static let candidateLimit = "cns.candidateLimit"
        static let testScope = "cns.testScope"
        static let includeBaseline = "cns.includeBaseline"
        static let sortMode = "cns.sortMode"
        static let activeGroupName = "cns.activeGroupName"
        static let settings = "cns.controllerSettings"
        static let cachedResultsPrefix = "cns.cachedResults.v2."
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
        nodes.filter { ($0.singleMedianSpeed ?? $0.pilotSpeed) != nil && $0.routeVerified == true }.count
    }

    public var bestNode: NodeResult? {
        let verifiedCandidates = nodes.filter {
            $0.routeVerified != false
                && !$0.isTimedOut
                && $0.errorMessage == nil
                && (($0.routeVerified == true && $0.medianSpeed != nil) || !$0.serviceProbes.isEmpty)
        }
        let speedVerified = verifiedCandidates.filter { $0.routeVerified == true && $0.medianSpeed != nil }
        let pool = speedVerified.isEmpty ? verifiedCandidates : speedVerified

        return pool.max { lhs, rhs in
            compareScenarioPriority(lhs: lhs, rhs: rhs) == .orderedAscending
        }
    }

    public var currentBaselineNode: NodeResult? {
        guard !currentNodeName.isEmpty else { return nil }
        return nodes.first(where: {
            $0.name == currentNodeName && ($0.medianSpeed != nil || $0.score(for: scenarioProfile) != nil)
        })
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

    private var previewEligibleCandidates: [NodeResult] {
        let scopePool: [NodeResult]
        switch testScope {
        case .topByLatency:
            scopePool = nodes
        case .filteredTop:
            scopePool = nodes.filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText) }
        case .allAvailable:
            scopePool = nodes
        }

        let nonSkipped = scopePool.filter {
            !settings.multiplierThreshold.shouldSkipAutoDownload(for: $0.metadata.multiplier)
        }

        let count: Int
        switch testScope {
        case .topByLatency, .filteredTop:
            count = min(nonSkipped.count, candidateLimit)
        case .allAvailable:
            count = nonSkipped.count
        }
        var chosen = Array(nonSkipped.prefix(count))
        if includeCurrentNodeBaseline,
           !currentNodeName.isEmpty,
           !chosen.contains(where: { $0.name == currentNodeName }),
           let current = nonSkipped.first(where: { $0.name == currentNodeName }) {
            chosen.append(current)
        }
        return chosen
    }

    public var previewCandidateCount: Int {
        previewEligibleCandidates.count
    }

    public var protectedHighMultiplierCount: Int {
        nodes.filter {
            settings.multiplierThreshold.shouldSkipAutoDownload(for: $0.metadata.multiplier)
        }.count
    }

    /// Estimated physical MB using the 3-stage funnel (Stage 1 ~8 MB per candidate + Stage 2 for up to 3 finalists).
    public var estimatedMaxTrafficMB: Int {
        if case .singleNodeTest(let name) = confirmationAction,
           let node = nodes.first(where: { $0.name == name }) {
            if settings.multiplierThreshold.shouldSkipAutoDownload(for: node.metadata.multiplier) {
                return 8
            }
            return scenarioProfile.estimatedPerNodePhysicalMB
        }
        let candidates = previewEligibleCandidates
        guard !candidates.isEmpty else { return 0 }
        switch scenarioProfile {
        case .aiProductivity:
            return candidates.count * 6
        case .streaming:
            let finalists = min(3, candidates.count)
            return candidates.count * 8 + finalists * 44
        case .realtime:
            let finalists = min(3, candidates.count)
            return candidates.count * 6 + finalists * 24
        }
    }

    /// Estimated subscription billed MB after applying each node's traffic multiplier.
    public var estimatedBilledTrafficMB: Int {
        if case .singleNodeTest(let name) = confirmationAction,
           let node = nodes.first(where: { $0.name == name }) {
            let physical = settings.multiplierThreshold.shouldSkipAutoDownload(for: node.metadata.multiplier)
                ? 8.0
                : Double(scenarioProfile.estimatedPerNodePhysicalMB)
            return Int((physical * node.metadata.multiplier).rounded(.up))
        }
        let candidates = previewEligibleCandidates
        guard !candidates.isEmpty else { return 0 }
        let avgMultiplier = candidates.map(\.metadata.multiplier).reduce(0, +) / Double(candidates.count)
        return Int((Double(estimatedMaxTrafficMB) * max(1.0, avgMultiplier)).rounded(.up))
    }

    public var filteredNodes: [NodeResult] {
        let filtered = nodes.filter {
            searchText.isEmpty
                || $0.name.localizedCaseInsensitiveContains(searchText)
                || ($0.metadata.regionCode?.localizedCaseInsensitiveContains(searchText) == true)
        }
        switch sortMode {
        case .scenarioScore:
            return filtered.sorted { lhs, rhs in
                compareScenarioPriority(lhs: lhs, rhs: rhs) == .orderedDescending
            }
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
                    let lb = lhs.bufferbloatDeltaMs ?? 40.0
                    let rb = rhs.bufferbloatDeltaMs ?? 40.0
                    let ls = (lhs.spreadPercent ?? 0) + lb * 0.15
                    let rs = (rhs.spreadPercent ?? 0) + rb * 0.15
                    if abs(ls - rs) > 0.5 { return ls < rs }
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

    private func compareScenarioPriority(lhs: NodeResult, rhs: NodeResult) -> ComparisonResult {
        let ls = lhs.score(for: scenarioProfile) ?? -1
        let rs = rhs.score(for: scenarioProfile) ?? -1

        // In streaming mode, if scores are within 2 points, prefer low-multiplier economy nodes.
        if scenarioProfile == .streaming, ls >= 0, rs >= 0, abs(ls - rs) <= 2 {
            if lhs.metadata.isLowMultiplier != rhs.metadata.isLowMultiplier {
                return lhs.metadata.isLowMultiplier ? .orderedDescending : .orderedAscending
            }
        }

        if ls != rs {
            return ls < rs ? .orderedAscending : .orderedDescending
        }

        // Tie-break by verified download speed, then lower latency.
        let lSpeed = lhs.medianSpeed ?? -1
        let rSpeed = rhs.medianSpeed ?? -1
        if lSpeed != rSpeed {
            return lSpeed < rSpeed ? .orderedAscending : .orderedDescending
        }

        let lDelay = lhs.delayMs ?? .infinity
        let rDelay = rhs.delayMs ?? .infinity
        if lDelay != rDelay {
            return lDelay > rDelay ? .orderedAscending : .orderedDescending
        }
        return rhs.name.localizedCaseInsensitiveCompare(lhs.name)
    }

    public var confirmationTitle: String {
        switch confirmationAction {
        case .smartTest:
            return "开始「\(scenarioProfile.shortTitle)」漏斗优选？"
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
            let skippedNote = protectedHighMultiplierCount > 0
                ? "\n• 已自动保护 \(protectedHighMultiplierCount) 个高倍率节点（仅测零切流连通，跳过下载）"
                : ""
            return """
            将按「\(scenarioProfile.rawValue)」执行三阶漏斗测速：
            • Stage 0 零切流并发探测延迟、抖动与目标服务解锁状态
            • Stage 1 极速摸底 + 首包内联路由校验，自动早停淘汰慢节点
            • Stage 2 仅对决赛圈 Top 3 跑稳态与满载抗膨胀测试\(skippedNote)

            预计物理流量最多约 \(estimatedMaxTrafficMB) MB（折算倍率计费约 \(estimatedBilledTrafficMB) MB），测完自动恢复原节点。
            """
        case .singleNodeTest(let name):
            if let node = nodes.first(where: { $0.name == name }),
               settings.multiplierThreshold.shouldSkipAutoDownload(for: node.metadata.multiplier) {
                let billed = Int((8.0 * node.metadata.multiplier).rounded(.up))
                return "「\(name)」识别为 \(node.metadata.formattedMultiplierText) 高倍率节点，已启用 8 MB 封顶轻测保护：物理下载约 8 MB × \(node.metadata.formattedMultiplierText) = 预计扣除订阅流量约 \(billed) MB。完成后自动恢复原节点。"
            }
            return "将临时切换到「\(name)」执行内联路由验证、场景服务探测与「\(scenarioProfile.shortTitle)」带宽压测（预计最多 \(estimatedBilledTrafficMB) MB 计费流量），完成后自动恢复原节点。"
        case .switchNode(let name):
            return "将把当前出站组 \(activeGroupName) 切换到「\(name)」。"
        case nil:
            return ""
        }
    }

    public func refresh() async {
        guard !isLoading, !isTesting else { return }
        isLoading = true
        statusText = "正在读取 Clash 节点与策略拓扑…"
        defer { isLoading = false }

        do {
            let snapshot = try await client.fetchSnapshot(settings: settings)
            lastSnapshot = snapshot

            let savedGroup = defaults.string(forKey: Keys.activeGroupName)
            let avoidGlobalInRule = (snapshot.coreMode == "rule" && snapshot.activeGroupName != "GLOBAL")
            let chosenGroup: String
            if !activeGroupName.isEmpty,
               !(avoidGlobalInRule && activeGroupName == "GLOBAL"),
               snapshot.groups.contains(where: { $0.name == activeGroupName }) {
                chosenGroup = activeGroupName
            } else if let savedGroup,
                      !(avoidGlobalInRule && savedGroup == "GLOBAL"),
                      snapshot.groups.contains(where: { $0.name == savedGroup }) {
                chosenGroup = savedGroup
            } else {
                chosenGroup = snapshot.activeGroupName
            }

            groups = snapshot.groups
            proxyAddress = snapshot.proxyAddress
            coreVersion = snapshot.version
            coreMode = snapshot.coreMode
            controllerDescription = snapshot.controllerDescription
            if snapshot.coreMode == "rule" && chosenGroup == "GLOBAL" {
                directRuleWarning = "当前处于 RULE 模式，修改 GLOBAL 分组不会影响实际代理流量；请先切换为实际生效的代理分组，或在 Clash 中切为 Global 模式。"
            } else {
                directRuleWarning = snapshot.directRuleWarning
            }
            isConnected = true

            applyGroupSelection(chosenGroup, from: snapshot)

            if let warning = directRuleWarning {
                statusText = warning
            } else {
                let highMultText = protectedHighMultiplierCount > 0 ? " · 已保护 \(protectedHighMultiplierCount) 个高倍率节点" : ""
                statusText = "已连接 · \(nodes.count) 个节点 · 出站组 \(chosenGroup)\(highMultText)"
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
        undoSwitchState = nil
        applyGroupSelection(groupName, from: snapshot)
        if coreMode == "rule" && groupName == "GLOBAL" {
            directRuleWarning = "当前处于 RULE 模式，修改 GLOBAL 分组不会影响实际代理流量；请切换为实际生效的代理分组，或在 Clash 中切为 Global 模式。"
        } else {
            directRuleWarning = snapshot.directRuleWarning
        }
        if let group = activeGroup, group.leafCount == 0 && !group.subGroupNames.isEmpty {
            statusText = "分组「\(groupName)」仅包含子策略组（\(group.subGroupNames.joined(separator: "、"))），请切换至包含具体节点的分组"
        } else if let group = activeGroup, group.isDedicatedSubGroup {
            statusText = "已切换分流子组：\(groupName)（测速此组不会打断主网络）"
        } else {
            statusText = "已切换测速组：\(groupName) · \(nodes.count) 个节点"
        }
    }

    /// Starts smart funnel test directly unless estimated billed quota > 250 MB or user explicitly enabled always-confirm.
    public func triggerSmartTest() {
        guard isConnected, !nodes.isEmpty else {
            errorMessage = "当前出站组没有可测速的节点，请先连接或切换到包含具体节点的分组"
            showError = true
            return
        }
        confirmationAction = .smartTest
        if settings.alwaysConfirmBeforeBatchTest || estimatedBilledTrafficMB > 250 {
            showConfirmation = true
        } else {
            showConfirmation = false
            startSmartTestTask(singleTarget: nil)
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

    /// Starts single node test directly unless the target is a protected high-multiplier node (which prompts with billed quota math).
    public func triggerSingleNodeTest(_ nodeName: String) {
        guard isConnected, !isLoading, !isTesting else { return }
        if let node = nodes.first(where: { $0.name == nodeName }),
           settings.multiplierThreshold.shouldSkipAutoDownload(for: node.metadata.multiplier) {
            confirmationAction = .singleNodeTest(nodeName)
            showConfirmation = true
        } else {
            startSmartTestTask(singleTarget: nodeName)
        }
    }

    public func askForSingleNodeTest(_ nodeName: String) {
        guard isConnected, !isLoading, !isTesting else { return }
        confirmationAction = .singleNodeTest(nodeName)
        showConfirmation = true
    }

    /// Non-blocking instant node switch with 1-click Undo banner.
    public func switchNodeInstant(_ nodeName: String) {
        guard !isLoading, !isTesting, nodeName != currentNodeName else { return }
        let previous = currentNodeName
        let groupName = activeGroupName
        Task {
            let ok = await switchNode(nodeName)
            if ok, !previous.isEmpty {
                undoSwitchState = UndoSwitchState(
                    groupName: groupName,
                    previousNode: previous,
                    activeNode: nodeName,
                    switchedAt: Date()
                )
            }
        }
    }

    public func undoLastSwitch() {
        guard let undo = undoSwitchState, !isLoading, !isTesting else { return }
        let targetGroup = undo.groupName
        let targetNode = undo.previousNode
        undoSwitchState = nil
        Task {
            if targetGroup == activeGroupName {
                _ = await switchNode(targetNode)
                statusText = "已撤销切换，恢复为 \(targetNode)"
            } else {
                do {
                    try await client.selectNode(targetNode, in: targetGroup, settings: settings)
                    if let idx = groups.firstIndex(where: { $0.name == targetGroup }) {
                        groups[idx].current = targetNode
                    }
                    statusText = "已恢复 \(targetGroup) 为 \(targetNode)"
                } catch {
                    errorMessage = error.localizedDescription
                    showError = true
                }
            }
        }
    }

    public func dismissUndoBanner() {
        undoSwitchState = nil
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
            switchNodeInstant(name)
        case nil:
            break
        }
    }

    /// Zero-switch Stage 0 check: measures all delays + scenario service reachability & jitter without switching outbound node!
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
        statusText = "零切流检测：正在探测 \(nodes.count) 个节点的延迟与「\(scenarioProfile.shortTitle)」可达性…"
        defer {
            isLoading = false
            activeTask = nil
        }

        do {
            let delays = try await client.testAllDelays(in: group.name, settings: settings)
            applyAllDelays(delays)

            // Probe top 12 responsive nodes for jitter & scenario service unlock (OpenAI/Gemini/YT/TikTok...) with zero node switching!
            let responsiveNames = nodes
                .filter(\.isAvailable)
                .sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
                .prefix(12)
                .map(\.name)

            if !responsiveNames.isEmpty {
                try await BenchmarkRunner.runStage0Probes(
                    nodeNames: Array(responsiveNames),
                    profile: scenarioProfile,
                    initialDelays: delays,
                    client: client,
                    settings: settings
                ) { [weak self] outcome in
                    Task { @MainActor [weak self] in
                        self?.applyStage0Outcome(outcome)
                    }
                }
            }

            saveResultsCache(for: group.name)
            statusText = "零切流检测完成 · 可用 \(availableCount)/\(nodes.count) · 已更新「\(scenarioProfile.shortTitle)」连通评分"
        } catch is CancellationError {
            statusText = "已取消连通检测"
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            statusText = "延迟与连通测试失败"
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

        if coreMode == "rule" && group.name == "GLOBAL" {
            errorMessage = "当前 Clash 处于 RULE 模式，切换 GLOBAL 分组里的节点不会改变实际出站路由，导致下载测速无法校验通过。\n\n请在左上角切换为你实际使用的代理分组（如节点选择/Proxy），或者先把 Clash 切换为 Global 模式后再测速。"
            showError = true
            return
        }

        isTesting = true
        stopRequested = false
        progress = 0
        liveSpeedMBps = nil
        undoSwitchState = nil

        defer {
            isTesting = false
            progress = 0
            liveSpeedMBps = nil
            pendingRestoration = nil
            activeTask = nil
        }

        var stopMessage: String?
        let profile = scenarioProfile

        do {
            let originalNode = try await client.currentSelection(group: group.name, settings: settings)
            updateGroupSelection(originalNode)

            let downloadCandidates: [NodeResult]
            var singleHighMultiplierLightCap = false

            if let singleTargetNode {
                guard let single = nodes.first(where: { $0.name == singleTargetNode }) else {
                    statusText = "找不到目标节点 \(singleTargetNode)"
                    return
                }
                resetSpeedFields(for: singleTargetNode)
                singleHighMultiplierLightCap = settings.multiplierThreshold.shouldSkipAutoDownload(for: single.metadata.multiplier)

                statusText = "Stage 0：零切流探测 \(singleTargetNode) 连通与抖动…"
                try await BenchmarkRunner.runStage0Probes(
                    nodeNames: [singleTargetNode],
                    profile: profile,
                    client: client,
                    settings: settings
                ) { [weak self] outcome in
                    Task { @MainActor [weak self] in
                        self?.applyStage0Outcome(outcome)
                    }
                }
                progress = 0.20
                downloadCandidates = [nodes.first(where: { $0.name == singleTargetNode }) ?? single]
            } else {
                statusText = "Stage 0：零切流筛查全部 \(nodes.count) 个节点延迟…"
                let delays = try await client.testAllDelays(in: group.name, settings: settings)
                applyAllDelays(delays, resetSpeedFields: true)
                progress = 0.12

                let prePool = selectPreStage0Pool(originalNode: originalNode)
                guard !prePool.isEmpty else {
                    statusText = "没有找到可用节点，请检查订阅、筛选条件或网络"
                    return
                }

                statusText = "Stage 0：并发验证 \(prePool.count) 个候选节点的「\(profile.shortTitle)」服务解锁与抖动…"
                var completedStage0 = 0
                let totalPre = prePool.count
                try await BenchmarkRunner.runStage0Probes(
                    nodeNames: prePool.map(\.name),
                    profile: profile,
                    initialDelays: delays,
                    client: client,
                    settings: settings
                ) { [weak self] outcome in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.applyStage0Outcome(outcome)
                        completedStage0 += 1
                        self.progress = 0.12 + 0.18 * (Double(completedStage0) / Double(max(1, totalPre)))
                    }
                }

                downloadCandidates = selectDownloadCandidates(originalNode: originalNode)
                if downloadCandidates.isEmpty {
                    let now = Date()
                    lastTestedAt = now
                    saveResultsCache(for: group.name, testedAt: now)
                    statusText = "Stage 0 完成 · 候选节点均为高倍率已自动跳过下载，可右键单节点轻测"
                    return
                }
            }

            // Track expected active selection so we only switch once per candidate (`Original -> C1 -> C2 -> Original`),
            // cutting network switches in half while immediately catching any external user change!
            var expectedSelection = originalNode
            pendingRestoration = (group: group.name, originalNode: originalNode)

            // MARK: Stage 1 — Fast 1.5s Burst + Inline Route Verification
            var stage1Survivors: [(name: String, sample: DownloadSample)] = []
            var firstStage1Error: String?
            let stage1Span = (profile == .aiProductivity || singleHighMultiplierLightCap) ? 0.70 : 0.35

            for (index, candidate) in downloadCandidates.enumerated() {
                if stopRequested || Task.isCancelled { break }

                let observedBefore = try await client.currentSelection(group: group.name, settings: settings)
                if observedBefore != expectedSelection {
                    stopRequested = true
                    stopMessage = "检测到你在 Clash 中手动切换了节点，已停止测速并保留你的选择"
                    updateGroupSelection(observedBefore)
                    pendingRestoration = nil
                    break
                }

                progress = 0.30 + stage1Span * (Double(index) / Double(downloadCandidates.count))
                statusText = "Stage 1 极速摸底 (\(index + 1)/\(downloadCandidates.count)) · \(candidate.name)"

                do {
                    if candidate.name != expectedSelection {
                        try await client.selectNode(candidate.name, in: group.name, settings: settings)
                        expectedSelection = candidate.name
                        updateGroupSelection(candidate.name)
                        try await Task.sleep(nanoseconds: 220_000_000)
                    }

                    let confirmed = try await client.currentSelection(group: group.name, settings: settings)
                    guard confirmed == candidate.name else {
                        throw MihomoError.invalidResponse("节点切换后，Mihomo 返回的当前节点与候选节点不一致")
                    }

                    let burstMaxBytes: Int
                    if singleHighMultiplierLightCap {
                        burstMaxBytes = 8_000_000
                    } else if profile == .aiProductivity {
                        burstMaxBytes = 6_000_000
                    } else {
                        burstMaxBytes = 9_000_000
                    }

                    let burst = try await client.fastBurstTest(
                        nodeName: candidate.name,
                        throughProxy: proxyAddress,
                        target: target,
                        durationSeconds: 1.5,
                        maxBytes: burstMaxBytes,
                        settings: settings
                    ) { [weak self] bytesPerSec in
                        Task { @MainActor [weak self] in
                            guard let self, self.isTesting else { return }
                            self.liveSpeedMBps = bytesPerSec.map { $0 / 1_000_000 }
                            let rateSuffix = bytesPerSec.map { String(format: " · %.1f MB/s", $0 / 1_000_000) } ?? ""
                            self.statusText = "Stage 1 摸底与路由验真 (\(index + 1)/\(downloadCandidates.count)) · \(candidate.name)\(rateSuffix)"
                        }
                    }

                    let observedAfter = try await client.currentSelection(group: group.name, settings: settings)
                    guard observedAfter == candidate.name else {
                        stopRequested = true
                        stopMessage = "测速期间检测到外部切换节点，已丢弃当前污染样本并保留你的选择"
                        updateGroupSelection(observedAfter)
                        updateNode(candidate.name) {
                            $0.errorMessage = "测速期间检测到外部切节点，已放弃记录"
                        }
                        pendingRestoration = nil
                        break
                    }

                    updateNode(candidate.name) {
                        $0.routeVerified = true
                        $0.routeDescription = burst.route.chains.joined(separator: " → ")
                        $0.routeRule = burst.route.rule
                        $0.pilotSpeed = burst.sample.megabytesPerSecond
                        $0.speedSamples = [burst.sample.megabytesPerSecond]
                        $0.ttfbMs = burst.sample.ttfbMs
                        $0.throughputSparkline = burst.sample.sparklineMBps
                        $0.bytesDownloaded = burst.sample.bytes
                        $0.funnelStageReached = 1
                        $0.errorMessage = nil
                        if singleHighMultiplierLightCap {
                            $0.warningMessage = "已启用高倍率 8 MB 封顶保护轻测"
                        }
                        $0.lastTestedAt = Date()
                    }
                    stage1Survivors.append((name: candidate.name, sample: burst.sample))
                } catch is CancellationError {
                    stopRequested = true
                    stopMessage = stopMessage ?? "已手动停止测速，正在恢复原节点"
                    break
                } catch {
                    if firstStage1Error == nil {
                        firstStage1Error = error.localizedDescription
                    }
                    updateNode(candidate.name) {
                        if case MihomoError.routeMismatch = error {
                            $0.routeVerified = false
                        } else if case MihomoError.routeNotVerified = error {
                            $0.routeVerified = false
                        }
                        $0.errorMessage = error.localizedDescription
                        $0.lastTestedAt = Date()
                    }
                }
                liveSpeedMBps = nil
            }

            // MARK: Stage 2 — Finalist Steady-State & Bufferbloat Pressure Test
            let shouldRunStage2 = !stopRequested
                && !Task.isCancelled
                && !singleHighMultiplierLightCap
                && profile != .aiProductivity
                && !stage1Survivors.isEmpty

            if shouldRunStage2 {
                let finalists = pickStage2Finalists(
                    survivors: stage1Survivors,
                    originalNode: originalNode,
                    isSingleTarget: singleTargetNode != nil
                )

                for (fIdx, finalist) in finalists.enumerated() {
                    if stopRequested || Task.isCancelled { break }

                    let observedBefore = try await client.currentSelection(group: group.name, settings: settings)
                    if observedBefore != expectedSelection {
                        stopRequested = true
                        stopMessage = "检测到你在 Clash 中手动切换了节点，已停止测速并保留你的选择"
                        updateGroupSelection(observedBefore)
                        pendingRestoration = nil
                        break
                    }

                    progress = 0.65 + 0.33 * (Double(fIdx) / Double(max(1, finalists.count)))
                    statusText = "Stage 2 决赛圈稳态压测 (\(fIdx + 1)/\(finalists.count)) · \(finalist.name)"

                    do {
                        if finalist.name != expectedSelection {
                            try await client.selectNode(finalist.name, in: group.name, settings: settings)
                            expectedSelection = finalist.name
                            updateGroupSelection(finalist.name)
                            try await Task.sleep(nanoseconds: 220_000_000)
                        }

                        let speed = try await client.adaptiveSpeedTest(
                            nodeName: finalist.name,
                            throughProxy: proxyAddress,
                            target: target,
                            pilotHint: finalist.sample,
                            profile: profile,
                            settings: settings
                        ) { [weak self] phase, bytesPerSec in
                            Task { @MainActor [weak self] in
                                guard let self, self.isTesting else { return }
                                self.liveSpeedMBps = bytesPerSec.map { $0 / 1_000_000 }
                                let rateSuffix = bytesPerSec.map { String(format: " · %.1f MB/s", $0 / 1_000_000) } ?? ""
                                self.statusText = "Stage 2 \(phase) (\(fIdx + 1)/\(finalists.count)) · \(finalist.name)\(rateSuffix)"
                            }
                        }

                        let postSpeedSelection = try await client.currentSelection(group: group.name, settings: settings)
                        guard postSpeedSelection == finalist.name else {
                            stopRequested = true
                            stopMessage = "测速期间检测到外部切换节点，已丢弃当前污染样本并保留你的选择"
                            updateGroupSelection(postSpeedSelection)
                            updateNode(finalist.name) {
                                $0.speedSamples = []
                                $0.parallelSpeed = nil
                                $0.pilotSpeed = nil
                                $0.errorMessage = "测速期间检测到外部切节点，已放弃记录"
                            }
                            pendingRestoration = nil
                            break
                        }

                        updateNode(finalist.name) {
                            $0.speedSamples = speed.sampleSpeeds
                            $0.parallelSpeed = speed.parallelSpeed
                            $0.loadedDelayMs = speed.loadedDelayMs
                            $0.adaptiveBytes = speed.adaptiveBytes
                            $0.bytesDownloaded += speed.totalBytes
                            if !speed.sparklineMBps.isEmpty {
                                $0.throughputSparkline = speed.sparklineMBps
                            }
                            $0.funnelStageReached = 2
                            $0.warningMessage = speed.parallelError
                            $0.lastTestedAt = Date()
                        }
                    } catch is CancellationError {
                        stopRequested = true
                        stopMessage = stopMessage ?? "已手动停止测速，正在恢复原节点"
                        break
                    } catch {
                        updateNode(finalist.name) {
                            $0.warningMessage = "决赛圈附加压测未完成：\(error.localizedDescription)"
                            $0.lastTestedAt = Date()
                        }
                    }
                    liveSpeedMBps = nil
                }
            }

            // Record historical scores for tested nodes
            for candidate in downloadCandidates {
                updateNode(candidate.name) { node in
                    if node.errorMessage == nil, let sc = node.score(for: profile) {
                        node.recordHistoricalScore(sc)
                    }
                }
            }

            // Restore original node if pendingRestoration is still active
            if pendingRestoration != nil {
                let restoreOutcome = await restoreOriginalNodeIfNotExternallyChanged(
                    group: group.name,
                    expectedCurrent: expectedSelection,
                    originalNode: originalNode
                )
                pendingRestoration = nil
                switch restoreOutcome {
                case .restored:
                    break
                case .externalChange:
                    stopRequested = true
                    stopMessage = stopMessage ?? "检测到外部节点切换，已保留当前选择"
                case .failed(let message):
                    stopRequested = true
                    stopMessage = message
                }
            }

            progress = 1.0
            let now = Date()
            lastTestedAt = now
            saveResultsCache(for: group.name, testedAt: now)

            if stopRequested || Task.isCancelled {
                statusText = stopMessage ?? "测速已停止 · 已恢复原节点"
            } else if stage1Survivors.isEmpty {
                let reason = firstStage1Error ?? "测速流量未经过目标节点，请检查左上角所选分组是否为当前生效的出站组"
                statusText = "下载测速未获取有效数据：\(reason)"
                errorMessage = "未能测出下载速度（已恢复原节点）。\n\n原因：\(reason)"
                showError = true
            } else if let singleTargetNode {
                statusText = "单节点测速完成 · \(singleTargetNode) · 已恢复原节点"
            } else {
                let bestSummary = bestNode.flatMap { b in
                    b.score(for: profile).map { "最佳推荐 \(b.name) (\($0) 分)" }
                } ?? "路由通过 \(testedSpeedCount) 个"
                statusText = "「\(profile.shortTitle)」漏斗优选完成 · \(bestSummary) · 已恢复原节点"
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

    @discardableResult
    public func switchNode(_ name: String) async -> Bool {
        guard let group = activeGroup else { return false }
        do {
            try await client.selectNode(name, in: group.name, settings: settings)
            updateGroupSelection(name)
            statusText = "已切换到 \(name)"
            return true
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            return false
        }
    }

    public func exportMarkdownReport() -> String {
        ReportExporter.makeMarkdownReport(
            activeGroupName: activeGroupName,
            currentNodeName: currentNodeName,
            coreVersion: coreVersion,
            coreMode: coreMode,
            profile: scenarioProfile,
            bestNode: bestNode,
            nodes: filteredNodes
        )
    }

    public func exportCSVReport() -> String {
        ReportExporter.makeCSVReport(
            profile: scenarioProfile,
            nodes: filteredNodes
        )
    }

    // MARK: - Funnel Selection Helpers

    private func applyStage0Outcome(_ outcome: Stage0NodeOutcome) {
        updateNode(outcome.nodeName) { node in
            if !outcome.latencySamples.isEmpty, let medianMs = outcome.medianDelayMs {
                node.latencySamples = outcome.latencySamples
                node.latencyStatus = .measured(medianMs)
            }
            node.probeLossRate = outcome.lossRate
            for (k, v) in outcome.serviceProbes {
                node.serviceProbes[k] = v
            }
            for (k, v) in outcome.serviceProbeDelays {
                node.serviceProbeDelays[k] = v
            }
        }
    }

    private func selectPreStage0Pool(originalNode: String) -> [NodeResult] {
        let available = nodes.filter(\.isAvailable)
        let matching: [NodeResult]
        switch testScope {
        case .topByLatency:
            matching = available
        case .filteredTop:
            matching = available.filter {
                searchText.isEmpty
                    || $0.name.localizedCaseInsensitiveContains(searchText)
                    || ($0.metadata.regionCode?.localizedCaseInsensitiveContains(searchText) == true)
            }
        case .allAvailable:
            return available.sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
        }

        // Screen slightly wider in Stage 0 (1.5x candidateLimit, min 8) because Stage 0 is zero-switch and catches high-multiplier / blocked nodes!
        let stage0Cap = max(candidateLimit + 3, min(available.count, Int(Double(candidateLimit) * 1.6)))
        var pool = Array(
            matching
                .sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
                .prefix(stage0Cap)
        )
        if includeCurrentNodeBaseline,
           !originalNode.isEmpty,
           !pool.contains(where: { $0.name == originalNode }),
           let current = available.first(where: { $0.name == originalNode }) {
            pool.append(current)
        }
        return pool
    }

    private func selectDownloadCandidates(originalNode: String) -> [NodeResult] {
        var available: [NodeResult] = []
        for idx in nodes.indices where nodes[idx].isAvailable {
            let mult = nodes[idx].metadata.multiplier
            if settings.multiplierThreshold.shouldSkipAutoDownload(for: mult) {
                nodes[idx].skippedDownloadDueToMultiplier = true
            } else {
                nodes[idx].skippedDownloadDueToMultiplier = false
                available.append(nodes[idx])
            }
        }

        let matching: [NodeResult]
        switch testScope {
        case .topByLatency, .allAvailable:
            matching = available
        case .filteredTop:
            matching = available.filter {
                searchText.isEmpty
                    || $0.name.localizedCaseInsensitiveContains(searchText)
                    || ($0.metadata.regionCode?.localizedCaseInsensitiveContains(searchText) == true)
            }
        }

        // Rank by Stage 0 scenario score first, then lowest latency.
        let ranked = matching.sorted { lhs, rhs in
            let ls = lhs.score(for: scenarioProfile) ?? 0
            let rs = rhs.score(for: scenarioProfile) ?? 0
            if ls != rs { return ls > rs }
            return (lhs.delayMs ?? .infinity) < (rhs.delayMs ?? .infinity)
        }

        var selected: [NodeResult]
        switch testScope {
        case .topByLatency, .filteredTop:
            selected = Array(ranked.prefix(candidateLimit))
        case .allAvailable:
            selected = ranked
        }

        if includeCurrentNodeBaseline,
           !originalNode.isEmpty,
           !selected.contains(where: { $0.name == originalNode }),
           let current = available.first(where: { $0.name == originalNode }) {
            selected.append(current)
        }
        return selected
    }

    private func pickStage2Finalists(
        survivors: [(name: String, sample: DownloadSample)],
        originalNode: String,
        isSingleTarget: Bool
    ) -> [(name: String, sample: DownloadSample)] {
        if isSingleTarget || survivors.count <= 3 {
            return survivors
        }

        let sorted = survivors.sorted { lhs, rhs in
            let lScore = nodes.first(where: { $0.name == lhs.name })?.score(for: scenarioProfile) ?? 0
            let rScore = nodes.first(where: { $0.name == rhs.name })?.score(for: scenarioProfile) ?? 0
            if abs(lScore - rScore) >= 3 {
                return lScore > rScore
            }
            return lhs.sample.bytesPerSecond > rhs.sample.bytesPerSecond
        }

        var finalists = Array(sorted.prefix(3))
        if includeCurrentNodeBaseline,
           !originalNode.isEmpty,
           !finalists.contains(where: { $0.name == originalNode }),
           let baseline = survivors.first(where: { $0.name == originalNode }) {
            finalists.append(baseline)
        }
        return finalists
    }

    // MARK: - Restoration Helpers

    private enum RestoreOutcome {
        case restored
        case externalChange
        case failed(String)
    }

    private func restoreOriginalNodeIfNotExternallyChanged(
        group: String,
        expectedCurrent: String,
        originalNode: String
    ) async -> RestoreOutcome {
        let client = self.client
        let settings = self.settings
        return await Task.detached(priority: .userInitiated) { () -> RestoreOutcome in
            do {
                let current = try await client.currentSelection(group: group, settings: settings)
                if current == expectedCurrent && current != originalNode {
                    try await client.selectNode(originalNode, in: group, settings: settings)
                    try? await Task.sleep(nanoseconds: 220_000_000)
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
            result.metadata = NodeMetadataParser.parse(name: descriptor.name)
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
                nodes[index].probeLossRate = 0
            } else {
                nodes[index].latencyStatus = .timeout
                nodes[index].latencySamples = []
                nodes[index].probeLossRate = 1.0
            }
            if resetSpeedFields {
                nodes[index].pilotSpeed = nil
                nodes[index].speedSamples = []
                nodes[index].parallelSpeed = nil
                nodes[index].loadedDelayMs = nil
                nodes[index].ttfbMs = nil
                nodes[index].throughputSparkline = []
                nodes[index].serviceProbes = [:]
                nodes[index].serviceProbeDelays = [:]
                nodes[index].adaptiveBytes = nil
                nodes[index].bytesDownloaded = 0
                nodes[index].skippedDownloadDueToMultiplier = false
                nodes[index].funnelStageReached = 0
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
            $0.ttfbMs = nil
            $0.throughputSparkline = []
            $0.adaptiveBytes = nil
            $0.bytesDownloaded = 0
            $0.skippedDownloadDueToMultiplier = false
            $0.funnelStageReached = 0
            $0.routeVerified = nil
            $0.routeDescription = nil
            $0.routeRule = nil
            $0.errorMessage = nil
            $0.warningMessage = nil
        }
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
        if let rawProfile = defaults.string(forKey: Keys.scenarioProfile),
           let profile = ScenarioProfile(rawValue: rawProfile) {
            scenarioProfile = profile
        }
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
        defaults.set(scenarioProfile.rawValue, forKey: Keys.scenarioProfile)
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
