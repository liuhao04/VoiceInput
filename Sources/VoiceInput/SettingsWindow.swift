import AppKit
import SwiftUI

final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var navigation: SettingsNavigation?
    private var asr: SettingsDraft<ASRSettingsValues>?
    private var correction: SettingsDraft<CorrectionSettingsValues>?

    func show(page: SettingsPage? = nil) {
        if let window {
            if let page { navigation?.selection = page }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let navigation = SettingsNavigation()
        if let page { navigation.selection = page }
        let asr = SettingsDraft(value: ASRSettingsValues.current) { try $0.persist() }
        let correction = SettingsDraft(value: CorrectionSettingsValues.current) { try $0.persist() }
        self.navigation = navigation
        self.asr = asr
        self.correction = correction

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "VoiceInput 设置"
        window.contentMinSize = NSSize(width: 740, height: 540)
        window.contentView = NSHostingView(rootView: SettingsView(navigation: navigation, asr: asr, correction: correction))
        window.delegate = self
        window.isReleasedWhenClosed = false
        if !window.setFrameUsingName("VoiceInputSettings") { window.center() }
        window.setFrameAutosaveName("VoiceInputSettings")
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func orderOutIfVisible() {
        guard let window, window.isVisible else { return }
        window.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard asr?.isDirty == true || correction?.isDirty == true else { return true }
        let alert = NSAlert()
        alert.messageText = "保存设置修改？"
        alert.informativeText = "语音识别或 AI 服务配置尚未保存。其他即时生效的设置已经保留。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不保存")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let asr, asr.isDirty, !asr.save() { navigation?.selection = .recognition; return false }
            if let correction, correction.isDirty, !correction.save() { navigation?.selection = .correction; return false }
            return true
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        navigation = nil
        asr = nil
        correction = nil
    }
}
