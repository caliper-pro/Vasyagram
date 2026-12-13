import Foundation

@main struct PortablePluginTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: Bool, _ label: String) { precondition(condition, label); checks += 1; print("PASS: \(label)") }
        func rejects(_ label: String, _ body: () throws -> Void) { do { try body(); preconditionFailure(label) } catch { checks += 1; print("PASS: \(label)") } }
        for plugin in SGPluginStore.builtins {
            let decoded = try SGPluginStore.decode(JSONEncoder().encode(plugin)); check(decoded == plugin, "manifest round trip: \(plugin.id)")
        }
        check(try SGPluginStore.builtins[0].transform("https://example.org/a?utm_source=x&id=3#part") == "https://example.org/a?id=3#part", "tracking cleanup preserves real query and fragment")
        check(try SGPluginStore.builtins[0].transform("https://example.org/?id=3") == "https://example.org/?id=3", "untracked link unchanged")
        check(try SGPluginStore.builtins[1].transform("  e\u{301} \n") == "é", "Unicode normalization and trim")
        check(try SGPluginStore.builtins[2].transform("a\u{301}\u{302}\u{303}\u{304}").unicodeScalars.count == 3, "Zalgo bounded")
        var plugin = SGPortablePlugin(id: "test.suffix", name: "Suffix", author: "Tests", description: "Test", hook: .outgoingPlainText, rules: [.init(.suffix, value: "!")])
        let suite = "SGPluginTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SGPluginStore(defaults: defaults)
        try store.install(plugin)
        check(store.outgoingPlainText("hello") == "hello", "installation defaults disabled")
        store.setEnabled(plugin.id, true)
        check(store.outgoingPlainText("hello") == "hello!", "enabled outgoing hook runs")
        check(SGPluginStore(defaults: defaults).outgoingPlainText("hello") == "hello!", "state survives new store")
        store.safeMode = true
        check(store.outgoingPlainText("hello") == "hello", "safe mode stops automatic rules")
        check(store.isEnabled(plugin.id), "safe mode preserves user's enabled plugin choices")
        check(SGPluginStore(defaults: defaults).safeMode, "safe mode survives new store")
        store.safeMode = false
        check(store.outgoingPlainText("hello") == "hello!", "leaving safe mode restores enabled rules")
        store.compactView = true
        check(SGPluginStore(defaults: defaults).compactView, "compact display preference persists")
        let second = SGPortablePlugin(id: "test.pinned", name: "Pinned", author: "Tests", description: "Pinned order")
        try store.install(second)
        store.setPinned(second.id, true)
        check(store.plugins.first?.id == second.id, "pinned plugin moves ahead of unpinned plugins")
        check(SGPluginStore(defaults: defaults).isPinned(second.id), "pin survives new store")
        check(!store.isEnabled(second.id), "pinning does not enable a plugin")
        store.remove(second.id)
        check(!store.isPinned(second.id), "removal clears pin")
        try store.install(plugin)
        check(store.outgoingPlainText("hello") == "hello", "update revokes execution permission")
        store.setEnabled(plugin.id, true); store.remove(plugin.id)
        check(store.outgoingPlainText("hello") == "hello", "removal removes active hook")
        plugin.schemaVersion = 999; rejects("unknown SDK rejected") { try plugin.validate() }; plugin.schemaVersion = 1
        plugin.id = "../escape"; rejects("invalid identifier rejected") { try plugin.validate() }; plugin.id = "test.suffix"
        plugin.javaScript = "function onText(t){return t;}"; rejects("automatic JavaScript hook rejected") { try plugin.validate() }; plugin.javaScript = nil
        plugin.rules = [.init(.replace, find: "", value: "x")]; rejects("empty replacement pattern rejected") { try plugin.validate() }
        rejects("oversized manifest rejected") { _ = try SGPluginStore.decode(Data(repeating: 32, count: 262145)) }
        plugin.rules = [.init(.suffix, value: "!")]
        rejects("oversized input rejected") { _ = try plugin.transform(String(repeating: "x", count: 65537)) }
        for n in 0 ..< 32 { plugin.id = "test.\(n)"; try store.install(plugin) }
        plugin.id = "test.overflow"; rejects("installation limit enforced") { try store.install(plugin) }
        print("\(checks) portable plugin checks passed")
    }
}
