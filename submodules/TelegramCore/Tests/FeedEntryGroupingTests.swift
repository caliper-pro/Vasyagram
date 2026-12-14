import XCTest
import Postbox
@testable import TelegramCore

final class FeedEntryGroupingTests: XCTestCase {
    private let channelA = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(1))
    private let channelB = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(2))

    private func message(_ peerId: PeerId, _ id: Int32, date: Int32, group: Int64? = nil) -> FeedPageMessage {
        return FeedPageMessage(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id), timestamp: date, groupingKey: group)
    }

    func testPositionsOrderByDateThenPeerThenId() {
        let older = EngineFeedPosition(date: 100, peerId: self.channelB, id: 9)
        let sameSecondLowerPeer = EngineFeedPosition(date: 200, peerId: self.channelA, id: 50)
        let sameSecondHigherPeer = EngineFeedPosition(date: 200, peerId: self.channelB, id: 1)
        let sameSecondHigherId = EngineFeedPosition(date: 200, peerId: self.channelB, id: 2)
        XCTAssertEqual([sameSecondHigherId, older, sameSecondHigherPeer, sameSecondLowerPeer].sorted(), [older, sameSecondLowerPeer, sameSecondHigherPeer, sameSecondHigherId])
    }

    func testAlbumBecomesOneEntryAtItsNewestMessage() {
        let entries = groupFeedMessages([self.message(self.channelA, 10, date: 300, group: 7), self.message(self.channelA, 11, date: 301, group: 7), self.message(self.channelB, 5, date: 299)])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].messageIds.map(\.id), [10, 11])
        XCTAssertEqual(entries[0].position, EngineFeedPosition(date: 301, peerId: self.channelA, id: 11))
        XCTAssertEqual(entries[1].messageIds.map(\.id), [5])
    }

    func testLocalWindowAdvancesOnlyTheChannelAtTheNewestIncompleteEdge() {
        let fast = (1 ... 90).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let slow = (1 ... 12).map { self.message(self.channelB, Int32($0), date: Int32($0 * 7)) }
        func page(_ posts: [FeedPageMessage], _ count: Int) -> LocalFeedChannelPage {
            let suffix = Array(posts.suffix(count))
            return LocalFeedChannelPage(posts: suffix, oldest: suffix.first?.position, hasOlder: count < posts.count)
        }

        var fastCount = 10
        var slowCount = 10
        var shown: [EngineFeedEntry] = []
        for peerId in [self.channelA, self.channelA, self.channelB, self.channelA] {
            let window = localFeedWindow([page(slow, slowCount), page(fast, fastCount)])
            XCTAssertEqual(window.nextPeer, peerId)
            XCTAssertEqual(Array(window.entries.prefix(shown.count)), shown)
            shown = window.entries
            if peerId == self.channelA { fastCount += 32 } else { slowCount += 32 }
        }
        let all = localFeedWindow([page(fast, fastCount), page(slow, slowCount)])
        XCTAssertNil(all.nextPeer)
        XCTAssertEqual(Array(all.entries.prefix(shown.count)), shown)
        XCTAssertEqual(all.entries.map(\.position), (slow + fast).map(\.position).sorted(by: >))
    }

    func testLocalWindowGroupsBeforeClippingAtAServiceOnlyPage() {
        let service = self.message(self.channelB, 60, date: 60)
        let posts = [self.message(self.channelA, 1, date: 54), self.message(self.channelA, 2, date: 59, group: 7), self.message(self.channelA, 3, date: 61, group: 7)]
        let complete = LocalFeedChannelPage(posts: posts, oldest: posts.first?.position, hasOlder: false)
        let empty = LocalFeedChannelPage(posts: [], oldest: service.position, hasOlder: true)
        let window = localFeedWindow([complete, empty])
        XCTAssertEqual(window.nextPeer, self.channelB)
        XCTAssertEqual(window.entries.map { $0.messageIds.map(\.id) }, [[2, 3]])
    }

    func testLocalWindowDefersAnAlbumAtThePageSeamAndRowsBelowIt() {
        let photos = (1 ... 3).map { self.message(self.channelA, Int32($0), date: Int32($0 * 10), group: 7) }
        let others = [self.message(self.channelB, 1, date: 25), self.message(self.channelB, 2, date: 35)]
        let complete = LocalFeedChannelPage(posts: others, oldest: others.first?.position, hasOlder: false)
        let partial = LocalFeedChannelPage(posts: Array(photos.dropFirst()), oldest: photos[1].position, hasOlder: true)
        let initial = localFeedWindow([complete, partial])
        XCTAssertEqual(initial.nextPeer, self.channelA)
        XCTAssertEqual(initial.entries.map(\.position), [others[1].position])
        let final = localFeedWindow([complete, LocalFeedChannelPage(posts: photos, oldest: photos.first?.position, hasOlder: false)])
        XCTAssertNil(final.nextPeer)
        XCTAssertEqual(final.entries.map(\.position), [others[1].position, photos[2].position, others[0].position])
        XCTAssertEqual(final.entries[1].messageIds, photos.map(\.id))
    }

    func testUnreadCounterCoversLoadedPostsBeyondTheVisibleWindow() {
        let posts = (1 ... 120).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let readState = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 120, count: 120, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: readState, posts: posts, history: posts, isHistoryComplete: true)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 120)
    }

    func testUnreadCounterUsesDialogReadStateUpdates() {
        let posts = (1 ... 10).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let oldReadState = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 10, markedUnread: false))])
        let updatedReadState = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 8, maxOutgoingReadId: 0, maxKnownId: 10, count: 2, markedUnread: false))])
        let oldChannel = LocalFeedUnreadChannel(peerId: self.channelA, readState: oldReadState, posts: posts, history: posts, isHistoryComplete: true)
        let updatedChannel = LocalFeedUnreadChannel(peerId: self.channelA, readState: updatedReadState, posts: posts, history: posts, isHistoryComplete: true)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [oldChannel], readPosition: nil), 10)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [updatedChannel], readPosition: nil), 2)
    }

    func testUnreadCounterReflectsCategoryReadMarkUpdates() {
        let posts = (1 ... 10).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 10, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: posts, history: posts, isHistoryComplete: true)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 10)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: EngineFeedPosition(date: 5, peerId: self.channelA, id: 5)), 5)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: EngineFeedPosition(date: 10, peerId: self.channelA, id: 10)), 0)
    }

    func testUnreadCounterUsesDialogCountBeforeNewChannelHistoryLoads() {
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 20, count: 7, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [], history: [], isHistoryComplete: false)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 7)
    }

    func testUnreadCounterCombinesChatAndCategoryReadMarks() {
        let posts = (1 ... 10).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 2, maxOutgoingReadId: 0, maxKnownId: 10, count: 8, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: posts, history: posts, isHistoryComplete: true)
        let categoryMark = EngineFeedPosition(date: 7, peerId: self.channelA, id: 7)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 8)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: categoryMark), 3)
    }

    func testUnreadCounterTreatsAlbumAsOnePostAndIgnoresOutgoingMessages() {
        let first = self.message(self.channelA, 10, date: 100, group: 7)
        let second = self.message(self.channelA, 11, date: 101, group: 7)
        let outgoing = FeedPageMessage(id: MessageId(peerId: self.channelA, namespace: Namespaces.Message.Cloud, id: 12), timestamp: 102, groupingKey: nil, isIncoming: false)
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 12, count: 2, markedUnread: false))])
        let history = [first, second, outgoing]
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: history, history: history, isHistoryComplete: true)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 1)
    }

    func testUnreadCounterDoesNotGuessPostsInKnownNonPostSlotsAfterMark() {
        let outgoing = FeedPageMessage(id: MessageId(peerId: self.channelA, namespace: Namespaces.Message.Cloud, id: 9), timestamp: 109, groupingKey: nil, isIncoming: false)
        let service = self.message(self.channelA, 10, date: 110)
        let empty = self.message(self.channelA, 11, date: 111)
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 11, count: 10, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [outgoing], history: [outgoing, service, empty], isHistoryComplete: false)

        // Only 1 ... 8 are unknown. A category mark can cover all or just part of that range.
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 8)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil, readIdsByPeer: [self.channelA: 7]), 1)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil, readIdsByPeer: [self.channelA: 8]), 0)
    }

    func testUnreadCounterUsesDialogCountForMissingHistoryUntilTheFeedMarkCoversIt() {
        let posts = (41 ... 100).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 100, count: 100, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: posts, history: posts, isHistoryComplete: false)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 100)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: EngineFeedPosition(date: 70, peerId: self.channelA, id: 70)), 30)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: EngineFeedPosition(date: 100, peerId: self.channelA, id: 100)), 0)
    }

    func testStoredHistoryCountsAnAlbumAcrossTheWindowAndBothReadEdges() {
        let stored = LocalFeedStoredHistory()
        let album = [Int32(1), 2, 3].map { self.message(self.channelA, $0, date: 20, group: 7) }
        let latest = self.message(self.channelA, 4, date: 21)
        for message in (album + [latest]).reversed() {
            stored.update(id: message.id.id, message: message, isPost: true)
        }
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 4, count: 3, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [latest], history: [latest], isHistoryComplete: false, storedHistory: stored)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 2)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: album[1].position), 2)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: album[2].position), 1)
        XCTAssertEqual(channel.readId(upTo: album[1].position, markAll: false), album[1].id)
        stored.update(id: 3, message: nil, isPost: false)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: album[1].position), 1)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 2)
        stored.update(id: 2, message: self.message(self.channelA, 2, date: 20), isPost: false)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 1)
    }

    func testStoredHistoryRestrictsTheRemainderToUnoccupiedHolesAboveBothMarks() {
        let stored = LocalFeedStoredHistory()
        var holes = IndexSet(integersIn: 1 ... 7)
        holes.insert(integersIn: 11 ... 15)
        stored.updateHoles(holes)
        let outgoing = FeedPageMessage(id: MessageId(peerId: self.channelA, namespace: Namespaces.Message.Cloud, id: 12), timestamp: 12, groupingKey: nil, isIncoming: false)
        stored.update(id: 12, message: outgoing, isPost: true)
        stored.update(id: 13, message: self.message(self.channelA, 13, date: 13), isPost: false)
        stored.update(id: 14, message: self.message(self.channelA, 14, date: 14, group: 8), isPost: true)
        stored.update(id: 15, message: self.message(self.channelA, 15, date: 15, group: 8), isPost: true)
        // Only 6, 7 and 11 are unoccupied. IDs 8 ... 10 are known absent, even with a stale dialog count.
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 0, newestId: 15, dialogUnread: 9), 4)
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 7, newestId: 15, dialogUnread: 9), 2)
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 11, newestId: 15, dialogUnread: 9), 1)
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 0, newestId: 15, dialogUnread: 3), 1)
        stored.updateHoles([])
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 0, newestId: 15, dialogUnread: 9), 1)
        stored.updateHoles(holes)
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 0, newestId: 15, dialogUnread: 9), 4)
        stored.update(id: 12, message: nil, isPost: false)
        XCTAssertEqual(stored.unreadCount(chatReadId: 5, feedReadId: 0, newestId: 15, dialogUnread: 9), 5)
    }

    func testStoredHistoryFindsSparseDatedMarksAndKeepsLateSameSecondPosts() {
        let stored = LocalFeedStoredHistory()
        let first = self.message(self.channelA, 400, date: 9)
        let second = self.message(self.channelA, 10_000, date: 10)
        let late = self.message(self.channelA, 10_001, date: 10)
        let last = self.message(self.channelA, 2_000_000, date: 12)
        for message in [first, second, late, last] {
            stored.update(id: message.id.id, message: message, isPost: true)
        }
        let mark = EngineFeedPosition(date: 10, peerId: self.channelB, id: 1)
        XCTAssertEqual(stored.readId(peerId: self.channelA, upTo: mark, after: 0), 10_001)
        XCTAssertEqual(stored.readId(peerId: self.channelA, upTo: mark, after: 10_000), 10_000)
        XCTAssertEqual(stored.readId(peerId: self.channelA, upTo: first.position, after: 0), 400)
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 2_000_000, count: 4, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [last], history: [last], isHistoryComplete: false, storedHistory: stored)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: mark, readIdsByPeer: [self.channelA: 10_000]), 2)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: mark), 1)
    }

    func testUnreadCounterKeepsCategoryReadPositionsIndependent() {
        let posts = (1 ... 10).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 10, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: posts, history: posts, isHistoryComplete: true)
        let categoryAReadMark = EngineFeedPosition(date: 5, peerId: self.channelA, id: 5)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: categoryAReadMark), 5)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 10)
    }

    func testUnreadCounterReturnsZeroWithoutUnreadCloudMessages() {
        let post = self.message(self.channelA, 1, date: 1)
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 1, count: 0, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [post], history: [post], isHistoryComplete: true)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil), 0)
    }

    func testUnreadCounterUsesPersistedChannelReadIdForUnloadedHistory() {
        let posts = (41 ... 100).map { self.message(self.channelA, Int32($0), date: Int32($0)) }
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 100, count: 100, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: posts, history: posts, isHistoryComplete: false)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil, readIdsByPeer: [self.channelA: 70]), 30)
    }

    func testUnreadCounterKeepsNewSameSecondPostAfterCategoryMark() {
        let post = self.message(self.channelB, 6, date: 200)
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 5, maxOutgoingReadId: 0, maxKnownId: 6, count: 1, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelB, readState: state, posts: [post], history: [post], isHistoryComplete: true)
        let readPosition = EngineFeedPosition(date: 200, peerId: self.channelA, id: 20)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: readPosition, readIdsByPeer: [self.channelB: 5]), 1)
    }

    func testReadIdSupportsMarkAllBeforeDatedHistoryArrives() {
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 40, count: 3, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [], history: [], isHistoryComplete: false)
        XCTAssertEqual(channel.readId(upTo: nil, markAll: true), MessageId(peerId: self.channelA, namespace: Namespaces.Message.Cloud, id: 40))
        XCTAssertNil(channel.readId(upTo: nil, markAll: false))
    }

    func testReadIdRejectsNonMemberSentinel() {
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: Int32.max - 1, count: 0, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [], history: [], isHistoryComplete: false)
        XCTAssertNil(channel.readId(upTo: nil, markAll: true))
    }

    func testUnreadCounterCountsMessageArrivingAfterIdOnlyMark() {
        let post = self.message(self.channelA, 41, date: 41)
        let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: 40, maxOutgoingReadId: 0, maxKnownId: 41, count: 1, markedUnread: false))])
        let channel = LocalFeedUnreadChannel(peerId: self.channelA, readState: state, posts: [post], history: [post], isHistoryComplete: false)
        XCTAssertEqual(localFeedUnreadPostCount(channels: [channel], readPosition: nil, readIdsByPeer: [self.channelA: 40]), 1)
    }

    func testSameGroupingKeyInDifferentChannelsStaysSeparate() {
        let entries = groupFeedMessages([self.message(self.channelA, 10, date: 300, group: 7), self.message(self.channelB, 10, date: 300, group: 7)])
        XCTAssertEqual(entries.count, 2)
    }

    func testMergeDedupesAndSortsNewestFirst() {
        let existing = groupFeedMessages([self.message(self.channelA, 1, date: 100), self.message(self.channelA, 2, date: 200)])
        let page = groupFeedMessages([self.message(self.channelA, 2, date: 200), self.message(self.channelB, 3, date: 300)])
        let merged = mergeFeedEntries(existing, page)
        XCTAssertEqual(merged.map { $0.messageIds.map(\.id) }, [[3], [2], [1]])
    }

    func testMergeJoinsAnAlbumSplitAcrossPages() {
        let existing = groupFeedMessages([self.message(self.channelA, 10, date: 300, group: 7), self.message(self.channelA, 11, date: 300, group: 7)])
        let page = groupFeedMessages([self.message(self.channelA, 12, date: 300, group: 7), self.message(self.channelA, 9, date: 250)])
        let merged = mergeFeedEntries(existing, page)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].messageIds.map(\.id), [10, 11, 12])
        XCTAssertEqual(merged[0].position.id, 12)
    }

    func testReadMarkOnlyMovesForward() {
        let p100 = EngineFeedPosition(date: 100, peerId: self.channelA, id: 1)
        let p200 = EngineFeedPosition(date: 200, peerId: self.channelA, id: 2)
        XCTAssertEqual(advancedFeedReadPosition(current: nil, candidate: p100), p100)
        XCTAssertEqual(advancedFeedReadPosition(current: p100, candidate: p200), p200)
        XCTAssertNil(advancedFeedReadPosition(current: p200, candidate: p100))
        XCTAssertNil(advancedFeedReadPosition(current: p200, candidate: p200))
    }

    func testForYouBatchKeepsServerOrderAndJoinsAlbums() {
        let items = forYouItems(from: [.message(self.message(self.channelB, 5, date: 100)), .interests, .message(self.message(self.channelA, 10, date: 900, group: 3)), .message(self.message(self.channelA, 11, date: 900, group: 3))])
        XCTAssertEqual(items.map(forYouTestDescription), ["5", "interests", "10,11"])
    }

    func testForYouMessageGroupBecomesOneEntryAtItsNewestMessage() {
        let items = forYouItems(from: [.group([self.message(self.channelA, 10, date: 900, group: 3), self.message(self.channelA, 11, date: 901, group: 3)]), .message(self.message(self.channelB, 5, date: 100))])
        XCTAssertEqual(items.map(forYouTestDescription), ["10,11", "5"])
        guard case let .post(entry) = items[0] else {
            XCTFail("expected a post")
            return
        }
        XCTAssertEqual(entry.position, EngineFeedPosition(date: 901, peerId: self.channelA, id: 11))
        XCTAssertEqual(entry.groupingKey, 3)
    }

    // The server says what the group is: its messages are one entry even without a shared grouping key.
    func testForYouMessageGroupWithoutAGroupingKeyIsStillOneEntry() {
        let items = forYouItems(from: [.group([self.message(self.channelA, 10, date: 900), self.message(self.channelA, 11, date: 900)])])
        XCTAssertEqual(items.map(forYouTestDescription), ["10,11"])
    }

    // An album the batch carries partly as a group and partly as a message, in either order, is one entry.
    func testForYouMessageGroupJoinsTheRestOfItsAlbum() {
        let after = forYouItems(from: [.message(self.message(self.channelA, 10, date: 900, group: 3)), .interests, .group([self.message(self.channelA, 11, date: 900, group: 3), self.message(self.channelA, 12, date: 900, group: 3)])])
        XCTAssertEqual(after.map(forYouTestDescription), ["10,11,12", "interests"])
        let before = forYouItems(from: [.group([self.message(self.channelA, 11, date: 900, group: 3)]), .message(self.message(self.channelA, 10, date: 900, group: 3))])
        XCTAssertEqual(before.map(forYouTestDescription), ["10,11"])
    }

    func testForYouMessageGroupJoinsAnEntryThatHasOneOfItsMessages() {
        let items = forYouItems(from: [.message(self.message(self.channelA, 10, date: 900)), .group([self.message(self.channelA, 10, date: 900), self.message(self.channelA, 11, date: 900)])])
        XCTAssertEqual(items.map(forYouTestDescription), ["10,11"])
    }

    func testAppendSkipsKnownPostsAndTheBatchBlockReplacesTheOldOne() {
        let list = forYouItems(from: [.message(self.message(self.channelA, 1, date: 1)), .interests, .message(self.message(self.channelA, 2, date: 2))])
        let batch = forYouItems(from: [.message(self.message(self.channelA, 2, date: 2)), .message(self.message(self.channelB, 3, date: 3)), .interests, .interests])
        XCTAssertEqual(appendingForYouBatch(list, batch).map(forYouTestDescription), ["1", "2", "3", "interests"])
    }

    func testAppendWithoutABlockKeepsTheOldOne() {
        let list = forYouItems(from: [.interests, .message(self.message(self.channelA, 1, date: 1))])
        let batch = forYouItems(from: [.message(self.message(self.channelB, 3, date: 3))])
        XCTAssertEqual(appendingForYouBatch(list, batch).map(forYouTestDescription), ["interests", "1", "3"])
    }

    // A For you batch counts items, not albums, so an album can straddle two batches. Two entries for one
    // album would share the row identity `album-<peer>-<groupingKey>`, which CoreList rejects with a
    // precondition failure, on every launch once persisted.
    func testAppendJoinsAnAlbumSplitAcrossBatches() {
        let list = forYouItems(from: [.message(self.message(self.channelA, 10, date: 300, group: 7)), .message(self.message(self.channelA, 11, date: 300, group: 7))])
        let batch = forYouItems(from: [.message(self.message(self.channelA, 12, date: 300, group: 7)), .message(self.message(self.channelB, 3, date: 3))])
        XCTAssertEqual(appendingForYouBatch(list, batch).map(forYouTestDescription), ["10,11,12", "3"])
    }

    func testPrependJoinsAnAlbumSplitAcrossBatches() {
        let list = forYouItems(from: [.message(self.message(self.channelA, 10, date: 300, group: 7))])
        let batch = forYouItems(from: [.message(self.message(self.channelB, 3, date: 3)), .message(self.message(self.channelA, 11, date: 300, group: 7))])
        XCTAssertEqual(prependingForYouBatch(list, batch).map(forYouTestDescription), ["3", "10,11"])
    }

    func testPrependPutsTheBatchOnTop() {
        let list = forYouItems(from: [.message(self.message(self.channelA, 1, date: 1))])
        let batch = forYouItems(from: [.message(self.message(self.channelB, 3, date: 3))])
        XCTAssertEqual(prependingForYouBatch(list, batch).map(forYouTestDescription), ["3", "1"])
    }

    // A refresh never moves the interests block: the feed's block stays where it was, below the posts it sat among,
    // and the batch's marker is dropped. Only a feed without one takes the batch's, never between the new posts.
    // A load-more keeps the server's placement.
    func testPrependKeepsTheFeedsInterestsBlockWhereItWas() {
        let list = forYouItems(from: [.message(self.message(self.channelA, 1, date: 1)), .interests, .message(self.message(self.channelA, 2, date: 2))])
        let between = forYouItems(from: [.message(self.message(self.channelB, 3, date: 3)), .interests, .message(self.message(self.channelB, 4, date: 4))])
        XCTAssertEqual(prependingForYouBatch(list, between).map(forYouTestDescription), ["3", "4", "1", "interests", "2"])
        let above = forYouItems(from: [.interests, .message(self.message(self.channelB, 3, date: 3))])
        XCTAssertEqual(prependingForYouBatch(list, above).map(forYouTestDescription), ["3", "1", "interests", "2"])
        let noBlock = forYouItems(from: [.message(self.message(self.channelA, 1, date: 1))])
        XCTAssertEqual(prependingForYouBatch(noBlock, between).map(forYouTestDescription), ["3", "4", "interests", "1"])
        XCTAssertEqual(appendingForYouBatch(list, between).map(forYouTestDescription), ["1", "2", "3", "interests", "4"])
    }

    func testPostCountIgnoresTheBlock() {
        XCTAssertEqual(forYouPostCount(forYouItems(from: [.interests, .message(self.message(self.channelA, 1, date: 1))])), 1)
    }

    // An interests block alone is not a feed yet, so the batch after it is still the first one.
    func testTheFirstForYouBatchIsLarger() {
        XCTAssertEqual(forYouBatchLimit(for: []), 100)
        XCTAssertEqual(forYouBatchLimit(for: forYouItems(from: [.interests])), 100)
        XCTAssertEqual(forYouBatchLimit(for: forYouItems(from: [.message(self.message(self.channelA, 1, date: 1))])), 40)
    }

    // An Added feed that loaded empty used to stay empty: the newer probe needs a top entry to page from.
    func testRevalidatingAnEmptyAddedFeedReloadsIt() {
        XCTAssertEqual(addedFeedRevalidation(hasEntries: false, isLoadingInitial: false, hasNewer: false), .reloadInitial)
    }

    func testRevalidatingAnAddedFeedProbesForNewerPosts() {
        XCTAssertEqual(addedFeedRevalidation(hasEntries: true, isLoadingInitial: false, hasNewer: false), .loadNewer)
        // The pill already offers them.
        XCTAssertEqual(addedFeedRevalidation(hasEntries: true, isLoadingInitial: false, hasNewer: true), .none)
    }

    func testRevalidatingDuringTheFirstLoadDoesNothing() {
        XCTAssertEqual(addedFeedRevalidation(hasEntries: false, isLoadingInitial: true, hasNewer: false), .none)
        XCTAssertEqual(addedFeedRevalidation(hasEntries: true, isLoadingInitial: true, hasNewer: false), .none)
    }

    func testSnapshotKeepsTheTopItems() {
        let list = forYouItems(from: (1 ... 310).map { .message(self.message(self.channelA, Int32($0), date: Int32($0))) })
        let snapshot = forYouSnapshotItems(list, maxItems: 300)
        XCTAssertEqual(snapshot.count, 300)
        XCTAssertEqual(snapshot.first.map(forYouTestDescription), "1")
        XCTAssertEqual(snapshot.last.map(forYouTestDescription), "300")
    }
}

private func forYouTestDescription(_ item: EngineForYouItem) -> String {
    switch item {
    case .interests:
        return "interests"
    case let .post(entry):
        return entry.messageIds.map { "\($0.id)" }.joined(separator: ",")
    }
}
