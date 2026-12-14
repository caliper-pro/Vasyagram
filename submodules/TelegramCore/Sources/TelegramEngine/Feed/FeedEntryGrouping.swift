import Foundation
import Postbox

/// A stored feed message, as the grouping helpers need it.
struct FeedPageMessage: Equatable {
    let id: MessageId
    let timestamp: Int32
    let groupingKey: Int64?
    let isIncoming: Bool

    init(id: MessageId, timestamp: Int32, groupingKey: Int64?, isIncoming: Bool = true) {
        self.id = id
        self.timestamp = timestamp
        self.groupingKey = groupingKey
        self.isIncoming = isIncoming
    }

    var position: EngineFeedPosition {
        return EngineFeedPosition(date: self.timestamp, peerId: self.id.peerId, id: self.id.id)
    }
}

/// A continuous range at the top of a channel. Even a service message establishes a dated bound.
struct LocalFeedChannelPage {
    var posts: [Int32: FeedPageMessage]
    var oldest: EngineFeedPosition?
    /// All cloud IDs from here through the top have been considered, including deleted IDs.
    var lowerBound: Int32

    var hasOlder: Bool { self.lowerBound > 1 }

    init(posts: [FeedPageMessage], oldest: EngineFeedPosition?, hasOlder: Bool) {
        self.posts = Dictionary(uniqueKeysWithValues: posts.map { ($0.id.id, $0) })
        self.oldest = oldest
        self.lowerBound = hasOlder ? (oldest?.id ?? Int32.max) : 1
    }

    /// If the oldest record belongs to an album, wait for its lower neighbour before showing
    /// any of its photos. An interleaved post from another channel must wait with it.
    var frontier: EngineFeedPosition? {
        guard self.hasOlder, let oldest = self.oldest else { return nil }
        guard let group = self.posts[oldest.id]?.groupingKey else { return oldest }
        return self.posts.values.lazy.filter { $0.groupingKey == group }.map(\.position).max()
    }
}

/// A busier channel may still have posts above a quieter channel's oldest ones. Group before
/// clipping so a second channel's boundary never cuts photos out of an otherwise visible album.
func localFeedWindow(_ pages: [LocalFeedChannelPage]) -> (entries: [EngineFeedEntry], nextPeer: PeerId?) {
    let frontier = pages.compactMap(\.frontier).max()
    var entries = groupFeedMessages(pages.flatMap { $0.posts.values })
    if let frontier {
        entries.removeAll { $0.position < frontier || ($0.position == frontier && $0.groupingKey != nil) }
    }
    entries.sort { $0.position > $1.position }
    return (entries, frontier?.peerId)
}

/// ID-based cloud history, independent of the small, date-ordered window used for rendering.
/// Only the last post ID of each album contributes, even across a scan page or a read boundary.
final class LocalFeedStoredHistory {
    private var dates: [Int32: Int32] = [:]
    private var groups: [Int32: Int64] = [:]
    private var albums: [Int64: Set<Int32>] = [:]
    private var incoming = IndexSet()
    private var posts = IndexSet()
    private var known = IndexSet()
    private var missing = IndexSet()
    private var holes = IndexSet()

    func updateHoles(_ holes: IndexSet) {
        guard self.holes != holes else { return }
        self.holes = holes
        // Randomly fetched messages can still lie in a Postbox hole.
        self.missing = holes.subtracting(self.known)
    }

    func update(id: Int32, message: FeedPageMessage?, isPost: Bool) {
        let index = Int(id)
        self.posts.remove(index)
        if let previous = self.groups.removeValue(forKey: id) {
            self.albums[previous]?.remove(id)
            if let last = self.albums[previous]?.max() {
                self.posts.insert(Int(last))
            } else {
                self.albums.removeValue(forKey: previous)
            }
        }
        self.incoming.remove(index)
        guard let message else {
            self.dates.removeValue(forKey: id)
            self.known.remove(index)
            if self.holes.contains(index) { self.missing.insert(index) }
            return
        }
        self.known.insert(index)
        self.missing.remove(index)
        self.dates[id] = message.timestamp
        guard message.isIncoming else { return }
        self.incoming.insert(index)
        guard isPost else { return }
        if let group = message.groupingKey {
            self.groups[id] = group
            if let last = self.albums[group]?.max() { self.posts.remove(Int(last)) }
            self.albums[group, default: []].insert(id)
            self.posts.insert(Int(self.albums[group]!.max()!))
        } else {
            self.posts.insert(index)
        }
    }

