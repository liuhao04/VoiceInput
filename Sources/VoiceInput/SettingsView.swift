import AppKit
import AVFoundation
import SwiftUI
import ServiceManagement

private struct HistorySettingsSection: View {
    @Binding var historyEnabled: Bool
    @Binding var historyStorageLocation: HistoryStorageLocation
    @Binding var historyStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("识别历史")
                .font(.system(size: 13, weight: .bold))

            Toggle("保存识别历史", isOn: $historyEnabled)
                .toggleStyle(.checkbox)
                .onChange(of: historyEnabled) { newValue in
                    Config.historyEnabled = newValue
                    historyStatus = newValue ? "历史记录已开启" : "历史记录已关闭"
                    Log.log("[Settings] 历史记录已\(newValue ? "开启" : "关闭")")
                }

            HStack(spacing: 8) {
                Text("存储位置:")
                    .font(.system(size: 12))
                Picker("", selection: $historyStorageLocation) {
                    ForEach(HistoryStorageLocation.allCases, id: \.rawValue) { location in
                        Text(location.displayName).tag(location)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 180)
                .onChange(of: historyStorageLocation) { newValue in
                    Config.historyStorageLocation = newValue
                    historyStatus = "历史目录已切换到 \(newValue.displayName)"
                    Log.log("[Settings] 历史目录已切换到 \(newValue.rawValue)")
                }
                Spacer()
            }

            Text(shortenPath(RecognitionHistory.historyDir.path))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 8) {
                Button("打开历史目录") { openHistoryDirectory() }
                    .controlSize(.small)
                Button("清空历史") { confirmClearHistory() }
                    .controlSize(.small)
                Spacer()
                if let status = historyStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.leading, 4)
    }

    private func shortenPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func openHistoryDirectory() {
        RecognitionHistory.openDirectory()
        historyStatus = "已打开历史目录"
    }

    private func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空识别历史？"
        alert.informativeText = "将删除当前存储位置（\(historyStorageLocation.displayName)）中的历史记录文件。此操作不能撤销。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if RecognitionHistory.clearCurrentStorage() {
            historyStatus = "历史已清空"
            HistoryWindow.shared.refresh()
        } else {
            historyStatus = "清空失败，请查看日志"
        }
    }
}

/// SwiftUI 设置界面，通过 NSHostingView 嵌入 NSWindow
struct SettingsView: View {
    // MARK: - State

    @State private var triggerKeys: Set<TriggerKey> = Config.triggerKeys
    @State private var triggerActivation: TriggerActivation = Config.triggerActivation
    @State private var customBindings: [HotkeyBinding] = Config.customTriggerBindings
    @State private var pendingNewCustomBinding: HotkeyBinding? = nil
    @State private var pasteLastBinding: HotkeyBinding? = Config.pasteLastHotkey
    @State private var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    @State private var historyEnabled: Bool = Config.historyEnabled
    @State private var historyStorageLocation: HistoryStorageLocation = Config.historyStorageLocation
    @State private var historyStatus: String? = nil

    @State private var volcAppId: String = Config.volcAppId
    @State private var volcAccessToken: String = Config.volcAccessToken
    @State private var volcResourceId: String = Config.volcResourceId
    @State private var asrMode: ASRMode = Config.asrMode
    @State private var boostingTableId: String = Config.boostingTableId

    @State private var correctionEnabled: Bool = Config.correctionEnabled
    @State private var correctionService: CorrectionService = Config.correctionService
    @State private var correctionQuality: CorrectionQuality = Config.correctionQuality
    @State private var correctionAPIKey: String = Config.correctionAPIKey
    @State private var correctionTimeout: Double = Config.correctionTimeout
    @State private var correctionRemoveFillers: Bool = Config.correctionRemoveFillers
    @State private var correctionSaveStatus: String? = nil
    @State private var correctionStatusIsError: Bool = false
    @State private var correctionTesting: Bool = false

    @State private var sensitiveApps: [String] = Config.sensitiveAppBundleIDs
    @State private var newSensitiveApp: String = ""
    @State private var selectedSensitiveApp: String? = nil

    @State private var properNouns: [String] = Config.properNouns
    @State private var newProperNoun: String = ""
    @State private var selectedProperNoun: String? = nil
    @State private var properNounError: String? = nil
    @State private var showForcedReplace: Bool = false

