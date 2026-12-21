import SwiftUI

struct DictionarySettingsPage: View {
    @ObservedObject var navigation: SettingsNavigation
    @State private var words = Config.properNouns
    @State private var newWord = ""
    @State private var selection: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加人名、项目名、作品名或专用术语。AI 修正按语境采用这些拼写，不会无条件替换，也不会自动同步到语音识别热词表。")
                .foregroundStyle(.secondary)
            if !Config.correctionEnabled {
                HStack {
                    Label("AI 修正尚未启用，词典暂不参与修正。", systemImage: "info.circle")
                    Spacer()
                    Button("设置 AI 修正") { navigation.selection = .correction }
                }
            }
            HStack {
                TextField("输入专有名词", text: $newWord).onSubmit(add)
                Button("添加", action: add).disabled(newWord.settingsTrimmed.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
            List(words, id: \.self, selection: $selection) { word in Text(word).tag(word) }
            HStack {
                Button("删除") {
                    guard let selection else { return }
                    Config.properNouns = words.filter { $0 != selection }
                    words = Config.properNouns
                    self.selection = nil
                }.disabled(selection == nil)
                Spacer()
                Text("\(words.count) 个词条 · 修改即时保存").foregroundStyle(.secondary)
            }
        }
        .padding()
    }

    private func add() {
        let word = newWord.settingsTrimmed
        guard !word.isEmpty else { return }
        guard !words.contains(word) else { error = "「\(word)」已在词典中。"; return }
        Config.properNouns = words + [word]
        words = Config.properNouns
        selection = word
        newWord = ""
        error = nil
    }
}
