import Foundation
import XCTest
@testable import Postbox

final class MessageHistoryViewHoleTests: XCTestCase {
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
}
