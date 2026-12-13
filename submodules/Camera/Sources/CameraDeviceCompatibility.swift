import Foundation
import AVFoundation

/// Check the actual front/rear device set before selecting an optional rear lens.
/// A device being present alone does not imply that it can participate in MultiCam.
@available(iOS 13.0, *)
public func cameraCanPairWithFront(_ rearDevice: AVCaptureDevice) -> Bool {
    guard AVCaptureMultiCamSession.isMultiCamSupported else { return false }
    let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTrueDepthCamera],
        mediaType: .video,
        position: .unspecified
    )
    let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        ?? discovery.devices.first(where: { $0.position == .front })
    guard let front else { return false }
    return discovery.supportedMultiCamDeviceSets.contains(where: { devices in
        devices.contains(where: { $0.uniqueID == rearDevice.uniqueID })
            && devices.contains(where: { $0.uniqueID == front.uniqueID })
    })
}
