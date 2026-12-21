import AppKit
import Combine
import AVFoundation
import ServiceManagement
import SwiftUI

struct GeneralSettingsPage: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var launchError: String?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("权限") {
                permissionRow(ok: accessibilityTrusted,
                              text: PermissionStatusText.accessibility(trusted: accessibilityTrusted),
                              hint: accessibilityTrusted ? nil : PermissionStatusText.accessibilityHint,
                              settingsURL: PermissionSettingsURL.accessibility)
                permissionRow(ok: microphoneStatus == .authorized,
                              text: PermissionStatusText.microphone(status: microphoneStatus),
                              hint: nil, settingsURL: microphoneStatus == .notDetermined ? nil : PermissionSettingsURL.microphone)
                if microphoneStatus == .notDetermined {
                    Button("允许麦克风访问") {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in
                            DispatchQueue.main.async { refreshPermissionStatus() }
                        }
                    }
                }
            }
            Section("启动") {
                Toggle("登录时启动 VoiceInput", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                            launchError = nil
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                            launchError = error.localizedDescription
                        }
                    }
                if let launchError { Text(launchError).foregroundStyle(.red) }
            }
            Section {
                LabeledContent("版本", value: Config.appVersion)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshPermissionStatus)
        .onReceive(timer) { _ in refreshPermissionStatus() }
        .onReceive(NotificationCenter.default.publisher(for: .accessibilityPermissionChanged)) { _ in refreshPermissionStatus() }
    }

    private func refreshPermissionStatus() {
        accessibilityTrusted = AXIsProcessTrusted()
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    @ViewBuilder
    private func permissionRow(ok: Bool, text: String, hint: String?, settingsURL: URL?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundColor(ok ? .secondary : .orange)
                Text(text).font(.system(size: 12))
                Spacer()
                if !ok, let url = settingsURL {
                    Button("打开系统设置") {
                        if url == PermissionSettingsURL.accessibility, !AXIsProcessTrusted() {
                            // 带 prompt 调用让 tccd 把本 app 登记进列表，否则面板里找不到它
                            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                            _ = AXIsProcessTrustedWithOptions(options)
                        }
                        NSWorkspace.shared.open(url)
                    }
                    .controlSize(.small)
                }
            }
            if let hint = hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 4)
    }

}
