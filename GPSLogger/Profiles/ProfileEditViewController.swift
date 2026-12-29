//
//  ProfileEditViewController.swift
//  Overland
//
//  The screen for one tracking or trip profile: its name and every option of its kind, built from
//  the kind's fields. Nothing is changed until Save. The Remote profile, which holds what the
//  server sent, can be looked at but not changed.
//

import UIKit

final class ProfileEditViewController: UITableViewController, UITextFieldDelegate {
    private var profile: TrackingProfile
    // True for a profile that isn't in the store yet
    private let isNew: Bool
    private let nameField = UITextField()
    private var sections: [(title: String, cells: [ProfileFieldCell])] = []

    private var readOnly: Bool { profile.isRemote }

    // A new profile, starting from the given settings
    init(newProfileOf kind: ProfileKind, settings: [String: Double]) {
        profile = TrackingProfile(name: "", kind: kind, settings: kind.normalized(settings))
        isNew = true
        super.init(style: .insetGrouped)
    }

    init(profile: TrackingProfile) {
        self.profile = profile
        isNew = false
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = isNew ? "New \(profile.kind.title)" : profile.name
        if readOnly {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Copy", style: .plain, target: self,
                                                                action: #selector(duplicate))
        } else {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self,
                                                                action: #selector(save))
        }

        nameField.placeholder = profile.kind == .tracking ? "Name, such as Battery Saver" : "Name, such as Bike Ride"
        nameField.text = profile.name
        nameField.autocapitalizationType = .words
        nameField.returnKeyType = .done
        nameField.clearButtonMode = .whileEditing
        nameField.isEnabled = !readOnly
        nameField.delegate = self
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)

        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .onDrag

