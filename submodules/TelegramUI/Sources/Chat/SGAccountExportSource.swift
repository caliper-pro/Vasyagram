import AccountContext
import LocalizedPeerData
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

@MainActor func sgAccountExportController(context: AccountContext, valid: @escaping () -> Bool) -> UIViewController {
    let presentation = context.sharedContext.currentPresentationData.with { $0 }
    let russian = presentation.strings.baseLanguageCode.hasPrefix("ru")
    let account = String(context.account.peerId.id._internalGetInt64Value())
    let screen = SGHistoryExportController(account: (russian ? "Аккаунт " : "Account ") + account, russian: russian, valid: valid, makeSource: {
        SGAccountExportSession(context: context, presentation: presentation, valid: valid).source()
    })
    let navigation = UINavigationController(rootViewController: screen)
    navigation.overrideUserInterfaceStyle = presentation.theme.overallDarkAppearance ? .dark : .light
    let observer = (context.sharedContext.activeAccountContexts
    |> deliverOnMainQueue).start(next: { [weak screen] accounts in
        if accounts.primary !== context { screen?.invalidateAccess() }
    })
    screen.disposeAccessObserver = { observer.dispose() }
    return navigation
}

/// Each attempt owns its permission snapshots, including the boundary of each migrated group.
@MainActor private final class SGAccountExportSession {
    private typealias Category = SGHistoryExportOptions.Category
    private typealias PeerData = TelegramEngine.EngineData.Item.Peer
    private typealias Failure = SGHistoryExport.Failure

    private struct Scope: Equatable {
        let category: Category
        let migration: EngineMessage.Id?
    }

    private struct StorySnapshot: Equatable {
        let mediaId: EngineMedia.Id
        let caption: String
        let expires: Int32
        let pinned: Bool

        init?(_ story: TelegramEngine.Messages.AccountExportStory) {
            guard let mediaId = story.media.id else { return nil }
            self.mediaId = mediaId
            self.caption = story.caption
            self.expires = story.expires
            self.pinned = story.pinned
        }
    }

    private let context: AccountContext
    private let presentation: PresentationData
    private let valid: () -> Bool
    private let settings: ContentSettings
    private var scopes: [EnginePeer.Id: Scope] = [:]
    private var stories: [Int32: StorySnapshot] = [:]
    private var accountReference: PeerReference?

    init(context: AccountContext, presentation: PresentationData, valid: @escaping () -> Bool) {
        self.context = context
        self.presentation = presentation
        self.valid = valid
        self.settings = context.currentContentSettings.with { $0 }
    }

    func source() -> SGHistoryExport.AccountSource {
        return .init(profile: { try await self.profile() }, contacts: { try await self.contacts() }, dialogs: {
            try await self.dialogs()
        }, verify: { try await self.verify() }, assets: { category, cursor in
            try await self.assets(category, cursor: cursor)
        }, sessions: { try await self.sessions() }, takeout: { try await self.takeout() })
    }

    private func checkAccount() throws {
        try Task.checkCancellation()
        guard self.valid(), self.context.currentContentSettings.with({ $0 }) == self.settings else { throw Failure.unavailable }
    }

    private func person(_ peer: EnginePeer, about: String? = nil) -> SGHistoryExport.Person? {
        guard case let .user(user) = peer, !peer.isDeleted, !isServicePeer(user) else { return nil }
        return .init(id: user.id.id._internalGetInt64Value(), firstName: user.firstName, lastName: user.lastName, username: peer.addressName, phone: user.phone, about: about)
    }

    private func profile() async throws -> SGHistoryExport.Person {
        let id = self.context.account.peerId
        let (peer, cached) = try await self.refresh(id)
        guard let user = cached as? CachedUserData, let person = self.person(peer, about: user.about) else { throw Failure.unavailable }
        return person
    }

    private func contacts() async throws -> [SGHistoryExport.Person] {
        try self.checkAccount()
        guard let response = try await sgExportValue(self.context.engine.messages.accountExportContacts()), let peers = response else { throw Failure.unavailable }
        try self.checkAccount()
        return peers.compactMap { self.person($0) }
    }

