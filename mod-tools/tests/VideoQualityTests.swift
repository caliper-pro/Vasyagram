@main struct VideoQualityTests {
    typealias Quality = UniversalVideoContentVideoQuality

    static func main() {
        testGalleryChoice()
        testReadWindows()
    }

    private static func testGalleryChoice() {
        var selection = GalleryVideoQualitySelection()
        func choice(central: Bool = true, owns: Bool = true, prefer: Bool = true, eligible: Bool = true, levels: [Int] = [1080, 720]) -> Quality? {
            selection.resolved(isCentral: central, ownsPlayer: owns, preferOriginal: prefer, canPlayOriginal: eligible, levels: levels)
        }

        precondition(choice(central: false) == nil && choice(owns: false) == nil)
        precondition(choice(levels: []) == nil && choice(levels: [1080]) == .original)
        precondition(choice(prefer: false) == .auto && choice(eligible: false) == .auto)
        precondition(choice() == .original)

        // Reattaching to an inline player in Auto is a new observation period, not a failed open.
        selection.playbackChanged(from: nil, to: .auto)
        precondition(choice() == .original)
        selection.playbackChanged(from: .original, to: .auto)
        precondition(choice() == .auto)
        selection.playbackChanged(from: nil, to: .auto)
        precondition(choice() == .auto)

        selection.manual = .original
        precondition(choice(prefer: false) == .original && choice(eligible: false) == .auto)
        selection.playbackChanged(from: .original, to: .auto)
        precondition(choice() == .auto)
        selection.manual = .quality(1080)
        selection.playbackChanged(from: .original, to: .auto)
        precondition(choice() == .quality(1080) && choice(levels: [720]) == .auto)
        precondition(choice(owns: false) == nil && choice(central: false) == nil)
        selection.manual = .auto
        selection.playbackChanged(from: nil, to: .auto)
        precondition(choice() == .auto)
        selection = GalleryVideoQualitySelection()
        precondition(choice() == .original)
    }

    private static func testReadWindows() {
        let mib: Int64 = 1024 * 1024
        let size = 8 * mib
        let first = DirectVideoReadWindow(offset: mib, size: size)!
        precondition(first.fetch == mib ..< (3 * mib))
        precondition(first.probe == mib ..< (mib + mib / 2))
        precondition(!first.isCovered(by: nil))
        precondition(DirectVideoReadWindow(offset: 2 * mib, size: size)!.isCovered(by: first.fetch))
        let backwards = DirectVideoReadWindow(offset: mib - 1, size: size)!
        precondition(!backwards.isCovered(by: first.fetch) && backwards.fetch.lowerBound == mib - 1)
        let forwards = DirectVideoReadWindow(offset: 3 * mib - 1, size: size)!
        precondition(!forwards.isCovered(by: first.fetch))
        let last = DirectVideoReadWindow(offset: size - 1, size: size)!
        precondition(last.probe == (size - 1) ..< size && last.fetch == last.probe)
        precondition(DirectVideoReadWindow(offset: -1, size: size) == nil)
        precondition(DirectVideoReadWindow(offset: size, size: size) == nil)
        precondition(DirectVideoReadWindow(offset: 0, size: 0) == nil)
        precondition(DirectVideoReadWindow(offset: Int64.max - 8, size: .max)!.fetch.upperBound == .max)
    }
}
