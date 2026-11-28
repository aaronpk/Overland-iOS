//
//  TrackingReminder.swift
//  Overland
//
//  The "Location updates were stopped" reminder. It warns when tracking should be running but iOS
//  has stopped the app: terminated it, or suspended it because the location session ended.
//
//  The reminder is a notification scheduled 10 minutes ahead, and pushed back once a minute for as
//  long as the app is running with tracking on. Nothing can run at the moment the app is stopped,
//  so the notification is left to fire by itself. It's pushed back by a timer and not by location
//  updates, since a phone that's sitting still can go much longer than 10 minutes without one.
//
//  GLManager tells this when tracking starts, stops, pauses and resumes.
//

import CoreLocation
import Foundation
import UserNotifications

@objc(GLTrackingReminder) final class TrackingReminder: NSObject {
    @objc static let shared = TrackingReminder()

    private static let notificationID = "reminder"
    private static let reminderInterval: TimeInterval = 600
    // Also the most often a notification request is made, so the system isn't hammered with them
    private static let heartbeatInterval: TimeInterval = 60

    // iOS paused the updates, which is expected, and they resume when the phone moves
    private var paused = false
    private var timer: Timer?
    private var lastScheduled: Date?
    // A reminder scheduled before this launch can still be pending, so the first cancel always runs
    private var cancelled = false

    // Only used to read the authorization status
    private lazy var locationManager = CLLocationManager()
    // The notification calls are synchronous calls to the notification service, so they're kept
    // off the main thread, where a slow service would block app launch. One queue keeps them in order.
    private let queue = DispatchQueue(label: "com.aaronpk.overland.tracking-reminder", qos: .utility)

    // Called on the main thread whenever something the reminder depends on may have changed
    @objc func refresh() {
        if shouldBeArmed {
            schedule()
            startTimer()
        } else {
            stopTimer()
            cancel()
        }
    }

    @objc func updatesPaused() {
        paused = true
        refresh()
    }

    @objc func updatesResumed() {
        paused = false
        refresh()
    }

    private var shouldBeArmed: Bool {
        let manager: GLManager = GLManager.shared()
        guard manager.trackingEnabled else { return false }

        // Only continuous updates keep the app running. With significant changes only, visits only,
        // or tracking mode Off, the app is expected to be suspended between updates.
        let mode = manager.trackingMode
        let continuousUpdates = manager.tripInProgress()
            || mode == kGLTrackingModeStandard
            || mode == kGLTrackingModeStandardAndSignificant
        guard continuousUpdates else { return false }

        // Updates were stopped on purpose, by iOS pausing them or by auto-stop
        guard !paused, !AutoStop.shared.stopped else { return false }

        // Without location access no updates arrive even though the app may still be running, so
        // stop pushing the reminder back and let it fire
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            return true
        default:
            return false
        }
    }

    private func schedule() {
        if let lastScheduled, -lastScheduled.timeIntervalSinceNow < TrackingReminder.heartbeatInterval - 1 {
            return
        }
        lastScheduled = Date()
        cancelled = false

        let content = UNMutableNotificationContent()
        content.title = NSString.localizedUserNotificationString(forKey: "Overland", arguments: nil)
        content.body = NSString.localizedUserNotificationString(forKey: "Location updates were stopped. Launch the app to resume.", arguments: nil)
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TrackingReminder.reminderInterval, repeats: false)
        // A request with the same identifier replaces the pending one
        let request = UNNotificationRequest(identifier: TrackingReminder.notificationID, content: content, trigger: trigger)
        queue.async {
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
    }

    private func cancel() {
        guard !cancelled else { return }
        cancelled = true
        lastScheduled = nil
        queue.async {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [TrackingReminder.notificationID])
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: TrackingReminder.heartbeatInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
