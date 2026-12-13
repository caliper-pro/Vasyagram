import AVFoundation
import SwiftSignalKit

public extension Camera.Configuration {
    /// A single-camera session recreates its connections on every flip. MultiCam has two fixed previews.
    func configureRoundVideoMirroring(preview: AVCaptureConnection?, output: AVCaptureConnection?, position: Camera.Position) {
        guard self.isRoundVideo else { return }
        if let preview, preview.isVideoMirroringSupported {
            preview.automaticallyAdjustsVideoMirroring = false
            preview.isVideoMirrored = position == .front && self.mirrorFrontCamera
        }
        // Both frame processors apply the reflection themselves, before blending sources.
        if let output, output.isVideoMirroringSupported {
            output.automaticallyAdjustsVideoMirroring = false
            output.isVideoMirrored = false
        }
    }
}

public extension AVCaptureDevice {
    /// On virtual rear cameras the physical wide lens may begin at the second switch-over factor.
    var neutralZoomFactor: CGFloat {
        let value: CGFloat
        if let wide = self.constituentDevices.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }),
           wide > 0, wide <= self.virtualDeviceSwitchOverVideoZoomFactors.count {
            value = CGFloat(self.virtualDeviceSwitchOverVideoZoomFactors[wide - 1].doubleValue)
        } else {
            value = 1.0
        }
        return max(self.minAvailableVideoZoomFactor, min(self.maxAvailableVideoZoomFactor, value))
    }
}

public extension RoundVideoZoom {
    static func observe(device: AVCaptureDevice?) -> Signal<RoundVideoZoom?, NoError> {
        guard let device else { return .single(nil) }
        return Signal { subscriber in
            // Observe the device, so a hardware ramp and a pinch move the same thumb as a drag.
            let update: (AVCaptureDevice, NSKeyValueObservedChange<CGFloat>) -> Void = { device, _ in
                subscriber.putNext(RoundVideoZoom(position: device.position, minimum: device.minAvailableVideoZoomFactor,
                    maximum: device.maxAvailableVideoZoomFactor, neutral: device.neutralZoomFactor, current: device.videoZoomFactor))
            }
            let observations = [
                device.observe(\.videoZoomFactor, options: [.initial, .new], changeHandler: update),
                device.observe(\.minAvailableVideoZoomFactor, options: [.new], changeHandler: update),
                device.observe(\.maxAvailableVideoZoomFactor, options: [.new], changeHandler: update)
            ]
            return ActionDisposable {
                for observation in observations { observation.invalidate() }
            }
        }
        |> distinctUntilChanged
    }
}
