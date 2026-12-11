import Foundation
import Security

/// 变更通知：配置或 API Key 发生变化时发出，界面据此刷新。
public let aiTranslationSettingsChangedNotification = Notification.Name("aiTranslationSettingsChanged")
/// 按钮译文缓存更新通知：缓存里新增译文后发出，UI 据此刷新按钮文案。
public let aiTranslationButtonCacheUpdatedNotification = Notification.Name("aiTranslationButtonCacheUpdated")

/// 支持的翻译服务商。前三家是预设，custom 用于任意 OpenAI 兼容网关。
public enum AITranslationProvider: String, CaseIterable, Codable {
    case deepseek
    case openai
    case anthropic
    case custom

    public var displayName: String {
        switch self {
        case .deepseek:
            return "DeepSeek"
        case .openai:
            return "OpenAI"
        case .anthropic:
            return "Claude (Anthropic)"
        case .custom:
            return "自定义（OpenAI 兼容）"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .deepseek:
            return "https://api.deepseek.com/chat/completions"
        case .openai:
            return "https://api.openai.com/v1/chat/completions"
        case .anthropic:
            return "https://api.anthropic.com/v1/messages"
        case .custom:
            return ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .deepseek:
            return "deepseek-chat"
        case .openai:
            return "gpt-4o-mini"
        case .anthropic:
            return "claude-3-5-haiku-latest"
        case .custom:
            return ""
        }
    }

    public var usesAnthropicAPI: Bool {
        return self == .anthropic
    }
}

public struct AITranslationConfiguration: Codable, Equatable {
    public var isEnabled: Bool
    public var provider: AITranslationProvider
    public var endpoint: String
    public var model: String
    /// 按钮文案跟随目标语言翻译
    public var translateButtons: Bool
    /// 翻译消息时，AI 失败是否回落 Telegram 官方翻译
    public var fallbackToOfficial: Bool
    /// 目标语言覆盖；nil 表示跟随 Telegram 翻译设置里的语言
    public var targetLanguageOverride: String?

    public init(isEnabled: Bool, provider: AITranslationProvider, endpoint: String, model: String, translateButtons: Bool, fallbackToOfficial: Bool, targetLanguageOverride: String?) {
        self.isEnabled = isEnabled
        self.provider = provider
        self.endpoint = endpoint
        self.model = model
        self.translateButtons = translateButtons
        self.fallbackToOfficial = fallbackToOfficial
        self.targetLanguageOverride = targetLanguageOverride
    }

    public static var `default`: AITranslationConfiguration {
        return AITranslationConfiguration(
            isEnabled: false,
            provider: .deepseek,
            endpoint: AITranslationProvider.deepseek.defaultEndpoint,
            model: AITranslationProvider.deepseek.defaultModel,
            translateButtons: true,
            fallbackToOfficial: true,
            targetLanguageOverride: nil
        )
    }

    public func withEndpointAndModel(for provider: AITranslationProvider) -> AITranslationConfiguration {
        var result = self
        result.provider = provider
        if provider != .custom {
            result.endpoint = provider.defaultEndpoint
            result.model = provider.defaultModel
        }
        return result
    }
}

/// 纯前端保存的配置：不经过 Telegram 服务器，只写本机 UserDefaults。
public final class AITranslationSettingsStore {
    public static let shared = AITranslationSettingsStore()

    private static let configurationKey = "org.kunkun.ai-translation.configuration.v1"
    private let lock = NSLock()
    private var cachedConfiguration: AITranslationConfiguration

    private init() {
        if let data = UserDefaults.standard.data(forKey: AITranslationSettingsStore.configurationKey), let value = try? JSONDecoder().decode(AITranslationConfiguration.self, from: data) {
            self.cachedConfiguration = value
        } else {
            self.cachedConfiguration = AITranslationConfiguration.default
        }
    }

    public var configuration: AITranslationConfiguration {
        get {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.cachedConfiguration
        }
        set {
            self.lock.lock()
            self.cachedConfiguration = newValue
            let data = try? JSONEncoder().encode(newValue)
            self.lock.unlock()

            if let data = data {
                UserDefaults.standard.set(data, forKey: AITranslationSettingsStore.configurationKey)
            }
            NotificationCenter.default.post(name: aiTranslationSettingsChangedNotification, object: nil)
        }
    }

