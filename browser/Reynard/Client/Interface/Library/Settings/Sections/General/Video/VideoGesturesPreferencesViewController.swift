//
//  VideoGesturesPreferencesViewController.swift
//  Reynard
//

import UIKit

final class VideoGesturesPreferencesViewController: SettingsTableViewController {
    private enum Section: CaseIterable {
        case playback
        
        var text: SettingsSectionText {
            switch self {
            case .playback:
                return SettingsSectionText(
                    headerTitle: NSLocalizedString("Full-Screen Video", comment: ""),
                    footerTitle: NSLocalizedString("The native player setting applies after restarting the app", comment: "")
                )
            }
        }
    }
    
    private enum Row: CaseIterable {
        case fullScreenGestures
        case doubleTapSeek
        case longPressSpeed
        case nativePlayer
    }
    
    private let gesturesSwitch = UISwitch()
    private let seekControl = UISegmentedControl(items: ["5s", "10s", "15s"])
    private let speedControl = UISegmentedControl(items: ["2x", "3x"])
    private let nativePlayerSwitch = UISwitch()
    
    init() {
        super.init(style: .insetGrouped)
        title = NSLocalizedString("Video & Gestures", comment: "")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        gesturesSwitch.addTarget(self, action: #selector(gesturesSwitchChanged), for: .valueChanged)
        seekControl.addTarget(self, action: #selector(seekControlChanged), for: .valueChanged)
        speedControl.addTarget(self, action: #selector(speedControlChanged), for: .valueChanged)
        nativePlayerSwitch.addTarget(self, action: #selector(nativePlayerSwitchChanged), for: .valueChanged)
        refreshDisplayedState()
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDisplayedState()
        tableView.reloadData()
    }
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return Section.allCases.count
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return Row.allCases.count
    }
    
    override func sectionText(for section: Int) -> SettingsSectionText {
        guard Section.allCases.indices.contains(section) else {
            return SettingsSectionText()
        }
        return Section.allCases[section].text
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard Row.allCases.indices.contains(indexPath.row) else {
            return UITableViewCell()
        }
        let cell = SettingsTableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        switch Row.allCases[indexPath.row] {
        case .fullScreenGestures:
            cell.textLabel?.text = NSLocalizedString("Full-Screen Gestures", comment: "")
            cell.accessoryView = gesturesSwitch
        case .doubleTapSeek:
            cell.textLabel?.text = NSLocalizedString("Double-Tap Seek Step", comment: "")
            cell.accessoryView = seekControl
        case .longPressSpeed:
            cell.textLabel?.text = NSLocalizedString("Long-Press Playback Speed", comment: "")
            cell.accessoryView = speedControl
        case .nativePlayer:
            cell.textLabel?.text = NSLocalizedString("Native Full-Screen Player", comment: "")
            cell.accessoryView = nativePlayerSwitch
        }
        return cell
    }
    
    private func refreshDisplayedState() {
        gesturesSwitch.isOn = Prefs.VideoSettings.fullScreenGesturesEnabled
        let seek = Prefs.VideoSettings.doubleTapSeekSeconds
        if seek <= 5 {
            seekControl.selectedSegmentIndex = 0
        } else if seek >= 15 {
            seekControl.selectedSegmentIndex = 2
        } else {
            seekControl.selectedSegmentIndex = 1
        }
        speedControl.selectedSegmentIndex = Prefs.VideoSettings.longPressSpeed >= 2.5 ? 1 : 0
        nativePlayerSwitch.isOn = Prefs.VideoSettings.nativeFullScreenPlayer
    }
    
    @objc private func gesturesSwitchChanged() {
        Prefs.VideoSettings.fullScreenGesturesEnabled = gesturesSwitch.isOn
    }
    
    @objc private func seekControlChanged() {
        let values = [5, 10, 15]
        let index = seekControl.selectedSegmentIndex
        guard values.indices.contains(index) else {
            return
        }
        Prefs.VideoSettings.doubleTapSeekSeconds = values[index]
    }
    
    @objc private func speedControlChanged() {
        Prefs.VideoSettings.longPressSpeed = speedControl.selectedSegmentIndex == 1 ? 3.0 : 2.0
    }
    
    @objc private func nativePlayerSwitchChanged() {
        Prefs.VideoSettings.nativeFullScreenPlayer = nativePlayerSwitch.isOn
    }
}