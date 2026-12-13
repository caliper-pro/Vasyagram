import UIKit

/// One message per sheet. Switching roles or leaving the sheet cancels the previous request.
final class SGMessageGenerationController: UITableViewController {
    typealias Role = SGMessageGeneration.Role
    typealias Generate = (Role, String, String) async throws -> String

    private let message: String
    private let russian: Bool
    private let generate: Generate
    private let valid: () -> Bool
    private let insert: ((String) -> Bool)?
    private var request: Task<Void, Never>?
    private var role: Role?
    private var answer: String?
    private var errorText: String?
    private var invalidated = false

    init(message: String, russian: Bool, generate: @escaping Generate = SGMessageGeneration.generate, valid: @escaping () -> Bool, insert: ((String) -> Bool)?) {
        self.message = message
        self.russian = russian
        self.generate = generate
        self.valid = valid
        self.insert = insert
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { self.request?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.russian ? "На устройстве" : "On device"
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(self.close))
        if self.insert != nil {
            self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: self.russian ? "Вставить" : "Insert", style: .plain, target: self, action: #selector(self.insertAnswer))
            self.navigationItem.rightBarButtonItem?.isEnabled = false
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if self.view.window == nil { self.request?.cancel() }
    }

    @objc private func close() {
        self.request?.cancel()
        self.dismiss(animated: true)
    }

    @objc private func insertAnswer() {
        guard let answer = self.answer, let insert = self.insert else { return }
        guard self.valid(), insert(answer) else { self.invalidate(); return }
        self.close()
    }

    private func invalidate() {
        self.invalidated = true
        self.request?.cancel()
        self.request = nil
        self.answer = nil
        self.navigationItem.rightBarButtonItem?.isEnabled = false
        self.tableView.reloadData()
    }

    private func run(_ role: Role, prompt: String = "") {
        guard !self.invalidated, self.valid() else { self.invalidate(); return }
        self.request?.cancel()
        self.role = role
        self.answer = nil
        self.errorText = nil
        self.navigationItem.rightBarButtonItem?.isEnabled = false
        self.request = Task { @MainActor [weak self, generate, message] in
            guard !Task.isCancelled else { return }
            let value = try? await generate(role, prompt, message).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !Task.isCancelled else { return }
            guard self.valid() else { self.invalidate(); return }
            self.request = nil
            if let value, !value.isEmpty {
                self.answer = value
                self.navigationItem.rightBarButtonItem?.isEnabled = true
            } else {
                self.errorText = self.russian ? "Модель не смогла обработать текст. Попробуйте другой запрос или более короткое сообщение на поддерживаемом языке." : "The model couldn’t process this text. Try another prompt or a shorter message in a supported language."
            }
            self.tableView.reloadData()
            self.tableView.scrollToRow(at: IndexPath(row: 0, section: 2), at: .none, animated: true)
        }
        self.tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        if self.invalidated { return 1 }
        return self.role == nil ? 2 : 3
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 1 ? Role.allCases.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !self.invalidated else { return nil }
        switch section {
        case 0: return self.russian ? "Сообщение" : "Message"
        case 1: return self.russian ? "Что сделать с текстом?" : "What would you like to do?"
        default: return self.russian ? "Результат" : "Result"
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        cell.selectionStyle = .none
        if self.invalidated {
            content.text = self.russian ? "Сообщение или права доступа изменились. Откройте меню заново." : "The message or permissions changed. Reopen the menu."
        } else if indexPath.section == 0 {
            content.text = self.message
            content.textProperties.numberOfLines = 4
        } else if indexPath.section == 1 {
            let role = Role.allCases[indexPath.row]
            content.text = role.title(russian: self.russian)
            content.textProperties.color = self.view.tintColor
            cell.selectionStyle = .default
            cell.accessibilityTraits.insert(.button)
            if self.role == role { cell.accessoryType = .checkmark }
        } else {
            content.text = self.answer ?? self.errorText ?? (self.russian ? "Генерация…" : "Generating…")
            if self.request != nil {
                let progress = UIActivityIndicatorView(style: .medium)
                progress.startAnimating()
                cell.accessoryView = progress
            }
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !self.invalidated, indexPath.section == 1 else { return }
        let role = Role.allCases[indexPath.row]
        guard role == .custom else { self.run(role); return }
        let alert = UIAlertController(title: role.title(russian: self.russian), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = self.russian ? "Например, выдели даты" : "For example, list the dates"
        }
        alert.addAction(UIAlertAction(title: self.russian ? "Отмена" : "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: self.russian ? "Выполнить" : "Generate", style: .default, handler: { [weak self, weak alert] _ in
            guard let prompt = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else { return }
            self?.run(.custom, prompt: prompt)
        }))
        self.present(alert, animated: true)
    }
}
