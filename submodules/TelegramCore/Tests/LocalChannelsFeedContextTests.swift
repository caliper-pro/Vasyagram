import XCTest
import Postbox
import SwiftSignalKit
import SGSimpleSettings
@testable import TelegramCore

/// Real chat list, history and cache views, with no network filling the fixture's holes.
final class LocalChannelsFeedContextTests: XCTestCase {
    private let queue = Queue()
    private let a = StateSyncFixture.channelPeerId(101)
    private let b = StateSyncFixture.channelPeerId(102)
    private let date: Int32 = 1_700_000_000
    private var fixture: StateSyncFixture!
    private var feed: LocalChannelsFeedContextImpl?

    override func setUpWithError() throws {
        try super.setUpWithError()
        self.fixture = try StateSyncFixture(name: "local-feed")
        self.fixture.transaction { transaction in
            for group in [PeerGroupId.root, Namespaces.PeerGroup.archive] {
                // Reading the list creates its initial hole lazily, including for the archive.
                _ = transaction.getTopChatListEntries(groupId: group, count: 1)
                for hole in transaction.allChatListHoles(groupId: group) {
                    transaction.replaceChatListHole(groupId: group, index: hole.index, hole: nil)
                }
            }
        }
    }

    override func tearDown() {
        self.queue.sync { self.feed = nil }
        if let fixture = self.fixture {
            XCTAssertTrue(fixture.close(), "the feed retained its Postbox")
        }
        self.fixture = nil
        super.tearDown()
    }

