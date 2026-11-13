import SwiftUI
import ClashNodeSelectorCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ControllerSettings

    init(model: AppModel) {
        self.model = model
        self._draft = State(initialValue: model.settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("连接与测速设置")
                        .font(.system(size: 17, weight: .semibold))
                    Text("配置 Clash / Mihomo 控制接口与测速目标地址")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }

            Divider()

            Form {
                Section("控制接口") {
                    Picker("连接方式", selection: $draft.mode) {
                        ForEach(ControllerConnectionMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    if draft.mode == .unixSocket {
                        TextField("Unix Socket 路径（留空则自动探测）", text: $draft.unixSocketPath)
                            .textFieldStyle(.roundedBorder)
                    } else if draft.mode == .httpController {
                        TextField("HTTP 控制地址（如 127.0.0.1:9090）", text: $draft.httpAddress)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        Text("自动依次检查 Clash Verge Unix Socket、环境变量 CLASH_SOCK/CLASH_CONTROLLER 与本地 127.0.0.1:9090。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    SecureField("API Secret（未启用鉴权可留空）", text: $draft.secret)
                        .textFieldStyle(.roundedBorder)
                }

                Section("测速目标") {
                    Picker("测速源", selection: $draft.speedPreset) {
                        ForEach(SpeedTargetPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }

                    if draft.speedPreset == .custom {
                        TextField("自定义测速文件 URL（https://...）", text: $draft.customSpeedURL)
                            .textFieldStyle(.roundedBorder)
                        Text("建议使用至少 32 MB 的直连文件或 CDN 测速地址；路由校验会自动匹配该 URL 的域名。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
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
                    draft = ControllerSettings()
                }
                .buttonStyle(.bordered)

                Button("保存并重连") {
                    model.settings = draft
                    dismiss()
                    Task { await model.refresh() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
    }
}
