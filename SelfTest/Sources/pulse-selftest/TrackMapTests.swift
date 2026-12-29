import Foundation
import PulseCore

/// Karte: Höhe im Speicherformat, Messgrößen, Zeiträume, Farbstufen und ein
/// ganzes Jahr an Wegen. Alle Koordinaten sind erfunden (mitten im Atlantik).
func runTrackMapTests() {
    testTrackAltitudeStorage()
    testTrackPulseRetention()
    testTrackTerrain()
    testTrackPeriods()
    testTrackMetricValues()
    testTrackBands()
    testTrackGeometry()
    testTrackFrequency()
    testTrackYear()
    testTrackDemo()
}

private let key = "2026-03-10"
private let dayStart = DayKey.date(from: key)!

/// Punkt in Metern nördlich/östlich eines Ursprungs im Atlantik.
private func sample(
    _ seconds: Double, north: Double = 0, east: Double = 0, speed: Double = 1.4, bpm: Double? = nil,
    altitude: Double? = nil, slope: Double? = nil, start: Date = dayStart
) -> TrackSample {
    TrackSample(
        t: start.addingTimeInterval(seconds), lat: 10 + north / 111_195,
        lon: -30 + east / (111_195 * cos(10 * Double.pi / 180)),
        speed: speed, bpm: bpm, altitude: altitude, slope: slope
    )
}

private func day(_ samples: [TrackSample], _ kind: TrackRun.Kind = .onFoot, key: String = key) -> TrackDay {
    TrackDay(dayKey: key, runs: [TrackRun(kind: kind, samples: samples)], stays: [], distance: 0, movingTime: 0)
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("pulse-mapmetrics-\(UUID().uuidString)")
}

private func length(_ line: [TrackGeometry.Coordinate]) -> Double {
    zip(line, line.dropFirst()).reduce(0) { $0 + TrackAnalyzer.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
}

// MARK: - Speicher

private func testTrackAltitudeStorage() {
    section("Karte: Höhe im Speicher")
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("Tracks/\(key).track")
    try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)

    // Genau so schrieb die App vor der Höhenkarte.
    let t = Int(dayStart.timeIntervalSince1970)
    let old = "\(t + 60),10.000001,-30.5,6,1.25\n\(t + 70),10.0001,-30.5001,8,\n"
    try! Data(old.utf8).write(to: file)
    let store = TrackStore(directory: directory)
    let points = store.points(for: key)
    check(points.count == 2 && points.allSatisfy { $0.altitude == nil }, "Alte Datei lädt vollständig, ohne Höhe")
    check(points.first?.speed == 1.25 && points.last?.speed == nil && points.first?.lat == 10.000001, "Alte Werte unverändert")

    let high = TrackPoint(t: dayStart.addingTimeInterval(80), lat: 10, lon: -30.5, accuracy: 5, speed: 1, altitude: 412.3)
    let low = TrackPoint(t: dayStart.addingTimeInterval(90), lat: 10, lon: -30.5, accuracy: 5, altitude: -3.5)
    let none = TrackPoint(t: dayStart.addingTimeInterval(100), lat: 10, lon: -30.5, accuracy: 5, speed: 0.5)
    check(store.append([high, low, none]), "Neue Punkte an alte Datei anhängen")
    check(Array(store.points(for: key).suffix(3)) == [high, low, none], "Höhe übersteht Roundtrip, auch unter null und ohne Tempo")
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    check(text.hasPrefix(old), "Alte Zeilen bleiben Byte für Byte erhalten")
    check(text.split(separator: "\n").last?.filter { $0 == "," }.count == 4, "Ohne Höhe wird weiter das alte Format geschrieben")
}

