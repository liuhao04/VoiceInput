import AppKit
import Carbon
import Foundation

/// 将文本插入到目标应用光标处：优先使用 Accessibility API 直接插入，失败则 fallback 到剪贴板方案
enum PasteboardPaste {
    /// 若传入 activateTarget：先等菜单关闭，激活目标，尝试 AX API 直接插入，失败则用剪贴板 + Cmd+V
    static func paste(text: String, activateTarget: NSRunningApplication? = nil) {
        // 检查辅助功能权限
        let trusted = AXIsProcessTrusted()
        Log.log("[Paste] 辅助功能权限: \(trusted ? "已授予" : "未授予")")

        if let app = activateTarget {
            let appName = app.localizedName ?? "未知"
            let bundleId = app.bundleIdentifier ?? "?"
            Log.log("[Paste] 目标应用: \(appName) (\(bundleId))")

            // 延长等待时间，确保菜单完全关闭
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // 强制激活（不使用 NSWorkspace.shared.open(bundleURL)，
                // 因为打开 .app bundle 会触发 kTCCServiceSystemPolicyAppBundles 权限请求）
                app.activate(options: [.activateIgnoringOtherApps])

                Log.log("[Paste] 激活目标应用")

                // 等待应用完全激活，检查前台应用
                var attempts = 0
                func waitForActivation() {
                    attempts += 1
                    let frontmost = NSWorkspace.shared.frontmostApplication
                    let isFrontmost = frontmost?.bundleIdentifier == bundleId

                    Log.log("[Paste] 检查前台应用 (尝试\(attempts)): \(frontmost?.localizedName ?? "未知"), 是否目标: \(isFrontmost)")

                    if isFrontmost || attempts >= 3 {
                        // 激活成功或达到最大尝试次数，尝试插入文本
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            insertTextViaAccessibility(text: text, fallbackApp: app)
                        }
                    } else {
                        // 重试激活
                        app.activate(options: [.activateIgnoringOtherApps])
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            waitForActivation()
                        }
                    }
                }

