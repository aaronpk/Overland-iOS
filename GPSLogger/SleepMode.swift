//
//  SleepMode.swift
//  Overland
//
//  Decides how auto-stop's sleep mode behaves: how long to sleep between checks, how accurate a
//  check needs to be, and how much to trust that the phone will stay where it is. GLManager runs
//  the timers and the location manager.
//
//  When "Learn Auto-sleep places" is turned on in Settings, places where the phone has slept before are
//  remembered with how long it usually stays. Early in a long stay the checks are far apart. Close
//  to the usual departure time they come more often. Learned places are also marked on the map.
//  Everything is stored on the device.
//

import CoreLocation
import Foundation
import MapKit
import UIKit

@objc(GLSleepMode) final class SleepMode: NSObject {
    @objc static let shared = SleepMode()
    @objc static let placesChangedNotification = Notification.Name("GLSleepPlacesChanged")

    fileprivate struct Place: Codable {
        var latitude: Double
        var longitude: Double
        var visits: Int
        // Moving average of how long the phone slept there
        var typicalStay: TimeInterval
        var lastSeen: Date

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
    }

    private static let learnPlacesKey = "GLSleepLearnPlacesDefaults"
    private static let placesKey = "GLSleepPlacesDefaults"
    private static let maxPlaces = 40
    // Shorter stays are noise, such as waiting at a light
    private static let minRecordedStay: TimeInterval = 300
    // Cap outliers (e.g. a multi-day stay or clock jump) so they don't skew typical stay
    private static let maxRecordedStay: TimeInterval = 12 * 3600
    private static let minVisitsToTrust = 2

    private static let baseInterval: TimeInterval = 60
    private static let nearDepartureInterval: TimeInterval = 30
    private static let maxInterval: TimeInterval = 900
    private static let longestEarlyInterval: TimeInterval = 600

    private var places: [Place] = []
    private var currentSleep: (location: CLLocation, start: Date)?

    override init() {
        if let data = UserDefaults.standard.data(forKey: Self.placesKey),
           let saved = try? JSONDecoder().decode([Place].self, from: data) {
            places = saved
        }
        super.init()
    }

    // MARK: Settings

    @objc var learnPlaces: Bool {
        get { UserDefaults.standard.bool(forKey: Self.learnPlacesKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.learnPlacesKey)
            NotificationCenter.default.post(name: Self.placesChangedNotification, object: self)
        }
    }

    fileprivate var visiblePlaces: [Place] {
        learnPlaces ? places : []
    }

    fileprivate var activeSleepCircle: (coordinate: CLLocationCoordinate2D, radius: CLLocationDistance)? {
        let radius = AutoStop.shared.effectiveRadius
        guard learnPlaces, radius > 0, let currentSleep else { return nil }
        let center = nearestPlaceIndex(to: currentSleep.location).map { places[$0].coordinate }
            ?? currentSleep.location.coordinate
        return (center, radius)
    }

    // MARK: Sleep cycle

    @objc func began(at location: CLLocation) {
        currentSleep = (location, Date())
        NotificationCenter.default.post(name: Self.placesChangedNotification, object: self)
    }

    // Sleeping is over because the phone moved, or tracking was restarted. A long enough stay is
    // added to what is known about the place when learning is turned on.
    @objc func ended() {
        guard let sleep = currentSleep else { return }
        currentSleep = nil
        guard learnPlaces else {
            NotificationCenter.default.post(name: Self.placesChangedNotification, object: self)
            return
        }
        let stay = min(-sleep.start.timeIntervalSinceNow, Self.maxRecordedStay)
        guard stay >= Self.minRecordedStay else {
            NotificationCenter.default.post(name: Self.placesChangedNotification, object: self)
            return
        }

        if let index = nearestPlaceIndex(to: sleep.location) {
            places[index].typicalStay = 0.7 * places[index].typicalStay + 0.3 * stay
            places[index].latitude = 0.85 * places[index].latitude + 0.15 * sleep.location.coordinate.latitude
            places[index].longitude = 0.85 * places[index].longitude + 0.15 * sleep.location.coordinate.longitude
            places[index].visits += 1
            places[index].lastSeen = Date()
        } else {
            places.append(Place(latitude: sleep.location.coordinate.latitude,
                                longitude: sleep.location.coordinate.longitude,
                                visits: 1, typicalStay: stay, lastSeen: Date()))
            if places.count > Self.maxPlaces {
                places = Array(places.sorted { $0.lastSeen > $1.lastSeen }.prefix(Self.maxPlaces))
            }
        }
        save()
    }

    // Forget the current sleep without learning from it
    @objc func cancel() {
        guard currentSleep != nil else { return }
        currentSleep = nil
        NotificationCenter.default.post(name: Self.placesChangedNotification, object: self)
    }

    // Seconds until the next check on whether the phone has moved
    @objc func nextWakeInterval() -> TimeInterval {
        var interval = Self.baseInterval

        if learnPlaces, let currentSleep, let index = nearestPlaceIndex(to: currentSleep.location),
           places[index].visits >= Self.minVisitsToTrust, places[index].typicalStay > 0 {
            let typical = places[index].typicalStay
            let ratio = -currentSleep.start.timeIntervalSinceNow / typical
            if ratio < 0.5 {
                // Early in a usual stay: leaving is unlikely, so check rarely
                interval = min(max(typical / 15, Self.baseInterval), Self.longestEarlyInterval)
            } else if ratio < 1.5 {
                // Around the usual departure time: check often
                interval = Self.nearDepartureInterval
            }
        }

        if Self.powerSaving {
            interval *= 2
        }
        return min(interval, Self.maxInterval)
    }

