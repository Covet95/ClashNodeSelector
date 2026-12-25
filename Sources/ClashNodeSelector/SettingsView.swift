import SwiftUI
import ClashNodeSelectorCore

@MainActor
private final class SettingsDraftState: ObservableObject {
    @Published var draft: ControllerSettings

    init(initial: ControllerSettings) {
        self.draft = initial
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state: SettingsDraftState

    init(model: AppModel) {
        self.model = model
        self._state = StateObject(wrappedValue: SettingsDraftState(initial: model.settings))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("连接、测速源与流量护栏设置")
                        .font(.system(size: 17, weight: .semibold))
                    Text("配置 Mihomo 控制接口、反刷分测速源与高倍率节点流量保护")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }

            Divider()

            Form {
                Section("控制接口") {
                    Picker("连接方式", selection: $state.draft.mode) {
                        ForEach(ControllerConnectionMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    if state.draft.mode == .unixSocket {
                        TextField("Unix Socket 路径（留空则自动探测）", text: $state.draft.unixSocketPath)
                            .textFieldStyle(.roundedBorder)
                    } else if state.draft.mode == .httpController {
                        TextField("HTTP 控制地址（如 127.0.0.1:9090）", text: $state.draft.httpAddress)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        Text("自动依次检查 Clash Verge Unix Socket、环境变量 CLASH_SOCK/CLASH_CONTROLLER 与本地 127.0.0.1:9097 / 9090。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    SecureField("API Secret（未启用鉴权可留空）", text: $state.draft.secret)
                        .textFieldStyle(.roundedBorder)
                }

                Section("数据面下载测速源") {
                    Picker("测速源", selection: $state.draft.speedPreset) {
                        ForEach(SpeedTargetPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }

                    if state.draft.speedPreset == .appleCDN {
                        Text("使用 macOS 原生 networkQuality 官方测速源（mensura.cdn-apple.com），适合交叉检验机场是否对 Cloudflare 定向刷分。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else if state.draft.speedPreset == .custom {
                        TextField("自定义测速文件 URL（https://...）", text: $state.draft.customSpeedURL)
                            .textFieldStyle(.roundedBorder)
                        Text("建议使用至少 32 MB 的直连大文件或 CDN 地址；内联路由校验会自动匹配该域名。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Section("高倍率节点与流量保护") {
                    Picker("高倍率节点策略", selection: $state.draft.multiplierThreshold) {
                        ForEach(MultiplierGuardThreshold.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    Text("什么是倍率：部分机场专线标有「2x / 3倍」，代表下载 100 MB 实际扣除 200–300 MB 套餐流量。开启保护后，高倍率节点只测几 KB 的延迟与解锁，自动跳过耗流量的下载阶段。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Toggle("每次批量测速前总是弹窗确认（关闭时仅在预计超过 250 MB 时提示）", isOn: $state.draft.alwaysConfirmBeforeBatchTest)
                        .font(.system(size: 12))
                }
            }
            .formStyle(.grouped)

            HStack {
                if !model.controllerDescription.isEmpty {
                    Text("当前：\(model.controllerDescription)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("恢复默认") {
                    state.draft = ControllerSettings()
                }
                .buttonStyle(.bordered)

                Button("保存并重连") {
                    model.settings = state.draft
                    dismiss()
                    Task { await model.refresh() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560, height: 530)
    }
}
