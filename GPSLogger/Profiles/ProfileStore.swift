//
//  ProfileStore.swift
//  Overland
//
//  The saved tracking profiles, and which one of each kind is active.
//
//  GLManager doesn't know about profiles. It reads its own settings, and the active profile of each
//  kind is kept equal to them: making a profile active writes its values into those settings, and a
//  setting changed some other way (a Shortcuts action, for example) is copied back into the active
//  profile.
//

import Foundation
import UserNotifications

@objc(GLProfileStore) final class ProfileStore: NSObject {
    @objc static let shared = ProfileStore()

    private static let profilesKey = "GLProfilesDefaults"
    private static let defaultName = "Default"

    private static func activeKey(_ kind: ProfileKind) -> String {
        kind == .tracking ? "GLActiveTrackingProfileDefaults" : "GLActiveTripProfileDefaults"
    }

    // Changing these needs location updates to be restarted to take effect
    private static let restartKeys = ["tracking_mode", "visit_tracking", "activity_type"]

    private var profiles: [TrackingProfile] = []
    private var started = false
    // True while this class is writing a profile's values into the settings
    private var applying = false

    private var defaults: UserDefaults { .standard }

    // MARK: Launch

    // Called at launch. The first time, the settings in use become a "Default" profile of each kind.
    @objc func start() {
        guard !started else { return }
        started = true

        if let data = defaults.data(forKey: ProfileStore.profilesKey),
           let saved = try? JSONDecoder().decode([TrackingProfile].self, from: data) {
            profiles = saved
        }

        var changed = false
        for index in profiles.indices {
            // Fill in fields added since the profile was saved
            let settings = profiles[index].kind.normalized(profiles[index].settings)
            if settings != profiles[index].settings {
                profiles[index].settings = settings
                changed = true
            }
        }
        for kind in ProfileKind.allCases where activeProfile(of: kind) == nil {
            let profile = TrackingProfile(name: uniqueName(ProfileStore.defaultName, kind: kind), kind: kind,
                                          settings: kind.normalized(kind.liveSettings))
            profiles.append(profile)
            defaults.set(profile.id, forKey: ProfileStore.activeKey(kind))
            changed = true
        }
        if changed {
            persist()
        }
        adoptLiveSettings()

        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: Notification.Name(GLSettingsChangedNotification), object: nil)
    }

    @objc private func settingsChanged() {
        adoptLiveSettings()
    }

    // MARK: Reading

    func profiles(of kind: ProfileKind) -> [TrackingProfile] {
        profiles.filter { $0.kind == kind }
    }

    func profile(withID id: String) -> TrackingProfile? {
        profiles.first { $0.id == id }
    }

    func activeProfile(of kind: ProfileKind) -> TrackingProfile? {
        guard let id = defaults.string(forKey: ProfileStore.activeKey(kind)) else { return nil }
        return profiles.first { $0.id == id && $0.kind == kind }
    }

    func isActive(_ profile: TrackingProfile) -> Bool {
        activeProfile(of: profile.kind)?.id == profile.id
    }

    // The name, with a number added if another profile of the kind already has it
    func uniqueName(_ name: String, kind: ProfileKind, excluding id: String? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? kind.title : trimmed
        let taken = Set(profiles.filter { $0.kind == kind && $0.id != id }.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    // Making this profile active would delete the points waiting to be sent: outside of "All Data",
    // GLManager keeps only the latest point
    func wouldDeleteQueue(activating profile: TrackingProfile) -> Bool {
        guard profile.kind == .tracking, let mode = profile.settings["logging_mode"] else { return false }
        return mode != Double(kGLLoggingModeAllData.rawValue) && mode != profile.kind.liveSettings["logging_mode"]
    }

    // MARK: Changing

    // Adds a profile to its list without making it active
    @discardableResult
    func add(name: String, kind: ProfileKind, settings: [String: Double]) -> TrackingProfile {
        let profile = TrackingProfile(name: uniqueName(name, kind: kind), kind: kind,
                                      settings: kind.normalized(settings))
        profiles.append(profile)
        persist()
        notify()
        return profile
    }

    @discardableResult
    func duplicate(_ profile: TrackingProfile) -> TrackingProfile {
        let name = profile.isRemote ? "\(profile.name) Copy" : profile.name
        return add(name: name, kind: profile.kind, settings: profile.settings)
    }

    // Saves changes to an existing profile. If it's the active one, they take effect now.
    func save(_ profile: TrackingProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var saved = profile
        saved.kind = profiles[index].kind
        saved.isRemote = profiles[index].isRemote
        saved.name = uniqueName(profile.name, kind: saved.kind, excluding: saved.id)
        saved.settings = saved.kind.normalized(profile.settings, base: profiles[index].settings)
        profiles[index] = saved
        persist()
        if isActive(saved) {
            apply(saved, byUser: true)
        }
        notify()
    }

    // The active profile can't be deleted
    @discardableResult
    func delete(_ profile: TrackingProfile) -> Bool {
        guard !isActive(profile), let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return false }
        profiles.remove(at: index)
        persist()
        notify()
        return true
    }

    // Makes a profile the active one of its kind. `byUser` is false when the app does it by itself.
    func activate(_ profile: TrackingProfile, byUser: Bool) {
        guard let saved = self.profile(withID: profile.id) else { return }
        defaults.set(saved.id, forKey: ProfileStore.activeKey(saved.kind))
        apply(saved, byUser: byUser)
        notify()
    }

    // MARK: Settings from the server

    // Called with the "main" and "trip" parts of the "set" in a server's response. What the server
    // sent goes into the Remote profile of that kind, on top of what it sent before. The first
    // time, it goes on top of the active profile, since servers usually send only a few settings.
    //
    // The Remote profile becomes the active one only when this changes it. A server that repeats
    // the same settings in every response doesn't undo the user's choice of another profile.
    @objc(applyServerSettingsForTracking:trip:)
    func applyServerSettings(tracking: [String: Any]?, trip: [String: Any]?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.applyServerSettings(tracking: tracking, trip: trip) }
            return
        }
        guard started else { return }
        adoptLiveSettings()

        var changed = false
        for (kind, external) in [(ProfileKind.tracking, tracking), (ProfileKind.trip, trip)] {
            guard let external else { continue }
            let sent = kind.settings(fromExternal: external)
            guard !sent.isEmpty else { continue }

            let index = profiles.firstIndex { $0.kind == kind && $0.isRemote }
            let base = index.map { profiles[$0].settings } ?? activeProfile(of: kind)?.settings
            let settings = kind.normalized(sent, base: base)

            var remote: TrackingProfile
            if let index {
                guard profiles[index].settings != settings else { continue }
                profiles[index].settings = settings
                remote = profiles[index]
            } else {
                remote = TrackingProfile(name: TrackingProfile.remoteName, kind: kind, isRemote: true, settings: settings)
                profiles.append(remote)
            }
            persist()
            defaults.set(remote.id, forKey: ProfileStore.activeKey(kind))
            apply(remote, byUser: false)
            changed = true
        }
        if changed {
            notify()
        }
    }

    // Copies settings that were changed outside of this class into the active profiles
    func adoptLiveSettings() {
        guard started, !applying else { return }
        var changed = false
        for kind in ProfileKind.allCases {
            guard let active = activeProfile(of: kind),
                  let index = profiles.firstIndex(where: { $0.id == active.id }) else { continue }
            let live = kind.normalized(kind.liveSettings)
            if profiles[index].settings != live {
                profiles[index].settings = live
                changed = true
            }
        }
        if changed {
            persist()
        }
    }

    // MARK: Applying

    private func apply(_ profile: TrackingProfile, byUser: Bool) {
        applying = true
        defer { applying = false }

        let kind = profile.kind
        let before = kind.liveSettings
        for field in kind.fields {
            guard let value = profile.settings[field.key], before[field.key] != value else { continue }
            field.write(value)
        }

        // Location updates only need restarting when this kind's settings are the ones in use, and
        // never when tracking is off: picking a profile doesn't turn tracking on. Visits are the
        // exception: they are monitored during trips too, so a tracking profile that changes them
        // during a trip restarts the updates, which keeps using the trip's settings.
        let manager: GLManager = GLManager.shared()
        let changed: (String) -> Bool = { key in
            guard let value = profile.settings[key] else { return false }
            return before[key] != value
        }
        var needsRestart = false
        if manager.tripInProgress() == (kind == .trip) {
            needsRestart = ProfileStore.restartKeys.contains(where: changed)
        } else if kind == .tracking {
            needsRestart = changed("visit_tracking")
        }
        if needsRestart && manager.trackingEnabled {
            manager.startAllUpdates()
        }

        // The prompt to end a trip needs permission for notifications
        if byUser && kind == .trip && profile.settings["ask_to_end_when_stopped"] == 1 {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        defaults.set(data, forKey: ProfileStore.profilesKey)
    }

    private func notify() {
        applying = true
        defer { applying = false }
        NotificationCenter.default.post(name: Notification.Name(GLSettingsChangedNotification), object: self)
    }
}
