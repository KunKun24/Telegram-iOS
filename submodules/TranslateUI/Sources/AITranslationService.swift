import Foundation
import TelegramCore
import TelegramUIPreferences
import SwiftSignalKit
import AccountContext
import MtProtoKit

/// 接在 Telegram 的 ExperimentalInternalTranslationService 上：
/// 先走用户自己填的 AI，失败后可选回落 Telegram 官方翻译。
public final class AITranslationService: ExperimentalInternalTranslationService {
    private weak var accountContext: AccountContext?

    public init(accountContext: AccountContext) {
        self.accountContext = accountContext
    }

    public func translate(texts: [AnyHashable: String], fromLang: String, toLang: String) -> Signal<[AnyHashable: String]?, NoError> {
        let items: [(AnyHashable, String)] = texts.map { ($0.key, $0.value) }
        let store = AITranslationSettingsStore.shared
        let configuration = store.configuration
        let apiKey = store.isReady ? store.apiKey : ""

        guard configuration.isEnabled, !apiKey.isEmpty, !configuration.endpoint.isEmpty, !configuration.model.isEmpty else {
            return self.officialTranslate(items: items, toLang: toLang, fallbackEnabled: true)
        }

        let aiSignal = Signal<[AnyHashable: String]?, NoError> { subscriber in
            AITranslationClient.shared.translate(texts: items.map { $0.1 }, fromLang: fromLang, toLang: toLang, configuration: configuration, apiKey: apiKey, completion: { result in
                switch result {
                case let .success(translated):
                    if translated.count == items.count {
                        var output: [AnyHashable: String] = [:]
                        for (index, item) in items.enumerated() {
                            output[item.0] = translated[index]
                        }
                        subscriber.putNext(output)
                        subscriber.putCompletion()
                    } else {
                        subscriber.putNext(nil)
                        subscriber.putCompletion()
                    }
                case .failure:
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                }
            })
            return ActionDisposable {
            }
        }

        let fallback = self.officialTranslate(items: items, toLang: toLang, fallbackEnabled: configuration.fallbackToOfficial)
        return aiSignal
        |> mapToSignal { result -> Signal<[AnyHashable: String]?, NoError> in
            if let result = result {
                return .single(result)
            }
            return fallback
        }
    }

    private func officialTranslate(items: [(AnyHashable, String)], toLang: String, fallbackEnabled: Bool) -> Signal<[AnyHashable: String]?, NoError> {
        guard fallbackEnabled, let context = self.accountContext else {
            return .single(nil)
        }
        var ids: [EngineMessage.Id] = []
        for item in items {
            guard let id = item.0 as? EngineMessage.Id else {
                return .single(nil)
            }
            ids.append(id)
        }
        guard !ids.isEmpty else {
            return .single(nil)
        }
        let request: Signal<Void, NoError> = context.engine.messages.translateMessages(messageIds: ids, fromLang: nil, toLang: toLang, enableLocalIfPossible: false)
        |> map { _ -> Void in
            return ()
        }
        |> `catch` { _ -> Signal<Void, NoError> in
            return .single(())
        }
        return request
        |> mapToSignal { _ -> Signal<[AnyHashable: String]?, NoError> in
            return context.account.postbox.transaction { transaction -> [AnyHashable: String]? in
                var output: [AnyHashable: String] = [:]
                for id in ids {
                    guard let message = transaction.getMessage(id) else {
                        continue
                    }
                    if let attribute = message.attributes.first(where: { $0 is TranslationMessageAttribute }) as? TranslationMessageAttribute, attribute.toLang == toLang {
                        output[id] = attribute.text
                    }
                }
                if output.isEmpty {
                    return nil
                }
                return output
            }
        }
    }
}

/// 若当前已配置 AI，就把全局翻译服务换成我们的实现；否则保持系统实现。
public func installAITranslationService(accountContext: AccountContext) {
    guard AITranslationSettingsStore.shared.isReady else {
        return
    }
    engineExperimentalInternalTranslationService = AITranslationService(accountContext: accountContext)

    ButtonTranslationStore.shared.requestProvider = { texts, language in
        let store = AITranslationSettingsStore.shared
        let configuration = store.configuration
        guard configuration.isEnabled, configuration.translateButtons, store.isReady else {
            ButtonTranslationStore.shared.applyTranslations([String?](repeating: nil, count: texts.count), for: texts, language: language)
            return
        }
        AITranslationClient.shared.translate(texts: texts, fromLang: "", toLang: language, configuration: configuration, apiKey: store.apiKey, completion: { result in
            switch result {
            case let .success(translated):
                ButtonTranslationStore.shared.applyTranslations(translated.map { Optional($0) }, for: texts, language: language)
            case .failure:
                ButtonTranslationStore.shared.applyTranslations([String?](repeating: nil, count: texts.count), for: texts, language: language)
            }
        })
    }
}
