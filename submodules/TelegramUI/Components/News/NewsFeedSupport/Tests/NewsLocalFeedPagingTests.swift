import XCTest
import NewsFeedSupport

final class NewsLocalFeedPagingTests: XCTestCase {
    func testShortListPagesOncePerDragEvenWhenItAlreadyFits() {
        var paging = NewsLocalFeedPaging()
        XCTAssertFalse(paging.shouldLoadOlder(delta: 0, dragging: false, decelerating: false, pulled: false, atBottom: true))
        for _ in 0 ..< 2 {
            paging.beginDrag()
            XCTAssertTrue(paging.shouldLoadOlder(delta: 5, dragging: true, decelerating: false, pulled: false, atBottom: true))
            XCTAssertFalse(paging.shouldLoadOlder(delta: 8, dragging: true, decelerating: false, pulled: false, atBottom: true))
            XCTAssertFalse(paging.shouldLoadOlder(delta: 2, dragging: false, decelerating: true, pulled: false, atBottom: true))
        }
    }

    func testRefreshReboundCannotPageEvenWhenItPassesRest() {
        var paging = NewsLocalFeedPaging()
        paging.beginDrag()
        XCTAssertFalse(paging.shouldLoadOlder(delta: -20, dragging: true, decelerating: false, pulled: true, atBottom: true))
        XCTAssertFalse(paging.shouldLoadOlder(delta: 5, dragging: true, decelerating: false, pulled: true, atBottom: true))
        XCTAssertFalse(paging.shouldLoadOlder(delta: 15, dragging: false, decelerating: true, pulled: false, atBottom: true))
    }

    func testMomentumCanReachANewEdgeUntilTheReaderLeaves() {
        var paging = NewsLocalFeedPaging()
        paging.beginDrag()
        XCTAssertFalse(paging.shouldLoadOlder(delta: 40, dragging: true, decelerating: false, pulled: false, atBottom: false))
        XCTAssertTrue(paging.shouldLoadOlder(delta: 30, dragging: false, decelerating: true, pulled: false, atBottom: true))
        XCTAssertFalse(paging.shouldLoadOlder(delta: 20, dragging: false, decelerating: true, pulled: false, atBottom: false))
        XCTAssertTrue(paging.shouldLoadOlder(delta: 10, dragging: false, decelerating: true, pulled: false, atBottom: true))
        paging.cancel()
        XCTAssertFalse(paging.shouldLoadOlder(delta: 5, dragging: false, decelerating: true, pulled: false, atBottom: false))
        XCTAssertFalse(paging.shouldLoadOlder(delta: 2, dragging: false, decelerating: true, pulled: false, atBottom: true))
    }
}
