import AppKit
import Combine
import AVFoundation
import SwiftUI

/// Uses native split navigation and system form/list styles; window owns service drafts.
struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var asr: SettingsDraft<ASRSettingsValues>
    @ObservedObject var correction: SettingsDraft<CorrectionSettingsValues>
    @State private var permissionsMissing = false
    private let permissionTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: $navigation.selection) { page in
                HStack {
                    Label(page.title, systemImage: page.symbol)
                    if page == .general && permissionsMissing {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help("请检查麦克风与辅助功能权限")
                    }
                }
                .tag(page)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 240)
        } detail: {
            Group {
                switch navigation.selection ?? .general {
                case .general: GeneralSettingsPage()
                case .shortcuts: ShortcutSettingsPage()
                case .recognition: RecognitionSettingsPage(draft: asr)
                case .correction: CorrectionSettingsPage(draft: correction)
                case .dictionary: DictionarySettingsPage(navigation: navigation)
                case .replacements: ReplacementSettingsPage()
                case .privacy: PrivacySettingsPage()
                }
            }
            .navigationTitle((navigation.selection ?? .general).title)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: refreshPermissions)
        .onReceive(permissionTimer) { _ in refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: .accessibilityPermissionChanged)) { _ in refreshPermissions() }
    }

    private func refreshPermissions() {
        permissionsMissing = !AXIsProcessTrusted() || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
    }
}

/// System secure/plain text controls provide their own bezel, focus and accessibility.
struct SettingsSecretField: View {
    let title: String
    @Binding var text: String
    let environment: String
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if revealed {
                    TextField(title, text: $text)
                } else {
                    SecureField(title, text: $text)
                }
                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .help(revealed ? "隐藏\(title)" : "显示\(title)")
                .accessibilityLabel(revealed ? "隐藏\(title)" : "显示\(title)")
            }
            .disabled(SettingsEnvironment.overrides(environment))
            if SettingsEnvironment.overrides(environment) {
                Text("由环境变量 \(environment) 提供，当前会话使用该值。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SettingsSaveBar<Value: Equatable>: View {
    @ObservedObject var draft: SettingsDraft<Value>
    var body: some View {
        HStack {
            if let status = draft.status {
                Text(status).font(.callout).foregroundStyle(draft.isError ? Color.red : Color.secondary)
            } else if draft.isDirty {
                Text("有未保存的修改").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("撤销修改") { draft.revert() }.disabled(!draft.isDirty)
            Button("保存") { draft.save() }.disabled(!draft.isDirty)
                .keyboardShortcut("s", modifiers: .command)
        }
        .padding()
    }
}
