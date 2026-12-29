//
//  TrackingProfile.swift
//  Overland
//
//  A tracking profile is a saved, named set of the tracking options. There are two kinds: tracking
//  profiles hold the options used outside of trips, and trip profiles hold the options used during a
//  trip. One profile of each kind is active.
//
//  GLManager keeps reading its own settings, as before. Making a profile active copies its values
//  into those settings (ProfileStore).
//
//  Each option has a key, which is the one servers already use in the "set" part of a response.
//  Profile files and overland://profile links use the same keys and values.
//

import CoreLocation
import Foundation

enum ProfileKind: String, Codable, CaseIterable {
    case tracking
    case trip

    var title: String { self == .tracking ? "Tracking Profile" : "Trip Profile" }
}

struct TrackingProfile: Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var kind: ProfileKind
    // The profile holding the settings the server last sent. There's at most one of each kind.
    var isRemote: Bool = false
    // Every field of the kind, by key, as the number GLManager stores
    var settings: [String: Double]

    static let remoteName = "Remote"
}

// MARK: - Fields

struct ProfileChoice {
    let value: Double
    // What files, links and servers call this choice
    let token: String
    let label: String
}

enum ProfileSlider {
    case minDistance, maxAccuracy, autoStopRadius, minTime, autoStopTime

    func sliderValue(for value: Double) -> Float {
        switch self {
        case .minDistance: return SettingsSliders.sliderValue(forDistance: value)
        case .maxAccuracy: return SettingsSliders.sliderValue(forAccuracy: value)
        case .autoStopRadius: return SettingsSliders.sliderValue(forAutoStopRadius: value)
        case .minTime: return SettingsSliders.sliderValue(forSeconds: Int(value))
        case .autoStopTime: return SettingsSliders.sliderValue(forAutoStopSeconds: Int(value))
        }
    }

    func value(forSliderValue sliderValue: Float) -> Double {
        switch self {
        case .minDistance: return SettingsSliders.distance(forSliderValue: sliderValue)
        case .maxAccuracy: return SettingsSliders.accuracy(forSliderValue: sliderValue)
        case .autoStopRadius: return SettingsSliders.autoStopRadius(forSliderValue: sliderValue)
        case .minTime: return Double(SettingsSliders.seconds(forSliderValue: sliderValue))
        case .autoStopTime: return Double(SettingsSliders.autoStopSeconds(forSliderValue: sliderValue))
        }
    }

    func text(for value: Double) -> String {
        isDuration ? SettingsSliders.text(forSeconds: Int(value)) : SettingsSliders.text(forDistance: value)
    }

    // The others are distances in meters, where -1 is off
    var isDuration: Bool { self == .minTime || self == .autoStopTime }

    fileprivate var range: ClosedRange<Double> {
        switch self {
        case .minDistance, .autoStopRadius: return 1...500
        case .maxAccuracy: return 1...1000
        case .minTime: return 1...300
        case .autoStopTime: return 60...3600
        }
    }
}

struct ProfileField {
    enum Control {
        case choice([ProfileChoice])
        case toggle
        case slider(ProfileSlider)
    }

    enum Section: String {
        case ios = "iOS Settings"
        case overland = "Overland Settings"
    }

    let key: String
    let label: String
    var footnote: String? = nil
    let section: Section
    let control: Control
    let defaultValue: Double
    // Reads and writes the setting GLManager uses
    let read: () -> Double
    let write: (Double) -> Void

    // MARK: Values from files, links and servers

    // The stored number for a value from JSON or a link's query, or nil if this field can't use it
    func value(from external: Any) -> Double? {
        switch control {
        case .choice(let choices):
            if isYesNo { return ProfileField.flag(from: external) }
            let token = ProfileField.string(from: external)?.lowercased()
            return choices.first { $0.token == token }?.value
        case .toggle:
            return ProfileField.flag(from: external)
        case .slider(let slider):
            guard let amount = ProfileField.amount(from: external, isDuration: slider.isDuration) else { return nil }
            if slider.isDuration {
                return amount > 0 ? min(max(amount.rounded(), slider.range.lowerBound), slider.range.upperBound) : nil
            }
            return amount > 0 ? min(max(amount, slider.range.lowerBound), slider.range.upperBound) : -1
        }
    }

