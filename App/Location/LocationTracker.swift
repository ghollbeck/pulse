import CoreLocation
import Foundation
import Observation
import UIKit

/// Zeichnet den ganzen Tag über den Weg auf, auch im Hintergrund. Punkte landen
/// nur im lokalen TrackStore. `resumeIfEnabled()` muss beim App-Start sofort laufen
/// (AppDelegate), weil iOS die App auch ohne Oberfläche neu startet.
@MainActor
@Observable
final class LocationTracker: NSObject {
    static let shared = LocationTracker()

    enum Status {
        case off, needsPermission, denied, whenInUseOnly, reducedAccuracy, recording
    }

    private(set) var status: Status = .off
    private(set) var isEnabled = false
    private(set) var lastFixAt: Date?
    /// Zählt hoch, wenn es für die Karte Neues gibt. Ändert sich nur, solange die App
    /// aktiv ist: SwiftUI-Arbeit im Hintergrund bremst sonst die Ortung aus.
    private(set) var revision = 0
    /// Zählt Importe und Löschungen, die auch vergangene Tage auf der Karte ändern.
    private(set) var pastRevision = 0

    let store: TrackStore

    // MARK: - Konstanten

    private enum Tuning {
        static let restRadius: CLLocationDistance = 40
        static let restDelay: TimeInterval = 4 * 60
        static let movingFilter: CLLocationDistance = 10
        static let restingFilter: CLLocationDistance = 30
        /// Ungenauere Punkte zählen nicht für die Ruhe-Erkennung.
        static let anchorAccuracy: CLLocationAccuracy = 200
        /// Reine Funkzellen-Ortung, auf der Karte wertlos.
        static let worstAccuracy: CLLocationAccuracy = 1000
        /// Schlechtere Höhen ergäben erfundene Hügel.
        static let worstVerticalAccuracy: CLLocationAccuracy = 20
        static let tick: TimeInterval = 30
        static let bufferSize = 20
        static let bufferLimit = 5000
        static let revisionInterval: TimeInterval = 15
    }

    // MARK: - Interner Zustand (bewusst nicht beobachtbar)

    private let manager = CLLocationManager()
    private let markerURL: URL
    private let tracksURL: URL
    @ObservationIgnored private var backgroundSession: CLBackgroundActivitySession?
    /// CLServiceSession, erst ab iOS 18 verfügbar.
    @ObservationIgnored private var serviceSession: AnyObject?
    @ObservationIgnored private var sessionsNeedForeground = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var appActive = false
    @ObservationIgnored private var wantsAlways = false
    /// Frisch eingeschaltet (statt fortgesetzt): ältere Punkte nie übernehmen.
    @ObservationIgnored private var freshStart = false

    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var oldestAccepted = Date.distantPast
    @ObservationIgnored private var seen: Set<Date> = []
    @ObservationIgnored private var latest: CLLocation?
    @ObservationIgnored private var buffer: [TrackPoint] = []
    @ObservationIgnored private var hasNews = false
    @ObservationIgnored private var lastRevisionAt = Date.distantPast
    @ObservationIgnored private var backupExcluded = false

    @ObservationIgnored private var resting = false
    @ObservationIgnored private var anchor: CLLocation?
    @ObservationIgnored private var anchorSince = Date.distantPast
    @ObservationIgnored private var lastRestMark = Date.distantPast
    @ObservationIgnored private var lastTick = Date.distantPast

