import Foundation
import Postbox
import SGSimpleSettings
import SwiftSignalKit
import TelegramApi
import XCTest
@testable import TelegramCore

/// The account's real history loader with a scripted transport. Leaving News withdraws the
/// registration. A request the manager already started can still complete and populate Postbox.
final class LocalFeedHistoryFillTests: StateSyncTestCase {
    func testLateHeadFillUpdatesTheCacheAndTheNextGapWaitsForScrolling() {
        self.fixture.seedAccount(state: self.state(pts: 100))
        let channel = self.seedChannel(300, pts: 10, storedMessageId: 8)
        self.addHistoryFillHole(channel)
        self.seedChannel(301, pts: 10, storedMessageId: 1)
        let method = "messages.getHistory"
        self.server.on(method, .hold)
        let (_, loader) = managedMessageHistoryHoles(accountPeerId: StateSyncFixture.accountPeerId, network: self.network, postbox: self.fixture.postbox, pendingReferences: PendingMessageReferences())
        defer { loader.dispose() }
        let queue = Queue()
        var feed: LocalChannelsFeedContextImpl!
        var states: SignalRecorder<AddedFeedContext.State>!
        queue.sync {
            feed = LocalChannelsFeedContextImpl(queue: queue, postbox: self.fixture.postbox, filter: SGLocalFeedSettings())
            states = self.fixture.observe(feed.stateSignal)
        }
        defer { queue.sync { feed = nil } }
        let gaps = self.fixture.observe(self.fixture.postbox.messageHistoryHolesView())
        states.wait { $0.last?.entries.map(\.position.id) == [1] }
        XCTAssertTrue(self.server.requests.isEmpty)
        queue.sync { feed.revalidate() }
        XCTAssertTrue(self.server.waitForRequest(method))
        let peer = Api.InputPeer.inputPeerChannel(.init(channelId: 300, accessHash: 1))
        XCTAssertEqual(self.server.requests.first?.payload, HistoryFillApi.getHistoryPayload(peer: peer, offsetId: Int32.max - 1, addOffset: -50, limit: 100, maxId: Int32.max, minId: 0))
        queue.sync { feed.suspendHistoryLoading() }
        gaps.wait { $0.contains(where: { !$0.entries.isEmpty }) && $0.last?.entries.isEmpty == true }

        let posts = (Int32(1) ... 9).reversed().map { StateSyncApi.channelPost(id: $0, channelId: 300, date: self.baseDate + $0) }
        let partial = Api.messages.Messages.channelMessages(.init(flags: 0, pts: 10, count: 9, offsetIdOffset: nil, messages: Array(posts.prefix(2)), topics: [], chats: [], users: []))
        XCTAssertTrue(self.server.release(method, with: .result(partial)))
        states.wait { $0.last?.entries.map(\.position.id) == [9, 8] && $0.last?.hasOlder == true }
        XCTAssertEqual(self.fixture.holes(peerId: channel), IndexSet(integersIn: 1 ... 7))
        queue.sync { feed.revalidate() }
        XCTAssertFalse(self.server.waitForRequest(method, count: 2, timeout: 0.5))

        self.server.on(method, .result(StateSyncApi.channelMessages(pts: 10, posts)))
        queue.sync { feed.loadOlder() }
        states.wait { $0.last?.entries.count == 10 && $0.last?.hasOlder == false && $0.last?.isLoadingOlder == false }
        XCTAssertEqual(self.server.requestNames, [method, method])
        XCTAssertEqual(self.server.requests.last?.payload, HistoryFillApi.getHistoryPayload(peer: peer, offsetId: 7, addOffset: -50, limit: 100, maxId: Int32.max, minId: 0))
        XCTAssertEqual(states.values.last?.entries.filter { $0.peerId == channel }.map(\.position.id), Array((Int32(1) ... 9).reversed()))
        XCTAssertTrue(self.fixture.holes(peerId: channel).isEmpty)
        XCTAssertEqual(gaps.values.map { $0.entries.count }.max(), 1)
    }
}