    // The value to put in a file: a token, a Bool, a number, or "off"
    func externalValue(for value: Double) -> Any {
        switch control {
        case .choice(let choices):
            if isYesNo { return value != 0 }
            let token = choices.first { $0.value == value }?.token ?? choices.first { $0.value == defaultValue }?.token ?? ""
            // batch_size is a number
            return Int(token).map { $0 as Any } ?? token
        case .toggle:
            return value != 0
        case .slider(let slider):
            if !slider.isDuration && value <= 0 { return "off" }
            return value == value.rounded() ? Int(value) as Any : value
        }
    }

    // The same value, for a link's query
    func queryValue(for value: Double) -> String {
        switch externalValue(for: value) {
        case let bool as Bool: return bool ? "true" : "false"
        case let other: return "\(other)"
        }
    }

    // Whether the stored number is one this field can hold
    func isValid(_ value: Double) -> Bool {
        switch control {
        case .choice(let choices): return choices.contains { $0.value == value }
        case .toggle: return value == 0 || value == 1
        case .slider(let slider):
            return slider.range.contains(value) || (!slider.isDuration && value == -1)
        }
    }

    // A choice between two values that files and servers give as true or false
    private var isYesNo: Bool {
        if case .choice(let choices) = control { return choices.map(\.token) == ["false", "true"] }
        return false
    }

    private static func flag(from external: Any) -> Double? {
        if let number = external as? NSNumber { return number.boolValue ? 1 : 0 }
        switch (external as? String)?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "on", "1": return 1
        case "false", "no", "off", "0": return 0
        default: return nil
        }
    }

    private static func string(from external: Any) -> String? {
        if let string = external as? String { return string.trimmingCharacters(in: .whitespaces) }
        if let number = external as? NSNumber, !isBoolean(number) {
            let double = number.doubleValue
            return double == double.rounded() ? String(Int(double)) : String(double)
        }
        return nil
    }

    // A number, or a string such as "off", "10m", "1km", "30s" or "5m" (minutes, for a duration)
    private static func amount(from external: Any, isDuration: Bool) -> Double? {
        if let number = external as? NSNumber {
            return isBoolean(number) ? nil : number.doubleValue
        }
        guard let string = (external as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), !string.isEmpty else {
            return nil
        }
        if string == "off" { return isDuration ? nil : -1 }
        if let double = Double(string) { return double }

        let units: [(suffix: String, scale: Double)] = isDuration
            ? [("min", 60), ("m", 60), ("s", 1), ("h", 3600)]
            : [("km", 1000), ("m", 1)]
        for unit in units where string.hasSuffix(unit.suffix) {
            if let double = Double(string.dropLast(unit.suffix.count).trimmingCharacters(in: .whitespaces)) {
                return double * unit.scale
            }
        }
        return nil
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

// MARK: - The fields of each kind

extension ProfileKind {
    var fields: [ProfileField] { self == .tracking ? ProfileField.tracking : ProfileField.trip }

    func field(forKey key: String) -> ProfileField? { fields.first { $0.key == key } }

    var defaultSettings: [String: Double] {
        Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.defaultValue) })
    }

    // The settings GLManager is using now
    var liveSettings: [String: Double] {
        Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.read()) })
    }

    // Makes a complete, valid set of settings: anything missing or invalid gets its value from
    // `base`, and options that depend on each other are made to agree
    func normalized(_ settings: [String: Double], base: [String: Double]? = nil) -> [String: Double] {
        var result: [String: Double] = [:]
        for field in fields {
            if let value = settings[field.key], field.isValid(value) {
                result[field.key] = value
            } else if let value = base?[field.key], field.isValid(value) {
                result[field.key] = value
            } else {
                result[field.key] = field.defaultValue
            }
        }
        // The geofence only resumes updates that were paused automatically
        if let geofence = result["resume_with_geofence"], geofence > 0 {
            result["pause_automatically"] = 1
        }
        return result
    }

    // Reads settings from a file's "settings" object or a server's "main" or "trip" object.
    // Unknown keys and values this app can't use are left out.
    func settings(fromExternal external: [String: Any]) -> [String: Double] {
        var result: [String: Double] = [:]
        for field in fields {
            if let value = external[field.key].flatMap({ field.value(from: $0) }) {
                result[field.key] = value
            }
        }
        return result
    }

    func externalSettings(for settings: [String: Double]) -> [String: Any] {
        var result: [String: Any] = [:]
        for field in fields {
            result[field.key] = field.externalValue(for: settings[field.key] ?? field.defaultValue)
        }
        return result
    }
}

