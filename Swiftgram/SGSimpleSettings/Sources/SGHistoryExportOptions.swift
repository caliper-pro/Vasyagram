import Foundation

/// Single-chat export preferences. The format IDs, media mask and byte limit match exteraGram.
public struct SGHistoryExportOptions: Codable, Equatable {
    public enum Format: Int, Codable, CaseIterable {
        case html, json, both
    }

    public enum Media: Int, CaseIterable {
        case photo = 1, video = 2, voice = 4, videoMessage = 8, sticker = 16, gif = 32, file = 64
    }

    public static let limitsMiB = [1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4000]
    public var exportFormat: Format = .html
    public var exportMediaTypes = Media.photo.rawValue
    public var exportSizeLimit = 8 * 1024 * 1024

    public init() {}

    public var isValid: Bool {
        return (0 ... 127).contains(self.exportMediaTypes) && Self.limitsMiB.contains { $0 * 1024 * 1024 == self.exportSizeLimit }
    }

    public func includes(_ kind: Media) -> Bool {
        return self.exportMediaTypes & kind.rawValue != 0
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