private func testTrackPulseRetention() {
    section("Karte: Puls nach 28 Tagen")
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let oldKey = DayKey.addDays(DayKey.today(), -200)
    let start = DayKey.date(from: oldKey)!
    let tracks = TrackStore(directory: directory)
    let points = (0..<200).map { index in
        TrackPoint(t: start.addingTimeInterval(36_000 + Double(index) * 5), lat: 10 + Double(index) * 7 / 111_195, lon: -30, accuracy: 5, speed: 1.4)
    }
    tracks.append(points)

    let metrics = MetricsStore(directory: directory)
    var record = DayRecord(date: oldKey)
    record.restingHR = 55
    record.hrSamples = (0..<30).map { HRSample(t: start.addingTimeInterval(35_800 + Double($0) * 60), bpm: 100) }
    metrics.upsert(record)
    // Reihenfolge wie in AppModel: erst die Kopie, dann save().
    tracks.savePulse(metrics.days[oldKey]!.hrSamples, for: oldKey)
    metrics.save()
    let reloaded = MetricsStore(directory: directory).days[oldKey]
    check(reloaded?.hrSamples.isEmpty == true && reloaded?.restingHR == 55, "MetricsStore verwirft den Minutenpuls, der Ruhepuls bleibt")
    let pulse = TrackStore(directory: directory).pulse(for: oldKey)
    check(pulse.count == 30 && tracks.hasPulse(for: oldKey), "Pulskopie des Wegs bleibt")
    let analyzed = TrackAnalyzer.analyze(dayKey: oldKey, points: points, heartRate: pulse, detail: .coarse)
    check(!analyzed.runs.isEmpty && analyzed.runs.allSatisfy { $0.samples.allSatisfy { $0.bpm == 100 } }, "Jahresansicht hat Puls für einen 200 Tage alten Weg")
    let before = tracks.fingerprint(for: oldKey)
    check(before == tracks.fingerprint(for: oldKey), "Fingerabdruck stabil")
    tracks.append([TrackPoint(t: start.addingTimeInterval(40_000), lat: 10, lon: -30, accuracy: 5)])
    check(before != tracks.fingerprint(for: oldKey), "Fingerabdruck ändert sich mit neuen Punkten")
}

// MARK: - Gelände

private func testTrackTerrain() {
    section("Karte: Höhe und Steigung")
    func climb(_ altitude: (Double) -> Double?) -> TrackDay {
        let points = (0..<300).map { index -> TrackPoint in
            let way = Double(index) * 7
            let jitter = index % 2 == 0 ? 1.5 : -1.5
            return TrackPoint(
                t: dayStart.addingTimeInterval(Double(index) * 5), lat: 10 + way / 111_195, lon: -30,
                accuracy: 5, speed: 1.4, altitude: altitude(way).map { $0 + jitter }
            )
        }
        return TrackAnalyzer.analyze(dayKey: key, points: points, heartRate: [])
    }
    let up = climb { 100 + $0 * 0.05 }.runs.flatMap(\.samples)
    let inner = up.dropFirst(15).dropLast(15)
    check(!inner.isEmpty && inner.allSatisfy { abs(($0.slope ?? 99) - 5) < 1.2 }, "5 % Steigung trotz Rauschen erkannt")
    check(up.allSatisfy { $0.altitude != nil }, "Höhe an jedem Punkt")
    let down = climb { 300 - $0 * 0.1 }.runs.flatMap(\.samples)
    check(down.dropFirst(15).dropLast(15).allSatisfy { abs(($0.slope ?? 99) + 10) < 1.2 }, "10 % Gefälle ist negativ")
    let unknown = climb { _ in nil }
    check(unknown.runs.flatMap(\.samples).allSatisfy { $0.altitude == nil && $0.slope == nil }, "Ohne Aufzeichnung wird keine Höhe erfunden")
    check(TrackScale(days: [unknown], metric: .elevation) == nil && TrackScale(days: [unknown], metric: .slope) == nil, "Dann gibt es auch keine Skala")
}

// MARK: - Zeiträume

private func testTrackPeriods() {
    section("Karte: Zeiträume")
    check(TrackPeriod.day.range(containing: key) == key...key, "Tag")
    check(TrackPeriod.week.range(containing: "2026-03-15") == "2026-03-09"..."2026-03-15", "Sonntag gehört zur Woche ab Montag")
    check(TrackPeriod.week.range(containing: "2026-12-31") == "2026-12-28"..."2027-01-03", "Woche über den Jahreswechsel")
    check(TrackPeriod.month.range(containing: "2028-02-10") == "2028-02-01"..."2028-02-29", "Schaltmonat")
    check(TrackPeriod.year.range(containing: key) == "2026-01-01"..."2026-12-31", "Jahr")
    check(TrackPeriod.month.shifted("2026-03-31", by: -1) == "2026-02-28", "Ein Monat zurück bleibt im Februar")
    check(TrackPeriod.week.shifted(key, by: 1) == "2026-03-17" && TrackPeriod.year.shifted(key, by: -1) == "2025-03-10", "Woche und Jahr verschieben")
    check(TrackMetric.available(in: .day).allSatisfy { !$0.needsSeveralDays }, "Tageswerte und Häufigkeit nur im Überblick")
    check(TrackMetric.available(in: .year) == TrackMetric.allCases, "Im Jahr gibt es alle Größen")
    check(TrackMetric(rawValue: "pulse") == .pulse && TrackMetric(rawValue: "pace") == .pace, "Bisher gespeicherte Auswahl bleibt gültig")
}

