import Foundation

@main struct SGExteraSettingsTests {
    static func main() {
        let lrc = SGExteraSettings.timedLyrics(Data(#"{"syncedLyrics":"[ar:Artist]\n[01:03.5][00:01.00]Припев\n[00:60]bad\n[-1:02]bad\n[00:NaN]bad\n[00:04]"}"#.utf8))
        precondition(lrc.map { $0.0 } == [1, 4, 63.5])
        precondition(lrc.map { $0.1 } == ["Припев", "", "Припев"])
        let mux = SGExteraSettings.timedLyrics(Data(#"{"lines":[{"start":1500,"words":[{"text":"one "},{"text":"two"}]},{"start":-1,"text":"bad"}]}"#.utf8))
        precondition(mux.count == 1 && mux[0].0 == 1.5 && mux[0].1 == "one two")
        precondition(SGExteraSettings.timedLyrics(Data(#"{"meta":{"level":"none"},"lines":[{"start":0,"text":"untimed"}]}"#.utf8)).isEmpty)
        let defaults = UserDefaults.standard
        let suite = "swipe-\(UUID().uuidString)"
        let swipe = UserDefaults(suiteName: suite)!
        defer { swipe.removePersistentDomain(forName: suite) }
        precondition(SGExteraSettings.swipeAction(distance: 200, defaults: swipe) == .reply)
        swipe.set(4, forKey: "sg.extera.swipeActions")
        precondition(SGExteraSettings.swipeAction(distance: 55.99, defaults: swipe) == .reply)
        precondition(SGExteraSettings.swipeAction(distance: 56, defaults: swipe) == .copy)
        precondition(SGExteraSettings.swipeAction(distance: 168, defaults: swipe) == .translate)
        swipe.set(true, forKey: "sg.extera.swipeActionsLoop")
        precondition(SGExteraSettings.swipeAction(distance: 168, defaults: swipe) == .reply)
        swipe.set(true, forKey: "sg.extera.swipeActionsReversed")
        precondition(SGExteraSettings.swipeAction(distance: 168, defaults: swipe) == .translate)
        swipe.set(5, forKey: "sg.extera.swipeActions")
        precondition(SGExteraSettings.swipeAction(distance: 0, defaults: swipe) == .save)
        let editor = "telegramAiEditor"
        let general = "telegramAiSummaries"
        let instant = "telegramAiInstantViewSummaries"
        let export = ["messageExportWatermark", "messageExportSource", "messageExportAuthors", "messageExportTime"]
        let camera = ["cameraMirrorMode", "zoomSlider", "staticZoom", "flashWarmth", "flashIntensity"]
        let keys = ([editor, general, instant, "autoRunWidgets", "groupMessageMenu", "showGenerateButton", "preferOriginalQuality"] + export + camera).map { "sg.extera." + $0 }
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        for key in keys { defaults.removeObject(forKey: key) }

        precondition(!SGExteraSettings.preferOriginalQuality)
        SGExteraSettings.preferOriginalQuality = true
        precondition(defaults.bool(forKey: "sg.extera.preferOriginalQuality"))
        precondition(SGExteraSettings.migratedOptions(["preferOriginalQuality": true]) == ["preferOriginalQuality": true])
        SGExteraSettings.preferOriginalQuality = false
        precondition(!SGExteraSettings.preferOriginalQuality)

        precondition(SGExteraSettings.cameraMirrorMode && SGExteraSettings.zoomSlider && !SGExteraSettings.staticZoom)
        precondition(SGExteraSettings.flashWarmth == 50 && SGExteraSettings.flashIntensity == 100)
        SGExteraSettings.cameraMirrorMode = false
        SGExteraSettings.staticZoom = true
        precondition(!SGExteraSettings.cameraMirrorMode && SGExteraSettings.zoomSlider && SGExteraSettings.staticZoom)
        SGExteraSettings.zoomSlider = false
        precondition(!SGExteraSettings.zoomSlider && SGExteraSettings.staticZoom)
        SGExteraSettings.flashIntensity = 50
        SGExteraSettings.flashWarmth = 0
        SGExteraSettings.flashIntensity = 49
        SGExteraSettings.flashWarmth = 101
        precondition(SGExteraSettings.flashIntensity == 50 && SGExteraSettings.flashWarmth == 0)
        defaults.set(-1, forKey: "sg.extera.flashWarmth")
        defaults.set(20, forKey: "sg.extera.flashIntensity")
        precondition(SGExteraSettings.flashWarmth == 50 && SGExteraSettings.flashIntensity == 100)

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
