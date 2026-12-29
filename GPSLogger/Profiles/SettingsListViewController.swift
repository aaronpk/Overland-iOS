//
//  SettingsListViewController.swift
//  Overland
//
//  The Settings and Trip Settings tabs. Each lists the saved profiles of its kind, with the active
//  one marked, and the settings that aren't part of a profile.
//
//  Nothing here changes with a single tap, so rain on an unlocked screen can't change a setting:
//  a profile is made active by swiping its row and then tapping Use, and the switches ask first.
//

import SafariServices
import UIKit
import UniformTypeIdentifiers

class ProfileListViewController: UITableViewController, UIDocumentPickerDelegate {
    fileprivate enum Row {
        case serverURL, trackingEnabled, locationStatus, requestPermission
        case profile(TrackingProfile)
        case sendOnlyOnWifi, notifications, learnSleepPlaces, wifiZones, privacy, tipJar
        case tripModes, liveActivity, health
    }

    fileprivate struct Section {
        var header: String? = nil
        var footer: String? = nil
        var rows: [Row]
    }

    // Set by the two subclasses
    var kind: ProfileKind { .tracking }

    private var sections: [Section] = []
    private var manager: GLManager { GLManager.shared() }
    private var store: ProfileStore { ProfileStore.shared }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = kind == .tracking ? "Settings" : "Trip Settings"
        let menu = UIMenu(children: [
            UIAction(title: "New Profile", image: UIImage(systemName: "plus")) { [weak self] _ in self?.addProfile() },
            UIAction(title: "Import from Files", image: UIImage(systemName: "folder")) { [weak self] _ in self?.importProfile() },
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .add, menu: menu)
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Add Profile"

        // The storyboard's table has fixed header and footer heights
        tableView.rowHeight = UITableView.automaticDimension
        tableView.sectionHeaderHeight = UITableView.automaticDimension
        tableView.sectionFooterHeight = UITableView.automaticDimension
        tableView.estimatedSectionHeaderHeight = 30
        tableView.estimatedSectionFooterHeight = 30

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reload), name: Notification.Name(GLSettingsChangedNotification), object: nil)
        center.addObserver(self, selector: #selector(reload), name: Notification.Name(GLAuthorizationStatusChangedNotification), object: nil)
        center.addObserver(self, selector: #selector(reload), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    @objc private func reload() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.reload() }
            return
        }
        // A setting changed somewhere else belongs to the active profile
        store.adoptLiveSettings()
        sections = kind == .tracking ? trackingSections() : tripSections()
        tableView.reloadData()
    }

    // MARK: Sections

    private var profilesSection: Section {
        Section(header: kind == .tracking ? "Tracking Profiles" : "Trip Profiles",
                footer: (kind == .tracking
                    ? "The active profile's settings are used while no trip is in progress."
                    : "The active profile's settings are used while a trip is in progress.")
                    + " To switch, swipe a profile to the right and tap Use."
                    + " Swipe it to the left to edit, share, copy or delete it.",
                rows: store.profiles(of: kind).map { .profile($0) })
    }

    private func trackingSections() -> [Section] {
        var result = [Section(rows: [.serverURL, .trackingEnabled])]
        if manager.locationManager.authorizationStatus != .authorizedAlways {
            result.append(Section(footer: "Warning: If authorization status is not \"Always\", background tracking will not work!",
                                  rows: [.locationStatus, .requestPermission]))
        }
        result.append(profilesSection)
        result.append(Section(footer: "While on cellular or a personal hotspot, keep points in the queue until the phone is on Wi-Fi. Send Now still sends.",
                              rows: [.sendOnlyOnWifi]))
        result.append(Section(footer: "Enable local notifications of app events such as when tracking has been automatically stopped",
                              rows: [.notifications]))
        result.append(Section(footer: "Remember places where Auto-Stop sleeps (using Auto-Stop Radius) to adjust wake check intervals and mark them on the map. Stored only on this device.",
                              rows: [.learnSleepPlaces]))
        result.append(Section(rows: [.wifiZones]))
        result.append(Section(rows: [.privacy, .tipJar]))
        return result
    }

    private func tripSections() -> [Section] {
        var result = [profilesSection, Section(rows: [.tripModes, .liveActivity])]
        if HealthTripRecorder.isAvailable {
            var info = "Trips are saved as workouts with their route, for trip modes that have an Apple Health workout type, "
                + "such as Walk, Run and Bicycle. If you also record workouts on Apple Watch, you may see both."
            if let error = HealthTripRecorder.shared.lastError {
                info += "\n\n⚠️ \(error)"
            }
            result.append(Section(footer: info, rows: [.health]))
        }
        return result
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].header
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        switch sections[indexPath.section].rows[indexPath.row] {
        case .serverURL:
            content.text = "Server URL"
            if manager.savesToICloudDrive {
                content.secondaryText = "iCloud Drive"
            } else if let url = manager.apiEndpointURL(), !url.isEmpty {
                content.secondaryText = url
            } else {
                content.secondaryText = "tap to set endpoint"
            }
            content.secondaryTextProperties.numberOfLines = 1
            content.secondaryTextProperties.lineBreakMode = .byTruncatingMiddle
            content.prefersSideBySideTextAndSecondaryText = true
            cell.accessoryType = .disclosureIndicator
        case .trackingEnabled:
            content.text = "Tracking Enabled"
            addSwitch(to: cell, on: manager.trackingEnabled, action: #selector(trackingEnabledChanged(_:)))
        case .locationStatus:
            content.text = "Location Authorization Status"
            content.secondaryText = manager.authorizationStatusAsString()
            cell.selectionStyle = .none
        case .requestPermission:
            content = .cell()
            content.text = "Request Permission"
            content.textProperties.color = view.tintColor
        case .profile(let profile):
            let active = store.isActive(profile)
            content = .subtitleCell()
            content.text = profile.name
            if active {
                content.secondaryText = profile.isRemote ? "Active · Sent by your server" : "Active"
            } else if profile.isRemote {
                content.secondaryText = "Sent by your server"
            }
            content.secondaryTextProperties.color = .secondaryLabel
            // Tapping a profile does nothing: everything is behind a swipe. The active one has a
            // plain checkmark, which doesn't look like something to tap.
            cell.accessoryType = active ? .checkmark : .none
            cell.selectionStyle = .none
            cell.accessibilityValue = active ? "Active" : nil
        case .sendOnlyOnWifi:
            content.text = "Send only on Wi-Fi"
            addSwitch(to: cell, on: WifiOnlySending.shared.enabled, action: #selector(sendOnlyOnWifiChanged(_:)))
        case .notifications:
            content.text = "Enable notifications"
            addSwitch(to: cell, on: manager.notificationsEnabled, action: #selector(notificationsChanged(_:)))
        case .learnSleepPlaces:
            content.text = "Learn Auto-sleep places"
            addSwitch(to: cell, on: SleepMode.shared.learnPlaces, action: #selector(learnSleepPlacesChanged(_:)))
        case .wifiZones:
            content.text = "Configure Wifi Zones"
            cell.accessoryType = .disclosureIndicator
        case .privacy:
            content.text = "Privacy Policy"
            cell.accessoryType = .disclosureIndicator
        case .tipJar:
            content.text = "💛 Support this App! 💛"
            cell.accessoryType = .disclosureIndicator
        case .tripModes:
            content.text = "Trip Modes"
            cell.accessoryType = .disclosureIndicator
        case .liveActivity:
            content.text = "Show trip as Live Activity"
            addSwitch(to: cell, on: manager.liveActivityEnabled, action: #selector(liveActivityChanged(_:)))
        case .health:
            content.text = "Save to Apple Health"
            addSwitch(to: cell, on: HealthTripRecorder.shared.isEnabled, action: #selector(healthChanged(_:)))
        }
        cell.contentConfiguration = content
        return cell
    }

    private func addSwitch(to cell: UITableViewCell, on: Bool, action: Selector) {
        let control = UISwitch()
        control.isOn = on
        control.addTarget(self, action: action, for: .valueChanged)
        cell.accessoryView = control
        cell.selectionStyle = .none
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .serverURL:
            navigationController?.pushViewController(EndpointViewController(style: .insetGrouped), animated: true)
        case .requestPermission:
            manager.requestAuthorizationPermission()
        case .wifiZones:
            navigationController?.pushViewController(WifiZoneViewController(style: .insetGrouped), animated: true)
        case .privacy:
            if let url = URL(string: "https://overland.p3k.app/privacy") {
                present(SFSafariViewController(url: url), animated: true)
            }
        case .tipJar:
            if let tipJar = storyboard?.instantiateViewController(withIdentifier: "tipJar") {
                present(tipJar, animated: true)
            }
        case .tripModes:
            navigationController?.pushViewController(TripModesViewController(style: .insetGrouped), animated: true)
        default:
            break
        }
    }

    // MARK: Profiles

    private func addProfile() {
        // A new profile starts as a copy of the active one
        let settings = store.activeProfile(of: kind)?.settings ?? kind.defaultSettings
        navigationController?.pushViewController(ProfileEditViewController(newProfileOf: kind, settings: settings), animated: true)
    }

    // Picks a profile file, such as one saved to iCloud Drive
    private func importProfile() {
        let types = [UTType(ProfileTransfer.typeIdentifier), UTType.json].compactMap { $0 }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        ProfileImporter.open(url, in: view.window)
    }

    private func profile(at indexPath: IndexPath) -> TrackingProfile? {
        if case .profile(let profile) = sections[indexPath.section].rows[indexPath.row] { return profile }
        return nil
    }

    // Swiping right shows Use. A full swipe doesn't run it: it takes the swipe and then a tap.
    override func tableView(_ tableView: UITableView,
                            leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let profile = profile(at: indexPath), !store.isActive(profile) else {
            return UISwipeActionsConfiguration(actions: [])
        }
        let use = UIContextualAction(style: .normal, title: "Use") { [weak self] _, _, completion in
            guard let self else { return completion(false) }
            self.confirmQueueLoss(activating: profile) {
                self.store.activate(profile, byUser: true)
            }
            completion(true)
        }
        use.image = UIImage(systemName: "checkmark.circle")
        use.backgroundColor = view.tintColor
        let configuration = UISwipeActionsConfiguration(actions: [use])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let profile = profile(at: indexPath) else {
            return UISwipeActionsConfiguration(actions: [])
        }
        // The Remote profile can only be looked at
        let edit = UIContextualAction(style: .normal, title: profile.isRemote ? "View" : "Edit") { [weak self] _, _, completion in
            self?.navigationController?.pushViewController(ProfileEditViewController(profile: profile), animated: true)
            completion(true)
        }
        edit.image = UIImage(systemName: profile.isRemote ? "eye" : "pencil")
        edit.backgroundColor = .systemOrange
        // Listed from the right edge inwards
        var actions: [UIContextualAction] = []
        if !store.isActive(profile) {
            let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, completion in
                completion(self?.store.delete(profile) ?? false)
            }
            delete.image = UIImage(systemName: "trash")
            actions.append(delete)
        }
        let duplicate = UIContextualAction(style: .normal, title: "Copy") { [weak self] _, _, completion in
            self?.store.duplicate(profile)
            completion(true)
        }
        duplicate.image = UIImage(systemName: "plus.square.on.square")
        actions.append(duplicate)
        let share = UIContextualAction(style: .normal, title: "Share") { [weak self] _, _, completion in
            self?.shareProfile(profile, from: tableView.cellForRow(at: indexPath))
            completion(true)
        }
        share.image = UIImage(systemName: "square.and.arrow.up")
        share.backgroundColor = .systemBlue
        actions.append(share)
        actions.append(edit)
        let configuration = UISwipeActionsConfiguration(actions: actions)
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    // MARK: Switches

    // Asks before changing a switch, and puts it back if the answer is no
    private func confirm(_ sender: UISwitch, name: String, then change: @escaping (Bool) -> Void) {
        let on = sender.isOn
        let alert = UIAlertController(title: on ? "Turn on \(name)?" : "Turn off \(name)?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: on ? "Turn On" : "Turn Off", style: .default) { _ in change(on) })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in sender.setOn(!on, animated: true) })
        present(alert, animated: true)
    }

    @objc private func trackingEnabledChanged(_ sender: UISwitch) {
        confirm(sender, name: "tracking") { [self] on in
            if on {
                manager.startAllUpdates()
            } else {
                manager.stopAllUpdates()
            }
            IntentDonations.trackingChanged(enabled: on)
        }
    }

    @objc private func sendOnlyOnWifiChanged(_ sender: UISwitch) {
        confirm(sender, name: "Send only on Wi-Fi") { on in
            WifiOnlySending.shared.enabled = on
        }
    }

    @objc private func notificationsChanged(_ sender: UISwitch) {
        confirm(sender, name: "notifications") { [self] on in
            if on {
                // The answer to the permission prompt is saved a moment later
                manager.requestNotificationPermission()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.reload() }
            } else {
                manager.notificationsEnabled = false
            }
        }
    }

    @objc private func learnSleepPlacesChanged(_ sender: UISwitch) {
        confirm(sender, name: "Learn Auto-sleep places") { on in
            SleepMode.shared.learnPlaces = on
        }
    }

    @objc private func liveActivityChanged(_ sender: UISwitch) {
        confirm(sender, name: "the Live Activity") { [self] on in
            manager.liveActivityEnabled = on
        }
    }

    @objc private func healthChanged(_ sender: UISwitch) {
        confirm(sender, name: "Save to Apple Health") { [self] on in
            guard on else {
                HealthTripRecorder.shared.isEnabled = false
                reload()
                return
            }
            HealthTripRecorder.shared.requestAuthorization { [self] errorMessage in
                if let errorMessage {
                    let alert = UIAlertController(title: "Apple Health", message: errorMessage, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    present(alert, animated: true)
                } else {
                    HealthTripRecorder.shared.isEnabled = true
                }
                reload()
            }
        }
    }
}

// The storyboard's two tabs

@objc(SettingsListViewController) final class SettingsListViewController: ProfileListViewController {
    override var kind: ProfileKind { .tracking }
}

@objc(TripSettingsListViewController) final class TripSettingsListViewController: ProfileListViewController {
    override var kind: ProfileKind { .trip }
}
