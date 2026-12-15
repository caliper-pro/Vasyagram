import Foundation
import SGSimpleSettings

struct SGExteraChoice {
    private var labels: (ru: [String], en: [String])? = nil
    private static func preset(_ key: String, _ section: String, _ ru: String, _ en: String, _ russian: [String], _ english: [String], values: [Int]? = nil) -> Self {
        let ids = values ?? Array(english.indices)
        precondition(ids.count == russian.count && ids.count == english.count)
        let path = "sg.extera." + key
        return Self(labels: (russian, english), key: key, section: section, ru: ru, en: en, values: ids, read: {
            let value = UserDefaults.standard.integer(forKey: path)
            if key == "tabletLeftFraction", (25 ... 60).contains(value) { return value }
            return ids.contains(value) ? value : ids[0]
        }, write: { value in
            guard ids.contains(value) || (key == "tabletLeftFraction" && (25 ... 60).contains(value)) else { return }
            UserDefaults.standard.set(value, forKey: path)
            if key == "tabletMode" || key == "tabletLeftFraction" {
                NotificationCenter.default.post(name: Notification.Name("sg.tabletLayoutChanged"), object: nil)
            }
        })
    }
    let key: String
    let section: String
    let ru: String
    let en: String
    let values: [Int]
    let read: () -> Int
    let write: (Int) -> Void
    func title(for value: Int, russian: Bool = false) -> String {
        if key == "tabletLeftFraction", value != 0 { return "\(value)%" }
        if let labels, let index = values.firstIndex(of: value) { return (russian ? labels.ru : labels.en)[index] }
        if key == "inlineAngleUnit" {
            return value == SGInlineResults.AngleUnit.radians.rawValue ? (russian ? "Радианы" : "Radians") : (russian ? "Градусы" : "Degrees")
        }
        if key == "inlineMeasureSystem" {
            let labels = russian ? ["Автоматически", "Метрическая", "Имперская"] : ["Automatic", "Metric", "Imperial"]
            return labels.indices.contains(value) ? labels[value] : labels[0]
        }
        if key == "videoMessagesCamera" {
            let labels = russian ? ["Фронтальная", "Задняя", "Спрашивать"] : ["Front", "Rear", "Ask every time"]
            return labels.indices.contains(value) ? labels[value] : (russian ? "Настройка Swiftgram" : "Swiftgram setting")
        }
        if key == "flashWarmth" {
            switch value {
            case 0: return russian ? "Холодная" : "Cool"
            case 50: return russian ? "Белая" : "White"
            case 100: return russian ? "Тёплая" : "Warm"
            default: return "\(value)%"
            }
        }
        if key == "stickerTimeMode" {
            let labels = russian ? ["Обычное положение", "Сбоку", "Скрыто"] : ["Default position", "Beside sticker", "Hidden"]
            return labels.indices.contains(value) ? labels[value] : (russian ? "Настройка Swiftgram" : "Swiftgram setting")
        }
        if key == "doubleTapAction" || key == "doubleTapActionOutOwner" {
            let labels = russian
                ? ["Отключено", "Реакция", "Ответить", "Копировать", "Переслать", "Изменить", "В избранное", "Повторить", "Удалить", "Перевести"]
                : ["Disabled", "Reaction", "Reply", "Copy", "Forward", "Edit", "Save to Saved Messages", "Repeat", "Delete", "Translate"]
            return labels.indices.contains(value) ? labels[value] : (russian ? "Настройка Swiftgram" : "Swiftgram setting")
        }
        if key == "defaultProfileTab" {
            let labels = russian ? ["По умолчанию", "Медиа", "Общие группы"] : ["Default", "Media", "Groups in common"]
            return labels.indices.contains(value) ? labels[value] : labels[0]
        }
        return key == "stickerSize" || key == "flashIntensity" ? "\(value)%" : String(value)
    }
    func accepts(_ value: Int) -> Bool {
        if key == "tabletLeftFraction" { return value == 0 || (25 ... 60).contains(value) }
        // Swiftgram's slider can store any whole percentage, not just these presets.
        if key == "stickerSize" || key == "flashWarmth" { return (0 ... 100).contains(value) }
        if key == "flashIntensity" { return (50 ... 100).contains(value) }
        return values.contains(value)
    }
    static let all: [SGExteraChoice] = [
        preset("tabletMode", "appearance", "Две колонки от 640 пт", "Two columns from 640 pt", ["Авто", "Включить", "Выключить"], ["Automatic", "On", "Off"]),
        preset("tabletLeftFraction", "appearance", "Ширина списка чатов", "Chat list width", ["Авто", "25%", "30%", "35%", "40%", "45%", "50%", "55%", "60%"], ["Auto", "25%", "30%", "35%", "40%", "45%", "50%", "55%", "60%"], values: [0, 25, 30, 35, 40, 45, 50, 55, 60]),
        preset("predictiveBackIntensity", "appearance", "Параллакс при свайпе назад", "Back swipe parallax", ["Обычный", "Выкл.", "Слабый", "Сильный", "Максимум"], ["Normal", "Off", "Low", "High", "Maximum"]),
        preset("transitionAnimation", "appearance", "Переходы между экранами", "Screen transitions", ["Системные", "Пружина", "Быстрые"], ["System", "Spring", "Fast"]),
        preset("cameraType", "media", "Камера в чатах", "Chat camera", ["Авто", "Классическая", "Новая"], ["Automatic", "Classic", "Modern"]),
        preset("iconPack", "appearance", "Значки разделов Vasyagram", "Vasyagram section icons", ["Обычные", "Заливка", "В круге"], ["Regular", "Filled", "Circled"]),
        preset("customThemes", "appearance", "Тема разделов Vasyagram", "Vasyagram settings theme", ["Системная", "Светлая", "Тёмная"], ["System", "Light", "Dark"]),
        preset("eventType", "appearance", "Сезонный значок Vasyagram", "Seasonal Vasyagram icon", ["Обычный", "Зима", "Праздник"], ["Default", "Winter", "Celebration"]),
        preset("avatarCorners", "appearance", "Углы аватаров", "Avatar corners", ["По умолчанию", "Квадрат", "7", "14", "21", "Круг"], ["Default", "Square", "7", "14", "21", "Circle"], values: [0, 1, 7, 14, 21, 28]),
        preset("sectionRadius", "appearance", "Радиус секций", "Section radius", ["Системный", "0", "8", "16", "24"], ["System", "0", "8", "16", "24"], values: [0, 1, 8, 16, 24]),
        preset("dividerStyle", "appearance", "Разделители", "Dividers", ["Линии", "Скрытые", "Сегменты"], ["Lines", "Hidden", "Segments"]),
        preset("titleText", "dialogs", "Заголовок", "Title", ["Чаты", "Vasyagram", "Имя пользователя", "Имя"], ["Chats", "Vasyagram", "Username", "First name"]),
        preset("tabIcons", "dialogs", "Вкладки папок", "Folder tabs", ["Названия", "Значки и названия", "Значки"], ["Titles", "Icons and titles", "Icons"]),
        preset("tabCounterMode", "dialogs", "Счётчики папок", "Folder badges", ["Все", "Со звуком", "Скрыть"], ["All", "Unmuted", "Hidden"]),
        preset("glassOutlineStyle", "appearance", "Контур стекла после перезапуска", "Glass outline after restart", ["Блик", "Сплошной", "Скрытый"], ["Glare", "Solid", "Hidden"]),
        preset("headerBlurStyle", "appearance", "Фон заголовка", "Header blur", ["По умолчанию", "Размытие", "Затухание"], ["Default", "Blur", "Fade"]),
        preset("stickerShape", "chats", "Форма стикеров", "Sticker shape", ["По умолчанию", "Квадрат", "Круг", "Как сообщение"], ["Default", "Square", "Circle", "Message"]),
        preset("swipeActions", "chats", "Смахивание сообщения", "Message swipe", ["Ответить", "Копировать", "Переслать", "Перевести", "Ответ • Копия • Перевод", "Ответ • Пересылка • Избранное"], ["Reply", "Copy", "Forward", "Translate", "Reply • Copy • Translate", "Reply • Forward • Save"]),
        preset("bottomButton", "chats", "Кнопка в канале", "Channel button", ["По умолчанию", "Уведомления", "Обсуждение", "Скрыть"], ["Default", "Notifications", "Discussion", "Hide"]),
        preset("playerMode", "player", "При открытии", "Open player to", ["По умолчанию", "Обложка", "Текст", "Очередь"], ["Default", "Cover", "Lyrics", "Queue"]),
        preset("lyricsProviders", "player", "Источник текстов", "Lyrics provider", ["LRCLIB", "LRC Mux", "LRCLIB → LRC Mux"], ["LRCLIB", "LRC Mux", "LRCLIB → LRC Mux"]),
        preset("lyricsProgress", "player", "Подсветка текста", "Lyrics progress", ["Строка", "Заливка", "Без подсветки"], ["Line", "Fill", "Off"]),
        preset("lyricsSubtitle", "player", "Подстрочник", "Lyrics subtitle", ["Следующая строка", "Предыдущая строка", "Скрыть"], ["Next line", "Previous line", "Hide"]),
        preset("doNotUseProxy", "network", "Прямое подключение без прокси", "Connect directly without proxy", ["Никогда", "Мобильная сеть", "Wi-Fi", "Обе сети"], ["Never", "Cellular", "Wi-Fi", "Both networks"], values: [0, 2, 4, 6]),
        .init(key: "inlineAngleUnit", section: "inline", ru: "Единицы угла", en: "Angle units", values: SGInlineResults.AngleUnit.allCases.map { $0.rawValue }, read: { SGExteraSettings.inlineAngleUnit.rawValue }, write: { if let value = SGInlineResults.AngleUnit(rawValue: $0) { SGExteraSettings.inlineAngleUnit = value } }),
        .init(key: "inlineMeasureSystem", section: "inline", ru: "Система мер", en: "Measurement system", values: SGInlineResults.MeasureSystem.allCases.map { $0.rawValue }, read: { SGExteraSettings.inlineMeasureSystem.rawValue }, write: { if let value = SGInlineResults.MeasureSystem(rawValue: $0) { SGExteraSettings.inlineMeasureSystem = value } }),
        .init(key: "videoMessagesCamera", section: "media", ru: "Камера кружков", en: "Video-message camera", values: SGExteraSettings.VideoMessagesCamera.allCases.map { $0.rawValue }, read: { SGExteraSettings.videoMessagesCamera.rawValue }, write: { if let value = SGExteraSettings.VideoMessagesCamera(rawValue: $0) { SGExteraSettings.videoMessagesCamera = value } }),
        .init(key: "flashWarmth", section: "media", ru: "Кружки: теплота вспышки", en: "Video messages: flash warmth", values: [0, 25, 50, 75, 100], read: { SGExteraSettings.flashWarmth }, write: { SGExteraSettings.flashWarmth = $0 }),
        .init(key: "flashIntensity", section: "media", ru: "Кружки: яркость вспышки", en: "Video messages: flash intensity", values: [50, 60, 70, 80, 90, 100], read: { SGExteraSettings.flashIntensity }, write: { SGExteraSettings.flashIntensity = $0 }),
        .init(key: "stickerTimeMode", section: "chats", ru: "Время на стикерах: режим", en: "Sticker timestamp mode", values: SGExteraSettings.StickerTimeMode.allCases.map { $0.rawValue }, read: { SGExteraSettings.stickerTimeMode.rawValue }, write: { if let value = SGExteraSettings.StickerTimeMode(rawValue: $0) { SGExteraSettings.stickerTimeMode = value } }),
        .init(key: "doubleTapAction", section: "chats", ru: "Двойное нажатие: входящие", en: "Double tap: incoming", values: SGExteraSettings.DoubleTapAction.allCases.filter { $0 != .edit }.map { $0.rawValue }, read: { SGExteraSettings.doubleTapIncomingAction.rawValue }, write: { if let value = SGExteraSettings.DoubleTapAction(rawValue: $0) { SGExteraSettings.doubleTapIncomingAction = value } }),
        .init(key: "doubleTapActionOutOwner", section: "chats", ru: "Двойное нажатие: свои сообщения", en: "Double tap: own messages", values: SGExteraSettings.DoubleTapAction.allCases.map { $0.rawValue }, read: { SGExteraSettings.doubleTapOutgoingAction.rawValue }, write: { if let value = SGExteraSettings.DoubleTapAction(rawValue: $0) { SGExteraSettings.doubleTapOutgoingAction = value } }),
        .init(key: "defaultProfileTab", section: "profile", ru: "Начальная вкладка профиля", en: "Default profile tab", values: SGExteraSettings.DefaultProfileTab.allCases.map { $0.rawValue }, read: { SGExteraSettings.defaultProfileTab.rawValue }, write: { if let value = SGExteraSettings.DefaultProfileTab(rawValue: $0) { SGExteraSettings.defaultProfileTab = value } }),
        .init(key: "stickerSize", section: "media", ru: "Размер стикеров", en: "Sticker size", values: [25, 50, 75, 100], read: { Int(SGSimpleSettings.shared.stickerSize) }, write: { if (0 ... 100).contains($0) { SGSimpleSettings.shared.stickerSize = Int32($0) } }),
        .init(key: "doubleTapSeekSeconds", section: "media", ru: "Перемотка двойным нажатием (сек.)", en: "Double-tap seek (seconds)", values: SGExteraSettings.doubleTapSeekChoices, read: { SGExteraSettings.doubleTapSeekSeconds }, write: { SGExteraSettings.doubleTapSeekSeconds = $0 }),
    ]
}

