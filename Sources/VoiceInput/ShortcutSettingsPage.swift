import AppKit
import SwiftUI

struct ShortcutSettingsPage: View {
    @State private var triggerKeys = Config.triggerKeys
    @State private var triggerActivation = Config.triggerActivation
    @State private var customBindings = Config.customTriggerBindings
    @State private var pendingNewCustomBinding: HotkeyBinding?
    @State private var pasteLastBinding = Config.pasteLastHotkey

    var body: some View {
        Form {
            Section {
                Picker("触发方式", selection: $triggerActivation) {
                    ForEach(TriggerActivation.allCases, id: \.rawValue) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: triggerActivation) { Config.triggerActivation = $0 }
                ForEach(TriggerKey.allCases, id: \.rawValue) { key in
                    Toggle(key.displayName, isOn: Binding(
                        get: { triggerKeys.contains(key) },
                        set: { enabled in
                            if enabled { triggerKeys.insert(key) }
                            else if triggerKeys.count > 1 || !customBindings.isEmpty { triggerKeys.remove(key) }
                            Config.triggerKeys = triggerKeys
                        }
                    ))
                    .disabled(triggerKeys.contains(key) && triggerKeys.count == 1 && customBindings.isEmpty)
                }
            } header: { Text("预设触发键") } footer: {
                Text("单独按下所选按键触发语音输入。至少保留一个触发键；若容易误触，可改用双击。fn 双击若与系统听写冲突，请在系统键盘设置中调整听写快捷键。")
            }
            Section("自定义触发键") {
                HotkeyRecorderView(binding: $pendingNewCustomBinding, mode: .trigger,
                                   placeholder: "点击录入单修饰键或组合键", onChange: commitPendingCustomBinding)
                ForEach(Array(customBindings.enumerated()), id: \.offset) { index, binding in
                    HStack {
                        Text(binding.displayName)
                        Spacer()
                        Button("移除") { removeCustomBinding(at: index) }
                            .disabled(triggerKeys.isEmpty && customBindings.count == 1)
                    }
                }
            }
            Section("粘贴上次结果") {
                HotkeyRecorderView(binding: $pasteLastBinding, mode: .combo,
                                   placeholder: "点击录入组合键", onChange: savePasteLastHotkey)
                if pasteLastBinding != nil {
                    Button("清除快捷键") { pasteLastBinding = nil; savePasteLastHotkey() }
                }
            }
        }
        .formStyle(.grouped)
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
            (NSApp.delegate as? AppDelegate)?.registerCustomTriggerHotkeys()
            Log.log("[Settings] 添加自定义触发键: \(b.displayName)")
        }
        pendingNewCustomBinding = nil
    }

    private func removeCustomBinding(at idx: Int) {
        guard idx < customBindings.count else { return }
        let removed = customBindings.remove(at: idx)
        Config.customTriggerBindings = customBindings
        (NSApp.delegate as? AppDelegate)?.registerCustomTriggerHotkeys()
        Log.log("[Settings] 移除自定义触发键: \(removed.displayName)")
    }

    private func savePasteLastHotkey() {
        Config.pasteLastHotkey = pasteLastBinding
        (NSApp.delegate as? AppDelegate)?.registerPasteLastHotkey()
        Log.log("[Settings] 粘贴最后识别结果快捷键已更新: \(pasteLastBinding?.displayName ?? "(清除)")")
    }

}
