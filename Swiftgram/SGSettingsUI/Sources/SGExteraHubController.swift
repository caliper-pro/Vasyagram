import Foundation
import UIKit
import UniformTypeIdentifiers
import AccountContext
import SGSimpleSettings
import SwiftSignalKit
import TelegramPresentationData

public func sgPresentExteraHub(context: AccountContext) {
    let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
    let controller = SGExteraHubController(mode: .root(context), russian: ru)
    let navigation = UINavigationController(rootViewController: controller)
    navigation.modalPresentationStyle = .formSheet
    context.sharedContext.applicationBindings.presentNativeController(navigation)
}

private struct SGExteraBackup: Codable {
    let schemaVersion: Int
    let options: [String: Bool]
    let values: [String: Int]?
    let textValues: [String: String]?
    let historyExport: SGHistoryExportOptions?
}

private final class SGExteraHubController: UITableViewController, UIDocumentPickerDelegate {
    enum Mode { case root(AccountContext), options(String), plugins, tools }
    private let mode: Mode
    private let ru: Bool
    private var importSettings = false
    private var updateTask: URLSessionDataTask?

    private func checkUpdates(sdk: Bool) {
        let defaults = UserDefaults.standard
        let enabled = sdk ? "sg.extera.pluginsPySdkAutoUpdate" : "sg.extera.checkAppUpdates"
        let schedule = sdk ? "sg.extera.sdkUpdateScheduleTimestamp" : "sg.extera.updateScheduleTimestamp"
        guard defaults.bool(forKey: enabled), updateTask == nil,
              defaults.double(forKey: schedule) <= Date().timeIntervalSince1970,
              let commit = Bundle.main.infoDictionary?["SGModCommit"] as? String,
              commit.count >= 7, commit.allSatisfy({ $0.isHexDigit }) else { return }
        let base = "https://api.github.com/repos/caliper-pro/Vasyagram/"
        let beta = sdk && defaults.bool(forKey: "sg.extera.pluginsPySdkBetaVersions")
        let path = beta ? "commits/master" : "actions/workflows/build-mod.yml/runs?branch=master&status=success&per_page=1"
        updateTask = URLSession.shared.dataTask(with: URL(string: base + path)!) { [weak self] data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let builds = json?["workflow_runs"] as? [[String: Any]]
            let sha = beta ? json?["sha"] as? String : builds?.first?["head_sha"] as? String
            DispatchQueue.main.async {
                guard let self else { return }
                self.updateTask = nil
                guard defaults.bool(forKey: enabled), let sha, sha.count == 40, sha.allSatisfy({ $0.isHexDigit }) else { return }
                self.updateTask = URLSession.shared.dataTask(with: URL(string: base + "compare/\(commit)...\(sha)")!) { [weak self] data, _, _ in
                    guard let data, let diff = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let status = diff["status"] as? String else {
                        DispatchQueue.main.async { [weak self] in self?.updateTask = nil }
                        return
                    }
                    let files = diff["files"] as? [[String: Any]] ?? []
                    let changed = files.contains { file in
                        guard let name = file["filename"] as? String else { return false }
                        return name.hasSuffix("/SGPortablePlugin.swift") || name.hasSuffix("/SGPluginScriptRuntime.swift")
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.updateTask = nil
                        guard defaults.bool(forKey: enabled) else { return }
                        defaults.set(Date().timeIntervalSince1970 + 86400, forKey: schedule)
                        if status == "ahead", !sdk || changed, self.viewIfLoaded?.window != nil, self.presentedViewController == nil {
                            let title = sdk ? self.text("Изменился SDK iOS", "iOS SDK changed") : self.text("Доступна новая сборка", "New build available")
                            self.confirm(title: title, message: self.text("Открыть GitHub?", "Open GitHub?")) {
                                let page = beta ? "commit/\(sha)" : "actions/workflows/build-mod.yml"
                                UIApplication.shared.open(URL(string: "https://github.com/caliper-pro/Vasyagram/" + page)!)
                            }
                        }
                    }
                }
                self.updateTask?.resume()
            }
        }
        updateTask?.resume()
    }
    private let sections: [(key: String, ru: String, en: String, icon: String)] = [
        ("appearance", "Оформление", "Appearance", "paintpalette"),
        ("dialogs", "Список чатов", "Chat list", "rectangle.stack"),
        ("player", "Музыка", "Music", "music.note"),
        ("network", "Сеть и уведомления", "Network and notifications", "network"),
        ("chats", "Чаты", "Chats", "bubble.left.and.bubble.right"),
        ("speech", "Расшифровка голосовых", "Voice transcription", "waveform"),
        ("profile", "Профили", "Profiles", "person.crop.circle"),
        ("media", "Медиа", "Media", "photo.on.rectangle"),
        ("menu", "Меню сообщений", "Message menu", "list.bullet"),
        ("export", "Сообщения на изображении", "Messages as images", "photo.stack"),
        ("stories", "Истории", "Stories", "circle.dashed"),
        ("inline", "Вычисления при вводе", "Inline calculations", "function"),
        ("feed", "Лента каналов", "Channel feed", "newspaper"),
        ("plugins", "Настройки плагинов", "Plugin settings", "puzzlepiece.extension")
    ]
    init(mode: Mode, russian: Bool) { self.mode = mode; self.ru = russian; super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func text(_ russian: String, _ english: String) -> String { ru ? russian : english }
    private var options: [SGExteraOption] {
        if case let .options(section) = mode { return SGExteraOption.all.filter { $0.section == section } }
        return []
    }
    private var choices: [SGExteraChoice] {
        if case let .options(section) = mode { return SGExteraChoice.all.filter { $0.section == section } }
        return []
    }
    private var textChoices: [SGExteraStringChoice] {
        if case let .options(section) = mode { return SGExteraStringChoice.all.filter { $0.section == section } }
        return []
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        switch mode {
        case .root:
            title = text("Функции Vasyagram", "Vasyagram Features")
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        case let .options(section):
            if let item = sections.first(where: { $0.key == section }) { title = text(item.ru, item.en) }
        case .plugins:
            title = text("Плагины iOS", "iOS plugins")
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(importPlugin))
        case .tools: title = text("Инструменты текста", "Text tools")
        }
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        tableView.sectionFooterHeight = UITableView.automaticDimension
        tableView.estimatedSectionFooterHeight = 64
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyAppearance()
        switch mode {
        case .root: checkUpdates(sdk: false)
        case .plugins, .options("plugins"): checkUpdates(sdk: true)
        default: break
        }
    }
    private func applyAppearance() {
        let defaults = UserDefaults.standard
        overrideUserInterfaceStyle = UIUserInterfaceStyle(rawValue: defaults.integer(forKey: "sg.extera.customThemes")) ?? .unspecified
        navigationItem.largeTitleDisplayMode = defaults.bool(forKey: "sg.extera.newNavigationBarStyle") ? .never : .automatic
        tableView.estimatedRowHeight = defaults.bool(forKey: "sg.extera.newNavigationBarStyle") ? 48 : 60
        tableView.reloadData()
    }
    private func openSection(_ controller: UIViewController) {
        let fade = UserDefaults.standard.bool(forKey: "sg.extera.immersiveDrawerAnimation") && !UIAccessibility.isReduceMotionEnabled
        if fade {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.25
            navigationController?.view.layer.add(transition, forKey: "sg.sections")
        }
        navigationController?.pushViewController(controller, animated: !fade)
    }
    @objc private func close() { dismiss(animated: true) }
    override func numberOfSections(in tableView: UITableView) -> Int {
        if case .root = mode { return 5 }; return 1
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch mode {
        case .root: return [sections.count, 2, 3, 1, 1][section]
        case .options: return options.count + choices.count + textChoices.count
        case .plugins: return SGPluginStore.shared.plugins.count + 1
        case .tools: return SGPluginStore.builtins.count + SGPluginStore.shared.plugins.filter { $0.hook == .textTool }.count
        }
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch mode {
        case .options("player"):
            return text("Онлайн-поиск передаёт название трека и исполнителя выбранному сервису. Для Canvas удерживайте раскрытую обложку и выберите MP4 до 32 МБ. Видео хранится в кеше. Приоритет у Spotify.", "Online lookup sends the song title and artist to the selected provider. Hold the expanded cover to choose a local MP4 up to 32 MB. Videos are cached. Spotify takes priority.")
        case .options("network"):
            return text("Прямое подключение отключает прокси Telegram в выбранной сети. Перезапустите приложение после изменения.", "Direct connections bypass the Telegram proxy on the selected network. Restart the app after changing this setting.")
        case .options("export"):
            return text("Выделите до 100 сообщений в чате и нажмите «Поделиться» → «Экспорт в PNG». Поддерживаются текст и загруженные фото. Параметры можно изменить в предпросмотре.", "Select up to 100 messages in a chat and choose Share → Export as PNG. Text and downloaded photos are supported. You can adjust these options in the preview.")
        case .options("feed"):
            return text("На вкладке новостей откройте «…» → «Каналы и категории». Лента учитывает подписки из списка чатов и архива. Счётчик учитывает прочтение в ленте и канале. Загруженный альбом считается одним постом. Для незагруженной части истории используется счётчик непрочитанных сообщений канала, поэтому альбомы там могут временно учитываться по сообщениям. Категории и исключения хранятся на этом устройстве отдельно для каждого аккаунта.", "Open News → … → Channels and categories. The feed includes subscriptions from chats and the archive. The counter reflects read state in the feed and channel. Loaded albums count as one post. For unloaded history it uses the channel's unread-message count, so albums there may temporarily count as separate messages. Categories and exclusions stay on this device, separately for each account.")
        case .root:
            if section == 0 { return text("Настройки используют нативные функции iOS-клиента. Для применения заново откройте чат или камеру. Ультраширокий объектив используется при наличии совместимого режима съёмки.", "Options use native iOS client features. Reopen the chat or camera to apply changes. Ultra-wide capture requires a compatible lens and capture mode.") }
            if section == 1 { return text("SDK iOS: правила текста и JavaScript-инструменты. Python/JNI-плагины Android требуют переноса. Сценарий получает только введённый текст и не имеет доступа к аккаунту, сети и файлам.", "iOS SDK: text rules and JavaScript tools. Android Python/JNI plugins require a port. Scripts receive only the supplied text, without account, network or file access.") }
            if section == 2 { return text("В файл входят только настройки. Аккаунты, сессии и API-ключи не сохраняются. Плагины экспортируются отдельно.", "Only settings are exported. Accounts, sessions and API keys are excluded. Export plugins separately.") }
            return nil
        case .plugins:
            return text("Импортированные плагины выключены. Обновление плагина также выключает его. Автоматический outgoingPlainText применяется только к обычному тексту без форматирования и медиа в облачных чатах. Текст не отправляется на внешние серверы.", "Imported and updated plugins start disabled. Automatic outgoingPlainText rules apply only to unformatted text without media in cloud chats. No text is sent to external services.")
        default: return nil
        }
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 2; cell.detailTextLabel?.numberOfLines = 2
        cell.accessoryType = .disclosureIndicator
        switch mode {
        case .root:
            switch indexPath.section {
            case 0:
                let item = sections[indexPath.row]
                cell.textLabel?.text = text(item.ru, item.en)
                let defaults = UserDefaults.standard
                let pack = defaults.integer(forKey: "sg.extera.iconPack")
                let suffix = pack == 1 ? ".fill" : (pack == 2 ? ".circle" : "")
                let event = defaults.integer(forKey: "sg.extera.eventType")
                let icon = item.key == "appearance" && event != 0 ? (event == 1 ? "snowflake" : "gift") : item.icon
                cell.imageView?.image = UIImage(systemName: icon + suffix) ?? UIImage(systemName: icon)
            case 1:
                cell.textLabel?.text = indexPath.row == 0 ? text("Плагины iOS", "iOS plugins") : text("Инструменты текста", "Text tools")
                cell.imageView?.image = UIImage(systemName: indexPath.row == 0 ? "puzzlepiece.extension" : "textformat")
            case 2:
                cell.textLabel?.text = [text("Пресет оформления", "Appearance preset"), text("Экспорт настроек", "Export settings"), text("Импорт настроек", "Import settings")][indexPath.row]
            case 3:
                cell.textLabel?.text = text("Экспорт данных аккаунта", "Export account data")
                cell.imageView?.image = UIImage(systemName: "square.and.arrow.up")
            default:
                return SGExteraAttributionCell(russian: ru)
            }
        case .options:
            if indexPath.row >= options.count + choices.count {
                let choice = textChoices[indexPath.row - options.count - choices.count]
                cell.textLabel?.text = ru ? choice.ru : choice.en
                cell.detailTextLabel?.text = choice.title(for: choice.read(), russian: ru)
                break
            }
            if indexPath.row >= options.count {
                let choice = choices[indexPath.row - options.count]
                cell.textLabel?.text = ru ? choice.ru : choice.en
                cell.detailTextLabel?.text = choice.title(for: choice.read(), russian: ru)
                break
            }
            let option = options[indexPath.row]; cell.textLabel?.text = ru ? option.ru : option.en
            let toggle = UISwitch(); toggle.isOn = option.read(); toggle.tag = indexPath.row
            if option.isGoogleConsent && !UserDefaults.standard.bool(forKey: "sg.firebaseAvailable") {
                toggle.isEnabled = false
                toggle.isOn = false
                cell.detailTextLabel?.text = text("Firebase не настроен в этой сборке", "Firebase is unavailable in this build")
            }
            toggle.addTarget(self, action: #selector(optionChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle; cell.selectionStyle = .none
        case .plugins:
            let plugins = SGPluginStore.shared.plugins
            if indexPath.row == plugins.count { cell.textLabel?.text = text("Установить примеры SDK", "Install SDK examples"); break }
            let plugin = plugins[indexPath.row]
            cell.textLabel?.text = (SGPluginStore.shared.isPinned(plugin.id) ? "📌 " : "") + plugin.name
            if !SGPluginStore.shared.compactView {
                cell.detailTextLabel?.text = "\(plugin.author) · \(plugin.version) · \(plugin.hook.rawValue)"
            } else {
                cell.textLabel?.numberOfLines = 1
            }
            let toggle = UISwitch(); toggle.isOn = SGPluginStore.shared.isEnabled(plugin.id); toggle.tag = indexPath.row
            toggle.isEnabled = !SGPluginStore.shared.safeMode
            toggle.addTarget(self, action: #selector(pluginChanged(_:)), for: .valueChanged); cell.accessoryView = toggle
        case .tools:
            let plugin = tools[indexPath.row]; cell.textLabel?.text = plugin.name
            cell.detailTextLabel?.text = UserDefaults.standard.bool(forKey: "sg.extera.pluginsDevMode") ? "\(plugin.id) · \(plugin.version) · \(plugin.hook.rawValue)" : plugin.description
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if case .root = mode, indexPath.section == 4 { return UITableView.automaticDimension }
        if case .plugins = mode, SGPluginStore.shared.compactView { return 44 }
        return tableView.estimatedRowHeight
    }
    @objc private func optionChanged(_ sender: UISwitch) {
        guard options.indices.contains(sender.tag) else { return }
        options[sender.tag].write(sender.isOn)
        switch options[sender.tag].key {
        case "useGoogleCrashlytics", "useGoogleAnalytics":
            NotificationCenter.default.post(name: Notification.Name("sg.firebasePreferencesChanged"), object: nil)
        case "checkAppUpdates": checkUpdates(sdk: false)
        case "pluginsPySdkAutoUpdate", "pluginsPySdkBetaVersions":
            UserDefaults.standard.removeObject(forKey: "sg.extera.sdkUpdateScheduleTimestamp")
            checkUpdates(sdk: true)
        case "newNavigationBarStyle": applyAppearance()
        default: break
        }
    }
    @objc private func pluginChanged(_ sender: UISwitch) {
        let plugins = SGPluginStore.shared.plugins
        guard plugins.indices.contains(sender.tag) else { return }
        let plugin = plugins[sender.tag]
        if sender.isOn && plugin.hook == .outgoingPlainText {
            sender.isOn = false
            confirm(title: plugin.name, message: text("Этот плагин будет автоматически менять обычный исходящий текст перед отправкой. Включить?", "This plugin will automatically modify plain outgoing text before sending. Enable?")) {
                SGPluginStore.shared.setEnabled(plugin.id, true); self.tableView.reloadData()
            }
        } else { SGPluginStore.shared.setEnabled(plugin.id, sender.isOn) }
    }
    private var tools: [SGPortablePlugin] {
        SGPluginStore.builtins + SGPluginStore.shared.plugins.filter { $0.hook == .textTool }
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch mode {
        case let .root(context):
            switch indexPath.section {
            case 0:
                let key = sections[indexPath.row].key
                if key == "speech" {
                    navigationController?.pushViewController(SGSpeechLanguageController(russian: ru), animated: true)
                } else {
                    openSection(SGExteraHubController(mode: .options(key), russian: ru))
                }
            case 1: navigationController?.pushViewController(SGExteraHubController(mode: indexPath.row == 0 ? .plugins : .tools, russian: ru), animated: true)
            case 2:
                if indexPath.row == 0 { presets() }
                else if indexPath.row == 1 { exportSettings() }
                else { importSettings = true; pickJSON() }
            case 3:
                guard let controller = context.sharedContext.makeSGAccountExportController(context: context) else {
                    alert(text("Аккаунт изменился", "Account changed"), text("Откройте настройки заново.", "Reopen Settings."))
                    return
                }
                present(controller, animated: true)
            default: UIApplication.shared.open(URL(string: "https://github.com/exteraSquad/exteraGram")!)
            }
        case .options:
            if indexPath.row >= options.count {
                if indexPath.row < options.count + choices.count {
                    chooseValue(choices[indexPath.row - options.count])
                } else {
                    chooseTextValue(textChoices[indexPath.row - options.count - choices.count])
                }
            }
        case .tools: navigationController?.pushViewController(SGPluginWorkbench(plugin: tools[indexPath.row], russian: ru), animated: true)
        case .plugins:
            let plugins = SGPluginStore.shared.plugins
            if indexPath.row == plugins.count {
                do { for plugin in SGPluginStore.builtins where !plugins.contains(where: { $0.id == plugin.id }) { try SGPluginStore.shared.install(plugin) }; tableView.reloadData() } catch { show(error) }
            } else { pluginActions(plugins[indexPath.row]) }
        }
    }
    private func alert(_ title: String, _ message: String) {
        let controller = UIAlertController(title: title, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: "OK", style: .default)); present(controller, animated: true)
    }
    private func chooseValue(_ choice: SGExteraChoice) {
        let editingKey = "sg.extera.editingIconPackId"
        if choice.key == "iconPack" {
            let defaults = UserDefaults.standard
            let draft = defaults.string(forKey: editingKey).flatMap { Int($0) } ?? choice.read()
            let sheet = UIAlertController(title: ru ? choice.ru : choice.en, message: nil, preferredStyle: .alert)
            for id in choice.values {
                sheet.addAction(UIAlertAction(title: choice.title(for: id, russian: ru) + (draft == id ? " ✓" : ""), style: .default) { _ in
                    defaults.set(String(id), forKey: editingKey)
                    let preview = UIAlertController(title: choice.title(for: id, russian: self.ru), message: self.text("Применить набор значков?", "Apply icon pack?"), preferredStyle: .alert)
                    let suffix = id == 1 ? ".fill" : (id == 2 ? ".circle" : "")
                    let apply = UIAlertAction(title: self.text("Применить", "Apply"), style: .default) { _ in
                        choice.write(id)
                        defaults.removeObject(forKey: editingKey)
                        self.applyAppearance()
                    }
                    preview.addAction(apply)
                    preview.addAction(UIAlertAction(title: self.text("Отмена", "Cancel"), style: .cancel) { _ in defaults.removeObject(forKey: editingKey) })
                    self.present(preview, animated: true)
                    let image = UIImageView(image: UIImage(systemName: "person" + suffix))
                    image.frame = CGRect(x: 12, y: 15, width: 24, height: 24)
                    preview.view.addSubview(image)
                })
            }
            sheet.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel) { _ in defaults.removeObject(forKey: editingKey) })
            present(sheet, animated: true)
            return
        }
        let sheet = UIAlertController(title: ru ? choice.ru : choice.en, message: nil, preferredStyle: .actionSheet)
        for value in choice.values {
            sheet.addAction(UIAlertAction(title: choice.title(for: value, russian: ru) + (value == choice.read() ? " ✓" : ""), style: .default) { _ in
                choice.write(value)
                self.applyAppearance()
            })
        }
        sheet.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }
    private func chooseTextValue(_ choice: SGExteraStringChoice) {
        let sheet = UIAlertController(title: ru ? choice.ru : choice.en, message: nil, preferredStyle: .actionSheet)
        for value in choice.values {
            sheet.addAction(UIAlertAction(title: choice.title(for: value, russian: ru) + (value == choice.read() ? " ✓" : ""), style: .default) { _ in
                choice.write(value)
                self.tableView.reloadData()
            })
        }
        sheet.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }
    private func show(_ error: Error) { alert(text("Ошибка", "Error"), error.localizedDescription) }
    private func confirm(title: String, message: String, action: @escaping () -> Void) {
        let controller = UIAlertController(title: title, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
        controller.addAction(UIAlertAction(title: text("Продолжить", "Continue"), style: .default) { _ in action() })
        present(controller, animated: true)
    }
    @objc private func importPlugin() { importSettings = false; pickJSON() }
    private func pickJSON() {
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) { picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true) }
        else { picker = UIDocumentPickerViewController(documentTypes: ["public.json"], in: .import) }
        picker.delegate = self; picker.allowsMultipleSelection = false; present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 262144 else { throw SGPluginError.invalidManifest }
            let data = try Data(contentsOf: url)
            if importSettings {
                let backup = try JSONDecoder().decode(SGExteraBackup.self, from: data)
                guard (1 ... 3).contains(backup.schemaVersion), backup.historyExport?.isValid != false,
                      Set(backup.options.keys).isSubset(of: Set(SGExteraOption.all.map { $0.key })) else { throw SGPluginError.invalidManifest }
                let options = SGExteraSettings.migratedOptions(backup.options)
                let values = backup.values ?? [:]
                guard values.allSatisfy({ key, value in
                    SGExteraChoice.all.contains(where: { $0.key == key && $0.accepts(value) })
                }) else { throw SGPluginError.invalidManifest }
                let textValues = backup.textValues ?? [:]
                guard textValues.allSatisfy({ key, value in
                    SGExteraStringChoice.all.contains(where: { $0.key == key && $0.accepts(value) })
                }) else { throw SGPluginError.invalidManifest }
                confirm(title: text("Импорт настроек", "Import settings"), message: text("Заменить указанные в файле настройки?", "Replace the settings included in this file?")) {
                    for option in SGExteraOption.all where !option.isGoogleConsent {
                        if let value = options[option.key] {
                            if (option.key == "pluginsUnknownSources" && value) || (option.key == "pluginsStaticAnalysis" && !value) { continue }
                            option.write(value)
                        }
                    }
                    for choice in SGExteraChoice.all { if let value = values[choice.key] { choice.write(value) } }
                    for choice in SGExteraStringChoice.all { if let value = textValues[choice.key] { choice.write(value) } }
                    if let historyExport = backup.historyExport { SGHistoryExportOptions.current = historyExport }
                    self.tableView.reloadData()
                }
            } else {
                let plugin = try SGPluginStore.decode(data)
                if let script = plugin.javaScript {
                    let settings = UserDefaults.standard
                    if settings.object(forKey: "sg.extera.pluginsUnknownSources") as? Bool == false {
                        alert(plugin.name, text("Импорт сторонних скриптов отключён.", "Third-party script import is disabled."))
                        return
                    }
                    if settings.object(forKey: "sg.extera.pluginsStaticAnalysis") as? Bool != false,
                       script.range(of: #"\b(eval|Function|import|require)\s*\("#, options: .regularExpression) != nil {
                        alert(plugin.name, text("Обнаружена динамическая загрузка или генерация кода.", "Dynamic code loading or generation detected."))
                        return
                    }
                }
                confirm(title: plugin.name, message: "\(plugin.author) · \(plugin.version)\n\(plugin.description)\n\nHook: \(plugin.hook.rawValue)\n" + text("Будет установлен выключенным.", "Will be installed disabled.")) {
                    do { try SGPluginStore.shared.install(plugin); self.tableView.reloadData() } catch { self.show(error) }
                }
            }
        } catch { show(error) }
    }
    private func share(_ data: Data, name: String) {
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SGExport-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name); try data.write(to: file, options: .atomic)
            let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            activity.popoverPresentationController?.sourceView = view
            activity.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            activity.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
            present(activity, animated: true)
        } catch { show(error) }
    }
    private func exportSettings() {
        let backup = SGExteraBackup(schemaVersion: 3, options: Dictionary(uniqueKeysWithValues: SGExteraOption.all.filter { !$0.isGoogleConsent }.map { ($0.key, $0.read()) }), values: Dictionary(uniqueKeysWithValues: SGExteraChoice.all.map { ($0.key, $0.read()) }), textValues: Dictionary(uniqueKeysWithValues: SGExteraStringChoice.all.map { ($0.key, $0.read()) }), historyExport: SGHistoryExportOptions.current)
        do { share(try JSONEncoder().encode(backup), name: "vasyagram-settings.json") } catch { show(error) }
    }
    private func pluginActions(_ plugin: SGPortablePlugin) {
        let sheet = UIAlertController(title: plugin.name, message: plugin.description, preferredStyle: .actionSheet)
        let pinned = SGPluginStore.shared.isPinned(plugin.id)
        sheet.addAction(UIAlertAction(title: pinned ? text("Открепить", "Unpin") : text("Закрепить", "Pin"), style: .default) { _ in
            SGPluginStore.shared.setPinned(plugin.id, !pinned)
            self.tableView.reloadData()
        })
        if plugin.hook == .textTool {
            sheet.addAction(UIAlertAction(title: text("Запустить", "Run"), style: .default) { _ in
                self.navigationController?.pushViewController(SGPluginWorkbench(plugin: plugin, russian: self.ru), animated: true)
            })
        }
        sheet.addAction(UIAlertAction(title: text("Экспорт", "Export"), style: .default) { _ in
            do { self.share(try JSONEncoder().encode(plugin), name: plugin.id + ".json") } catch { self.show(error) }
        })
        sheet.addAction(UIAlertAction(title: text("Удалить", "Delete"), style: .destructive) { _ in
            self.confirm(title: plugin.name, message: self.text("Удалить плагин?", "Delete plugin?")) { SGPluginStore.shared.remove(plugin.id); self.tableView.reloadData() }
        })
        sheet.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }
    private func presets() {
        let sheet = UIAlertController(title: text("Пресет оформления", "Appearance preset"), message: text("Изменяет только компактность, подписи, ширину постов и секунды.", "Changes only compactness, labels, post width and timestamp seconds."), preferredStyle: .actionSheet)
        for (index, title) in [text("Компактный", "Compact"), text("Минимализм", "Minimal"), text("Подробный", "Detailed")].enumerated() {
            sheet.addAction(UIAlertAction(title: title, style: .default) { _ in
                let settings = SGSimpleSettings.shared
                settings.compactChatList = index == 0; settings.compactFolderNames = index != 2
                settings.showTabNames = index != 1; settings.wideChannelPosts = index != 0; settings.secondsInMessages = index == 2
                self.alert(title, self.text("Применено. Заново откройте чат.", "Applied. Reopen the chat."))
            })
        }
        sheet.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }
}

