import SwiftUI

struct RecognitionSettingsPage: View {
    @ObservedObject var draft: SettingsDraft<ASRSettingsValues>
    @State private var mode = Config.asrMode

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("App ID", text: $draft.value.appID)
                        .disabled(SettingsEnvironment.overrides("VOLC_APP_ID"))
                    if SettingsEnvironment.overrides("VOLC_APP_ID") {
                        Text("App ID 由环境变量 VOLC_APP_ID 提供。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    SettingsSecretField(title: "Access Token", text: $draft.value.token, environment: "VOLC_ACCESS_TOKEN")
                    Link("打开火山引擎语音控制台", destination: URL(string: "https://console.volcengine.com/speech/app")!)
                } header: { Text("服务凭证") } footer: {
                    Text("修改凭证后点击保存。凭证保存在本机。")
                }
                Section {
                    Picker("识别模式", selection: $mode) {
                        ForEach(ASRMode.allCases, id: \.rawValue) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .onChange(of: mode) { Config.asrMode = $0 }
                } header: { Text("识别") } footer: { Text("模式切换立即保存，从下次识别起使用。") }
                Section {
                    DisclosureGroup("高级配置") {
                        TextField("Resource ID", text: $draft.value.resourceID)
                        TextField("热词表 ID（可选）", text: $draft.value.boostingID)
                            .disabled(SettingsEnvironment.overrides("VOLC_BOOSTING_TABLE_ID"))
                        if SettingsEnvironment.overrides("VOLC_BOOSTING_TABLE_ID") {
                            Text("热词表 ID 由环境变量 VOLC_BOOSTING_TABLE_ID 提供。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("热词表在火山引擎控制台创建和编辑，此处仅填写 ID。它与 AI 修正使用的专名词典相互独立。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            SettingsSaveBar(draft: draft)
        }
    }
}
