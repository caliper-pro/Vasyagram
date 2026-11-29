import Foundation

/// iOS-native plugin format. Android Python/JNI plugins require a port to this SDK.
public struct SGPortablePlugin: Codable, Equatable {
    public enum Hook: String, Codable { case textTool, outgoingPlainText }
    public struct Rule: Codable, Equatable {
        public enum Operation: String, Codable {
            case trim, uppercase, lowercase, replace, prefix, suffix, cleanLinks, normalizeUnicode, limitCombiningMarks
        }
        public var operation: Operation
        public var find: String?
        public var value: String?
        public init(_ operation: Operation, find: String? = nil, value: String? = nil) {
            self.operation = operation; self.find = find; self.value = value
        }
    }
    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var author: String
    public var version: String
    public var description: String
    public var hook: Hook
    public var rules: [Rule]
    public var javaScript: String?

    public init(id: String, name: String, author: String, version: String = "1.0", description: String, hook: Hook = .textTool, rules: [Rule] = [], javaScript: String? = nil) {
        self.schemaVersion = 1; self.id = id; self.name = name; self.author = author; self.version = version
        self.description = description; self.hook = hook; self.rules = rules; self.javaScript = javaScript
    }
    public func validate() throws {
        guard schemaVersion == 1, !id.isEmpty, id.utf8.count <= 80,
              id.unicodeScalars.allSatisfy({ (48 ... 57).contains($0.value) || (65 ... 90).contains($0.value) || (97 ... 122).contains($0.value) || "-_.".unicodeScalars.contains($0) }),
              !name.isEmpty, name.count <= 80, author.count <= 160, version.count <= 32, description.count <= 2000,
              rules.count <= 32, (javaScript?.utf8.count ?? 0) <= 65536,
              javaScript == nil || hook == .textTool else { throw SGPluginError.invalidManifest }
        for rule in rules {
            guard (rule.find?.utf8.count ?? 0) <= 1024, (rule.value?.utf8.count ?? 0) <= 1024,
                  rule.operation != .replace || !(rule.find ?? "").isEmpty else { throw SGPluginError.invalidManifest }
        }
    }
    public func transform(_ text: String) throws -> String {
        try validate()
        guard text.utf8.count <= 65536 else { throw SGPluginError.textTooLarge }
        var output = text
        for rule in rules {
            switch rule.operation {
            case .trim: output = output.trimmingCharacters(in: .whitespacesAndNewlines)
            case .uppercase: output = output.uppercased()
            case .lowercase: output = output.lowercased()
            case .replace: output = output.replacingOccurrences(of: rule.find ?? "", with: rule.value ?? "")
            case .prefix: output = (rule.value ?? "") + output
            case .suffix: output += rule.value ?? ""
            case .normalizeUnicode: output = output.precomposedStringWithCanonicalMapping
            case .cleanLinks: output = SGPortablePlugin.cleanLinks(output)
            case .limitCombiningMarks:
                var scalars = String.UnicodeScalarView(); var marks = 0
                for scalar in output.unicodeScalars {
                    if CharacterSet.nonBaseCharacters.contains(scalar) { marks += 1 } else { marks = 0 }
                    if marks <= 2 { scalars.append(scalar) }
                }
                output = String(scalars)
            }
            guard output.utf8.count <= 65536 else { throw SGPluginError.textTooLarge }
        }
        return output
    }
    public static func cleanLinks(_ text: String) -> String {
        // Only explicit http(s) tokens, no regex or redirect/network requests.
        let keys: Set<String> = ["fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "yclid"]
        return text.components(separatedBy: .newlines).map { line in
            line.components(separatedBy: " ").map { token in
                guard token.hasPrefix("https://") || token.hasPrefix("http://"),
                      var url = URLComponents(string: token), url.host != nil, let items = url.queryItems else { return token }
                let filtered = items.filter { !$0.name.lowercased().hasPrefix("utm_") && !keys.contains($0.name.lowercased()) }
                guard filtered.count != items.count else { return token }
                url.queryItems = filtered.isEmpty ? nil : filtered
                return url.string ?? token
            }.joined(separator: " ")
        }.joined(separator: "\n")
    }
}

public enum SGPluginError: Error, LocalizedError {
    case invalidManifest, textTooLarge, storageFull, unsupportedFormat
    public var errorDescription: String? {
        switch self {
        case .invalidManifest: return "Invalid iOS plugin manifest or unsupported SDK version."
        case .textTooLarge: return "Text exceeds the plugin limit."
        case .storageFull: return "A maximum of 32 plugins can be installed."
        case .unsupportedFormat: return "Import an iOS plugin JSON file. Android .plugin, .py and .elyx files need an iOS port."
        }
    }
}

public final class SGPluginStore {
    public static let shared = SGPluginStore()
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var cached: [SGPortablePlugin]
    private var activeIds: Set<String>
    public static let changed = Notification.Name("Niggagram.PluginsChanged")
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.cached = (defaults.data(forKey: "sg.plugins.manifests.v1").flatMap { try? JSONDecoder().decode([SGPortablePlugin].self, from: $0) } ?? []).filter { (try? $0.validate()) != nil }
        self.activeIds = Set(defaults.stringArray(forKey: "sg.plugins.enabled.v1") ?? [])
    }
    public var plugins: [SGPortablePlugin] {
        lock.lock(); defer { lock.unlock() }
        let pinned = Set(defaults.stringArray(forKey: "sg.plugins.pinned.v1") ?? [])
        return cached.filter { pinned.contains($0.id) } + cached.filter { !pinned.contains($0.id) }
    }
    public var safeMode: Bool {
        get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: "sg.plugins.safeMode.v1") }
        set {
            lock.lock(); defaults.set(newValue, forKey: "sg.plugins.safeMode.v1"); lock.unlock()
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
    public var compactView: Bool {
        get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: "sg.plugins.compactView.v1") }
        set {
            lock.lock(); defaults.set(newValue, forKey: "sg.plugins.compactView.v1"); lock.unlock()
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
    public func isPinned(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (defaults.stringArray(forKey: "sg.plugins.pinned.v1") ?? []).contains(id)
    }
    public func setPinned(_ id: String, _ pinned: Bool) {
        lock.lock()
        guard cached.contains(where: { $0.id == id }) else { lock.unlock(); return }
        var ids = Set(defaults.stringArray(forKey: "sg.plugins.pinned.v1") ?? [])
        if pinned { ids.insert(id) } else { ids.remove(id) }
        defaults.set(ids.sorted(), forKey: "sg.plugins.pinned.v1")
        lock.unlock()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    public func isEnabled(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return activeIds.contains(id) }
    public func setEnabled(_ id: String, _ enabled: Bool) {
        lock.lock()
        if enabled && cached.contains(where: { $0.id == id }) { activeIds.insert(id) } else { activeIds.remove(id) }
        defaults.set(Array(activeIds).sorted(), forKey: "sg.plugins.enabled.v1")
        lock.unlock(); NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    public static func decode(_ data: Data) throws -> SGPortablePlugin {
        guard data.count <= 262144 else { throw SGPluginError.invalidManifest }
        let value = try JSONDecoder().decode(SGPortablePlugin.self, from: data)
        try value.validate(); return value
    }
    public func install(_ plugin: SGPortablePlugin) throws {
        try plugin.validate()
        lock.lock(); defer { lock.unlock() }
        var next = cached.filter { $0.id != plugin.id }
        guard next.count < 32 else { throw SGPluginError.storageFull }
        next.append(plugin)
        let encoded = try JSONEncoder().encode(next)
        defaults.set(encoded, forKey: "sg.plugins.manifests.v1"); cached = next
        // Updates never silently retain execution permission.
        activeIds.remove(plugin.id); defaults.set(Array(activeIds).sorted(), forKey: "sg.plugins.enabled.v1")
    }
    public func remove(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        let next = cached.filter { $0.id != id }
        guard let encoded = try? JSONEncoder().encode(next) else { return }
        defaults.set(encoded, forKey: "sg.plugins.manifests.v1"); cached = next
        activeIds.remove(id); defaults.set(Array(activeIds).sorted(), forKey: "sg.plugins.enabled.v1")
        var pinned = Set(defaults.stringArray(forKey: "sg.plugins.pinned.v1") ?? [])
        pinned.remove(id); defaults.set(pinned.sorted(), forKey: "sg.plugins.pinned.v1")
    }
    public func outgoingPlainText(_ input: String) -> String {
        lock.lock()
        guard !defaults.bool(forKey: "sg.plugins.safeMode.v1") else { lock.unlock(); return input }
        let enabled = cached.filter { activeIds.contains($0.id) && $0.hook == .outgoingPlainText }
        lock.unlock()
        var output = input
        for plugin in enabled {
            if safeMode { return input }
            guard let next = try? plugin.transform(output), !next.isEmpty, next.utf16.count <= 4096 else { continue }
            output = next
        }
        return safeMode ? input : output
    }
    public static let builtins: [SGPortablePlugin] = [
        .init(id: "ios.clean-links", name: "Clean links", author: "Niggagram", description: "Remove common tracking parameters from HTTP links.", rules: [.init(.cleanLinks)]),
        .init(id: "ios.normalize", name: "Normalize text", author: "Niggagram", description: "Trim whitespace and normalize Unicode.", rules: [.init(.trim), .init(.normalizeUnicode)]),
        .init(id: "ios.zalgo", name: "Reduce Zalgo", author: "Niggagram", description: "Limit consecutive combining marks to two.", rules: [.init(.limitCombiningMarks)]),
        .init(id: "ios.uppercase", name: "UPPERCASE", author: "Niggagram", description: "Convert text to uppercase.", rules: [.init(.uppercase)]),
        .init(id: "ios.lowercase", name: "lowercase", author: "Niggagram", description: "Convert text to lowercase.", rules: [.init(.lowercase)]),
        .init(id: "ios.word-count", name: "Word counter", author: "Niggagram", description: "Example JavaScript text tool. Runs only on explicit request.", javaScript: "function onText(text) { return 'Words: ' + text.trim().split(/\\s+/).filter(Boolean).length + '\\nCharacters: ' + Array.from(text).length; }")
    ]
}
