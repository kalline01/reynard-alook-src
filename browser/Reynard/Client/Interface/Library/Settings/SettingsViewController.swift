//
//  SettingsViewController.swift
//  Reynard
//
//  Created by Minh Ton on 18/6/26.
//

import UIKit

final class SettingsViewController: SettingsTableViewController {
    enum Section: Int, CaseIterable {
        case general
        case quick
        case privacy
        case dataManagement
        case advanced
        case about
        
        var text: SettingsSectionText {
            switch self {
            case .general:
                return SettingsSectionText(headerTitle: NSLocalizedString("General", comment: ""))
            case .quick:
                return SettingsSectionText(headerTitle: NSLocalizedString("Quick Settings", comment: ""))
            case .privacy:
                return SettingsSectionText(headerTitle: NSLocalizedString("Privacy", comment: ""))
            case .dataManagement:
                return SettingsSectionText(headerTitle: NSLocalizedString("Data Management", comment: ""))
            case .advanced:
                return SettingsSectionText(headerTitle: NSLocalizedString("Advanced", comment: ""))
            case .about:
                return SettingsSectionText(headerTitle: NSLocalizedString("About", comment: ""))
            }
        }
    }
    
    private let generalSection = GeneralSettingsSection()
    private let quickSection = QuickSettingsSection()
    private let privacySection = PrivacySettingsSection()
    private let dataManagementSection = DataManagementSettingsSection()
    private let advancedSection = AdvancedSettingsSection()
    private let aboutSection = AboutSettingsSection()
    
    var isStandalonePresentation = false
    
    var displayedSections: [Section] {
        return Section.allCases
    }
    
    // MARK: - Lifecycle
    
    init() {
        super.init(style: .insetGrouped)
        configureViewController()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        observeAppUpdate()
        quickSection.refreshDisplayedState()
        if isStandalonePresentation {
            installCloseButtonIfNeeded()
        }
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        quickSection.refreshDisplayedState()
        tableView.reloadData()
    }
    
    // MARK: - Table Data Source
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        displayedSections.count
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard displayedSections.indices.contains(section) else {
            return 0
        }
        
        switch displayedSections[section] {
        case .general:
            return generalSection.rowCount
        case .quick:
            return quickSection.rowCount
        case .privacy:
            return privacySection.rowCount
        case .dataManagement:
            return dataManagementSection.rowCount
        case .advanced:
            return advancedSection.rowCount
        case .about:
            return aboutSection.rowCount
        }
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard displayedSections.indices.contains(indexPath.section) else {
            return UITableViewCell()
        }
        
        switch displayedSections[indexPath.section] {
        case .general:
            return generalSection.cell(at: indexPath.row)
        case .quick:
            return quickSection.cell(at: indexPath.row)
        case .privacy:
            return privacySection.cell(at: indexPath.row)
        case .dataManagement:
            return dataManagementSection.cell(at: indexPath.row)
        case .advanced:
            return advancedSection.cell(at: indexPath.row)
        case .about:
            let cell = aboutSection.cell(at: indexPath.row)
            if aboutSection.isAppVersionRow(at: indexPath.row) {
                let gestureRecognizer = UITapGestureRecognizer(
                    target: self,
                    action: #selector(revealExperimentalFeatures(_:))
                )
                gestureRecognizer.numberOfTapsRequired = 10
                cell.addGestureRecognizer(gestureRecognizer)
            }
            return cell
        }
    }
    
    // MARK: - Table Delegate
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        defer { tableView.deselectRow(at: indexPath, animated: true) }
        guard displayedSections.indices.contains(indexPath.section) else {
            return
        }
        
        switch displayedSections[indexPath.section] {
        case .general:
            generalSection.selectRow(at: indexPath.row, from: self)
        case .quick:
            break
        case .privacy:
            privacySection.selectRow(at: indexPath.row, from: self)
        case .dataManagement:
            dataManagementSection.selectRow(at: indexPath.row, from: self)
        case .advanced:
            advancedSection.selectRow(at: indexPath.row, from: self)
        case .about:
            aboutSection.selectRow(at: indexPath.row, from: self)
        }
    }
    
    override func sectionText(for section: Int) -> SettingsSectionText {
        guard displayedSections.indices.contains(section) else {
            return SettingsSectionText()
        }
        return displayedSections[section].text
    }
    
    // MARK: - View Setup
    
    private func configureViewController() {
        title = NSLocalizedString("Settings", comment: "")
    }
    
    private func installCloseButtonIfNeeded() {
        if #available(iOS 26.0, *) {
            let button = UIBarButtonItem(
                barButtonSystemItem: .close,
                target: self,
                action: #selector(closeSettings)
            )
            button.tintColor = .label
            navigationItem.rightBarButtonItem = button
            return
        }
        
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(closeSettings)
        )
    }
    
    @objc private func closeSettings() {
        if let navigationController, navigationController.presentingViewController != nil {
            navigationController.dismiss(animated: true)
            return
        }
        dismiss(animated: true)
    }
    
    private func observeAppUpdate() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appUpdateDidBecomeAvailable),
            name: .appUpdateAvailable,
            object: nil
        )
    }
    
    @objc private func appUpdateDidBecomeAvailable() {
        tableView.reloadData()
    }
    
    @objc private func revealExperimentalFeatures(_ gestureRecognizer: UITapGestureRecognizer) {
        guard gestureRecognizer.state == .ended,
              aboutSection.revealExperimentalFeatures(),
              let section = displayedSections.firstIndex(of: .about) else {
            return
        }
        
        tableView.insertRows(
            at: [IndexPath(row: 0, section: section)],
            with: .automatic
        )
    }
}