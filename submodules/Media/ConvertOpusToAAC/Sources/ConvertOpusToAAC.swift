import AVFoundation
import SwiftSignalKit
import UniversalMediaPlayer

/// Decode the selected audio track to mono PCM and return only a finalized M4A.
public func convertOpusToAAC(sourcePath: String, allocateTempFile: @escaping () -> AACOutputFile) -> Signal<AACOutputFile?, NoError> {
    return writeAAC(allocateTempFile: allocateTempFile) {
        let source = SoftwareAudioSource(path: sourcePath)
        guard source.hasStream else { return nil }
        return { source.readSampleBuffer() }
    }
}
