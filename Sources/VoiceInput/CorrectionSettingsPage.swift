import AppKit
import SwiftUI

struct CorrectionSettingsPage: View {
    @ObservedObject var draft: SettingsDraft<CorrectionSettingsValues>
    @State private var enabled = Config.correctionEnabled
    @State private var quality = Config.correctionQuality
    @State private var timeout = Config.correctionTimeout
    @State private var removeFillers = Config.correctionRemoveFillers
    @State private var enableError: String?
    @State private var testing = false
    @State private var testStatus: String?
    @State private var testError = false
    @State private var cancelTest: (() -> Void)?
    @State private var testID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle("启用 AI 修正", isOn: Binding(get: { enabled }, set: setEnabled))
                    if let enableError { Text(enableError).foregroundStyle(.red) }
                } header: { Text("修正方式") } footer: {
                    Text("识别完成后，点「修正」才会发送请求。审阅原文与修正版的差异后，按回车或触发键插入。录音中也可点「修正」结束录音并开始修正。")
                }
                Section {
                    Picker("修正服务", selection: $draft.value.service) {
                        ForEach(CorrectionService.allCases, id: \.rawValue) { service in
                            Text(service.displayName).tag(service)
                        }
                    }
                    if draft.value.service.hasModelChoice {
                        Picker("质量", selection: $quality) {
                            ForEach(CorrectionQuality.allCases, id: \.rawValue) { quality in
                                Text(quality.displayName).tag(quality)
                            }
                        }
                        .onChange(of: quality) { Config.correctionQuality = $0 }
                    }
                    LabeledContent("模型", value: quality.model(for: draft.value.service))
                    SettingsSecretField(title: "API Key", text: $draft.value.apiKey, environment: "GLM_API_KEY")
                    Link("获取 \(draft.value.service.displayName) API Key", destination: URL(string: draft.value.service.credentialURL)!)
                    HStack {
                        Button(testing ? "测试中…" : "测试连接") { testConnection() }.disabled(testing)
                        if testing { ProgressView().controlSize(.small) }
                    }
                    if let testStatus {
                        Text(testStatus).foregroundStyle(testError ? Color.red : Color.secondary)
                    }
                } header: { Text("服务配置") } footer: {
                    Text("测试使用当前填写的配置和固定示例文本，可能产生少量费用；不会保存配置、启用功能或发送你的历史与词典。")
                }
                .disabled(testing)
                Section {
                    Picker("口述整理", selection: $removeFillers) {
                        Text("整理口述").tag(true)
                        Text("保留原话").tag(false)
                    }
                    .onChange(of: removeFillers) { Config.correctionRemoveFillers = $0 }
                    Stepper("修正超时：\(Int(timeout)) 秒", value: $timeout, in: 2...30, step: 1)
                        .onChange(of: timeout) { Config.correctionTimeout = $0 }
                } header: { Text("修正偏好 · 即时生效") } footer: {
                    Text("整理口述会清理迟疑、重复起头和明确的自我更正，保留原意。超时或失败后保留原文，仍由你决定是否插入。")
                }
                Section("数据使用") {
                    Text("每次修正会向所选服务商发送本次文本、最近最多 \(TextCorrector.contextLimit) 条已采纳输入（\(Int(TextCorrector.contextMaxAge / 3600)) 小时内）和专名词典。可在「历史与隐私」管理禁止发送修正请求的应用。")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            Divider()
            SettingsSaveBar(draft: draft).disabled(testing)
        }
        .onChange(of: draft.value) { _ in testStatus = nil }
        .onDisappear {
            testID = nil
            cancelTest?()
            cancelTest = nil
            testing = false
        }
    }

    private func setEnabled(_ newValue: Bool) {
        if newValue {
            guard !Config.correctionAPIKey.settingsTrimmed.isEmpty else {
                enableError = "请先保存有效的 API Key，再启用 AI 修正。"
                return
            }
            if !Config.aiCorrectionPrivacyNoticeShown {
                let alert = NSAlert()
                alert.messageText = "启用 AI 修正？"
                alert.informativeText = "每次点「修正」时，本次识别文本、最近最多 \(TextCorrector.contextLimit) 条已采纳输入和专名词典会发送给 \(Config.correctionService.displayName)。敏感应用名单中的应用不会发送修正请求。修正结果需经你审阅后才能插入。你可以随时关闭此功能。"
                alert.addButton(withTitle: "启用")
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                Config.aiCorrectionPrivacyNoticeShown = true
            }
        }
        Config.correctionEnabled = newValue
        enabled = newValue
        enableError = nil
    }

    private func testConnection() {
        guard !draft.value.apiKey.settingsTrimmed.isEmpty else {
            testStatus = "请填写 API Key。"
            testError = true
            return
        }
        testing = true
        testError = false
        testStatus = nil
        let id = UUID()
        testID = id
        let started = Date()
        let configuration = draft.value.requestConfiguration(quality: quality, timeout: timeout, removeFillers: removeFillers)
        cancelTest = TextCorrector.shared.correct(text: "帮我打开 cloud 看一下", context: ["我在用 Claude Code 写这个项目"], configuration: configuration) { result in
            guard testID == id else { return }
            testing = false
            cancelTest = nil
            switch result {
            case .success:
                testStatus = String(format: "连接成功，用时 %.1f 秒。", Date().timeIntervalSince(started))
            case .failure(let error):
                testError = true
                switch error {
                case .badStatus(let code, _) where code == 401 || code == 403:
                    testStatus = "认证失败，请检查 API Key 与服务访问权限。"
                case .network: testStatus = "无法连接服务，请检查网络。"
                default: testStatus = error.userMessage
                }
            }
        }
    }
}
