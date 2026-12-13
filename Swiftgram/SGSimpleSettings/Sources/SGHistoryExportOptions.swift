import Foundation

/// Chat and account export preferences. Bit assignments match exteraGram's ExportSettings.
public struct SGHistoryExportOptions: Codable, Equatable {
    public enum Format: Int, Codable, CaseIterable {
        case html, json, both
    }

    public enum Media: Int, CaseIterable {
        case photo = 1, video = 2, voice = 4, videoMessage = 8, sticker = 16, gif = 32, file = 64
    }

    public enum Category: Int, CaseIterable {
        case profile = 0x001, contacts = 0x004, profilePictures = 0x002, stories = 0x800, profileMusic = 0x1000
        case sessions = 0x008, otherData = 0x010
        case personalChats = 0x020, botChats = 0x040, privateGroups = 0x080, publicGroups = 0x100
        case privateChannels = 0x200, publicChannels = 0x400

        public static let directMask = personalChats.rawValue | botChats.rawValue
        public static let groupsChannelsMask = privateGroups.rawValue | publicGroups.rawValue | privateChannels.rawValue | publicChannels.rawValue
        public static let chatsMask = directMask | groupsChannelsMask
        public static let assetsMask = profilePictures.rawValue | stories.rawValue | profileMusic.rawValue
        public static let supportedMask = Self.allCases.reduce(0) { $0 | $1.rawValue }
        public var isChat: Bool { self.rawValue & Self.chatsMask != 0 }
    }

    public static let limitsMiB = [1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4000]
    public var exportFormat: Format = .html
    public var exportMediaTypes = Media.photo.rawValue
    public var exportSizeLimit = 8 * 1024 * 1024
    public var exportTypes = Category.profile.rawValue | Category.contacts.rawValue | Category.personalChats.rawValue | Category.privateGroups.rawValue
    public var exportFullChats = Category.directMask

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.exportFormat = try values.decode(Format.self, forKey: .exportFormat)
        self.exportMediaTypes = try values.decode(Int.self, forKey: .exportMediaTypes)
        self.exportSizeLimit = try values.decode(Int.self, forKey: .exportSizeLimit)
        // Earlier schema 3 backups only contain the three single-chat preferences.
        if values.contains(.exportTypes) { self.exportTypes = try values.decode(Int.self, forKey: .exportTypes) }
        if values.contains(.exportFullChats) { self.exportFullChats = try values.decode(Int.self, forKey: .exportFullChats) }
    }

    public var isValid: Bool {
        return (0 ... 127).contains(self.exportMediaTypes) && Self.limitsMiB.contains { $0 * 1024 * 1024 == self.exportSizeLimit }
            && self.exportTypes & ~Category.supportedMask == 0
            && (self.exportFullChats == Category.directMask || self.exportFullChats == Category.chatsMask)
    }

    public func includes(_ kind: Media) -> Bool {
        return self.exportMediaTypes & kind.rawValue != 0
    }

    public func includes(_ category: Category) -> Bool {
        return self.exportTypes & category.rawValue != 0
    }

    public var hasChats: Bool { self.exportTypes & Category.chatsMask != 0 }
    public var hasAccountAttachments: Bool { self.exportTypes & (Category.chatsMask | Category.assetsMask) != 0 }
    /// Profile photos and stories use just the size limit. Music also honours the Files switch.
    public var accountMediaChoices: [Media] {
        if self.hasChats { return Media.allCases }
        return self.includes(.profileMusic) ? [.file] : []
    }
    public var hasGroupsOrChannels: Bool { self.exportTypes & Category.groupsChannelsMask != 0 }
    public var onlyMyMessages: Bool {
        get { self.exportFullChats & Category.groupsChannelsMask == 0 }
        set { self.exportFullChats = newValue ? Category.directMask : Category.chatsMask }
    }

    public func requiresOwnAuthor(in category: Category) -> Bool {
        return category.isChat && self.exportFullChats & category.rawValue == 0
    }

    /// Only preferences persist. Each export gets a new destination from the Files picker.
    public static var current: Self {
        get {
            guard let data = UserDefaults.standard.data(forKey: "sg.extera.historyExport"),
                  let options = try? JSONDecoder().decode(Self.self, from: data), options.isValid else { return Self() }
            return options
        }
        set {
            guard newValue.isValid, let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: "sg.extera.historyExport")
        }
    }
}
