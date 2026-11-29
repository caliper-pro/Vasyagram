import Foundation

// Adapted from exteraGram ZalgoFilter.java, b4d852f48f2734a0bee1a74a0939be621612262a.
// Copyright @exteraGram, 2022-2026. GPL-3.0-or-later with upstream additional terms.
// See mod-tools/extera-assets for the preserved license and attribution.
public enum SGZalgoFilter {
    /// Preserve UTF-16 offsets used by Telegram entities and attributed strings.
    /// Only rendering calls this; received/stored messages and outgoing input remain unchanged.
    public static func filter(_ text: String) -> String {
        var ranges: [Range<Int>] = []
        var start: Int?
        var count = 0
        var limit = 4
        var offset = 0
        func finishSequence() {
            if let start, count > limit { ranges.append(start ..< offset) }
            start = nil
            count = 0
            limit = 4
        }
        for scalar in text.unicodeScalars {
            let code = scalar.value
            let width = code > 0xffff ? 2 : 1
            let category = scalar.properties.generalCategory
            let isMark = code >= 0x0300 && (category == .nonspacingMark || category == .enclosingMark)
            if isMark {
                if start == nil { start = offset }
                let isZalgo = (0x0300 ... 0x036f).contains(code)
                    || (0x1ab0 ... 0x1aff).contains(code)
                    || (0x1dc0 ... 0x1dff).contains(code)
                    || (0x20d0 ... 0x20ff).contains(code)
                    || (0xfe20 ... 0xfe2f).contains(code)
                limit = min(limit, isZalgo ? 2 : 4)
                count += 1
            } else {
                finishSequence()
                if code == 0x061c || code == 0x200e || code == 0x200f
                    || (0x202a ... 0x202e).contains(code) || (0x2066 ... 0x2069).contains(code) {
                    ranges.append(offset ..< offset + width)
                }
            }
            offset += width
        }
        finishSequence()
        guard !ranges.isEmpty else { return text }
        var units = Array(text.utf16)
        for range in ranges {
            for index in range { units[index] = 0x2060 }
        }
        return String(decoding: units, as: UTF16.self)
    }
}
