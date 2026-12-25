import SwiftUI
import AppKit
import ClashNodeSelectorCore

struct MenuBarContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topHeader

            Picker("场景", selection: $model.scenarioProfile) {
                ForEach(ScenarioProfile.allCases) { profile in
                    Text(profile.shortTitle).tag(profile)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            actionRow

            if let undo = model.undoSwitchState {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 11))
                    Text("已切至 \(undo.activeNode)")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("撤销") {
                        model.undoLastSwitch()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            Divider()

            nodeQuickList

            Divider()

            bottomBar
        }
        .padding(14)
        .frame(width: 376)
        .task {
            if !model.isConnected && !model.isLoading {
                await model.refresh()
            }
        }
    }

    private var topHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.isConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("Clash 节点顾问")
                        .font(.system(size: 13, weight: .semibold))
                    if let group = model.activeGroup, group.isDedicatedSubGroup {
                        Text("分流组·零打断")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                }
                Text(model.currentNodeName.isEmpty ? "未连接 Mihomo" : "当前：\(model.currentNodeName)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if !model.groups.isEmpty {
                Picker("分组", selection: Binding(
                    get: { model.activeGroupName },
                    set: { model.selectGroup($0) }
                )) {
                    ForEach(model.groups) { group in
                        Text("\(group.name) (\(group.leafCount))").tag(group.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 112)
                .disabled(model.isLoading || model.isTesting)
            }

            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("刷新节点")
            .disabled(model.isLoading || model.isTesting)
        }
    }

    private var actionRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.startSmartTestTask(singleTarget: nil)
                } label: {
                    Label("极速漏斗优选", systemImage: "bolt.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(model.isLoading || model.isTesting || !model.isConnected || model.nodes.isEmpty)

                Button {
                    model.startLatencyOnlyTask()
                } label: {
                    Label("零切流测连通", systemImage: "checkmark.shield")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(model.isLoading || model.isTesting || !model.isConnected || model.nodes.isEmpty)

                if model.isTesting || model.isLoading {
                    Button(role: .destructive) {
                        model.requestStop()
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                    .help("立即停止并恢复原节点")
                }
            }

            if model.isTesting {
                HStack(spacing: 8) {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                    if let live = model.liveSpeedMBps {
                        Text(String(format: "%.1f MB/s", live))
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var nodeQuickList: some View {
        let topNodes = Array(model.filteredNodes.prefix(7))
        if topNodes.isEmpty {
            Text(model.isConnected ? "当前策略组无直接可用节点" : "请先启动 Clash Verge 并刷新")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 24)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("「\(model.scenarioProfile.shortTitle)」Top 推荐")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.protectedHighMultiplierCount > 0 {
                        Text("已保护 \(model.protectedHighMultiplierCount) 个高倍节点")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(Array(topNodes.enumerated()), id: \.element.id) { idx, node in
                    MenuBarNodeRow(
                        rank: idx + 1,
                        node: node,
                        profile: model.scenarioProfile,
                        isCurrent: node.name == model.currentNodeName,
                        isBusy: model.isLoading || model.isTesting,
                        onSelect: { model.switchNodeInstant(node.name) }
                    )
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Text(model.statusText)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            Button("工作台") {
                openWindow(id: "workbench")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("退出") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }
}

private struct MenuBarNodeRow: View {
    let rank: Int
    let node: NodeResult
    let profile: ScenarioProfile
    let isCurrent: Bool
    let isBusy: Bool
    let onSelect: () -> Void

    private var scoreValue: Int? {
        node.score(for: profile)
    }

    private var scoreColor: Color {
        guard let s = scoreValue else { return .secondary }
        if s >= 78 { return .green }
        if s >= 55 { return .accentColor }
        return .orange
    }

    private var metricSummary: String {
        var parts: [String] = []
        if let speed = node.medianSpeed {
            parts.append(String(format: "%.1f MB/s", speed))
        }
        if let ms = node.delayMs {
            parts.append(String(format: "%.0f ms", ms))
        } else if node.isTimedOut {
            parts.append("超时")
        }
        if let bloat = node.bufferbloatDeltaMs, profile == .realtime {
            parts.append(String(format: "满载+%.0fms", bloat))
        }
        return parts.isEmpty ? node.stabilityLabel : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            if let s = scoreValue {
                Text("\(s)")
                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(scoreColor)
                    .frame(width: 28, height: 20)
                    .background(scoreColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Text(String(format: "%02d", rank))
                    .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 20)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(node.name)
                        .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let badge = node.metadata.badgeLabel {
                        Text(badge)
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(node.metadata.isLowMultiplier ? Color.green : (node.metadata.isHighMultiplier ? Color.orange : Color.secondary))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                (node.metadata.isLowMultiplier ? Color.green : (node.metadata.isHighMultiplier ? Color.orange : Color.secondary)).opacity(0.13),
                                in: Capsule()
                            )
                    }
                }
                Text(metricSummary)
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if isCurrent {
                Text("当前")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            } else {
                Button("切换", action: onSelect)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isBusy || node.isTimedOut)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isCurrent ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}