    /// Cloud channel IDs advance in publication order. Find the dated edge of an older mark
    /// without walking the whole stored range on each scroll, including when IDs are sparse.
    func readId(peerId: PeerId, upTo position: EngineFeedPosition, after readId: Int32) -> Int32 {
        var lower = Int(readId)
        var upper = self.known.last ?? 0
        while lower < upper {
            let middle = lower + (upper - lower + 1) / 2
            guard let id = self.known.integerGreaterThanOrEqualTo(middle), id <= upper,
                  let date = self.dates[Int32(id)] else {
                upper = middle - 1
                continue
            }
            let covered = date == position.date && readId > 0 ? false : EngineFeedPosition(date: date, peerId: peerId, id: Int32(id)) <= position
            if covered {
                lower = id
            } else {
                upper = middle - 1
            }
        }
        return Int32(lower)
    }

    func unreadCount(chatReadId: Int32, feedReadId: Int32, newestId: Int32, dialogUnread: Int) -> Int {
        let start = Int(max(0, chatReadId)) + 1
        let end = Int(newestId) + 1
        let firstUnread = max(start, Int(feedReadId) + 1)
        guard firstUnread < end else { return 0 }
        let posts = self.posts.count(in: firstUnread ..< end)
        let remainder = max(0, dialogUnread - self.incoming.count(in: start ..< end))
        return min(dialogUnread, posts + min(remainder, self.missing.count(in: firstUnread ..< end)))
    }
}

struct LocalFeedUnreadChannel {
    let peerId: PeerId
    let readState: CombinedPeerReadState?
    let posts: [FeedPageMessage]
    /// All loaded cloud messages, including outgoing, service and empty messages.
    let history: [FeedPageMessage]
    let isHistoryComplete: Bool
    var dialogPosition: EngineFeedPosition?
    var hasNewerHole = false
    var storedHistory: LocalFeedStoredHistory?

    var cloudState: PeerReadState? {
        return self.readState?.states.first(where: { $0.0 == Namespaces.Message.Cloud })?.1
    }

    // The history view is oldest first. Either it or the chat list can see an update first.
    var newestKnownPosition: EngineFeedPosition? {
        return [self.dialogPosition, self.history.last?.position].compactMap { $0 }.max()
    }

    var newestKnownId: Int32 {
        let id = self.cloudState?.maxKnownId ?? 0
        // Int32.max - 1 means "everything" for a non-member. Never carry it across a rejoin.
        return max(self.newestKnownPosition?.id ?? 0, id < Int32.max - 1 ? id : 0)
    }

    /// Mark all can cover a dialog with no dated message. Scrolling can only cover dated messages.
    func readId(upTo position: EngineFeedPosition?, markAll: Bool) -> MessageId? {
        let id: Int32
        if markAll {
            id = self.newestKnownId
        } else if let position {
            if let newest = self.newestKnownPosition, newest <= position {
                id = newest.id
            } else {
                id = self.history.last(where: { $0.position <= position })?.id.id ?? self.storedHistory?.readId(peerId: self.peerId, upTo: position, after: 0) ?? 0
            }
        } else {
            return nil
        }
        guard id > 0 else { return nil }
        return MessageId(peerId: self.peerId, namespace: Namespaces.Message.Cloud, id: id)
    }
}