    private func sessions() async throws -> SGHistoryExport.Sessions {
        try self.checkAccount()
        guard let response = try await sgExportValue(self.context.engine.messages.accountExportSessions()), let list = response else { throw Failure.unavailable }
        try self.checkAccount()
        func date(_ timestamp: Int32) -> Date { Date(timeIntervalSince1970: TimeInterval(timestamp)) }
        let devices = list.devices.map { item in
            SGHistoryExport.Session(created: date(item.created), lastActive: date(item.active), lastIp: item.ip, lastRegion: item.region,
                platform: item.platform, lastCountry: item.country, applicationName: item.app, applicationVersion: item.appVersion,
                deviceModel: item.model, systemVersion: item.version)
        }
        let websites = list.websites.map { item in
            SGHistoryExport.Session(created: date(item.created), lastActive: date(item.active), lastIp: item.ip, lastRegion: item.region,
                platform: item.platform, domainName: item.domain, botUsername: item.bot, browser: item.browser)
        }
        return (devices, websites)
    }

    private func takeout() async throws -> SGHistoryExport.Takeout {
        try self.checkAccount()
        guard let response = try await sgExportValue(self.context.engine.messages.accountExportOtherData()) else { throw Failure.unavailable }
        try self.checkAccount()
        switch response {
        case let .delayed(seconds): throw Failure.takeoutDelay(seconds)
        case .unavailable: throw Failure.unavailable
        case let .ready(handle):
            return .init(part: { offset, limit in
                try self.checkAccount()
                guard let part = try await sgExportValue(handle.part(offset: offset, limit: limit)) else { throw Failure.unavailable }
                try self.checkAccount()
                switch part {
                case let .bytes(data): return data
                case .tooLarge: throw Failure.takeoutTooLarge
                case .unavailable: throw Failure.unavailable
                }
            }, finish: {
                try self.checkAccount()
                guard try await sgExportValue(handle.finish()) == true else { throw Failure.unavailable }
                try self.checkAccount()
            }, cancel: { handle.cancel() })
        }
    }

    private func assets(_ category: Category, cursor: Int64) async throws -> (items: [SGHistoryExport.Asset], next: Int64?) {
        try self.checkAccount()
        let id = self.context.account.peerId
        if self.accountReference == nil {
            guard let response = try await sgExportValue(self.context.engine.data.get(PeerData.Peer(id: id))),
                  let peer = response, peer.id == id, !peer.isDeleted else { throw Failure.unavailable }
            self.accountReference = PeerReference(peer)
        }
        guard let peer = self.accountReference else { throw Failure.unavailable }
        try self.checkAccount()
        let messages = self.context.engine.messages
        switch category {
        case .profilePictures:
            guard let response = try await sgExportValue(messages.accountExportPhotos(before: cursor)), let page = response else { throw Failure.unavailable }
            try self.checkAccount()
            let items = page.items.compactMap { item -> SGHistoryExport.Asset? in
                let reference = AnyMediaReference.avatarList(peer: peer, media: item.image)
                guard let attachment = self.attachment(reference, type: .avatar) else { return nil }
                return .init(id: item.image.imageId.id, timestamp: item.date, attachment: attachment)
            }
            return (items, page.next)
        case .stories:
            guard let before = Int32(exactly: cursor), let response = try await sgExportValue(messages.accountExportStories(before: before)), let page = response else { throw Failure.unavailable }
            try self.checkAccount()
            var items: [SGHistoryExport.Asset] = []
            for story in page.items {
                let reference = AnyMediaReference.story(peer: peer, id: story.id, media: story.media._asMedia())
                guard let snapshot = StorySnapshot(story), let attachment = self.attachment(reference, type: .story) else { continue }
                if let previous = self.stories[story.id], previous != snapshot { throw Failure.unavailable }
                self.stories[story.id] = snapshot
                items.append(.init(id: Int64(story.id), timestamp: story.date, attachment: attachment, text: story.caption, expires: story.expires, pinned: story.pinned))
            }
            return (items, page.next.map { Int64($0) })
        case .profileMusic:
            guard let offset = Int32(exactly: cursor), let response = try await sgExportValue(messages.accountExportMusic(offset: offset)), let page = response else { throw Failure.unavailable }
            try self.checkAccount()
            let items = page.items.compactMap { item -> SGHistoryExport.Asset? in
                let reference = AnyMediaReference.savedMusic(peer: peer, media: item.file)
                guard let attachment = self.attachment(reference, type: .audio) else { return nil }
                var title = item.file.fileName
                for attribute in item.file.attributes {
                    if case let .Audio(false, _, track, performer, _) = attribute {
                        let labels = [performer, track].compactMap { $0 }.filter { !$0.isEmpty }
                        if !labels.isEmpty { title = labels.joined(separator: " — ") }
                        break
                    }
                }
                return .init(id: item.file.fileId.id, timestamp: item.date, attachment: attachment, text: title)
            }
            return (items, page.next.map { Int64($0) })
        default: throw Failure.unavailable
        }
    }