    private override init() {
        let directory = AppModel.dataDirectory
        store = TrackStore(directory: directory)
        tracksURL = directory.appendingPathComponent("Tracks", isDirectory: true)
        // Datei statt UserDefaults: Ob sie existiert, ist auch nach einem Neustart
        // des iPhones vor dem ersten Entsperren lesbar.
        markerURL = Self.markerURL
        super.init()
        isEnabled = FileManager.default.fileExists(atPath: markerURL.path)

        manager.delegate = self
        manager.activityType = .other // .fitness schaltet die Ortung in Gebäuden ab
        manager.pausesLocationUpdatesAutomatically = false

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(saveNow), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(saveNow), name: UIApplication.willTerminateNotification, object: nil)
    }

    private static var markerURL: URL {
        AppModel.dataDirectory.appendingPathComponent("tracking.on")
    }

    /// true, wenn iOS die App nach einem Neustart des iPhones vor dem ersten
    /// Entsperren gestartet hat: gespeicherte Dateien sind dann noch unlesbar.
    static var launchedBeforeFirstUnlock: Bool {
        FileManager.default.fileExists(atPath: markerURL.path) && (try? Data(contentsOf: markerURL)) == nil
    }

    // MARK: - Ein und aus

    /// Schaltet die Aufzeichnung ein und fragt nötigenfalls nach dem Zugriff.
    func enable() {
        if !isEnabled {
            try? FileManager.default.createDirectory(at: AppModel.dataDirectory, withIntermediateDirectories: true)
            try? Data("1".utf8).write(to: markerURL)
            Self.excludeFromBackup(markerURL)
            isEnabled = true
            freshStart = true
        }
        wantsAlways = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization() // „Immer" folgt nach der Antwort
        }
        refresh()
    }

    func disable() {
        stop()
        try? FileManager.default.removeItem(at: markerURL)
        isEnabled = false
        wantsAlways = false
        refresh()
    }

    func resumeIfEnabled() {
        refresh()
    }

    /// Löscht alle Wege; eine laufende Aufzeichnung läuft weiter.
    func deleteAllTracks() {
        TrackLoader.clearCache()
        buffer = []
        store.wipe()
        backupExcluded = false
        pastRevision += 1
        contentChanged()
    }

    /// Übernimmt Tage aus der Google-Maps-Zeitachse.
    func importTimeline(_ days: [String: [ImportedSegment]]) -> Bool {
        let ok = store.saveImport(days)
        Self.excludeFromBackup(tracksURL)
        pastRevision += 1
        contentChanged()
        return ok
    }

    func removeTimeline() {
        store.removeImport()
        pastRevision += 1
        contentChanged()
    }

    /// Meldet der Karte neue Daten (z. B. Puls nach einem Sync).
    func contentChanged() {
        hasNews = true
        announce(force: true)
    }

    // MARK: - Status

    private func refresh() {
        let newStatus = currentStatus()
        if newStatus != status { status = newStatus }

        switch newStatus {
        case .off, .needsPermission, .denied:
            stop()
        case .whenInUseOnly, .reducedAccuracy, .recording:
            start()
            holdServiceSession()
            askForAlwaysIfNeeded()
        }
    }

    private func currentStatus() -> Status {
        guard isEnabled else { return .off }
        switch manager.authorizationStatus {
        case .notDetermined:
            return .needsPermission
        case .denied, .restricted:
            return .denied
        case .authorizedWhenInUse:
            return manager.accuracyAuthorization == .reducedAccuracy ? .reducedAccuracy : .whenInUseOnly
        case .authorizedAlways:
            return manager.accuracyAuthorization == .reducedAccuracy ? .reducedAccuracy : .recording
        @unknown default:
            return .denied
        }
    }

    private func askForAlwaysIfNeeded() {
        guard wantsAlways, appActive, manager.authorizationStatus == .authorizedWhenInUse else { return }
        wantsAlways = false
        manager.requestAlwaysAuthorization()
    }

    // MARK: - Start und Stopp

    private func start() {
        guard !running else { return }
        running = true
        startedAt = Date()
        lastTick = startedAt
        // Nach einem Neustart liefert iOS aufgestaute Punkte nach: alles übernehmen, was
        // neuer ist als der letzte gespeicherte. Frisch gestartet zählt nur ab jetzt.
        oldestAccepted = startedAt.addingTimeInterval(-10)
        if !freshStart, let day = store.dayKeys.last(where: { !store.points(for: $0).isEmpty }), let last = store.points(for: day).last {
            oldestAccepted = min(oldestAccepted, last.t)
        }
        freshStart = false
        latest = nil
        anchor = nil
        seen = []

        // Reihenfolge wichtig: Session vor startUpdatingLocation, sonst hält iOS die
        // Ortung etwa eine Minute nach dem Wechsel in den Hintergrund an.
        backgroundSession = CLBackgroundActivitySession()
        holdServiceSession()
        sessionsNeedForeground = !appActive
        manager.allowsBackgroundLocationUpdates = true
        // Seit iOS 16.4 kann iOS Apps mit distanceFilter UND Significant Changes
        // sonst anhalten (Apple-Forum, Thread 726945).
        manager.showsBackgroundLocationIndicator = true
        startMoving(at: startedAt, from: nil)
        manager.startUpdatingLocation()
        // Startet die App neu, falls iOS sie beendet hat (nur mit „Immer").
        manager.startMonitoringSignificantLocationChanges()

        let timer = Timer(timeInterval: Tuning.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        dropServiceSession()
        flush()
    }

    /// Erst mit „Immer" anlegen: Die Session würde sonst selbst danach fragen.
    private func holdServiceSession() {
        guard #available(iOS 18.0, *) else { return }
        guard manager.authorizationStatus == .authorizedAlways else {
            dropServiceSession()
            return
        }
        guard serviceSession == nil else { return }
        serviceSession = CLServiceSession(authorization: .always)
        if !appActive { sessionsNeedForeground = true }
    }

    private func dropServiceSession() {
        if #available(iOS 18.0, *) {
            (serviceSession as? CLServiceSession)?.invalidate()
        }
        serviceSession = nil
    }

    /// Eine Session gilt nur, wenn sie im Vordergrund begann oder eine laufende
    /// fortsetzt. Deshalb einmal erneuern, sobald die App sichtbar ist.
    private func renewSessionsIfNeeded() {
        guard running, sessionsNeedForeground else { return }
        sessionsNeedForeground = false
        let old = backgroundSession
        backgroundSession = CLBackgroundActivitySession()
        old?.invalidate()
        dropServiceSession()
        holdServiceSession()
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
    }

    // MARK: - Punkte

    private func receive(_ locations: [CLLocation]) {
        guard running else { return }
        for location in locations {
            let time = location.timestamp
            guard location.horizontalAccuracy >= 0,
                  location.horizontalAccuracy <= Tuning.worstAccuracy,
                  CLLocationCoordinate2DIsValid(location.coordinate),
                  time > oldestAccepted,
                  !seen.contains(time) else { continue } // beide Dienste melden oft denselben Punkt
            if seen.count > 500 { seen = [] }
            seen.insert(time)
            buffer.append(TrackPoint(
                t: time,
                lat: location.coordinate.latitude,
                lon: location.coordinate.longitude,
                accuracy: location.horizontalAccuracy,
                speed: location.speed >= 0 ? location.speed : nil,
                altitude: Self.altitude(of: location)
            ))
            // Nachgelieferte alte Punkte sagen nichts über den jetzigen Zustand.
            if time > (latest?.timestamp ?? .distantPast) {
                latest = location
                updateMode(with: location)
            }
        }
        publishLastFix()
        if buffer.count >= Tuning.bufferSize { flush() }
    }

    private func tick() {
        guard running else { return }
        let now = Date()
        // Wer still sitzt, bekommt wegen des distanceFilter keine Punkte mehr. Die
        // Ruhe-Erkennung hängt deshalb an der Uhr und nicht am nächsten Punkt.
        // War die App angehalten, erst nachgelieferte Punkte abwarten: sie kann längst
        // woanders sein.
        let wasSuspended = now.timeIntervalSince(lastTick) > 3 * Tuning.tick
        lastTick = now
        if wasSuspended {
            anchorSince = max(anchorSince, now.addingTimeInterval(-Tuning.restDelay / 2))
        } else if !resting, now.timeIntervalSince(anchorSince) >= Tuning.restDelay {
            startResting(at: now)
        } else if resting, now.timeIntervalSince(lastRestMark) >= Tuning.restDelay {
            markRest(at: now)
        }
        flush()
        announce()
    }

    /// Hängt den Puffer an den TrackStore an. Schlägt das fehl (iPhone seit dem
    /// Neustart noch gesperrt), bleiben die Punkte für den nächsten Versuch.
    private func flush() {
        saveBuffer()
        announce()
    }

    /// Speichert ohne die Karte zu benachrichtigen (für Aufrufer, die gleich lesen).
    func saveBuffer() {
        guard !buffer.isEmpty else { return }
        guard store.append(buffer) else {
            if buffer.count > Tuning.bufferLimit {
                buffer.removeFirst(buffer.count - Tuning.bufferLimit)
            }
            return
        }
        buffer = []
        hasNews = true
        if !backupExcluded {
            backupExcluded = Self.excludeFromBackup(tracksURL)
        }
    }

    private func announce(force: Bool = false) {
        guard appActive, hasNews else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastRevisionAt) >= Tuning.revisionInterval else { return }
        lastRevisionAt = now
        hasNews = false
        revision += 1
    }

    private func publishLastFix() {
        guard appActive, let time = latest?.timestamp,
              time.timeIntervalSince(lastFixAt ?? .distantPast) >= 10 else { return }
        lastFixAt = time
    }

    /// Wege sollen das iPhone nicht verlassen, auch nicht über ein iCloud-Backup.
    @discardableResult
    private static func excludeFromBackup(_ url: URL) -> Bool {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        return (try? url.setResourceValues(values)) != nil
    }

    // MARK: - Bewegung und Ruhe

    private func updateMode(with fix: CLLocation) {
        let usable = fix.horizontalAccuracy <= Tuning.anchorAccuracy
        // Auch ein ungenauer Punkt weit weg beendet die Ruhe, sonst bliebe sie hängen.
        if resting, let anchor, fix.distance(from: anchor) > Tuning.restRadius + fix.horizontalAccuracy {
            startMoving(at: fix.timestamp, from: usable ? fix : nil)
            return
        }
        guard usable else { return }
        guard let anchor else {
            // Der erste Punkt in Ruhe (z. B. Start in einem Gebäude) ist der Bezugspunkt.
            self.anchor = fix
            if !resting { anchorSince = max(fix.timestamp, startedAt) }
            return
        }
        let distance = fix.distance(from: anchor)
        if !resting, distance > max(Tuning.restRadius, fix.horizontalAccuracy) {
            self.anchor = fix
            anchorSince = max(fix.timestamp, startedAt)
            return
        }
        // Genaueren Bezugspunkt übernehmen, solange er zum alten passt.
        if fix.horizontalAccuracy < anchor.horizontalAccuracy, distance <= anchor.horizontalAccuracy {
            self.anchor = fix
        }
    }

    private func startMoving(at time: Date, from fix: CLLocation?) {
        resting = false
        anchor = fix
        anchorSince = max(time, startedAt)
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = Tuning.movingFilter
    }

    private func startResting(at time: Date) {
        resting = true
        markRest(at: time)
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = Tuning.restingFilter
    }

    /// In Ruhe kommen oft stundenlang keine Punkte. Ein Lebenszeichen alle paar Minuten
    /// unterscheidet den Aufenthalt von einer Aufzeichnungslücke.
    private func markRest(at time: Date) {
        lastRestMark = time
        // Nur mit Bezugspunkt, der Ort wird nie geraten.
        guard let anchor else { return }
        buffer.append(TrackPoint(
            t: time,
            lat: anchor.coordinate.latitude,
            lon: anchor.coordinate.longitude,
            // Darüber verwirft die Auswertung den Punkt, und der Abend zu Hause fehlte.
            accuracy: min(anchor.horizontalAccuracy, 65),
            speed: 0,
            altitude: Self.altitude(of: anchor)
        ))
    }

    /// nil, wenn iOS keine oder nur eine grobe Höhe kennt.
    private static func altitude(of location: CLLocation) -> Double? {
        guard location.verticalAccuracy > 0,
              location.verticalAccuracy <= Tuning.worstVerticalAccuracy,
              location.altitude.isFinite else { return nil }
        return location.altitude
    }

    // MARK: - App-Zustand

    @objc private func didBecomeActive() {
        appActive = true
        refresh()
        renewSessionsIfNeeded()
        saveBuffer()
        publishLastFix()
        contentChanged()
    }

    @objc private func willResignActive() {
        appActive = false
    }

    @objc private func saveNow() {
        saveBuffer()
    }
}

// MARK: - CLLocationManagerDelegate

// Der Manager entsteht auf dem Main Thread, also kommen auch die Aufrufe dort an.
extension LocationTracker: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { receive(locations) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { refresh() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Vorübergehend kein Signal: iOS versucht es selbst weiter. Entzogener Zugriff
        // kommt über locationManagerDidChangeAuthorization.
    }
}
