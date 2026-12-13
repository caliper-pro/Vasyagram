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
private func sgExportValue<T, E>(_ signal: Signal<T, E>) async throws -> T? {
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
                let screen = SGHistoryExportController(chat: title, russian: russian, valid: { [weak self] in
                    return self?.sgCanExportHistory(peerId, topicId: topicId) == true
                }, load: { [weak self] before, timestamps in
                    guard let self, self.sgCanExportHistory(peerId, topicId: topicId),
                          let response = try await sgExportValue(self.context.engine.messages.chatExportPage(peerId: peerId, topicId: topicId, before: before, timestamps: timestamps)),
                          let page = response, self.sgCanExportHistory(peerId, topicId: topicId) else { throw SGHistoryExport.Failure.unavailable }
                    let messages = page.messages.compactMap { self.sgHistoryEntry($0, peerId: peerId, topicId: topicId) }
                    return SGHistoryExport.Page(messages: messages, next: page.next)
                })
                let navigation = UINavigationController(rootViewController: screen)
                navigation.overrideUserInterfaceStyle = self.presentationData.theme.overallDarkAppearance ? .dark : .light
                self.chatDisplayNode.dismissInput()
                self.context.sharedContext.applicationBindings.presentNativeController(navigation)
            })
        }))
    }

    private func sgHistoryEntry(_ message: EngineRawMessage, peerId: EnginePeer.Id, topicId: Int32?) -> SGHistoryExport.Message? {
        guard message.id.peerId == peerId, self.sgAllowsPlainMessageContent(message) else { return nil }
        let resources = self.context.engine.resources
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
            let id = EngineMediaResource.Id(reference.resource.id)
            attachment = SGHistoryExport.Attachment(kind: kind, size: size, mimeType: mime, load: { [weak self] in
                guard self?.sgCanExportHistory(peerId, topicId: topicId) == true else { throw SGHistoryExport.Failure.unavailable }
                if let path = resources.completedResourcePath(id: id) { return URL(fileURLWithPath: path) }
                let fetch = resources.fetch(reference: reference, userLocation: .peer(peerId), userContentType: type, reportResultStatus: true)
                guard try await sgExportValue(fetch) != nil, let path = resources.completedResourcePath(id: id) else { return nil }
                return URL(fileURLWithPath: path)
            })
        }
        let author = message.effectiveAuthor.map { EnginePeer($0).displayTitle(strings: self.presentationData.strings, displayOrder: self.presentationData.nameDisplayOrder) }
        return SGHistoryExport.Message(id: message.id.id, timestamp: message.timestamp, author: author ?? "", text: message.text, attachment: attachment)
    }
}