    // A check only needs to tell whether the phone left the radius, so a wide radius or a low
    // battery doesn't need the best accuracy
    @objc func probeAccuracy() -> CLLocationAccuracy {
        if Self.powerSaving || AutoStop.shared.stoppedRadius >= 100 {
            return kCLLocationAccuracyHundredMeters
        }
        return kCLLocationAccuracyNearestTenMeters
    }

    // Accepted horizontal error for a probe at the given requested accuracy. Hundred-meter fixes
    // often land slightly above 100m (e.g. 100–145m on Wi-Fi), so allow up to 150m to avoid
    // waiting out the full probe timeout on every check.
    @objc func maxProbeAccuracy(for requestedAccuracy: CLLocationAccuracy) -> CLLocationAccuracy {
        requestedAccuracy >= kCLLocationAccuracyHundredMeters ? 150 : 100
    }

    // MARK: Power

    // Low Power Mode, a low battery that isn't charging, or a hot phone
    @objc static var powerSaving: Bool {
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled || [.serious, .critical].contains(info.thermalState) {
            return true
        }
        let device = UIDevice.current
        return device.batteryLevel >= 0 && device.batteryLevel < 0.3 && device.batteryState == .unplugged
    }

    // MARK: Places

    private func nearestPlaceIndex(to location: CLLocation) -> Int? {
        let radius = AutoStop.shared.effectiveRadius
        guard learnPlaces, radius > 0 else { return nil }
        return places.indices
            .map { ($0, places[$0].location.distance(from: location)) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?.0
    }

    private func save() {
        if let data = try? JSONEncoder().encode(places) {
            UserDefaults.standard.set(data, forKey: Self.placesKey)
        }
        NotificationCenter.default.post(name: Self.placesChangedNotification, object: self)
    }
}

// MARK: - Map annotations

private final class SleepPlaceAnnotation: MKPointAnnotation {}
private final class SleepRadiusCircle: MKCircle {}

// Displays learned sleep places on a map view without changing its region or zoom. Draws the
// configured radius circle when a sleep place is selected or while actively sleeping there, and
// removes it when deselected (tapping somewhere else on the map).
@objc(GLSleepPlaceAnnotations) final class SleepPlaceAnnotations: NSObject {
    private weak var mapView: MKMapView?
    private var annotations: [SleepPlaceAnnotation] = []
    private var radiusOverlay: SleepRadiusCircle?
    private static let reuseIdentifier = "sleep-place"

    @objc init(mapView: MKMapView) {
        self.mapView = mapView
        super.init()
    }

    @objc func attach() {
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: SleepMode.placesChangedNotification, object: nil)
        update()
    }

    @objc func detach() {
        NotificationCenter.default.removeObserver(self, name: SleepMode.placesChangedNotification, object: nil)
    }

    @objc func update() {
        guard let mapView else { return }
        mapView.removeAnnotations(annotations)
        annotations = SleepMode.shared.visiblePlaces.map { place in
            let annotation = SleepPlaceAnnotation()
            annotation.coordinate = place.coordinate
            annotation.title = "Learned sleep place"
            let minutes = Int(round(place.typicalStay / 60))
            let visits = place.visits == 1 ? "1 visit" : "\(place.visits) visits"
            annotation.subtitle = "\(visits) · ~\(minutes) min stay"
            return annotation
        }
        if !annotations.isEmpty {
            mapView.addAnnotations(annotations)
        }

        if let circle = SleepMode.shared.activeSleepCircle {
            showRadius(at: circle.coordinate, radius: circle.radius)
        } else {
            clearRadius()
        }
    }

    @objc func didSelect(_ annotation: MKAnnotation) {
        let radius = AutoStop.shared.effectiveRadius
        guard let sleepAnnotation = annotation as? SleepPlaceAnnotation,
              SleepMode.shared.learnPlaces,
              radius > 0 else { return }
        showRadius(at: sleepAnnotation.coordinate, radius: radius)
    }

    @objc func didDeselect(_ annotation: MKAnnotation) {
        guard annotation is SleepPlaceAnnotation else { return }
        clearRadius()
    }

    private func showRadius(at coordinate: CLLocationCoordinate2D, radius: CLLocationDistance) {
        clearRadius()
        guard let mapView else { return }
        let overlay = SleepRadiusCircle(center: coordinate, radius: radius)
        radiusOverlay = overlay
        mapView.addOverlay(overlay, level: .aboveRoads)
    }

    private func clearRadius() {
        if let radiusOverlay {
            mapView?.removeOverlay(radiusOverlay)
            self.radiusOverlay = nil
        }
    }

    @objc func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        guard overlay is SleepRadiusCircle else { return nil }
        let renderer = MKCircleRenderer(overlay: overlay)
        renderer.fillColor = UIColor.systemIndigo.withAlphaComponent(0.15)
        renderer.strokeColor = UIColor.systemIndigo.withAlphaComponent(0.6)
        renderer.lineWidth = 1.5
        return renderer
    }

    @objc func annotationView(for annotation: MKAnnotation, on mapView: MKMapView) -> MKAnnotationView? {
        guard annotation is SleepPlaceAnnotation else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.reuseIdentifier)
            ?? MKAnnotationView(annotation: annotation, reuseIdentifier: Self.reuseIdentifier)
        view.annotation = annotation
        view.canShowCallout = true
        view.displayPriority = .defaultLow
        view.image = Self.markerImage
        return view
    }

    private static let markerImage: UIImage? = {
        let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        guard let symbol = UIImage(systemName: "moon.zzz.fill", withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else {
            return nil
        }
        let size = CGSize(width: 22, height: 22)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
            let origin = CGPoint(x: (size.width - symbol.size.width) / 2,
                                 y: (size.height - symbol.size.height) / 2)
            symbol.draw(at: origin)
        }
    }()
}
