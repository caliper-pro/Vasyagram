import AccountContext
import AlertUI
import ChatInterfaceState
import ChatPresentationInterfaceState
import Display
import Foundation
import LocalizedPeerData
import PlatformRestrictionMatching
import PresentationDataUtils
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

private struct SGImageSelection: Equatable {
    struct Revision: Equatable {
        let id: EngineMessage.Id
        let stableId: UInt32
        let version: UInt32
    }

    let revisions: [Revision]
    let messages: [SGExportMessage]
}

extension ChatControllerImpl {
    func sgShareSelectedMessages() {
        guard let ids = self.presentationInterfaceState.interfaceState.selectionState?.selectedIds, !ids.isEmpty else { return }
        self.commitPurposefulAction()
        self.sgLoadShareSelection(ids) { [weak self] messages in
            guard let self, self.isViewLoaded, self.view.window != nil,
                  self.presentationInterfaceState.interfaceState.selectionState?.selectedIds == ids else { return }
            guard let messages else {
                self.sgSelectionUnavailable()
                return
            }
            guard let export = self.sgImageMessages(messages) else {
                self.sgShareOriginals(messages)
                return
            }

            let russian = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
            let sheet = ActionSheetController(presentationData: self.presentationData)
            var asImage: Bool?
            sheet.setItemGroups([
                ActionSheetItemGroup(items: [
                    ActionSheetButtonItem(title: self.presentationData.strings.Conversation_ContextMenuShare, action: { [weak sheet] in
                        asImage = false
                        sheet?.dismissAnimated()
                    }),
                    ActionSheetButtonItem(title: russian ? "Экспорт в PNG" : "Export as PNG", action: { [weak sheet] in
                        asImage = true
                        sheet?.dismissAnimated()
                    })
                ]),
                ActionSheetItemGroup(items: [ActionSheetButtonItem(title: self.presentationData.strings.Common_Cancel, action: { [weak sheet] in
                    sheet?.dismissAnimated()
                })])
            ])
            sheet.dismissed = { [weak self] cancelled in
                guard !cancelled, let asImage else { return }
                self?.sgLoadShareSelection(ids) { [weak self] current in
                    guard let self, self.isViewLoaded, self.view.window != nil,
                          self.presentationInterfaceState.interfaceState.selectionState?.selectedIds == ids else { return }
                    guard let current, !asImage || self.sgImageMessages(current) == export else {
                        self.sgSelectionUnavailable()
                        return
                    }
                    if asImage {
                        self.sgPreviewImageMessages(export, ids: ids, russian: russian)
                    } else {
                        self.sgShareOriginals(current)
                    }
                }
            }
            self.present(sheet, in: .window(.root))
        }
    }