/// Counts unread incoming feed posts across loaded channel histories, not the screen's current window.
/// Chat read state removes posts read in a conversation; the category-local mark removes posts read in that feed.
/// When older history is missing, the dialog's unread message count supplies the unread portion not in the cache.
func localFeedUnreadPostCount(channels: [LocalFeedUnreadChannel], readPosition: EngineFeedPosition?, readIdsByPeer: [PeerId: Int32] = [:]) -> Int {
    var result = 0
    for channel in channels {
        guard let readState = channel.readState,
              let cloudState = channel.cloudState,
              cloudState.count > 0 else {
            continue
        }

        let readId = max(readIdsByPeer[channel.peerId] ?? 0, readPosition?.peerId == channel.peerId ? (readPosition?.id ?? 0) : 0)
        func covered(_ position: EngineFeedPosition) -> Bool {
            if position.id <= readId { return true }
            guard let readPosition else { return false }
            // A different channel may publish a new post in the very same second as Mark all.
            if readId > 0 && position.date == readPosition.date { return false }
            return position <= readPosition
        }
        let newestId = channel.newestKnownId
        if readId > 0 && newestId <= readId { continue }
        if let newest = channel.newestKnownPosition, newest.id >= newestId && covered(newest) { continue }

        let dialogUnread = Int(cloudState.count)
        if let stored = channel.storedHistory, case let .idBased(chatReadId, _, _, _, _) = cloudState {
            let edge = readPosition.map { stored.readId(peerId: channel.peerId, upTo: $0, after: readId) } ?? readId
            result += stored.unreadCount(chatReadId: chatReadId, feedReadId: edge, newestId: newestId, dialogUnread: dialogUnread)
            continue
        }
        var loadedUnread = 0
        var knownAfterMark = 0
        for message in channel.history {
            if message.id.id > readId { knownAfterMark += 1 }
            if message.isIncoming && !readState.isIncomingMessageIndexRead(MessageIndex(id: message.id, timestamp: message.timestamp)) {
                loadedUnread += 1
            }
        }
        var albums = Set<Int64>()
        var posts = 0
        for message in channel.posts where message.isIncoming && !covered(message.position) {
            guard !readState.isIncomingMessageIndexRead(MessageIndex(id: message.id, timestamp: message.timestamp)) else { continue }
            if let group = message.groupingKey, !albums.insert(group).inserted { continue }
            posts += 1
        }
        result += min(posts, dialogUnread)

        // A mark inside a contiguous upper window covers the missing older tail. If the upper end
        // is missing too, the dialog may already contain new messages above the loaded range.
        guard !channel.isHistoryComplete, loadedUnread < dialogUnread else { continue }
        if !channel.hasNewerHole, let oldest = channel.history.first, covered(oldest.position) { continue }
        var missing = dialogUnread - loadedUnread
        if readId > 0 {
            // Every known ID occupies a slot, even if it contributes nothing to the unread count.
            missing = min(missing, max(0, Int(newestId) - Int(readId) - knownAfterMark))
        }
        result += missing
    }
    return result
}

enum ForYouBatchElement: Equatable {
    case message(FeedPageMessage)
    /// One server item holding several messages (`feedItemMessageGroup`): one entry, whatever their grouping keys.
    case group([FeedPageMessage])
    case interests
}

private struct FeedAlbumKey: Hashable {
    let peerId: PeerId
    let groupingKey: Int64
}

private func makeFeedEntry(messages: [FeedPageMessage], groupingKey: Int64?) -> EngineFeedEntry {
    var newest = messages[0]
    for message in messages.dropFirst() {
        if message.timestamp > newest.timestamp || (message.timestamp == newest.timestamp && message.id.id > newest.id.id) {
            newest = message
        }
    }
    return EngineFeedEntry(
        position: EngineFeedPosition(date: newest.timestamp, peerId: newest.id.peerId, id: newest.id.id),
        messageIds: messages.map(\.id).sorted(),
        groupingKey: groupingKey
    )
}

