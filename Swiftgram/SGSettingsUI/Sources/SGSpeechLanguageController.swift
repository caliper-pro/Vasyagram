import LocalAudioTranscription
import SGSimpleSettings
import UIKit

/// Keep a restored choice visible even on an iPhone without the corresponding speech model.
final class SGSpeechLanguageController: UITableViewController {
    private let russian: Bool
    private let supported: (String) -> Bool
    private var languages: [String] = []
    private var unavailable: String?

    init(russian: Bool, supported: @escaping (String) -> Bool = supportsLocalAudioTranscription) {
        self.russian = russian
        self.supported = supported
        super.init(style: .insetGrouped)
        self.title = russian ? "Расшифровка голосовых" : "Voice transcription"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func name(_ code: String) -> String {
        if code == SGSpeechSettings.automatic { return self.russian ? "Автоматически" : "Automatic" }
        return Locale(identifier: self.russian ? "ru" : "en").localizedString(forLanguageCode: code) ?? code
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let current = SGSpeechSettings.recognitionLanguage
        self.unavailable = nil
        let available = SGSpeechSettings.languages.filter { code in
            guard let locale = SGSpeechSettings.locale(for: code) else { return false }
            if self.supported(locale) { return true }
            if current == code { self.unavailable = code }
            return false
        }
        self.languages = [SGSpeechSettings.automatic] + [self.unavailable].compactMap { $0 } + available.sorted {
            self.name($0).localizedCaseInsensitiveCompare(self.name($1)) == .orderedAscending
        }
        self.tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : self.languages.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        return self.russian ? "Язык распознавания" : "Recognition language"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return self.russian ? "Apple Intelligence расставляет знаки препинания в локальных расшифровках на поддерживаемых языках в iOS 26 и новее." : "Apple Intelligence can punctuate local transcripts in supported languages on iOS 26 or later."
        }
        return self.russian ? "Выберите язык, чтобы распознавать загруженные голосовые на устройстве. Автоматический режим возвращает обычный способ расшифровки." : "Choose a language to transcribe downloaded voice messages on this device. Automatic restores your usual transcription service."
    }

    @objc private func togglePunctuation(_ sender: UISwitch) {
        SGSpeechSettings.postprocessingWithAi = sender.isOn
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 0
        if indexPath.section == 0 {
            let toggle = UISwitch()
            toggle.isOn = SGSpeechSettings.postprocessingWithAi
            toggle.addTarget(self, action: #selector(togglePunctuation(_:)), for: .valueChanged)
            toggle.accessibilityLabel = self.russian ? "Пунктуация с ИИ" : "AI punctuation"
            cell.textLabel?.text = toggle.accessibilityLabel
            cell.accessoryView = toggle
            cell.selectionStyle = .none
            return cell
        }
        let code = self.languages[indexPath.row]
        cell.textLabel?.text = self.name(code)
        cell.accessibilityIdentifier = "voice.language." + code
        if code == SGSpeechSettings.recognitionLanguage {
            cell.accessoryType = .checkmark
            cell.accessibilityTraits.insert(.selected)
        }
        if code == self.unavailable {
            cell.detailTextLabel?.text = self.russian ? "Недоступен на этом устройстве" : "Unavailable on this device"
            cell.detailTextLabel?.numberOfLines = 0
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            cell.accessibilityTraits.insert(.notEnabled)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        let code = self.languages[indexPath.row]
        guard code != self.unavailable else { return }
        SGSpeechSettings.recognitionLanguage = code
        for path in tableView.indexPathsForVisibleRows ?? [] where path.section == 1 {
            guard let cell = tableView.cellForRow(at: path) else { continue }
            let selected = path == indexPath
            cell.accessoryType = selected ? .checkmark : .none
            if selected { cell.accessibilityTraits.insert(.selected) }
            else { cell.accessibilityTraits.remove(.selected) }
        }
    }
}
