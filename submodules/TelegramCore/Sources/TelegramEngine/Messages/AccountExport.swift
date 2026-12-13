import MtProtoKit
import Postbox
import SwiftSignalKit
internal import TelegramApi

public extension TelegramEngine.Messages {
    /// The local tail may end in a hole. Fetch pins separately, then walk the ordinary dialogs
    /// by (peer, top message, date) even when none of the page's peers match the chosen categories.
    func accountExportDialogs(archived: Bool, pinned: Bool, before: EngineMessage.Index?) -> Signal<(peers: [EnginePeer], next: EngineMessage.Index?)?, NoError> {
        typealias Page = (peers: [EnginePeer], next: EngineMessage.Index?)
        typealias Response = (dialogs: [Api.Dialog], messages: [Api.Message], chats: [Api.Chat], users: [Api.User], end: Bool)
        let account = self.account
        let folderId: Int32 = archived ? Namespaces.PeerGroup.archive.rawValue : 0
        let response: Signal<Response?, NoError>
        if pinned {
            guard before == nil else { return .single(nil) }
            response = account.network.request(Api.functions.messages.getPinnedDialogs(folderId: folderId))
            |> map { result -> Response? in
                switch result {
                case let .peerDialogs(data): return (data.dialogs, data.messages, data.chats, data.users, true)
                }
            }
            |> `catch` { _ -> Signal<Response?, NoError> in .single(nil) }
        } else {
            response = account.postbox.transaction { transaction -> Api.InputPeer? in
                guard let before else { return .inputPeerEmpty }
                guard let peer = transaction.getPeer(before.id.peerId) else { return nil }
                return apiInputPeerOrSelf(peer, accountPeerId: account.peerId)
            }
            |> mapToSignal { offset -> Signal<Response?, NoError> in
                guard let offset else { return .single(nil) }
                return account.network.request(Api.functions.messages.getDialogs(flags: (1 << 0) | (1 << 1), folderId: folderId, offsetDate: before?.timestamp ?? 0, offsetId: before?.id.id ?? 0, offsetPeer: offset, limit: 100, hash: 0))
                |> map { result -> Response? in
                    switch result {
                    case let .dialogs(data): return (data.dialogs, data.messages, data.chats, data.users, true)
                    case let .dialogsSlice(data): return (data.dialogs, data.messages, data.chats, data.users, data.dialogs.isEmpty)
                    case .dialogsNotModified: return nil
                    }
                }
                |> `catch` { _ -> Signal<Response?, NoError> in .single(nil) }
            }
        }
        return response |> mapToSignal { data -> Signal<Page?, NoError> in
            guard let data else { return .single(nil) }
            return account.postbox.transaction { transaction -> Page? in
                // Keep access hashes for peers outside the local tail. Do not store top messages,
                // change folders, claim a hole was filled or advance any read state.
                updatePeers(transaction: transaction, accountPeerId: account.peerId, peers: AccumulatedPeers(transaction: transaction, chats: data.chats, users: data.users))
                var peers: [EnginePeer] = []
                var last: MessageId?
                for dialog in data.dialogs {
                    guard case let .dialog(item) = dialog else { continue }
                    let id = item.peer.peerId
                    guard let peer = transaction.getPeer(id) else { return nil }
                    peers.append(EnginePeer(peer))
                    if !data.end, item.topMessage > 0, item.flags & (1 << 2) == 0 {
                        last = MessageId(peerId: id, namespace: Namespaces.Message.Cloud, id: item.topMessage)
                    }
                }
                if data.end { return (peers, nil) }
                guard let last, last != before?.id,
                      let date = data.messages.first(where: { $0.id() == last })?.timestamp,
                      date > 0, date <= (before?.timestamp ?? Int32.max) else { return nil }
                return (peers, MessageIndex(id: last, timestamp: date))
            }
        }
    }

    /// Read the account's Telegram contacts without triggering a device address book sync.
    func accountExportContacts() -> Signal<[EnginePeer]?, NoError> {
        return self.account.network.request(Api.functions.contacts.getContacts(hash: 0))
        |> map { result -> [EnginePeer]? in
            guard case let .contacts(data) = result else { return nil }
            let peers = AccumulatedPeers(users: data.users)
            return data.users.compactMap { user in peers.get(user.peerId).map(EnginePeer.init) }
        }
        |> `catch` { _ -> Signal<[EnginePeer]?, NoError> in .single(nil) }
    }

    typealias ExportDevice = (model: String, platform: String, version: String, app: String, appVersion: String, created: Int32, active: Int32, ip: String, country: String, region: String)
    typealias ExportWebsite = (domain: String, bot: String?, browser: String, platform: String, created: Int32, active: Int32, ip: String, region: String)

    /// Project just the display fields. Neither authorization identifiers nor API IDs leave Core.
    func accountExportSessions() -> Signal<(devices: [ExportDevice], websites: [ExportWebsite])?, NoError> {
        typealias Sessions = (devices: [ExportDevice], websites: [ExportWebsite])
        let network = self.account.network
        return combineLatest(network.request(Api.functions.account.getAuthorizations()), network.request(Api.functions.account.getWebAuthorizations()))
        |> map { devices, websites -> Sessions? in
            let list: [ExportDevice]
            switch devices {
            case let .authorizations(data):
                list = data.authorizations.map { authorization -> ExportDevice in
                    switch authorization {
                    case let .authorization(item):
                        return (item.deviceModel, item.platform, item.systemVersion, item.appName, item.appVersion, item.dateCreated, item.dateActive, item.ip, item.country, item.region)
                    }
                }
            }
            switch websites {
            case let .webAuthorizations(data):
                var bots: [Int64: String] = [:]
                for case let .user(user) in data.users { bots[user.id] = user.username }
                let sites = data.authorizations.map { authorization -> ExportWebsite in
                    switch authorization {
                    case let .webAuthorization(item):
                        return (item.domain, bots[item.botId], item.browser, item.platform, item.dateCreated, item.dateActive, item.ip, item.region)
                    }
                }
                return (list, sites)
            }
        }
        |> `catch` { _ -> Signal<Sessions?, NoError> in .single(nil) }
    }

