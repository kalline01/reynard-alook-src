//
//  UpdatesPreferencesViewController.swift
//  Reynard
//

import UIKit

final class UpdatesPreferencesViewController: SettingsTableViewController {
    private let updatesSection = UpdatesSettingsSection()
    
    private var allowUpdate: Bool {
        let unsandboxed = getEntitlementValue("com.apple.private.security.no-sandbox")
        return !unsandboxed || BrowserUpdates.shared.installedThroughTrollStore
    }
    
    init() {
        super.init(style: .insetGrouped)
        title = NSLocalizedString("Check for Updates", comment: "")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return updatesSection.rowCount(allowUpdate: allowUpdate)
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        return updatesSection.cell(
            at: indexPath.row,
            allowUpdate: allowUpdate,
            tintColor: view.tintColor
        )
    }
    
    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return updatesSection.rowHeight(at: indexPath.row, allowUpdate: allowUpdate, in: tableView)
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        defer { tableView.deselectRow(at: indexPath, animated: true) }
        updatesSection.selectRow(at: indexPath.row, allowUpdate: allowUpdate, from: self)
    }
    
    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        if allowUpdate, BrowserUpdates.shared.installedThroughTrollStore {
            return updatesSection.trollStoreFooterView()
        }
        if !allowUpdate {
            return updatesSection.unsupportedUpdatesFooterView()
        }
        return nil
    }
}