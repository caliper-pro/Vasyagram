import AVFoundation
import ImageIO

/// Hardware factors are absolute. The controls display them relative to this lens's starting zoom.
public struct RoundVideoZoom: Equatable {
    public let position: AVCaptureDevice.Position
    public let minimum: CGFloat
    public let maximum: CGFloat
    public let neutral: CGFloat
    public let current: CGFloat

    public init(position: AVCaptureDevice.Position, minimum: CGFloat, maximum: CGFloat, neutral: CGFloat, current: CGFloat) {
        self.position = position
        self.minimum = max(1.0, minimum)
        self.maximum = max(self.minimum, maximum)
        self.neutral = min(self.maximum, max(self.minimum, neutral))
        self.current = min(self.maximum, max(self.minimum, current))
    }

    public var canZoom: Bool { self.maximum > self.minimum }
    public var scale: CGFloat { self.current / self.neutral }

    // Equal travel for every doubling, including on virtual devices where the wide camera starts above 1.
    public var progress: CGFloat {
        guard self.canZoom else { return 0.0 }
        return log(self.current / self.minimum) / log(self.maximum / self.minimum)
    }

    public func scale(at progress: CGFloat) -> CGFloat {
        return self.minimum * pow(self.maximum / self.minimum, min(1.0, max(0.0, progress))) / self.neutral
    }
}

/// Apply the reflection in display space, after rotating the sensor image upright.
public struct RoundVideoOrientation {
    public let quarterTurns: Int
    public let mirrored: Bool

    public init(_ orientation: AVCaptureVideoOrientation, front: Bool, mirrorFrontCamera: Bool) {
        self.mirrored = front && mirrorFrontCamera
        switch orientation {
        case .portrait: self.quarterTurns = 1
        case .landscapeLeft: self.quarterTurns = front ? 0 : 2
        case .landscapeRight: self.quarterTurns = front ? 2 : 0
        case .portraitUpsideDown: self.quarterTurns = 3
        @unknown default: self.quarterTurns = 1
        }
    }

    public var imageOrientation: CGImagePropertyOrientation {
        switch self.quarterTurns {
        case 0: return self.mirrored ? .upMirrored : .up
        case 2: return self.mirrored ? .downMirrored : .down
        case 3: return self.mirrored ? .rightMirrored : .left
        default: return self.mirrored ? .leftMirrored : .right
        }
    }
}
