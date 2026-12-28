//
//  QuickSettingsSection.swift
//  Reynard
//

import GeckoView
import UIKit

enum WebsiteAppearancePolicyController {
    // layout.css.prefers-color-scheme.content-override: 0 = dark, 2 = system
    static func applyForceDarkMode() {
        GeckoRuntime.setDefaultPrefs([
            "layout.css.prefers-color-scheme.content-override": Prefs.WebsiteSettings.forceDarkMode ? 0 : 2
        ])
    }
    
    // permissions.default.image: 1 = allow, 2 = block
    static func applyBlockImages() {
        GeckoRuntime.setDefaultPrefs([
            "permissions.default.image": Prefs.WebsiteSettings.blockImages ? 2 : 1
        ])
    }
}

final class QuickSettingsSection: NSObject {
    enum Row: CaseIterable {
        case swipeAnywhereBack
        case forceDarkMode
        case blockImages
    }
    
    private let swipeAnywhereBackSwitch = UISwitch()
    private let forceDarkModeSwitch = UISwitch()
    private let blockImagesSwitch = UISwitch()
    
    var rowCount: Int {
        return Row.allCases.count
    }
    
    override init() {
        super.init()
        swipeAnywhereBackSwitch.addTarget(self, action: #selector(swipeAnywhereBackSwitchChanged), for: .valueChanged)
        forceDarkModeSwitch.addTarget(self, action: #selector(forceDarkModeSwitchChanged), for: .valueChanged)
        blockImagesSwitch.addTarget(self, action: #selector(blockImagesSwitchChanged), for: .valueChanged)
    }
    
    func refreshDisplayedState() {
        swipeAnywhereBackSwitch.isOn = Prefs.AppearanceSettings.swipeAnywhereBackEnabled
        forceDarkModeSwitch.isOn = Prefs.WebsiteSettings.forceDarkMode
        blockImagesSwitch.isOn = Prefs.WebsiteSettings.blockImages
    }
    
    func cell(at index: Int) -> UITableViewCell {
        guard Row.allCases.indices.contains(index) else {
            return UITableViewCell()
        }
        
        let cell = SettingsTableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        switch Row.allCases[index] {
        case .swipeAnywhereBack:
            cell.textLabel?.text = NSLocalizedString("Swipe Right Anywhere to Go Back", comment: "")
            cell.accessoryView = swipeAnywhereBackSwitch
        case .forceDarkMode:
            cell.textLabel?.text = NSLocalizedString("Force Dark Mode on Websites", comment: "")
            cell.accessoryView = forceDarkModeSwitch
        case .blockImages:
            cell.textLabel?.text = NSLocalizedString("Block Images", comment: "")
            cell.accessoryView = blockImagesSwitch
        }
        return cell
    }
    
    @objc private func swipeAnywhereBackSwitchChanged() {
        Prefs.AppearanceSettings.swipeAnywhereBackEnabled = swipeAnywhereBackSwitch.isOn
    }
    
    @objc private func forceDarkModeSwitchChanged() {
        Prefs.WebsiteSettings.forceDarkMode = forceDarkModeSwitch.isOn
        WebsiteAppearancePolicyController.applyForceDarkMode()
    }
    
    @objc private func blockImagesSwitchChanged() {
        Prefs.WebsiteSettings.blockImages = blockImagesSwitch.isOn
        WebsiteAppearancePolicyController.applyBlockImages()
    }
}
