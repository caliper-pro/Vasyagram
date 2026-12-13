import AccountContext
import ChatPresentationInterfaceState
import ContextUI
import Display
import LocalizedPeerData
import PlatformRestrictionMatching
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

// Disposing a Signal does not call its completion. AsyncStream also resumes the suspended
// reader on cancellation, so the export can release its scratch files during an offline request.
func sgExportValue<T, E>(_ signal: Signal<T, E>) async throws -> T? {
    try Task.checkCancellation()
    let stream = AsyncStream<T> { continuation in
        let disposable = (signal |> take(1)).start(next: { value in
            continuation.yield(value)
        }, error: { _ in continuation.finish() }, completed: { continuation.finish() })
        continuation.onTermination = { _ in disposable.dispose() }
    }
    var iterator = stream.makeAsyncIterator()
    let value = await iterator.next()
    try Task.checkCancellation()
    return value
}

extension ChatControllerImpl {
    var sgHistoryMigration: EngineMessage.Id? {
        guard case let .peer(peerId) = self.chatLocation, peerId.namespace == Namespaces.Peer.CloudChannel,
              let view = self.contentData?.state.peerView, view.peerId == peerId,
              let channel = view.peers[peerId] as? TelegramChannel, case .group = channel.info,
              let data = view.cachedData as? CachedChannelData, !data.isNotAccessible,
              let boundary = data.migrationReference?.maxMessageId, boundary.id > 0,
              boundary.namespace == Namespaces.Message.Cloud, boundary.peerId.namespace == Namespaces.Peer.CloudGroup else { return nil }
        return boundary
    }

    private func sgCanExportHistory(_ peerId: EnginePeer.Id, topicId: Int32?) -> Bool {
        let state = self.presentationInterfaceState
        guard self.chatLocation.peerId == peerId, state.subject == nil,
              !state.isNotAccessible, !state.copyProtectionEnabled, !state.myCopyProtectionEnabled,
              peerId.namespace != Namespaces.Peer.SecretChat, !peerId.isReplies,
              let peer = state.renderedPeer?.peer, peer.id == peerId, !peer.isCopyProtectionEnabled,
              peer.restrictionText(platform: "ios", contentSettings: self.context.currentContentSettings.with({ $0 })) == nil else { return false }
        if let topicId {
            guard case let .replyThread(thread) = self.chatLocation, thread.isForumPost, !thread.isMonoforumPost,
                  !thread.isNotAvailable, thread.threadId == Int64(topicId), topicId > 0,
                  peer is TelegramChannel, peer.isForum, !peer.isMonoForum else { return false }
            return true
        }
        return self.chatLocation == .peer(id: peerId)
    }

    func sgHistoryExportAction(_ peerId: EnginePeer.Id, topicId: Int32? = nil, topicTitle: String? = nil) -> ContextMenuItem? {
        guard self.sgCanExportHistory(peerId, topicId: topicId) else { return nil }
        let russian = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let label = topicId == nil ? (russian ? "Экспорт истории" : "Export chat history") : (russian ? "Экспорт истории темы" : "Export topic history")
        return .action(ContextMenuActionItem(text: label, icon: { theme in
            UIImage(systemName: "square.and.arrow.up")?.withTintColor(theme.contextMenu.primaryColor, renderingMode: .alwaysOriginal)
        }, action: { [weak self] controller, _ in
            controller?.dismiss(completion: { [weak self] in
                guard let self, self.view.window != nil, self.sgCanExportHistory(peerId, topicId: topicId), let peer = self.presentationInterfaceState.renderedPeer?.peer else { return }
                var title = EnginePeer(peer).displayTitle(strings: self.presentationData.strings, displayOrder: self.presentationData.nameDisplayOrder)
                if let topicTitle { title += " · " + topicTitle }
                let boundary = self.sgHistoryMigration
                let valid = { [weak self] () -> Bool in
                    guard let self else { return false }
                    return self.sgCanExportHistory(peerId, topicId: topicId) && self.sgHistoryMigration == boundary
                }
                func loader(_ migratedThrough: EngineMessage.Id?) -> SGHistoryExport.Load {
                    return { [weak self] before, timestamps in
                        guard let self, valid(),
                              let response = try await sgExportValue(self.context.engine.messages.chatExportPage(peerId: peerId, topicId: topicId, migratedThrough: migratedThrough, before: before, timestamps: timestamps)),
                              let page = response, valid() else { throw SGHistoryExport.Failure.unavailable }
                        let messages = page.messages.compactMap { SGHistoryExport.entry($0, chatId: peerId, migratedThrough: migratedThrough, context: self.context, presentationData: self.presentationData, valid: valid) }
                        return SGHistoryExport.Page(messages: messages, next: page.next)
                    }
                }
                let screen = SGHistoryExportController(chat: title, russian: russian, valid: valid, migratedLoad: boundary.map { loader($0) }, load: loader(nil))
                let navigation = UINavigationController(rootViewController: screen)
                navigation.overrideUserInterfaceStyle = self.presentationData.theme.overallDarkAppearance ? .dark : .light
                self.chatDisplayNode.dismissInput()
                self.context.sharedContext.applicationBindings.presentNativeController(navigation)
            })
        }))
    }

}