// MARK: - Messgrößen

private func testTrackMetricValues() {
    section("Karte: Messgrößen")
    let context = TrackContext(maxHR: 190, restingHR: [key: 50], recovery: [key: 72], sleep: [key: 88])
    let day = context.day(key)
    let walk = sample(9 * 3600, speed: 1.5, bpm: 95, altitude: 210, slope: -4)
    check(day.value(walk, onFoot: true, .pulse) == 95 && day.value(walk, onFoot: true, .pace) == 1.5, "Puls und Tempo")
    check(abs((day.value(walk, onFoot: true, .zone) ?? 0) - 45.0 / 140 * 100) < 1e-9, "Zone als Anteil der Pulsreserve")
    check(day.value(walk, onFoot: true, .effort) == 50, "Aufwand: 45 Schläge/min über Ruhe bei 90 m/min = 50 je 100 m")
    check(day.value(walk, onFoot: true, .speed) == 5.4 && day.value(walk, onFoot: true, .time) == 9, "km/h und Uhrzeit")
    check(day.value(walk, onFoot: true, .elevation) == 210 && day.value(walk, onFoot: true, .slope) == -4, "Höhe und Steigung")
    check(day.value(walk, onFoot: true, .recovery) == 72 && day.value(walk, onFoot: true, .sleep) == 88, "Tageswerte")
    check(day.value(walk, onFoot: false, .pace) == nil && day.value(walk, onFoot: false, .effort) == nil && day.value(walk, onFoot: false, .speed) != nil, "Fahrten: Geschwindigkeit ja, Tempo und Aufwand nein")
    check(day.value(sample(0, speed: 0.2, bpm: 95), onFoot: true, .effort) == nil, "Kein Aufwand im Stehen")
    let vitals = context.withVitals().day(key)
    check(vitals.value(walk, onFoot: true, .readiness) == 71 && vitals.value(walk, onFoot: true, .sleepScore) == 83, "Trainingsbereitschaft und Sleep Score je Tag")
    let midnight = DayKey.date(from: key)!
    func at(_ minute: Double) -> TrackSample { TrackSample(t: midnight.addingTimeInterval(minute * 60), lat: 0, lon: 0, speed: 1, bpm: nil) }
    var gaps = TrackContext()
    gaps.stress[key] = TrackCurve([(t: at(0).t, value: 20), (t: at(60).t, value: 80), (t: at(300).t, value: 40), (t: at(301).t, value: .nan)])
    let stress = gaps.day(key)
    check(stress.value(at(30), onFoot: true, .stress) == 50, "Ein Spaziergang wird zwischen davor und danach überbrückt")
    check(stress.value(at(180), onFoot: true, .stress) == nil && stress.value(at(70), onFoot: true, .stress) == 80, "Lange Lücke bleibt leer")
    check(stress.value(at(310), onFoot: true, .stress) == 40 && stress.value(at(400), onFoot: true, .stress) == nil, "Nach der letzten Messung nur kurz weiter")
    check(TrackContext().day(key).value(walk, onFoot: true, .bodyBattery) == nil, "Ohne Kurve kein Wert")
    check(context.day("2026-03-11").value(walk, onFoot: true, .recovery) == nil, "Tag ohne Erholung bleibt leer")
}

private extension TrackContext {
    /// Stress und Body Battery alle 5 Minuten über den ganzen Tag.
    func withVitals() -> TrackContext {
        var copy = self
        let start = DayKey.date(from: key)!
        let wave = (0..<288).map { (t: start.addingTimeInterval(Double($0) * 300), value: 50 + 45 * sin(Double($0) / 9)) }
        copy.stress[key] = TrackCurve(wave)
        copy.bodyBattery[key] = TrackCurve(wave)
        copy.readiness[key] = 71
        copy.sleepScore[key] = 83
        return copy
    }
}

