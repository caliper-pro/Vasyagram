import Foundation

@main struct SGHistoryExportOptionsTests {
    static func main() throws {
        typealias Options = SGHistoryExportOptions
        let old = Data(#"{"exportFormat":2,"exportMediaTypes":0,"exportSizeLimit":1048576}"#.utf8)
        var options = try JSONDecoder().decode(Options.self, from: old)
        precondition(options.isValid && options.exportFormat == .both && options.exportSizeLimit == 1048576)
        precondition(options.exportMediaTypes == 0 && options.exportTypes == 0x0a5 && options.exportFullChats == 0x060)
        precondition(options.hasGroupsOrChannels && options.hasChats && options.onlyMyMessages)
        precondition(options.accountMediaChoices == Options.Media.allCases)
        precondition(Options.Category.assetsMask == 0x1802 && options.exportTypes & Options.Category.assetsMask == 0)
        precondition(!options.requiresOwnAuthor(in: .personalChats) && !options.requiresOwnAuthor(in: .botChats))
        for category in [Options.Category.privateGroups, .publicGroups, .privateChannels, .publicChannels] {
            precondition(options.requiresOwnAuthor(in: category))
        }
        options.onlyMyMessages = false
        options.exportTypes = Options.Category.supportedMask
        precondition(options.exportFullChats == 0x7e0 && options.isValid)
        precondition(Options.Category.allCases.allSatisfy { options.includes($0) && !options.requiresOwnAuthor(in: $0) })
        let data = try JSONEncoder().encode(options)
        let restored = try JSONDecoder().decode(Options.self, from: data)
        precondition(restored == options)
        options.exportTypes = 0x802
        precondition(options.includes(.profilePictures) && options.includes(.stories) && !options.includes(.profileMusic))
        precondition(options.hasAccountAttachments && options.accountMediaChoices.isEmpty && !options.hasChats)
        options.exportTypes = 0x1000
        precondition(options.hasAccountAttachments && options.accountMediaChoices == [.file] && !options.hasGroupsOrChannels)
        options.exportTypes = Options.Category.contacts.rawValue
        precondition(!options.hasAccountAttachments && !options.hasChats && !options.hasGroupsOrChannels)
        options.exportTypes = 0x018
        precondition(options.isValid && options.includes(.sessions) && options.includes(.otherData))
        precondition(!options.hasAccountAttachments && options.accountMediaChoices.isEmpty && !options.hasChats)
        precondition(Options.Category.supportedMask == 0x1fff && Options.Category.allCases.count == 13)
        options.exportTypes |= 0x2000
        precondition(!options.isValid)
        options.exportTypes = 0
        options.exportFullChats = -1
        precondition(!options.isValid)
    }
}