    private func attachment(_ reference: AnyMediaReference, type: MediaResourceUserContentType) -> SGHistoryExport.Attachment? {
        let id = self.context.account.peerId
        if let image = reference.media as? TelegramMediaImage, let resource = largestImageRepresentation(image.representations)?.resource {
            return SGHistoryExport.attachment(kind: .photo, type: type, mime: "image/jpeg", size: resource.size, reference: reference.resourceReference(resource), peerId: id, context: self.context, validate: { try self.checkAccount() })
        } else if let file = reference.media as? TelegramMediaFile {
            return SGHistoryExport.attachment(kind: file.isMusic ? .file : .video, type: type, mime: file.mimeType, size: file.size ?? file.resource.size, reference: reference.resourceReference(file.resource), peerId: id, context: self.context, validate: { try self.checkAccount() })
        }
        return nil
    }

    private func category(_ peer: EnginePeer) -> Category? {
        guard !peer.isDeleted, !peer.isCopyProtectionEnabled, !peer.isMonoForum,
              peer.restrictionText(platform: "ios", contentSettings: self.settings) == nil else { return nil }
        switch peer {
        case let .user(user):
            guard !isServicePeer(user) else { return nil }
            return user.botInfo == nil ? .personalChats : .botChats
        case let .legacyGroup(group):
            guard group.membership == .Member, !group.flags.contains(.deactivated), group.migrationReference == nil else { return nil }
            return .privateGroups
        case let .channel(channel):
            guard channel.participationStatus == .member else { return nil }
            let isPublic = !(peer.addressName ?? "").isEmpty
            switch channel.info {
            case .broadcast: return isPublic ? .publicChannels : .privateChannels
            case .group: return isPublic ? .publicGroups : .privateGroups
            }
        case .community, .secretChat: return nil
        }
    }

    private func dialogs() async throws -> [SGHistoryExport.Dialog] {
        var dialogs: [SGHistoryExport.Dialog] = []
        var seen = Set<EnginePeer.Id>()
        for archived in [false, true] {
            for pinned in [true, false] {
                var before: EngineMessage.Index?
                var cursors = Set<EngineMessage.Id>()
                repeat {
                    try self.checkAccount()
                    let request = self.context.engine.messages.accountExportDialogs(archived: archived, pinned: pinned, before: before)
                    guard let response = try await sgExportValue(request), let page = response else { throw Failure.unavailable }
                    try self.checkAccount()
                    for peer in page.peers {
                        let id = peer.id
                        guard seen.insert(id).inserted, let category = self.category(peer) else { continue }
                        let title = peer.displayTitle(strings: self.presentation.strings, displayOrder: self.presentation.nameDisplayOrder)
                        dialogs.append(.init(id: id.toInt64(), name: title, category: category, prepare: { onlyMine in
                            try await self.prepare(id, category: category, onlyMine: onlyMine)
                        }))
                    }
                    if let next = page.next, !cursors.insert(next.id).inserted { throw Failure.unavailable }
                    before = page.next
                } while before != nil
            }
        }
        return dialogs
    }