private func testTrackBands() {
    section("Karte: Farbstufen")
    var problems: [String] = []
    let samples = (0..<600).map { index -> TrackSample in
        let x = Double(index)
        return sample(8 * 3600 + x * 40, north: x * 10, speed: 1 + x / 250, bpm: 70 + x / 6, altitude: 200 + x / 3, slope: sin(x / 40) * 12)
    }
    let days = [day(samples)]
    let context = TrackContext(maxHR: 190, restingHR: [key: 50], recovery: [key: 72], sleep: [key: 88], grid: TrackGrid(days: days))
        .withVitals()
    for metric in TrackMetric.allCases {
        guard let scale = TrackScale(days: days, metric: metric, context: context) else {
            problems.append("\(metric): keine Skala")
            continue
        }
        if zip(scale.edges, scale.edges.dropFirst()).contains(where: { $0 >= $1 }) { problems.append("\(metric): Grenzen nicht aufsteigend") }
        if scale.bandCount > 7 { problems.append("\(metric): \(scale.bandCount) Bänder") }
        if ![.recovery, .frequency].contains(metric), scale.bandCount < 4 { problems.append("\(metric): nur \(scale.bandCount) Bänder") }
        for (index, edge) in scale.edges.enumerated() where scale.band(edge) != index + 1 || scale.band(edge - 1e-6) != index {
            problems.append("\(metric): Grenze \(edge) im falschen Band")
        }
    }
    check(problems.isEmpty, "Alle \(TrackMetric.allCases.count) Größen haben saubere Bänder \(problems)")

    let pulse = TrackScale(days: days, metric: .pulse)!
    check(pulse.edges.allSatisfy { $0.truncatingRemainder(dividingBy: 5) == 0 }, "Runde Pulsgrenzen \(pulse.edges.map { Int($0) })")
    let pace = TrackScale(days: days, metric: .pace)!
    let paces = pace.edges.compactMap(TrackFormat.pace)
    check(paces.allSatisfy { $0.hasSuffix(":00") || $0.hasSuffix(":15") || $0.hasSuffix(":30") || $0.hasSuffix(":45") }, "Runde Tempogrenzen \(paces)")
    check(pulse.level(pulse.edges[0], .steps) == pulse.level(pulse.edges[1] - 0.01, .steps), "Innerhalb eines Bands eine Farbe")
    check(pulse.level(pulse.edges[0], .smooth) < pulse.level(pulse.edges[1] - 0.01, .smooth), "Im Verlauf nicht")
    let zone = TrackScale(days: days, metric: .zone, context: context)!
    check(zone.isStepped(.smooth) && zone.bandCount == 7, "Zonen sind immer Stufen: Ruhe und sechs Zonen")
    let recovery = TrackScale(days: days, metric: .recovery, context: context)!
    check([33, 34, 66, 67].map(recovery.band) == [0, 1, 1, 2], "Erholung: gleiche Ampel wie in der App")
}

// MARK: - Linien

