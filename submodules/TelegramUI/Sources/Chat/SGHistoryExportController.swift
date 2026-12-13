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
    private let chat: String
    private let russian: Bool
    private let valid: () -> Bool
    private let load: SGHistoryExport.Load
    private let migratedLoad: SGHistoryExport.Load?
    private var options = Options.current
    private var period = SGHistoryExport.Period()
    private var task: Task<Void, Never>?
    private var document: SGHistoryExport?
    private var status: String?

    init(chat: String, russian: Bool, valid: @escaping () -> Bool, migratedLoad: SGHistoryExport.Load? = nil, load: @escaping SGHistoryExport.Load) {
        self.chat = chat
        self.russian = russian
        self.valid = valid
        self.load = load
        self.migratedLoad = migratedLoad
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { self.task?.cancel() }

    private func text(_ ru: String, _ en: String) -> String { self.russian ? ru : en }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.text("Экспорт истории", "Export history")
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(self.close))
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, style: .plain, target: self, action: #selector(self.performAction))
        self.update()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if self.navigationController?.presentingViewController == nil { self.task?.cancel() }
    }

    private func update() {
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

    @objc private func performAction() {
        if let task = self.task {
            task.cancel()
            self.task = nil
            self.status = nil
            self.update()
            return
        }
        guard self.valid() else {
            self.document = nil
            self.status = self.text("Доступ к чату изменился. Откройте его заново.", "Chat access changed. Reopen the chat.")
            self.update()
            self.navigationItem.rightBarButtonItem?.isEnabled = false
            return
        }
        if let url = self.document?.output {
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            picker.delegate = self
            self.present(picker, animated: true)
            return
        }
        self.status = self.text("Загрузка истории…", "Loading history…")
        self.task = Task { @MainActor [weak self, options, period, chat, load, migratedLoad] in
            do {
                let document = try await SGHistoryExport.build(title: chat, options: options, period: period, migratedLoad: migratedLoad, load: load, progress: { [weak self] count, files in
                    guard let self, !Task.isCancelled else { return }
                    self.status = self.text("Сообщений \(count) · Файлов \(files)", "Messages \(count) · Files \(files)")
                    (self.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? SGExportStatusCell)?.statusLabel.text = self.status
                })
                guard let self, !Task.isCancelled else { return }
                guard self.valid() else { throw SGHistoryExport.Failure.unavailable }
                self.document = document
                var status = self.text("Сообщений \(document.count) · Файлов \(document.files)", "Messages \(document.count) · Files \(document.files)")
                if document.skippedFiles > 0 {
                    status += self.text("\nНедоступны или превышают лимит — \(document.skippedFiles)", "\nUnavailable or over the limit — \(document.skippedFiles)")
                }
                self.status = status
            } catch {
                guard let self, !Task.isCancelled else { return }
                if case SGHistoryExport.Failure.empty = error {
                    self.status = self.text("Нет доступных сообщений для экспорта.", "No eligible messages to export.")
                } else {
                    self.status = self.text("Не удалось подготовить историю. Проверьте доступ к чату, соединение и место на устройстве.", "Couldn’t prepare the history. Check chat access, connection and available storage.")
                }
            }
            self?.task = nil
            self?.update()
        }
        self.update()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if !urls.isEmpty { self.close() }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 4 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1
        case 1: return 2
        case 2: return Options.Format.allCases.count
        default: return Options.Media.allCases.count + 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return [self.chat, self.text("Период", "Date range"), self.text("Формат", "Format"), self.text("Вложения", "Attachments")][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 3 else { return nil }
        return self.text("Выбранные вложения загрузятся из Telegram. Лимит действует на каждый файл. Вложения и два формата сохраняются в ZIP.", "Selected attachments download from Telegram. The limit applies to each file. Attachments or both formats produce a ZIP.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: indexPath.section == 1 ? .value1 : .default, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 0
        cell.isUserInteractionEnabled = self.task == nil
        switch indexPath.section {
        case 0:
            let hint = self.text("Обе даты входят в период. Защищённые и временные сообщения, спойлеры и неподдерживаемые записи пропускаются.", "Both dates are included. Protected or temporary messages, spoilers and unsupported entries are skipped.")
            return SGExportStatusCell(hint: hint, status: self.status, busy: self.task != nil)
        case 1:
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
        case 2:
            cell.textLabel?.text = ["HTML", "JSON", "HTML + JSON"][indexPath.row]
            if indexPath.row == self.options.exportFormat.rawValue { cell.accessoryType = .checkmark }
        default:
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
                let kind = Options.Media.allCases[indexPath.row - 1]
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
        if indexPath.section == 2 {
            self.options.exportFormat = Options.Format.allCases[indexPath.row]
        } else if indexPath.section == 3, indexPath.row > 0 {
            self.options.exportMediaTypes ^= Options.Media.allCases[indexPath.row - 1].rawValue
        } else { return }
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