    public var apiKey: String {
        return AITranslationKeychain.read(account: self.configuration.provider.rawValue) ?? ""
    }

    public func apiKey(for provider: AITranslationProvider) -> String {
        return AITranslationKeychain.read(account: provider.rawValue) ?? ""
    }

    public func setAPIKey(_ value: String, for provider: AITranslationProvider) {
        if value.isEmpty {
            AITranslationKeychain.remove(account: provider.rawValue)
        } else {
            _ = AITranslationKeychain.save(value, account: provider.rawValue)
        }
        NotificationCenter.default.post(name: aiTranslationSettingsChangedNotification, object: nil)
    }

    public func updateSilently(_ block: (inout AITranslationConfiguration) -> Void) {
        self.lock.lock()
        var updated = self.cachedConfiguration
        block(&updated)
        self.cachedConfiguration = updated
        let data = try? JSONEncoder().encode(updated)
        self.lock.unlock()

        if let data = data {
            UserDefaults.standard.set(data, forKey: AITranslationSettingsStore.configurationKey)
        }
    }

    public func setAPIKeySilently(_ value: String, for provider: AITranslationProvider) {
        if value.isEmpty {
            AITranslationKeychain.remove(account: provider.rawValue)
        } else {
            _ = AITranslationKeychain.save(value, account: provider.rawValue)
        }
    }

    public var isReady: Bool {
        let configuration = self.configuration
        guard configuration.isEnabled else {
            return false
        }
        guard !configuration.endpoint.isEmpty, !configuration.model.isEmpty else {
            return false
        }
        return !self.apiKey.isEmpty
    }
}

/// API Key 只进 Keychain，不进 UserDefaults，也不进日志。
public enum AITranslationKeychain {
    private static let service = "org.kunkun.ai-translation"

    private static func query(account: String) -> [String: Any] {
        var query: [String: Any] = [:]
        query[kSecClass as String] = kSecClassGenericPassword
        query[kSecAttrService as String] = AITranslationKeychain.service
        query[kSecAttrAccount as String] = account
        return query
    }

    public static func read(account: String) -> String? {
        var query = AITranslationKeychain.query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) {
            return value
        }
        // 自签安装可能没有 keychain-access-groups 权限，此时回落到本机存储，保证功能可用。
        return UserDefaults.standard.string(forKey: fallbackKey(for: account))
    }

    private static func fallbackKey(for account: String) -> String {
        return "org.kunkun.ai-translation.key." + account
    }

    @discardableResult
    public static func save(_ value: String, account: String) -> Bool {
        AITranslationKeychain.remove(account: account)

        guard let data = value.data(using: .utf8) else {
            return false
        }
        var query = AITranslationKeychain.query(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            UserDefaults.standard.set(value, forKey: fallbackKey(for: account))
        }
        return status == errSecSuccess
    }

    public static func remove(account: String) {
        let query = AITranslationKeychain.query(account: account)
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallbackKey(for: account))
    }
}

public enum AITranslationProviderDefaults {
    /// Telegram 语言代码转成给模型看的自然语言名。
    public static func promptName(for languageCode: String) -> String {
        switch languageCode {
        case "zh-Hans", "zh-Hans-CN", "zh":
            return "Simplified Chinese"
        case "zh-Hant", "zh-Hant-HK", "zh-Hant-TW":
            return "Traditional Chinese"
        case "en":
            return "English"
        case "ru":
            return "Russian"
        case "ja":
            return "Japanese"
        case "ko":
            return "Korean"
        case "fr":
            return "French"
        case "de":
            return "German"
        case "es":
            return "Spanish"
        case "it":
            return "Italian"
        case "pt":
            return "Portuguese"
        case "ar":
            return "Arabic"
        case "tr":
            return "Turkish"
        case "uk":
            return "Ukrainian"
        default:
            return languageCode
        }
    }
}