private func testTrackGeometry() {
    section("Karte: Schnitte und Zoomstufen")
    // 2 km geradeaus, Puls steigt gleichmäßig von 80 auf 160.
    let ramp = [day((0...400).map { sample(Double($0) * 3, north: Double($0) * 5, bpm: 80 + Double($0) / 5) })]
    let scale = TrackScale(days: ramp, metric: .pulse)!
    func build(_ days: [TrackDay], _ style: TrackRouteStyle, _ metersPerPoint: Double, scale: TrackScale? = scale) -> TrackGeometry {
        TrackGeometry.build(days: days, metric: .pulse, scale: scale, context: TrackContext(), style: style, metersPerPoint: metersPerPoint)
    }
    func bands(_ geometry: TrackGeometry) -> [TrackGeometry.Group] {
        geometry.groups.filter { if case .level = $0.key.paint { return true } else { return false } }
    }
    func total(_ groups: [TrackGeometry.Group]) -> Double { groups.flatMap(\.lines).reduce(0) { $0 + length($1) } }

    let steps = build(ramp, .steps, 1)
    check(bands(steps).count == scale.bandCount, "Je Band eine Gruppe (\(scale.bandCount))")
    check(abs(total(bands(steps)) - 2000) < 5, "Bänder decken den Weg lückenlos ab")
    let cuts = bands(steps).dropFirst().compactMap { $0.lines.first?.first }.map { ($0.lat - 10) * 111_195 }.sorted()
    let expected = scale.edges.map { ($0 - 80) * 25 }
    check(cuts.count == expected.count && zip(cuts, expected).allSatisfy { abs($0 - $1) < 1 }, "Schnitt genau an der Bandgrenze")
    let blends = steps.groups.filter { if case .blend = $0.key.paint { return true } else { return false } }
    check(blends.count == scale.edges.count * 3, "Drei Zwischentöne je Schnitt")
    check(abs(total(blends) - Double(scale.edges.count) * 6) < 0.5, "Übergang nur sechs Bildschirmpunkte lang")
    let smooth = build(ramp, .smooth, 1)
    check(smooth.groups.count > 20 && smooth.groups.count <= 28 && abs(total(smooth.groups) - 2000) < 5, "Verlauf aus \(smooth.groups.count) feinen Tönen")

    // Puls zittert um eine Grenze: kein Konfetti.
    let edge = scale.edges[1]
    let nervous = [day((0...400).map { sample(Double($0) * 3, north: Double($0) * 5, bpm: edge + ($0 % 2 == 0 ? 2 : -2)) })]
    let calm = build(nervous, .steps, 5)
    check(bands(calm).flatMap(\.lines).count <= 12, "Zittern um die Grenze ergibt \(bands(calm).flatMap(\.lines).count) statt 400 Stücke")

    let curve = [day((0...2000).map { sample(Double($0) * 3, north: 800 * sin(Double($0) / 90), east: Double($0) * 3, bpm: 110 + 30 * sin(Double($0) / 200)) })]
    let counts = [0.5, 4, 32].map { build(curve, .steps, $0).pointCount }
    check(counts[0] > counts[1] && counts[1] > counts[2], "Weiter weg weniger Punkte \(counts)")

    var gap = (0...100).map { sample(Double($0) * 5, north: Double($0) * 7, bpm: 120) }
    for index in 40...60 { gap[index].bpm = nil }
    let partial = build([day(gap)], .steps, 1)
    let neutral = partial.groups.filter { $0.key.paint == .neutral }
    check(neutral.count == 1 && abs(total(neutral) - 22 * 7) < 1, "Ohne Messwert neutral, nur dort")
    check(build(ramp, .steps, 1, scale: nil).groups.allSatisfy { $0.key.paint == .neutral }, "Ohne Skala ist der ganze Weg neutral")
    let ride = build([day(ramp[0].runs[0].samples, .transport)], .steps, 1)
    check(!ride.groups.isEmpty && ride.groups.allSatisfy(\.key.isTransport), "Fahrten bleiben erkennbar")
    let still = build([day((0..<5).map { sample(Double($0), bpm: 90) })], .steps, 1)
    check(still.pointCount == 0, "Stillstand ergibt keine Linie und keinen Absturz")
}

private func testTrackFrequency() {
    section("Karte: Häufigkeit")
    // Zehn Tage derselbe Weg mit Versatz, an zwei Tagen ein Abstecher nach Osten.
    let days = (0..<10).map { index -> TrackDay in
        let dayKey = DayKey.addDays(key, index)
        let start = DayKey.date(from: dayKey)!
        var samples = (0...100).map { sample(Double($0) * 10, north: Double($0) * 12, east: Double(index % 3) * 3, start: start) }
        if index < 2 { samples += (1...50).map { sample(1000 + Double($0) * 10, north: 1200, east: Double($0) * 12, start: start) } }
        return day(samples, key: dayKey)
    }
    let context = TrackContext(grid: TrackGrid(days: days))
    func count(_ north: Double, _ east: Double) -> Double? {
        context.day(key).value(sample(0, north: north, east: east), onFoot: true, .frequency)
    }
    check(count(600, 2) == 10, "Täglicher Weg zählt zehn Tage")
    check(count(1200, 400) == 2, "Abstecher zählt zwei Tage")
    check(count(600, 900) == nil, "Nie betreten")
    let scale = TrackScale(days: days, metric: .frequency, context: context)
    check(scale?.high == 10 && scale.map { $0.position(1) } == 0 && scale.map { $0.position(10) } == 1, "Skala von einmal bis täglich")
}