    /// Continue from the last raw photo ID, including deleted or unrenderable photos.
    func accountExportPhotos(before: Int64) -> Signal<(items: [(image: TelegramMediaImage, date: Int32)], next: Int64?)?, NoError> {
        typealias Page = (items: [(image: TelegramMediaImage, date: Int32)], next: Int64?)
        return self.account.network.request(Api.functions.photos.getUserPhotos(userId: .inputUserSelf, offset: 0, maxId: before, limit: 100))
        |> map { result -> Page? in
            let photos: [Api.Photo]
            switch result {
            case let .photos(data): photos = data.photos
            case let .photosSlice(data): photos = data.photos
            }
            guard let last = photos.last else { return ([], nil) }
            let next: Int64
            switch last {
            case let .photo(data): next = data.id
            case let .photoEmpty(data): next = data.id
            }
            guard next != 0, next != before else { return nil }
            let items = photos.compactMap { photo -> (TelegramMediaImage, Int32)? in
                guard case let .photo(data) = photo, let image = telegramMediaImageFromApiPhoto(photo) else { return nil }
                return (image, data.date)
            }
            return (items, next)
        }
        |> `catch` { _ -> Signal<Page?, NoError> in .single(nil) }
    }

    /// Read the signed-in user's saved music in playlist order without mutating the cached list.
    func accountExportMusic(offset: Int32) -> Signal<(items: [(file: TelegramMediaFile, date: Int32)], next: Int32?)?, NoError> {
        typealias Page = (items: [(file: TelegramMediaFile, date: Int32)], next: Int32?)
        guard offset >= 0 else { return .single(nil) }
        let limit: Int32 = 100
        return self.account.network.request(Api.functions.users.getSavedMusic(id: .inputUserSelf, offset: offset, limit: limit, hash: 0))
        |> map { result -> Page? in
            guard case let .savedMusic(data) = result else { return nil }
            let documents = data.documents
            guard let end = Int32(exactly: Int64(offset) + Int64(documents.count)) else { return nil }
            let items = documents.compactMap { document -> (TelegramMediaFile, Int32)? in
                guard case let .document(data) = document, let file = telegramMediaFileFromApiDocument(document, altDocuments: nil), file.isMusic else { return nil }
                return (file, data.date)
            }
            return (items, documents.count < Int(limit) ? nil : end)
        }
        |> `catch` { _ -> Signal<Page?, NoError> in .single(nil) }
    }

    typealias AccountExportStory = (id: Int32, date: Int32, expires: Int32, pinned: Bool, caption: String, media: EngineMedia)

    /// The same eligibility checks apply to the initial archive walk and the pre-save recheck.
    func accountExportStories(before: Int32, checking ids: [Int32]? = nil) -> Signal<(items: [AccountExportStory], next: Int32?)?, NoError> {
        typealias Page = (items: [AccountExportStory], next: Int32?)
        let account = self.account
        let request: Signal<Api.stories.Stories, MTRpcError>
        if let ids {
            guard before == 0, (1 ... 50).contains(ids.count) else { return .single(nil) }
            request = account.network.request(Api.functions.stories.getStoriesByID(peer: .inputPeerSelf, id: ids))
        } else {
            guard before >= 0 else { return .single(nil) }
            request = account.network.request(Api.functions.stories.getStoriesArchive(peer: .inputPeerSelf, offsetId: before, limit: 100))
        }
        return request
        |> map { result -> Page? in
            let stories: [Api.StoryItem]
            switch result {
            case let .stories(data): stories = data.stories
            }
            // A short page can still have a successor. Only an empty archive page ends the walk.
            let next = ids == nil ? stories.last?.id : nil
            if let next, next <= 0 || (before > 0 && next >= before) { return nil }
            let items = stories.compactMap { story -> AccountExportStory? in
                guard case let .storyItem(item) = story, item.id > 0,
                      item.flags & (1 << 16) != 0, item.flags & ((1 << 9) | (1 << 10)) == 0,
                      item.fwdFrom == nil, item.fromId.map({ $0.peerId == account.peerId }) ?? true,
                      !messageTextEntitiesFromApiEntities(item.entities ?? []).contains(where: { $0.type == .Spoiler }) else { return nil }
                let parsed = textMediaAndExpirationTimerFromApiMedia(item.media, account.peerId)
                guard parsed.expirationTimer == nil, parsed.hasSpoiler != true, let media = parsed.media,
                      media is TelegramMediaImage || (media as? TelegramMediaFile)?.isVideo == true else { return nil }
                return (item.id, item.date, item.expireDate, item.flags & (1 << 5) != 0, item.caption ?? "", EngineMedia(media))
            }
            return (items, next)
        }
        |> `catch` { _ -> Signal<Page?, NoError> in .single(nil) }
    }
}
