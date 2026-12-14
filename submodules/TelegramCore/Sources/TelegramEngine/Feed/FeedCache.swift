import Foundation
import Postbox

/// The kinds of entry in the feed's one cache collection (`Namespaces.CachedItemCollection.feed`): the first
/// byte of every key.
private enum FeedCacheKind: UInt8 {
    case addedFeed = 0
    case forYouFeed = 1
    case interestCategories = 2
    case readState = 3
}

private func feedCacheEntryId(_ kind: FeedCacheKind, filterId: Int32? = nil) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: filterId == nil ? 1 : 5)
    key.setUInt8(0, value: kind.rawValue)
    if let filterId {
        key.setInt32(1, value: filterId)
    }
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.feed, key: key)
}

func addedFeedCacheEntryId(filterId: Int32) -> ItemCacheEntryId {
    return feedCacheEntryId(.addedFeed, filterId: filterId)
}

func feedReadStateEntryId(filterId: Int32) -> ItemCacheEntryId {
    return feedCacheEntryId(.readState, filterId: filterId)
}

func forYouFeedCacheEntryId() -> ItemCacheEntryId {
    return feedCacheEntryId(.forYouFeed)
}

func feedInterestCategoriesEntryId() -> ItemCacheEntryId {
    return feedCacheEntryId(.interestCategories)
}

struct CachedAddedFeed: Codable, Equatable {
    var entries: [EngineFeedEntry]
    var readMaxPosition: EngineFeedPosition?
}

struct CachedForYouFeed: Codable, Equatable {
    var items: [EngineForYouItem]
}

/// The read mark of one feed, written by this session's reads and by `updateReadFeed` from other sessions.
struct FeedReadState: Codable, Equatable {
    // A local dialog may have a cloud id but no message from which to take a real date.
    var maxPosition: EngineFeedPosition?
    // Absent in older caches and server feeds. Store a flat array for Postbox's Codable adapter.
    var channelReadIds: [MessageId]? = nil

    var readIdsByPeer: [PeerId: Int32] {
        return Dictionary((self.channelReadIds ?? []).map { ($0.peerId, $0.id) }, uniquingKeysWith: max)
    }
}

/// A delayed write from a previous window must never roll back the position or another channel's id.
func updatedFeedReadState(current: FeedReadState?, maxPosition: EngineFeedPosition?, channelReadIds: [MessageId] = []) -> FeedReadState? {
    var updated = current ?? FeedReadState(maxPosition: nil)
    if let maxPosition, let advanced = advancedFeedReadPosition(current: updated.maxPosition, candidate: maxPosition) {
        updated.maxPosition = advanced
    }
    if !channelReadIds.isEmpty {
        var ids = updated.readIdsByPeer
        for id in channelReadIds where id.namespace == Namespaces.Message.Cloud && id.id > 0 && id.id < Int32.max - 1 {
            ids[id.peerId] = max(ids[id.peerId] ?? 0, id.id)
        }
        if !ids.isEmpty {
            updated.channelReadIds = ids.map { MessageId(peerId: $0.key, namespace: Namespaces.Message.Cloud, id: $0.value) }.sorted()
        }
    }
    guard updated != current, updated.maxPosition != nil || updated.channelReadIds != nil else { return nil }
    return updated
}

func applyFeedReadState(transaction: Transaction, filterId: Int32, maxPosition: EngineFeedPosition?, channelReadIds: [MessageId] = []) {
    let entryId = feedReadStateEntryId(filterId: filterId)
    let current = transaction.retrieveItemCacheEntry(id: entryId)?.get(FeedReadState.self)
    if let updated = updatedFeedReadState(current: current, maxPosition: maxPosition, channelReadIds: channelReadIds), let entry = CodableEntry(updated) {
        transaction.putItemCacheEntry(id: entryId, entry: entry)
    }
}