        for section in [ProfileField.Section.ios, .overland] {
            let cells = profile.kind.fields.filter { $0.section == section }.map { field -> ProfileFieldCell in
                let cell = ProfileFieldCell(field: field, value: profile.settings[field.key] ?? field.defaultValue)
                cell.isEnabled = !readOnly
                cell.valueChanged = { [weak self] value in self?.fieldChanged(field, to: value) }
                return cell
            }
            sections.append((section.rawValue, cells))
        }
        updateDependentFields()
        updateSaveButton()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if isNew && (nameField.text ?? "").isEmpty {
            nameField.becomeFirstResponder()
        }
    }

    // MARK: Changes

    @objc private func nameChanged() {
        profile.name = nameField.text ?? ""
        updateSaveButton()
    }

    private func updateSaveButton() {
        guard !readOnly else { return }
        navigationItem.rightBarButtonItem?.isEnabled = !profile.name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func cell(forKey key: String) -> ProfileFieldCell? {
        sections.lazy.flatMap { $0.cells }.first { $0.field.key == key }
    }

    // Not named setValue(_:forKey:): with a literal like -1, Swift picks NSObject's key-value
    // coding method of that name over this one, which raises NSUnknownKeyException
    private func setSetting(_ value: Double, forKey key: String) {
        profile.settings[key] = value
        cell(forKey: key)?.value = value
    }

    private func fieldChanged(_ field: ProfileField, to value: Double) {
        profile.settings[field.key] = value

        // The geofence resumes updates that were paused automatically, so one needs the other
        if field.key == "pause_automatically" && value == 0 && profile.settings["resume_with_geofence"] != nil {
            setSetting(-1, forKey: "resume_with_geofence")
        }
        if field.key == "resume_with_geofence" && value > 0 {
            setSetting(1, forKey: "pause_automatically")
        }
        updateDependentFields()
    }

    // The auto-stop time means nothing without a radius
    private func updateDependentFields() {
        guard !readOnly else { return }
        let autoStopOn = (profile.settings["auto_stop_radius"] ?? -1) > 0
        cell(forKey: "auto_stop_time")?.isEnabled = autoStopOn
        cell(forKey: "auto_stop_sleep")?.isEnabled = autoStopOn
    }

    // MARK: Saving

    @objc private func save() {
        view.endEditing(true)
        let store = ProfileStore.shared
        if isNew {
            store.add(name: profile.name, kind: profile.kind, settings: profile.settings)
            navigationController?.popViewController(animated: true)
            return
        }
        // Saving the active profile changes the settings in use
        let finish = { [self] in
            store.save(profile)
            navigationController?.popViewController(animated: true)
        }
        if store.isActive(profile) {
            confirmQueueLoss(activating: profile, then: finish)
        } else {
            finish()
        }
    }

    @objc private func duplicate() {
        ProfileStore.shared.duplicate(profile)
        navigationController?.popViewController(animated: true)
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count + 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : sections[section - 1].cells.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "Name" : sections[section - 1].title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        if readOnly {
            return "These are the settings your server sent. They change when the server sends new ones. "
                + "Copy the profile to make one you can change."
        }
        return profile.kind == .tracking
            ? "The settings used while no trip is in progress."
            : "The settings used while a trip is in progress. When the trip ends, the tracking profile's settings are used again."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard indexPath.section == 0 else {
            return sections[indexPath.section - 1].cells[indexPath.row]
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        nameField.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(nameField)
        NSLayoutConstraint.activate([
            nameField.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            nameField.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            nameField.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
            nameField.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        return cell
    }
}

// MARK: - Confirming a change that deletes the queue

extension UIViewController {
    // Runs `proceed` right away, unless making the profile active would delete points that haven't
    // been sent. Then it asks first, and only runs it if the user agrees.
    func confirmQueueLoss(activating profile: TrackingProfile, then proceed: @escaping () -> Void) {
        guard ProfileStore.shared.wouldDeleteQueue(activating: profile) else {
            proceed()
            return
        }
        let manager: GLManager = GLManager.shared()
        manager.numberOfLocations { count in
            DispatchQueue.main.async {
                guard count > 0 else {
                    proceed()
                    return
                }
                let alert = UIAlertController(
                    title: "Are you sure?",
                    message: "This will delete the \(count) locations in the queue that are not yet sent",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Yes", style: .destructive) { _ in proceed() })
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
                self.present(alert, animated: true)
            }
        }
    }
}

// MARK: - A field's cell

// The field's name, its control, and the explanation under it. Choices are a segmented control,
// on/off settings a switch beside the name, and distances and times a slider with the value beside
// the name.
final class ProfileFieldCell: UITableViewCell {
    let field: ProfileField
    var valueChanged: ((Double) -> Void)?

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let footnoteLabel = UILabel()
    private var segments: UISegmentedControl?
    private var toggle: UISwitch?
    private var slider: UISlider?

    var value: Double {
        didSet { showValue() }
    }

    var isEnabled = true {
        didSet {
            segments?.isEnabled = isEnabled
            toggle?.isEnabled = isEnabled
            slider?.isEnabled = isEnabled
            valueLabel.textColor = isEnabled ? .label : .tertiaryLabel
        }
    }

    init(field: ProfileField, value: Double) {
        self.field = field
        self.value = value
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none

        titleLabel.text = field.label
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0

        valueLabel.font = .preferredFont(forTextStyle: .body)
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        footnoteLabel.text = field.footnote
        footnoteLabel.font = .preferredFont(forTextStyle: .footnote)
        footnoteLabel.adjustsFontForContentSizeCategory = true
        footnoteLabel.textColor = .secondaryLabel
        footnoteLabel.numberOfLines = 0

        let header = UIStackView(arrangedSubviews: [titleLabel])
        header.alignment = .center
        header.spacing = 12

        let stack = UIStackView(arrangedSubviews: [header])
        stack.axis = .vertical
        stack.spacing = 8

        switch field.control {
        case .choice(let choices):
            let control = UISegmentedControl(items: choices.map { $0.label })
            control.apportionsSegmentWidthsByContent = choices.count > 4
            control.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
            segments = control
            stack.addArrangedSubview(control)
        case .toggle:
            let control = UISwitch()
            control.addTarget(self, action: #selector(toggleChanged), for: .valueChanged)
            toggle = control
            header.addArrangedSubview(control)
        case .slider:
            let control = UISlider()
            control.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
            slider = control
            header.addArrangedSubview(valueLabel)
            stack.addArrangedSubview(control)
        }
        if field.footnote != nil {
            stack.addArrangedSubview(footnoteLabel)
        }

        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])
        showValue()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func showValue() {
        switch field.control {
        case .choice(let choices):
            segments?.selectedSegmentIndex = choices.firstIndex { $0.value == value } ?? UISegmentedControl.noSegment
        case .toggle:
            toggle?.isOn = value != 0
        case .slider(let kind):
            // While the slider is being dragged it already shows the right place
            if slider?.isTracking != true {
                slider?.value = kind.sliderValue(for: value)
            }
            valueLabel.text = kind.text(for: value)
        }
    }

    @objc private func segmentChanged() {
        guard case .choice(let choices) = field.control, let index = segments?.selectedSegmentIndex,
              choices.indices.contains(index) else { return }
        value = choices[index].value
        valueChanged?(value)
    }

    @objc private func toggleChanged() {
        value = toggle?.isOn == true ? 1 : 0
        valueChanged?(value)
    }

    @objc private func sliderChanged() {
        guard case .slider(let kind) = field.control, let slider else { return }
        value = kind.value(forSliderValue: slider.value)
        valueChanged?(value)
    }
}
