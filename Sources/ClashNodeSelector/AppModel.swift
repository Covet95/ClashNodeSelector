import SwiftUI

enum ConfirmationAction {
    case smartTest
    case switchNode(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var coreVersion = "未连接"
    @Published var isConnected = false
    @Published var isLoading = false
    @Published var isTesting = false
    @Published var progress = 0.0
    @Published var statusText = "正在连接 Clash Verge…"
    @Published var groups: [ProxyGroup] = []
    @Published var nodes: [NodeResult] = []
    @Published var activeGroupName = ""
    @Published var proxyAddress = ""
    @Published var candidateLimit = 5
    @Published var sortMode: SortMode = .speed
    @Published var searchText = ""
    @Published var showConfirmation = false
    @Published var confirmationAction: ConfirmationAction?
    @Published var showError = false
    @Published var errorMessage = ""

    private let client = MihomoClient()
    private var stopRequested = false

    var activeGroup: ProxyGroup? {
        groups.first(where: { $0.name == activeGroupName })
    }

    var currentNodeName: String {
        activeGroup?.current ?? ""
    }

    var latencyTested: Bool {
        nodes.contains { $0.delayMs != nil }
    }

    var availableCount: Int {
        nodes.filter(\.isAvailable).count
    }

    var testedSpeedCount: Int {
        nodes.filter { $0.singleMedianSpeed != nil && $0.routeVerified == true }.count
    }

    var bestNode: NodeResult? {
        nodes
            .filter { $0.routeVerified == true && $0.medianSpeed != nil }
            .max { ($0.medianSpeed ?? 0) < ($1.medianSpeed ?? 0) }
    }

    var medianLatency: Double? {
        let values = nodes.compactMap(\.delayMs).filter { $0 > 0 }.sorted()
        guard !values.isEmpty else { return nil }
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2
        }
        return values[middle]
    }

    var estimatedMaxTrafficMB: Int {
        candidateLimit * 97
    }

