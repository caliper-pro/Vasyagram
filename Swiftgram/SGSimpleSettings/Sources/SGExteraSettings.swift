import Foundation

public enum SGExteraSettings {
    public static func timedLyrics(_ data: Data) -> [(Double, String)] {
        guard data.count <= 1_000_000, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var lines: [(Double, String)] = []
        if let rows = json["lines"] as? [[String: Any]] {
            let meta = json["meta"] as? [String: Any]
            guard meta?["level"] as? String != "none", meta?["instrumental"] as? Bool != true else { return [] }
            for row in rows {
                guard let start = row["start"] as? NSNumber, start.doubleValue >= 0, start.doubleValue.isFinite else { continue }
                let words = row["words"] as? [[String: Any]]
                let text = words?.compactMap { $0["text"] as? String }.joined() ?? ""
                let value = text.isEmpty ? row["text"] as? String ?? "" : text
                lines.append((start.doubleValue / 1000, value.trimmingCharacters(in: .whitespaces)))
            }
        } else if let lrc = json["syncedLyrics"] as? String {
            for var line in lrc.split(whereSeparator: { $0.isNewline }) {
                var times: [Double] = []
                while line.first == "[", let end = line.firstIndex(of: "]") {
                    let time = line[..<end].dropFirst().split(separator: ":", omittingEmptySubsequences: false)
                    guard time.count == 2, let minute = Int(time[0]), minute >= 0,
                          let second = Double(time[1]), (0 ..< 60).contains(second) else { break }
                    times.append(Double(minute) * 60 + second)
                    line = line[line.index(after: end)...]
                }
                let text = line.trimmingCharacters(in: .whitespaces)
                for time in times { lines.append((time, text)) }
            }
        }
        guard lines.contains(where: { !$0.1.isEmpty }) else { return [] }
        return lines.sorted { $0.0 < $1.0 }
    }

    public static func swipeAction(distance: Double, defaults: UserDefaults = .standard) -> DoubleTapAction {
        var actions: [DoubleTapAction]
        switch defaults.integer(forKey: "sg.extera.swipeActions") {
        case 1: return .copy
        case 2: return .forward
        case 3: return .translate
        case 4: actions = [.reply, .copy, .translate]
        case 5: actions = [.reply, .forward, .save]
        default: return .reply
        }
        if defaults.bool(forKey: "sg.extera.swipeActionsReversed") { actions.reverse() }
        let step = Int(min(10000, max(0, distance)) / 56)
        return actions[defaults.bool(forKey: "sg.extera.swipeActionsLoop") ? step % actions.count : min(step, actions.count - 1)]
    }
    public static let telegramAIChanged = Notification.Name("Vasyagram.TelegramAIChanged")
    public static let widgetAutoRunChanged = Notification.Name("Vasyagram.WidgetAutoRunChanged")

    public static var autoRunWidgets: Bool {
        get { flag("autoRunWidgets") }
        set {
            guard newValue != self.autoRunWidgets else { return }
            set(newValue, "autoRunWidgets")
            NotificationCenter.default.post(name: widgetAutoRunChanged, object: nil)
        }
    }

    public static var messageExportWatermark: Bool {
        get { flag("messageExportWatermark", defaultValue: true) }
        set { set(newValue, "messageExportWatermark") }
    }
    public static var messageExportSource: Bool {
        get { flag("messageExportSource", defaultValue: true) }
        set { set(newValue, "messageExportSource") }
    }
    public static var messageExportAuthors: Bool {
        get { flag("messageExportAuthors") }
        set { set(newValue, "messageExportAuthors") }
    }
    public static var messageExportTime: Bool {
        get { flag("messageExportTime", defaultValue: true) }
        set { set(newValue, "messageExportTime") }
    }

