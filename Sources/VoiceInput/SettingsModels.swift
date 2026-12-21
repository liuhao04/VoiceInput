import Combine
import Foundation

/// Window-owned drafts survive page navigation. A failed write never advances the baseline.
final class SettingsDraft<Value: Equatable>: ObservableObject {
    @Published var value: Value
    @Published private(set) var saved: Value
    @Published var status: String?
    @Published var isError = false
    private let persist: (Value) throws -> Void

    init(value: Value, persist: @escaping (Value) throws -> Void) {
        self.value = value
        self.saved = value
        self.persist = persist
    }

    var isDirty: Bool { value != saved }

    @discardableResult func save() -> Bool {
        do {
            try persist(value)
            saved = value
            status = "已保存"
            isError = false
            return true
        } catch {
            status = error.localizedDescription
            isError = true
            return false
        }
    }

    func revert() {
        value = saved
        status = nil
        isError = false
    }
}

enum SettingsValidationError: LocalizedError {
    case missingASRCredentials
    case missingAPIKey
    var errorDescription: String? {
        switch self {
        case .missingASRCredentials: return "App ID、Access Token 和 Resource ID 不能为空。"
        case .missingAPIKey: return "请先填写 API Key。"
        }
    }
}

struct ASRSettingsValues: Equatable {
    var appID: String
    var token: String
    var resourceID: String
    var boostingID: String

    static var current: Self {
        Self(appID: Config.volcAppId, token: Config.volcAccessToken,
             resourceID: Config.volcResourceId, boostingID: Config.boostingTableId)
    }

    var recordingIssue: String? {
        let fields = [("App ID", appID), ("Access Token", token), ("Resource ID", resourceID)]
        let missing = fields.filter { $0.1.settingsTrimmed.isEmpty }.map { $0.0 }
        guard !missing.isEmpty else { return nil }
        return "缺少" + missing.joined(separator: "、") + "，请到「设置 → 语音识别」填写"
    }

    func validate() throws {
        guard recordingIssue == nil else { throw SettingsValidationError.missingASRCredentials }
    }

    func persist() throws {
        try validate()
        var credentials = CredentialsStore.load()
        if !SettingsEnvironment.overrides("VOLC_APP_ID") { credentials["volcAppId"] = appID.settingsTrimmed }
        if !SettingsEnvironment.overrides("VOLC_ACCESS_TOKEN") { credentials["volcAccessToken"] = token.settingsTrimmed }
        if !SettingsEnvironment.overrides("VOLC_BOOSTING_TABLE_ID") { credentials["boostingTableId"] = boostingID.settingsTrimmed }
        try CredentialsStore.save(credentials)
        Config.volcResourceId = resourceID.settingsTrimmed
    }
}

struct CorrectionSettingsValues: Equatable {
    var service: CorrectionService
    var apiKey: String

    static var current: Self { Self(service: Config.correctionService, apiKey: Config.correctionAPIKey) }

    func persist() throws {
        if Config.correctionEnabled && apiKey.settingsTrimmed.isEmpty {
            throw SettingsValidationError.missingAPIKey
        }
        var credentials = CredentialsStore.load()
        switch service {
        case .glm:
            if !SettingsEnvironment.overrides("GLM_API_KEY") { credentials["glmApiKey"] = apiKey.settingsTrimmed }
        }
        try CredentialsStore.save(credentials)
        Config.correctionService = service
    }

    func requestConfiguration(quality: CorrectionQuality, timeout: Double, removeFillers: Bool) -> CorrectionRequestConfiguration {
        CorrectionRequestConfiguration(service: service, model: quality.model(for: service),
                                       apiKey: apiKey.settingsTrimmed, timeout: timeout, removeFillers: removeFillers)
    }
}

enum SettingsEnvironment {
    static func overrides(_ name: String) -> Bool {
        // Config treats even an explicitly empty environment value as an override.
        ProcessInfo.processInfo.environment[name] != nil
    }
}

extension String {
    var settingsTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, shortcuts, recognition, correction, dictionary, replacements, privacy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "通用"
        case .shortcuts: return "快捷键"
        case .recognition: return "语音识别"
        case .correction: return "AI 修正"
        case .dictionary: return "专名词典"
        case .replacements: return "强制替换"
        case .privacy: return "历史与隐私"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .recognition: return "mic"
        case .correction: return "wand.and.stars"
        case .dictionary: return "character.book.closed"
        case .replacements: return "arrow.left.arrow.right"
        case .privacy: return "hand.raised"
        }
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var selection: SettingsPage? {
        didSet {
            if let selection { UserDefaults.standard.set(selection.rawValue, forKey: "settingsSelectedPage") }
        }
    }
    init() {
        selection = UserDefaults.standard.string(forKey: "settingsSelectedPage").flatMap(SettingsPage.init(rawValue:)) ?? .general
    }
}
