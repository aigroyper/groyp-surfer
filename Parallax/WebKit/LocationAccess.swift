import CoreLocation

/// The Mac’s location permission. A site grant does nothing until this is allowed too.
@MainActor
final class LocationAccess: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAccess()

    private let manager = CLLocationManager()
    private var waiters: [(Bool) -> Void] = []

    func authorize(_ done: @escaping (Bool) -> Void) {
        manager.delegate = self
        switch manager.authorizationStatus {
        case .authorized, .authorizedAlways:
            done(true)
        case .denied, .restricted:
            done(false)
        case .notDetermined:
            waiters.append(done)
            manager.requestWhenInUseAuthorization()
        @unknown default:
            done(false)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let allowed: Bool
        switch manager.authorizationStatus {
        case .authorized, .authorizedAlways:
            allowed = true
        case .notDetermined:
            return
        default:
            allowed = false
        }
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0(allowed) }
    }
}
