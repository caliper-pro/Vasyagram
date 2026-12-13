import XCTest
import CoreMedia
import SwiftSignalKit
@testable import UniversalMediaPlayer

// A part's video reader opened for a seek target inside the part. Fixtures/fragment.mp4 is one fMP4 fragment like an
// HLS part, generated with the ffmpeg CLI (testsrc2 64x64 at 25 fps, x264 High with 3 B-frames, a keyframe every
// second at 0.08, 1.08 and 2.08 s, a 440 Hz AAC tone): 75 frames, 30 of them non-reference. Made with
//   ffmpeg -f lavfi -i testsrc2=size=64x64:rate=25 -f lavfi -i sine=frequency=440:sample_rate=48000 -t 3 \
//     -c:v libx264 -profile:v high -bf 3 -g 25 -keyint_min 25 -sc_threshold 0 -pix_fmt yuv420p -c:a aac -b:a 32k \
//     -movflags +empty_moov+default_base_moof -frag_duration 100000000 fragment.mp4
final class FFMpegFileReaderStartTests: XCTestCase {
    private func videoFrameTimes(_ name: String = "fragment", startAt: Double?) throws -> [Double] {
        let path = try XCTUnwrap(Bundle(for: FFMpegFileReaderStartTests.self).path(forResource: name, ofType: "mp4"))
        let reader = try XCTUnwrap(FFMpegFileReader(
            source: .file(path),
            useHardwareAcceleration: false,
            selectedStream: .mediaType(.video),
            seek: startAt.map { .direct(position: $0) },
            maxReadablePts: nil,
            ignoreEditList: false,
            skipNonReferenceFramesBefore: startAt
        ))
        var times: [Double] = []
        while case let .frame(frame) = reader.readFrame() {
            times.append(CMSampleBufferGetPresentationTimeStamp(frame.sampleBuffer).seconds)
        }
        return times.sorted()
    }

    func testAReaderStartsAtTheKeyframeBeforeItsTarget() throws {
        let all = try self.videoFrameTimes(startAt: nil)
        XCTAssertEqual(all.count, 75)
        let times = try self.videoFrameTimes(startAt: 1.5)

        XCTAssertGreaterThanOrEqual(times.first ?? 0.0, 1.08 - 0.001)
        XCTAssertEqual(times.filter { $0 >= 1.5 - 0.001 }, all.filter { $0 >= 1.5 - 0.001 })
    }