extension SGHistoryExport {
    static func allowsContent(_ message: EngineRawMessage, chatId: EnginePeer.Id, migratedThrough: EngineMessage.Id?, settings: ContentSettings) -> Bool {
        guard chatId.namespace != Namespaces.Peer.SecretChat, message.id.namespace == Namespaces.Message.Cloud,
              !message.isCopyProtected(), !message.containsSecretMedia, !message.isSelfExpiring,
              !message.isEphemeral, message.activeEphemeralReplacementMessage == nil, message.adAttribute == nil,
              !message.flags.isSending, !message.flags.contains(.Failed),
              let peer = message.peers[message.id.peerId], !peer.isCopyProtectionEnabled else { return false }
        if let migratedThrough {
            guard message.id.peerId == migratedThrough.peerId, message.id.id <= migratedThrough.id,
                  let group = peer as? TelegramGroup, group.migrationReference.map({ $0.peerId == chatId }) ?? true else { return false }
        } else if message.id.peerId != chatId { return false }
        guard peer.restrictionText(platform: "ios", contentSettings: settings) == nil,
              !message.isRestricted(platform: "ios", contentSettings: settings),
              !message.isSensitiveContent(platform: "ios", contentSettings: settings) else { return false }
        for attribute in message.attributes {
            if attribute is MediaSpoilerMessageAttribute || attribute is RichTextMessageAttribute { return false }
            if let entities = attribute as? TextEntitiesMessageAttribute, entities.entities.contains(where: { $0.type == .Spoiler }) { return false }
        }
        return true
    }

    static func attachment(kind: Options.Media, type: MediaResourceUserContentType, mime: String, size: Int64?, reference: MediaResourceReference, peerId: EnginePeer.Id, context: AccountContext, validate: @escaping @MainActor () throws -> Void) -> Attachment {
        let resources = context.engine.resources
        let id = EngineMediaResource.Id(reference.resource.id)
        return Attachment(kind: kind, size: size, mimeType: mime, load: {
            try validate()
            if let path = resources.completedResourcePath(id: id) { return URL(fileURLWithPath: path) }
            let fetch = resources.fetch(reference: reference, userLocation: .peer(peerId), userContentType: type, reportResultStatus: true)
            let source = try await sgExportValue(fetch)
            try validate()
            guard source != nil, let path = resources.completedResourcePath(id: id) else { return nil }
            return URL(fileURLWithPath: path)
        })
    }

    static func entry(_ message: EngineRawMessage, chatId: EnginePeer.Id, migratedThrough: EngineMessage.Id?, context: AccountContext, presentationData: PresentationData, valid: @escaping () -> Bool) -> SGHistoryExport.Message? {
        guard self.allowsContent(message, chatId: chatId, migratedThrough: migratedThrough, settings: context.currentContentSettings.with { $0 }) else { return nil }
        var attachment: SGHistoryExport.Attachment?
        for media in message.media {
            if media is TelegramMediaWebpage { continue }
            guard attachment == nil else { return nil }
            let kind: SGHistoryExportOptions.Media
            let type: MediaResourceUserContentType
            let mime: String
            let reference: MediaResourceReference
            let size: Int64?
            if let image = media as? TelegramMediaImage, let representation = largestImageRepresentation(image.representations) {
                kind = .photo
                type = .image
                mime = "image/jpeg"
                reference = AnyMediaReference.message(message: MessageReference(message), media: image).resourceReference(representation.resource)
                size = representation.resource.size
            } else if let file = media as? TelegramMediaFile {
                if file.isSticker || file.isAnimatedSticker || file.isVideoSticker { kind = .sticker }
                else if file.isInstantVideo { kind = .videoMessage }
                else if file.isVoice { kind = .voice }
                else if file.isAnimated || file.mimeType == "image/gif" { kind = .gif }
                else if file.isVideo { kind = .video }
                else { kind = .file }
                type = MediaResourceUserContentType(file: file)
                mime = file.mimeType
                reference = AnyMediaReference.message(message: MessageReference(message), media: file).resourceReference(file.resource)
                size = file.size ?? file.resource.size
            } else {
                return nil
            }
            attachment = self.attachment(kind: kind, type: type, mime: mime, size: size, reference: reference, peerId: message.id.peerId, context: context, validate: {
                guard valid() else { throw SGHistoryExport.Failure.unavailable }
            })
        }
        let author = message.effectiveAuthor.map { EnginePeer($0).displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder) }
        return SGHistoryExport.Message(id: message.id.id, timestamp: message.timestamp, author: author ?? "", text: message.text, attachment: attachment, isOwn: message.author?.id == context.account.peerId)
    }
}
