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
}
