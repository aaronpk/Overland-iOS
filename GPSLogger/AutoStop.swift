//
//  AutoStop.swift
//  Overland
//
//  Auto-stop: when the phone stays within a radius for a while, GLManager stops location updates
//  to save battery, and starts them again once the phone leaves. This holds the settings and
//  decides when to stop and resume. GLManager does the stopping and resuming.
//

import CoreLocation
import CoreMotion
import Foundation

@objc(GLAutoStopProbeResult) enum AutoStopProbeResult: Int {
    case inconclusive
    case inside
    case outside
}

@objc(GLAutoStop) final class AutoStop: NSObject {
    @objc static let shared = AutoStop()

    private static let radiusKey = "GLAutoStopRadiusDefaults"
    private static let secondsKey = "GLAutoStopSecondsDefaults"
    private static let tripRadiusKey = "GLTripAutoStopRadiusDefaults"
    private static let tripSecondsKey = "GLTripAutoStopSecondsDefaults"
    private static let motionWakeKey = "GLAutoStopMotionWakeDefaults"

    // Longer during a trip, so stopping at a red light doesn't end the trip
    private static let defaultSeconds = 120
    private static let defaultTripSeconds = 600

    // Points less accurate than this don't count, the same limit the trip distance uses
    private static let maxUsableAccuracy: CLLocationAccuracy = 200
    // Most a fix's own error widens the radius, so a very poor fix can't hide a real move
    private static let maxAccuracyAllowance: CLLocationAccuracy = 100
    private static let settleSeconds: TimeInterval = 30

    // The last place the phone moved away from
    private var anchor: CLLocation?
    // Where updates were stopped, and the radius the phone has to leave to start them again
    private var stoppedLocation: CLLocation?
    private(set) var stoppedRadius: CLLocationDistance = 0

    // Updates are stopped by sleeping: the location session stays open, asking for almost nothing,
    // so the app keeps running and the motion sensors can start the updates again. Otherwise the
    // location session is ended, and only a geofence or a significant location change restarts it.
    @objc private(set) var sleeping = false

    // The phone has stayed within the radius for a short while, so the updates that follow are
    // probably a stay. GLManager can use a lower accuracy while this is true.
    @objc private(set) var settled = false

    @objc var stopped: Bool { stoppedLocation != nil }

    // Auto-stop is turned on for the current settings, or it stopped the updates. GLManager doesn't
    // show the paused and resumed notifications while it is.
    @objc var active: Bool { currentRadius > 0 || stopped }

    // MARK: Settings

    // Meters, or -1 for off, the default
    @objc var radius: CLLocationDistance {
        get { Self.double(Self.radiusKey) ?? -1 }
        set { UserDefaults.standard.set(newValue, forKey: Self.radiusKey) }
    }

    @objc var seconds: Int {
        get { Self.int(Self.secondsKey) ?? Self.defaultSeconds }
        set { UserDefaults.standard.set(newValue, forKey: Self.secondsKey) }
    }

    @objc var radiusDuringTrip: CLLocationDistance {
        get { Self.double(Self.tripRadiusKey) ?? -1 }
        set { UserDefaults.standard.set(newValue, forKey: Self.tripRadiusKey) }
    }

    @objc var secondsDuringTrip: Int {
        get { Self.int(Self.tripSecondsKey) ?? Self.defaultTripSeconds }
        set { UserDefaults.standard.set(newValue, forKey: Self.tripSecondsKey) }
    }

    // Sleep instead of ending the location session when auto-stop triggers, and resume as soon as
    // the motion sensors report movement. Off by default.
    @objc var motionWake: Bool {
        get { UserDefaults.standard.bool(forKey: Self.motionWakeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.motionWakeKey) }
    }

    @objc var canSleep: Bool {
        motionWake
            && CMMotionActivityManager.isActivityAvailable()
            && CMMotionActivityManager.authorizationStatus() == .authorized
    }

    private var tripInProgress: Bool {
        let manager: GLManager = GLManager.shared()
        return manager.tripInProgress()
    }

    private var currentRadius: CLLocationDistance { tripInProgress ? radiusDuringTrip : radius }
    private var currentSeconds: Int { tripInProgress ? secondsDuringTrip : seconds }
    // The radius currently in effect (stopped radius while stopped/sleeping, else the active setting)
    var effectiveRadius: CLLocationDistance { stopped ? stoppedRadius : currentRadius }

    // MARK: Stopping and resuming

    // Called with each new location while updates are running. Returns true when the phone has
    // stayed within the radius for long enough, and updates should stop.
    @objc func shouldStop(after location: CLLocation) -> Bool {
        let radius = currentRadius
        guard radius > 0, !stopped else {
            anchor = nil
            settled = false
            return false
        }
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= Self.maxUsableAccuracy else {
            return false
        }
        // Jitter in a poor fix shouldn't count as movement, so the radius grows with the error of
        // the fixes being compared, up to a limit
        let allowance = min(max(location.horizontalAccuracy, anchor?.horizontalAccuracy ?? 0), Self.maxAccuracyAllowance)
        guard let anchor, location.distance(from: anchor) <= max(radius, allowance) else {
            self.anchor = location
            settled = false
            return false
        }
        let elapsed = location.timestamp.timeIntervalSince(anchor.timestamp)
        settled = elapsed >= Self.settleSeconds
        return elapsed >= Double(currentSeconds)
    }

    @objc func markStopped(at location: CLLocation, sleeping: Bool) {
        stoppedLocation = location
        stoppedRadius = currentRadius
        self.sleeping = sleeping
        settled = false
        anchor = nil
    }

    // Called with locations that arrive while updates are stopped, such as significant location
    // changes. Returns true once the phone has left the radius.
    @objc func shouldResume(at location: CLLocation) -> Bool {
        guard let stoppedLocation else { return false }
        let allowance = min(max(location.horizontalAccuracy, 0), Self.maxAccuracyAllowance)
        return location.distance(from: stoppedLocation) > stoppedRadius + allowance
    }

    // The result of a location fix taken while sleeping. Fixes older than `since` or worse than
    // `maxAccuracy` are inconclusive so cached or very coarse fixes don't end a probe early.
    @objc func probeResult(for location: CLLocation, maxAccuracy: CLLocationAccuracy, since: Date?) -> AutoStopProbeResult {
        if let since, location.timestamp < since {
            return .inconclusive
        }
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= maxAccuracy else {
            return .inconclusive
        }
        return shouldResume(at: location) ? .outside : .inside
    }

    // Called whenever tracking starts again
    @objc func reset() {
        anchor = nil
        stoppedLocation = nil
        sleeping = false
        settled = false
    }

    private static func double(_ key: String) -> Double? {
        UserDefaults.standard.object(forKey: key) == nil ? nil : UserDefaults.standard.double(forKey: key)
    }

    private static func int(_ key: String) -> Int? {
        UserDefaults.standard.object(forKey: key) == nil ? nil : UserDefaults.standard.integer(forKey: key)
    }
}