    var filteredNodes: [NodeResult] {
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
            return filtered.sorted {
                ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity)
            }
        case .stability:
            return filtered.sorted {
                if $0.spreadPercent != $1.spreadPercent {
                    return ($0.spreadPercent ?? .infinity) < ($1.spreadPercent ?? .infinity)
                }
                return ($0.jitterMs ?? .infinity) < ($1.jitterMs ?? .infinity)
            }
        }
    }

    var confirmationTitle: String {
        switch confirmationAction {
        case .smartTest:
            return "开始智能测速？"
        case .switchNode:
            return "确认切换节点？"
        case nil:
            return "请确认操作"
        }
    }

    var confirmationButtonTitle: String {
        switch confirmationAction {
        case .smartTest: return "开始测速"
        case .switchNode: return "确认切换"
        case nil: return "确定"
        }
    }

    var confirmationMessage: String {
        switch confirmationAction {
        case .smartTest:
            return """
            先对全部 \(nodes.count) 个节点做延迟筛选，再对前 \(candidateLimit) 个候选节点逐一测试：
            • 验证测速流量确实经过目标节点
            • 追加两次延迟采样，计算抖动
            • 1 MB 预热后，自适应下载两轮（每轮最多 32 MB）
            • 4 路并发下载，比较聚合吞吐量

            本轮最多约 \(estimatedMaxTrafficMB) MB 下载流量，实际通常更少。测速会临时切换当前出站组，结束后自动恢复原节点。
            """
        case .switchNode(let name):
            return "将把当前出站组 \(activeGroupName) 切换到「\(name)」。这会立即影响经过 Clash 的网络连接。"
        case nil:
            return ""
        }
    }

    func refresh() async {
        guard !isLoading, !isTesting else { return }
        isLoading = true
        statusText = "正在读取 Clash 节点…"
        defer { isLoading = false }

        do {
            let snapshot = try await client.fetchSnapshot()
            let previous = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
            nodes = snapshot.nodes.map { descriptor in
                var result = previous[descriptor.name]
                    ?? NodeResult(name: descriptor.name, type: descriptor.type)
                result.type = descriptor.type
                return result
            }
            groups = snapshot.groups
            activeGroupName = snapshot.activeGroupName
            proxyAddress = snapshot.proxyAddress
            coreVersion = snapshot.version
            isConnected = true
            statusText = "已连接 · \(snapshot.nodes.count) 个节点 · 当前出站组 \(snapshot.activeGroupName)"
        } catch {
            isConnected = false
            coreVersion = "未连接"
            statusText = "无法连接 Clash Verge"
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    func askForSmartTest() {
        guard isConnected, !nodes.isEmpty else {
            errorMessage = "请先连接 Clash Verge 并刷新节点"
            showError = true
            return
        }
        confirmationAction = .smartTest
        showConfirmation = true
    }

    func askToSwitch(_ nodeName: String) {
        confirmationAction = .switchNode(nodeName)
        showConfirmation = true
    }

    func confirmAction() {
        let action = confirmationAction
        showConfirmation = false
        switch action {
        case .smartTest:
            Task { await runSmartTest() }
        case .switchNode(let name):
            Task { await switchNode(name) }
        case nil:
            break
        }
    }

    func runLatencyOnly() async {
        guard !isLoading, !isTesting, let group = activeGroup else { return }
        isLoading = true
        statusText = "正在测试 \(nodes.count) 个节点的延迟…"
        defer { isLoading = false }

        do {
            let delays = try await client.testAllDelays(in: group.name)
            for index in nodes.indices {
                nodes[index].delayMs = delays[nodes[index].name]
                nodes[index].latencySamples = delays[nodes[index].name].map { [$0] } ?? []
            }
            statusText = "延迟测试完成 · 可用 \(availableCount)/\(nodes.count)"
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            statusText = "延迟测试失败"
        }
    }

    func runSmartTest() async {
        guard !isLoading, !isTesting, let group = activeGroup else { return }
        isTesting = true
        stopRequested = false
        progress = 0
        statusText = "第一阶段：筛选全部节点延迟…"

        defer {
            isTesting = false
            progress = 0
        }

        var stopMessage: String?
        do {
            let delays = try await client.testAllDelays(in: group.name)
            for index in nodes.indices {
                let delay = delays[nodes[index].name]
                nodes[index].delayMs = delay
                nodes[index].latencySamples = delay.map { [$0] } ?? []
                nodes[index].speedSamples = []
                nodes[index].parallelSpeed = nil
                nodes[index].adaptiveBytes = nil
                nodes[index].bytesDownloaded = 0
                nodes[index].routeVerified = nil
                nodes[index].routeDescription = nil
                nodes[index].errorMessage = nil
                nodes[index].warningMessage = nil
            }

            let candidates = nodes
                .filter { ($0.delayMs ?? 0) > 0 }
                .sorted { ($0.delayMs ?? .infinity) < ($1.delayMs ?? .infinity) }
                .prefix(candidateLimit)

            guard !candidates.isEmpty else {
                statusText = "没有找到可用节点，请检查订阅或网络"
                return
            }

            let originalNode = try await client.currentSelection(group: group.name)
            updateGroupSelection(originalNode)
            let candidateList = Array(candidates)

            for (index, candidate) in candidateList.enumerated() {
                if stopRequested { break }

                let observed = try await client.currentSelection(group: group.name)
                if observed != originalNode {
                    stopRequested = true
                    stopMessage = "检测到你在 Clash 中手动切换了节点，已停止测速并保留你的选择"
                    break
                }

                statusText = "第二阶段：验证路由 \(index + 1)/\(candidateList.count) · \(candidate.name)"
                var routePassed = false

                do {
                    if candidate.name != originalNode {
                        try await client.selectNode(candidate.name, in: group.name)
                        updateGroupSelection(candidate.name)
                        try await Task.sleep(nanoseconds: 300_000_000)
                    }

                    let selected = try await client.currentSelection(group: group.name)
                    guard selected == candidate.name else {
                        throw MihomoError.invalidResponse("节点切换后，Mihomo 返回的当前节点与候选节点不一致")
                    }

                    let route = try await client.verifyRoute(for: candidate.name, through: proxyAddress)
                    routePassed = true
                    updateNode(candidate.name) {
                        $0.routeVerified = true
                        $0.routeDescription = route.chains.joined(separator: " → ")
                    }

                    statusText = "第三阶段：延迟与抖动 \(index + 1)/\(candidateList.count) · \(candidate.name)"
                    var latencySamples = [delays[candidate.name] ?? 0].filter { $0 > 0 }
                    for _ in 0..<2 {
                        if stopRequested { break }
                        if let delay = try? await client.testNodeDelay(candidate.name) {
                            latencySamples.append(delay)
                        }
                    }
                    updateNode(candidate.name) {
                        $0.latencySamples = latencySamples
                        if !latencySamples.isEmpty {
                            $0.delayMs = median(latencySamples)
                        }
                    }

                    if !stopRequested {
                        statusText = "第四阶段：自适应下载与并发测试 \(index + 1)/\(candidateList.count) · \(candidate.name)"
                        let speed = try await client.adaptiveSpeedTest(throughProxy: proxyAddress)
                        updateNode(candidate.name) {
                            $0.speedSamples = speed.sampleSpeeds
                            $0.parallelSpeed = speed.parallelSpeed
                            $0.adaptiveBytes = speed.adaptiveBytes
                            $0.bytesDownloaded = speed.totalBytes
                            $0.warningMessage = speed.parallelError
                        }
                    }
                } catch {
                    updateNode(candidate.name) {
                        $0.routeVerified = routePassed ? true : false
                        $0.errorMessage = error.localizedDescription
                    }
                }

                do {
                    let current = try await client.currentSelection(group: group.name)
                    if current == candidate.name && current != originalNode {
                        try await client.selectNode(originalNode, in: group.name)
                        updateGroupSelection(originalNode)
                        try await Task.sleep(nanoseconds: 250_000_000)
                    } else if current != originalNode {
                        stopRequested = true
                        stopMessage = "检测到外部节点切换，已停止测速并保留当前选择"
                    }

                    let verified = try await client.currentSelection(group: group.name)
                    if verified != originalNode && !stopRequested {
                        stopRequested = true
                        stopMessage = "无法确认原节点已恢复，请在 Clash Verge 中检查当前选择"
                    }
                } catch {
                    do {
                        try await client.selectNode(originalNode, in: group.name)
                        updateGroupSelection(originalNode)
                        stopMessage = "测速期间连接异常，已尝试恢复原节点"
                    } catch {
                        errorMessage = "自动恢复原节点失败：\(error.localizedDescription)"
                        showError = true
                        stopMessage = "原节点恢复失败，请在 Clash Verge 中手动检查"
                    }
                    stopRequested = true
                }

                progress = Double(index + 1) / Double(candidateList.count)
                if stopRequested { break }
            }

            if stopRequested {
                statusText = stopMessage ?? "测速已停止 · 已尽力恢复原节点"
            } else {
                statusText = "智能测速完成 · 路由验证通过 \(testedSpeedCount)/\(candidateList.count) 个 · 已恢复原节点"
            }
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            statusText = "智能测速失败"
        }
    }

    func requestStop() {
        stopRequested = true
        statusText = "正在停止：当前请求结束后恢复原节点…"
    }

    func switchNode(_ name: String) async {
        guard let group = activeGroup else { return }
        do {
            try await client.selectNode(name, in: group.name)
            updateGroupSelection(name)
            statusText = "已切换到 \(name)"
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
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
}
