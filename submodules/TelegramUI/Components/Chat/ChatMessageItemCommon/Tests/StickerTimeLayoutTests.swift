import Foundation
import XCTest
import ChatMessageItemCommon

final class StickerTimeLayoutTests: XCTestCase {
    private let status = CGRect(x: 60.0, y: 96.0, width: 60.0, height: 18.0)
    private let sticker = CGRect(x: 20.0, y: 20.0, width: 100.0, height: 100.0)
    private let share = CGRect(x: 130.0, y: 80.0, width: 30.0, height: 40.0)

    func testIncomingReservesShareBeyondTimestamp() {
        let result = sgStickerTimeSideFrames(enabled: true, status: self.status, sticker: self.sticker, incoming: true, isEmoji: false, minimumX: 8.0, maximumX: 320.0, share: self.share, obstacles: [])
        XCTAssertEqual(result.status.minX, 128.0)
        XCTAssertEqual(result.share?.minX, 196.0)
        XCTAssertEqual(result.status.minY, self.status.minY)
    }

    func testOutgoingKeepsBothFramesLeftOfSticker() {
        let sticker = self.sticker.offsetBy(dx: 200.0, dy: 0.0)
        let result = sgStickerTimeSideFrames(enabled: true, status: self.status, sticker: sticker, incoming: false, isEmoji: false, minimumX: 8.0, maximumX: 360.0, share: self.share, obstacles: [])
        XCTAssertEqual(result.status.minX, 152.0)
        XCTAssertEqual(result.share?.minX, 114.0)
    }

    func testNarrowLayoutFallsBackAsOneUnit() {
        let result = sgStickerTimeSideFrames(enabled: true, status: self.status, sticker: self.sticker, incoming: true, isEmoji: false, minimumX: 8.0, maximumX: 210.0, share: self.share, obstacles: [])
        XCTAssertEqual(result.status, self.status)
        XCTAssertEqual(result.share, self.share)
    }

    func testOverlappingReplyMovesTimestampAndShareTogether() {
        let reply = CGRect(x: 125.0, y: 90.0, width: 80.0, height: 40.0)
        let result = sgStickerTimeSideFrames(enabled: true, status: self.status, sticker: self.sticker, incoming: true, isEmoji: false, minimumX: 8.0, maximumX: 320.0, share: self.share, obstacles: [reply])
        XCTAssertEqual(result.status.minX, 213.0)
        XCTAssertEqual(result.share?.minX, 281.0)
    }

    func testShareCollisionOutsideTimestampRowFallsBack() {
        let name = CGRect(x: 205.0, y: 82.0, width: 30.0, height: 8.0)
        let result = sgStickerTimeSideFrames(enabled: true, status: self.status, sticker: self.sticker, incoming: true, isEmoji: false, minimumX: 8.0, maximumX: 320.0, share: self.share, obstacles: [name])
        XCTAssertEqual(result.status, self.status)
        XCTAssertEqual(result.share, self.share)
    }

    func testEmojiAndDefaultRetainNativeFrames() {
        for (enabled, isEmoji) in [(false, false), (true, true)] {
            let result = sgStickerTimeSideFrames(enabled: enabled, status: self.status, sticker: self.sticker, incoming: true, isEmoji: isEmoji, minimumX: 8.0, maximumX: 320.0, share: self.share, obstacles: [])
            XCTAssertEqual(result.status, self.status)
            XCTAssertEqual(result.share, self.share)
        }
    }
}
