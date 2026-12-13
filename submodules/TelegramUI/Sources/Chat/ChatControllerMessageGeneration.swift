import AccountContext
import ChatInterfaceState
import ChatPresentationInterfaceState
import ContextUI
import Display
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

extension ChatControllerImpl {
    private func sgCanGenerate(_ message: EngineRawMessage) -> Bool {
        guard SGExteraSettings.showGenerateButton, self.presentationInterfaceState.subject == nil,
              self.presentationInterfaceState.interfaceState.selectionState == nil,
              !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.media.allSatisfy({ $0 is TelegramMediaWebpage || $0 is TelegramMediaImage || $0 is TelegramMediaFile }),
              self.sgAllowsPlainMessageContent(message),
              (self.context.currentAppConfiguration.with({ $0 }).data?["ios_disable_ai_chat"] as? Double) != 1.0 else { return false }
        return SGMessageGeneration.available
    }

    private var sgCanInsertGeneration: Bool {
        let state = self.presentationInterfaceState
        guard canSendMessagesToChat(state), state.interfaceState.editMessage == nil,
              state.interfaceState.mediaDraftState == nil, self.interfaceInteraction != nil else { return false }
        if let group = state.renderedPeer?.peer as? TelegramGroup { return !group.hasBannedPermission(.banSendText) }
        if let channel = state.renderedPeer?.peer as? TelegramChannel { return channel.hasBannedPermission(.banSendText) == nil }
        return true
    }

    func sgGenerationAction(_ message: EngineRawMessage) -> ContextMenuItem? {
        guard self.sgCanGenerate(message) else { return nil }
        let russian = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let location = self.chatLocation
        let valid = { [weak self] () -> Bool in
            guard let self, self.isNodeLoaded, self.chatLocation == location,
                  let current = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id)?._asMessage(),
                  current.stableId == message.stableId, current.stableVersion == message.stableVersion,
                  current.text == message.text else { return false }
            return self.sgCanGenerate(current)
        }
        return .action(ContextMenuActionItem(text: russian ? "Сгенерировать" : "Generate", icon: { theme in
            return UIImage(systemName: "sparkles")?.withTintColor(theme.contextMenu.primaryColor, renderingMode: .alwaysOriginal)
        }, action: { [weak self] controller, _ in
            controller?.dismiss(completion: { [weak self] in
                guard let self, self.view.window != nil, valid() else { return }
                var insert: ((String) -> Bool)?
                if self.sgCanInsertGeneration {
                    insert = { [weak self] result in
                        guard let self, self.sgCanInsertGeneration, let interaction = self.interfaceInteraction else { return false }
                        interaction.updateTextInputStateAndMode { input, _ in
                            let range = NSRange(location: input.selectionRange.lowerBound, length: input.selectionRange.count)
                            return (input.replacingFlatRange(range, with: NSAttributedString(string: result)), .text)
                        }
                        return true
                    }
                }
                let sheet = SGMessageGenerationController(message: message.text, russian: russian, valid: valid, insert: insert)
                let navigation = UINavigationController(rootViewController: sheet)
                navigation.overrideUserInterfaceStyle = self.presentationData.theme.overallDarkAppearance ? .dark : .light
                self.chatDisplayNode.dismissInput()
                self.context.sharedContext.applicationBindings.presentNativeController(navigation)
            })
        }))
    }
}