    public static var telegramAiEditor: Bool {
        get { flag("telegramAiEditor", defaultValue: true) }
        set { setTelegramAIOption(newValue, "telegramAiEditor") }
    }
    public static var telegramAiSummaries: Bool {
        get { flag("telegramAiSummaries", defaultValue: true) }
        set {
            // Preserve the previous combined setting before the first independent change.
            let key = "sg.extera.telegramAiInstantViewSummaries"
            if UserDefaults.standard.object(forKey: key) == nil {
                UserDefaults.standard.set(self.telegramAiSummaries, forKey: key)
            }
            setTelegramAIOption(newValue, "telegramAiSummaries")
        }
    }
    public static var telegramAiInstantViewSummaries: Bool {
        get { flag("telegramAiInstantViewSummaries", defaultValue: telegramAiSummaries) }
        set { setTelegramAIOption(newValue, "telegramAiInstantViewSummaries", defaultValue: telegramAiSummaries) }
    }

    /// Older backups had one switch for both kinds of summary. A partial backup can omit both.
    public static func migratedOptions(_ options: [String: Bool]) -> [String: Bool] {
        var options = options
        if options["telegramAiInstantViewSummaries"] == nil {
            options["telegramAiInstantViewSummaries"] = options["telegramAiSummaries"]
        }
        return options
    }

    private static func setTelegramAIOption(_ value: Bool, _ key: String, defaultValue: Bool = true) {
        guard flag(key, defaultValue: defaultValue) != value else { return }
        set(value, key)
        NotificationCenter.default.post(name: telegramAIChanged, object: key)
    }

    public static var inlineResults: Bool {
        get { flag("inlineResults", defaultValue: true) }
        set { set(newValue, "inlineResults") }
    }
    public static var inlineMathResult: Bool {
        get { flag("inlineMathResult", defaultValue: true) }
        set { set(newValue, "inlineMathResult") }
    }
    public static var inlineCurrencyRates: Bool {
        get { flag("inlineCurrencyRates", defaultValue: true) }
        set { set(newValue, "inlineCurrencyRates") }
    }
    public static let inlineTargetCurrencyChoices = ["", "USD", "EUR", "GBP", "RUB", "CAD", "AUD", "JPY", "CNY", "CHF", "INR", "TRY", "PLN", "UAH", "KZT", "SEK", "NOK", "NZD", "SGD", "HKD", "AED", "BTC", "ETH", "SOL", "USDT", "TON", "GRAM", "XTR"]
    public static var inlineTargetCurrency: String {
        get {
            let value = UserDefaults.standard.string(forKey: "sg.extera.inlineTargetCurrency")?.uppercased() ?? ""
            return inlineTargetCurrencyChoices.contains(value) ? value : ""
        }
        set {
            let value = newValue.uppercased()
            guard inlineTargetCurrencyChoices.contains(value) else { return }
            UserDefaults.standard.set(value, forKey: "sg.extera.inlineTargetCurrency")
            NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
        }
    }
    public static var inlineUnitConversion: Bool {
        get { flag("inlineUnitConversion", defaultValue: true) }
        set { set(newValue, "inlineUnitConversion") }
    }
    public static var inlineTimeZones: Bool {
        get { flag("inlineTimeZones") }
        set { set(newValue, "inlineTimeZones") }
    }
    public static var inlineDigitGrouping: Bool {
        get { flag("inlineDigitGrouping", defaultValue: true) }
        set { set(newValue, "inlineDigitGrouping") }
    }
    public static var inlineAngleUnit: SGInlineResults.AngleUnit {
        get { SGInlineResults.AngleUnit(rawValue: UserDefaults.standard.integer(forKey: "sg.extera.inlineAngleUnit")) ?? .degrees }
        set { setChoice(newValue.rawValue, "inlineAngleUnit") }
    }
    public static var inlineMeasureSystem: SGInlineResults.MeasureSystem {
        get { SGInlineResults.MeasureSystem(rawValue: UserDefaults.standard.integer(forKey: "sg.extera.inlineMeasureSystem")) ?? .automatic }
        set { setChoice(newValue.rawValue, "inlineMeasureSystem") }
    }
    public static var inlineOptions: SGInlineResults.Options {
        var options = SGInlineResults.Options()
        options.math = inlineMathResult
        options.currencyRates = inlineCurrencyRates
        options.units = inlineUnitConversion
        options.timeZones = inlineTimeZones
        options.groupDigits = inlineDigitGrouping
        options.angleUnit = inlineAngleUnit
        options.measureSystem = inlineMeasureSystem
        options.targetCurrency = inlineTargetCurrency
        return options
    }

