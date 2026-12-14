import Foundation

/// Account-local adaptation of exteraGram's FeedConfig.kt (© exteraGram, GPL-3.0-or-later,
/// see mod-tools/extera-assets). Only the presentation switches are portable preferences.
public struct SGLocalFeedSettings: Codable, Equatable {
    public static let visibilityChanged = Notification.Name("Vasyagram.FeedVisibilityChanged")
    public static let counterChanged = Notification.Name("Vasyagram.FeedCounterChanged")
    public static let widthChanged = Notification.Name("Vasyagram.FeedWidthChanged")

    public static var widePosts: Bool {
        get { UserDefaults.standard.object(forKey: "sg.extera.widePostsInFeed") as? Bool ?? true }
        set {
            guard newValue != widePosts else { return }
            UserDefaults.standard.set(newValue, forKey: "sg.extera.widePostsInFeed")
            NotificationCenter.default.post(name: widthChanged, object: nil)
        }
    }

    public static var showTab: Bool {
        get { UserDefaults.standard.bool(forKey: "sg.extera.showFeedTab") }
        set {
            guard newValue != showTab else { return }
            UserDefaults.standard.set(newValue, forKey: "sg.extera.showFeedTab")
            NotificationCenter.default.post(name: visibilityChanged, object: nil)
        }
    }

    public static var showUnreadCounter: Bool {
        get { UserDefaults.standard.object(forKey: "sg.extera.showFeedUnreadCounter") as? Bool ?? true }
        set {
            guard newValue != showUnreadCounter else { return }
            UserDefaults.standard.set(newValue, forKey: "sg.extera.showFeedUnreadCounter")
            NotificationCenter.default.post(name: counterChanged, object: nil)
        }
    }

    public struct Category: Codable, Equatable {
        /// The Unicode text is also the fallback for a Telegram custom emoji.
        public struct Icon: Codable, Equatable {
            public let emoji: String
            public let fileId: Int64?

            public init(emoji: String, fileId: Int64? = nil) {
                self.emoji = emoji
                self.fileId = fileId
            }
        }

        public let id: Int32
        public var title: String
        public var icon: Icon?
        public var channels: Set<Int64> = []
        public var isHidden = false

        public var displayTitle: String {
            guard let icon else { return title }
            return "\(icon.emoji) \(title)"
        }
    }

    public var includeArchived = false
    public private(set) var excludedChannels = Set<Int64>()
    public private(set) var categories: [Category] = []
    public private(set) var selectedId: Int32?
    private var nextId: Int32 = 1

    public init() {}

    public var selectedCategory: Category? {
        categories.first { $0.id == selectedId && !$0.isHidden }
    }

    /// The base feed keeps its original -1 cache slot. Server filters are nonnegative.
    public var readFilterId: Int32 { -1 - (selectedCategory?.id ?? 0) }

    /// Renaming, reordering or decorating a category can keep the live window and its subscriptions.
    public func hasSameFeed(as other: Self) -> Bool {
        guard includeArchived == other.includeArchived, readFilterId == other.readFilterId else { return false }
        if let selectedCategory { return selectedCategory.channels == other.selectedCategory?.channels }
        return excludedChannels == other.excludedChannels
    }

    public func includes(_ channel: Int64) -> Bool {
        selectedCategory?.channels.contains(channel) ?? !excludedChannels.contains(channel)
    }

    public mutating func setIncluded(_ included: Bool, channel: Int64) {
        setIncluded(included, channels: [channel])
    }

    /// Only change the channels in the editor's current archive and search results.
    public mutating func setIncluded(_ included: Bool, channels: [Int64]) {
        if let index = categories.firstIndex(where: { $0.id == selectedId && !$0.isHidden }) {
            if included {
                categories[index].channels.formUnion(channels)
            } else {
                categories[index].channels.subtract(channels)
            }
        } else if included {
            excludedChannels.subtract(channels)
        } else {
            excludedChannels.formUnion(channels)
        }
    }

    public mutating func select(_ id: Int32?) {
        selectedId = categories.first { $0.id == id && !$0.isHidden }?.id
    }

    @discardableResult public mutating func saveCategory(id: Int32?, title: String) -> Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40,
              !categories.contains(where: { $0.id != id && $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return false }
        if let id {
            guard let index = categories.firstIndex(where: { $0.id == id }) else { return false }
            categories[index].title = name
        } else {
            guard nextId < Int32.max else { return false }
            categories.append(Category(id: nextId, title: name))
            selectedId = nextId
            nextId += 1
        }
        return true
    }

    public mutating func setIcon(_ icon: Category.Icon?, id: Int32) {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[index].icon = icon
    }

    /// Keep any categories omitted from the editor in their original slots.
    public mutating func moveCategory(id: Int32, to destinationId: Int32, includingHidden: Bool) {
        let slots = categories.indices.filter { includingHidden || !categories[$0].isHidden }
        guard let from = slots.firstIndex(where: { categories[$0].id == id }),
              let to = slots.firstIndex(where: { categories[$0].id == destinationId }), from != to else { return }
        let step = from < to ? 1 : -1
        for index in stride(from: from, to: to, by: step) {
            categories.swapAt(slots[index], slots[index + step])
        }
    }

    public mutating func setHidden(_ hidden: Bool, id: Int32) {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[index].isHidden = hidden
        if hidden && selectedId == id { selectedId = nil }
    }

    public mutating func removeCategory(_ id: Int32) {
        categories.removeAll { $0.id == id }
        if selectedId == id { selectedId = nil }
    }

    public static func load(accountId: Int64, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: "sg.extera.feed.\(accountId)"),
              var value = try? JSONDecoder().decode(Self.self, from: data),
              value.nextId > 0, value.categories.allSatisfy({ $0.id > 0 && $0.id < value.nextId }) else { return Self() }
        value.select(value.selectedId)
        return value
    }

    public func save(accountId: Int64, defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: "sg.extera.feed.\(accountId)")
    }
}
