/// The base document is a distinct source even when it and a rendition have the same dimensions.
public enum UniversalVideoContentVideoQuality: Equatable {
    case auto
    case original
    case quality(Int)
}

/// Per-item gallery choice. An explicit Auto also survives a handoff to the inline player and back.
public struct GalleryVideoQualitySelection {
    public var manual: UniversalVideoContentVideoQuality?

    public init() {}

    /// Only compare reports from one uninterrupted period of ownership. The inline player also
    /// resets the source to Auto on handoff, but that must not change the gallery's choice.
    public mutating func playbackChanged(from previous: UniversalVideoContentVideoQuality?, to current: UniversalVideoContentVideoQuality) {
        if previous == .original, current == .auto, self.manual == nil || self.manual == .original {
            self.manual = .auto
        }
    }

    public func resolved(isCentral: Bool, ownsPlayer: Bool, preferOriginal: Bool, canPlayOriginal: Bool, levels: [Int]) -> UniversalVideoContentVideoQuality? {
        guard ownsPlayer, isCentral, !levels.isEmpty else { return nil }
        switch self.manual ?? (preferOriginal ? .original : .auto) {
        case .auto:
            return .auto
        case .original:
            return canPlayOriginal ? .original : .auto
        case let .quality(level):
            return levels.contains(level) ? .quality(level) : .auto
        }
    }
}
