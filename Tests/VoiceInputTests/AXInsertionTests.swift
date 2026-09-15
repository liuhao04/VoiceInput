import XCTest
@testable import VoiceInput

/// AX 插入判定。
///
/// 背景（2026-09-15 实测）：识别后的文字会被插入两次。
/// 真因是老代码写完 `AXValue` **立刻**回读做验证，而 Chromium/Electron 的回读
/// 有刷新延迟——实测 0ms 读到的还是旧值、50ms 才刷新。于是每次都判成"插入失败"，
/// 再用剪贴板 Cmd+V 粘一遍，文本翻倍。
///
/// 这组用例守住的不变量：**只有能证明"什么都没发生"，才允许再插一次**。
final class AXInsertionTests: XCTestCase {

    // MARK: - 判定本身

    /// 读到插入后的文本 = 确认成功。
    func testConfirmedWhenValueContainsInsertedText() {
        XCTAssertEqual(
            AXInsertion.verdict(baseline: "已有内容", current: "已有内容新文本", inserted: "新文本"),
            .confirmed
        )
    }

    /// 值没变 = 还不能下结论（可能只是没刷新）。
    func testUnchangedWhenValueIdenticalToBaseline() {
        XCTAssertEqual(
            AXInsertion.verdict(baseline: "已有内容", current: "已有内容", inserted: "新文本"),
            .unchanged
        )
    }

    /// 值变了但不是期望的样子（比如应用自己做了格式化）= 文本确实被动过。
    func testChangedUnexpectedlyWhenValueMutatedDifferently() {
        XCTAssertEqual(
            AXInsertion.verdict(baseline: "已有内容", current: "已有内容新 文本", inserted: "新文本"),
            .changedUnexpectedly
        )
    }

    /// 读不出值 = 无从判断。
    func testUnreadableWhenValueMissing() {
        XCTAssertEqual(
            AXInsertion.verdict(baseline: "已有内容", current: nil, inserted: "新文本"),
            .unreadable
        )
    }

    // MARK: - 只有 unchanged 才允许再插一次

    /// 这条是整个修复的核心：能重复插入的路只有一条，就是"证明为空操作"。
    func testOnlyUnchangedAllowsSecondInsertion() {
        XCTAssertTrue(AXInsertion.isProvenNoOp(lastVerdict: .unchanged))
        XCTAssertFalse(AXInsertion.isProvenNoOp(lastVerdict: .confirmed))
        XCTAssertFalse(AXInsertion.isProvenNoOp(lastVerdict: .changedUnexpectedly))
        XCTAssertFalse(AXInsertion.isProvenNoOp(lastVerdict: .unreadable))
    }

    /// 回放真实事故：写入已经落地，但回读还是旧值。
    /// 此刻判定必须是"继续等"，而不是"失败了再粘一遍"。
    func testStaleReadbackRightAfterWriteDoesNotTriggerFallback() {
        let baseline = "第一个问题，你说行的粗细"
        let inserted = "可以放到第一个区间里边"

        // t=0ms：Chromium 回读仍是旧值
        let atZero = AXInsertion.verdict(baseline: baseline, current: baseline, inserted: inserted)
        XCTAssertEqual(atZero, .unchanged, "0ms 回读拿到旧值")

        // t=50ms：刷新后读到插入结果，此时必须判定为成功、绝不再粘
        let atFifty = AXInsertion.verdict(baseline: baseline, current: baseline + inserted, inserted: inserted)
        XCTAssertEqual(atFifty, .confirmed)
        XCTAssertFalse(AXInsertion.isProvenNoOp(lastVerdict: atFifty), "确认成功后不得再插一次")
    }

    /// 轮询预算必须显著大于实测刷新延迟（50ms），否则修复就是纸面上的。
    func testVerifyBudgetIsWellAboveMeasuredRefreshDelay() {
        XCTAssertGreaterThanOrEqual(AXInsertion.verifyBudget, 0.3)
        XCTAssertLessThan(AXInsertion.verifyInterval, 0.05, "轮询间隔要能抓到 50ms 级别的刷新")
    }

    // MARK: - web 区域识别

    /// Chromium 的 contenteditable（Claude Desktop 的输入框就是这种）：
    /// 属性表里带 text marker 系属性，AX 写入必定空转，应当直接走剪贴板。
    func testChromiumContentEditableIsRecognizedAsWebArea() {
        let chromiumAttrs = [
            "AXPlaceholderValue", "AXElementBusy", "AXEndTextMarker", "AXSelectedText",
            "AXStartTextMarker", "AXSelectedTextRange", "AXURL", "AXValue",
            "AXSelectedTextMarkerRange", "AXHighestEditableAncestor",
        ]
        XCTAssertTrue(AXInsertion.isWebAreaElement(attributeNames: chromiumAttrs))
    }

    /// AppKit 原生文本控件没有 text marker 属性，仍走 AX 直插
    /// （日志里钉钉、Claude 的原生输入框都是这条路，且验证成功过）。
    func testNativeTextAreaIsNotWebArea() {
        let nativeAttrs = [
            "AXFocused", "AXChildrenInNavigationOrder", "AXSelectedText", "AXTitle",
            "AXFrame", "AXInsertionPointLineNumber", "AXPosition", "AXValue",
            "AXNumberOfCharacters", "AXSelectedTextRange",
        ]
        XCTAssertFalse(AXInsertion.isWebAreaElement(attributeNames: nativeAttrs))
    }

    /// WPS 的焦点元素是 AXSplitGroup，压根没有文本属性：
    /// 既然验证不了，就不该对它发出写入。
    func testWPSSplitGroupHasNoTextAttributes() {
        let wpsAttrs = [
            "AXEnabled", "AXDescription", "AXParent", "AXChildren", "AXFocused",
            "AXSize", "AXRole", "AXTopLevelUIElement", "AXPosition", "AXTitle",
        ]
        XCTAssertFalse(wpsAttrs.contains("AXValue"))
        XCTAssertFalse(wpsAttrs.contains("AXSelectedText"))
        XCTAssertFalse(AXInsertion.isWebAreaElement(attributeNames: wpsAttrs))
    }
}