                waitForActivation()
            }
        } else {
            Log.log("[Paste] 无目标应用，尝试直接插入到前台应用")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                insertTextViaAccessibility(text: text, fallbackApp: nil)
            }
        }
    }

    /// 使用 Accessibility API 直接插入文本到焦点元素
    ///
    /// **只允许发出一次写入**。写入之后除非能证明"什么都没发生"，否则不得再走剪贴板，
    /// 否则文本会插两次（见 `AXInsertion` 的注释）。
    private static func insertTextViaAccessibility(text: String, fallbackApp: NSRunningApplication?) {
        Log.log("[Paste] 尝试 AX API 直接插入")

        guard let frontmostApp = NSWorkspace.shared.frontmostApplication,
              let pid = frontmostApp.processIdentifier as pid_t? else {
            Log.log("[Paste] ❌ 无法获取前台应用 PID")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        let appName = frontmostApp.localizedName ?? "未知"
        let bundleId = frontmostApp.bundleIdentifier ?? "?"
        Log.log("[Paste] 前台应用: \(appName) (\(bundleId)), PID: \(pid)")

        // 检测终端类应用，使用键盘事件模拟输入
        let terminalApps = ["com.googlecode.iterm2", "com.apple.Terminal", "com.github.wez.wezterm", "net.kovidgoyal.kitty"]
        if terminalApps.contains(bundleId) {
            Log.log("[Paste] 检测到终端应用，使用剪贴板 fallback 方案（带恢复）")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        // 检测 Web 浏览器：优先使用系统粘贴。Unicode 键盘事件无法可靠验证，容易静默失败。
        let webBrowsers = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac"]
        if webBrowsers.contains(bundleId) {
            Log.log("[Paste] 检测到 Web 浏览器，使用剪贴板 fallback 方案（带恢复）")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        let appElement = AXUIElementCreateApplication(pid)

        // 获取焦点元素
        var focusedElement: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)

        if result != .success {
            Log.log("[Paste] ❌ 无法获取焦点元素: \(result.rawValue)")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        guard let focused = focusedElement else {
            Log.log("[Paste] ❌ 焦点元素为空")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        // CFTypeRef → AXUIElement 是 CoreFoundation 类型，使用 unsafeBitCast
        let element: AXUIElement = focused as! AXUIElement

        // 记录焦点元素的角色和属性
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success {
            Log.log("[Paste] 焦点元素角色: \(role as? String ?? "未知")")
        }

        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success {
            Log.log("[Paste] 焦点元素子角色: \(subrole as? String ?? "未知")")
        }

        // 列出所有可用属性
        var attributes: CFArray?
        guard AXUIElementCopyAttributeNames(element, &attributes) == .success,
              let attrNames = attributes as? [String] else {
            Log.log("[Paste] 焦点元素属性列表读不出来，改走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }
        Log.log("[Paste] 可用属性 (\(attrNames.count)): \(attrNames.prefix(10).joined(separator: ", "))")

        // --- 预检：写之前先确认这次写入"事后验证得了"，验证不了就根本不写 ---

        // Chromium / WebKit 的 web 区域：AXSelectedText 写入必定返回成功且什么都不做
        if AXInsertion.isWebAreaElement(attributeNames: attrNames) {
            Log.log("[Paste] 焦点元素是 web 区域（有 text marker 属性），AX 写入无效，直接走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        guard attrNames.contains(kAXValueAttribute as String),
              attrNames.contains(kAXSelectedTextAttribute as String) else {
            Log.log("[Paste] 焦点元素不是可验证的文本元素（缺 AXValue / AXSelectedText），改走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            Log.log("[Paste] AXSelectedText 不可写，改走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        // 基线值：既是验证的参照，也是"这个值是活的"的凭证。读不出来就没法验证，不写。
        guard let baseline = stringAttribute(element, kAXValueAttribute) else {
            Log.log("[Paste] AXValue 读不出来，写入后无法验证，改走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }
        Log.log("[Paste] 预检通过，基线长度: \(baseline.count)")

        // --- 唯一一次写入 ---
        let insertResult = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef)
        guard insertResult == .success else {
            // 明确报错 = 什么都没发生，可以安全改走剪贴板
            Log.log("[Paste] AX 写入失败: \(insertResult.rawValue), 错误描述: \(axErrorDescription(insertResult))，改走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
            return
        }

        // 写入已经发出。从这里开始只有"证明没发生"才允许再插一次。
        verifyInsertion(element: element, baseline: baseline, text: text)
    }

    /// 轮询回读，确认 AX 写入到底落没落地。
    ///
    /// 不能写完立刻读：实测 Chromium/Electron 写入后 0ms 回读仍是旧值、50ms 才刷新，
    /// 立刻读必然误判成失败。轮询在主线程上异步做，不阻塞 UI。
    private static func verifyInsertion(
        element: AXUIElement,
        baseline: String,
        text: String,
        deadline: Date? = nil
    ) {
        let deadline = deadline ?? Date().addingTimeInterval(AXInsertion.verifyBudget)

        DispatchQueue.main.asyncAfter(deadline: .now() + AXInsertion.verifyInterval) {
            let verdict = AXInsertion.verdict(
                baseline: baseline,
                current: stringAttribute(element, kAXValueAttribute),
                inserted: text
            )

            if verdict == .confirmed {
                Log.log("[Paste] ✅ AX API 插入成功 - 已验证")
                return
            }

            // 值还没动，且预算没花完：可能只是回读没刷新，继续等
            if verdict == .unchanged, Date() < deadline {
                verifyInsertion(element: element, baseline: baseline, text: text, deadline: deadline)
                return
            }

            // 唯一允许再插一次的出口
            guard AXInsertion.isProvenNoOp(lastVerdict: verdict) else {
                Log.log("[Paste] ⚠️ 无法证明这次 AX 写入没落地（\(verdict)），不重复粘贴，避免文本插两次")
                return
            }

            Log.log("[Paste] AX 写入返回成功但 \(AXInsertion.verifyBudget)s 内文本一动没动，判定为空操作，改走剪贴板")
            fallbackToPasteboard(text: text, withRestore: true)
        }
    }

    /// 读取字符串属性，读不到返回 nil
    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    // MARK: - 剪贴板保存/恢复

    /// 保存的剪贴板数据：按 item 结构保存，支持多 item 恢复
    private struct SavedPasteboardData {
        /// 每个 item 对应一组 (type, data)
        let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]
        /// 保存时的 changeCount，用于检测外部修改
        let changeCount: Int
    }

    /// 保存当前剪贴板内容（按 item 结构保存）
    private static func savePasteboard() -> SavedPasteboardData? {
        let pb = NSPasteboard.general
        let changeCount = pb.changeCount
        guard let items = pb.pasteboardItems, !items.isEmpty else {
            Log.log("[Paste] 剪贴板为空，无需保存")
            return nil
        }

        var savedItems: [[(type: NSPasteboard.PasteboardType, data: Data)]] = []
        for item in items {
            var itemData: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    itemData.append((type: type, data: data))
                }
            }
            if !itemData.isEmpty {
                savedItems.append(itemData)
            }
        }

        Log.log("[Paste] 保存剪贴板内容: \(savedItems.count) 个 item, changeCount=\(changeCount)")
        return savedItems.isEmpty ? nil : SavedPasteboardData(items: savedItems, changeCount: changeCount)
    }

    /// 恢复剪贴板内容（按 item 结构恢复，保留多 item）
    private static func restorePasteboard(_ saved: SavedPasteboardData) {
        let pb = NSPasteboard.general
        pb.clearContents()

        var pasteboardItems: [NSPasteboardItem] = []
        for itemData in saved.items {
            let item = NSPasteboardItem()
            for entry in itemData {
                item.setData(entry.data, forType: entry.type)
            }
            pasteboardItems.append(item)
        }
        pb.writeObjects(pasteboardItems)

        Log.log("[Paste] 已恢复剪贴板内容: \(saved.items.count) 个 item")
    }

    /// 备用方案：剪贴板 + 模拟 Cmd+V
    /// withRestore: 为 true 时先保存剪贴板，粘贴完成后恢复
    private static func fallbackToPasteboard(text: String, withRestore: Bool = false) {
        Log.log("[Paste] 使用剪贴板 fallback 方案 (恢复剪贴板: \(withRestore))")

        // 如果需要恢复，先保存剪贴板
        let savedPasteboard = withRestore ? savePasteboard() : nil

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        let changeCountAfterWrite = pb.changeCount
        Log.log("[Paste] 已写剪贴板 \(text.count) 字: \"\(text.prefix(20))...\", changeCount=\(changeCountAfterWrite)")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            simulateCmdV()

            // 如果有保存的剪贴板数据，通过轮询等待 Cmd+V 完成后恢复
            if let saved = savedPasteboard {
                waitForPasteAndRestore(saved: saved, changeCountAfterWrite: changeCountAfterWrite)
            }
        }
    }

    /// 轮询等待 Cmd+V 完成，然后恢复剪贴板
    /// - changeCountAfterWrite: 写入文本后的 changeCount
    /// - 逻辑：等待目标应用读取剪贴板（通过短暂延迟），然后检查 changeCount 确认用户没有在中间复制新内容
    private static func waitForPasteAndRestore(saved: SavedPasteboardData, changeCountAfterWrite: Int, attempt: Int = 0) {
        let pollInterval = 0.2 // 200ms，轮询3次（共0.6秒）后恢复

        DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
            let currentChangeCount = NSPasteboard.general.changeCount

            if currentChangeCount != changeCountAfterWrite {
                // changeCount 变了，说明有其他程序修改了剪贴板（用户复制了新内容）
                Log.log("[Paste] ⚠️ 剪贴板已被外部修改 (changeCount: \(changeCountAfterWrite) → \(currentChangeCount))，跳过恢复")
                return
            }

            if attempt < 2 {
                // 前几次轮询：等待 Cmd+V 真正完成（给目标应用足够时间读取剪贴板）
                waitForPasteAndRestore(saved: saved, changeCountAfterWrite: changeCountAfterWrite, attempt: attempt + 1)
                return
            }

            // 已等待足够时间（至少 0.1 + 0.6 = 0.7秒），恢复剪贴板
            // 再次检查 changeCount 确认没有外部修改
            let finalChangeCount = NSPasteboard.general.changeCount
            if finalChangeCount != changeCountAfterWrite {
                Log.log("[Paste] ⚠️ 恢复前剪贴板被修改 (changeCount: \(changeCountAfterWrite) → \(finalChangeCount))，跳过恢复")
                return
            }

            restorePasteboard(saved)
        }
    }

    private static func simulateCmdV() {
        Log.log("[Paste] simulateCmdV: 开始")

        let source = CGEventSource(stateID: .combinedSessionState)
        source?.localEventsSuppressionInterval = 0.0

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            Log.log("[Paste] simulateCmdV: 创建 CGEvent 失败")
            return
        }

        // 只使用 flags 方式，不手动发送 Cmd 键
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        Log.log("[Paste] keyDown posted")

        usleep(10000) // 10ms
        keyUp.post(tap: .cghidEventTap)
        Log.log("[Paste] keyUp posted")

        Log.log("[Paste] simulateCmdV: 完成")
    }

    private static func axErrorDescription(_ error: AXError) -> String {
        switch error {
        case .success: return "success"
        case .failure: return "failure"
        case .illegalArgument: return "illegalArgument"
        case .invalidUIElement: return "invalidUIElement"
        case .invalidUIElementObserver: return "invalidUIElementObserver"
        case .cannotComplete: return "cannotComplete"
        case .attributeUnsupported: return "attributeUnsupported"
        case .actionUnsupported: return "actionUnsupported"
        case .notificationUnsupported: return "notificationUnsupported"
        case .notImplemented: return "notImplemented"
        case .notificationAlreadyRegistered: return "notificationAlreadyRegistered"
        case .notificationNotRegistered: return "notificationNotRegistered"
        case .apiDisabled: return "apiDisabled"
        case .noValue: return "noValue"
        case .parameterizedAttributeUnsupported: return "parameterizedAttributeUnsupported"
        case .notEnoughPrecision: return "notEnoughPrecision"
        @unknown default: return "unknown(\(error.rawValue))"
        }
    }

}
