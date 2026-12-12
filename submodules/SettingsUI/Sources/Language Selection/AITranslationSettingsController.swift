import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext
import TranslateUI

private struct AITranslationSettingsEntry: ItemListNodeEntry {
    let section: ItemListSectionId
    let stableId: Int32
    let signature: String
    let generate: () -> ListViewItem

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        return self.generate()
    }

    static func ==(lhs: AITranslationSettingsEntry, rhs: AITranslationSettingsEntry) -> Bool {
        return lhs.signature == rhs.signature
    }

    static func <(lhs: AITranslationSettingsEntry, rhs: AITranslationSettingsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }
}

private enum AITranslationSettingsSection: Int32 {
    case enable = 0
    case provider = 1
    case behavior = 2
}

private func presentAITranslationMessage(context: AccountContext, title: String, message: String) {
    guard let controller = context.sharedContext.mainWindow?.viewController as? NavigationController else {
        return
    }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default, handler: nil))
    controller.present(alert, animated: true, completion: nil)
}

private func presentAITranslationProviderPicker(context: AccountContext) {
    guard let controller = context.sharedContext.mainWindow?.viewController as? NavigationController else {
        return
    }
    let alert = UIAlertController(title: "选择服务商", message: nil, preferredStyle: .actionSheet)
    for provider in AITranslationProvider.allCases {
        alert.addAction(UIAlertAction(title: provider.displayName, style: .default, handler: { _ in
            var configuration = AITranslationSettingsStore.shared.configuration.withEndpointAndModel(for: provider)
            configuration.provider = provider
            AITranslationSettingsStore.shared.configuration = configuration
        }))
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
    if let popover = alert.popoverPresentationController {
        popover.sourceView = controller.view
        popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1.0, height: 1.0)
    }
    controller.present(alert, animated: true, completion: nil)
}