    /// Repeat the selection panel's permission check after each modal, including both peers' copy protection.
    private func sgLoadShareSelection(_ ids: Set<EngineMessage.Id>, completion: @escaping ([EngineRawMessage]?) -> Void) {
        let actions = self.context.sharedContext.chatAvailableMessageActions(engine: self.context.engine, accountPeerId: self.context.account.peerId, messageIds: ids, keepUpdated: false)
        let selection = self.context.engine.data.get(EngineDataMap(ids.map(TelegramEngine.EngineData.Item.Messages.Message.init)))
        let _ = (combineLatest(actions, selection) |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak self] actions, values in
            guard let self, self.presentationInterfaceState.interfaceState.selectionState?.selectedIds == ids,
                  !self.presentationInterfaceState.copyProtectionEnabled,
                  !actions.isCopyProtected, actions.options.contains([.forward, .externalShare]) else {
                completion(nil)
                return
            }
            let messages = values.values.compactMap { $0?._asMessage() }.sorted { $0.index < $1.index }
            guard messages.count == ids.count, messages.allSatisfy({ !$0.isCopyProtected() && !$0.containsSecretMedia }) else {
                completion(nil)
                return
            }
            completion(messages)
        })
    }

    private func sgSelectionUnavailable() {
        let russian = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let text = russian ? "Выбранные сообщения изменились или недоступны для отправки." : "The selected messages have changed or can no longer be shared."
        self.present(textAlertController(context: self.context, updatedPresentationData: self.updatedPresentationData, title: nil, text: text, actions: [TextAlertAction(type: .defaultAction, title: self.presentationData.strings.Common_OK, action: {})]), in: .window(.root))
    }

    private func sgShareOriginals(_ messages: [EngineRawMessage]) {
        self.updateChatPresentationInterfaceState(animated: true, interactive: true, { $0.updatedInterfaceState({ $0.withoutSelectionState() }) })
        let shareController = self.context.sharedContext.makeShareScreen(context: self.context, params: ShareControllerParams(subject: .messages(messages), externalShare: true, immediateExternalShare: true, updatedPresentationData: self.updatedPresentationData))
        self.chatDisplayNode.dismissInput()
        self.present(shareController, in: .window(.root))
    }

    /// A plain-text conversion must never reveal protected, ephemeral, hidden or restricted content.
    func sgAllowsPlainMessageContent(_ message: EngineRawMessage, migratedThrough: EngineMessage.Id? = nil) -> Bool {
        guard let chatId = self.chatLocation.peerId, chatId.namespace != Namespaces.Peer.SecretChat,
              message.id.namespace == Namespaces.Message.Cloud, !self.presentationInterfaceState.isNotAccessible,
              !self.presentationInterfaceState.copyProtectionEnabled, !self.presentationInterfaceState.myCopyProtectionEnabled,
              !message.isCopyProtected(), !message.containsSecretMedia, !message.isSelfExpiring,
              !message.isEphemeral, message.activeEphemeralReplacementMessage == nil, message.adAttribute == nil,
              !message.flags.isSending, !message.flags.contains(.Failed), let peer = message.peers[message.id.peerId] else { return false }
        if let migratedThrough {
            guard self.chatLocation == .peer(id: chatId), self.sgHistoryMigration == migratedThrough,
                  message.id.peerId == migratedThrough.peerId, message.id.id <= migratedThrough.id,
                  let group = peer as? TelegramGroup, group.migrationReference.map({ $0.peerId == chatId }) ?? true else { return false }
        } else if message.id.peerId != chatId { return false }
        let settings = self.context.currentContentSettings.with { $0 }
        guard peer.restrictionText(platform: "ios", contentSettings: settings) == nil,
              !message.isRestricted(platform: "ios", contentSettings: settings),
              !message.isSensitiveContent(platform: "ios", contentSettings: settings) else { return false }
        for attribute in message.attributes {
            if attribute is MediaSpoilerMessageAttribute || attribute is RichTextMessageAttribute { return false }
            if let entities = attribute as? TextEntitiesMessageAttribute, entities.entities.contains(where: { $0.type == .Spoiler }) { return false }
        }
        return true
    }

    private func sgImageMessages(_ messages: [EngineRawMessage]) -> SGImageSelection? {
        guard (1 ... SGMessageImageExport.limit).contains(messages.count) else { return nil }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        var result: [SGExportMessage] = []
        for message in messages {
            guard self.sgAllowsPlainMessageContent(message), let peer = message.peers[message.id.peerId] else { return nil }
            var photo: URL?
            for media in message.media {
                if media is TelegramMediaWebpage { continue }
                guard let image = media as? TelegramMediaImage, photo == nil,
                      let representation = largestImageRepresentation(image.representations),
                      let path = self.context.engine.resources.completedResourcePath(id: EngineMediaResource.Id(representation.resource.id)) else { return nil }
                photo = URL(fileURLWithPath: path)
            }
            guard photo != nil || !message.text.isEmpty else { return nil }
            let channel: String?
            if let broadcast = peer as? TelegramChannel, case .broadcast = broadcast.info {
                channel = broadcast.title
            } else if let broadcast = message.effectiveAuthor as? TelegramChannel, case .broadcast = broadcast.info {
                channel = broadcast.title
            } else {
                channel = nil
            }
            let author = channel == nil ? message.effectiveAuthor.map { EnginePeer($0).displayTitle(strings: self.presentationData.strings, displayOrder: self.presentationData.nameDisplayOrder) } : nil
            let time = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.timestamp)))
            result.append(SGExportMessage(text: message.text, photo: photo, outgoing: !message.effectivelyIncoming(self.context.account.peerId), channel: channel, author: author, time: time))
        }
        // Text and file paths alone cannot distinguish edits to entities or a replaced message.
        let revisions = messages.map { SGImageSelection.Revision(id: $0.id, stableId: $0.stableId, version: $0.stableVersion) }
        return SGImageSelection(revisions: revisions, messages: result)
    }

    private func sgPreviewImageMessages(_ selection: SGImageSelection, ids: Set<EngineMessage.Id>, russian: Bool) {
        let options = SGMessageImageOptions(watermark: SGExteraSettings.messageExportWatermark, source: SGExteraSettings.messageExportSource, authors: SGExteraSettings.messageExportAuthors, time: SGExteraSettings.messageExportTime)
        let preview = SGMessageImagePreview(messages: selection.messages, options: options, russian: russian, dark: self.presentationData.theme.overallDarkAppearance, saveOptions: { options in
            SGExteraSettings.messageExportWatermark = options.watermark
            SGExteraSettings.messageExportSource = options.source
            SGExteraSettings.messageExportAuthors = options.authors
            SGExteraSettings.messageExportTime = options.time
        }, validate: { [weak self] completion in
            guard let self else { completion(false); return }
            self.sgLoadShareSelection(ids) { [weak self] current in
                guard let self, let current else { completion(false); return }
                completion(self.sgImageMessages(current) == selection)
            }
        })
        self.chatDisplayNode.dismissInput()
        self.context.sharedContext.applicationBindings.presentNativeController(UINavigationController(rootViewController: preview))
    }
}
