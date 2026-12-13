import AVFoundation
import Foundation
import SwiftSignalKit

/// The encoder and the reader both hold the file. Disposing the reader while the
/// encoder is draining must not remove the directory from under AVAssetWriter.
public final class AACOutputFile {
    public let path: String
    private let releaseFile: () -> Void

    public init(path: String, releaseFile: @escaping () -> Void) {
        self.path = path
        self.releaseFile = releaseFile
    }

    deinit {
        self.releaseFile()
    }
}

func writeAAC(onFinishStarted: (() -> Void)? = nil, allocateTempFile: @escaping () -> AACOutputFile, makeReader: @escaping () -> (() -> CMSampleBuffer?)?) -> Signal<AACOutputFile?, NoError> {
    return Signal { subscriber in
        let job = AACWriter()
        job.queue.async {
            guard !job.cancelled.with({ $0 }) else { return }
            guard let read = makeReader() else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
                return
            }
            guard !job.cancelled.with({ $0 }) else { return }
            job.start(output: allocateTempFile(), read: read, onFinishStarted: onFinishStarted, subscriber: subscriber)
        }
        return ActionDisposable { job.cancel() }
    }
}

private final class AACWriter {
    let queue = Queue(name: "AACWriter")
    let cancelled = Atomic(value: false)
    // All writer operations, including cancellation during backpressure, are serialized.
    private var writer: AVAssetWriter?
    private var finishing = false
    private var hasSamples = false

    func cancel() {
        _ = self.cancelled.swap(true)
        self.queue.justDispatch {
            if !self.finishing { self.stop() }
        }
    }

    private func stop() {
        if let writer = self.writer, writer.status == .writing { writer.cancelWriting() }
        self.writer = nil
    }

    func start(output: AACOutputFile, read: @escaping () -> CMSampleBuffer?, onFinishStarted: (() -> Void)?, subscriber: Subscriber<AACOutputFile?, NoError>) {
        func complete(_ file: AACOutputFile?) {
            subscriber.putNext(file)
            subscriber.putCompletion()
        }
        guard !self.cancelled.with({ $0 }) else { return }
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 48000,
                                       AVEncoderBitRateKey: 32000, AVNumberOfChannelsKey: 1]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        guard !FileManager.default.fileExists(atPath: output.path),
              let writer = try? AVAssetWriter(outputURL: URL(fileURLWithPath: output.path), fileType: .m4a),
              writer.canAdd(input) else { return complete(nil) }
        writer.add(input)
        guard writer.startWriting() else { return complete(nil) }
        self.writer = writer
        writer.startSession(atSourceTime: .zero)
        input.requestMediaDataWhenReady(on: self.queue.queue) { [weak self, weak input] in
            guard let self, let input, let writer = self.writer, !self.finishing else { return }
            while !self.cancelled.with({ $0 }) {
                guard writer.status == .writing else {
                    self.stop()
                    return complete(nil)
                }
                guard input.isReadyForMoreMediaData else { return }
                let sample = read()
                guard !self.cancelled.with({ $0 }) else { return }
                if let sample {
                    guard input.append(sample) else {
                        self.stop()
                        return complete(nil)
                    }
                    self.hasSamples = true
                } else {
                    guard self.hasSamples else {
                        self.stop()
                        return complete(nil)
                    }
                    self.finishing = true
                    input.markAsFinished()
                    writer.finishWriting {
                        self.queue.justDispatch {
                            self.writer = nil
                            guard !self.cancelled.with({ $0 }) else { return }
                            complete(writer.status == .completed ? output : nil)
                        }
                    }
                    onFinishStarted?()
                    return
                }
            }
        }
    }
}