private func aiTranslationSettingsEntries(presentationData: PresentationData, context: AccountContext) -> [AITranslationSettingsEntry] {
    let store = AITranslationSettingsStore.shared
    let configuration = store.configuration
    let listPresentation = ItemListPresentationData(presentationData)
    let theme = presentationData.theme

    var entries: [AITranslationSettingsEntry] = []
    var index: Int32 = 0

    func append(_ signature: String, _ section: AITranslationSettingsSection, _ generate: @escaping () -> ListViewItem) {
        entries.append(AITranslationSettingsEntry(section: section.rawValue, stableId: index, signature: signature, generate: generate))
        index += 1
    }

    append("header-enable", .enable, {
        ItemListSectionHeaderItem(presentationData: listPresentation, text: "AI 翻译", sectionId: AITranslationSettingsSection.enable.rawValue)
    })

    append("enable-\(configuration.isEnabled)", .enable, {
        ItemListSwitchItem(presentationData: listPresentation, title: "启用 AI 翻译", text: "翻译消息与按钮文字，优先使用你配置的 AI 服务", value: configuration.isEnabled, sectionId: AITranslationSettingsSection.enable.rawValue, style: .blocks, updated: { value in
            var updated = AITranslationSettingsStore.shared.configuration
            updated.isEnabled = value
            AITranslationSettingsStore.shared.configuration = updated
        })
    })

    append("header-provider", .provider, {
        ItemListSectionHeaderItem(presentationData: listPresentation, text: "服务商", sectionId: AITranslationSettingsSection.provider.rawValue)
    })

    append("provider-\(configuration.provider.rawValue)", .provider, {
        ItemListActionItem(presentationData: listPresentation, title: "服务商：" + configuration.provider.displayName, kind: .generic, alignment: .natural, sectionId: AITranslationSettingsSection.provider.rawValue, style: .blocks, action: {
            presentAITranslationProviderPicker(context: context)
        })
    })

    append("endpoint-\(configuration.endpoint)", .provider, {
        ItemListSingleLineInputItem(presentationData: listPresentation, title: NSAttributedString(string: "接口地址", font: Font.regular(17.0), textColor: theme.list.itemPrimaryTextColor), text: configuration.endpoint, placeholder: "https://api.deepseek.com/chat/completions", type: .regular(capitalization: false, autocorrection: false), clearType: .always, sectionId: AITranslationSettingsSection.provider.rawValue, textUpdated: { value in
            AITranslationSettingsStore.shared.updateSilently { current in
                current.endpoint = value
            }
        }, action: {})
    })

    append("model-\(configuration.model)", .provider, {
        ItemListSingleLineInputItem(presentationData: listPresentation, title: NSAttributedString(string: "模型", font: Font.regular(17.0), textColor: theme.list.itemPrimaryTextColor), text: configuration.model, placeholder: "deepseek-chat", type: .regular(capitalization: false, autocorrection: false), clearType: .always, sectionId: AITranslationSettingsSection.provider.rawValue, textUpdated: { value in
            AITranslationSettingsStore.shared.updateSilently { current in
                current.model = value
            }
        }, action: {})
    })

    append("apikey-\(store.apiKey(for: configuration.provider).isEmpty)", .provider, {
        ItemListSingleLineInputItem(presentationData: listPresentation, title: NSAttributedString(string: "API Key", font: Font.regular(17.0), textColor: theme.list.itemPrimaryTextColor), text: store.apiKey(for: configuration.provider), placeholder: "sk-...", type: .password, clearType: .always, sectionId: AITranslationSettingsSection.provider.rawValue, textUpdated: { value in
            AITranslationSettingsStore.shared.setAPIKeySilently(value, for: configuration.provider)
        }, action: {})
    })

    append("test", .provider, {
        ItemListActionItem(presentationData: listPresentation, title: "测试连接", kind: .generic, alignment: .natural, sectionId: AITranslationSettingsSection.provider.rawValue, style: .blocks, action: {
            let configuration = AITranslationSettingsStore.shared.configuration
            let apiKey = AITranslationSettingsStore.shared.apiKey
            AITranslationClient.shared.test(configuration: configuration, apiKey: apiKey, completion: { result in
                Queue.mainQueue().async {
                    switch result {
                    case let .success(text):
                        presentAITranslationMessage(context: context, title: "连接成功", message: "模型返回：" + text)
                    case let .failure(error):
                        presentAITranslationMessage(context: context, title: "连接失败", message: error.displayMessage)
                    }
                }
            })
        })
    })

    append("header-behavior", .behavior, {
        ItemListSectionHeaderItem(presentationData: listPresentation, text: "行为", sectionId: AITranslationSettingsSection.behavior.rawValue)
    })

    append("buttons-\(configuration.translateButtons)", .behavior, {
        ItemListSwitchItem(presentationData: listPresentation, title: "翻译按钮文字", text: "按钮显示译文，点击时仍发送原文", value: configuration.translateButtons, sectionId: AITranslationSettingsSection.behavior.rawValue, style: .blocks, updated: { value in
            var updated = AITranslationSettingsStore.shared.configuration
            updated.translateButtons = value
            AITranslationSettingsStore.shared.configuration = updated
        })
    })

    append("fallback-\(configuration.fallbackToOfficial)", .behavior, {
        ItemListSwitchItem(presentationData: listPresentation, title: "AI 失败时用官方翻译", text: "网络错误或额度用尽时自动回退", value: configuration.fallbackToOfficial, sectionId: AITranslationSettingsSection.behavior.rawValue, style: .blocks, updated: { value in
            var updated = AITranslationSettingsStore.shared.configuration
            updated.fallbackToOfficial = value
            AITranslationSettingsStore.shared.configuration = updated
        })
    })

    return entries
}

public func aiTranslationSettingsController(context: AccountContext) -> ViewController {
    let statePromise = ValuePromise<AITranslationConfiguration>(AITranslationSettingsStore.shared.configuration, ignoreRepeated: false)
    let observer = NotificationCenter.default.addObserver(forName: aiTranslationSettingsChangedNotification, object: nil, queue: .main, using: { _ in
        statePromise.set(AITranslationSettingsStore.shared.configuration)
    })
    let observerDisposable = ActionDisposable {
        NotificationCenter.default.removeObserver(observer)
    }

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, statePromise.get())
    |> map { presentationData, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text("AI 翻译"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: aiTranslationSettingsEntries(presentationData: presentationData, context: context), style: .blocks, animateChanges: false)
        return (controllerState, (listState, ()))
    }
    |> afterDisposed {
        observerDisposable.dispose()
    }

    let controller = ItemListController(context: context, state: signal)
    controller.alwaysSynchronous = true
    return controller
}