    private static func setChoice(_ value: Int, _ key: String) {
        UserDefaults.standard.set(value, forKey: "sg.extera." + key)
        NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
    }

    public enum VideoMessagesCamera: Int, CaseIterable {
        case swiftgram = -1
        case front = 0
        case rear = 1
        case ask = 2
    }
    public static var videoMessagesCamera: VideoMessagesCamera {
        get {
            guard let number = UserDefaults.standard.object(forKey: "sg.extera.videoMessagesCamera") as? NSNumber else { return .swiftgram }
            return VideoMessagesCamera(rawValue: number.intValue) ?? .swiftgram
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "sg.extera.videoMessagesCamera")
            NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
        }
    }
    public enum StickerTimeMode: Int, CaseIterable {
        case swiftgram = -1
        case standard = 0
        case side = 1
        case hidden = 2
    }
    public static var stickerTimeMode: StickerTimeMode {
        get {
            guard let number = UserDefaults.standard.object(forKey: "sg.extera.stickerTimeMode") as? NSNumber else { return .swiftgram }
            return StickerTimeMode(rawValue: number.intValue) ?? .swiftgram
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "sg.extera.stickerTimeMode")
            NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
        }
    }
    public static var showOnlineStatus: Bool {
        get { flag("showOnlineStatus") }
        set { set(newValue, "showOnlineStatus") }
    }
    public static var showForwardsCount: Bool {
        get { flag("showForwardsCount") }
        set { set(newValue, "showForwardsCount") }
    }
    public static var unmuteWithVolumeButtons: Bool {
        get { flag("unmuteWithVolumeButtons") }
        set { set(newValue, "unmuteWithVolumeButtons") }
    }
    public static var unlimitedRecentStickers: Bool {
        get { flag("unlimitedRecentStickers") }
        set { set(newValue, "unlimitedRecentStickers") }
    }
    public static var recentStickerLocalLimit: Int? {
        return unlimitedRecentStickers ? nil : 20
    }
    public static var preferOriginalQuality: Bool {
        get { flag("preferOriginalQuality") }
        set { set(newValue, "preferOriginalQuality") }
    }

    public static let alwaysSendInHDDefaultsKey = "sg.extera.alwaysSendInHD"
    public static var alwaysSendInHD: Bool {
        get { flag("alwaysSendInHD", defaultValue: true) }
        set { set(newValue, "alwaysSendInHD") }
    }
    public static var hideArchiveFolder: Bool {
        get { flag("hideArchiveFolder") }
        set { set(newValue, "hideArchiveFolder") }
    }
    public static var archiveOnPull: Bool {
        get { flag("archiveOnPull") }
        set { set(newValue, "archiveOnPull") }
    }
    public static var disableUnarchiveSwipe: Bool {
        get { flag("disableUnarchiveSwipe", defaultValue: true) }
        set { set(newValue, "disableUnarchiveSwipe") }
    }
    // Action IDs from exteraGram DoubleTapUtils, not its incoming-menu indexes.
    // -1 preserves the user's pre-existing Swiftgram double-tap behavior.
    public enum DoubleTapAction: Int, CaseIterable {
        case swiftgram = -1
        case disabled = 0
        case reaction = 1
        case reply = 2
        case copy = 3
        case forward = 4
        case edit = 5
        case save = 6
        case repeatMessage = 7
        case delete = 8
        case translate = 9
    }
    private static func doubleTapAction(_ key: String) -> DoubleTapAction {
        guard let number = UserDefaults.standard.object(forKey: "sg.extera." + key) as? NSNumber else { return .swiftgram }
        return DoubleTapAction(rawValue: number.intValue) ?? .swiftgram
    }
    private static func setDoubleTapAction(_ value: DoubleTapAction, key: String) {
        UserDefaults.standard.set(value.rawValue, forKey: "sg.extera." + key)
        NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
    }
    public static var doubleTapIncomingAction: DoubleTapAction {
        get { doubleTapAction("doubleTapAction") }
        set { setDoubleTapAction(newValue, key: "doubleTapAction") }
    }
    public static var doubleTapOutgoingAction: DoubleTapAction {
        get { doubleTapAction("doubleTapActionOutOwner") }
        set { setDoubleTapAction(newValue, key: "doubleTapActionOutOwner") }
    }
    public static var hideReactionsInPrivateChats: Bool {
        get { flag("hideReactionsInPrivateChats") }
        set { set(newValue, "hideReactionsInPrivateChats") }
    }
    public static var hideReactionsInGroups: Bool {
        get { flag("hideReactionsInGroups") }
        set { set(newValue, "hideReactionsInGroups") }
    }
    public static var hideReactionsInChannels: Bool {
        get { flag("hideReactionsInChannels") }
        set { set(newValue, "hideReactionsInChannels") }
    }
    public enum DefaultProfileTab: Int, CaseIterable {
        case standard = 0
        case media = 1
        case groupsInCommon = 2
    }
    public static var defaultProfileTab: DefaultProfileTab {
        get { DefaultProfileTab(rawValue: UserDefaults.standard.integer(forKey: "sg.extera.defaultProfileTab")) ?? .standard }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "sg.extera.defaultProfileTab")
            NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
        }
    }
    public static var cameraStabilization: Bool {
        // Keep the existing iOS default; unsupported devices still fall back to off.
        get { flag("cameraStabilization", defaultValue: true) }
        set { set(newValue, "cameraStabilization") }
    }
    public static var rememberLastUsedCamera: Bool {
        get { flag("rememberLastUsedCamera") }
        set { set(newValue, "rememberLastUsedCamera") }
    }
    public static var startWithWideAngleCamera: Bool {
        get { flag("startWithWideAngleCamera") }
        set { set(newValue, "startWithWideAngleCamera") }
    }
    public static var cameraMirrorMode: Bool {
        get { flag("cameraMirrorMode", defaultValue: true) }
        set { set(newValue, "cameraMirrorMode") }
    }
    public static var zoomSlider: Bool {
        get { flag("zoomSlider", defaultValue: true) }
        set { set(newValue, "zoomSlider") }
    }
    public static var staticZoom: Bool {
        get { flag("staticZoom") }
        set { set(newValue, "staticZoom") }
    }
    // Store whole percentages so the settings backup and the chooser use the same units.
    public static var flashWarmth: Int {
        get { flashPercentage("flashWarmth", range: 0 ... 100, fallback: 50) }
        set { if (0 ... 100).contains(newValue) { setChoice(newValue, "flashWarmth") } }
    }
    public static var flashIntensity: Int {
        get { flashPercentage("flashIntensity", range: 50 ... 100, fallback: 100) }
        set { if (50 ... 100).contains(newValue) { setChoice(newValue, "flashIntensity") } }
    }
    private static func flashPercentage(_ key: String, range: ClosedRange<Int>, fallback: Int) -> Int {
        guard let value = UserDefaults.standard.object(forKey: "sg.extera." + key) as? Int,
              range.contains(value) else { return fallback }
        return value
    }
    public static var showHistoryButton: Bool {
        get { flag("showHistoryButton") }
        set { set(newValue, "showHistoryButton") }
    }
    public static var showClearButton: Bool {
        get { flag("showClearButton", defaultValue: true) }
        set { set(newValue, "showClearButton") }
    }
    public static var pauseOnMinimizeVoice: Bool {
        get { flag("pauseOnMinimizeVoice") }
        set { set(newValue, "pauseOnMinimizeVoice") }
    }
    public static var pauseOnMinimizeRound: Bool {
        get { flag("pauseOnMinimizeRound") }
        set { set(newValue, "pauseOnMinimizeRound") }
    }
    public static var pauseOnMinimizeVideo: Bool {
        get { flag("pauseOnMinimizeVideo", defaultValue: true) }
        set { set(newValue, "pauseOnMinimizeVideo") }
    }
    public static var groupMessageMenu: Bool {
        get { flag("groupMessageMenu", defaultValue: true) }
        set { set(newValue, "groupMessageMenu") }
    }
    public static var showGenerateButton: Bool {
        get { flag("showGenerateButton", defaultValue: true) }
        set { set(newValue, "showGenerateButton") }
    }
    public static var showCopyPhotoButton: Bool {
        get { flag("showCopyPhotoButton", defaultValue: true) }
        set { set(newValue, "showCopyPhotoButton") }
    }
    public static var showRepeatMessageButton: Bool {
        get { flag("showRepeatMessageButton") }
        set { set(newValue, "showRepeatMessageButton") }
    }
    public static var showResultsBeforeVoting: Bool {
        get { flag("showResultsBeforeVoting") }
        set {
            set(newValue, "showResultsBeforeVoting")
            NotificationCenter.default.post(name: SGPollResultsPreview.settingChanged, object: nil)
        }
    }
    public static var filterZalgo: Bool {
        get { flag("filterZalgo", defaultValue: true) }
        set { set(newValue, "filterZalgo") }
    }
    public static var relativeLastSeen: Bool {
        get { flag("relativeLastSeen") }
        set { set(newValue, "relativeLastSeen") }
    }
    public static var hideActionBarStatus: Bool {
        get { flag("hideActionBarStatus") }
        set { set(newValue, "hideActionBarStatus") }
    }
    public static var replyColors: Bool {
        get { flag("replyColors", defaultValue: true) }
        set { set(newValue, "replyColors") }
    }
    public static var replyEmoji: Bool {
        get { flag("replyEmoji", defaultValue: true) }
        set { set(newValue, "replyEmoji") }
    }
    public static var replyBackground: Bool {
        get { flag("replyBackground", defaultValue: true) }
        set { set(newValue, "replyBackground") }
    }
    public static var removeMessageTail: Bool {
        get { flag("removeMessageTail") }
        set { set(newValue, "removeMessageTail") }
    }
    public static var replaceEditedWithIcon: Bool {
        get { flag("replaceEditedWithIcon") }
        set { set(newValue, "replaceEditedWithIcon") }
    }
    public static var disableGreetingSticker: Bool {
        get { flag("disableGreetingSticker") }
        set { set(newValue, "disableGreetingSticker") }
    }
    private static func flag(_ key: String, defaultValue: Bool = false) -> Bool {
        return (UserDefaults.standard.object(forKey: "sg.extera." + key) as? Bool) ?? defaultValue
    }
    private static func set(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: "sg.extera." + key)
        NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
    }
    public static var hideShareButton: Bool {
        get { flag("hideShareButton") }
        set { set(newValue, "hideShareButton") }
    }
    public static var hideEditedLabel: Bool {
        get { flag("hideEditedLabel") }
        set { set(newValue, "hideEditedLabel") }
    }
    public static var disableNumberRounding: Bool {
        get { flag("disableNumberRounding") }
        set { set(newValue, "disableNumberRounding") }
    }
    public static var inAppVibration: Bool {
        get { flag("inAppVibration", defaultValue: true) }
        set { set(newValue, "inAppVibration") }
    }
    public static var hideKeyboardOnScroll: Bool {
        get { flag("hideKeyboardOnScroll") }
        set { set(newValue, "hideKeyboardOnScroll") }
    }
    public static var addCommaAfterMention: Bool {
        get { flag("addCommaAfterMention") }
        set { set(newValue, "addCommaAfterMention") }
    }
    public static var senderMiniAvatars: Bool {
        get { flag("senderMiniAvatars", defaultValue: true) }
        set { set(newValue, "senderMiniAvatars") }
    }
    public static var disableMarkdown: Bool {
        get { flag("disableMarkdown") }
        set { set(newValue, "disableMarkdown") }
    }
    public static let doubleTapSeekChoices = [5, 10, 15, 30]
    public static var doubleTapSeekSeconds: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "sg.extera.doubleTapSeekSeconds")
            return doubleTapSeekChoices.contains(value) ? value : 15
        }
        set {
            guard doubleTapSeekChoices.contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: "sg.extera.doubleTapSeekSeconds")
            NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
        }
    }
}
