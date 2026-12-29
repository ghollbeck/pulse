import Foundation
import PulseCore

/// Google-Maps-Zeitachse. Alle Orte und Zeiten sind erfunden (mitten im Atlantik).
func runTimelineImportTests() {
    section("Zeitachse: Lesen")
    let key = "2026-03-10", next = "2026-03-11"
    let start = DayKey.date(from: key)!
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func at(_ minutes: Double) -> String { iso.string(from: start.addingTimeInterval(minutes * 60)) }
    func geo(_ north: Double, _ east: Double = 0) -> String {
        String(format: "geo:%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), 10 + north / 111_195, -30 + east / 109_505)
    }
    func visit(_ from: Double, _ to: Double, _ north: Double, level: String = "0") -> [String: Any] {
        ["startTime": at(from), "endTime": at(to), "visit": ["hierarchyLevel": level, "probability": "0.9", "topCandidate": ["placeLocation": geo(north)]]]
    }
    func activity(_ from: Double, _ to: Double, _ a: Double, _ b: Double, _ type: String) -> [String: Any] {
        ["startTime": at(from), "endTime": at(to), "activity": ["start": geo(a), "end": geo(b), "topCandidate": ["type": type]]]
    }
    func path(_ from: Double, _ points: [(Double, String)]) -> [String: Any] {
        ["startTime": at(from), "endTime": at(from + 120), "timelinePath": points.map { ["point": $0.1, "durationMinutesOffsetFromStartTime": "\(Int($0.0))"] }]
    }
    let entries: [[String: Any]] = [
        visit(0, 480, 0),
        visit(60, 120, 30, level: "1"),
        activity(480, 500, 0, 1600, "walking"),
        path(480, [(5, geo(400)), (10, geo(800, 9000)), (15, geo(1200))]), // Ausreißer in der Mitte
        activity(500, 520, 1600, 5600, "in tram"), // im Schnitt 3,3 m/s, trotzdem kein Fußweg
        // Als Aufenthalt gemeldet, tatsächlich 20 km Fahrt und dann da.
        visit(520, 700, 25_600),
        path(520, [(1, geo(5600)), (6, geo(12_600)), (12, geo(20_600)), (16, geo(25_600))]),
        activity(700, 710, 25_600, 25_600, "walking"),
        visit(710, 1440 + 600, 25_600),
        ["startTime": "quatsch", "endTime": at(3), "visit": ["hierarchyLevel": "0"]],
        ["memory": ["x": 1]],
    ]
    let data = try! JSONSerialization.data(withJSONObject: entries)
    guard let file = try? TimelineFile(data: data) else { return check(false, "Datei lesbar") }
    check(file.segments.map(\.kind) == [.stay, .onFoot, .transport, .transport, .stay, .onFoot, .stay], "Abschnitte in Reihenfolge, Orte im Ort und Kaputtes übersprungen")
    check(file.segments[1].nodes.count == 4, "Fehlortung im Fußweg fällt weg")
    check(file.segments[3].nodes.count == 4 && file.segments[4].start == file.segments[3].end, "Fahrt im gemeldeten Aufenthalt wird erkannt")
    let wrong = try! JSONSerialization.data(withJSONObject: [
        activity(0, 20, 900_000, 9000, "in passenger vehicle"), path(0, [(1, geo(0)), (10, geo(5000)), (15, geo(8000))]),
    ])
    check((try? TimelineFile(data: wrong))?.segments.first?.nodes.map(\.t) == [1, 10, 15, 20].map { start.addingTimeInterval($0 * 60) }, "Falscher Startort 900 km entfernt fällt weg")
    check((try? TimelineFile(data: Data("{\"semanticSegments\":[]}".utf8))) == nil, "Fremdes Format abgelehnt")
    check((try? TimelineFile(data: Data("[]".utf8))) == nil, "Leere Datei abgelehnt")

    section("Zeitachse: Tage")
    check(Set(file.days(before: "2026-03-12").keys) == [key, next], "Zwei Tage")
    let days = file.days(before: next)
    let midnight = DayKey.date(from: next)!
    check(Array(days.keys) == [key] && days[key]!.allSatisfy { $0.end <= midnight }, "Stichtag selbst bleibt draußen, um Mitternacht getrennt")
    check(file.days(before: key).isEmpty, "Nichts vor dem ersten Tag")

    section("Zeitachse: Auswertung")
    let pulse = (0..<1440).map { HRSample(t: start.addingTimeInterval(Double($0) * 60), bpm: 90) }
    let day = TrackAnalyzer.analyze(dayKey: key, points: [], heartRate: pulse, imported: days[key]!)
    check(day.runs.count == 4 && day.stays.count == 3, "Wege und Aufenthalte")
    check(abs(day.distance - 1600) < 60, "Gehstrecke ohne Fahrten und Ausreißer")
    check(day.runs.allSatisfy { $0.samples.allSatisfy { $0.bpm == 90 && $0.speed.isFinite } }, "Puls auf dem ganzen Weg")
    check(zip(day.runs, day.runs.dropFirst()).allSatisfy { $0.id <= $1.id }, "Chronologisch")
    check(TrackAnalyzer.nearest(in: [day], to: start.addingTimeInterval(490 * 60)) != nil, "Ort zu jeder Zeit bekannt")

    section("Zeitachse: Speicher")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-timeline-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = TrackStore(directory: folder)
    // Eigene Aufzeichnung am Abend desselben Tages und am Folgetag.
    let own = (0..<60).map { TrackPoint(t: start.addingTimeInterval(1200 * 60 + Double($0) * 10), lat: 10.5 + Double($0) * 1e-4, lon: -30, accuracy: 5, speed: 1.1) }
    let later = TrackPoint(t: midnight.addingTimeInterval(36_000), lat: 10.5, lon: -30, accuracy: 5)
    store.append(own + [later])
    let plain = store.fingerprint(for: key), plainTrack = store.trackFingerprint(for: key), other = store.fingerprint(for: next)
    let bytes = try? Data(contentsOf: folder.appendingPathComponent("Tracks/\(key).track"))
    check(store.saveImport(days) && store.saveImport(days), "Speichern, auch zweimal")
    check(store.imported(for: key) == days[key]!, "Roundtrip")
    check(store.points(for: key) == own && bytes == (try? Data(contentsOf: folder.appendingPathComponent("Tracks/\(key).track"))), "Eigene Aufzeichnung unverändert")
    check(store.fingerprint(for: key) != plain && store.trackFingerprint(for: key) != plainTrack && store.fingerprint(for: next) == other, "Nur der importierte Tag gilt als geändert")
    check(TrackStore(directory: folder).importedDayKeys == [key] && store.firstRecordedDay == key, "Nach Neustart noch da")
    let mixed = TrackAnalyzer.analyze(dayKey: key, points: store.points(for: key), heartRate: [], imported: store.imported(for: key))
    check(mixed.stays.allSatisfy { $0.end <= own[0].t || $0.start >= own[59].t || $0.lat > 10.4 }, "Eigene Aufzeichnung hat Vorrang")
    let rows = ExportExtras.routes(store).count
    check(rows == 2, "Backup kennt beide Tage")
    store.removeImport()
    check(store.importedDayKeys.isEmpty && store.points(for: key) == own && store.fingerprint(for: key) == plain, "Entfernen lässt eigene Wege stehen")
    let only = TrackStore(directory: folder.appendingPathComponent("b"))
    only.saveImport(days)
    only.savePulse(pulse, for: key)
    check(only.dayKeys == [key] && only.hasPulse(for: key), "Tag nur aus dem Import")
    only.removeImport()
    check(only.dayKeys.isEmpty && !only.hasPulse(for: key), "Entfernen räumt auch die Pulskopie weg")
}