// MARK: - Ein Jahr

private func testTrackYear() {
    section("Karte: Jahr")
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TrackStore(directory: directory)
    let keys = DayKey.keys(from: "2025-01-01", to: "2025-12-31")
    let perDay = 1000
    for (index, dayKey) in keys.enumerated() {
        let start = DayKey.date(from: dayKey)!
        let phase = Double(index % 7)
        store.append((0..<perDay).map { i in
            let t = Double(i) * 5
            return TrackPoint(
                t: start.addingTimeInterval(30_000 + t),
                lat: 10 + (1500 * sin(t / 800 + phase) + 3 * sin(t)) / 111_195,
                lon: -30 + 1500 * cos(t / 600) / 109_000,
                accuracy: 6, speed: 1.4 + 0.5 * sin(t / 90), altitude: 200 + 40 * sin(t / 500)
            )
        })
        store.savePulse((0..<90).map { HRSample(t: start.addingTimeInterval(29_900 + Double($0) * 60), bpm: 110 + 30 * sin(Double($0) / 6)) }, for: dayKey)
    }

    func seconds(_ work: () -> Void) -> Double {
        let start = Date()
        work()
        return Date().timeIntervalSince(start)
    }
    func ms(_ value: Double) -> String { "\(Int(value * 1000)) ms" }

    var days = [TrackDay?](repeating: nil, count: keys.count)
    let load = seconds {
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: keys.count) { index in
            let day = TrackAnalyzer.analyze(
                dayKey: keys[index], points: store.points(for: keys[index]),
                heartRate: store.pulse(for: keys[index]), detail: .coarse
            )
            lock.withLock { days[index] = day }
        }
    }
    let year = days.compactMap { $0 }
    let kept = year.reduce(0) { $0 + $1.runs.reduce(0) { $0 + $1.samples.count } }
    check(year.count == 365 && year.allSatisfy { !$0.runs.isEmpty }, "365 Tage ausgewertet")
    check(kept < keys.count * perDay / 2, "\(keys.count * perDay) Punkte auf \(kept) ausgedünnt")

    var context = TrackContext()
    let grid = seconds { context.grid = TrackGrid(days: year) }
    var scales: [TrackMetric: TrackScale] = [:]
    let scaling = seconds {
        for metric in TrackMetric.allCases { scales[metric] = TrackScale(days: year, metric: metric, context: context) }
    }
    var geometry = TrackGeometry(groups: [])
    var slowest = 0.0
    for metric in [TrackMetric.pulse, .frequency, .elevation] {
        for style in TrackRouteStyle.allCases {
            slowest = max(slowest, seconds {
                geometry = TrackGeometry.build(days: year, metric: metric, scale: scales[metric], context: context, style: style, metersPerPoint: 16)
            })
        }
    }
    check(geometry.groups.count < 80, "Ein Jahr passt in \(geometry.groups.count) Overlays mit \(geometry.pointCount) Punkten")
    check(load < 30, "Laden und Auswerten: \(ms(load))")
    check(grid < 6 && scaling < 12, "Häufigkeit \(ms(grid)), alle Skalen \(ms(scaling))")
    check(slowest < 10, "Linien einer Zoomstufe: höchstens \(ms(slowest))")
}

// MARK: - Demo

private func testTrackDemo() {
    section("Karte: Demo")
    let record = DemoData.generate(daysBack: 60, seed: 42)[DayKey.addDays(DayKey.today(), -50)]!
    let points = DemoTracks.points(for: record)
    let pulse = DemoTracks.pulse(for: record, points: points)
    let day = TrackAnalyzer.analyze(dayKey: record.date, points: points, heartRate: pulse, detail: .coarse)
    let samples = day.runs.flatMap(\.samples)
    let known = samples.filter { $0.bpm != nil && $0.altitude != nil && $0.slope != nil }.count
    check(record.hrSamples.isEmpty && !samples.isEmpty && known * 10 >= samples.count * 9, "Demo-Tag ohne Minutenpuls hat trotzdem Puls, Höhe und Steigung (\(known)/\(samples.count))")
    check(samples.allSatisfy { ($0.bpm ?? 100) > 45 && ($0.bpm ?? 100) < 200 && abs($0.slope ?? 0) < 20 }, "Demo-Werte plausibel")
}
