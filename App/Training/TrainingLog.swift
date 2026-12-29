import CoreLocation
import Foundation
import Observation

/// Trainingstagebuch der App. Der Coach trägt über `access` ein, die
/// Trainingsseite über `change`; beide schreiben sofort auf die Platte.
@MainActor
@Observable
final class TrainingLog {
    static let shared = TrainingLog()

    private(set) var data = TrainingLogData()
    /// Die Datei ist da, lässt sich aber nicht lesen. Dann wird nichts
    /// geschrieben, damit nichts verloren geht.
    private(set) var isUnreadable = false
    private(set) var isDemo = false
    @ObservationIgnored private var store: TrainingStore?

    private init() {}

    func use(demo: Bool) {
        guard store == nil || demo != isDemo else { return }
        isDemo = demo
        let store = TrainingStore(directory: AppModel.dataDirectory, demo: demo)
        self.store = store
        do {
            data = try store.load() ?? (demo ? DemoTraining.make(today: DayKey.today()) : TrainingLogData())
            isUnreadable = false
        } catch {
            data = TrainingLogData()
            isUnreadable = true
        }
    }

    func change(_ work: (inout TrainingLogData) throws -> Void) throws {
        guard let store, !isUnreadable else { throw TrainingLogError.unreadable }
        var copy = data
        try work(&copy)
        guard copy != data else { return }
        do { try store.save(copy) } catch { throw TrainingLogError.notSaved }
        data = copy
    }

    /// Für die Werkzeuge des Coachs. Wechselt währenddessen der Demo-Modus,
    /// landet nichts im falschen Tagebuch.
    func access(demo: Bool) -> TrainingLogAccess {
        TrainingLogAccess(
            read: { try await MainActor.run { try TrainingLog.shared.checked(demo).data } },
            update: { work in try await MainActor.run { try TrainingLog.shared.checked(demo).change(work) } }
        )
    }

    private func checked(_ demo: Bool) throws -> TrainingLog {
        guard demo == isDemo else { throw CoachToolError("The training log was switched meanwhile. Nothing was saved.") }
        guard !isUnreadable else { throw CoachToolError("The training log file cannot be read. Nothing was saved. Tell the user.") }
        return self
    }

    /// Teil von „Alle Daten löschen“.
    func wipe() {
        for demo in [true, false] { TrainingStore(directory: AppModel.dataDirectory, demo: demo).wipe() }
        store = nil
        use(demo: isDemo)
    }
}

/// Einmaliger, grober Standort für das Wetter.
@MainActor
final class CoachLocation: NSObject, CLLocationManagerDelegate {
    static let shared = CoachLocation()
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<CoachPlace?, Never>] = []

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func current() async -> CoachPlace? {
        if let last = manager.location, last.timestamp.timeIntervalSinceNow > -3600 { return place(last) }
        guard manager.authorizationStatus != .denied, manager.authorizationStatus != .restricted else { return nil }
        return await withCheckedContinuation { continuation in
            waiting.append(continuation)
            guard waiting.count == 1 else { return }
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
            Task {
                try? await Task.sleep(for: .seconds(20))
                finish(nil)
            }
        }
    }

    private func place(_ location: CLLocation) -> CoachPlace {
        CoachPlace(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    private func finish(_ place: CoachPlace?) {
        let list = waiting
        waiting = []
        list.forEach { $0.resume(returning: place) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in finish(locations.last.map(place)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in finish(nil) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard !waiting.isEmpty else { return }
            switch self.manager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: self.manager.requestLocation()
            case .notDetermined: break
            default: finish(nil)
            }
        }
    }
}