extension ProfileField {
    private static var manager: GLManager { GLManager.shared() }
    private static var defaults: UserDefaults { .standard }

    private static func number(_ key: String, default defaultValue: Double) -> Double {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.double(forKey: key)
    }

    // MARK: Choices

    private static let accuracyChoices = [
        ProfileChoice(value: kCLLocationAccuracyBestForNavigation, token: "nav", label: "Nav"),
        ProfileChoice(value: kCLLocationAccuracyBest, token: "best", label: "Best"),
        ProfileChoice(value: kCLLocationAccuracyNearestTenMeters, token: "10m", label: "10m"),
        ProfileChoice(value: kCLLocationAccuracyHundredMeters, token: "100m", label: "100m"),
        ProfileChoice(value: kCLLocationAccuracyKilometer, token: "1km", label: "1km"),
        ProfileChoice(value: kCLLocationAccuracyThreeKilometers, token: "3km", label: "3km"),
    ]

    // The numbers GLManager stores for the activity types
    private static var activityChoices: [ProfileChoice] {
        var choices = [
            ProfileChoice(value: 1, token: "other", label: "Other"),
            ProfileChoice(value: 2, token: "car", label: "Car"),
            ProfileChoice(value: 3, token: "fitness", label: "Fitness"),
            ProfileChoice(value: 4, token: "nav", label: "Nav"),
            ProfileChoice(value: 5, token: "air", label: "Air"),
        ]
        if #available(iOS 27.0, *) {
            choices.append(ProfileChoice(value: 6, token: "boat", label: "Boat"))
        }
        return choices
    }

    private static let batchChoices = [50, 100, 200, 500, 1000].map {
        ProfileChoice(value: Double($0), token: String($0), label: String($0))
    }

    private static let noYes = [
        ProfileChoice(value: 0, token: "false", label: "No"),
        ProfileChoice(value: 1, token: "true", label: "Yes"),
    ]

    // MARK: Text shared by both kinds

    private static let indicatorFootnote = "Enabling this can help the app run continuously in the background."
    private static let pauseFootnote = "Updates may not be restarted automatically if this is enabled."
    private static let batchFootnote = "How many location updates should be sent in each HTTP request."
    private static let autoStopRadiusFootnote = "Stop location updates when the phone stays within this distance for the time below. "
        + "Use instead of Pause Updates Automatically, and with Resume with Geofence to start again when you leave."
    private static let autoStopTimeFootnote = "How long the phone has to stay within the radius before location updates stop."
    private static let autoStopSleepFootnote = "Instead of ending location updates, keep the app running at minimal power "
        + "and start updates again as soon as the motion sensors report movement, or a periodic check finds the phone has "
        + "left the Auto-Stop Radius. Checks normally run every minute (longer in Low Power Mode, on low battery, or when "
        + "the device is hot). If Learn Auto-sleep places is turned on in Settings, after 2 visits checks are spaced out "
        + "early in a usual stay and happen more often near the usual departure time. Uses a little more battery than "
        + "stopping while idle, but resumes much sooner. Needs Motion & Fitness access."
    private static let minDistanceFootnote = "Discard a point if it is within the selected distance of the previous point."
    private static let minTimeFootnote = "Discard a point if it is received within selected time of the previous point."
    private static let maxAccuracyFootnote = "Discard a point if its accuracy is worse than the selected distance, "
        + "such as a point from cell tower positioning."
    private static let withoutGPSFootnote = "Discard a point if it has neither an altitude nor a speed. "
        + "These usually come from wifi or cell tower positioning rather than GPS."
    private static let stationaryFootnote = "Discard points while the motion sensors report the phone is stationary, "
        + "such as overnight. The first point after stopping is kept, then one point an hour. Needs Motion & Fitness access."

    // MARK: Tracking profiles

    static let tracking: [ProfileField] = [
        // Written straight to the settings, because GLManager's setters for the tracking mode and
        // visit tracking turn tracking on, and its activity type setter also changes a trip's
        ProfileField(key: "tracking_mode", label: "Continuous Tracking Mode", section: .ios,
                     control: .choice([
                        ProfileChoice(value: Double(kGLTrackingModeOff.rawValue), token: "off", label: "Off"),
                        ProfileChoice(value: Double(kGLTrackingModeStandard.rawValue), token: "standard", label: "Standard"),
                        ProfileChoice(value: Double(kGLTrackingModeSignificant.rawValue), token: "significant", label: "Significant"),
                        ProfileChoice(value: Double(kGLTrackingModeStandardAndSignificant.rawValue), token: "both", label: "Both"),
                     ]),
                     defaultValue: Double(kGLTrackingModeStandard.rawValue),
                     read: { Double(manager.trackingMode.rawValue) },
                     write: { defaults.set(Int($0), forKey: GLSignificantLocationModeDefaultsName) }),
        ProfileField(key: "visit_tracking", label: "Visit Tracking", section: .ios,
                     control: .choice([
                        ProfileChoice(value: 0, token: "false", label: "Off"),
                        ProfileChoice(value: 1, token: "true", label: "On"),
                     ]),
                     defaultValue: 0,
                     read: { manager.visitTrackingEnabled ? 1 : 0 },
                     write: { defaults.set($0 != 0, forKey: GLVisitTrackingEnabledDefaultsName) }),
        ProfileField(key: "desired_accuracy", label: "Desired Accuracy", section: .ios,
                     control: .choice(accuracyChoices), defaultValue: kCLLocationAccuracyHundredMeters,
                     read: { manager.desiredAccuracy },
                     write: { manager.desiredAccuracy = $0 }),
        ProfileField(key: "activity_type", label: "Activity Type", section: .ios,
                     control: .choice(activityChoices), defaultValue: 1,
                     read: { number(GLActivityTypeDefaultsName, default: 1) },
                     write: { defaults.set(Int($0), forKey: GLActivityTypeDefaultsName) }),
        ProfileField(key: "background_indicator", label: "Show Background Location Indicator",
                     footnote: indicatorFootnote, section: .ios,
                     control: .choice(noYes), defaultValue: 0,
                     read: { manager.showBackgroundLocationIndicator ? 1 : 0 },
                     write: { manager.showBackgroundLocationIndicator = $0 != 0 }),
        ProfileField(key: "pause_automatically", label: "Pause Updates Automatically",
                     footnote: pauseFootnote, section: .ios,
                     control: .choice(noYes), defaultValue: 0,
                     read: { manager.pausesAutomatically ? 1 : 0 },
                     write: { manager.pausesAutomatically = $0 != 0 }),

        ProfileField(key: "logging_mode", label: "Logging Mode",
                     footnote: "Log all location data or only send the latest location update in each batch. "
                        + "Owntracks mode sends only the latest point in Owntracks format.",
                     section: .overland,
                     control: .choice([
                        ProfileChoice(value: Double(kGLLoggingModeAllData.rawValue), token: "all", label: "All Data"),
                        ProfileChoice(value: Double(kGLLoggingModeOnlyLatest.rawValue), token: "latest", label: "Only Latest"),
                        ProfileChoice(value: Double(kGLLoggingModeOwntracks.rawValue), token: "owntracks", label: "Owntracks"),
                     ]),
                     defaultValue: Double(kGLLoggingModeAllData.rawValue),
                     read: { Double(manager.loggingMode.rawValue) },
                     write: { manager.loggingMode = GLLoggingMode(rawValue: UInt32($0)) }),
        ProfileField(key: "batch_size", label: "Locations per Batch", footnote: batchFootnote, section: .overland,
                     control: .choice(batchChoices), defaultValue: 200,
                     read: { Double(manager.pointsPerBatch) },
                     write: { manager.pointsPerBatch = Int32($0) }),
        ProfileField(key: "auto_stop_radius", label: "Auto-Stop Radius", footnote: autoStopRadiusFootnote, section: .overland,
                     control: .slider(.autoStopRadius), defaultValue: -1,
                     read: { AutoStop.shared.radius },
                     write: { AutoStop.shared.radius = $0 }),
        ProfileField(key: "auto_stop_time", label: "Auto-Stop After", footnote: autoStopTimeFootnote, section: .overland,
                     control: .slider(.autoStopTime), defaultValue: 120,
                     read: { Double(AutoStop.shared.seconds) },
                     write: { AutoStop.shared.seconds = Int($0) }),
        ProfileField(key: "auto_stop_sleep", label: "Auto-Stop Sleeps", footnote: autoStopSleepFootnote, section: .overland,
                     control: .toggle, defaultValue: 0,
                     read: { AutoStop.shared.motionWake ? 1 : 0 },
                     write: { AutoStop.shared.motionWake = $0 != 0 }),
        ProfileField(key: "resume_with_geofence", label: "Resume with Geofence",
                     footnote: "If \"Pause Updates Automatically\" is enabled, this sets a geofence to attempt to resume updates automatically.",
                     section: .overland,
                     control: .choice([
                        ProfileChoice(value: -1, token: "off", label: "Off"),
                        ProfileChoice(value: 100, token: "100m", label: "100m"),
                        ProfileChoice(value: 200, token: "200m", label: "200m"),
                        ProfileChoice(value: 500, token: "500m", label: "500m"),
                        ProfileChoice(value: 1000, token: "1km", label: "1km"),
                        ProfileChoice(value: 2000, token: "2km", label: "2km"),
                     ]),
                     defaultValue: -1,
                     read: { manager.resumesAfterDistance },
                     write: { manager.resumesAfterDistance = $0 }),
        ProfileField(key: "min_distance", label: "Min Distance Between Points", footnote: minDistanceFootnote, section: .overland,
                     control: .slider(.minDistance), defaultValue: -1,
                     read: { manager.discardPointsWithinDistance },
                     write: { manager.discardPointsWithinDistance = $0 }),
        ProfileField(key: "min_time", label: "Min Time Between Points", footnote: minTimeFootnote, section: .overland,
                     control: .slider(.minTime), defaultValue: 1,
                     read: { Double(manager.discardPointsWithinSeconds) },
                     write: { manager.discardPointsWithinSeconds = Int32($0) }),
        ProfileField(key: "max_accuracy", label: "Max Accuracy of Points", footnote: maxAccuracyFootnote, section: .overland,
                     control: .slider(.maxAccuracy), defaultValue: -1,
                     read: { manager.discardPointsWorseThanAccuracy },
                     write: { manager.discardPointsWorseThanAccuracy = $0 }),
        ProfileField(key: "discard_without_gps", label: "Discard points without GPS", footnote: withoutGPSFootnote, section: .overland,
                     control: .toggle, defaultValue: 0,
                     read: { manager.discardPointsWithoutGPS ? 1 : 0 },
                     write: { manager.discardPointsWithoutGPS = $0 != 0 }),
        ProfileField(key: "discard_stationary", label: "Discard points while stationary", footnote: stationaryFootnote, section: .overland,
                     control: .toggle, defaultValue: 0,
                     read: { manager.discardPointsWhileStationary ? 1 : 0 },
                     write: { manager.discardPointsWhileStationary = $0 != 0 }),
    ]

    // MARK: Trip profiles

    static let trip: [ProfileField] = [
        ProfileField(key: "desired_accuracy", label: "Desired Accuracy", section: .ios,
                     control: .choice(accuracyChoices), defaultValue: kCLLocationAccuracyHundredMeters,
                     read: { manager.desiredAccuracyDuringTrip },
                     write: { manager.desiredAccuracyDuringTrip = $0 }),
        ProfileField(key: "activity_type", label: "Activity Type", section: .ios,
                     control: .choice(activityChoices), defaultValue: 1,
                     read: { number(GLTripActivityTypeDefaultsName, default: 1) },
                     write: { defaults.set(Int($0), forKey: GLTripActivityTypeDefaultsName) }),
        ProfileField(key: "background_indicator", label: "Show Location Indicator During Trips",
                     footnote: indicatorFootnote, section: .ios,
                     control: .choice(noYes), defaultValue: 1,
                     read: { manager.showBackgroundLocationIndicatorDuringTrip ? 1 : 0 },
                     write: { manager.showBackgroundLocationIndicatorDuringTrip = $0 != 0 }),
        ProfileField(key: "pause_automatically", label: "Pause Updates Automatically",
                     footnote: pauseFootnote, section: .ios,
                     control: .choice(noYes), defaultValue: 0,
                     read: { manager.pausesAutomaticallyDuringTrip ? 1 : 0 },
                     write: { manager.pausesAutomaticallyDuringTrip = $0 != 0 }),
        ProfileField(key: "prevent_screen_lock", label: "Prevent screen lock during trip", section: .ios,
                     control: .toggle, defaultValue: 0,
                     read: { defaults.bool(forKey: GLScreenLockEnabledDefaultsName) ? 1 : 0 },
                     write: { defaults.set($0 != 0, forKey: GLScreenLockEnabledDefaultsName) }),

        ProfileField(key: "logging_mode", label: "Logging Mode",
                     footnote: "Whether to log all location data or only send the latest location update in each batch.",
                     section: .overland,
                     control: .choice([
                        ProfileChoice(value: Double(kGLLoggingModeAllData.rawValue), token: "all", label: "All Data"),
                        ProfileChoice(value: Double(kGLLoggingModeOnlyLatest.rawValue), token: "latest", label: "Only Latest"),
                     ]),
                     defaultValue: Double(kGLLoggingModeAllData.rawValue),
                     read: { Double(manager.loggingModeDuringTrip.rawValue) },
                     write: { manager.loggingModeDuringTrip = GLLoggingMode(rawValue: UInt32($0)) }),
        ProfileField(key: "batch_size", label: "Locations per Batch", footnote: batchFootnote, section: .overland,
                     control: .choice(batchChoices), defaultValue: 200,
                     read: { Double(manager.pointsPerBatchDuringTrip) },
                     write: { manager.pointsPerBatchDuringTrip = Int32($0) }),
        // Written straight to the setting: the prompt watches it, and its own setter asks for
        // notification permission, which ProfileStore does only when the user picked the profile
        ProfileField(key: "ask_to_end_when_stopped", label: "Ask to End Trip When Stopped",
                     footnote: "When you stop moving during a trip, send a notification asking whether to end it. "
                        + "Ending it from the notification ends the trip at the time you stopped.",
                     section: .overland,
                     control: .toggle, defaultValue: 0,
                     read: { defaults.bool(forKey: GLTripAskToEndWhenStoppedDefaultsName) ? 1 : 0 },
                     write: { defaults.set($0 != 0, forKey: GLTripAskToEndWhenStoppedDefaultsName) }),
        ProfileField(key: "auto_stop_radius", label: "Auto-Stop Radius", footnote: autoStopRadiusFootnote, section: .overland,
                     control: .slider(.autoStopRadius), defaultValue: -1,
                     read: { AutoStop.shared.radiusDuringTrip },
                     write: { AutoStop.shared.radiusDuringTrip = $0 }),
        ProfileField(key: "auto_stop_time", label: "Auto-Stop After", footnote: autoStopTimeFootnote, section: .overland,
                     control: .slider(.autoStopTime), defaultValue: 600,
                     read: { Double(AutoStop.shared.secondsDuringTrip) },
                     write: { AutoStop.shared.secondsDuringTrip = Int($0) }),
        ProfileField(key: "min_distance", label: "Min Distance Between Points", footnote: minDistanceFootnote, section: .overland,
                     control: .slider(.minDistance), defaultValue: -1,
                     read: { manager.discardPointsWithinDistanceDuringTrip },
                     write: { manager.discardPointsWithinDistanceDuringTrip = $0 }),
        ProfileField(key: "min_time", label: "Min Time Between Points", footnote: minTimeFootnote, section: .overland,
                     control: .slider(.minTime), defaultValue: 1,
                     read: { Double(manager.discardPointsWithinSecondsDuringTrip) },
                     write: { manager.discardPointsWithinSecondsDuringTrip = Int32($0) }),
        ProfileField(key: "max_accuracy", label: "Max Accuracy of Points", footnote: maxAccuracyFootnote, section: .overland,
                     control: .slider(.maxAccuracy), defaultValue: -1,
                     read: { manager.discardPointsWorseThanAccuracyDuringTrip },
                     write: { manager.discardPointsWorseThanAccuracyDuringTrip = $0 }),
        ProfileField(key: "discard_without_gps", label: "Discard points without GPS", footnote: withoutGPSFootnote, section: .overland,
                     control: .toggle, defaultValue: 0,
                     read: { manager.discardPointsWithoutGPSDuringTrip ? 1 : 0 },
                     write: { manager.discardPointsWithoutGPSDuringTrip = $0 != 0 }),
        ProfileField(key: "discard_stationary", label: "Discard points while stationary", footnote: stationaryFootnote, section: .overland,
                     control: .toggle, defaultValue: 0,
                     read: { manager.discardPointsWhileStationaryDuringTrip ? 1 : 0 },
                     write: { manager.discardPointsWhileStationaryDuringTrip = $0 != 0 }),
    ]
}