/// Builds items from one batch in the order given: an album's messages (same peer and grouping key) join
/// the entry of its first message, a server group is one entry and joins the entry of any of its messages or
/// albums already placed; repeated message ids are skipped.
func forYouItems(from batch: [ForYouBatchElement]) -> [EngineForYouItem] {
    enum Slot {
        case interests
        case group(Int)
    }
    var slots: [Slot] = []
    var groups: [(groupingKey: Int64?, messages: [FeedPageMessage])] = []
    var albumIndex: [FeedAlbumKey: Int] = [:]
    var messageIndex: [MessageId: Int] = [:]
    func albumKey(_ message: FeedPageMessage) -> FeedAlbumKey? {
        return message.groupingKey.map { FeedAlbumKey(peerId: message.id.peerId, groupingKey: $0) }
    }
    for element in batch {
        let messages: [FeedPageMessage]
        switch element {
        case .interests:
            slots.append(.interests)
            continue
        case let .message(message):
            messages = [message]
        case let .group(groupMessages):
            messages = groupMessages
        }
        // The entry this element joins: the one holding one of its messages, else one of its albums.
        var index = messages.lazy.compactMap { messageIndex[$0.id] }.first
        if index == nil {
            index = messages.lazy.compactMap { albumKey($0).flatMap { albumIndex[$0] } }.first
        }
        let newMessages = messages.filter { messageIndex[$0.id] == nil }
        if newMessages.isEmpty {
            continue
        }
        let target: Int
        if let index {
            target = index
        } else {
            target = groups.count
            slots.append(.group(target))
            groups.append((messages.lazy.compactMap(\.groupingKey).first, []))
        }
        for message in newMessages {
            if messageIndex[message.id] == nil {
                messageIndex[message.id] = target
                groups[target].messages.append(message)
            }
            if let key = albumKey(message), albumIndex[key] == nil {
                albumIndex[key] = target
            }
        }
        if groups[target].groupingKey == nil {
            groups[target].groupingKey = newMessages.lazy.compactMap(\.groupingKey).first
        }
    }
    return slots.map { slot -> EngineForYouItem in
        switch slot {
        case .interests:
            return .interests
        case let .group(index):
            return .post(makeFeedEntry(messages: groups[index].messages, groupingKey: groups[index].groupingKey))
        }
    }
}

/// Groups one page of messages into entries, keeping the order of each entry's first message.
func groupFeedMessages(_ messages: [FeedPageMessage]) -> [EngineFeedEntry] {
    return forYouItems(from: messages.map(ForYouBatchElement.message)).compactMap { item -> EngineFeedEntry? in
        if case let .post(entry) = item {
            return entry
        } else {
            return nil
        }
    }
}

private func feedEntriesOverlap(_ lhs: EngineFeedEntry, _ rhs: EngineFeedEntry) -> Bool {
    if let groupingKey = lhs.groupingKey, groupingKey == rhs.groupingKey, lhs.peerId == rhs.peerId {
        return true
    }
    return !Set(lhs.messageIds).isDisjoint(with: rhs.messageIds)
}

private func unionFeedEntries(_ lhs: EngineFeedEntry, _ rhs: EngineFeedEntry) -> EngineFeedEntry {
    return EngineFeedEntry(
        position: max(lhs.position, rhs.position),
        messageIds: Array(Set(lhs.messageIds).union(rhs.messageIds)).sorted(),
        groupingKey: lhs.groupingKey ?? rhs.groupingKey
    )
}

/// Merges a fetched page into the window. Entries that share a message id, or belong to one album (an
/// album can straddle two pages), become one entry. The result is newest first.
func mergeFeedEntries(_ existing: [EngineFeedEntry], _ page: [EngineFeedEntry]) -> [EngineFeedEntry] {
    var result = existing
    for entry in page {
        if let index = result.firstIndex(where: { feedEntriesOverlap($0, entry) }) {
            result[index] = unionFeedEntries(result[index], entry)
        } else {
            result.append(entry)
        }
    }
    return result.sorted(by: { $0.position > $1.position })
}

/// The read mark only moves forward: `candidate` when it is newer than `current`, otherwise nil.
func advancedFeedReadPosition(current: EngineFeedPosition?, candidate: EngineFeedPosition) -> EngineFeedPosition? {
    if let current, candidate <= current {
        return nil
    }
    return candidate
}

enum AddedFeedRevalidation: Equatable {
    case none
    /// The window is empty, so there is no top entry to page newer from: load the first page again.
    case reloadInitial
    case loadNewer
}

