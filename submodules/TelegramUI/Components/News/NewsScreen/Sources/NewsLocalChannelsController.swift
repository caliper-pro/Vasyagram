import Foundation
import UIKit
import AccountContext
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

/// Edits a snapshot. Reopen the feed once on Done, even when many subscriptions changed.
final class NewsLocalChannelsController: UITableViewController, UISearchResultsUpdating {
    private typealias Channel = (id: Int64, title: String, archived: Bool)
    private let account: Account
    private let russian: Bool
    private let applied: () -> Void
    private let channelsDisposable = MetaDisposable()
    private let search = UISearchController(searchResultsController: nil)
    private var settings: SGLocalFeedSettings
    private var channels: [Channel] = []
    private var visibleChannels: [Channel] = []
    private var query = ""
    private var showHidden = false
    private var categories: [SGLocalFeedSettings.Category] {
        self.settings.categories.filter { self.showHidden || !$0.isHidden }
    }

    init(context: AccountContext, applied: @escaping () -> Void) {
        self.account = context.account
        self.russian = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
        self.applied = applied
        self.settings = SGLocalFeedSettings.load(accountId: context.account.id.int64)
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        self.channelsDisposable.dispose()
    }

    private func text(_ ru: String, _ en: String) -> String { self.russian ? ru : en }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.text("Каналы и категории", "Channels and categories")
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(save))
        self.search.searchBar.placeholder = self.text("Найти канал", "Find a channel")
        self.search.obscuresBackgroundDuringPresentation = false
        self.search.searchResultsUpdater = self
        self.navigationItem.searchController = self.search
        self.definesPresentationContext = true
        self.tableView.register(UITableViewCell.self, forCellReuseIdentifier: "channel")
        self.channelsDisposable.set((localFeedChannelChoices(account: self.account)
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] channels in
            self?.channels = channels
            self?.filterChannels()
        }))
    }

    @objc private func cancel() {
        self.navigationController?.dismiss(animated: true)
    }

    @objc private func save() {
        guard self.settings != SGLocalFeedSettings.load(accountId: self.account.id.int64) else {
            self.cancel()
            return
        }
        do {
            try self.settings.save(accountId: self.account.id.int64)
            self.navigationController?.dismiss(animated: true, completion: self.applied)
        } catch {
            self.showError(self.text("Не удалось сохранить настройки", "Could not save settings"))
        }
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        self.present(alert, animated: true)
    }

    func updateSearchResults(for searchController: UISearchController) {
        self.query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.filterChannels()
    }

    private func filterChannels() {
        self.visibleChannels = self.channels.filter { channel in
            (self.settings.includeArchived || !channel.archived) && (self.query.isEmpty || channel.title.localizedStandardContains(self.query))
        }
        self.tableView.reloadData()
    }

    @objc private func archiveChanged(_ sender: UISwitch) {
        self.settings.includeArchived = sender.isOn
        self.filterChannels()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 2 { return self.visibleChannels.count }
        if !self.query.isEmpty { return 0 }
        if section == 0 { return 1 }
        return self.categories.count + 2 + (self.settings.categories.contains(where: { $0.isHidden }) ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 1 && self.query.isEmpty { return self.text("Категории", "Categories") }
        if section == 2 { return self.settings.selectedCategory?.title ?? self.text("Основная лента", "Main feed") }
        return nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1 && self.query.isEmpty {
            return self.text("Выберите категорию и отметьте каналы ниже. Исключения основной ленты не действуют в категориях.", "Select a category and check its channels below. Main feed exclusions do not apply to categories.")
        }
        if section == 2 {
            if self.visibleChannels.isEmpty { return self.text("Каналы не найдены", "No channels found") }
            return self.text("В ленте видны до 40 самых активных из отмеченных каналов.", "The feed shows up to 40 of the most active checked channels.")
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "channel", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .default
        let row = indexPath.row
        switch indexPath.section {
        case 0:
            content.text = self.text("Включить архив", "Include archived channels")
            let toggle = UISwitch()
            toggle.isOn = self.settings.includeArchived
            toggle.addTarget(self, action: #selector(archiveChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
        case 1:
            if row == 0 {
                content.text = self.text("Основная лента", "Main feed")
                content.image = UIImage(systemName: self.settings.selectedId == nil ? "checkmark.circle.fill" : "circle")
            } else if row <= self.categories.count {
                let category = self.categories[row - 1]
                content.text = category.title
                content.secondaryText = category.isHidden ? self.text("Скрыта", "Hidden") : nil
                content.image = UIImage(systemName: category.isHidden ? "eye.slash" : (category.id == self.settings.selectedId ? "checkmark.circle.fill" : "circle"))
                let more = UIButton(type: .system)
                more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
                more.frame.size = CGSize(width: 44, height: 44)
                more.accessibilityLabel = self.text("Изменить категорию", "Edit category")
                more.showsMenuAsPrimaryAction = true
                more.menu = self.categoryMenu(category)
                cell.accessoryView = more
            } else if row == self.categories.count + 1 {
                content.text = self.text("Создать категорию", "New category")
                content.image = UIImage(systemName: "plus.circle")
                content.textProperties.color = tableView.tintColor
            } else {
                content.text = self.showHidden ? self.text("Убрать скрытые", "Hide hidden categories") : self.text("Показать скрытые", "Show hidden categories")
                content.textProperties.color = tableView.tintColor
            }
        default:
            let channel = self.visibleChannels[row]
            content.text = channel.title
            content.secondaryText = channel.archived ? self.text("Архив", "Archived") : nil
            cell.accessoryType = self.settings.includes(channel.id) ? .checkmark : .none
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = indexPath.row
        if indexPath.section == 2 {
            let id = self.visibleChannels[row].id
            self.settings.setIncluded(!self.settings.includes(id), channel: id)
            tableView.cellForRow(at: indexPath)?.accessoryType = self.settings.includes(id) ? .checkmark : .none
        } else if indexPath.section == 1 {
            if row == 0 {
                self.settings.select(nil)
            } else if row <= self.categories.count {
                let category = self.categories[row - 1]
                if category.isHidden { self.settings.setHidden(false, id: category.id) }
                self.settings.select(category.id)
            } else if row == self.categories.count + 1 {
                self.editCategory(nil)
                return
            } else {
                self.showHidden.toggle()
            }
            tableView.reloadData()
        }
    }

    private func categoryMenu(_ category: SGLocalFeedSettings.Category) -> UIMenu {
        return UIMenu(children: [
            UIAction(title: self.text("Переименовать", "Rename"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.editCategory(category)
            },
            UIAction(title: category.isHidden ? self.text("Показать", "Show") : self.text("Скрыть", "Hide"), image: UIImage(systemName: category.isHidden ? "eye" : "eye.slash")) { [weak self] _ in
                self?.settings.setHidden(!category.isHidden, id: category.id)
                self?.tableView.reloadData()
            },
            UIAction(title: self.text("Удалить", "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.settings.removeCategory(category.id)
                self?.tableView.reloadData()
            }
        ])
    }

    private func editCategory(_ category: SGLocalFeedSettings.Category?) {
        let alert = UIAlertController(title: self.text("Название категории", "Category name"), message: nil, preferredStyle: .alert)
        alert.addTextField { field in field.text = category?.title }
        alert.addAction(UIAlertAction(title: self.text("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("Готово", "Done"), style: .default) { [weak self, weak alert] _ in
            guard let self, let title = alert?.textFields?.first?.text else { return }
            guard self.settings.saveCategory(id: category?.id, title: title) else {
                self.showError(self.text("Введите уникальное название от 1 до 40 символов", "Enter a unique name of 1 to 40 characters"))
                return
            }
            self.tableView.reloadData()
        })
        self.present(alert, animated: true)
    }
}
