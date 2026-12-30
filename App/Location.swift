import Foundation
import CoreLocation
import EFMeshKit

/// The phone's position and compass heading. Asks for "while using the app" only; background is an
/// opt-in (Advanced). Gives the radio the phone's position when the radio has no GPS.
@MainActor
final class Location: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var heading: CLLocationDirection?
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private let manager = CLLocationManager()
    /// Called with each new fix worth sending (at most every 30 s, or after 50 m).
    var onFix: ((CLLocation) -> Void)?
    private var lastSent: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
        authorization = manager.authorizationStatus
    }

    var allowed: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    func requestWhenInUse() { manager.requestWhenInUseAuthorization() }

    func start() {
        guard allowed else { return }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// Debug/screenshots: a fixed position.
    func pretend(_ l: CLLocation, heading h: Double? = nil) { location = l; heading = h }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in self.authorization = s }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 100 else { return }
        Task { @MainActor in
            self.location = l
            if let last = self.lastSent, l.timestamp.timeIntervalSince(last.timestamp) < 30, l.distance(from: last) < 50 { return }
            self.lastSent = l
            self.onFix?(l)
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) {
        let v = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        Task { @MainActor in self.heading = v }
    }
}

extension CLLocation {
    var radioPosition: RadioPosition {
        RadioPosition(latitude: coordinate.latitude, longitude: coordinate.longitude,
                      altitude: verticalAccuracy >= 0 ? Safe.int32(altitude) : nil, precisionBits: 32, time: timestamp)
    }

    /// Bearing to another point, degrees from true north.
    func bearing(to c: CLLocationCoordinate2D) -> Double {
        let la1 = coordinate.latitude * .pi / 180, la2 = c.latitude * .pi / 180
        let dl = (c.longitude - coordinate.longitude) * .pi / 180
        let y = sin(dl) * cos(la2)
        let x = cos(la1) * sin(la2) - sin(la1) * cos(la2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}
