//
//  TranslationPreferencesViewController.swift
//  Reynard
//

import UIKit

struct TranslationLanguage {
    let name: String
    let code: String
}

enum TranslationLanguageCatalog {
    static let all: [TranslationLanguage] = [
        TranslationLanguage(name: "简体中文", code: "zh-CN"),
        TranslationLanguage(name: "繁體中文", code: "zh-TW"),
        TranslationLanguage(name: "English", code: "en"),
        TranslationLanguage(name: "日本語", code: "ja"),
        TranslationLanguage(name: "한국어", code: "ko"),
        TranslationLanguage(name: "Français", code: "fr"),
        TranslationLanguage(name: "Deutsch", code: "de"),
        TranslationLanguage(name: "Русский", code: "ru"),
    ]
    
    static func name(for code: String) -> String {
        return all.first { $0.code == code }?.name ?? code
    }
}

final class TranslationPreferencesViewController: SettingsTableViewController {
    private enum Row: CaseIterable {
        case targetLanguage
    }
    
    init() {
        super.init(style: .insetGrouped)
        title = NSLocalizedString("Translation", comment: "")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return Row.allCases.count
    }
    
    override func sectionText(for section: Int) -> SettingsSectionText {
        return SettingsSectionText(
            headerTitle: nil,
            footerTitle: NSLocalizedString("Used for in-place translation and Baidu Translate webpage translation", comment: "")
        )
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = SettingsTableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.text = NSLocalizedString("Target Language", comment: "")
        cell.detailTextLabel?.text = TranslationLanguageCatalog.name(
            for: Prefs.TranslationSettings.targetLanguage
        )
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessoryType = .disclosureIndicator
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        defer { tableView.deselectRow(at: indexPath, animated: true) }
        navigationController?.pushViewController(
            TranslationLanguagePreferencesViewController(),
            animated: true
        )
    }
}

final class TranslationLanguagePreferencesViewController: SettingsTableViewController {
    private let languages = TranslationLanguageCatalog.all
    
    init() {
        super.init(style: .insetGrouped)
        title = NSLocalizedString("Target Language", comment: "")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return languages.count
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = SettingsTableViewCell(style: .default, reuseIdentifier: nil)
        let language = languages[indexPath.row]
        cell.textLabel?.text = language.name
        cell.accessoryType = language.code == Prefs.TranslationSettings.targetLanguage
            ? .checkmark
            : .none
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        defer { tableView.deselectRow(at: indexPath, animated: true) }
        Prefs.TranslationSettings.targetLanguage = languages[indexPath.row].code
        navigationController?.popViewController(animated: true)
    }
}