/// What `AddedFeedContext.revalidate()` does (the screen appears, the app comes to the foreground). Nothing while
/// the first page is loading; when newer posts are already known the pill offers them.
func addedFeedRevalidation(hasEntries: Bool, isLoadingInitial: Bool, hasNewer: Bool) -> AddedFeedRevalidation {
    if isLoadingInitial {
        return .none
    }
    if !hasEntries {
        return .reloadInitial
    }
    return hasNewer ? .none : .loadNewer
}

private func mergingForYouBatch(into list: [EngineForYouItem], batch: [EngineForYouItem], atTop: Bool) -> [EngineForYouItem] {
    var kept = list
    var knownIds = Set<MessageId>()
    var albumIndex: [FeedAlbumKey: Int] = [:]
    for (index, item) in kept.enumerated() {
        if case let .post(entry) = item {
            knownIds.formUnion(entry.messageIds)
            if let groupingKey = entry.groupingKey {
                albumIndex[FeedAlbumKey(peerId: entry.peerId, groupingKey: groupingKey)] = index
            }
        }
    }
    var added: [EngineForYouItem] = []
    var batchHasInterests = false
    for item in batch {
        switch item {
        case .interests:
            if !batchHasInterests {
                batchHasInterests = true
                added.append(.interests)
            }
        case let .post(entry):
            // A batch counts items, not albums, so an album can straddle two batches: its messages join the
            // entry already in the list. Two entries for one album would share one row identity, which the
            // list rejects.
            if let groupingKey = entry.groupingKey, let index = albumIndex[FeedAlbumKey(peerId: entry.peerId, groupingKey: groupingKey)], case let .post(existing) = kept[index] {
                kept[index] = .post(unionFeedEntries(existing, entry))
                knownIds.formUnion(entry.messageIds)
                continue
            }
            if knownIds.isDisjoint(with: entry.messageIds) {
                knownIds.formUnion(entry.messageIds)
                added.append(item)
            }
        }
    }
    if atTop && kept.contains(.interests) {
        // A refresh never moves the interests block: it stays where it was, below the posts it sat among, and the
        // batch's marker is dropped.
        added.removeAll(where: { $0 == .interests })
    } else if batchHasInterests {
        // Only the newest interests block stays.
        kept.removeAll(where: { $0 == .interests })
    }
    // A feed without a block takes the refresh batch's, but never between the new posts (they show as one run): it
    // moves to just after them. One above them splits nothing and stays; a load-more keeps the server's placement.
    if atTop, let marker = added.firstIndex(of: .interests), let firstPost = added.firstIndex(where: { $0 != .interests }), let lastPost = added.lastIndex(where: { $0 != .interests }), marker > firstPost, marker < lastPost {
        added.remove(at: marker)
        added.insert(.interests, at: lastPost)
    }
    return atTop ? (added + kept) : (kept + added)
}

/// Appends a `loadMore()` batch: known posts are skipped, and a block in the batch replaces the old one.
func appendingForYouBatch(_ list: [EngineForYouItem], _ batch: [EngineForYouItem]) -> [EngineForYouItem] {
    return mergingForYouBatch(into: list, batch: batch, atTop: false)
}

/// Puts a `refresh()` batch on top, with the same rules as `appendingForYouBatch`.
func prependingForYouBatch(_ list: [EngineForYouItem], _ batch: [EngineForYouItem]) -> [EngineForYouItem] {
    return mergingForYouBatch(into: list, batch: batch, atTop: true)
}

func forYouPostCount(_ items: [EngineForYouItem]) -> Int {
    var count = 0
    for item in items {
        if case .post = item {
            count += 1
        }
    }
    return count
}

/// The `feed.getForYou` limit for the next batch: a feed without posts opens with a larger one.
func forYouBatchLimit(for items: [EngineForYouItem]) -> Int32 {
    return forYouPostCount(items) == 0 ? 100 : 40
}

/// What is persisted: the top `maxItems` items, so a relaunch shows the same posts.
func forYouSnapshotItems(_ list: [EngineForYouItem], maxItems: Int) -> [EngineForYouItem] {
    return Array(list.prefix(maxItems))
}