struct SGExteraStringChoice {
    let key: String
    let section: String
    let ru: String
    let en: String
    let values: [String]
    let read: () -> String
    let write: (String) -> Void
    func title(for value: String, russian: Bool = false) -> String {
        guard !value.isEmpty else { return russian ? "Автоматически" : "Automatic" }
        let locale = Locale(identifier: russian ? "ru_RU" : "en_US")
        return "\(value) — \(locale.localizedString(forCurrencyCode: value) ?? value)"
    }
    func accepts(_ value: String) -> Bool { values.contains(value) }
    static let all: [SGExteraStringChoice] = [
        .init(key: "recognitionLanguage", section: "speech", ru: "Язык распознавания", en: "Recognition language", values: SGSpeechSettings.languages, read: { SGSpeechSettings.recognitionLanguage }, write: { SGSpeechSettings.recognitionLanguage = $0 }),
        .init(key: "inlineTargetCurrency", section: "inline", ru: "Целевая валюта", en: "Target currency", values: SGExteraSettings.inlineTargetCurrencyChoices, read: { SGExteraSettings.inlineTargetCurrency }, write: { SGExteraSettings.inlineTargetCurrency = $0 })
    ]
}

struct SGExteraOption {
    var isGoogleConsent: Bool { key == "useGoogleCrashlytics" || key == "useGoogleAnalytics" }
    private static func toggle(_ key: String, _ section: String, _ ru: String, _ en: String, defaultValue: Bool = false) -> Self {
        let path = "sg.extera." + key
        return Self(key: key, section: section, ru: ru, en: en, read: { UserDefaults.standard.object(forKey: path) as? Bool ?? defaultValue }, write: { UserDefaults.standard.set($0, forKey: path) })
    }
    let key: String
    let section: String
    let ru: String
    let en: String
    let read: () -> Bool
    let write: (Bool) -> Void
    static let all: [SGExteraOption] = [
        toggle("useSystemIconShape", "appearance", "Системная форма в предпросмотре значков", "System shape in app icon previews", defaultValue: true),
        toggle("navigationDrawer", "appearance", "Боковое меню от левого края во вкладках", "Swipe from the left edge for the tab menu"),
        toggle("useGoogleCrashlytics", "network", "Отправлять отчёты о сбоях в Google Crashlytics", "Send crash reports to Google Crashlytics"),
        toggle("useGoogleAnalytics", "network", "Отправлять статистику использования в Google Analytics", "Send usage statistics to Google Analytics"),
        toggle("immersiveDrawerAnimation", "appearance", "Плавное открытие разделов Vasyagram", "Fade between Vasyagram sections"),
        .init(key: "hideAllChats", section: "dialogs", ru: "Скрыть «Все чаты»", en: "Hide All Chats", read: { SGSimpleSettings.shared.allChatsHidden }, write: { SGSimpleSettings.shared.allChatsHidden = $0 }),
        toggle("singleCornerRadius", "appearance", "Одинаковые углы форумов и чатов", "Match forum and chat corners"),
        toggle("centerTitle", "dialogs", "Заголовок по центру", "Center title"),
        toggle("hideFloatingButton", "dialogs", "Скрыть кнопку создания чата", "Hide compose button"),
        toggle("hideDialogsSearchBar", "dialogs", "Скрыть строку поиска", "Hide search bar"),
        toggle("squareFab", "dialogs", "Квадратная кнопка создания", "Square compose button"),
        toggle("newFabStyle", "dialogs", "Плавающая кнопка создания", "Floating compose button"),
        toggle("newLoadingStyle", "appearance", "Индикатор загрузки iOS", "iOS loading indicator"),
        toggle("newSliderStyle", "appearance", "Контрастные ползунки", "High contrast sliders"),
        toggle("newSwitchStyle", "appearance", "Метки переключателей", "Switch labels"),
        toggle("newChatHeaderStyle", "appearance", "Крупный заголовок чата", "Large chat title"),
        toggle("newNavigationBarStyle", "appearance", "Компактная навигация", "Compact navigation"),
        toggle("newProfileActionsStyle", "profile", "Скруглённые действия", "Rounded profile actions"),
        toggle("useSystemFonts", "appearance", "Системный шрифт", "System font"),
        toggle("gooeyAvatarAnimation", "profile", "Пружинящая анимация аватара", "Spring avatar animation"),
        toggle("glassMessageMenu", "menu", "Стеклянное меню сообщений", "Glass message menu"),
        toggle("swipeActionsLoop", "chats", "Повторять действия при смахивании", "Loop swipe actions"),
        toggle("swipeActionsReversed", "chats", "Обратный порядок действий", "Reverse action order"),
        toggle("quickAdminShortcuts", "chats", "Быстрые действия администратора", "Quick admin shortcuts"),
        toggle("enableAdBlock", "network", "Блокировать рекламу в браузере", "Block browser ads"),
        toggle("disableNotificationDelay", "network", "Мгновенный показ баннеров в приложении", "Show in-app banners instantly"),
        toggle("newPlayerStyle", "player", "Обновлённый плеер", "Restyled player"),
        toggle("playerCoverColors", "player", "Цвета обложки", "Cover colors"),
        toggle("playerMiniCoverColors", "player", "Цвета обложки в мини-плеере", "Mini player cover colors"),
        toggle("lyricsOnline", "player", "Искать тексты онлайн", "Look up lyrics online"),
        toggle("playerMotionCovers", "player", "Анимированные обложки", "Motion covers"),
        toggle("playerSpotifyCanvas", "player", "Spotify Canvas из файла MP4", "Spotify Canvas from MP4"),
        toggle("playerYandexCanvas", "player", "Яндекс Canvas из файла MP4", "Yandex Canvas from MP4"),
        toggle("checkAppUpdates", "network", "Проверять сборки GitHub раз в сутки", "Check GitHub builds daily"),
        toggle("pluginsPySdkAutoUpdate", "plugins", "Проверять обновления SDK iOS на GitHub", "Check GitHub for iOS SDK updates"),
        toggle("pluginsPySdkBetaVersions", "plugins", "Учитывать изменения SDK до сборки", "Include unbuilt SDK changes"),
        toggle("playerRhythmBackground", "player", "Пульсация фона", "Pulsing background"),
        toggle("playerParticles", "player", "Частицы", "Particles"),
        toggle("playerSpeedPitch", "player", "Менять тон со скоростью", "Change pitch with speed"),
        toggle("pluginsDevMode", "plugins", "Режим разработчика", "Developer mode"),
        toggle("pluginsUnknownSources", "plugins", "Разрешить сторонние скрипты", "Allow third-party scripts", defaultValue: true),
        toggle("customSavePath", "export", "Запоминать папку экспорта истории", "Remember history export folder"),
        toggle("pluginsStaticAnalysis", "plugins", "Анализ скриптов при импорте", "Analyze scripts on import", defaultValue: true),
        .init(key: "postprocessingWithAi", section: "speech", ru: "Пунктуация с Apple Intelligence", en: "Punctuation with Apple Intelligence", read: { SGSpeechSettings.postprocessingWithAi }, write: { SGSpeechSettings.postprocessingWithAi = $0 }),
        .init(key: "telegramAiEditor", section: "chats", ru: "ИИ-редактор Telegram", en: "Telegram AI editor", read: { SGExteraSettings.telegramAiEditor }, write: { SGExteraSettings.telegramAiEditor = $0 }),
        .init(key: "telegramAiSummaries", section: "chats", ru: "Пересказ сообщений", en: "Message summaries", read: { SGExteraSettings.telegramAiSummaries }, write: { SGExteraSettings.telegramAiSummaries = $0 }),
        .init(key: "telegramAiInstantViewSummaries", section: "chats", ru: "Пересказ постов с Instant View", en: "Summaries of posts with Instant View", read: { SGExteraSettings.telegramAiInstantViewSummaries }, write: { SGExteraSettings.telegramAiInstantViewSummaries = $0 }),
        .init(key: "autoRunWidgets", section: "chats", ru: "Автозапуск виджетов в сообщениях", en: "Run message widgets automatically", read: { SGExteraSettings.autoRunWidgets }, write: { SGExteraSettings.autoRunWidgets = $0 }),
        .init(key: "showFeedTab", section: "feed", ru: "Лента каналов", en: "Channel feed tab", read: { SGLocalFeedSettings.showTab }, write: { SGLocalFeedSettings.showTab = $0 }),
        .init(key: "showFeedUnreadCounter", section: "feed", ru: "Счётчик непрочитанных постов", en: "Unread post count", read: { SGLocalFeedSettings.showUnreadCounter }, write: { SGLocalFeedSettings.showUnreadCounter = $0 }),
        .init(key: "widePostsInFeed", section: "feed", ru: "Широкие посты", en: "Wide posts", read: { SGLocalFeedSettings.widePosts }, write: { SGLocalFeedSettings.widePosts = $0 }),
        .init(key: "inlineResults", section: "inline", ru: "Подсказки при вводе", en: "Inline results", read: { SGExteraSettings.inlineResults }, write: { SGExteraSettings.inlineResults = $0 }),
        .init(key: "inlineMathResult", section: "inline", ru: "Калькулятор", en: "Calculator", read: { SGExteraSettings.inlineMathResult }, write: { SGExteraSettings.inlineMathResult = $0 }),
        .init(key: "inlineCurrencyRates", section: "inline", ru: "Конвертация валют", en: "Currency conversion", read: { SGExteraSettings.inlineCurrencyRates }, write: { SGExteraSettings.inlineCurrencyRates = $0 }),
        .init(key: "inlineUnitConversion", section: "inline", ru: "Конвертация единиц", en: "Unit conversion", read: { SGExteraSettings.inlineUnitConversion }, write: { SGExteraSettings.inlineUnitConversion = $0 }),
        .init(key: "inlineTimeZones", section: "inline", ru: "Часовые пояса", en: "Time zones", read: { SGExteraSettings.inlineTimeZones }, write: { SGExteraSettings.inlineTimeZones = $0 }),
        .init(key: "inlineDigitGrouping", section: "inline", ru: "Группировка разрядов", en: "Group digits", read: { SGExteraSettings.inlineDigitGrouping }, write: { SGExteraSettings.inlineDigitGrouping = $0 }),
        .init(key: "extendedFramesPerSecond", section: "media", ru: "Кружки: до 60 FPS", en: "Video messages: up to 60 FPS", read: { SGPrivacySettings.videoNotes60FPS }, write: { SGPrivacySettings.videoNotes60FPS = $0 }),
        .init(key: "showOnlineStatus", section: "chats", ru: "Онлайн-индикатор у аватара автора", en: "Online dot on message author avatars", read: { SGExteraSettings.showOnlineStatus }, write: { SGExteraSettings.showOnlineStatus = $0 }),
        .init(key: "showForwardsCount", section: "chats", ru: "Число пересылок рядом со временем", en: "Forward count beside message time", read: { SGExteraSettings.showForwardsCount }, write: { SGExteraSettings.showForwardsCount = $0 }),
        .init(key: "unmuteWithVolumeButtons", section: "media", ru: "Кнопки громкости: звук видео в галерее", en: "Volume buttons unmute gallery video", read: { SGExteraSettings.unmuteWithVolumeButtons }, write: { SGExteraSettings.unmuteWithVolumeButtons = $0 }),
        .init(key: "preferOriginalQuality", section: "media", ru: "Видео в галерее: предпочитать оригинал", en: "Gallery videos: prefer original quality", read: { SGExteraSettings.preferOriginalQuality }, write: { SGExteraSettings.preferOriginalQuality = $0 }),
        .init(key: "swipeToPip", section: "media", ru: "Свайп вверх: видео в окне", en: "Swipe up for picture in picture", read: { SGSimpleSettings.shared.videoPIPSwipeDirection == SGSimpleSettings.VideoPIPSwipeDirection.up.rawValue }, write: { SGSimpleSettings.shared.videoPIPSwipeDirection = $0 ? SGSimpleSettings.VideoPIPSwipeDirection.up.rawValue : SGSimpleSettings.VideoPIPSwipeDirection.none.rawValue }),
        .init(key: "unlimitedRecentStickers", section: "chats", ru: "Недавние стикеры без лимита 20", en: "Recent stickers without the 20-item limit", read: { SGExteraSettings.unlimitedRecentStickers }, write: { SGExteraSettings.unlimitedRecentStickers = $0 }),
        .init(key: "alwaysSendInHD", section: "media", ru: "Фото: HD по умолчанию", en: "Photos: HD by default", read: { SGExteraSettings.alwaysSendInHD }, write: { SGExteraSettings.alwaysSendInHD = $0 }),
        .init(key: "hideArchiveFolder", section: "chats", ru: "Скрыть строку архива", en: "Hide archive folder", read: { SGExteraSettings.hideArchiveFolder }, write: { SGExteraSettings.hideArchiveFolder = $0 }),
        .init(key: "archiveOnPull", section: "chats", ru: "Открывать архив вытягиванием списка", en: "Open archive on pull", read: { SGExteraSettings.archiveOnPull }, write: { SGExteraSettings.archiveOnPull = $0 }),
        .init(key: "disableUnarchiveSwipe", section: "chats", ru: "Запретить извлечение из архива свайпом", en: "Disable swipe to unarchive", read: { SGExteraSettings.disableUnarchiveSwipe }, write: { SGExteraSettings.disableUnarchiveSwipe = $0 }),
        .init(key: "hideReactionsInPrivateChats", section: "chats", ru: "Скрывать реакции в личных чатах", en: "Hide reactions in private chats", read: { SGExteraSettings.hideReactionsInPrivateChats }, write: { SGExteraSettings.hideReactionsInPrivateChats = $0 }),
        .init(key: "hideReactionsInGroups", section: "chats", ru: "Скрывать реакции в группах", en: "Hide reactions in groups", read: { SGExteraSettings.hideReactionsInGroups }, write: { SGExteraSettings.hideReactionsInGroups = $0 }),
        .init(key: "hideReactionsInChannels", section: "chats", ru: "Скрывать реакции в каналах", en: "Hide reactions in channels", read: { SGExteraSettings.hideReactionsInChannels }, write: { SGExteraSettings.hideReactionsInChannels = $0 }),
        .init(key: "cameraStabilization", section: "media", ru: "Стабилизация камеры", en: "Camera stabilization", read: { SGExteraSettings.cameraStabilization }, write: { SGExteraSettings.cameraStabilization = $0 }),
        .init(key: "cameraMirrorMode", section: "media", ru: "Кружки: зеркальные селфи", en: "Video messages: mirror selfies", read: { SGExteraSettings.cameraMirrorMode }, write: { SGExteraSettings.cameraMirrorMode = $0 }),
        .init(key: "zoomSlider", section: "media", ru: "Кружки: ползунок зума", en: "Video messages: zoom slider", read: { SGExteraSettings.zoomSlider }, write: { SGExteraSettings.zoomSlider = $0 }),
        .init(key: "staticZoom", section: "media", ru: "Сохранять зум после щипка", en: "Keep zoom after pinching", read: { SGExteraSettings.staticZoom }, write: { SGExteraSettings.staticZoom = $0 }),
        .init(key: "rememberLastUsedCamera", section: "media", ru: "Запоминать камеру кружков", en: "Remember video-message camera", read: { SGExteraSettings.rememberLastUsedCamera }, write: { SGExteraSettings.rememberLastUsedCamera = $0 }),
        .init(key: "startWithWideAngleCamera", section: "media", ru: "Кружки с ультраширокой камеры", en: "Start video messages with ultra-wide camera", read: { SGExteraSettings.startWithWideAngleCamera }, write: { SGExteraSettings.startWithWideAngleCamera = $0 }),
        .init(key: "showHistoryButton", section: "menu", ru: "История сообщений автора", en: "Sender message history", read: { SGExteraSettings.showHistoryButton }, write: { SGExteraSettings.showHistoryButton = $0 }),
        .init(key: "showClearButton", section: "menu", ru: "Очистить кэш медиа сообщения", en: "Clear message media cache", read: { SGExteraSettings.showClearButton }, write: { SGExteraSettings.showClearButton = $0 }),
        .init(key: "pauseOnMinimizeVoice", section: "media", ru: "Пауза голосовых при сворачивании", en: "Pause voice messages in background", read: { SGExteraSettings.pauseOnMinimizeVoice }, write: { SGExteraSettings.pauseOnMinimizeVoice = $0 }),
        .init(key: "pauseOnMinimizeRound", section: "media", ru: "Пауза кружков при сворачивании", en: "Pause video messages in background", read: { SGExteraSettings.pauseOnMinimizeRound }, write: { SGExteraSettings.pauseOnMinimizeRound = $0 }),
        .init(key: "pauseOnMinimizeVideo", section: "media", ru: "Пауза видео при сворачивании (включая PiP)", en: "Pause videos in background (including PiP)", read: { SGExteraSettings.pauseOnMinimizeVideo }, write: { SGExteraSettings.pauseOnMinimizeVideo = $0 }),
        .init(key: "groupMessageMenu", section: "menu", ru: "Группировать действия", en: "Group message actions", read: { SGExteraSettings.groupMessageMenu }, write: { SGExteraSettings.groupMessageMenu = $0 }),
        .init(key: "showGenerateButton", section: "menu", ru: "Генерация на устройстве", en: "Generate on device", read: { SGExteraSettings.showGenerateButton }, write: { SGExteraSettings.showGenerateButton = $0 }),
        .init(key: "showCopyPhotoButton", section: "menu", ru: "Копировать фото", en: "Copy photo", read: { SGExteraSettings.showCopyPhotoButton }, write: { SGExteraSettings.showCopyPhotoButton = $0 }),
        .init(key: "showRepeatMessageButton", section: "menu", ru: "Повторить сообщение", en: "Repeat message", read: { SGExteraSettings.showRepeatMessageButton }, write: { SGExteraSettings.showRepeatMessageButton = $0 }),
        .init(key: "messageExportWatermark", section: "export", ru: "Водяной знак Vasyagram", en: "Vasyagram watermark", read: { SGExteraSettings.messageExportWatermark }, write: { SGExteraSettings.messageExportWatermark = $0 }),
        .init(key: "messageExportSource", section: "export", ru: "Название канала", en: "Channel name", read: { SGExteraSettings.messageExportSource }, write: { SGExteraSettings.messageExportSource = $0 }),
        .init(key: "messageExportAuthors", section: "export", ru: "Имена авторов", en: "Author names", read: { SGExteraSettings.messageExportAuthors }, write: { SGExteraSettings.messageExportAuthors = $0 }),
        .init(key: "messageExportTime", section: "export", ru: "Время сообщений", en: "Message times", read: { SGExteraSettings.messageExportTime }, write: { SGExteraSettings.messageExportTime = $0 }),
        .init(key: "showResultsBeforeVoting", section: "chats", ru: "Показывать результаты опроса до голосования", en: "Preview poll results before voting", read: { SGExteraSettings.showResultsBeforeVoting }, write: { SGExteraSettings.showResultsBeforeVoting = $0 }),
        .init(key: "pluginsSafeMode", section: "plugins", ru: "Приостановить все плагины", en: "Pause all plugins", read: { SGPluginStore.shared.safeMode }, write: { SGPluginStore.shared.safeMode = $0 }),
        .init(key: "pluginsCompactView", section: "plugins", ru: "Компактный список плагинов", en: "Compact plugin list", read: { SGPluginStore.shared.compactView }, write: { SGPluginStore.shared.compactView = $0 }),
        .init(key: "filterZalgo", section: "appearance", ru: "Фильтр Zalgo при отображении текста", en: "Filter Zalgo in displayed text", read: { SGExteraSettings.filterZalgo }, write: { SGExteraSettings.filterZalgo = $0 }),
        .init(key: "relativeLastSeen", section: "profile", ru: "Последний визит: сколько времени назад", en: "Relative last seen within 24 hours", read: { SGExteraSettings.relativeLastSeen }, write: { SGExteraSettings.relativeLastSeen = $0 }),
        .init(key: "hideActionBarStatus", section: "appearance", ru: "Скрыть статус в заголовке чата", en: "Hide chat header status", read: { SGExteraSettings.hideActionBarStatus }, write: { SGExteraSettings.hideActionBarStatus = $0 }),
        .init(key: "replyColors", section: "chats", ru: "Цвета авторов в ответах", en: "Author colors in replies", read: { SGExteraSettings.replyColors }, write: { SGExteraSettings.replyColors = $0 }),
        .init(key: "replyEmoji", section: "chats", ru: "Узор эмодзи в ответах", en: "Emoji patterns in replies", read: { SGExteraSettings.replyEmoji }, write: { SGExteraSettings.replyEmoji = $0 }),
        .init(key: "replyBackground", section: "chats", ru: "Фон ответов", en: "Reply background", read: { SGExteraSettings.replyBackground }, write: { SGExteraSettings.replyBackground = $0 }),
        .init(key: "removeMessageTail", section: "appearance", ru: "Убрать хвостики сообщений", en: "Remove message tails", read: { SGExteraSettings.removeMessageTail }, write: { SGExteraSettings.removeMessageTail = $0 }),
        .init(key: "replaceEditedWithIcon", section: "appearance", ru: "Значок вместо пометки изменения", en: "Edited icon instead of label", read: { SGExteraSettings.replaceEditedWithIcon }, write: { SGExteraSettings.replaceEditedWithIcon = $0 }),
        .init(key: "disableGreetingSticker", section: "chats", ru: "Без приветственного стикера", en: "Disable greeting sticker", read: { SGExteraSettings.disableGreetingSticker }, write: { SGExteraSettings.disableGreetingSticker = $0 }),
        .init(key: "uploadSpeedBoost", section: "media", ru: "Ускорение загрузки файлов", en: "Upload speed boost", read: { SGSimpleSettings.shared.uploadSpeedBoost }, write: { SGSimpleSettings.shared.uploadSpeedBoost = $0 }),
        .init(key: "forceSnow", section: "appearance", ru: "Снег в интерфейсе", en: "Interface snow", read: { SGSimpleSettings.shared.nyStyle == SGSimpleSettings.NYStyle.snow.rawValue }, write: { SGSimpleSettings.shared.nyStyle = $0 ? SGSimpleSettings.NYStyle.snow.rawValue : SGSimpleSettings.NYStyle.default.rawValue }),
        .init(key: "senderMiniAvatars", section: "chats", ru: "Аватары авторов у сообщений", en: "Sender avatars beside messages", read: { SGExteraSettings.senderMiniAvatars }, write: { SGExteraSettings.senderMiniAvatars = $0 }),
        .init(key: "disableMarkdown", section: "chats", ru: "Не преобразовывать Markdown при отправке", en: "Do not convert typed Markdown on send", read: { SGExteraSettings.disableMarkdown }, write: { SGExteraSettings.disableMarkdown = $0 }),
        .init(key: "disableNumberRounding", section: "appearance", ru: "Числа без сокращений K/M", en: "Full counts without K/M", read: { SGExteraSettings.disableNumberRounding }, write: { SGExteraSettings.disableNumberRounding = $0 }),
        .init(key: "inAppVibration", section: "appearance", ru: "Виброотклик интерфейса", en: "Interface haptic feedback", read: { SGExteraSettings.inAppVibration }, write: { SGExteraSettings.inAppVibration = $0 }),
        .init(key: "hideKeyboardOnScroll", section: "chats", ru: "Убирать клавиатуру при прокрутке", en: "Dismiss keyboard on scroll", read: { SGExteraSettings.hideKeyboardOnScroll }, write: { SGExteraSettings.hideKeyboardOnScroll = $0 }),
        .init(key: "addCommaAfterMention", section: "chats", ru: "Запятая после вставки упоминания", en: "Comma after inserted mention", read: { SGExteraSettings.addCommaAfterMention }, write: { SGExteraSettings.addCommaAfterMention = $0 }),
        .init(key: "compactChatList", section: "appearance", ru: "Компактные чаты", en: "Compact chat list", read: { SGSimpleSettings.shared.compactChatList }, write: { SGSimpleSettings.shared.compactChatList = $0 }),
        .init(key: "compactFolderNames", section: "appearance", ru: "Короткие названия папок", en: "Compact folder names", read: { SGSimpleSettings.shared.compactFolderNames }, write: { SGSimpleSettings.shared.compactFolderNames = $0 }),
        .init(key: "showTabNames", section: "appearance", ru: "Подписи вкладок", en: "Tab labels", read: { SGSimpleSettings.shared.showTabNames }, write: { SGSimpleSettings.shared.showTabNames = $0 }),
        .init(key: "wideChannelPosts", section: "appearance", ru: "Широкие посты каналов", en: "Wide channel posts", read: { SGSimpleSettings.shared.wideChannelPosts }, write: { SGSimpleSettings.shared.wideChannelPosts = $0 }),
        .init(key: "secondsInMessages", section: "appearance", ru: "Секунды в сообщениях", en: "Message timestamps with seconds", read: { SGSimpleSettings.shared.secondsInMessages }, write: { SGSimpleSettings.shared.secondsInMessages = $0 }),
        .init(key: "stickerTimestamp", section: "appearance", ru: "Время на стикерах (Swiftgram)", en: "Sticker timestamps (Swiftgram)", read: { SGSimpleSettings.shared.stickerTimestamp }, write: { SGSimpleSettings.shared.stickerTimestamp = $0 }),
        .init(key: "hideReactions", section: "chats", ru: "Скрывать реакции", en: "Hide reactions", read: { SGSimpleSettings.shared.hideReactions }, write: { SGSimpleSettings.shared.hideReactions = $0 }),
        .init(key: "disableSendAsButton", section: "chats", ru: "Скрывать «Отправить от имени»", en: "Hide send-as button", read: { SGSimpleSettings.shared.disableSendAsButton }, write: { SGSimpleSettings.shared.disableSendAsButton = $0 }),
        .init(key: "hideChannelBottomButton", section: "chats", ru: "Скрывать нижнюю кнопку канала", en: "Hide channel bottom button", read: { SGSimpleSettings.shared.hideChannelBottomButton }, write: { SGSimpleSettings.shared.hideChannelBottomButton = $0 }),
        .init(key: "disableScrollToNextChannel", section: "chats", ru: "Не переходить к следующему каналу", en: "Disable next-channel swipe", read: { SGSimpleSettings.shared.disableScrollToNextChannel }, write: { SGSimpleSettings.shared.disableScrollToNextChannel = $0 }),
        .init(key: "disableScrollToNextTopic", section: "chats", ru: "Не переходить к следующей теме", en: "Disable next-topic swipe", read: { SGSimpleSettings.shared.disableScrollToNextTopic }, write: { SGSimpleSettings.shared.disableScrollToNextTopic = $0 }),
        .init(key: "disableSnapDeletionEffect", section: "chats", ru: "Без анимации удаления", en: "Disable deletion animation", read: { SGSimpleSettings.shared.disableSnapDeletionEffect }, write: { SGSimpleSettings.shared.disableSnapDeletionEffect = $0 }),
        .init(key: "rememberLastFolder", section: "chats", ru: "Запоминать последнюю папку", en: "Remember last folder", read: { SGSimpleSettings.shared.rememberLastFolder }, write: { SGSimpleSettings.shared.rememberLastFolder = $0 }),
        .init(key: "confirmCalls", section: "chats", ru: "Подтверждать звонки", en: "Confirm calls", read: { SGSimpleSettings.shared.confirmCalls }, write: { SGSimpleSettings.shared.confirmCalls = $0 }),
        .init(key: "sendWithReturnKey", section: "chats", ru: "Отправлять клавишей Return", en: "Send with Return", read: { SGSimpleSettings.shared.sendWithReturnKey }, write: { SGSimpleSettings.shared.sendWithReturnKey = $0 }),
        .init(key: "showProfileId", section: "profile", ru: "Показывать ID профиля", en: "Show profile ID", read: { SGSimpleSettings.shared.showProfileId }, write: { SGSimpleSettings.shared.showProfileId = $0 }),
        .init(key: "showDC", section: "profile", ru: "Показывать дата-центр", en: "Show data center", read: { SGSimpleSettings.shared.showDC }, write: { SGSimpleSettings.shared.showDC = $0 }),
        .init(key: "showCreationDate", section: "profile", ru: "Показывать дату создания", en: "Show creation date", read: { SGSimpleSettings.shared.showCreationDate }, write: { SGSimpleSettings.shared.showCreationDate = $0 }),
        .init(key: "showRegDate", section: "profile", ru: "Показывать доступную дату регистрации", en: "Show available registration date", read: { SGSimpleSettings.shared.showRegDate }, write: { SGSimpleSettings.shared.showRegDate = $0 }),
        .init(key: "hidePhoneInSettings", section: "profile", ru: "Скрывать свой номер в настройках", en: "Hide own phone number in settings", read: { SGSimpleSettings.shared.hidePhoneInSettings }, write: { SGSimpleSettings.shared.hidePhoneInSettings = $0 }),
        .init(key: "startTelescopeWithRearCam", section: "media", ru: "Кружки с задней камеры", en: "Start video messages with rear camera", read: { SGSimpleSettings.shared.startTelescopeWithRearCam }, write: { SGSimpleSettings.shared.startTelescopeWithRearCam = $0 }),
        .init(key: "disableGalleryCamera", section: "media", ru: "Скрывать камеру в галерее", en: "Hide gallery camera", read: { SGSimpleSettings.shared.disableGalleryCamera }, write: { SGSimpleSettings.shared.disableGalleryCamera = $0 }),
        .init(key: "disableGalleryCameraPreview", section: "media", ru: "Без предпросмотра камеры в галерее", en: "Disable gallery camera preview", read: { SGSimpleSettings.shared.disableGalleryCameraPreview }, write: { SGSimpleSettings.shared.disableGalleryCameraPreview = $0 }),
        .init(key: "defaultEmojisFirst", section: "media", ru: "Обычные эмодзи первыми", en: "Standard emoji first", read: { SGSimpleSettings.shared.defaultEmojisFirst }, write: { SGSimpleSettings.shared.defaultEmojisFirst = $0 }),
        .init(key: "forceEmojiTab", section: "media", ru: "Всегда открывать вкладку эмодзи", en: "Always open emoji tab", read: { SGSimpleSettings.shared.forceEmojiTab }, write: { SGSimpleSettings.shared.forceEmojiTab = $0 }),
        .init(key: "forceBuiltInMic", section: "media", ru: "Встроенный микрофон", en: "Use built-in microphone", read: { SGSimpleSettings.shared.forceBuiltInMic }, write: { SGSimpleSettings.shared.forceBuiltInMic = $0 }),
        .init(key: "quickTranslateButton", section: "media", ru: "Быстрая кнопка перевода", en: "Quick translate button", read: { SGSimpleSettings.shared.quickTranslateButton }, write: { SGSimpleSettings.shared.quickTranslateButton = $0 }),
        .init(key: "forceSystemSharing", section: "media", ru: "Системное меню «Поделиться»", en: "System share sheet", read: { SGSimpleSettings.shared.forceSystemSharing }, write: { SGSimpleSettings.shared.forceSystemSharing = $0 }),
        .init(key: "contextShowJson", section: "menu", ru: "JSON сообщения", en: "Message JSON", read: { SGSimpleSettings.shared.contextShowJson }, write: { SGSimpleSettings.shared.contextShowJson = $0 }),
        .init(key: "contextShowSaveToCloud", section: "menu", ru: "Сохранить в Избранное", en: "Save to Saved Messages", read: { SGSimpleSettings.shared.contextShowSaveToCloud }, write: { SGSimpleSettings.shared.contextShowSaveToCloud = $0 }),
        .init(key: "contextShowSelectFromUser", section: "menu", ru: "Выбрать сообщения автора", en: "Select messages from sender", read: { SGSimpleSettings.shared.contextShowSelectFromUser }, write: { SGSimpleSettings.shared.contextShowSelectFromUser = $0 }),
        .init(key: "contextShowSaveMedia", section: "menu", ru: "Сохранить медиа", en: "Save media", read: { SGSimpleSettings.shared.contextShowSaveMedia }, write: { SGSimpleSettings.shared.contextShowSaveMedia = $0 }),
        .init(key: "contextShowMessageReplies", section: "menu", ru: "Ответы на сообщение", en: "Message replies", read: { SGSimpleSettings.shared.contextShowMessageReplies }, write: { SGSimpleSettings.shared.contextShowMessageReplies = $0 }),
        .init(key: "contextShowHideForwardName", section: "menu", ru: "Пересылка без имени", en: "Hide forwarding author", read: { SGSimpleSettings.shared.contextShowHideForwardName }, write: { SGSimpleSettings.shared.contextShowHideForwardName = $0 }),
        .init(key: "contextShowReport", section: "menu", ru: "Пункт жалобы", en: "Report action", read: { SGSimpleSettings.shared.contextShowReport }, write: { SGSimpleSettings.shared.contextShowReport = $0 }),
        .init(key: "contextShowPin", section: "menu", ru: "Закрепить сообщение", en: "Pin action", read: { SGSimpleSettings.shared.contextShowPin }, write: { SGSimpleSettings.shared.contextShowPin = $0 }),
        .init(key: "contextShowReply", section: "menu", ru: "Ответить", en: "Reply action", read: { SGSimpleSettings.shared.contextShowReply }, write: { SGSimpleSettings.shared.contextShowReply = $0 }),
        .init(key: "hideStories", section: "stories", ru: "Скрывать истории", en: "Hide stories", read: { SGSimpleSettings.shared.hideStories }, write: { SGSimpleSettings.shared.hideStories = $0 }),
        .init(key: "warnOnStoriesOpen", section: "stories", ru: "Подтверждать открытие историй", en: "Confirm opening stories", read: { SGSimpleSettings.shared.warnOnStoriesOpen }, write: { SGSimpleSettings.shared.warnOnStoriesOpen = $0 }),
        .init(key: "disableSwipeToRecordStory", section: "stories", ru: "Отключить свайп записи истории", en: "Disable story camera swipe", read: { SGSimpleSettings.shared.disableSwipeToRecordStory }, write: { SGSimpleSettings.shared.disableSwipeToRecordStory = $0 }),
        .init(key: "hideShareButton", section: "appearance", ru: "Скрывать кнопку пересылки сбоку", en: "Hide side share button", read: { SGExteraSettings.hideShareButton }, write: { SGExteraSettings.hideShareButton = $0 }),
        .init(key: "hideEditedLabel", section: "appearance", ru: "Скрывать пометку изменения", en: "Hide edited label", read: { SGExteraSettings.hideEditedLabel }, write: { SGExteraSettings.hideEditedLabel = $0 }),
    ]
}
