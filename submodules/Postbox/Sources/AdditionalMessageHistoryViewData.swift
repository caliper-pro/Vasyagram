import Foundation

public enum AdditionalMessageHistoryViewData: Equatable {
    case cachedPeerData(PeerId)
    case cachedPeerDataMessages(PeerId)
    case cachedPeerDataPeers(PeerId)
    case peerChatState(PeerId)
    case totalUnreadState
    case peerNotificationSettings(PeerId)
    case cacheEntry(ItemCacheEntryId)
    case preferencesEntry(ValueBoxKey)
    case peer(PeerId)
    case peerIsContact(PeerId)
    case message(MessageId)
    /// Also notify this view about changes outside its visible history window.
    case historyChanges(peerId: PeerId, namespace: MessageId.Namespace)
}

public enum AdditionalMessageHistoryViewDataEntry {
    case cachedPeerData(PeerId, CachedPeerData?)
    case cachedPeerDataMessages(PeerId, [MessageId: Message]?)
    case cachedPeerDataPeers(PeerId, [PeerId: Peer])
    case peerChatState(PeerId, PeerChatState?)
    case totalUnreadState(ChatListTotalUnreadState)
    case peerNotificationSettings(PeerNotificationSettings?)
    case cacheEntry(ItemCacheEntryId, CodableEntry?)
    case preferencesEntry(ValueBoxKey, PreferencesEntry?)
    case peerIsContact(PeerId, Bool)
    case peer(PeerId, Peer?)
    case message(MessageId, [Message])
    /// Changed stored messages since the previous sample. Nil requests a fresh snapshot on
    /// subscription or after an external write. An empty set can still accompany a hole change.
    case historyChanges(peerId: PeerId, namespace: MessageId.Namespace, ids: Set<MessageId>?)
}
