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
        print("PASS: account isolation, feed categories, exclusions, archiving and independent read positions")
    }
}
