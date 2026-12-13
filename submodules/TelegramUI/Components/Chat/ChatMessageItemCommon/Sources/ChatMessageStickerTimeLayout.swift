import Foundation
import SGSimpleSettings

public func sgStickerTimeHidesTimestamp() -> Bool {
    return SGExteraSettings.stickerTimeMode == .hidden
}

public func sgStickerTimeUsesLegacyHidden() -> Bool {
    return SGExteraSettings.stickerTimeMode == .swiftgram && !SGSimpleSettings.shared.stickerTimestamp
}

/// Adapted from exteraGram StickerTime: try beside the sticker, reserve the
/// actual share button and overlapping author/reply rows, otherwise keep native.
public func sgStickerTimeFrames(status: CGRect, sticker: CGRect, incoming: Bool, isEmoji: Bool, minimumX: CGFloat, maximumX: CGFloat, share: CGRect?, obstacles: [CGRect]) -> (status: CGRect, share: CGRect?) {
    return sgStickerTimeSideFrames(enabled: SGExteraSettings.stickerTimeMode == .side, status: status, sticker: sticker, incoming: incoming, isEmoji: isEmoji, minimumX: minimumX, maximumX: maximumX, share: share, obstacles: obstacles)
}

public func sgStickerTimeSideFrames(enabled: Bool, status: CGRect, sticker: CGRect, incoming: Bool, isEmoji: Bool, minimumX: CGFloat, maximumX: CGFloat, share: CGRect?, obstacles: [CGRect]) -> (status: CGRect, share: CGRect?) {
    guard enabled, !isEmoji, sticker.width > 0.0, status.width > 0.0 else { return (status, share) }
    let gap: CGFloat = 8.0
    var result = status
    result.origin.x = incoming ? sticker.maxX + gap : sticker.minX - gap - status.width
    for obstacle in obstacles where obstacle.minY < result.maxY && obstacle.maxY > result.minY {
        result.origin.x = incoming ? max(result.minX, obstacle.maxX + gap) : min(result.minX, obstacle.minX - gap - result.width)
    }
    var shareResult = share
    if var frame = share {
        frame.origin.x = incoming ? result.maxX + gap : result.minX - gap - frame.width
        if obstacles.contains(where: { $0.intersects(frame) }) { return (status, share) }
        shareResult = frame
    }
    guard result.minX >= minimumX, result.maxX <= maximumX else { return (status, share) }
    if let frame = shareResult, frame.minX < minimumX || frame.maxX > maximumX { return (status, share) }
    return (result, shareResult)
}
