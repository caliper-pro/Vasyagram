import Foundation
import XCTest
@testable import Postbox

final class MessageHistoryViewHoleTests: XCTestCase {
    func testDisposingBeforeRegistrationNeverPublishesTheMissingId() {
        let fixture = PostboxFixture(name: "CancelledHistoryAnchor")
        defer { fixture.close() }
        let id = MessageHistoryTableFixture.messageId(peer: 700, id: 7)
        fixture.transaction { transaction in
            transaction.addHole(peerId: id.peerId, threadId: nil, namespace: id.namespace, space: .everywhere, range: 1 ... 7)
        }
        let requests = fixture.observe(fixture.postbox.messageHistoryHolesView())
        requests.waitForValues(count: 1)
        // Registration is a queued transaction. Dispose it while still holding the Postbox queue.
        fixture.queue.sync {
            fixture.postbox.trackMessageHistoryHole(at: id).dispose()
        }
        fixture.transaction { _ in }
        XCTAssertTrue(requests.values.allSatisfy { $0.entries.isEmpty })
    }

    func testSharedAnchorFollowsOnlyItsOwnIdUntilTheLastReaderLeaves() {
        let fixture = PostboxFixture(name: "SharedHistoryAnchor")
        defer { fixture.close() }
        let id = MessageHistoryTableFixture.messageId(peer: 700, id: 7)
        fixture.transaction { transaction in
            transaction.addHole(peerId: id.peerId, threadId: nil, namespace: id.namespace, space: .everywhere, range: 1 ... 9)
        }
        let requests = fixture.observe(fixture.postbox.messageHistoryHolesView())
        requests.waitForValues(count: 1)
        let first = fixture.postbox.trackMessageHistoryHole(at: id)
        let second = fixture.postbox.trackMessageHistoryHole(at: id)
        // The first emission only confirms one reader. Queue a transaction behind both registrations.
        fixture.transaction { _ in }
        XCTAssertEqual(requests.waitForValues(count: 2).last?.entries.first?.direction, .aroundId(id))
        first.dispose()
        fixture.queue.sync {}
        XCTAssertEqual(requests.values.map { $0.entries.count }, [0, 1])
        fixture.transaction { transaction in
            transaction.removeHole(peerId: id.peerId, threadId: nil, namespace: id.namespace, space: .everywhere, range: 7 ... 7)
        }
        XCTAssertEqual(requests.waitForValues(count: 3).last?.entries.count, 0)
        fixture.transaction { transaction in
            transaction.addHole(peerId: id.peerId, threadId: nil, namespace: id.namespace, space: .everywhere, range: 7 ... 7)
        }
        XCTAssertEqual(requests.waitForValues(count: 4).last?.entries.first?.direction, .aroundId(id))
        second.dispose()
        XCTAssertEqual(requests.waitForValues(count: 5).map { $0.entries.count }, [0, 1, 0, 1, 0])
    }

    func testOnlyNewMissingIdsInvalidateTheSample() {
        let space = PeerIdAndNamespace(peerId: MessageHistoryTableFixture.peerId(700), namespace: PostboxFixture.messageNamespace)
        var holes = HistoryViewHoles(holesBySpace: [:])
        XCTAssertTrue(holes.insertHole(space: space, range: 5 ... 9))
        XCTAssertFalse(holes.insertHole(space: space, range: 6 ... 8))
        XCTAssertTrue(holes.insertHole(space: space, range: 1 ... 6))
        XCTAssertTrue(holes.removeHole(space: space, range: 4 ... 5))
        XCTAssertFalse(holes.removeHole(space: space, range: 4 ... 5))
        XCTAssertTrue(holes.insertHole(space: space, range: 3 ... 7))
        XCTAssertEqual(holes.holesBySpace[space], IndexSet(integersIn: 1 ... 9))
    }

