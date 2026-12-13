/// One bounded range ahead of the demuxer. A backward seek can overlap the previous range
/// while still needing bytes before it. MediaBox reuses the cached part of the new range.
struct DirectVideoReadWindow {
    let probe: Range<Int64>
    let fetch: Range<Int64>

    init?(offset: Int64, size: Int64) {
        guard offset >= 0, offset < size else { return nil }
        self.probe = offset ..< (offset + min(size - offset, 512 * 1024))
        self.fetch = offset ..< (offset + min(size - offset, 2 * 1024 * 1024))
    }

    func isCovered(by current: Range<Int64>?) -> Bool {
        guard let current else { return false }
        return current.lowerBound <= self.probe.lowerBound && current.upperBound >= self.probe.upperBound
    }
}
