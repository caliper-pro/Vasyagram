import XCTest
import Postbox
import QuartzCore
import SwiftSignalKit
import TelegramAudio
import UniversalMediaPlayer

// A `.custom` source hears the player's seeks and playback position, which `.externalParts` never reports.
final class ChunkMediaPlayerV2CustomSourceTests: XCTestCase {
    private static let initializeTempBox: Void = {
        TempBox.initializeShared(basePath: NSTemporaryDirectory() + "ChunkMediaPlayerV2CustomSourceTests-TempBox", processType: "tests", launchSpecificId: Int64(Date().timeIntervalSince1970 * 1000))
    }()
    
    private final class RecordingSource: ChunkMediaPlayerSourceImpl {
        let partsState: Signal<ChunkMediaPlayerPartsState, NoError>
        private(set) var seeks: [(id: Int, position: Double)] = []
        private(set) var playbackStates: [(seekTimestamp: Double, position: Double, isPlaying: Bool)] = []
        
        init(partsState: Signal<ChunkMediaPlayerPartsState, NoError>) {
            self.partsState = partsState
        }
        
        func seek(id: Int, position: Double) {
            self.seeks.append((id, position))
        }
        
        func updatePlaybackState(seekTimestamp: Double, position: Double, isPlaying: Bool) {
            self.playbackStates.append((seekTimestamp, position, isPlaying))
        }
    }
    
    private func spin(for interval: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(interval))
    }
    
    private func spin(timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
    
    func testCustomSourceReceivesSeekAndPlaybackState() throws {
        let _ = ChunkMediaPlayerV2CustomSourceTests.initializeTempBox
        // The player takes its video layer from the node, which creates it asynchronously.
        let playerNode = MediaPlayerNode()
        self.spin(timeout: 2.0, until: { playerNode.videoLayer != nil })
        let _ = try XCTUnwrap(playerNode.videoLayer)
        
        let part = ChunkMediaPlayerPart(
            startTime: 0.0,
            endTime: 10.0,
            content: ChunkMediaPlayerPart.TempFile(file: TempBox.shared.tempFile(fileName: "part.mp4")),
            codecName: nil,
            offsetTime: 0.0
        )
        let source = RecordingSource(partsState: .single(ChunkMediaPlayerPartsState(duration: 10.0, content: .parts([part]))))
        let player = ChunkMediaPlayerV2(
            params: ChunkMediaPlayerV2.MediaDataReaderParams(useV2Reader: true),
            audioSessionManager: ManagedAudioSessionImpl(),
            source: .custom(source),
            video: true,
            enableSound: false,
            playerNode: playerNode
        )
        
        player.seek(timestamp: 3.0, play: false)
        self.spin(for: 0.5)
        
        XCTAssertTrue(source.seeks.contains(where: { abs($0.position - 3.0) < 0.001 }), "seeks: \(source.seeks)")
        XCTAssertTrue(source.playbackStates.contains(where: { abs($0.position - 3.0) < 0.05 }), "states: \(source.playbackStates.suffix(3))")
        withExtendedLifetime(player) {
        }
    }

    func testRapidSourceChangesKeepThePendingSeekAndPausedPlaybackSettings() throws {
        let _ = Self.initializeTempBox
        let node = MediaPlayerNode()
        self.spin(timeout: 2.0, until: { node.videoLayer != nil })
        let _ = try XCTUnwrap(node.videoLayer)
        let first = RecordingSource(partsState: .single(.init(duration: 30, content: .parts([]))))
        let stale = Promise<ChunkMediaPlayerPartsState>()
        let second = RecordingSource(partsState: stale.get())
        let third = RecordingSource(partsState: .single(.init(duration: 31, content: .parts([]))))
        let player = ChunkMediaPlayerV2(
            params: .init(useV2Reader: true), audioSessionManager: ManagedAudioSessionImpl(),
            source: .custom(first), video: true, enableSound: true, baseRate: 1.75, playerNode: node
        )
        var latest: MediaPlayerStatus?
        let status = player.status.start(next: { latest = $0 })
        defer { status.dispose() }

        player.seek(timestamp: 12.375, play: false)
        XCTAssertEqual(player.replaceSource(.custom(second)), 12.375, accuracy: 0.001)
        XCTAssertEqual(player.replaceSource(.custom(third)), 12.375, accuracy: 0.001)
        let secondSeek = try XCTUnwrap(second.seeks.last)
        let thirdSeek = try XCTUnwrap(third.seeks.last)
        XCTAssertGreaterThan(thirdSeek.id, secondSeek.id)
        XCTAssertEqual(thirdSeek.position, 12.375, accuracy: 0.001)
        self.spin(timeout: 2, until: { latest?.seekId == thirdSeek.id && latest?.duration == 31 })
        stale.set(.single(.init(duration: 1, content: .parts([]))))
        let result = try XCTUnwrap(latest)
        XCTAssertEqual(result.duration, 31)
        XCTAssertEqual(result.timestamp, 12.375, accuracy: 0.001)
        XCTAssertEqual(result.baseRate, 1.75)
        XCTAssertTrue(result.soundEnabled)
        XCTAssertEqual(third.playbackStates.last?.isPlaying, false)

        player.play()
        player.replaceSource(.custom(first))
        self.spin(timeout: 2, until: { latest?.duration == 30 && latest?.seekId == first.seeks.last?.id })
        XCTAssertEqual(first.playbackStates.last?.isPlaying, true)
        XCTAssertEqual(try XCTUnwrap(first.seeks.last).position, 12.375, accuracy: 0.001)
        withExtendedLifetime(player) {}
    }

    // An HLS open inside a part: the source asks the clock not to start before the next part can land in time.
    func testTheClockWaitsForStartNotBeforeAfterASeek() throws {
        let _ = ChunkMediaPlayerV2CustomSourceTests.initializeTempBox
        let playerNode = MediaPlayerNode()
        self.spin(timeout: 2.0, until: { playerNode.videoLayer != nil })
        let _ = try XCTUnwrap(playerNode.videoLayer)
        
        let part = ChunkMediaPlayerPart(
            startTime: 0.0,
            endTime: 10.0,
            content: ChunkMediaPlayerPart.TempFile(file: TempBox.shared.tempFile(fileName: "part.mp4")),
            codecName: nil,
            offsetTime: 0.0
        )
        let startNotBefore = CACurrentMediaTime() + 1.0
        // The part is the first half of the video: a run that reaches the end is never held.
        let source = RecordingSource(partsState: .single(ChunkMediaPlayerPartsState(duration: 20.0, content: .parts([part]), startNotBefore: startNotBefore)))
        let player = ChunkMediaPlayerV2(
            params: ChunkMediaPlayerV2.MediaDataReaderParams(useV2Reader: true),
            audioSessionManager: ManagedAudioSessionImpl(),
            source: .custom(source),
            video: true,
            enableSound: false,
            playerNode: playerNode
        )
        
        player.seek(timestamp: 3.0, play: true)
        self.spin(for: 0.6)
        let held = source.playbackStates.last?.position ?? -1.0
        XCTAssertEqual(held, 3.0, accuracy: 0.01, "the clock moved before startNotBefore")
        
        self.spin(timeout: 2.0, until: { (source.playbackStates.last?.position ?? 0.0) > 3.2 })
        XCTAssertGreaterThan(source.playbackStates.last?.position ?? 0.0, 3.2, "the clock never started")
        XCTAssertGreaterThanOrEqual(CACurrentMediaTime(), startNotBefore)
        withExtendedLifetime(player) {
        }
    }
}
