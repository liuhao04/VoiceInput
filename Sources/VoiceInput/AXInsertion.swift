import Foundation

/// AX 直接插入的判定逻辑（纯函数，可单测）。
///
/// **为什么要单独一层**：文本插入不是幂等操作，写两次就多一份文本。而 AX 写入的
/// "成不成功"没法同步知道——`AXUIElementSetAttributeValue` 对压根没实现该属性的应用
/// 也照样返回 `.success`，而回读又存在刷新延迟。判定写错一个方向就是用户可见的 bug：
/// 判太松 = 文本没插进去还以为成了；判太紧 = 明明插进去了又粘一遍，文本翻倍。
///
/// **铁律**：只有能**证明**这次写入什么都没发生时，才允许再走一次剪贴板粘贴。
/// "读不出来""还没刷新"都不是证据（量不到 ≠ 没发生）。
enum AXInsertion {

    /// 一次 AX 写入后、回读当前值得到的判定。
    enum Verdict: Equatable {
        /// 读到了插入后的文本 —— 确认成功，收工。
        case confirmed
        /// 值和写入前一模一样 —— 还不能下结论：可能是回读没刷新，也可能是空操作。
        case unchanged
        /// 值变了但不是期望的样子 —— 文本确实被动过，绝不能再插一次。
        case changedUnexpectedly
        /// 读不出值 —— 无从判断，同样不能再插一次。
        case unreadable
    }

    static func verdict(baseline: String, current: String?, inserted: String) -> Verdict {
        guard let current else { return .unreadable }
        if current.contains(inserted) { return .confirmed }
        if current == baseline { return .unchanged }
        return .changedUnexpectedly
    }

    /// 回读的轮询预算。
    ///
    /// 实测（2026-09-15，Chromium 137 / contenteditable，`scripts/ax-probe/`）：
    /// 写入后 **0ms 回读到的还是旧值，50ms 才刷新**。老代码恰恰是 0ms 回读，
    /// 于是在 Claude Desktop 这类 Electron 应用上每次都判成"失败"再粘一遍，文本翻倍。
    /// 预算取 0.6s，比实测量级大一个数量级，留足慢机器/长文本的余量。
    static let verifyBudget: TimeInterval = 0.6

    /// 轮询间隔。
    static let verifyInterval: TimeInterval = 0.04

    /// 预算耗尽、判定仍停在 `unchanged` 时，这次写入是否可以认定为空操作
    /// （从而安全地改走剪贴板）。
    ///
    /// 只有"值可读、且在整个预算窗口内一动没动"才算证明。这一条成立的前提是
    /// 我们在写入前就确认过该元素的 `AXValue` 读得出来（见 `PasteboardPaste` 的预检），
    /// 也就是说这个值是活的——活的值在 0.6s 内纹丝不动，才有资格叫"什么都没发生"。
    static func isProvenNoOp(lastVerdict: Verdict) -> Bool {
        lastVerdict == .unchanged
    }

    /// `needle` 在 `haystack` 里出现的次数。
    ///
    /// 冒烟测试断言"恰好一次"用：`contains` 区分不了插入一次和插入两次，
    /// 而"插了两次"正是这条路径最容易出的错。
    static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        return haystack.components(separatedBy: needle).count - 1
    }

    /// 元素是否来自 WebKit / Chromium 的 web 区域。
    ///
    /// text marker 系属性（`AXStartTextMarker` / `AXEndTextMarker`）是 web 引擎独有的，
    /// AppKit 原生文本控件没有。实测 Chromium 的 `<textarea>` 和 contenteditable
    /// 对 `AXSelectedText` 写入一律返回成功但**什么都不做**，所以这类元素直接走系统粘贴，
    /// 省掉一次注定失败的写入和 0.6s 的等待。
    static func isWebAreaElement(attributeNames: [String]) -> Bool {
        attributeNames.contains("AXStartTextMarker")
            || attributeNames.contains("AXEndTextMarker")
            || attributeNames.contains("AXSelectedTextMarkerRange")
    }
}
