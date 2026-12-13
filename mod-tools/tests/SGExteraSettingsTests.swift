import Foundation

@main struct SGExteraSettingsTests {
    static func main() {
        let defaults = UserDefaults.standard
        let editor = "telegramAiEditor"
        let general = "telegramAiSummaries"
        let instant = "telegramAiInstantViewSummaries"
        let export = ["messageExportWatermark", "messageExportSource", "messageExportAuthors", "messageExportTime"]
        let keys = ([editor, general, instant, "autoRunWidgets", "groupMessageMenu", "showGenerateButton"] + export).map { "sg.extera." + $0 }
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        for key in keys { defaults.removeObject(forKey: key) }

        precondition(SGExteraSettings.groupMessageMenu)
        SGExteraSettings.groupMessageMenu = false
        precondition(!SGExteraSettings.groupMessageMenu)
        precondition(SGExteraSettings.showGenerateButton)
        SGExteraSettings.showGenerateButton = false
        precondition(!SGExteraSettings.showGenerateButton && SGExteraSettings.telegramAiEditor)

        precondition(SGExteraSettings.messageExportWatermark && SGExteraSettings.messageExportSource)
        precondition(!SGExteraSettings.messageExportAuthors && SGExteraSettings.messageExportTime)
        SGExteraSettings.messageExportSource = false
        SGExteraSettings.messageExportAuthors = true
        precondition(!SGExteraSettings.messageExportSource && SGExteraSettings.messageExportAuthors)
        precondition(SGExteraSettings.messageExportWatermark && SGExteraSettings.messageExportTime)

        precondition(!SGExteraSettings.autoRunWidgets)
        SGExteraSettings.autoRunWidgets = true
        precondition(SGExteraSettings.autoRunWidgets)
        SGExteraSettings.autoRunWidgets = false
        precondition(!SGExteraSettings.autoRunWidgets)

        precondition(SGExteraSettings.telegramAiEditor)
        precondition(SGExteraSettings.telegramAiSummaries && SGExteraSettings.telegramAiInstantViewSummaries)
        SGExteraSettings.telegramAiSummaries = false
        precondition(!SGExteraSettings.telegramAiSummaries && SGExteraSettings.telegramAiInstantViewSummaries)
        SGExteraSettings.telegramAiEditor = false
        precondition(!SGExteraSettings.telegramAiEditor && SGExteraSettings.telegramAiInstantViewSummaries)

        // A pre-split install with summaries off must not opt in to either kind of summary.
        defaults.removeObject(forKey: "sg.extera." + instant)
        precondition(!SGExteraSettings.telegramAiInstantViewSummaries)
        SGExteraSettings.telegramAiSummaries = true
        precondition(!SGExteraSettings.telegramAiInstantViewSummaries)
        SGExteraSettings.telegramAiInstantViewSummaries = true
        precondition(SGExteraSettings.telegramAiSummaries && SGExteraSettings.telegramAiInstantViewSummaries)
        precondition(!SGExteraSettings.telegramAiEditor)

        for value in [true, false] {
            let legacy = SGExteraSettings.migratedOptions([general: value])
            precondition(legacy == [general: value, instant: value])
            let current = [general: value, instant: !value, editor: true]
            precondition(SGExteraSettings.migratedOptions(current) == current)
        }
        let partial = [editor: false, "showResultsBeforeVoting": true]
        precondition(SGExteraSettings.migratedOptions(partial) == partial)
    }
}
