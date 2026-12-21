import AppKit

struct HistoryEntry {
    let time = Date()
    let text = "测试记录"
    let app = "Test"
    let corrected: String? = nil
    let edited: String? = nil
    var displayTime: String { "11-12 10:06" }
}
enum RecognitionHistory {
    static func availableMonths() -> [(year: Int, month: Int)] { [(2026, 11), (2026, 10)] }
    static func load(year: Int, month: Int) -> [HistoryEntry] {
        // 模拟云端文件读取延迟；旧月份不应在打开窗口时读取。
        precondition(month == 11, "打开窗口不应读取旧月份")
        Thread.sleep(forTimeInterval: 1)
        return [HistoryEntry()]
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let start = Date()
HistoryWindow.shared.show()
precondition(Date().timeIntervalSince(start) < 0.5, "历史加载阻塞主线程")
precondition(app.windows.contains { $0.title == "识别历史" && $0.isVisible })
RunLoop.main.run(until: Date().addingTimeInterval(1.5))
func table(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.compactMap { table(in: $0) }.first
}
let window = app.windows.first { $0.title == "识别历史" }!
precondition(table(in: window.contentView!)?.numberOfRows == 1)
window.close()
HistoryWindow.shared.show()
app.windows.first { $0.title == "识别历史" && $0.isVisible }!.close()
RunLoop.main.run(until: Date().addingTimeInterval(1.5))
print("PASS: window opens immediately, loads latest month, safely ignores closed-window results")
