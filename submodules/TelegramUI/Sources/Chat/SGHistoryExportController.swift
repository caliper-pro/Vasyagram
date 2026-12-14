import UIKit
#if canImport(SGSimpleSettings)
import SGSimpleSettings
#endif

/// Keep the explanatory text's footprint through progress, cancellation and the final count.
/// Auto Layout remeasures it for the actual sheet width, language and Dynamic Type size.
private final class SGExportStatusCell: UITableViewCell {
    let statusLabel = UILabel()

    init(hint: String, status: String?, busy: Bool) {
        super.init(style: .default, reuseIdentifier: nil)
        self.selectionStyle = .none
        let sizingLabel = UILabel()
        sizingLabel.text = hint
        sizingLabel.isHidden = true
        sizingLabel.isAccessibilityElement = false
        self.statusLabel.text = status ?? hint
        let margins = self.contentView.layoutMarginsGuide
        for label in [sizingLabel, self.statusLabel] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.translatesAutoresizingMaskIntoConstraints = false
            self.contentView.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: margins.trailingAnchor, constant: busy && label === self.statusLabel ? -32 : 0),
                label.centerYAnchor.constraint(equalTo: margins.centerYAnchor),
                label.topAnchor.constraint(greaterThanOrEqualTo: margins.topAnchor),
                label.bottomAnchor.constraint(lessThanOrEqualTo: margins.bottomAnchor)
            ])
        }
        if busy {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            self.contentView.addSubview(spinner)
            spinner.centerYAnchor.constraint(equalTo: margins.centerYAnchor).isActive = true
            spinner.trailingAnchor.constraint(equalTo: margins.trailingAnchor).isActive = true
            spinner.startAnimating()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class SGHistoryExportController: UITableViewController, UIDocumentPickerDelegate {
    private typealias Options = SGHistoryExportOptions
    private enum Target {
        case chat(SGHistoryExport.Load, SGHistoryExport.Load?)
        case account(@MainActor () -> SGHistoryExport.AccountSource)
    }
    private enum Section { case status, period, account, chats, format, media }
    private let chat: String
    private let russian: Bool
    private let valid: () -> Bool
    private let target: Target
    private var isAccount: Bool {
        if case .account = self.target { return true }
        return false
    }
    private var sections: [Section] {
        if self.isAccount { return [.status, .account, .chats, .format] + (self.options.hasAccountAttachments ? [.media] : []) }
        return [.status, .period, .format, .media]
    }
    private var mediaChoices: [Options.Media] { self.isAccount ? self.options.accountMediaChoices : Options.Media.allCases }
    private let categories = Options.Category.allCases.filter { !$0.isChat }
    private let chatCategories = Options.Category.allCases.filter { $0.isChat }
    private var options = Options.current
    private var period = SGHistoryExport.Period()
    private var task: Task<Void, Never>?
    private var document: SGHistoryExport?
    private var status: String?
    var disposeAccessObserver: (() -> Void)?

    init(chat: String, russian: Bool, valid: @escaping () -> Bool, migratedLoad: SGHistoryExport.Load? = nil, load: @escaping SGHistoryExport.Load) {
        self.chat = chat
        self.russian = russian
        self.valid = valid
        self.target = .chat(load, migratedLoad)
        super.init(style: .insetGrouped)
    }

    init(account: String, russian: Bool, valid: @escaping () -> Bool, makeSource: @escaping @MainActor () -> SGHistoryExport.AccountSource) {
        self.chat = account
        self.russian = russian
        self.valid = valid
        self.target = .account(makeSource)
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        self.task?.cancel()
        self.disposeAccessObserver?()
    }

    private func text(_ ru: String, _ en: String) -> String { self.russian ? ru : en }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.isAccount ? self.text("Экспорт данных", "Export data") : self.text("Экспорт истории", "Export history")
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(self.close))
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, style: .plain, target: self, action: #selector(self.performAction))
        self.update()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if self.navigationController?.presentingViewController == nil { self.task?.cancel() }
    }

    private func update() {
        self.navigationItem.rightBarButtonItem?.isEnabled = !self.isAccount || self.options.exportTypes != 0
        if self.task != nil {
            self.navigationItem.rightBarButtonItem?.title = self.text("Стоп", "Stop")
        } else if self.document != nil {
            self.navigationItem.rightBarButtonItem?.title = self.text("Сохранить", "Save")
        } else {
            self.navigationItem.rightBarButtonItem?.title = self.text("Начать", "Start")
        }
        self.tableView.reloadData()
    }

    @objc private func close() {
        self.task?.cancel()
        self.dismiss(animated: true)
    }

    private func showPicker(_ url: URL) {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        if UserDefaults.standard.bool(forKey: "sg.extera.customSavePath"),
           let bookmark = UserDefaults.standard.data(forKey: "sg.extera.historyFolder") {
            var stale = false
            if let folder = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale), !stale {
                picker.directoryURL = folder
            }
        }
        picker.delegate = self
        self.present(picker, animated: true)
    }

    func invalidateAccess() {
        self.task?.cancel()
        self.task = nil
        self.document = nil
        if self.presentedViewController is UIDocumentPickerViewController { self.dismiss(animated: true) }
        self.status = self.isAccount ? self.text("Аккаунт изменился. Откройте экспорт заново.", "Account changed. Reopen the export screen.") : self.text("Доступ к чату изменился. Откройте его заново.", "Chat access changed. Reopen the chat.")
        self.update()
        self.tableView.isUserInteractionEnabled = false
        self.navigationItem.rightBarButtonItem?.isEnabled = false
    }

    @objc private func performAction() {
        if let task = self.task {
            task.cancel()
            self.task = nil
            self.document = nil
            self.status = nil
            self.update()
            return
        }
        guard self.valid() else { self.invalidateAccess(); return }
        if let url = self.document?.output {
            guard let verify = self.document?.verify else { self.showPicker(url); return }
            self.status = self.text("Проверка доступа…", "Checking access…")
            self.task = Task { @MainActor [weak self] in
                do {
                    try await verify()
                    guard let self, !Task.isCancelled, self.document?.output == url else { return }
                    guard self.valid() else { self.invalidateAccess(); return }
                    self.task = nil
                    self.status = self.document.map { self.summary($0) }
                    self.update()
                    self.showPicker(url)
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.task = nil
                    self.document = nil
                    self.status = self.text("Доступ к данным изменился. Повторите экспорт.", "Access to data changed. Export again.")
                    self.update()
                }
            }
            self.update()
            return
        }
        guard !self.isAccount || self.options.exportTypes != 0 else { return }
        self.status = self.isAccount ? self.text("Загрузка данных…", "Loading data…") : self.text("Загрузка истории…", "Loading history…")
        self.task = Task { @MainActor [weak self, options, period, chat, target, russian] in
            do {
                let progress: SGHistoryExport.Progress = { [weak self] count, files in
                    guard let self, !Task.isCancelled else { return }
                    self.status = self.isAccount && count == 0 ? self.text("Файлов \(files)", "Files \(files)") : self.text("Сообщений \(count) · Файлов \(files)", "Messages \(count) · Files \(files)")
                    (self.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? SGExportStatusCell)?.statusLabel.text = self.status
                }
                let document: SGHistoryExport
                switch target {
                case let .chat(load, migratedLoad):
                    document = try await SGHistoryExport.build(title: chat, options: options, period: period, migratedLoad: migratedLoad, load: load, progress: progress)
                case let .account(makeSource):
                    document = try await SGHistoryExport.buildAccount(options: options, source: makeSource(), russian: russian, progress: progress)
                }
                guard let self, !Task.isCancelled else { return }
                guard self.valid() else { self.invalidateAccess(); return }
                self.document = document
                self.status = self.summary(document)
            } catch {
                guard let self, !Task.isCancelled else { return }
                switch error {
                case SGHistoryExport.Failure.empty:
                    self.status = self.isAccount ? self.text("Нет доступных данных для экспорта.", "No eligible data to export.") : self.text("Нет доступных сообщений для экспорта.", "No eligible messages to export.")
                case let SGHistoryExport.Failure.takeoutDelay(seconds):
                    let date = DateFormatter.localizedString(from: Date(timeIntervalSinceNow: TimeInterval(seconds)), dateStyle: .short, timeStyle: .medium)
                    self.status = self.text("Telegram готовит прочие данные. Повторите после \(date) или снимите этот флажок.", "Telegram is preparing other data. Retry after \(date) or deselect Other data.")
                case SGHistoryExport.Failure.takeoutTooLarge:
                    self.status = self.text("Файл прочих данных слишком велик. Снимите флажок «Прочие данные» и повторите экспорт.", "The other data file is too large. Deselect Other data and try again.")
                case SGHistoryExport.Failure.invalidTakeout:
                    self.status = self.text("Telegram вернул повреждённый файл прочих данных. Повторите экспорт.", "Telegram returned invalid JSON for Other data. Try again.")
                default:
                    self.status = self.text("Не удалось подготовить экспорт. Проверьте доступ к данным, соединение и место на устройстве.", "Couldn’t prepare the export. Check access, connection and available storage.")
                }
            }
            self?.task = nil
            self?.update()
        }
        self.update()
    }

    private func summary(_ document: SGHistoryExport) -> String {
        var parts: [String] = []
        if let counts = document.accountCounts {
            if self.options.includes(.profile) { parts.append(self.text("Профиль", "Profile")) }
            if let contacts = counts.contacts { parts.append(self.text("Контактов \(contacts)", "Contacts \(contacts)")) }
            if let assets = counts.assets { parts.append(self.text("Медиа \(assets)", "Media items \(assets)")) }
            if let sessions = counts.sessions { parts.append(self.text("Сеансов \(sessions)", "Sessions \(sessions)")) }
            if let hasOtherData = counts.hasOtherData {
                parts.append(hasOtherData ? self.text("Прочие данные", "Other data") : self.text("Прочих данных нет", "No other data"))
            }
            if let chats = counts.chats { parts.append(self.text("Чатов \(chats)", "Chats \(chats)")) }
        }
        if document.count > 0 {
            parts.append(self.text("Сообщений \(document.count)", "Messages \(document.count)"))
        }
        if document.count > 0 || document.accountCounts?.assets != nil {
            parts.append(self.text("Файлов \(document.files)", "Files \(document.files)"))
        }
        if document.skippedFiles > 0 {
            parts.append(self.text("Пропущено файлов \(document.skippedFiles)", "Files skipped \(document.skippedFiles)"))
        }
        return parts.joined(separator: " · ")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first {
            if UserDefaults.standard.bool(forKey: "sg.extera.customSavePath") {
                let folder = url.deletingLastPathComponent()
                let bookmark = try? folder.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(bookmark, forKey: "sg.extera.historyFolder")
            }
            self.close()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return self.sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch self.sections[section] {
        case .status: return 1
        case .period: return 2
        case .account: return self.categories.count
        case .chats: return self.chatCategories.count + (self.options.hasGroupsOrChannels ? 1 : 0)
        case .format: return Options.Format.allCases.count
        case .media: return self.mediaChoices.count + 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch self.sections[section] {
        case .status: return self.chat
        case .period: return self.text("Период", "Date range")
        case .account: return self.text("Аккаунт", "Account")
        case .chats: return self.text("Чаты", "Chats")
        case .format: return self.text("Формат", "Format")
        case .media: return self.text("Вложения", "Attachments")
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if self.sections[section] == .account {
            var notes: [String] = []
            if self.options.includes(.profilePictures) || self.options.includes(.stories) {
                notes.append(self.text("Для фото профиля и своих историй действует только лимит размера файла.", "Only the file size limit applies to profile photos and your own stories."))
            }
            if self.options.includes(.profileMusic) {
                notes.append(self.text("Чтобы скачать музыку вместе со списком треков, включите «Файлы» во вложениях.", "To download music with the track list, enable Files under Attachments."))
            }
            // Explain these choices before selection. Adding the first footer to an inset group
            // also changes the spacing above its header, moving the row under the user's finger.
            notes.append(self.text("В список сеансов входят IP-адреса и время входа. Telegram может отложить выдачу прочих данных.", "Session details include IP addresses and sign-in times. Telegram may delay access to other data."))
            return notes.joined(separator: " ")
        }
        if self.sections[section] == .chats && self.options.hasGroupsOrChannels {
            return self.text("«Только мои сообщения» действует на группы и каналы. Личные чаты и диалоги с ботами выгружаются целиком.", "Only my messages applies to groups and channels. Private and bot chats include both sides.")
        }
        guard self.sections[section] == .media else { return nil }
        if self.isAccount {
            return self.text("Лимит действует на каждый файл. Слишком большие и недоступные файлы отмечаются в оглавлении аккаунта или пропускаются в чатах.", "The limit applies to each file. Oversized or unavailable files are marked in the account index or skipped in chats.")
        }
        return self.text("Выбранные вложения загрузятся из Telegram. Лимит действует на каждый файл. Вложения и два формата сохраняются в ZIP.", "Selected attachments download from Telegram. The limit applies to each file. Attachments or both formats produce a ZIP.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = self.sections[indexPath.section]
        let cell = UITableViewCell(style: section == .period ? .value1 : .default, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 0
        cell.isUserInteractionEnabled = self.task == nil
        switch section {
        case .status:
            let hint = self.isAccount ? self.text("Выбранные данные и чаты, включая архив, сохранятся в ZIP. Защищённые, скрытые и временные сообщения пропускаются.", "Selected data and chats, including archived chats, are saved in a ZIP. Protected, hidden and temporary messages are skipped.") : self.text("Обе даты входят в период. Защищённые и временные сообщения, спойлеры и неподдерживаемые записи пропускаются.", "Both dates are included. Protected or temporary messages, spoilers and unsupported entries are skipped.")
            return SGExportStatusCell(hint: hint, status: self.status, busy: self.task != nil)
        case .account, .chats:
            if section == .chats && indexPath.row == self.chatCategories.count {
                cell.selectionStyle = .none
                cell.textLabel?.text = self.text("Только мои сообщения", "Only my messages")
                let toggle = UISwitch()
                toggle.isOn = self.options.onlyMyMessages
                toggle.accessibilityLabel = cell.textLabel?.text
                toggle.addTarget(self, action: #selector(self.toggleAuthor(_:)), for: .valueChanged)
                cell.accessoryView = toggle
            } else {
                let category = (section == .account ? self.categories : self.chatCategories)[indexPath.row]
                switch category {
                case .profile: cell.textLabel?.text = self.text("Профиль", "Profile")
                case .contacts: cell.textLabel?.text = self.text("Контакты Telegram", "Telegram contacts")
                case .profilePictures: cell.textLabel?.text = self.text("Фото профиля", "Profile photos")
                case .stories: cell.textLabel?.text = self.text("Мои истории", "My stories")
                case .profileMusic: cell.textLabel?.text = self.text("Музыка профиля", "Profile music")
                case .sessions: cell.textLabel?.text = self.text("Устройства и сайты", "Devices and websites")
                case .otherData: cell.textLabel?.text = self.text("Прочие данные", "Other data")
                case .personalChats: cell.textLabel?.text = self.text("Личные чаты", "Private chats")
                case .botChats: cell.textLabel?.text = self.text("Чаты с ботами", "Bot chats")
                case .privateGroups: cell.textLabel?.text = self.text("Частные группы", "Private groups")
                case .publicGroups: cell.textLabel?.text = self.text("Публичные группы", "Public groups")
                case .privateChannels: cell.textLabel?.text = self.text("Частные каналы", "Private channels")
                case .publicChannels: cell.textLabel?.text = self.text("Публичные каналы", "Public channels")
                }
                if self.options.includes(category) { cell.accessoryType = .checkmark }
            }
        case .period:
            let start = indexPath.row == 0
            let title = start ? self.text("С", "From") : self.text("По", "Through")
            cell.selectionStyle = .none
            cell.textLabel?.text = title
            let control = UISwitch()
            control.tag = indexPath.row
            control.accessibilityLabel = start ? self.text("Задать начало периода", "Set start date") : self.text("Задать конец периода", "Set end date")
            control.addTarget(self, action: #selector(self.toggleDate(_:)), for: .valueChanged)
            if let day = start ? self.period.from : self.period.through {
                control.isOn = true
                let picker = UIDatePicker()
                picker.tag = indexPath.row
                picker.accessibilityLabel = title
                picker.datePickerMode = .date
                picker.preferredDatePickerStyle = .compact
                picker.calendar = self.period.calendar
                picker.timeZone = self.period.calendar.timeZone
                picker.minimumDate = Date(timeIntervalSince1970: 1356998400) // 2013
                picker.maximumDate = Date()
                picker.date = day
                picker.addTarget(self, action: #selector(self.dateChanged(_:)), for: .valueChanged)
                let stack = UIStackView(arrangedSubviews: [picker, control])
                stack.alignment = .center
                stack.spacing = 12
                stack.bounds.size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
                cell.accessoryView = stack
            } else {
                cell.detailTextLabel?.text = start ? self.text("С начала", "Beginning") : self.text("Сегодня", "Today")
                cell.accessoryView = control
            }
        case .format:
            cell.textLabel?.text = ["HTML", "JSON", "HTML + JSON"][indexPath.row]
            if indexPath.row == self.options.exportFormat.rawValue { cell.accessoryType = .checkmark }
        case .media:
            if indexPath.row == 0 {
                cell.selectionStyle = .none
                cell.textLabel?.text = self.text("Размер файла до", "File size limit")
                let button = UIButton(type: .system)
                button.showsMenuAsPrimaryAction = true
                button.menu = UIMenu(children: Options.limitsMiB.map { limit in
                    let bytes = limit * 1024 * 1024
                    let title = "\(limit) " + self.text("МиБ", "MiB")
                    let current = self.options.exportSizeLimit == bytes
                    if current { button.setTitle(title, for: .normal) }
                    return UIAction(title: title, state: current ? .on : .off) { [weak self] _ in
                        guard let self, self.task == nil else { return }
                        self.options.exportSizeLimit = bytes
                        self.changed()
                    }
                })
                button.sizeToFit()
                cell.accessoryView = button
            } else {
                let kind = self.mediaChoices[indexPath.row - 1]
                switch kind {
                case .photo: cell.textLabel?.text = self.text("Фото", "Photos")
                case .video: cell.textLabel?.text = self.text("Видео", "Videos")
                case .voice: cell.textLabel?.text = self.text("Голосовые сообщения", "Voice messages")
                case .videoMessage: cell.textLabel?.text = self.text("Видеосообщения", "Video messages")
                case .sticker: cell.textLabel?.text = self.text("Стикеры", "Stickers")
                case .gif: cell.textLabel?.text = "GIF"
                case .file: cell.textLabel?.text = self.text("Файлы", "Files")
                }
                if self.options.includes(kind) { cell.accessoryType = .checkmark }
            }
        }
        if cell.accessoryType == .checkmark { cell.accessibilityTraits.insert(.selected) }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard self.task == nil else { return }
        switch self.sections[indexPath.section] {
        case .account: self.options.exportTypes ^= self.categories[indexPath.row].rawValue
        case .chats where self.chatCategories.indices.contains(indexPath.row): self.options.exportTypes ^= self.chatCategories[indexPath.row].rawValue
        case .format:
            self.options.exportFormat = Options.Format.allCases[indexPath.row]
        case .media where indexPath.row > 0:
            self.options.exportMediaTypes ^= self.mediaChoices[indexPath.row - 1].rawValue
        default: return
        }
        self.changed()
    }

    @objc private func toggleAuthor(_ control: UISwitch) {
        guard self.task == nil else { return }
        self.options.onlyMyMessages = control.isOn
        self.changed()
    }

    @objc private func toggleDate(_ control: UISwitch) {
        guard self.task == nil else { return }
        let start = control.tag == 0
        let initial = start ? (self.period.through ?? Date()) : Date()
        self.period.set(control.isOn ? initial : nil, start: start)
        self.changed()
    }

    @objc private func dateChanged(_ picker: UIDatePicker) {
        guard self.task == nil else { return }
        self.period.set(picker.date, start: picker.tag == 0)
        self.changed()
    }

    private func changed() {
        self.document = nil
        self.status = nil
        Options.current = self.options
        self.update()
    }
}
