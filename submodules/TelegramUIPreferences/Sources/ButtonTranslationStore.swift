import Foundation

/// 按钮文案译文缓存。只服务显示层：点击回调永远拿原文，不污染消息数据。
/// 放在 TelegramUIPreferences 里是为了让聊天输入条和消息气泡这类底层组件直接引用，
/// 不引入 UI 层依赖，也不会和 TranslateUI 形成 Bazel 依赖环。
public let buttonTranslationCacheUpdatedNotification = Notification.Name("org.kunkun.buttonTranslationCacheUpdated")

public final class ButtonTranslationStore {
    public static let shared = ButtonTranslationStore()

    private let lock = NSLock()
    private var cache: [String: String] = [:]
    private var inFlight: Set<String> = []

    /// 译文语言，默认简体中文；消息翻译实际发生时由 TranslateUI 同步成真实目标语言。
    public var targetLanguage: String = "zh-Hans"

    /// 由 TranslateUI 在安装翻译服务时注入：负责把一批文案交给 AI/官方翻译。
    public var requestProvider: (([String], String) -> Void)?

    private init() {
    }

    private func key(_ text: String, _ language: String) -> String {
        return language + "\u{1}" + text
    }

    public func translatedTitle(_ text: String, language: String? = nil) -> String? {
        let language = language ?? self.targetLanguage
        let cacheKey = self.key(text, language)
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.cache[cacheKey]
    }

    public func clear() {
        self.lock.lock()
        self.cache.removeAll()
        self.lock.unlock()
    }

    /// 把一批按钮文案排进翻译队列：已缓存/在途的跳过，同一批合并成一次请求。
    public func pretranslate(_ texts: [String], language: String? = nil) {
        guard let provider = self.requestProvider else {
            return
        }
        let language = language ?? self.targetLanguage
        var pending: [String] = []
        self.lock.lock()
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }
            let cacheKey = self.key(text, language)
            if self.cache[cacheKey] != nil || self.inFlight.contains(cacheKey) {
                continue
            }
            self.inFlight.insert(cacheKey)
            pending.append(text)
            if pending.count >= 40 {
                break
            }
        }
        self.lock.unlock()

        guard !pending.isEmpty else {
            return
        }
        provider(pending, language)
    }

    /// 翻译结果回填：keys 必须与请求顺序一一对应。
    public func applyTranslations(_ translations: [String?], for texts: [String], language: String) {
        self.lock.lock()
        for (index, text) in texts.enumerated() {
            let cacheKey = self.key(text, language)
            self.inFlight.remove(cacheKey)
            if index < translations.count, let translated = translations[index], !translated.isEmpty, self.cache[cacheKey] == nil {
                self.cache[cacheKey] = translated
            }
        }
        self.lock.unlock()

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: buttonTranslationCacheUpdatedNotification, object: nil)
        }
    }
}
