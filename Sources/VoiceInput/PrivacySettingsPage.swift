import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PrivacySettingsPage: View {
    @State private var historyEnabled = Config.historyEnabled
    @State private var location = Config.historyStorageLocation
    @State private var status: String?
    @State private var apps = Config.sensitiveAppBundleIDs
    @State private var newBundleID = ""
    @State private var appError: String?

    var body: some View {
        Form {
            Section {
                Toggle("保存识别历史", isOn: $historyEnabled)
                    .onChange(of: historyEnabled) { Config.historyEnabled = $0 }
                Picker("存储位置", selection: $location) {
                    ForEach(HistoryStorageLocation.allCases, id: \.rawValue) { location in
                        Text(location.displayName).tag(location)
                    }
                }
                .onChange(of: location) { Config.historyStorageLocation = $0; status = "已切换目录，原有文件仍保留在原位置。" }
                Text((RecognitionHistory.historyDir.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("打开历史目录") { RecognitionHistory.openDirectory() }
                    Button("清空当前目录的历史…", role: .destructive, action: clearHistory)
                }
                if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
            } header: { Text("识别历史") } footer: {
                Text("历史文件与 AI 修正上下文独立。关闭历史保存或清空文件不会清除 AI 最近使用的上下文。")
            }
            Section {
                ForEach(apps, id: \.self) { bundleID in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(appName(bundleID))
                            Text(bundleID).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Button("移除") { saveApps(apps.filter { $0 != bundleID }) }
                    }
                }
                Button("添加应用…", action: chooseApplication)
                DisclosureGroup("手动输入 Bundle ID") {
                    HStack {
                        TextField("例如 com.1password.1password", text: $newBundleID).onSubmit(addManual)
                        Button("添加", action: addManual).disabled(newBundleID.settingsTrimmed.isEmpty)
                    }
                }
                if let appError { Text(appError).foregroundStyle(.red) }
                Button("恢复默认名单…", action: restoreDefaults)
            } header: { Text("禁止发送 AI 修正请求的应用") } footer: {
                Text("前台为这些应用时，AI 修正不会发送请求。此名单不禁用语音识别：录音仍发送给火山引擎。修改即时生效。")
            }
        }
        .formStyle(.grouped)
    }

    private func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return "未安装的应用" }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func saveApps(_ updated: [String]) {
        Config.sensitiveAppBundleIDs = updated
        apps = Config.sensitiveAppBundleIDs
        appError = nil
    }

    private func add(_ bundleID: String) {
        guard !apps.contains(bundleID) else { appError = "该应用已在名单中。"; return }
        saveApps(apps + [bundleID])
        newBundleID = ""
    }

    private func addManual() {
        let id = newBundleID.settingsTrimmed
        guard id.contains("."), !id.contains(where: { $0.isWhitespace }) else {
            appError = "请输入完整 Bundle ID，例如 com.example.app。"
            return
        }
        add(id)
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择禁止发送修正请求的应用"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier else { appError = "无法读取该应用的 Bundle ID。"; return }
        add(id)
    }

    private func restoreDefaults() {
        let alert = NSAlert()
        alert.messageText = "恢复默认敏感应用名单？"
        alert.informativeText = "你添加的应用将从名单中移除。"
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { saveApps(Config.defaultSensitiveAppBundleIDs) }
    }

    private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空识别历史？"
        alert.informativeText = "将删除当前存储位置（\(location.displayName)）中的历史记录文件。此操作不能撤销。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if RecognitionHistory.clearCurrentStorage() {
            status = "当前目录的历史已清空。"
            HistoryWindow.shared.refresh()
        } else { status = "清空失败，请查看日志。" }
    }
}