    @State private var replaceRulesFilePath: String = Config.replaceRulesFilePath
    @State private var replaceRules: [ReplaceRule] = TextReplacer.shared.rules
    @State private var selectedRuleIndex: Int? = nil
    @State private var editingRuleFrom: [Int: String] = [:]
    @State private var editingRuleTo: [Int: String] = [:]

    @State private var accessibilityTrusted: Bool = AXIsProcessTrusted()
    @State private var microphoneStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    /// 设置窗口开着时每 2 秒刷新一次权限显示：用户在系统设置里打开开关后回来就该看到变化
    private let permissionRefreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    @State private var selectedTab: Int = 0
    @State private var showingAddRule = false
    @State private var newRuleFrom = ""
    @State private var newRuleTo = ""
    @State private var validationError: String? = nil

    var onClose: (() -> Void)? = nil
    var onPasteLastHotkeyChanged: (() -> Void)? = nil
    var onCustomTriggerBindingsChanged: (() -> Void)? = nil
    var initialTab: Int = 0

    private let labelWidth: CGFloat = 120

    // MARK: - Body

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }
                .tag(0)
            asrConfigTab
                .tabItem { Label("语音识别", systemImage: "mic") }
                .tag(1)
            replaceTab
                .tabItem { Label("专名词典", systemImage: "character.book.closed") }
                .tag(2)
            correctionTab
                .tabItem { Label("AI 修正", systemImage: "wand.and.stars") }
                .tag(3)
        }
        .frame(width: 560, height: 520)
        .onAppear { selectedTab = initialTab }
        .sheet(isPresented: $showingAddRule) {
            addRuleSheet
        }
    }

    // MARK: - Tab 1: 通用

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 权限状态常驻在最上面：快捷键不响应时，第一眼就该看到"辅助功能没给"，
                // 而不是去反复换触发键（1.1.0 事故）。
                sectionHeader("权限")
                permissionRow(
                    ok: accessibilityTrusted,
                    text: PermissionStatusText.accessibility(trusted: accessibilityTrusted),
                    hint: accessibilityTrusted ? nil : PermissionStatusText.accessibilityHint,
                    settingsURL: PermissionSettingsURL.accessibility
                )
                permissionRow(
                    ok: microphoneStatus == .authorized,
                    text: PermissionStatusText.microphone(status: microphoneStatus),
                    hint: nil,
                    settingsURL: microphoneStatus == .notDetermined ? nil : PermissionSettingsURL.microphone
                )

                Divider()

                // 开机自启动
                sectionHeader("启动")
                Toggle("开机自启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { newValue in
                        toggleLaunchAtLogin(newValue)
                    }
                    .padding(.leading, 4)

                Divider()

                // 触发键
                HStack {
                    sectionHeader("触发键（单独按下触发语音输入）")
                    Spacer()
                    Picker("", selection: $triggerActivation) {
                        ForEach(TriggerActivation.allCases, id: \.rawValue) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 90)
                    .onChange(of: triggerActivation) { newValue in
                        Config.triggerActivation = newValue
                        Log.log("[Settings] 触发方式已更新: \(newValue.displayName)")
                    }
                }

                LazyVGrid(columns: [
                    GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())
                ], alignment: .leading, spacing: 6) {
                    ForEach(TriggerKey.allCases, id: \.rawValue) { key in
                        Toggle(key.displayName, isOn: Binding(
                            get: { triggerKeys.contains(key) },
                            set: { isOn in
                                if isOn {
                                    triggerKeys.insert(key)
                                } else if triggerKeys.count > 1 || !customBindings.isEmpty {
                                    triggerKeys.remove(key)
                                }
                                Config.triggerKeys = triggerKeys
                                Log.log("[Settings] 触发键已更新: \(triggerKeys.map { $0.displayName })")
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
                .padding(.leading, 4)

                // 自定义触发键：内联录入（支持单修饰键或组合键如 ⌘⇧A）
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("自定义触发键:").font(.system(size: 12))
                        HotkeyRecorderView(
                            binding: $pendingNewCustomBinding,
                            mode: .trigger,
                            placeholder: "点击录入（单修饰键或组合键）",
                            onChange: { commitPendingCustomBinding() }
                        )
                        Spacer()
                    }
                    if !customBindings.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(customBindings.enumerated()), id: \.offset) { idx, b in
                                HStack(spacing: 2) {
                                    Text(b.displayName).font(.system(size: 12))
                                    Button(action: { removeCustomBinding(at: idx) }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12))
                                .cornerRadius(4)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.leading, 4)

                // 使用提示
                (Text("ℹ️ 若常有误触发，切换到\"双击\"。") +
                 Text("macOS 系统偏好「键盘 → 听写」可能把 fn 双击设为系统听写快捷键 —— 若冲突请在系统偏好关闭听写快捷键。")
                    .foregroundColor(.secondary))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)

                Divider()

                // 全局快捷键
                sectionHeader("全局快捷键")
                HStack(spacing: 10) {
                    Text("粘贴最后识别结果：").font(.system(size: 12))
                    HotkeyRecorderView(
                        binding: $pasteLastBinding,
                        mode: .combo,
                        placeholder: "未设置（点击录入）",
                        onChange: { savePasteLastHotkey() }
                    )
                    if pasteLastBinding != nil {
                        Button("清除") {
                            pasteLastBinding = nil
                            savePasteLastHotkey()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.leading, 4)

                Divider()

                HistorySettingsSection(
                    historyEnabled: $historyEnabled,
                    historyStorageLocation: $historyStorageLocation,
                    historyStatus: $historyStatus
                )

                Spacer(minLength: 12)
            }
            .padding(24)
        }
        .onAppear { refreshPermissionStatus() }
        .onReceive(permissionRefreshTimer) { _ in refreshPermissionStatus() }
        .onReceive(NotificationCenter.default.publisher(for: .accessibilityPermissionChanged)) { _ in
            refreshPermissionStatus()
        }
    }

    private func refreshPermissionStatus() {
        accessibilityTrusted = AXIsProcessTrusted()
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    @ViewBuilder
    private func permissionRow(ok: Bool, text: String, hint: String?, settingsURL: URL?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundColor(ok ? .secondary : .orange)
                Text(text).font(.system(size: 12))
                Spacer()
                if !ok, let url = settingsURL {
                    Button("打开系统设置") {
                        if url == PermissionSettingsURL.accessibility, !AXIsProcessTrusted() {
                            // 带 prompt 调用让 tccd 把本 app 登记进列表，否则面板里找不到它
                            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                            _ = AXIsProcessTrustedWithOptions(options)
                        }
                        NSWorkspace.shared.open(url)
                    }
                    .controlSize(.small)
                }
            }
            if let hint = hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 4)
    }

    private func commitPendingCustomBinding() {
        guard let b = pendingNewCustomBinding else { return }
        let isDuplicate: Bool
        if b.deviceFlag != 0 {
            isDuplicate = customBindings.contains { $0.deviceFlag == b.deviceFlag }
        } else {
            isDuplicate = customBindings.contains { $0.keyCode == b.keyCode && $0.modifiers == b.modifiers }
        }
        if !isDuplicate {
            customBindings.append(b)
            Config.customTriggerBindings = customBindings
            onCustomTriggerBindingsChanged?()
            Log.log("[Settings] 添加自定义触发键: \(b.displayName)")
        }
        pendingNewCustomBinding = nil
    }

    private func removeCustomBinding(at idx: Int) {
        guard idx < customBindings.count else { return }
        let removed = customBindings.remove(at: idx)
        Config.customTriggerBindings = customBindings
        onCustomTriggerBindingsChanged?()
        Log.log("[Settings] 移除自定义触发键: \(removed.displayName)")
    }

    private func savePasteLastHotkey() {
        Config.pasteLastHotkey = pasteLastBinding
        onPasteLastHotkeyChanged?()
        Log.log("[Settings] 粘贴最后识别结果快捷键已更新: \(pasteLastBinding?.displayName ?? "(清除)")")
    }

    // MARK: - Tab 2: 语音识别配置

    private var asrConfigTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("火山引擎 ASR 配置")

            VStack(spacing: 10) {
                formRow("App ID:", text: $volcAppId)
                formRow("Access Token:", text: $volcAccessToken)
                formRow("Resource ID:", text: $volcResourceId)
                HStack(spacing: 8) {
                    Text("识别模式:")
                        .frame(width: labelWidth, alignment: .trailing)
                    Picker("", selection: $asrMode) {
                        ForEach(ASRMode.allCases, id: \.rawValue) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                formRow("热词表 ID:", text: $boostingTableId)
            }

            // 凭证来源与热词说明
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text("凭证从")
                    Link("火山引擎语音控制台",
                         destination: URL(string: "https://console.volcengine.com/speech/app")!)
                    Text("获取。")
                }
                Text("热词表需在火山引擎控制台的「热词管理」中创建，本应用目前仅接收 ID，暂不提供 App 内创建/编辑。")
                    .foregroundColor(.secondary)
            }
            .font(.caption)

            Spacer()

            // 保存按钮
            HStack {
                if let error = validationError {
                    Text(error)
                        .foregroundColor(.red)
                        .font(.caption)
                }
                Spacer()
                Button("保存") {
                    save()
                }
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(24)
    }

    // MARK: - Tab 3: 专名词典（含折叠起来的强制替换）

    private var replaceTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            properNounSection

            Divider()

            DisclosureGroup(isExpanded: $showForcedReplace) {
                forcedReplaceSection
                    .padding(.top, 8)
            } label: {
                Text("高级：强制替换")
                    .font(.system(size: 13, weight: .bold))
            }
        }
        .padding(24)
    }

    /// 专名词典：只列词、不列映射。
    /// 词典告诉模型"这些词存在于这个人的世界里"，由模型按语境判断该不该用；
    /// 下面的强制替换是无条件的，源词在别的语境也合法时会误伤。
    private var properNounSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("专名词典")

            Text("你自己的专有名词，比如项目名、人名、作品名、专用术语。AI 修正时会连同最近 \(TextCorrector.contextLimit) 条输入一起交给模型，\n模型按语境判断该不该用，不会强行替换。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("输入一个专有名词后回车添加", text: $newProperNoun)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addProperNoun() }
                Button("添加") { addProperNoun() }
                    .controlSize(.small)
                    .disabled(newProperNoun.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let err = properNounError {
                Text(err).font(.caption).foregroundColor(.red)
            }

            List(selection: $selectedProperNoun) {
                ForEach(properNouns, id: \.self) { noun in
                    Text(noun)
                        .font(.system(size: 12))
                        .tag(noun)
                }
            }
            .listStyle(.plain)
            .frame(minHeight: 160)
            .border(Color(nsColor: .separatorColor), width: 0.5)

            HStack(spacing: 8) {
                Button("删除") { deleteSelectedProperNoun() }
                    .controlSize(.small)
                    .disabled(selectedProperNoun == nil)
                Spacer()
                Text("\(properNouns.count) 个")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func addProperNoun() {
        let word = newProperNoun.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        guard !properNouns.contains(word) else {
            properNounError = "「\(word)」已经在词典里了"
            return
        }
        properNounError = nil
        var updated = properNouns
        updated.append(word)
        Config.properNouns = updated
        properNouns = Config.properNouns
        newProperNoun = ""
        Log.log("[Settings] 专名词典添加「\(word)」，现有 \(properNouns.count) 个")
    }

    private func deleteSelectedProperNoun() {
        guard let word = selectedProperNoun else { return }
        Config.properNouns = properNouns.filter { $0 != word }
        properNouns = Config.properNouns
        selectedProperNoun = nil
        properNounError = nil
        Log.log("[Settings] 专名词典删除「\(word)」，现有 \(properNouns.count) 个")
    }

    /// 敏感应用黑名单（产品方案 §6.4 第 3 条）：前台是列表里的 app 时，AI 修正一律不发请求。
    /// 用 bundle id 而不是 app 名——名字可能重名或本地化，bundle id 是 macOS 权威标识。
    private var sensitiveAppSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("敏感应用（不发送修正请求）")

            Text("前台是这些应用时，点「修正」不会发出任何请求——不是发了再丢弃结果，是根本不发。用 Bundle ID 而不是应用名字判断，例如 1Password 是 com.1password.1password（可在「关于本机」或 Finder 里应用的「显示简介」中查看）。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("输入 Bundle ID 后回车添加，例如 com.1password.1password", text: $newSensitiveApp)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addSensitiveApp() }
                Button("添加") { addSensitiveApp() }
                    .controlSize(.small)
                    .disabled(newSensitiveApp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            List(selection: $selectedSensitiveApp) {
                ForEach(sensitiveApps, id: \.self) { bundleID in
                    Text(bundleID)
                        .font(.system(size: 12, design: .monospaced))
                        .tag(bundleID)
                }
            }
            .listStyle(.plain)
            .frame(minHeight: 100)
            .border(Color(nsColor: .separatorColor), width: 0.5)

            HStack(spacing: 8) {
                Button("删除") { deleteSelectedSensitiveApp() }
                    .controlSize(.small)
                    .disabled(selectedSensitiveApp == nil)
                Button("恢复默认名单") { restoreDefaultSensitiveApps() }
                    .controlSize(.small)
                Spacer()
                Text("\(sensitiveApps.count) 个")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func addSensitiveApp() {
        let bundleID = newSensitiveApp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty, !sensitiveApps.contains(bundleID) else {
            newSensitiveApp = ""
            return
        }
        var updated = sensitiveApps
        updated.append(bundleID)
        Config.sensitiveAppBundleIDs = updated
        sensitiveApps = Config.sensitiveAppBundleIDs
        newSensitiveApp = ""
        Log.log("[Settings] 敏感应用名单添加「\(bundleID)」，现有 \(sensitiveApps.count) 个")
    }

    private func deleteSelectedSensitiveApp() {
        guard let bundleID = selectedSensitiveApp else { return }
        Config.sensitiveAppBundleIDs = sensitiveApps.filter { $0 != bundleID }
        sensitiveApps = Config.sensitiveAppBundleIDs
        selectedSensitiveApp = nil
        Log.log("[Settings] 敏感应用名单删除「\(bundleID)」，现有 \(sensitiveApps.count) 个")
    }

    private func restoreDefaultSensitiveApps() {
        Config.sensitiveAppBundleIDs = Config.defaultSensitiveAppBundleIDs
        sensitiveApps = Config.sensitiveAppBundleIDs
        selectedSensitiveApp = nil
        Log.log("[Settings] 敏感应用名单已恢复默认（\(sensitiveApps.count) 个）")
    }

    private var forcedReplaceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("对识别结果做无条件的字符串替换，在 AI 修正之前执行。\n⚠️ 源词在别的语境里也合法时会误伤（比如 cloud→claude 会把你真想说的 cloud 也改掉）。\n能交给专名词典的就别写在这里。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // 文件路径行
            HStack(spacing: 8) {
                Text("规则文件:")
                    .frame(width: 70, alignment: .trailing)
                Text(replaceRulesFilePath.isEmpty ? "未选择" : shortenPath(replaceRulesFilePath))
                    .foregroundColor(.secondary)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("选择文件") { chooseReplaceFile() }
                    .controlSize(.small)
                Button("新建") { createReplaceFile() }
                    .controlSize(.small)
            }

            // 规则列表（支持选中编辑）
            HStack(spacing: 0) {
                // 表头
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Text("原词")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                        Divider().frame(height: 20)
                        Text("替换为")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    Divider()

                    // 规则行列表
                    List(selection: Binding(
                        get: { selectedRuleIndex },
                        set: { newIndex in
                            commitEditingRule()
                            selectedRuleIndex = newIndex
                            if let idx = newIndex, idx < replaceRules.count {
                                editingRuleFrom[idx] = replaceRules[idx].from
                                editingRuleTo[idx] = replaceRules[idx].to
                            }
                        }
                    )) {
                        ForEach(indexedRules) { item in
                            HStack(spacing: 0) {
                                if selectedRuleIndex == item.id {
                                    TextField("原词", text: Binding(
                                        get: { editingRuleFrom[item.id] ?? item.rule.from },
                                        set: { editingRuleFrom[item.id] = $0 }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12))
                                    .frame(maxWidth: .infinity)
                                    .padding(.trailing, 4)

                                    TextField("替换为", text: Binding(
                                        get: { editingRuleTo[item.id] ?? item.rule.to },
                                        set: { editingRuleTo[item.id] = $0 }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12))
                                    .frame(maxWidth: .infinity)
                                } else {
                                    Text(item.rule.from)
                                        .font(.system(size: 12))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.trailing, 4)
                                    Text(item.rule.to)
                                        .font(.system(size: 12))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .tag(item.id)
                            .padding(.vertical, 2)
                        }
                    }
                    .listStyle(.plain)
                }
                .border(Color(nsColor: .separatorColor), width: 0.5)

                // 排序按钮（右侧竖排）
                VStack(spacing: 4) {
                    Button(action: { moveRuleUp() }) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .disabled(selectedRuleIndex == nil || selectedRuleIndex == 0)

                    Button(action: { moveRuleDown() }) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .disabled(selectedRuleIndex == nil || selectedRuleIndex == replaceRules.count - 1)
                }
                .padding(.leading, 6)
            }

            HStack(spacing: 8) {
                Button("添加") {
                    if replaceRulesFilePath.isEmpty {
                        validationError = "请先选择或新建规则文件"
                    } else {
                        newRuleFrom = ""
                        newRuleTo = ""
                        showingAddRule = true
                    }
                }
                .controlSize(.small)
                Button("删除") {
                    deleteSelectedRule()
                }
                .controlSize(.small)
                .disabled(selectedRuleIndex == nil)

                Spacer()

                if let error = validationError {
                    Text(error)
                        .foregroundColor(.red)
                        .font(.caption)
                }
            }
        }
    }

    // MARK: - Subviews

    // MARK: - Tab 4: AI 修正

    private var correctionTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionHeader("AI 修正")

                Toggle("启用 AI 修正", isOn: $correctionEnabled)
                    .padding(.leading, 4)

                Text("单击触发键 = 精修模式，识别结果经大模型修正错别字、专有名词，并按语义分段后再粘贴。\n开始录音后 0.5 秒内再点一次触发键 = 本次降为快速模式，直接粘贴不做修正。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)

                Divider()

                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text("修正服务:")
                            .frame(width: labelWidth, alignment: .trailing)
                        Picker("", selection: $correctionService) {
                            ForEach(CorrectionService.allCases, id: \.rawValue) { s in
                                Text(s.displayName).tag(s)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: correctionService) { _ in
                        correctionAPIKey = Config.correctionAPIKey
                    }

                    // 只有真正提供多个模型的服务商才显示档位选择。
                    // GLM 目前只有一个可用模型，摆三个档位是假选择。
                    if correctionService.hasModelChoice {
                        HStack(spacing: 8) {
                            Text("质量档:")
                                .frame(width: labelWidth, alignment: .trailing)
                            Picker("", selection: $correctionQuality) {
                                ForEach(CorrectionQuality.allCases, id: \.rawValue) { q in
                                    Text(q.displayName).tag(q)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 240, alignment: .leading)
                            Text(correctionQuality.model(for: correctionService))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("模型:")
                                .frame(width: labelWidth, alignment: .trailing)
                            Text(correctionQuality.model(for: correctionService))
                                .font(.system(size: 12, design: .monospaced))
                            Spacer()
                        }
                    }

                    formRow("API Key:", text: $correctionAPIKey)

                    HStack(spacing: 8) {
                        Text("口语赘词:")
                            .frame(width: labelWidth, alignment: .trailing)
                        Picker("", selection: $correctionRemoveFillers) {
                            Text("清理").tag(true)
                            Text("保留原话").tag(false)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 180, alignment: .leading)
                        Text("去掉口头禅、语气词、说话时的自我打断")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }

                    HStack(spacing: 8) {
                        Text("修正超时:")
                            .frame(width: labelWidth, alignment: .trailing)
                        Stepper(
                            value: $correctionTimeout,
                            in: 2...15,
                            step: 1
                        ) {
                            Text("\(Int(correctionTimeout)) 秒")
                                .font(.system(size: 12, design: .monospaced))
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        Text("超时后放弃修正，直接粘贴原文")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }

                Divider()

                sensitiveAppSection

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("API Key 从")
                        Link("智谱开放平台", destination: URL(string: correctionService.credentialURL)!)
                        Text("获取，按量计费。")
                    }
                    Text("修正时会把这次识别结果和最近 \(TextCorrector.contextLimit) 次输入发送到所选服务商，用作判断用词习惯的上下文。不需要这项能力时请关闭本功能。")
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)

                Spacer(minLength: 8)

                HStack {
                    if let status = correctionSaveStatus {
                        Text(status)
                            .foregroundColor(correctionStatusIsError ? .red : .secondary)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    // 修正失败会静默降级成粘贴原文，用户只会觉得"修正好像没生效"。
                    // 给一个能主动打一次真实请求的入口，把 key 错、欠费、网络不通区分开。
                    Button("测试") {
                        testCorrectionConnection()
                    }
                    .disabled(correctionTesting)
                    Button("保存") {
                        saveCorrectionSettings()
                    }
                }
            }
            .padding(24)
        }
    }

    /// 用当前界面上的配置打一次真实修正请求，把结果直接显示出来。
    /// 保存后再测，避免测的是旧配置。
    private func testCorrectionConnection() {
        saveCorrectionSettings(silent: true)
        guard !Config.correctionAPIKey.isEmpty else {
            correctionStatusIsError = true
            correctionSaveStatus = "请先填写 API Key"
            return
        }

        correctionTesting = true
        correctionStatusIsError = false
        correctionSaveStatus = "测试中…"

        let started = CFAbsoluteTimeGetCurrent()
        let probe = "帮我打开 cloud 看一下"
        TextCorrector.shared.correct(text: probe, context: ["我在用 Claude Code 写这个项目"]) { result in
            correctionTesting = false
            let cost = CFAbsoluteTimeGetCurrent() - started
            switch result {
            case .success(let corrected):
                correctionStatusIsError = false
                correctionSaveStatus = String(format: "连接正常，用时 %.1fs：%@", cost, corrected)
            case .failure(let err):
                correctionStatusIsError = true
                correctionSaveStatus = err.userMessage
            }
        }
    }

    private func saveCorrectionSettings(silent: Bool = false) {
        let key = correctionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if correctionEnabled && key.isEmpty {
            correctionStatusIsError = true
            correctionSaveStatus = "启用 AI 修正需要填写 API Key"
            return
        }

        // 首次开启 AI 修正的隐私强提示（产品方案 §6.4 第 1 条）：开启意味着识别文本、
        // 上下文、专名词典会发到第三方服务器，这是当前版本没有的性质变化，必须显式告知。
        // 判据只看"有没有看过"，不看"这次是不是从关到开"——用户关了又开不该再看一遍，
        // 但只要一次没看过（包括从没打开过设置就直接改了别的字段又保存），
        // 只要这次保存的目标状态是"开"，就必须先过这一关。
        if correctionEnabled && !Config.aiCorrectionPrivacyNoticeShown {
            guard confirmAICorrectionPrivacyNotice() else {
                correctionEnabled = false
                correctionStatusIsError = true
                correctionSaveStatus = "已取消启用"
                Log.log("[Settings] 用户在隐私提示处取消启用 AI 修正")
                return
            }
            Config.aiCorrectionPrivacyNoticeShown = true
            Log.log("[Settings] 用户已确认 AI 修正隐私提示")
        }

        Config.correctionService = correctionService
        Config.correctionAPIKey = key
        Config.correctionQuality = correctionQuality
        Config.correctionTimeout = correctionTimeout
        Config.correctionRemoveFillers = correctionRemoveFillers
        Config.correctionEnabled = correctionEnabled
        correctionAPIKey = key
        if !silent {
            correctionStatusIsError = false
            correctionSaveStatus = "已保存"
        }
        Log.log("[Settings] AI 修正配置已保存 enabled=\(correctionEnabled) service=\(correctionService.rawValue) quality=\(correctionQuality.rawValue) timeout=\(Int(correctionTimeout))s")
    }

    /// 首次开启 AI 修正时的一次性隐私告知。原生 NSAlert，不做自定义样式。
    /// 内容对齐产品方案 §6.4 第 1 条："明确告知文本将发送到所选服务商，并说明上下文机制"。
    private func confirmAICorrectionPrivacyNotice() -> Bool {
        let alert = NSAlert()
        alert.messageText = "开启 AI 修正前请确认"
        alert.informativeText = """
        开启后，每次点「修正」都会把这些内容发送到你选择的修正服务商（当前是\(correctionService.displayName)）：

        • 这一次的识别文本（也就是你刚说的这句话）
        • 最近最多 \(TextCorrector.contextLimit) 条你已采纳的历史输入，用于判断话题和用词习惯
        • 你在「专名词典」里声明的专有名词

        这些内容会离开本机，发送到第三方服务器。已有的保护措施：前台是 1Password、钥匙串访问、系统设置等敏感应用时不会发送；修正结果与原文长度差异过大会被自动丢弃改用原文。你可以随时在这个页面关闭 AI 修正，或在下方的「敏感应用」列表里增删。
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "我知道了，继续启用")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .bold))
    }

    private func formRow(_ label: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .frame(width: labelWidth, alignment: .trailing)
            TextField("", text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
        }
    }

    private var addRuleSheet: some View {
        VStack(spacing: 16) {
            Text("添加替换规则")
                .font(.headline)
            TextField("原词（被替换的词）", text: $newRuleFrom)
                .textFieldStyle(.roundedBorder)
            TextField("替换为", text: $newRuleTo)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("取消") { showingAddRule = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("添加") {
                    let from = newRuleFrom.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !from.isEmpty {
                        TextReplacer.shared.addRule(from: from, to: newRuleTo.trimmingCharacters(in: .whitespacesAndNewlines))
                        replaceRules = TextReplacer.shared.rules
                        Log.log("[Settings] 添加替换规则: \"\(from)\" → \"\(newRuleTo)\"")
                    }
                    showingAddRule = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 350)
    }

    // MARK: - Helpers

    private struct IndexedRule: Identifiable {
        let id: Int
        let rule: ReplaceRule
    }

    private var indexedRules: [IndexedRule] {
        replaceRules.enumerated().map { IndexedRule(id: $0.offset, rule: $0.element) }
    }

    private func shortenPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    // MARK: - Actions

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                Log.log("[Settings] 开机自启动已启用")
            } else {
                try SMAppService.mainApp.unregister()
                Log.log("[Settings] 开机自启动已禁用")
            }
        } catch {
            Log.log("[Settings] 开机自启动设置失败: \(error.localizedDescription)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func chooseReplaceFile() {
        let panel = NSOpenPanel()
        panel.title = "选择词语替换规则文件"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())

        if panel.runModal() == .OK, let url = panel.url {
            Config.replaceRulesFilePath = url.path
            replaceRulesFilePath = url.path
            TextReplacer.shared.reload()
            replaceRules = TextReplacer.shared.rules
            Log.log("[Settings] 已选择替换规则文件: \(url.path)")
        }
    }

    private func createReplaceFile() {
        let panel = NSSavePanel()
        panel.title = "新建词语替换规则文件"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "replace-rules.json"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())

        if panel.runModal() == .OK, let url = panel.url {
            let emptyArray = "[\n]\n".data(using: .utf8)!
            do {
                try emptyArray.write(to: url, options: .atomic)
                Config.replaceRulesFilePath = url.path
                replaceRulesFilePath = url.path
                TextReplacer.shared.reload()
                replaceRules = TextReplacer.shared.rules
                Log.log("[Settings] 已创建新替换规则文件: \(url.path)")
            } catch {
                Log.log("[Settings] 创建规则文件失败: \(error.localizedDescription)")
            }
        }
    }

    private func commitEditingRule() {
        guard let index = selectedRuleIndex, index < replaceRules.count else { return }
        let newFrom = (editingRuleFrom[index] ?? replaceRules[index].from).trimmingCharacters(in: .whitespacesAndNewlines)
        let newTo = (editingRuleTo[index] ?? replaceRules[index].to).trimmingCharacters(in: .whitespacesAndNewlines)
        if !newFrom.isEmpty && (newFrom != replaceRules[index].from || newTo != replaceRules[index].to) {
            TextReplacer.shared.updateRule(at: index, from: newFrom, to: newTo)
            replaceRules = TextReplacer.shared.rules
            Log.log("[Settings] 更新替换规则 #\(index): \"\(newFrom)\" → \"\(newTo)\"")
        }
        editingRuleFrom.removeValue(forKey: index)
        editingRuleTo.removeValue(forKey: index)
    }

    private func deleteSelectedRule() {
        guard let index = selectedRuleIndex, index < replaceRules.count else { return }
        editingRuleFrom.removeAll()
        editingRuleTo.removeAll()
        TextReplacer.shared.removeRule(at: index)
        replaceRules = TextReplacer.shared.rules
        selectedRuleIndex = nil
        Log.log("[Settings] 删除替换规则 #\(index)")
    }

    private func moveRuleUp() {
        guard let index = selectedRuleIndex, index > 0 else { return }
        commitEditingRule()
        TextReplacer.shared.swapRules(index, index - 1)
        replaceRules = TextReplacer.shared.rules
        selectedRuleIndex = index - 1
        Log.log("[Settings] 上移替换规则 #\(index) → #\(index - 1)")
    }

    private func moveRuleDown() {
        guard let index = selectedRuleIndex, index < replaceRules.count - 1 else { return }
        commitEditingRule()
        TextReplacer.shared.swapRules(index, index + 1)
        replaceRules = TextReplacer.shared.rules
        selectedRuleIndex = index + 1
        Log.log("[Settings] 下移替换规则 #\(index) → #\(index + 1)")
    }

    private func save() {
        let appId = volcAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = volcAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let resourceId = volcResourceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let boostingId = boostingTableId.trimmingCharacters(in: .whitespacesAndNewlines)

        if appId.isEmpty || token.isEmpty || resourceId.isEmpty {
            validationError = "App ID、Access Token、Resource ID 不能为空"
            return
        }

        validationError = nil

        Config.volcAppId = appId
        Config.volcAccessToken = token
        Config.volcResourceId = resourceId
        Config.asrMode = asrMode
        Config.boostingTableId = boostingId

        Log.log("[Settings] 火山引擎配置已保存 (mode=\(asrMode.rawValue))")
        onClose?()
    }
}
