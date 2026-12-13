import Foundation

// Manual Foundation smoke test: compile together with SGZalgoFilter.swift on macOS.
// Kept outside the IPA workflow; never runs implicitly during packaging.
@main struct ExteraTextFilterTests {
    static func main() {
        func check(_ text: String, _ expected: String) {
            let actual = SGZalgoFilter.filter(text)
            precondition(actual == expected, "Unexpected filter result")
            precondition(actual.utf16.count == text.utf16.count, "Telegram entity offsets changed")
        }
        check("plain русский العربية", "plain русский العربية")
        check("é e\u{301}", "é e\u{301}")
        check("a\u{301}\u{302}", "a\u{301}\u{302}")
        check("a\u{301}\u{302}\u{303}b", "a\u{2060}\u{2060}\u{2060}b")
        check("\u{202e}link\u{202c}", "\u{2060}link\u{2060}")
        check("🙂a\u{301}\u{302}\u{303} https://example.org", "🙂a\u{2060}\u{2060}\u{2060} https://example.org")
        check("👨‍👩‍👧‍👦 👍🏽 ❤️", "👨‍👩‍👧‍👦 👍🏽 ❤️")
        check("क\u{93c}\u{941}\u{942}\u{943}", "क\u{93c}\u{941}\u{942}\u{943}")
        check("क\u{93c}\u{941}\u{942}\u{943}\u{944}", "क\u{2060}\u{2060}\u{2060}\u{2060}\u{2060}")
        print("PASS: extera text filter, Unicode and UTF-16 entity offsets")
    }
}
