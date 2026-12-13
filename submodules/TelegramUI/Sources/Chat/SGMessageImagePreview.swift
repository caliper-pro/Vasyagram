import UIKit

final class SGMessageImagePreview: UITableViewController {
    private let messages: [SGExportMessage]
    private let russian: Bool
    private let dark: Bool
    private var options: SGMessageImageOptions
    private let saveOptions: (SGMessageImageOptions) -> Void
    private let validate: (@escaping (Bool) -> Void) -> Void
    private let queue = OperationQueue()
    private var operation: BlockOperation?
    private var failed = false
    private var invalidated = false
    private var document: SGMessageImageExport?
    private var controls: [(String, WritableKeyPath<SGMessageImageOptions, Bool>)] = []

    init(messages: [SGExportMessage], options: SGMessageImageOptions, russian: Bool, dark: Bool, saveOptions: @escaping (SGMessageImageOptions) -> Void, validate: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.messages = messages
        self.russian = russian
        self.dark = dark
        self.options = options
        self.saveOptions = saveOptions
        self.validate = validate
        super.init(style: .insetGrouped)
        self.queue.maxConcurrentOperationCount = 1
        self.queue.qualityOfService = .userInitiated
        if messages.contains(where: { $0.channel != nil }) {
            self.controls.append((russian ? "Название канала" : "Channel name", \.source))
        }
        if messages.contains(where: { $0.author != nil }) {
            self.controls.append((russian ? "Имена авторов" : "Author names", \.authors))
        }
        self.controls.append((russian ? "Время сообщений" : "Message times", \.time))
        self.controls.append((russian ? "Водяной знак" : "Watermark", \.watermark))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        self.queue.cancelAllOperations()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.russian ? "Экспорт в PNG" : "Export as PNG"
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(self.close))
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(self.share))
        self.tableView.allowsSelection = false
        self.tableView.estimatedRowHeight = 52
        self.render()
    }

    private func render() {
        self.operation?.cancel()
        self.navigationItem.rightBarButtonItem?.isEnabled = false
        // A previous render can still contain the names the user has just hidden.
        self.document = nil
        self.failed = false
        if self.tableView.window != nil { self.tableView.reloadData() }
        let operation = BlockOperation()
        self.operation = operation
        operation.addExecutionBlock { [weak self, weak operation, messages, options, dark] in
            guard let operation, !operation.isCancelled else { return }
            let result = try? SGMessageImageExport.render(messages: messages, options: options, dark: dark, cancelled: { operation.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operation === operation, !operation.isCancelled else { return }
                self.operation = nil
                self.document = result
                self.failed = result == nil
                self.navigationItem.rightBarButtonItem?.isEnabled = result != nil
                self.tableView.reloadData()
            }
        }
        self.queue.addOperation(operation)
    }

    @objc private func close() {
        self.dismiss(animated: true)
    }

    @objc private func share() {
        guard let document = self.document, let button = self.navigationItem.rightBarButtonItem, button.isEnabled else { return }
        button.isEnabled = false
        self.validate { [weak self] allowed in
            guard let self, self.document === document, self.operation == nil, self.view.window != nil else { return }
            guard allowed else {
                self.document = nil
                self.invalidated = true
                self.tableView.reloadData()
                return
            }
            button.isEnabled = true
            let activity = UIActivityViewController(activityItems: document.pages.map(\.url), applicationActivities: nil)
            if #available(iOS 16.0, *) {
                activity.popoverPresentationController?.sourceItem = button
            } else {
                activity.popoverPresentationController?.barButtonItem = button
            }
            activity.completionWithItemsHandler = { [weak self, document] _, completed, _, _ in
                withExtendedLifetime(document) {
                    if completed { self?.close() }
                }
            }
            self.present(activity, animated: true)
        }
    }

    @objc private func changeOption(_ sender: UISwitch) {
        guard !self.invalidated else { return }
        self.options[keyPath: self.controls[sender.tag].1] = sender.isOn
        self.saveOptions(self.options)
        self.render()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? self.controls.count : self.document?.pages.count ?? 0
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if self.invalidated {
            return self.russian ? "Сообщения изменились или стали недоступны. Закройте предпросмотр и проверьте выбор." : "Messages changed or became unavailable. Close the preview and check your selection."
        }
        if self.failed {
            return self.russian ? "Не удалось создать PNG. Проверьте доступность сообщений и фото." : "Cannot create PNG. Check that the messages and photos are still available."
        }
        guard let document = self.document else { return self.russian ? "Подготовка…" : "Preparing…" }
        let title = self.russian ? "Предпросмотр" : "Preview"
        return document.pages.count == 1 ? title : "\(title) · \(document.pages.count) PNG"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            let (title, key) = self.controls[indexPath.row]
            var content = cell.defaultContentConfiguration()
            content.text = title
            cell.contentConfiguration = content
            let toggle = UISwitch()
            toggle.accessibilityLabel = title
            toggle.tag = indexPath.row
            toggle.isEnabled = !self.invalidated
            toggle.isOn = self.options[keyPath: key]
            toggle.addTarget(self, action: #selector(self.changeOption(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            return cell
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if let page = self.document?.pages[indexPath.row] {
            let image = UIImageView(image: UIImage(contentsOfFile: page.url.path))
            image.contentMode = .scaleAspectFit
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(image)
            NSLayoutConstraint.activate([
                image.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                image.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                image.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                image.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
                image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: page.aspectRatio)
            ])
        }
        return cell
    }
}
