import Foundation
import AccountContext
import ChatControllerInteraction
import ChatMessageItem
import ChatMessageItemCommon
import ChatMessageItemView
import ChatPresentationInterfaceState
import ContextUI
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

extension ChatControllerImpl {
    /// False preserves the legacy Swiftgram gesture path. Disabled consumes it.
    func sgPerformMessageDoubleTap(_ initialMessage: EngineRawMessage, overrideAction: SGExteraSettings.DoubleTapAction? = nil) -> Bool {
        let incoming = initialMessage.effectivelyIncoming(self.context.account.peerId)
        let action = overrideAction ?? (incoming ? SGExteraSettings.doubleTapIncomingAction : SGExteraSettings.doubleTapOutgoingAction)
        self.sgMessageDoubleTapDisposable.set(nil)
        if action == .swiftgram { return false }
        if action == .disabled { return true }
        guard self.isNodeLoaded, let interaction = self.controllerInteraction,
              self.presentationInterfaceState.interfaceState.selectionState == nil,
              let message = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(initialMessage.id)?._asMessage(),
              message.adAttribute == nil, message.activeEphemeralReplacementMessage == nil,
              !Namespaces.Message.allEphemeral.contains(message.id.namespace),
              !message.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent }) else {
            return true
        }

        switch action {
        case .swiftgram, .disabled:
            break
        case .reaction:
            if canAddMessageReactions(message: EngineMessage(message)) {
                interaction.updateMessageReaction(message, .default, false, nil)
            } else {
                self.sgDoubleTapUnavailable(message.id)
            }
        case .reply:
            if case .reply = interaction.canSetupReply(message) {
                interaction.setupReply(message.id)
            } else {
                self.sgDoubleTapUnavailable(message.id)
            }
        case .edit:
            guard !incoming, canEditMessage(context: self.context, limitsConfiguration: self.context.currentLimitsConfiguration.with { EngineConfiguration.Limits($0) }, message: message) else {
                self.sgDoubleTapUnavailable(message.id)
                return true
            }
            if !self.presentAccountFrozenInfoIfNeeded() { interaction.sgStartMessageEdit(message) }
        case .copy, .translate:
            // Reuse the actual menu closures, including rich clipboard formats,
            // current translations/summaries, transcription and cached photos.
            var messageNode: ChatMessageItemView?
            self.chatDisplayNode.historyNode.forEachItemNode { node in
                if let node = node as? ChatMessageItemView, let item = node.item, item.content.contains(where: { $0.0.id == message.id }) {
                    messageNode = node
                }
            }
            let items = contextMenuForChatPresentationInterfaceState(chatPresentationInterfaceState: self.presentationInterfaceState, context: self.context, messages: [message], controllerInteraction: interaction, selectAll: false, interfaceInteraction: self.interfaceInteraction, messageNode: messageNode, explicitTranslation: action == .translate)
            let id = action == .copy ? "sg.message.copy" : "sg.message.translate"
            self.sgMessageDoubleTapDisposable.set((items |> take(1) |> deliverOnMainQueue).start(next: { [weak self] items in
                guard let self, self.isNodeLoaded,
                      let current = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id)?._asMessage(),
                      current.stableVersion == message.stableVersion,
                      case let .list(entries) = items.content else { return }
                if action == .copy, self.presentationInterfaceState.copyProtectionEnabled || current.isCopyProtected() {
                    self.sgDoubleTapUnavailable(message.id)
                    return
                }
                for entry in entries {
                    if case let .action(item) = entry, item.id == AnyHashable(id) {
                        item.action?(ContextMenuActionItem.Action(controller: nil, dismissWithResult: { _ in }, updateAction: { _, _ in }))
                        return
                    }
                }
                self.sgDoubleTapUnavailable(message.id)
            }))
        case .forward, .save, .repeatMessage, .delete:
            let actions = self.context.sharedContext.chatAvailableMessageActions(engine: self.context.engine, accountPeerId: self.context.account.peerId, messageIds: Set([message.id]), keepUpdated: false)
            self.sgMessageDoubleTapDisposable.set((actions |> take(1) |> deliverOnMainQueue).start(next: { [weak self] actions in
                guard let self, self.isNodeLoaded,
                      let current = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id)?._asMessage(),
                      current.stableVersion == message.stableVersion else { return }
                if action == .delete {
                    guard !actions.disableDelete, !actions.options.intersection([.deleteLocally, .deleteGlobally]).isEmpty else {
                        self.sgDoubleTapUnavailable(message.id)
                        return
                    }
                    self.interfaceInteraction?.deleteMessages([current], nil, { _ in })
                } else {
                    guard actions.options.contains(.forward), !actions.isCopyProtected,
                          !self.presentationInterfaceState.copyProtectionEnabled,
                          !current.isCopyProtected(), !current.containsSecretMedia else {
                        self.sgDoubleTapUnavailable(message.id)
                        return
                    }
                    if action == .repeatMessage {
                        guard canSendMessagesToChat(self.presentationInterfaceState), current.id.peerId == self.chatLocation.peerId,
                              current.id.namespace == Namespaces.Message.Cloud else {
                            self.sgDoubleTapUnavailable(message.id)
                            return
                        }
                        if case .scheduledMessages = self.presentationInterfaceState.subject {
                            self.sgDoubleTapUnavailable(message.id)
                            return
                        }
                    }
                    let mode: String? = action == .save ? "forwardMessagesToCloud" : (action == .repeatMessage ? "repeatInCurrentChat" : nil)
                    self.interfaceInteraction?.forwardMessages([current], mode)
                }
            }))
        }
        return true
    }

    private func sgDoubleTapUnavailable(_ id: EngineMessage.Id) {
        let ru = self.presentationInterfaceState.strings.baseLanguageCode.hasPrefix("ru")
        self.controllerInteraction?.displayMessageTooltip(id, ru ? "Действие недоступно для этого сообщения" : "Action unavailable for this message", false, nil, nil)
    }
}
