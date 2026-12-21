import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ReplacementSettingsPage: View {
    private struct Row: Identifiable {
        let id: Int
        let from: String
        let to: String
    }
    @State private var rules = TextReplacer.shared.rules
    @State private var path = Config.replaceRulesFilePath
    @State private var selection: Int?
    @State private var error: String?
    @State private var editing = false
    @State private var editingIndex: Int?
    @State private var from = ""
    @State private var to = ""
    @State private var editError: String?

    private var rows: [Row] { rules.enumerated().map { Row(id: $0.offset, from: $0.element.from, to: $0.element.to) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("强制替换按顺序执行，不判断语境，可能误改原本正确的词。", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
            Text("规则在 AI 修正之前应用。例如 cloud → claude 会替换所有 cloud；需要按语境纠正的专名请使用专名词典。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text(path.isEmpty ? "尚未选择规则文件" : (path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).help(path)
                Spacer()
                Button("选择文件", action: chooseFile)
                Button("新建", action: createFile)
            }
            if let error { Text(error).foregroundStyle(.red) }
            Table(rows, selection: $selection) {
                TableColumn("原词", value: \.from)
                TableColumn("替换为", value: \.to)
            }
            .contextMenu {
                Button("编辑") { beginEdit(selection) }.disabled(selection == nil)
                Button("删除", action: delete).disabled(selection == nil)
            }
            HStack {
                Button("添加") { beginEdit(nil) }.disabled(path.isEmpty)
                Button("编辑") { beginEdit(selection) }.disabled(selection == nil)
                Button("删除", action: delete).disabled(selection == nil)
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }
                    .disabled(selection == nil || selection == 0).help("上移规则").accessibilityLabel("上移规则")
                Button { move(1) } label: { Image(systemName: "chevron.down") }
                    .disabled(selection == nil || selection == rules.count - 1).help("下移规则").accessibilityLabel("下移规则")
                Text("\(rules.count) 条").foregroundStyle(.secondary)
            }
        }
        .padding()
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 16) {
                Text(editingIndex == nil ? "添加替换规则" : "编辑替换规则").font(.headline)
                Form {
                    TextField("原词", text: $from)
                    TextField("替换为", text: $to)
                }
                Text("替换内容可留空，表示删除匹配到的原词。")
                    .font(.caption).foregroundStyle(.secondary)
                if let editError { Text(editError).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        var updated = rules
                        let rule = ReplaceRule(from: from.settingsTrimmed, to: to.settingsTrimmed)
                        if let editingIndex { updated[editingIndex] = rule } else { updated.append(rule) }
                        if commit(updated) { editing = false }
                        else { editError = error }
                    }
                    .disabled(from.settingsTrimmed.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 420)
        }
    }

    private func beginEdit(_ index: Int?) {
        editingIndex = index
        from = index.map { rules[$0].from } ?? ""
        to = index.map { rules[$0].to } ?? ""
        editError = nil
        editing = true
    }

    @discardableResult private func commit(_ updated: [ReplaceRule]) -> Bool {
        guard !path.isEmpty else { error = "请先选择或创建规则文件。"; return false }
        do {
            try TextReplacer.shared.commit(updated, to: URL(fileURLWithPath: path))
            rules = updated
            error = nil
            return true
        } catch { self.error = "保存失败：\(error.localizedDescription)"; return false }
    }

    private func delete() {
        guard let selection else { return }
        var updated = rules
        updated.remove(at: selection)
        if commit(updated) { self.selection = nil }
    }

    private func move(_ offset: Int) {
        guard let selection, rules.indices.contains(selection + offset) else { return }
        var updated = rules
        updated.swapAt(selection, selection + offset)
        if commit(updated) { self.selection = selection + offset }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "选择强制替换规则文件"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let loaded = try JSONDecoder().decode([ReplaceRule].self, from: data)
            guard loaded.allSatisfy({ !$0.from.settingsTrimmed.isEmpty }) else {
                error = "规则文件包含空的原词，未切换文件。"
                return
            }
            Config.replaceRulesFilePath = url.path
            TextReplacer.shared.reload()
            path = url.path
            rules = loaded
            selection = nil
            error = nil
        } catch { self.error = "无法读取规则文件：\(error.localizedDescription)" }
    }

    private func createFile() {
        let panel = NSSavePanel()
        panel.title = "新建强制替换规则文件"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "replace-rules.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TextReplacer.shared.commit([], to: url)
            path = url.path
            rules = []
            selection = nil
            error = nil
        } catch { self.error = "创建失败：\(error.localizedDescription)" }
    }
}
