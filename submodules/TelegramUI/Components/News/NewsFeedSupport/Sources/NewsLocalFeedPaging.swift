import Foundation

/// A short window can rest at both edges. Only a drag toward older posts or its momentum
/// may page it. A pull-to-refresh spring also moves up when it returns to rest.
public struct NewsLocalFeedPaging {
    private var tracking = false
    private var towardOlder = false
    private var requestedAtBottom = false

    public init() {}

    public mutating func beginDrag() {
        self.tracking = true
        self.towardOlder = false
        self.requestedAtBottom = false
    }

    public mutating func cancel() {
        self.tracking = false
    }

    /// Called after CoreList has recomputed its edges for this scroll delta.
    public mutating func shouldLoadOlder(delta: CGFloat, dragging: Bool, decelerating: Bool, pulled: Bool, atBottom: Bool) -> Bool {
        guard self.tracking else { return false }
        if !atBottom { self.requestedAtBottom = false }
        if dragging, delta != 0.0 {
            self.towardOlder = delta > 0.0 && !pulled
        }
        guard (dragging || decelerating), self.towardOlder, delta > 0.0, !pulled,
              atBottom, !self.requestedAtBottom else { return false }
        self.requestedAtBottom = true
        return true
    }
}
