import Foundation

/// The first update and an external commit replace the snapshot. Subsequent updates contain only
/// affected dialogs. A folder move is delivered once, with the final group and ordering index.
public struct ChatListPeerIndexUpdate {
    public struct Entry {
        public let peer: Peer
        public let groupId: PeerGroupId
        public let index: ChatListIndex
        public let readState: CombinedPeerReadState?
        /// Highest stored positive ID in the requested namespace, independent of pins and drafts.
        public let topMessage: MessageIndex?
        public let changedMessageIds: Set<MessageId>
        public let holesChanged: Bool
    }

    public let isReset: Bool
    public let entries: [Entry]
    public let removedPeerIds: Set<PeerId>
}

/// Follow local chat list keys without rendering messages or registering any holes. Callers that
/// only need a directory can omit the history namespace.
final class MutableChatListPeerIndexView {
    private let groupIds: Set<PeerGroupId>
    private let peerNamespace: PeerId.Namespace
    private let messageNamespace: MessageId.Namespace?
    private let includePeer: (Peer) -> Bool
    private var listed = Set<PeerId>()
    private var visible = Set<PeerId>()
    private var hidden = Set<PeerId>()

    init(groupIds: Set<PeerGroupId>, peerNamespace: PeerId.Namespace, messageNamespace: MessageId.Namespace?, includePeer: @escaping (Peer) -> Bool) {
        self.groupIds = groupIds
        self.peerNamespace = peerNamespace
        self.messageNamespace = messageNamespace
        self.includePeer = includePeer
    }

    func reset(postbox: PostboxImpl) -> ChatListPeerIndexUpdate {
        self.listed.removeAll(keepingCapacity: true)
        self.visible.removeAll(keepingCapacity: true)
        self.hidden = postbox.hiddenChatIds
        for groupId in self.groupIds {
            for peerId in postbox.chatListTable.allPeerIds(groupId: groupId) where peerId.namespace == self.peerNamespace {
                self.listed.insert(peerId)
            }
        }
        return self.update(postbox: postbox, ids: self.listed, transaction: nil)
    }

    func replay(postbox: PostboxImpl, transaction: PostboxTransaction) -> ChatListPeerIndexUpdate? {
        var ids = Set<PeerId>()
        // Apply removals before insertions regardless of which folder was replayed first.
        var inserted = Set<PeerId>()
        for (groupId, operations) in transaction.chatListOperations where self.groupIds.contains(groupId) {
            for operation in operations {
                switch operation {
                case let .InsertEntry(index, _):
                    let id = index.messageIndex.id.peerId
                    if id.namespace == self.peerNamespace { inserted.insert(id) }
                case let .RemoveEntry(indices):
                    for index in indices {
                        let id = index.messageIndex.id.peerId
                        if self.listed.remove(id) != nil { ids.insert(id) }
                    }
                case .InsertHole, .RemoveHoles:
                    break
                }
            }
        }
        self.listed.formUnion(inserted)
        ids.formUnion(inserted)
        ids.formUnion(transaction.currentUpdatedPeers.keys.filter(self.listed.contains))
        if transaction.updatedHiddenPeerIds {
            let hidden = postbox.hiddenChatIds
            ids.formUnion(hidden.symmetricDifference(self.hidden).intersection(self.listed))
            self.hidden = hidden
        }
        if let namespace = self.messageNamespace {
            ids.formUnion(transaction.alteredInitialPeerCombinedReadStates.keys.filter(self.visible.contains))
            ids.formUnion(transaction.currentOperationsByPeerId.keys.filter(self.visible.contains))
            for key in transaction.currentPeerHoleOperations.keys where key.namespace == namespace && key.threadId == nil && key.space == .everywhere && self.visible.contains(key.peerId) {
                ids.insert(key.peerId)
            }
        }
        guard !ids.isEmpty else { return nil }
        let update = self.update(postbox: postbox, ids: ids, transaction: transaction)
        return update.entries.isEmpty && update.removedPeerIds.isEmpty ? nil : update
    }

    private func update(postbox: PostboxImpl, ids: Set<PeerId>, transaction: PostboxTransaction?) -> ChatListPeerIndexUpdate {
        var entries: [ChatListPeerIndexUpdate.Entry] = []
        var removed = Set<PeerId>()
        for id in ids {
            guard self.listed.contains(id), !self.hidden.contains(id),
                  let (groupId, index) = postbox.chatListIndexTable.get(peerId: id).includedIndex(peerId: id),
                  self.groupIds.contains(groupId), let peer = postbox.peerTable.get(id), self.includePeer(peer) else {
                if self.visible.remove(id) != nil { removed.insert(id) }
                continue
            }
            self.visible.insert(id)
            var readState: CombinedPeerReadState?
            var top: MessageIndex?
            var changes = Set<MessageId>()
            var holesChanged = false
            if let namespace = self.messageNamespace {
                readState = postbox.readStateTable.getCombinedState(id)
                top = postbox.messageHistoryIndexTable.closestIndex(peerId: id, namespace: namespace, below: Int32.max)
                if let transaction {
                    changes = transaction.changedMessageIds(peerId: id, namespace: namespace)
                    let key = MessageHistoryIndexHoleOperationKey(peerId: id, namespace: namespace, threadId: nil, space: .everywhere)
                    holesChanged = transaction.currentPeerHoleOperations[key] != nil
                }
            }
            entries.append(.init(peer: peer, groupId: groupId, index: index, readState: readState, topMessage: top, changedMessageIds: changes, holesChanged: holesChanged))
        }
        return ChatListPeerIndexUpdate(isReset: transaction == nil, entries: entries, removedPeerIds: removed)
    }
}