    func testAnOlderHoleCanAppearAndCloseWithoutChangingTheVisibleMessages() throws {
        let fixture = PostboxFixture(name: "MessageHistoryViewHoleTests")
        defer { fixture.close() }
        let chat = FixturePeer(id: MessageHistoryTableFixture.peerId(700), title: "chat")
        let namespace = PostboxFixture.messageNamespace
        fixture.transaction { transaction in
            transaction.updatePeersInternal([chat], update: { _, updated in updated })
            transaction.removeHole(peerId: chat.id, threadId: nil, namespace: namespace, space: .everywhere, range: 1 ... (Int32.max - 1))
            let messages = (Int32(8) ... 10).map { id in
                MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: chat.id, namespace: namespace, id: id), timestamp: id, text: "post")
            }
            _ = transaction.addMessages(messages, location: .Random)
        }

        let history = fixture.observeHistory(peerId: chat.id, additionalData: [])
        let initial = try XCTUnwrap(history.waitForValues(count: 1).last)
        XCTAssertFalse(initial.hasHolesInRange)
        fixture.transaction { transaction in
            transaction.addHole(peerId: chat.id, threadId: nil, namespace: namespace, space: .everywhere, range: 1 ... 7)
        }
        let partial = try XCTUnwrap(history.waitForValues(count: 2).last)
        XCTAssertEqual(partial.entries.map { $0.message.id.id }, [8, 9, 10])
        XCTAssertTrue(partial.hasHolesInRange)
        XCTAssertTrue(MessageHistoryView(base: partial, fixed: nil, transient: nil).hasHolesInRange)
        fixture.transaction { transaction in
            transaction.removeHole(peerId: chat.id, threadId: nil, namespace: namespace, space: .everywhere, range: 1 ... 7)
        }
        let filled = try XCTUnwrap(history.waitForValues(count: 3).last)
        XCTAssertEqual(filled.entries.map { $0.message.id.id }, [8, 9, 10])
        XCTAssertFalse(filled.hasHolesInRange)
    }

    func testStoredChangesAreScopedAndDeduplicatedBelowTheHistoryWindow() throws {
        let fixture = PostboxFixture(name: "HistoryChanges")
        defer { fixture.close() }
        let chat = FixturePeer(id: MessageHistoryTableFixture.peerId(700), title: "chat")
        let namespace = PostboxFixture.messageNamespace
        let oldId = MessageHistoryTableFixture.messageId(peer: 700, id: 2)
        let mediaId = MediaId(namespace: 0, id: 77)
        fixture.transaction { transaction in
            transaction.updatePeersInternal([chat], update: { _, updated in updated })
            transaction.removeHole(peerId: chat.id, threadId: nil, namespace: namespace, space: .everywhere, range: 1 ... (Int32.max - 1))
            let messages = (Int32(10) ... 21).map { id in
                MessageHistoryTableFixture.storeMessage(id: MessageHistoryTableFixture.messageId(peer: 700, id: id), timestamp: id, text: "recent")
            }
            _ = transaction.addMessages(messages, location: .Random)
        }
        let history = fixture.observeHistory(peerId: chat.id, additionalData: [.historyChanges(peerId: chat.id, namespace: namespace)])
        func check(_ count: Int, _ expected: Set<MessageId>?, line: UInt = #line) throws {
            let view = try XCTUnwrap(history.waitForValues(count: count).last, line: line)
            XCTAssertEqual(view.entries.map { $0.message.id.id }, Array(Int32(12) ... 21), line: line)
            guard case let .historyChanges(peerId, space, ids)? = view.additionalData.first else {
                return XCTFail("Missing history change set", line: line)
            }
            XCTAssertEqual(peerId, chat.id, line: line)
            XCTAssertEqual(space, namespace, line: line)
            XCTAssertEqual(ids, expected, line: line)
        }
        try check(1, nil)
        fixture.transaction { transaction in
            _ = transaction.addMessages([
                MessageHistoryTableFixture.storeMessage(id: oldId, timestamp: 2, text: "before"),
                MessageHistoryTableFixture.storeMessage(id: MessageHistoryTableFixture.messageId(peer: 701, id: 2), timestamp: 2, text: "other chat")
            ], location: .Random)
        }
        try check(2, [oldId])
        fixture.transaction { transaction in
            _ = transaction.addMessages([MessageHistoryTableFixture.storeMessage(id: oldId, timestamp: 2, text: "after", media: [FixtureMedia(id: mediaId)])], location: .Random)
        }
        try check(3, [oldId])
        fixture.transaction { transaction in
            let content = transaction.getMessageContent(oldId)
            XCTAssertEqual(content?.text, "after")
            XCTAssertEqual(content?.media.first?.id, mediaId)
            _ = transaction.updateMedia(mediaId, update: nil)
        }
        try check(4, [oldId])
        fixture.transaction { transaction in
            XCTAssertEqual(transaction.getMessageContent(oldId)?.media.count, 0)
            transaction.deleteMessages([oldId], forEachMedia: nil)
        }
        try check(5, [oldId])
        fixture.transaction { transaction in
            XCTAssertNil(transaction.getMessageContent(oldId))
            transaction.addHole(peerId: chat.id, threadId: nil, namespace: namespace, space: .everywhere, range: 1 ... 5)
        }
        try check(6, [])
    }
}