    private func refresh(_ id: EnginePeer.Id) async throws -> (EnginePeer, EngineCachedPeerData?) {
        try self.checkAccount()
        let engine = self.context.engine
        guard try await sgExportValue(engine.peers.fetchAndUpdateCachedPeerData(peerId: id)) == true,
              let (peer, cached) = try await sgExportValue(engine.data.get(PeerData.Peer(id: id), PeerData.CachedData(id: id))),
              let peer, peer.id == id else { throw Failure.unavailable }
        try self.checkAccount()
        return (peer, cached)
    }

    private func scope(_ peer: EnginePeer, cached: EngineCachedPeerData?) throws -> Scope? {
        guard let category = self.category(peer) else { return nil }
        var migration: EngineMessage.Id?
        switch peer {
        case .user:
            guard let user = cached as? CachedUserData else { throw Failure.unavailable }
            if user.flags.contains(.copyProtectionEnabled) || user.flags.contains(.myCopyProtectionEnabled) { return nil }
        case let .channel(channel):
            guard let data = cached as? CachedChannelData, !data.isNotAccessible else { throw Failure.unavailable }
            if case .group = channel.info, let boundary = data.migrationReference?.maxMessageId {
                guard boundary.namespace == Namespaces.Message.Cloud, boundary.id > 0,
                      boundary.peerId.namespace == Namespaces.Peer.CloudGroup else { throw Failure.unavailable }
                migration = boundary
            }
        case .legacyGroup: break
        case .community, .secretChat: return nil
        }
        return Scope(category: category, migration: migration)
    }

    private func prepare(_ id: EnginePeer.Id, category: Category, onlyMine: Bool) async throws -> (load: SGHistoryExport.Load, migrated: SGHistoryExport.Load?)? {
        let (peer, cached) = try await self.refresh(id)
        guard let scope = try self.scope(peer, cached: cached), scope.category == category else { return nil }
        self.scopes[id] = scope
        func loader(_ boundary: EngineMessage.Id?) -> SGHistoryExport.Load {
            return { before, timestamps in
                try self.checkAccount()
                let request = self.context.engine.messages.chatExportPage(peerId: id, topicId: nil, migratedThrough: boundary, before: before, timestamps: timestamps, onlyMine: onlyMine)
                guard let response = try await sgExportValue(request), let page = response else { throw Failure.unavailable }
                try self.checkAccount()
                let messages = page.messages.compactMap {
                    SGHistoryExport.entry($0, chatId: id, migratedThrough: boundary, context: self.context, presentationData: self.presentation, valid: self.valid)
                }
                return .init(messages: messages, next: page.next)
            }
        }
        return (loader(nil), scope.migration.map { loader($0) })
    }

    /// Re-read live peer and protection state after packaging and again before opening Files.
    private func verify() async throws {
        try self.checkAccount()
        let storyIds = Array(self.stories.keys)
        for start in stride(from: 0, to: storyIds.count, by: 50) {
            let chunk = Array(storyIds[start ..< min(start + 50, storyIds.count)])
            let request = self.context.engine.messages.accountExportStories(before: 0, checking: chunk)
            guard let response = try await sgExportValue(request), let page = response,
                  Set(page.items.map(\.id)) == Set(chunk) else { throw Failure.unavailable }
            for story in page.items {
                guard let snapshot = StorySnapshot(story), snapshot == self.stories[story.id] else { throw Failure.unavailable }
            }
            try self.checkAccount()
        }
        let ids = Array(self.scopes.keys)
        for start in stride(from: 0, to: ids.count, by: 64) {
            let chunk = ids[start ..< min(start + 64, ids.count)]
            let request = self.context.engine.data.get(EngineDataList(chunk.map { PeerData.Peer(id: $0) }), EngineDataList(chunk.map { PeerData.CachedData(id: $0) }))
            guard let (peers, cached) = try await sgExportValue(request), peers.count == chunk.count, cached.count == chunk.count else { throw Failure.unavailable }
            for (offset, id) in chunk.enumerated() {
                guard let peer = peers[offset], peer.id == id, let scope = try self.scope(peer, cached: cached[offset]),
                      scope == self.scopes[id] else { throw Failure.unavailable }
            }
            try self.checkAccount()
        }
    }
}
