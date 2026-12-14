import Foundation

@main struct SGLocalFeedSettingsTests {
    static func main() throws {
        let suite = "VasyagramFeedTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = SGLocalFeedSettings.load(accountId: 1, defaults: defaults)
        precondition(!settings.includeArchived && settings.includes(17) && settings.readFilterId == -1)
        settings.includeArchived = true
        settings.setIncluded(false, channel: 17)
        precondition(!settings.includes(17))
        precondition(settings.saveCategory(id: nil, title: "  Swift  "))
        let id = settings.selectedId!
        let readKey = settings.readFilterId
        precondition(readKey < -1 && settings.selectedCategory?.title == "Swift")
        precondition(!settings.saveCategory(id: nil, title: "swift") && !settings.saveCategory(id: nil, title: "  "))
        precondition(!settings.includes(18) && !settings.includes(17))
        settings.setIncluded(true, channel: 17)
        settings.setIncluded(true, channel: Int64.max)
        precondition(settings.includes(17), "A category overrides base exclusions")
        try settings.save(accountId: 1, defaults: defaults)
        settings = SGLocalFeedSettings.load(accountId: 1, defaults: defaults)
        precondition(settings.includes(Int64.max) && settings.includeArchived && settings.selectedId == id)
        precondition(SGLocalFeedSettings.load(accountId: 2, defaults: defaults) == SGLocalFeedSettings())
        settings.setHidden(true, id: id)
        settings.select(id)
        precondition(settings.selectedId == nil && !settings.includes(17) && settings.includes(18))
        settings.setHidden(false, id: id)
        settings.select(id)
        precondition(settings.saveCategory(id: id, title: "Development") && settings.readFilterId == readKey)
        settings.removeCategory(id)
        precondition(settings.readFilterId == -1 && !settings.includes(17))
        precondition(settings.saveCategory(id: nil, title: "New") && settings.readFilterId != readKey)
        let legacy = #"{"includeArchived":false,"excludedChannels":[17,99],"categories":[{"id":1,"title":"Code","channels":[99],"isHidden":false},{"id":2,"title":"Books","channels":[18],"isHidden":true},{"id":3,"title":"Talks","channels":[],"isHidden":false},{"id":4,"title":"Science","channels":[],"isHidden":false}],"selectedId":1,"nextId":5}"#
        defaults.set(Data(legacy.utf8), forKey: "sg.extera.feed.3")
        var edited = SGLocalFeedSettings.load(accountId: 3, defaults: defaults)
        precondition(edited.selectedCategory?.displayTitle == "Code" && edited.includes(99))
        let original = edited
        edited.setIcon(.init(emoji: "👩🏽‍💻", fileId: Int64.max), id: 1)
        edited.setIcon(.init(emoji: "📖"), id: 2)
        edited.moveCategory(id: 1, to: 4, includingHidden: false)
        precondition(edited.categories.map(\.id) == [3, 2, 4, 1])
        edited.moveCategory(id: 2, to: 3, includingHidden: false)
        precondition(edited.categories.map(\.id) == [3, 2, 4, 1])
        edited.moveCategory(id: 2, to: 3, includingHidden: true)
        precondition(edited.categories.map(\.id) == [2, 3, 4, 1] && edited.categories.first?.isHidden == true)
        precondition(edited.saveCategory(id: 1, title: "Swift") && edited.hasSameFeed(as: original))
        precondition(edited.selectedCategory?.displayTitle == "👩🏽‍💻 Swift" && edited.readFilterId == -2)
        try edited.save(accountId: 3, defaults: defaults)
        precondition(SGLocalFeedSettings.load(accountId: 3, defaults: defaults) == edited)
        edited.setIcon(nil, id: 1)
        precondition(edited.selectedCategory?.displayTitle == "Swift")
        edited.setIncluded(true, channels: [17, 18, 17])
        precondition(!edited.hasSameFeed(as: original) && edited.selectedCategory?.channels == [17, 18, 99])
        edited.setIncluded(false, channels: [17, 18])
        precondition(edited.hasSameFeed(as: original) && edited.includes(99))
        edited.select(nil)
        precondition(!edited.hasSameFeed(as: original) && edited.excludedChannels == [17, 99])
        edited.setIncluded(true, channels: [17, 18])
        precondition(edited.excludedChannels == [99])
        edited.setIncluded(false, channels: [17, 18])
        precondition(edited.excludedChannels == [17, 18, 99])
        edited.select(1)
        precondition(edited.hasSameFeed(as: original))
        edited.includeArchived = true
        precondition(!edited.hasSameFeed(as: original))
        print("PASS: account isolation, legacy categories, emoji, ordering, filtered selection and independent read positions")
    }
}
