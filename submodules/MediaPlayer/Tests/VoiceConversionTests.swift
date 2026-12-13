import AVFoundation
import ConvertOpusToAAC
import SwiftSignalKit
import XCTest

final class VoiceConversionTests: XCTestCase {
    // ffmpeg -f lavfi -i sine=frequency=440:sample_rate=48000:duration=1 -ac 1 -c:a libopus
    //     -b:a 16k -application voip -fflags +bitexact -flags:a +bitexact voice.ogg
    func testOpusReopensAsNonSilentMonoAAC() throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "voice", ofType: "ogg"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let released = self.expectation(description: "Temporary file released after playback")
        let completed = self.expectation(description: "Converted Opus")
        let request = convertOpusToAAC(sourcePath: source, allocateTempFile: {
            AACOutputFile(path: url.path) {
                try? FileManager.default.removeItem(at: url)
                released.fulfill()
            }
        }).start(next: { file in
            defer { completed.fulfill() }
            do {
                let retained = try XCTUnwrap(file)
                let audio = try AVAudioFile(forReading: URL(fileURLWithPath: retained.path))
                XCTAssertEqual(audio.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
                XCTAssertEqual(audio.processingFormat.channelCount, 1)
                XCTAssertEqual(audio.processingFormat.sampleRate, 48000)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 54000))
                try audio.read(into: buffer)
                XCTAssertTrue((45000 ... 51000).contains(Int(buffer.frameLength)))
                let samples = try XCTUnwrap(buffer.floatChannelData)[0]
                XCTAssertTrue((0 ..< Int(buffer.frameLength)).contains { abs(samples[$0]) > 0.01 })
            } catch {
                XCTFail("Could not read converted audio: \(error)")
            }
        })
        defer { request.dispose() }
        self.wait(for: [completed, released], timeout: 10, enforceOrder: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFileWithoutAudioDoesNotAllocateOutput() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fragment", withExtension: "mp4"))
        var bytes = try Data(contentsOf: url)
        for type in ["trak", "trex", "traf", "tfra"] {
            let range = try XCTUnwrap(bytes.range(of: Data(type.utf8), options: .backwards))
            bytes.replaceSubrange(range, with: "free".utf8)
        }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try bytes.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let rejected = self.expectation(description: "Missing track rejected")
        let request = convertOpusToAAC(sourcePath: input.path, allocateTempFile: {
            XCTFail("Allocated an output for a silent video")
            let unused = input.appendingPathExtension("m4a")
            return AACOutputFile(path: unused.path) { try? FileManager.default.removeItem(at: unused) }
        }).start(next: { file in
            XCTAssertNil(file)
            rejected.fulfill()
        })
        defer { request.dispose() }
        self.wait(for: [rejected], timeout: 5)
    }
}
