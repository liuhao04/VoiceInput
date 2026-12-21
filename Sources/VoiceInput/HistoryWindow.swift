import AppKit

/// 支持 ⌘C 复制的 NSTableView 子类
private class CopyableTableView: NSTableView {
    var onCopy: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // ⌘C
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            onCopy?()
            return
        }
        super.keyDown(with: event)
    }
}

final class HistoryWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = HistoryWindow()

    private var window: NSWindow?
    private var tableView: CopyableTableView!
    private var datePopup: NSPopUpButton!
    private var countLabel: NSTextField!
    private var allMonthEntries: [HistoryEntry] = []
    private var entries: [HistoryEntry] = []
    private let loadQueue = DispatchQueue(label: "com.voiceinput.history-read", qos: .userInitiated)
    private var loadGeneration = UUID()
    private var monthCache: [String: [HistoryEntry]] = [:]
    private var months: [(year: Int, month: Int)] = []
    /// datePopup 选项对应的筛选值：nil=整月，Int=具体日
    private var dateFilterOptions: [(year: Int, month: Int, day: Int?)] = []

    func show() {
        if let w = window {
            refreshToLatest()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let windowWidth: CGFloat = 800
        let windowHeight: CGFloat = 520

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        w.title = "识别历史"
        w.center()
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 550, height: 300)

        let contentView = w.contentView!

        // 顶部：筛选栏（固定在顶部）
        let topBar = NSView(frame: NSRect(x: 0, y: windowHeight - 40, width: windowWidth, height: 40))
        topBar.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(topBar)

        let dateLabel = NSTextField(labelWithString: "日期：")
        dateLabel.font = NSFont.systemFont(ofSize: 13)
        dateLabel.frame = NSRect(x: 16, y: 8, width: 45, height: 24)
        topBar.addSubview(dateLabel)

        datePopup = NSPopUpButton(frame: NSRect(x: 60, y: 6, width: 180, height: 28), pullsDown: false)
        datePopup.target = self
        datePopup.action = #selector(dateChanged)
        topBar.addSubview(datePopup)

        // 右上角刷新按钮：重新加载、跳回最新月份整月
        let refreshButton = NSButton(
            image: NSImage(systemSymbolName: "arrow.clockwise",
                           accessibilityDescription: "刷新") ?? NSImage(),
            target: self,
            action: #selector(refreshClicked)
        )
        refreshButton.bezelStyle = .rounded
        refreshButton.frame = NSRect(x: windowWidth - 50, y: 6, width: 36, height: 28)
        refreshButton.autoresizingMask = [.minXMargin]
        refreshButton.toolTip = "刷新（回到初始视图，显示最新识别结果）"
        topBar.addSubview(refreshButton)

        // 底部：记录数统计
        countLabel = NSTextField(labelWithString: "")
        countLabel.font = NSFont.systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.frame = NSRect(x: 16, y: 8, width: windowWidth - 32, height: 20)
        countLabel.autoresizingMask = [.width]
        let bottomBar = NSView(frame: NSRect(x: 0, y: 0, width: windowWidth, height: 36))
        bottomBar.autoresizingMask = [.width]
        bottomBar.addSubview(countLabel)
        contentView.addSubview(bottomBar)

        // 中间：表格
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 36, width: windowWidth, height: windowHeight - 76))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder

        tableView = CopyableTableView()
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.allowsMultipleSelection = true
        tableView.onCopy = { [weak self] in self?.copySelected() }

        // 右键菜单也支持复制
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "复制", action: #selector(copyMenuAction(_:)), keyEquivalent: ""))
        tableView.menu = menu

        // 四列：时间、应用、识别文本、编辑后文本
        let timeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("time"))
        timeCol.title = "时间"
        timeCol.width = 90
        timeCol.minWidth = 80
        timeCol.maxWidth = 120
        timeCol.resizingMask = .userResizingMask
        tableView.addTableColumn(timeCol)

        let appCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        appCol.title = "应用"
        appCol.width = 90
        appCol.minWidth = 50
        appCol.maxWidth = 150
        appCol.resizingMask = .userResizingMask
        tableView.addTableColumn(appCol)

        let textCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("text"))
        textCol.title = "识别结果"
        textCol.width = 240
        textCol.minWidth = 100
        textCol.resizingMask = [.userResizingMask, .autoresizingMask]
        tableView.addTableColumn(textCol)

        let correctedCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("corrected"))
        correctedCol.title = "修正结果"
        correctedCol.width = 240
        correctedCol.minWidth = 80
        correctedCol.resizingMask = [.userResizingMask, .autoresizingMask]
        tableView.addTableColumn(correctedCol)

        let editedCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("edited"))
        editedCol.title = "编辑后"
        editedCol.width = 240
        editedCol.minWidth = 80
        editedCol.resizingMask = [.userResizingMask, .autoresizingMask]
        tableView.addTableColumn(editedCol)

        tableView.dataSource = self
        tableView.delegate = self

        scrollView.documentView = tableView
        contentView.addSubview(scrollView)

        // 列宽变化时重新计算行高
        NotificationCenter.default.addObserver(
            self, selector: #selector(columnResized),
            name: NSTableView.columnDidResizeNotification, object: tableView
        )

        window = w

        reloadDateOptions()

        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Data

    private func reloadDateOptions() {
        let generation = UUID()
        loadGeneration = generation
        monthCache.removeAll()
        datePopup.isEnabled = false
        countLabel.stringValue = "正在加载历史记录…"
        loadQueue.async { [weak self] in
            let months = RecognitionHistory.availableMonths()
            DispatchQueue.main.async {
                guard let self = self, self.window != nil, self.loadGeneration == generation else { return }
                self.months = months
                self.datePopup.removeAllItems()
                self.dateFilterOptions = months.map { ($0.year, $0.month, nil) }
                for month in months {
                    self.datePopup.addItem(withTitle: String(format: "%04d年%02d月", month.year, month.month))
                }
                self.datePopup.isEnabled = true
                self.loadSelectedDate()
            }
        }
    }

    private func loadSelectedDate() {
        let idx = datePopup.indexOfSelectedItem
        guard idx >= 0, idx < dateFilterOptions.count else {
            entries = []
            tableView.reloadData()
            updateCount()
            return
        }
        let opt = dateFilterOptions[idx]
        let key = "\(opt.year)-\(opt.month)"
        if let cached = monthCache[key] {
            loadGeneration = UUID()
            display(cached, day: opt.day)
            return
        }
        let generation = UUID()
        loadGeneration = generation
        entries = []
        tableView.reloadData()
        countLabel.stringValue = "正在加载历史记录…"
        loadQueue.async { [weak self] in
            let loaded = Array(RecognitionHistory.load(year: opt.year, month: opt.month).reversed())
            DispatchQueue.main.async {
                guard let self = self, self.window != nil, self.loadGeneration == generation else { return }
                self.monthCache[key] = loaded
                // 只读取选中的月份，再补入该月的日期选项。
                let days = Set(loaded.map { Calendar.current.component(.day, from: $0.time) }).sorted(by: >)
                for (offset, day) in days.enumerated() {
                    let index = idx + offset + 1
                    self.datePopup.insertItem(withTitle: String(format: "    %02d月%02d日", opt.month, day), at: index)
                    self.dateFilterOptions.insert((opt.year, opt.month, day), at: index)
                }
                self.display(loaded, day: opt.day)
            }
        }
    }

    private func display(_ loaded: [HistoryEntry], day: Int?) {
        allMonthEntries = loaded
        entries = day.map { day in
            loaded.filter { Calendar.current.component(.day, from: $0.time) == day }
        } ?? loaded
        tableView.reloadData()
        updateCount()
    }

    private func updateCount() {
        countLabel.stringValue = "共 \(entries.count) 条记录"
    }

    // MARK: - Actions

    @objc private func dateChanged(_ sender: NSPopUpButton) {
        loadSelectedDate()
    }

    /// 重载月份列表 + 跳到最新月份整月（供 show 复用窗口时 / 刷新按钮使用）
    private func refreshToLatest() {
        reloadDateOptions()
    }

    @objc private func refreshClicked() {
        refreshToLatest()
    }

    func refresh() {
        guard window != nil else { return }
        refreshToLatest()
    }

    @objc private func columnResized(_ notification: Notification) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refreshRowHeights), object: nil)
        perform(#selector(refreshRowHeights), with: nil, afterDelay: 0.05)
    }

    @objc private func refreshRowHeights() {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
        NSAnimationContext.endGrouping()
    }

    @objc private func copyMenuAction(_ sender: Any?) {
        copySelected()
    }

    private func copySelected() {
        let selectedRows = tableView.selectedRowIndexes
        guard !selectedRows.isEmpty else { return }

        let texts = selectedRows.compactMap { row -> String? in
            guard row < entries.count else { return nil }
            let entry = entries[row]
            return entry.edited ?? entry.corrected ?? entry.text
        }

        let combined = texts.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(combined, forType: .string)

        let original = countLabel.stringValue
        let preview = combined.prefix(40)
        countLabel.stringValue = "已复制 \(texts.count) 条记录到剪贴板：\(preview)..."
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.countLabel.stringValue = original
        }
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < entries.count, let column = tableColumn else { return nil }

        let id = column.identifier
        let cellId = NSUserInterfaceItemIdentifier("HistoryCell_\(id.rawValue)")

        let cell: NSTextField
        if let existing = tableView.makeView(withIdentifier: cellId, owner: nil) as? NSTextField {
            cell = existing
        } else {
            cell = NSTextField(wrappingLabelWithString: "")
            cell.identifier = cellId
            cell.font = NSFont.systemFont(ofSize: 12)
            cell.maximumNumberOfLines = 0
            cell.cell?.wraps = true
            cell.cell?.isScrollable = false
        }

        let entry = entries[row]
        switch id.rawValue {
        case "time":
            cell.stringValue = entry.displayTime
            cell.textColor = .secondaryLabelColor
        case "app":
            cell.stringValue = entry.app
            cell.textColor = .secondaryLabelColor
        case "text":
            cell.stringValue = entry.text
            cell.textColor = .labelColor
        case "corrected":
            cell.stringValue = entry.corrected ?? ""
            cell.textColor = entry.corrected != nil ? .systemPurple : .secondaryLabelColor
        case "edited":
            cell.stringValue = entry.edited ?? ""
            cell.textColor = entry.edited != nil ? .systemBlue : .secondaryLabelColor
        default:
            break
        }

        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row < entries.count else { return 24 }

        let entry = entries[row]
        let font = NSFont.systemFont(ofSize: 12)
        let minHeight: CGFloat = 24

        func colWidth(_ id: String) -> CGFloat {
            tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id))?.width ?? 200
        }

        let padding: CGFloat = 8
        let textHeight = heightForString(entry.text, width: colWidth("text") - padding, font: font)
        let correctedHeight = heightForString(entry.corrected ?? "", width: colWidth("corrected") - padding, font: font)
        let editedHeight = heightForString(entry.edited ?? "", width: colWidth("edited") - padding, font: font)

        let maxH = max(textHeight, max(correctedHeight, editedHeight))
        return max(minHeight, maxH + 8)
    }

    private func heightForString(_ string: String, width: CGFloat, font: NSFont) -> CGFloat {
        guard !string.isEmpty, width > 0 else { return 17 }
        let attrStr = NSAttributedString(string: string, attributes: [.font: font])
        let rect = attrStr.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(rect.height)
    }

    /// 临时隐藏窗口（不销毁），防止在应用切换时闪现
    func orderOutIfVisible() {
        guard let w = window, w.isVisible else { return }
        w.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSTableView.columnDidResizeNotification, object: tableView)
        loadGeneration = UUID()
        window = nil
    }
}
