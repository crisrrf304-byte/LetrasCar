import CoreLocation

/// iOS no deja que una app que SOLO reproduce audio en segundo plano actualice
/// su Actividad en vivo ("Process is only playing background media so is forbidden
/// to update activity"). Con ubicación de baja precisión activa, la app deja de ser
/// "solo audio" y las actualizaciones vuelven a funcionar con el teléfono bloqueado.
/// La ubicación no se guarda ni se envía a ningún lado.
final class LocationKeeper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var session: AnyObject? // CLBackgroundActivitySession (iOS 17+)
    private(set) var isRunning = false

    var authorizationText: String {
        switch manager.authorizationStatus {
        case .authorizedAlways: return "Ubicación: siempre ✓"
        case .authorizedWhenInUse: return "Ubicación: al usar la app ✓"
        case .denied, .restricted: return "Ubicación: denegada ✗ (actívala en Ajustes)"
        default: return "Ubicación: sin pedir"
        }
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = CLLocationDistanceMax
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .automotiveNavigation
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization() // al aceptar, se llama begin()
        case .authorizedWhenInUse, .authorizedAlways:
            begin()
        default:
            break
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        if #available(iOS 17.0, *) {
            (session as? CLBackgroundActivitySession)?.invalidate()
        }
        session = nil
    }

    private func begin() {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        if #available(iOS 17.0, *), session == nil {
            session = CLBackgroundActivitySession()
        }
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard isRunning else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            begin()
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // No se usa la ubicación: solo mantiene viva la app.
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Errores pasajeros (p. ej. sin señal) no importan.
    }
}