    private func seed(_ peer: PeerId, group: PeerGroupId = .root, id: Int32 = 1) {
        self.fixture.seedChannel(StateSyncFixture.makeChannel(id: peer, accessHash: 1, title: "Feed"), state: nil)
        self.fixture.seedChat(peerId: peer, groupId: group)
        self.fixture.storeMessage(peerId: peer, id: id, timestamp: self.date, authorId: peer, text: "Post")
        self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: id, count: id)
    }

    private func open(_ filter: SGLocalFeedSettings = SGLocalFeedSettings(), markAll: Bool = false) -> SignalRecorder<AddedFeedContext.State> {
        var states: SignalRecorder<AddedFeedContext.State>!
        self.queue.sync {
            self.feed = nil
            let feed = LocalChannelsFeedContextImpl(queue: self.queue, postbox: self.fixture.postbox, filter: filter)
            self.feed = feed
            states = self.fixture.observe(feed.stateSignal)
            if markAll { feed.markAllRead() }
        }
        return states
    }

    /// One write per table for a large address book. The first channel is the quietest.
    private func seedSubscriptions(_ count: Int, topId: Int32 = 1) -> [PeerId] {
        let ids = (0 ..< count).map { StateSyncFixture.channelPeerId(Int64(10_000 + $0)) }
        self.fixture.seedPeers(ids.map { StateSyncFixture.makeChannel(id: $0, accessHash: 1, title: "Channel \($0)") })
        self.fixture.transaction { transaction in
            var messages: [StoreMessage] = []
            var states: [PeerId: [MessageId.Namespace: PeerReadState]] = [:]
            for (i, peer) in ids.enumerated() {
                transaction.updatePeerChatListInclusion(peer, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
                let id = MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: topId)
                messages.append(StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: 1, timestamp: self.date + Int32(i), flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peer, text: "Post", attributes: [], media: []))
                states[peer] = [Namespaces.Message.Cloud: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: topId, count: topId, markedUnread: false)]
            }
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            transaction.resetIncomingReadStates(states)
        }
        return ids
    }

    func testEverySubscriptionBeyondTheDialogTailIsSelectableAndPagesInOrder() throws {
        let ids = self.seedSubscriptions(520)
        let quiet = ids[0]
        self.seed(self.b, group: Namespaces.PeerGroup.archive)
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let choices = try XCTUnwrap(self.fixture.wait(localFeedChannelChoices(postbox: self.fixture.postbox)))
        XCTAssertEqual(choices.filter(\.archived).map(\.id), [self.b.toInt64()])
        XCTAssertEqual(choices.filter { !$0.archived }.map(\.id), ids.reversed().map { $0.toInt64() })
        let states = self.open()
        var page = try XCTUnwrap(states.wait { $0.last?.entries.count == 100 && $0.last?.unreadCount == 520 }.last)
        for total in [200, 300, 400, 500, 520] {
            XCTAssertTrue(page.hasOlder)
            self.queue.sync { self.feed?.loadOlder() }
            page = try XCTUnwrap(states.wait { $0.last?.entries.count == total }.last)
        }
        XCTAssertEqual(page.entries.map(\.peerId), Array(ids.reversed()))
        XCTAssertFalse(page.hasOlder)
        self.queue.sync { self.feed?.markAllRead() }
        XCTAssertEqual(states.values.last?.unreadCount, 0)
        self.fixture.storeMessage(peerId: quiet, id: 2, timestamp: self.date + 600, authorId: quiet, text: "Quiet channel, new post")
        self.fixture.seedReadState(peerId: quiet, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 2, count: 2)
        let live = try XCTUnwrap(states.wait { $0.last?.entries.count == 521 && $0.last?.unreadCount == 1 }.last)
        XCTAssertEqual(live.entries.first?.peerId, quiet)
        XCTAssertEqual(Array(live.entries.dropFirst()), page.entries)
        try self.fixture.writeFromNotificationExtension { transaction in
            transaction.updatePeerChatListInclusion(quiet, inclusion: .ifHasMessagesOrOneOf(groupId: Namespaces.PeerGroup.archive, pinningIndex: nil, minTimestamp: nil))
        }
        states.wait { $0.last?.entries.count == 519 && $0.last?.unreadCount == 0 }
        var filter = SGLocalFeedSettings()
        filter.includeArchived = true
        filter.setIncluded(false, channel: ids[1].toInt64())
        XCTAssertTrue(filter.saveCategory(id: nil, title: "Quiet"))
        filter.setIncluded(true, channels: [quiet.toInt64(), ids[1].toInt64()])
        let selected = self.open(filter)
        let category = try XCTUnwrap(selected.wait { $0.last?.entries.count == 3 && $0.last?.unreadCount == 3 }.last)
        XCTAssertEqual(category.entries.map(\.peerId), [quiet, ids[1], quiet])
        XCTAssertTrue(gaps.values.allSatisfy { $0.entries.isEmpty })
    }

    func testSubscriptionChangesAndHiddenChatsUpdateTheEditorAndFeed() throws {
        self.seed(self.a)
        self.seed(self.b)
        let group = StateSyncFixture.channelPeerId(103)
        let left = StateSyncFixture.channelPeerId(104)
        let user = StateSyncFixture.userPeerId(105)
        self.fixture.seedPeers([
            StateSyncFixture.makeChannel(id: group, accessHash: 1, title: "Group", isBroadcast: false),
            StateSyncFixture.makeChannel(id: left, accessHash: 1, title: "Left", participationStatus: .left),
            StateSyncFixture.makeUser(id: user, firstName: "Contact")
        ])
        for peer in [group, left, user] {
            self.fixture.seedChat(peerId: peer)
            self.fixture.storeMessage(peerId: peer, id: 1, timestamp: self.date + 1, authorId: peer, text: "Other")
        }
        let states = self.open()
        states.wait { $0.last?.entries.count == 2 }
        let hidden = self.fixture.postbox.addHiddenChatIds(peerIds: [self.b])
        states.wait { $0.last?.entries.map(\.peerId) == [self.a] && $0.last?.unreadCount == 1 }
        let choices = try XCTUnwrap(self.fixture.wait(localFeedChannelChoices(postbox: self.fixture.postbox)))
        XCTAssertEqual(choices.map(\.id), [self.a.toInt64()])
        hidden.dispose()
        states.wait { $0.last?.entries.count == 2 && $0.last?.unreadCount == 2 }
        self.fixture.seedChat(peerId: self.a, groupId: Namespaces.PeerGroup.archive)
        states.wait { $0.last?.entries.map(\.peerId) == [self.b] }
        self.fixture.seedPeers([StateSyncFixture.makeChannel(id: self.b, accessHash: 1, title: "Departed", participationStatus: .left)])
        states.wait { $0.last?.entries.isEmpty == true && $0.last?.unreadCount == 0 }
        self.fixture.seedPeers([StateSyncFixture.makeChannel(id: left, accessHash: 1, title: "Joined")])
        states.wait { $0.last?.entries.map(\.peerId) == [left] }
        self.fixture.seedChat(peerId: self.a)
        states.wait { $0.last?.entries.map(\.peerId) == [left, self.a] }
        self.fixture.transaction { $0.updatePeerChatListInclusion(left, inclusion: .notIncluded) }
        states.wait { $0.last?.entries.map(\.peerId) == [self.a] }
    }

    func testEditorBadgeAndRefreshRegisterNoGapsAndPagingRegistersOnlyTheFrontier() throws {
        let ids = self.seedSubscriptions(64, topId: 12)
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let choices = try XCTUnwrap(self.fixture.wait(localFeedChannelChoices(postbox: self.fixture.postbox)))
        XCTAssertEqual(choices.count, ids.count)
        let states = self.open()
        states.wait { $0.last?.entries.count == 1 && $0.last?.unreadCount == 64 * 12 }
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.loadNewer(force: true)
        }
        states.wait { $0.contains(where: { $0.isLoadingNewer }) && $0.last?.isLoadingNewer == false }
        XCTAssertTrue(gaps.values.allSatisfy { $0.entries.isEmpty })
        for i in [63, 62] {
            self.queue.sync { self.feed?.loadOlder() }
            let anchor = MessageId(peerId: ids[i], namespace: Namespaces.Message.Cloud, id: 11)
            gaps.wait { $0.last?.entries.first?.direction == .aroundId(anchor) }
            self.fixture.removeAllHoles(peerId: ids[i])
            states.wait { $0.last?.entries.count == 65 - i && $0.last?.isLoadingOlder == false }
            gaps.wait { $0.last?.entries.isEmpty == true }
        }
        self.queue.sync { self.feed?.loadOlder() }
        gaps.wait { $0.last?.entries.count == 1 }
        self.queue.sync { self.feed = nil }
        gaps.wait { $0.last?.entries.isEmpty == true }
        XCTAssertEqual(gaps.values.map { $0.entries.count }.max(), 1)
    }

    func testMissingTopLoadsOnOpenAlongsideCachedPostsAndStopsAtTheNextGap() throws {
        self.seed(self.a)
        self.seed(self.b, id: 8)
        self.fixture.transaction { transaction in
            transaction.addHole(peerId: self.b, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 9 ... (Int32.max - 1))
        }
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let states = self.open()
        let cached = try XCTUnwrap(states.wait { $0.last?.entries.map(\.peerId) == [self.a] && $0.last?.unreadCount == 9 }.last)
        XCTAssertTrue(gaps.values.allSatisfy { $0.entries.isEmpty })
        self.queue.sync { self.feed?.revalidate() }
        let anchor = MessageId(peerId: self.b, namespace: Namespaces.Message.Cloud, id: Int32.max - 1)
        gaps.wait { $0.last?.entries.first?.direction == .aroundId(anchor) }
        self.fixture.storeMessage(peerId: self.b, id: 9, timestamp: self.date + 1, authorId: self.b, text: "Newest")
        let filled = try XCTUnwrap(states.wait { $0.last?.entries.map(\.position.id) == [9, 8] }.last)
        XCTAssertTrue(filled.hasOlder)
        XCTAssertEqual(filled.windowGeneration, cached.windowGeneration)
        gaps.wait { $0.last?.entries.isEmpty == true }
        // Filling the head must not also ask for the next seven posts before the reader scrolls.
        XCTAssertTrue(gaps.values.flatMap(\.entries).allSatisfy { $0.direction == .aroundId(anchor) })
        self.queue.sync { self.feed?.loadOlder() }
        let older = MessageId(peerId: self.b, namespace: Namespaces.Message.Cloud, id: 7)
        gaps.wait { $0.last?.entries.first?.direction == .aroundId(older) }
        self.fixture.removeAllHoles(peerId: self.b)
        states.wait { $0.last?.entries.map(\.position.id) == [9, 8, 1] && $0.last?.hasOlder == false }
        XCTAssertEqual(gaps.values.map { $0.entries.count }.max(), 1)
    }

    func testRemovingThenSwitchingAwayFromAMissingTopCancelsItsRequest() throws {
        for peer in [self.a, self.b] {
            self.seed(peer)
            self.fixture.transaction { transaction in
                transaction.addHole(peerId: peer, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... (Int32.max - 1))
            }
        }
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let states = self.open()
        states.wait { $0.last?.isLoadingInitial == false && $0.last?.unreadCount == 2 }
        XCTAssertTrue(gaps.values.allSatisfy { $0.entries.isEmpty })
        self.queue.sync { self.feed?.revalidate() }
        let request = try XCTUnwrap(gaps.wait { $0.last?.entries.count == 1 }.last?.entries.first)
        guard case let .aroundId(first) = request.direction else { return XCTFail("Expected a missing upper range") }
        let remaining = first.peerId == self.a ? self.b : self.a
        self.fixture.transaction { $0.updatePeerChatListInclusion(first.peerId, inclusion: .notIncluded) }
        let second = MessageId(peerId: remaining, namespace: Namespaces.Message.Cloud, id: Int32.max - 1)
        gaps.wait { $0.last?.entries.first?.direction == .aroundId(second) }
        states.wait { $0.last?.unreadCount == 1 }
        var category = SGLocalFeedSettings()
        XCTAssertTrue(category.saveCategory(id: nil, title: "Empty"))
        let empty = self.open(category)
        self.queue.sync { self.feed?.revalidate() }
        empty.wait { $0.last?.isLoadingInitial == false && $0.last?.hasOlder == false }
        gaps.wait { $0.last?.entries.isEmpty == true }
        self.fixture.removeAllHoles(peerId: remaining)
        XCTAssertTrue(empty.values.allSatisfy { $0.entries.isEmpty && $0.unreadCount == 0 })
        XCTAssertEqual(gaps.values.map { $0.entries.count }.max(), 1)
    }

    func testAnInsertBelowASparseHeadIsVisibleWithoutScrolling() {
        self.seed(self.a, id: 8)
        self.fixture.transaction { transaction in
            transaction.removeHole(peerId: self.a, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 5 ... 7)
        }
        let states = self.open()
        states.wait { $0.last?.entries.map(\.position.id) == [8] }
        self.fixture.storeMessage(peerId: self.a, id: 6, timestamp: self.date - 2, authorId: self.a, text: "Late", location: .Random)
        states.wait { $0.last?.entries.map(\.position.id) == [8, 6] }
    }

    func testLeavingReaderWithdrawsTheGapWhileBadgeContinuesAndResumesOnReturn() throws {
        self.seed(self.a, id: 8)
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let states = self.open()
        states.wait { $0.last?.entries.count == 1 && $0.last?.unreadCount == 8 }
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.loadOlder()
        }
        let anchor = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 7)
        gaps.wait { $0.last?.entries.first?.direction == .aroundId(anchor) }
        self.queue.sync { self.feed?.suspendHistoryLoading() }
        let suspended = gaps.wait { $0.last?.entries.isEmpty == true }.count
        self.seed(self.b)
        self.fixture.transaction { transaction in
            transaction.addHole(peerId: self.b, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... (Int32.max - 1))
        }
        self.fixture.storeMessage(peerId: self.a, id: 9, timestamp: self.date + 1, authorId: self.a, text: "Live")
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 9, count: 9)
        states.wait { $0.last?.unreadCount == 10 && $0.last?.entries.map(\.position.id) == [9, 8] }
        self.queue.sync { self.feed?.markRead(upTo: EngineFeedPosition(date: self.date + 1, peerId: self.a, id: 9)) }
        XCTAssertNil(states.values.last?.readMaxPosition)
        XCTAssertEqual(states.values.last?.unreadCount, 10)
        XCTAssertEqual(gaps.values.count, suspended)
        self.queue.sync { self.feed?.revalidate() }
        gaps.wait { $0.last?.entries.first?.direction == .aroundId(anchor) }
        try self.fixture.writeFromNotificationExtension { transaction in
            transaction.removeHole(peerId: self.a, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... 7)
        }
        let top = MessageId(peerId: self.b, namespace: Namespaces.Message.Cloud, id: Int32.max - 1)
        gaps.wait { $0.last?.entries.first?.direction == .aroundId(top) }
        self.fixture.removeAllHoles(peerId: self.b)
        states.wait { $0.last?.entries.count == 3 && $0.last?.unreadCount == 3 && $0.last?.hasOlder == false }
        gaps.wait { $0.last?.entries.isEmpty == true }
        XCTAssertEqual(gaps.values.map { $0.entries.count }.max(), 1)
    }

    func testLatePostInSameSecondCanBeReadBelowTheGlobalMark() {
        self.seed(self.a)
        self.seed(self.b)
        let states = self.open()
        states.wait { $0.last?.entries.count == 2 && $0.last?.unreadCount == 2 }
        let top = EngineFeedPosition(date: self.date, peerId: self.b, id: 1)
        self.queue.sync { self.feed?.markAllRead() }
        states.wait { $0.last?.readMaxPosition == top && $0.last?.unreadCount == 0 }

        self.fixture.storeMessage(peerId: self.a, id: 2, timestamp: self.date, authorId: self.a, text: "Late post")
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 2, count: 2)
        states.wait { $0.last?.entries.count == 3 && $0.last?.unreadCount == 1 }
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.markRead(upTo: EngineFeedPosition(date: self.date, peerId: self.a, id: 2))
            self.feed = nil // switch before the delayed write fires
        }
        XCTAssertEqual(states.values.last?.unreadCount, 0)
        let reopened = self.open()
        reopened.wait { $0.last?.entries.count == 3 }
        XCTAssertEqual(reopened.values.last?.readMaxPosition, top)
        XCTAssertEqual(reopened.values.last?.unreadCount, 0)
        XCTAssertEqual(self.fixture.combinedReadState(self.a)?.count, 2)
    }

    func testDeferredMarkAllAndChatReadsRespectCategoryAndArchive() {
        self.seed(self.a)
        self.seed(self.b, group: Namespaces.PeerGroup.archive)
        let archived = self.fixture.transaction { $0.getPeerChatListIndex(self.b)?.0 } ?? nil
        XCTAssertEqual(archived, Namespaces.PeerGroup.archive)
        var category = SGLocalFeedSettings()
        category.includeArchived = true
        XCTAssertTrue(category.saveCategory(id: nil, title: "Selected"))
        category.setIncluded(true, channel: self.b.toInt64())
        let marked = self.open(category, markAll: true)
        marked.wait { $0.last?.entries.first?.peerId == self.b && $0.last?.unreadCount == 0 }
        XCTAssertEqual(marked.values.last?.entries.count, 1)
        XCTAssertEqual(self.fixture.combinedReadState(self.b)?.count, 1)

        var all = SGLocalFeedSettings()
        let main = self.open(all)
        main.wait { $0.last?.entries.first?.peerId == self.a && $0.last?.unreadCount == 1 }
        all.includeArchived = true
        let both = self.open(all)
        both.wait { $0.last?.entries.count == 2 && $0.last?.unreadCount == 2 }
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 1, count: 0)
        both.wait { $0.last?.entries.count == 2 && $0.last?.unreadCount == 1 }
        let reopened = self.open(category)
        reopened.wait { $0.last?.entries.first?.peerId == self.b }
        XCTAssertEqual(reopened.values.last?.unreadCount, 0)
        XCTAssertEqual(reopened.values.last?.windowReadMarkPosition?.peerId, self.b)
    }

    func testMissingHistoryBeforeCategoryMarkDoesNotResurfaceAsOutgoingOrServicePosts() {
        self.fixture.seedChannel(StateSyncFixture.makeChannel(id: self.a, accessHash: 1, title: "Feed"), state: nil)
        self.fixture.seedChat(peerId: self.a)
        self.fixture.storeMessage(peerId: self.a, id: 9, timestamp: self.date, authorId: self.a, text: "My post", incoming: false)
        self.fixture.storeMessage(peerId: self.a, id: 10, timestamp: self.date + 1, authorId: self.a, text: "", media: [TelegramMediaAction(action: .pinnedMessageUpdated)])
        self.fixture.storeMessage(peerId: self.a, id: 11, timestamp: self.date + 2, authorId: self.a, text: "")
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 11, count: 10)
        XCTAssertEqual(self.fixture.holes(peerId: self.a), IndexSet(integersIn: 1 ... 8))
        var category = SGLocalFeedSettings()
        XCTAssertTrue(category.saveCategory(id: nil, title: "Selected"))
        category.setIncluded(true, channel: self.a.toInt64())
        let filterId = category.readFilterId
        let readId = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 8)
        self.fixture.transaction { transaction in
            applyFeedReadState(transaction: transaction, filterId: filterId, maxPosition: nil, channelReadIds: [readId])
        }

        let states = self.open(category)
        states.wait { $0.last?.entries.first?.position.id == 9 }
        XCTAssertEqual(states.values.last?.entries.count, 1)
        XCTAssertEqual(states.values.last?.unreadCount, 0)
        self.fixture.storeMessage(peerId: self.a, id: 12, timestamp: self.date + 3, authorId: self.a, text: "New post")
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 12, count: 11)
        states.wait { $0.last?.entries.first?.position.id == 12 && $0.last?.unreadCount == 1 }
    }

    func testStoredAlbumAcrossScanPagesTracksEditsAndDeletesBelowAnUnchangedWindow() throws {
        self.seed(self.a)
        for id: Int32 in 2 ... 48 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Post", groupingKey: (32 ... 33).contains(id) ? 7 : nil)
        }
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 48, count: 48)
        let states = self.open()
        let initial = states.wait { $0.last?.entries.count == 10 && $0.last?.unreadCount == 47 }
        let window = try XCTUnwrap(initial.last?.entries)
        XCTAssertEqual(window.map(\.position.id), Array((Int32(39) ... 48).reversed()))

        self.fixture.storeMessage(peerId: self.a, id: 33, timestamp: self.date + 33, authorId: self.a, text: "Separate post", location: .Random)
        states.wait { $0.last?.unreadCount == 48 }
        self.fixture.storeMessage(peerId: self.a, id: 33, timestamp: self.date + 33, authorId: self.a, text: "Photo", location: .Random, groupingKey: 7)
        states.wait { $0.last?.unreadCount == 47 }
        self.fixture.storeMessage(peerId: self.a, id: 21, timestamp: self.date + 21, authorId: self.a, text: "", location: .Random, media: [TelegramMediaAction(action: .pinnedMessageUpdated)])
        states.wait { $0.last?.unreadCount == 46 }
        self.fixture.transaction { transaction in
            transaction.deleteMessages([MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 20)], forEachMedia: nil)
        }
        states.wait { $0.last?.unreadCount == 45 }
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 32, maxOutgoingReadId: 0, maxKnownId: 48, count: 16)
        states.wait { $0.last?.unreadCount == 16 }
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.markRead(upTo: EngineFeedPosition(date: self.date + 33, peerId: self.a, id: 33))
        }
        XCTAssertEqual(states.values.last?.unreadCount, 15)
        XCTAssertTrue(states.values.dropFirst(initial.count).allSatisfy { $0.entries == window })
    }

    func testExternalRegroupingReplacesTheStoredSnapshotWithoutMovingTheWindow() throws {
        self.seed(self.a)
        for id: Int32 in 2 ... 16 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Photo", groupingKey: id <= 3 ? 10 : (id <= 5 ? 20 : nil))
        }
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 16, count: 16)
        let states = self.open()
        let initial = states.wait { $0.last?.entries.count == 10 && $0.last?.unreadCount == 14 }
        let window = try XCTUnwrap(initial.last?.entries)
        let ids = [Int32(4), 5].map { MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: $0) }
        try self.fixture.writeFromNotificationExtension { transaction in
            transaction.updateMessageGroupingKeysAtomically(ids, groupingKey: 10)
        }
        states.wait { $0.last?.unreadCount == 13 }
        XCTAssertEqual(states.values.last?.entries, window)
        XCTAssertEqual(self.fixture.combinedReadState(self.a)?.count, 16)
    }

    func testRandomAlbumInsideAnOlderHoleDoesNotCountTwice() {
        self.seed(self.a, id: 8)
        for id: Int32 in 9 ... 20 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Post")
        }
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 20, count: 20)
        let states = self.open()
        states.wait { $0.last?.entries.count == 10 && $0.last?.unreadCount == 20 }
        for id: Int32 in 4 ... 5 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date - 8 + id, authorId: self.a, text: "Photo", location: .Random, groupingKey: 7)
        }
        states.wait { $0.last?.unreadCount == 19 }
        XCTAssertEqual(self.fixture.holes(peerId: self.a), IndexSet(integersIn: 1 ... 7))
        self.fixture.removeAllHoles(peerId: self.a)
        states.wait { $0.last?.unreadCount == 14 }
        self.fixture.transaction { transaction in
            transaction.addHole(peerId: self.a, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... 7)
        }
        states.wait { $0.last?.unreadCount == 19 }
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.markRead(upTo: EngineFeedPosition(date: self.date - 3, peerId: self.a, id: 5))
        }
        XCTAssertEqual(states.values.last?.unreadCount, 15)
        XCTAssertEqual(states.values.last?.entries.last?.position.id, 11)
    }

    func testOlderPagesKeepThePrefixAcrossAlbumsAndAQuieterChannel() throws {
        self.seed(self.a)
        self.seed(self.b)
        // The 10-message live edge cuts album 1. The next 32 stored messages cut album 2.
        for id: Int32 in 2 ... 90 {
            let album: Int64? = (80 ... 81).contains(id) ? 1 : ((48 ... 49).contains(id) ? 2 : nil)
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Post", groupingKey: album)
        }
        self.fixture.storeMessage(peerId: self.b, id: 2, timestamp: self.date + 35, authorId: self.b, text: "Quiet")
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 90, count: 90)
        self.fixture.seedReadState(peerId: self.b, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 2, count: 2)
        let states = self.open()
        var snapshot = try XCTUnwrap(states.wait { $0.last?.entries.count == 9 && $0.last?.unreadCount == 90 }.last)
        let generation = snapshot.windowGeneration
        XCTAssertEqual(snapshot.entries.map(\.position.id), Array((Int32(82) ... 90).reversed()))
        for total in [40, 73, 90] {
            XCTAssertTrue(snapshot.hasOlder)
            let previous = snapshot.entries
            self.queue.sync {
                self.feed?.loadOlder()
                self.feed?.loadOlder() // repeat while the first lookup is pending
            }
            snapshot = try XCTUnwrap(states.wait { $0.last?.entries.count == total && $0.last?.isLoadingOlder == false }.last)
            XCTAssertEqual(snapshot.windowGeneration, generation)
            XCTAssertEqual(Array(snapshot.entries.prefix(previous.count)), previous)
            XCTAssertEqual(snapshot.unreadCount, 90)
            XCTAssertNil(snapshot.readMaxPosition)
        }
        XCTAssertFalse(snapshot.hasOlder)
        XCTAssertEqual(snapshot.entries.map(\.position), snapshot.entries.map(\.position).sorted(by: >))
        XCTAssertEqual(snapshot.entries.filter { $0.groupingKey != nil }.map { $0.messageIds.map(\.id) }, [[80, 81], [48, 49]])
        XCTAssertEqual(Set(snapshot.entries.flatMap(\.messageIds)).count, 92)
        for state in states.values {
            XCTAssertTrue(state.entries.allSatisfy { $0.groupingKey == nil || $0.messageIds.count == 2 })
        }

        self.fixture.transaction { transaction in
            transaction.deleteMessages([MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 16)], forEachMedia: nil)
        }
        states.wait { $0.last?.entries.count == 89 }
        self.fixture.storeMessage(peerId: self.a, id: 91, timestamp: self.date + 91, authorId: self.a, text: "Newest")
        let latest = try XCTUnwrap(states.wait { $0.last?.entries.first?.position.id == 91 }.last)
        XCTAssertFalse(latest.entries.contains { $0.peerId == self.a && $0.position.id == 16 })
        XCTAssertEqual(latest.entries.last, snapshot.entries.last)
        XCTAssertFalse(latest.hasOlder)
    }

    func testOlderRequestSkipsServicePagesAndResumesAtAHistoryHole() throws {
        self.seed(self.a, id: 12)
        for id: Int32 in 13 ... 54 {
            let service = id <= 44
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: service ? "" : "Post", media: service ? [TelegramMediaAction(action: .pinnedMessageUpdated)] : [])
        }
        self.fixture.storeMessage(peerId: self.a, id: 3, timestamp: self.date - 9, authorId: self.a, text: "Older", location: .Random)
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let states = self.open()
        states.wait { $0.last?.entries.count == 10 }
        self.queue.sync { self.feed?.loadOlder() }
        let beforeGap = try XCTUnwrap(states.wait { $0.last?.entries.last?.position.id == 12 }.last)
        XCTAssertTrue(beforeGap.hasOlder)
        XCTAssertEqual(beforeGap.entries.count, 11)
        XCTAssertTrue(gaps.values.allSatisfy { $0.entries.isEmpty })
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.loadOlder()
        }
        let anchor = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 11)
        gaps.wait { $0.last?.entries.contains(where: { $0.direction == .aroundId(anchor) }) == true }
        XCTAssertEqual(states.values.last?.entries, beforeGap.entries)
        XCTAssertEqual(states.values.last?.isLoadingOlder, true)
        self.fixture.removeAllHoles(peerId: self.a)
        let end = try XCTUnwrap(states.wait { $0.last?.entries.last?.position.id == 3 }.last)
        XCTAssertEqual(end.entries.count, 12)
        XCTAssertFalse(end.hasOlder)
        XCTAssertFalse(end.isLoadingOlder)
        gaps.wait { $0.last?.entries.isEmpty == true }

        // A later sync can reopen part of the range already reached. The same request must
        // resume at the new edge, without another scroll or another copy of the random post.
        self.fixture.transaction { transaction in
            transaction.addHole(peerId: self.a, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 4 ... 11)
        }
        gaps.wait { $0.last?.entries.contains(where: { $0.direction == .aroundId(anchor) }) == true }
        states.wait { $0.last?.entries == beforeGap.entries }
        self.fixture.storeMessage(peerId: self.a, id: 8, timestamp: self.date - 4, authorId: self.a, text: "Filled")
        let next = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 7)
        gaps.wait { $0.last?.entries.contains(where: { $0.direction == .aroundId(next) }) == true }
        self.fixture.removeAllHoles(peerId: self.a)
        let restored = try XCTUnwrap(states.wait { $0.last?.entries.count == 13 }.last)
        XCTAssertEqual(restored.entries.suffix(3).map(\.position.id), [12, 8, 3])
        XCTAssertFalse(restored.hasOlder)
        XCTAssertEqual(restored.windowGeneration, end.windowGeneration)
        gaps.wait { $0.last?.entries.isEmpty == true }
    }

    func testOlderRangeSurvivesAnExternalChangeAndDeletionAtAnAlbumSeam() throws {
        self.seed(self.a)
        for id: Int32 in 2 ... 90 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Post", groupingKey: (48 ... 50).contains(id) ? 9 : nil)
        }
        let states = self.open()
        let initial = try XCTUnwrap(states.wait { $0.last?.entries.count == 10 }.last)
        self.queue.sync { self.feed?.loadOlder() }
        let page = try XCTUnwrap(states.wait { $0.last?.entries.last?.position.id == 51 }.last)
        XCTAssertEqual(page.entries.count, 40)
        let seam = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 49)
        let other = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 75)
        self.fixture.transaction { transaction in
            transaction.deleteMessages([seam, other], forEachMedia: nil)
        }
        let deleted = try XCTUnwrap(states.wait { $0.last?.entries.contains(where: { $0.position.id == 75 }) == false }.last)
        XCTAssertEqual(deleted.entries, page.entries.filter { $0.position.id != 75 })
        try self.fixture.writeFromNotificationExtension { transaction in
            transaction.deleteMessages([MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 72)], forEachMedia: nil)
        }
        let rebuilt = try XCTUnwrap(states.wait { $0.last?.entries.contains(where: { $0.position.id == 72 }) == false }.last)
        XCTAssertEqual(rebuilt.entries, deleted.entries.filter { $0.position.id != 72 })
        self.queue.sync { self.feed?.loadOlder() }
        let extended = try XCTUnwrap(states.wait { $0.last?.entries.last?.position.id == 17 }.last)
        XCTAssertEqual(extended.entries.first(where: { $0.groupingKey == 9 })?.messageIds.map(\.id), [48, 50])
        XCTAssertEqual(extended.windowGeneration, initial.windowGeneration)
        self.queue.sync { self.feed?.loadInitial() }
        let reset = try XCTUnwrap(states.wait { $0.last?.windowGeneration == initial.windowGeneration + 1 }.last)
        XCTAssertEqual(reset.entries, initial.entries)
        XCTAssertFalse(reset.isLoadingOlder)
        XCTAssertTrue(reset.hasOlder)
    }

    func testOlderRequestWaitsForAnOlderPostThroughLiveEditsAndCancelsOnReload() throws {
        self.seed(self.a, id: 10)
        for id: Int32 in 11 ... 30 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Post")
        }
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        let states = self.open()
        let initial = try XCTUnwrap(states.wait { $0.last?.entries.count == 10 }.last)
        self.queue.sync {
            self.feed?.loadOlder()
            // Commit before the feed queue can receive the page. The change concerns an ID
            // below the previous bound and outside the live history view.
            self.fixture.storeMessage(peerId: self.a, id: 13, timestamp: self.date + 13, authorId: self.a, text: "", location: .Random)
        }
        let page = try XCTUnwrap(states.wait { $0.last?.entries.count == 20 }.last)
        XCTAssertFalse(page.entries.contains(where: { $0.position.id == 13 }))
        XCTAssertEqual(page.entries.last?.position.id, 10)
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.loadOlder()
        }
        let anchor = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 9)
        gaps.wait { $0.last?.entries.contains(where: { $0.direction == .aroundId(anchor) }) == true }
        self.fixture.storeMessage(peerId: self.a, id: 31, timestamp: self.date + 31, authorId: self.a, text: "Live")
        let live = try XCTUnwrap(states.wait { $0.last?.entries.first?.position.id == 31 }.last)
        XCTAssertTrue(live.isLoadingOlder)
        XCTAssertEqual(Array(live.entries.dropFirst()), page.entries)
        self.queue.sync { self.feed?.loadInitial() }
        let reset = try XCTUnwrap(states.wait { $0.last?.windowGeneration == initial.windowGeneration + 1 }.last)
        XCTAssertEqual(reset.entries.map(\.position.id), Array((Int32(22) ... 31).reversed()))
        XCTAssertFalse(reset.isLoadingOlder)
        gaps.wait { $0.last?.entries.isEmpty == true }
    }

    func testNewPostsKeepTheBottomOfAPagedWindowAcrossBothChannels() throws {
        self.seed(self.a)
        self.seed(self.b)
        for id: Int32 in 2 ... 120 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: "Post")
        }
        for id: Int32 in 2 ... 10 {
            self.fixture.storeMessage(peerId: self.b, id: id, timestamp: self.date + id, authorId: self.b, text: "Quiet")
        }
        let states = self.open()
        var page = try XCTUnwrap(states.wait { $0.last?.entries.count == 10 }.last)
        for count in [42, 74, 106, 130] {
            self.queue.sync { self.feed?.loadOlder() }
            page = try XCTUnwrap(states.wait { $0.last?.entries.count == count }.last)
        }
        XCTAssertFalse(page.hasOlder)
        let bottom = try XCTUnwrap(page.entries.last?.position)
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.markRead(upTo: bottom)
        }
        // The new eleventh message pushes the first quiet post out of the live view. The
        // external write gives no changed IDs, and the burst exceeds the remaining row budget.
        try self.fixture.writeFromNotificationExtension { transaction in
            var messages: [StoreMessage] = []
            for id: Int32 in 121 ... 210 {
                let peer = id == 210 ? self.b : self.a
                let messageId = MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: peer == self.b ? 11 : id)
                messages.append(StoreMessage(id: messageId, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: 1, timestamp: self.date + id, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peer, text: "New", attributes: [], media: []))
            }
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
        }
        let live = try XCTUnwrap(states.wait { $0.last?.entries.first?.position.date == self.date + 210 }.last)
        XCTAssertEqual(live.entries.count, 220)
        XCTAssertEqual(live.entries.suffix(page.entries.count).map(\.position), page.entries.map(\.position))
        XCTAssertFalse(live.hasOlder)
        XCTAssertEqual(live.windowGeneration, page.windowGeneration)
        XCTAssertEqual(live.readMaxPosition, bottom)
        self.queue.sync { self.feed?.loadInitial() }
        let reset = try XCTUnwrap(states.wait { $0.last?.windowGeneration == page.windowGeneration + 1 }.last)
        XCTAssertEqual(reset.entries.count, 11)
        XCTAssertTrue(reset.hasOlder)
        XCTAssertEqual(reset.windowReadMarkPosition, bottom)
    }

    func testEmptyFirstWindowFindsPostsAndRebuildsAfterAnExternalWrite() throws {
        self.seed(self.a)
        for id: Int32 in 2 ... 23 {
            let group: Int64? = id <= 3 ? 28 : (id <= 5 ? 29 : nil)
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + id, authorId: self.a, text: id > 13 ? "" : "Post", groupingKey: group)
        }
        let states = self.open()
        let initial = try XCTUnwrap(states.wait { $0.last?.entries.count == 11 }.last)
        XCTAssertFalse(initial.hasOlder)
        let ids = [Int32(4), 5].map { MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: $0) }
        try self.fixture.writeFromNotificationExtension { transaction in
            transaction.updateMessageGroupingKeysAtomically(ids, groupingKey: 28)
        }
        let edited = try XCTUnwrap(states.wait { $0.last?.entries.count == 10 }.last)
        XCTAssertEqual(edited.entries.first(where: { $0.groupingKey == 28 })?.messageIds.map(\.id), [2, 3, 4, 5])
        XCTAssertEqual(edited.windowGeneration, initial.windowGeneration)
        XCTAssertFalse(edited.hasOlder)
    }

    func testLoadedAlbumAndMissingOlderMessages() {
        self.seed(self.a, id: 8)
        for id: Int32 in 9 ... 10 {
            self.fixture.storeMessage(peerId: self.a, id: id, timestamp: self.date + 1, authorId: self.a, text: "Photo", groupingKey: 7)
        }
        self.fixture.seedReadState(peerId: self.a, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 10, count: 10)
        XCTAssertEqual(self.fixture.holes(peerId: self.a), IndexSet(integersIn: 1 ... 7))
        let states = self.open()
        states.wait { $0.last?.entries.count == 2 }
        XCTAssertEqual(states.values.last?.entries.first?.messageIds.map(\.id), [9, 10])
        XCTAssertEqual(states.values.last?.unreadCount, 9)

        // A fill can close the gap without returning any posts. The same IDs then describe the entire history.
        self.fixture.removeAllHoles(peerId: self.a)
        states.wait { $0.last?.entries.count == 2 && $0.last?.unreadCount == 2 }
        self.fixture.transaction { transaction in
            transaction.addHole(peerId: self.a, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... 7)
        }
        states.wait { $0.last?.entries.count == 2 && $0.last?.unreadCount == 9 }
        self.queue.sync {
            self.feed?.revalidate()
            self.feed?.markRead(upTo: EngineFeedPosition(date: self.date, peerId: self.a, id: 8))
        }
        states.wait { $0.last?.unreadCount == 1 }
        self.queue.sync { self.feed?.markAllRead() }
        XCTAssertEqual(states.values.last?.unreadCount, 0)
        XCTAssertEqual(self.fixture.combinedReadState(self.a)?.count, 10)
    }
}