private final class SGPluginWorkbench: UIViewController {
    private let plugin: SGPortablePlugin
    private let ru: Bool
    private let input = UITextView()
    private let output = UITextView()
    private var runtime: SGPluginScriptRuntime?
    private var pluginSettingsObserver: NSObjectProtocol?
    private let run = UIButton(type: .system)
    init(plugin: SGPortablePlugin, russian: Bool) { self.plugin = plugin; self.ru = russian; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad(); title = plugin.name; view.backgroundColor = .systemBackground
        pluginSettingsObserver = NotificationCenter.default.addObserver(forName: SGPluginStore.changed, object: nil, queue: .main) { [weak self] _ in
            if SGPluginStore.shared.safeMode { self?.runtime?.cancel() }
        }
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(scroll)
        let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
        let label = UILabel(); label.text = plugin.description; label.numberOfLines = 0; stack.addArrangedSubview(label)
        input.font = .systemFont(ofSize: 16); input.backgroundColor = .secondarySystemBackground; input.layer.cornerRadius = 12
        output.font = .monospacedSystemFont(ofSize: 15, weight: .regular); output.isEditable = false; output.backgroundColor = .secondarySystemBackground; output.layer.cornerRadius = 12
        let paste = UIButton(type: .system); paste.setTitle(ru ? "Вставить текст" : "Paste text", for: .normal); paste.addTarget(self, action: #selector(pasteText), for: .touchUpInside)
        run.setTitle(ru ? "Обработать" : "Run", for: .normal); run.addTarget(self, action: #selector(runTool), for: .touchUpInside)
        let copy = UIButton(type: .system); copy.setTitle(ru ? "Копировать результат" : "Copy result", for: .normal); copy.addTarget(self, action: #selector(copyText), for: .touchUpInside)
        let controls: [UIView] = [paste, input, run, output, copy]
        for item in controls { stack.addArrangedSubview(item) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32), input.heightAnchor.constraint(equalToConstant: 180), output.heightAnchor.constraint(equalToConstant: 180)
        ])
    }
    @objc private func pasteText() { input.text = UIPasteboard.general.string ?? "" }
    deinit {
        if let pluginSettingsObserver { NotificationCenter.default.removeObserver(pluginSettingsObserver) }
    }
    @objc private func copyText() { UIPasteboard.general.string = output.text }
    @objc private func runTool() {
        guard runtime == nil else { return }; view.endEditing(true)
        guard !SGPluginStore.shared.safeMode else {
            output.text = ru ? "Плагины приостановлены в настройках Vasyagram." : "Plugins are paused in Vasyagram settings."
            return
        }
        do {
            let transformed = try plugin.transform(input.text ?? "")
            guard let source = plugin.javaScript else { output.text = transformed; return }
            run.isEnabled = false
            runtime = SGPluginScriptRuntime(source: source, input: transformed, hostView: view) { [weak self] result in
                guard let self else { return }
                self.run.isEnabled = true; self.runtime = nil
                switch result { case let .success(text): self.output.text = text; case let .failure(error): self.output.text = error.localizedDescription }
            }
        } catch { output.text = error.localizedDescription }
    }
}