    func testSilentVideoReportsPlayableDataBeforeEndOfLookahead() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fragment", withExtension: "mp4"))
        var bytes = try Data(contentsOf: url)
        // The second track is AAC. Mark its boxes as padding to keep all video offsets intact.
        for type in ["trak", "trex", "traf", "tfra"] {
            let range = try XCTUnwrap(bytes.range(of: Data(type.utf8), options: .backwards))
            bytes.replaceSubrange(range, with: "free".utf8)
        }
        self.checkLookahead(movie: bytes, hasAudio: false, preview: false)
    }

    func testLookaheadWaitsForBothTracksAndPreviewStopsEarly() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fragment", withExtension: "mp4"))
        let movie = try Data(contentsOf: url)
        self.checkLookahead(movie: movie, hasAudio: true, preview: false)
        self.checkLookahead(movie: movie, hasAudio: true, preview: true)
    }

    private func checkLookahead(movie: Data, hasAudio: Bool, preview: Bool) {
        let end = self.expectation(description: preview ? "preview has a packet from each track" : "demux reached EOF")
        var reportedPlayableVideo = false
        let lookahead = FFMpegLookahead(
            seekToTimestamp: 0.0, lookaheadDuration: preview ? 0.0 : 10.0,
            updateState: { state in
                XCTAssertEqual(state.audio != nil, hasAudio)
                XCTAssertNotNil(state.video)
                XCTAssertNotNil(state.maxReadablePts)
                if preview {
                    XCTAssertFalse(state.isEnded)
                    // The muxer can deliver over a second of video before the first AAC packet.
                    // The last track to start must still be at its opening packet.
                    let video = state.video?.readableToTime.seconds ?? .infinity
                    let audio = state.audio?.readableToTime.seconds ?? .infinity
                    XCTAssertGreaterThanOrEqual(min(video, audio), 0.0)
                    XCTAssertLessThan(min(video, audio), 0.1)
                    end.fulfill()
                } else if state.isEnded {
                    XCTAssertTrue(reportedPlayableVideo, "playback waited for the whole input")
                    end.fulfill()
                } else if let video = state.video, min(video.readableToTime.seconds, state.audio?.readableToTime.seconds ?? .infinity) >= 1.0 {
                    reportedPlayableVideo = true
                }
            },
            onOpenFailed: { XCTFail("Could not read MP4 fixture"); end.fulfill() },
            fetchInRange: { _ in XCTFail("Already cached"); return EmptyDisposable },
            getDataInRange: { range, completion in
                completion(movie.subdata(in: Int(range.lowerBound) ..< Int(range.upperBound)))
                return EmptyDisposable
            },
            isDataCachedInRange: { _ in true }, size: Int64(movie.count)
        )
        lookahead.updateCurrentTimestamp(timestamp: 0.0)
        withExtendedLifetime(lookahead) { self.wait(for: [end], timeout: 5.0) }
    }

    func testDroppingLookaheadCancelsBlockedReadAndRangeFetch() {
        let started = self.expectation(description: "waiting on uncached data")
        let readDisposed = self.expectation(description: "read cancelled")
        let fetchDisposed = self.expectation(description: "range fetch cancelled")
        var lookahead: FFMpegLookahead? = FFMpegLookahead(
            seekToTimestamp: 0.0, lookaheadDuration: 10.0,
            updateState: { _ in XCTFail("No packet was supplied") },
            fetchInRange: { _ in ActionDisposable { fetchDisposed.fulfill() } },
            getDataInRange: { _, _ in
                started.fulfill()
                return ActionDisposable { readDisposed.fulfill() }
            },
            isDataCachedInRange: { _ in false }, size: 1024 * 1024
        )
        lookahead?.updateCurrentTimestamp(timestamp: 0.0)
        withExtendedLifetime(lookahead) { self.wait(for: [started], timeout: 5.0) }
        lookahead = nil
        self.wait(for: [readDisposed, fetchDisposed], timeout: 5.0)
    }

    // Decode order ends at PTS 38400, after the reference frame at 38912. The lookahead can
    // discover EOF without changing the last packet it has already advertised.
    func testEndFlagAloneReleasesTheLastBFrames() throws {
        let path = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "fragment", ofType: "mp4"))
        let reader = try XCTUnwrap(FFMpegFileReader(
            source: .file(path), useHardwareAcceleration: false, selectedStream: .mediaType(.video),
            seek: nil, maxReadablePts: (streamIndex: 0, pts: 38400, isEnded: false)
        ))
        reader.reportVideoErrors = true
        var times: [Double] = []
        func drain() -> FFMpegFileReader.ReadFrameResult {
            while true {
                let result = reader.readFrame()
                guard case let .frame(frame) = result else { return result }
                times.append(CMSampleBufferGetPresentationTimeStamp(frame.sampleBuffer).seconds)
            }
        }
        guard case .waitingForMoreData = drain() else { return XCTFail("Expected the last packet boundary") }
        XCTAssertGreaterThan(times.count, 0)
        XCTAssertLessThan(times.count, 75)
        reader.updateMaxReadablePts(pts: (streamIndex: 0, pts: 38400, isEnded: true))
        guard case .endOfStream = drain() else { return XCTFail("The decoder did not finish cleanly") }
        XCTAssertEqual(times.count, 75)
        XCTAssertEqual(times.sorted(), try self.videoFrameTimes(startAt: nil))
    }

    // Frames before the target are only decoded to be hidden, and a non-reference one feeds no later frame.
    func testNonReferenceFramesBeforeTheTargetAreNotDecoded() throws {
        let all = try self.videoFrameTimes(startAt: nil)
        let times = try self.videoFrameTimes(startAt: 1.5)
        let hiddenWithoutSkipping = all.filter { $0 >= 1.08 - 0.001 && $0 < 1.5 - 0.001 }
        let hidden = times.filter { $0 < 1.5 - 0.001 }

        XCTAssertLessThan(hidden.count, hiddenWithoutSkipping.count)
        XCTAssertEqual(times.filter { $0 >= 1.5 - 0.001 }, all.filter { $0 >= 1.5 - 0.001 })
    }

    // The seek searches decode times, so a target in the decoder delay before a keyframe (at or after its decode time,
    // before its presentation time) lands on that keyframe, after frames of the previous group that present at or
    // after the target. Fixtures/fragment-videoedit.mp4 (see HLSFragmentTimingParityTests) carries an edit list on its
    // video track, as Telegram's segments do.
    func testNoFrameAtOrAfterTheTargetIsLostWhereverTheTargetFalls() throws {
        for name in ["fragment", "fragment-videoedit"] {
            let all = try self.videoFrameTimes(name, startAt: nil)
            let last = try XCTUnwrap(all.last)
            for step in 1 ..< Int(last * 50.0) {
                let target = Double(step) / 50.0
                let times = try self.videoFrameTimes(name, startAt: target)
                XCTAssertEqual(times.filter { $0 >= target - 1e-6 }, all.filter { $0 >= target - 1e-6 }, "\(name) at \(target)")
            }
        }
    }
}
