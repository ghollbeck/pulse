import Foundation

/// Macht aus rohen GPS-Punkten eines Tages Wegstücke und Aufenthalte.
public enum TrackAnalyzer {
    // Bereinigung
    private static let maxAccuracy = 65.0
    private static let jumpDistance = 60.0
    private static let jumpSpeed = 8.0
    // Aufenthalte
    private static let stayRadius = 60.0
    private static let stayMinDuration: TimeInterval = 8 * 60
    /// Am Rand der Aufzeichnung fehlt der Rest des Aufenthalts, daher reicht weniger.
    private static let edgeStayMinDuration: TimeInterval = 2 * 60
    /// So weit darf der erste Punkt nach einer stillen Phase entfernt sein: Das
    /// iPhone meldet sich oft erst ein Stück nach dem Aufbruch wieder.
    private static let wakeDistance = 150.0
    private static let wakeSpeed = 1.2
    private static let maxExcursion = 250.0
    // Lücken
    private static let maxGap: TimeInterval = 3 * 60
    private static let maxGapDistance = 300.0
    // Tempo
    private static let smoothingHalfWindow: TimeInterval = 12.5
    private static let movingSpeed = TrackFormat.minimumSpeed
    /// Rad mit 4–7 m/s ist von Laufen am GPS kaum zu unterscheiden und bleibt
    /// deshalb zu Fuß.
    private static let transportSpeed = 7.0
    /// Hält zu Fuß niemand 25 Sekunden lang.
    private static let certainTransportSpeed = 9.5

    // Höhe
    private static let altitudeHalfWindow: TimeInterval = 20
    /// Steigung über so viele Meter vor und nach dem Punkt.
    private static let slopeHalfDistance = 40.0
    private static let slopeMinDistance = 40.0
    private static let steepest = 45.0

    /// Wie viel beim Ausdünnen erhalten bleibt.
    public enum Detail: String, Sendable {
        case fine
        /// Für Monat und Jahr: viele Tage übereinander, aber deutlich weniger Punkte.
        case coarse
    }

    // MARK: - Auswertung

    public static func analyze(
        dayKey: String, points: [TrackPoint], heartRate: [HRSample], imported: [ImportedSegment] = [],
        detail: Detail = .fine
    ) -> TrackDay {
        let points = cleaned(points)
        let pulse = PulseCurve(heartRate)
        let visits = findVisits(points)

        var runs: [TrackRun] = []
        var distance = 0.0
        var movingTime = 0.0
        for path in paths(points, visits: visits) {
            let speeds = smoothedSpeeds(path)
            let altitudes = smoothedAltitudes(path)
            let slopes = slopes(path, altitudes)
            let samples = path.indices.map { index in
                let node = path[index]
                return TrackSample(
                    t: node.t, lat: node.lat, lon: node.lon, speed: speeds[index], bpm: pulse.value(at: node.t),
                    altitude: altitudes[index], slope: slopes[index]
                )
            }
            for run in split(samples) {
                if run.kind == .onFoot {
                    let moved = movement(run.samples)
                    distance += moved.distance
                    movingTime += moved.time
                }
                runs.append(TrackRun(kind: run.kind, samples: simplified(run.samples, detail)))
            }
        }
        var stays = visits.map {
            TrackStay(lat: $0.lat, lon: $0.lon, start: $0.start, end: $0.end, bpm: pulse.mean(from: $0.start, to: $0.end))
        }
        if !imported.isEmpty {
            for segment in outside(points, imported) {
                guard segment.kind != .stay else {
                    let place = segment.nodes[0]
                    stays.append(TrackStay(
                        lat: place.lat, lon: place.lon, start: segment.start, end: segment.end,
                        bpm: pulse.mean(from: segment.start, to: segment.end)
                    ))
                    continue
                }
                let samples = samples(of: segment) { pulse.value(at: $0) }
                if segment.kind == .onFoot {
                    let moved = movement(samples)
                    distance += moved.distance
                    movingTime += moved.time
                }
                runs.append(TrackRun(kind: segment.kind == .onFoot ? .onFoot : .transport, samples: simplified(samples, detail)))
            }
            runs.sort { $0.id < $1.id }
            stays.sort { $0.start < $1.start }
        }
        return TrackDay(dayKey: dayKey, runs: runs, stays: stays, distance: distance, movingTime: movingTime)
    }

    /// Entfernung in Metern (Haversine).
    public static func distance(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let rad = Double.pi / 180
        let sinLat = sin((bLat - aLat) * rad / 2)
        let sinLon = sin((bLon - aLon) * rad / 2)
        let h = sinLat * sinLat + cos(aLat * rad) * cos(bLat * rad) * sinLon * sinLon
        return 2 * 6_371_000 * asin(min(1, sqrt(h)))
    }

    /// Wo war ich zu diesem Zeitpunkt? Aufenthalte zählen mit Ort und mittlerem
    /// Puls; nil in Aufzeichnungslücken über 5 Minuten.
    public static func nearest(in days: [TrackDay], to time: Date) -> TrackSample? {
        let limit: TimeInterval = 5 * 60
        var before: TrackSample?
        var after: TrackSample?

        func offer(_ sample: TrackSample) {
            if sample.t <= time {
                if before == nil || sample.t > before!.t { before = sample }
            } else if after == nil || sample.t < after!.t {
                after = sample
            }
        }

        for day in days {
            for stay in day.stays {
                func at(_ t: Date) -> TrackSample {
                    TrackSample(t: t, lat: stay.lat, lon: stay.lon, speed: 0, bpm: stay.bpm)
                }
                if stay.start <= time, time <= stay.end { return at(time) }
                offer(at(time < stay.start ? stay.start : stay.end))
            }
            for run in day.runs {
                guard let first = run.samples.first, let last = run.samples.last else { continue }
                if time <= first.t {
                    offer(first)
                } else if time >= last.t {
                    offer(last)
                } else {
                    var low = 0
                    var high = run.samples.count - 1
                    while high - low > 1 {
                        let middle = (low + high) / 2
                        if run.samples[middle].t <= time { low = middle } else { high = middle }
                    }
                    offer(run.samples[low])
                    offer(run.samples[high])
                }
            }
        }

        switch (before, after) {
        case let (b?, a?):
            guard a.t.timeIntervalSince(b.t) <= limit else { return b.t == time ? b : nil }
            return time.timeIntervalSince(b.t) <= a.t.timeIntervalSince(time) ? b : a
        case let (sample?, nil), let (nil, sample?):
            return abs(sample.t.timeIntervalSince(time)) <= limit ? sample : nil
        default:
            return nil
        }
    }

    // MARK: - Bereinigung

    /// Schnelle Näherung für kurze Strecken; die Tagesanalyse ruft das sehr oft auf.
    private static func meters(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        var dLon = abs(bLon - aLon)
        if dLon > 180 { dLon = 360 - dLon }
        let x = dLon * cos((aLat + bLat) / 2 * .pi / 180)
        let y = bLat - aLat
        return sqrt(x * x + y * y) * 111_194.9266
    }

    private static func meters(_ a: TrackPoint, _ b: TrackPoint) -> Double {
        meters(a.lat, a.lon, b.lat, b.lon)
    }

    private static func speed(_ a: TrackPoint, _ b: TrackPoint) -> Double {
        meters(a, b) / max(0.5, abs(b.t.timeIntervalSince(a.t)))
    }

    private static func cleaned(_ raw: [TrackPoint]) -> [TrackPoint] {
        var usable = raw.filter { $0.accuracy >= 0 && $0.accuracy <= maxAccuracy && $0.lat.isFinite && $0.lon.isFinite }
        usable.sort { ($0.t, $0.accuracy) < ($1.t, $1.accuracy) }
        var points: [TrackPoint] = []
        points.reserveCapacity(usable.count)
        for var point in usable where points.last?.t != point.t {
            if let speed = point.speed, !(speed >= 0 && speed.isFinite) { point.speed = nil }
            points.append(point)
        }
        return withoutJumps(points)
    }

    /// Verwirft Ausreißer, die weg- und gleich wieder zurückspringen. Echte
    /// schnelle Fahrt kommt nicht zurück, oder das GPS hat das Tempo auch gemessen.
    private static func withoutJumps(_ points: [TrackPoint]) -> [TrackPoint] {
        guard points.count > 2 else { return points }
        var result: [TrackPoint] = []
        result.reserveCapacity(points.count)

        func isGap(_ a: Int, _ b: Int) -> Bool {
            points[b].t.timeIntervalSince(points[a].t) > maxGap
        }
        func isMeasured(_ index: Int, _ speed: Double) -> Bool {
            (points[index].speed ?? 0) >= speed / 2
        }
        // Erster/letzter Punkt eines Abschnitts: gern eine veraltete Position.
        func isLooseEnd(_ index: Int, _ next: Int, _ afterNext: Int) -> Bool {
            guard points.indices.contains(next), points.indices.contains(afterNext) else { return false }
            let jump = speed(points[index], points[next])
            return jump > jumpSpeed && meters(points[index], points[next]) > jumpDistance
                && speed(points[next], points[afterNext]) < 3 && !isMeasured(index, jump) && !isMeasured(next, jump)
        }

        var index = 0
        while index < points.count {
            let startsPart = index == 0 || isGap(index - 1, index)
            let endsPart = index == points.count - 1 || isGap(index, index + 1)
            if startsPart != endsPart,
               startsPart ? isLooseEnd(index, index + 1, index + 2) : isLooseEnd(index, index - 1, index - 2) {
                index += 1
                continue
            }
            if let last = result.last, let back = returnIndex(points, from: last, jumpAt: index) {
                index = back
                continue
            }
            result.append(points[index])
            index += 1
        }
        return result
    }

    /// Index des ersten Punkts, der nach einem Sprung wieder bei `last` liegt.
    private static func returnIndex(_ points: [TrackPoint], from last: TrackPoint, jumpAt index: Int) -> Int? {
        let away = meters(last, points[index])
        let jump = speed(last, points[index])
        guard away > jumpDistance, jump > jumpSpeed, (points[index].speed ?? 0) < jump / 2 else { return nil }
        for next in (index + 1)..<max(index + 1, min(points.count, index + 6)) {
            if points[next].t.timeIntervalSince(last.t) > 120 { return nil }
            if meters(last, points[next]) < away * 0.4 {
                let back = speed(points[next - 1], points[next])
                return back > jumpSpeed && (points[next - 1].speed ?? 0) < back / 2 ? next : nil
            }
        }
        return nil
    }

    // MARK: - Aufenthalte

    private struct Visit {
        var first: Int // Indizes der zugehörigen Punkte
        var last: Int
        var start: Date
        var end: Date
        var lat: Double
        var lon: Double

        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    private static func findVisits(_ points: [TrackPoint]) -> [Visit] {
        var visits: [Visit] = []
        var index = 0
        while index < points.count {
            if let found = visit(in: points, from: index) {
                let visit = widened(found, points, from: visits.last.map { $0.last + 1 } ?? 0)
                if let last = visits.last, let joined = join(last, visit, points) {
                    visits[visits.count - 1] = joined
                } else {
                    visits.append(visit)
                }
                index = visit.last + 1
            } else {
                index += 1
            }
        }
        return visits
    }

    private static func visit(in points: [TrackPoint], from first: Int) -> Visit? {
        // Mittelpunkt nach Verweildauer gewichtet: In Ruhe kommen wenige Punkte,
        // beim Ankommen viele.
        var weight = 1.0
        var lat = points[first].lat
        var lon = points[first].lon
        var last = first
        var end = points[first].t
        var next = first + 1
        while next < points.count {
            let point = points[next]
            let silence = point.t.timeIntervalSince(points[last].t)
            if meters(lat, lon, point.lat, point.lon) <= stayRadius {
                let added = min(silence, 300)
                weight += added
                lat += (points[last].lat - lat) * added / weight
                lon += (points[last].lon - lon) * added / weight
                last = next
                end = point.t
            } else if silence >= stayMinDuration, meters(points[last], point) <= wakeDistance {
                end = point.t.addingTimeInterval(-meters(points[last], point) / wakeSpeed)
                break
            } else if next + 1 < points.count,
                      meters(lat, lon, point.lat, point.lon) <= maxExcursion,
                      meters(lat, lon, points[next + 1].lat, points[next + 1].lon) <= stayRadius {
                // Einzelner Fehlgriff (z. B. WLAN-Ortung in Innenräumen).
            } else {
                break
            }
            next += 1
        }

        let isEdge = (first == 0 && isResting(points, first, last)) || (last == points.count - 1 && isResting(points, last, first))
        let minimum = isEdge ? edgeStayMinDuration : stayMinDuration
        guard end.timeIntervalSince(points[first].t) >= minimum else { return nil }

        let center = medianCenter(points[first...last], end: end)
        // Die letzten Meter des Hin- und die ersten des Rückwegs gehören zum Weg.
        func isInside(_ point: TrackPoint) -> Bool {
            meters(center.lat, center.lon, point.lat, point.lon) <= stayRadius / 2
        }
        let whole = Visit(first: first, last: last, start: points[first].t, end: end, lat: center.lat, lon: center.lon)
        // Ohne Weg davor oder danach gibt es dort nichts abzutrennen.
        let hasArrival = first > 0 && !isRecordingGap(points[first - 1], points[first])
        let hasDeparture = last + 1 < points.count && !isRecordingGap(points[last], points[last + 1])
        guard let inner = (first...last).first(where: { isInside(points[$0]) }),
              let outer = (first...last).last(where: { isInside(points[$0]) }) else { return whole }
        let from = hasArrival ? inner : first
        let to = hasDeparture ? outer : last
        var trimmed = whole
        trimmed.first = from
        trimmed.last = to
        trimmed.start = points[from].t
        if to < last { trimmed.end = points[to].t }
        if trimmed.duration >= minimum { return trimmed }
        return whole.duration >= 2 * stayMinDuration ? whole : nil
    }

    /// Nimmt Punkte am Rand dazu, die durch Zittern herausfielen. Wer nur vorbeigeht,
    /// ist schneller wieder weg.
    private static func widened(_ visit: Visit, _ points: [TrackPoint], from floor: Int) -> Visit {
        let lingering: TimeInterval = 90
        func distance(_ index: Int) -> Double { meters(visit.lat, visit.lon, points[index].lat, points[index].lon) }
        var result = visit

        var first = visit.first
        while first > floor, distance(first - 1) <= stayRadius { first -= 1 }
        let hasArrival = first > 0 && !isRecordingGap(points[first - 1], points[first])
        if !hasArrival || visit.start.timeIntervalSince(points[first].t) >= lingering {
            while hasArrival, distance(first) > stayRadius / 2, first < visit.first { first += 1 }
            if first < visit.first {
                result.first = first
                result.start = points[first].t
            }
        }
        var last = visit.last
        while last + 1 < points.count, distance(last + 1) <= stayRadius { last += 1 }
        if last + 1 < points.count, points[last + 1].t.timeIntervalSince(points[last].t) >= stayMinDuration {
            return result // die stille Phase danach wird als eigener Aufenthalt gefunden und verbunden
        }
        let hasDeparture = last + 1 < points.count && !isRecordingGap(points[last], points[last + 1])
        if !hasDeparture || points[last].t.timeIntervalSince(visit.end) >= lingering {
            while hasDeparture, distance(last) > stayRadius / 2, last > visit.last { last -= 1 }
            if last > visit.last {
                result.last = last
                result.end = points[last].t
            }
        }
        return result
    }

    private static func isResting(_ points: [TrackPoint], _ edge: Int, _ other: Int) -> Bool {
        guard edge != other else { return false }
        return (points[edge].speed ?? speed(points[edge], points[other])) < movingSpeed
    }

    private static func medianCenter(_ points: ArraySlice<TrackPoint>, end: Date) -> (lat: Double, lon: Double) {
        var weighted: [(point: TrackPoint, weight: Double)] = []
        weighted.reserveCapacity(points.count)
        for index in points.indices {
            let next = index + 1 < points.endIndex ? points[index + 1].t : end
            weighted.append((points[index], max(0.1, next.timeIntervalSince(points[index].t))))
        }
        let half = weighted.reduce(0) { $0 + $1.weight } / 2
        func median(_ value: (TrackPoint) -> Double) -> Double {
            var sum = 0.0
            for entry in weighted.sorted(by: { value($0.point) < value($1.point) }) {
                sum += entry.weight
                if sum >= half { return value(entry.point) }
            }
            return value(points[points.startIndex])
        }
        return (median(\.lat), median(\.lon))
    }

    /// Fasst einen durch GPS-Zittern zerrissenen Aufenthalt wieder zusammen.
    private static func join(_ a: Visit, _ b: Visit, _ points: [TrackPoint]) -> Visit? {
        guard b.start.timeIntervalSince(a.end) <= 300,
              meters(a.lat, a.lon, b.lat, b.lon) <= 80,
              !points[a.last...b.first].contains(where: { meters(a.lat, a.lon, $0.lat, $0.lon) > wakeDistance }) else {
            return nil
        }
        var joined = a.duration >= b.duration ? a : b
        joined.first = a.first
        joined.start = a.start
        joined.last = b.last
        joined.end = b.end
        return joined
    }

    // MARK: - Wege

    /// Punktfolgen ohne Aufzeichnungslücke. Angrenzende Aufenthalte liefern den
    /// ersten bzw. letzten Punkt, damit der Weg auf der Karte dort anschließt.
    private static func paths(_ points: [TrackPoint], visits: [Visit]) -> [[TrackPoint]] {
        var result: [[TrackPoint]] = []
        var current: [TrackPoint] = []

        func finish() {
            if current.count > 1 { result.append(current) }
            current = []
        }
        func add(_ point: TrackPoint) {
            if let last = current.last, isRecordingGap(last, point) { finish() }
            current.append(point)
        }

        var index = 0
        for visit in visits {
            while index < visit.first {
                add(points[index])
                index += 1
            }
            add(TrackPoint(t: visit.start, lat: visit.lat, lon: visit.lon, accuracy: 0))
            finish()
            current = [TrackPoint(t: visit.end, lat: visit.lat, lon: visit.lon, accuracy: 0)]
            index = visit.last + 1
        }
        while index < points.count {
            add(points[index])
            index += 1
        }
        finish()
        return result
    }

    private static func isRecordingGap(_ a: TrackPoint, _ b: TrackPoint) -> Bool {
        let elapsed = b.t.timeIntervalSince(a.t)
        let length = meters(a, b)
        // Kurze Rast: Im Stehen meldet das GPS nichts, der Weg geht am selben Ort weiter.
        if elapsed > maxGap { return elapsed > stayMinDuration || length > stayRadius }
        guard length > maxGapDistance else { return false }
        // Im Zug liegen auch bei dichter Aufzeichnung über 300 m zwischen zwei Punkten.
        let measured = max(a.speed ?? 0, b.speed ?? 0)
        return elapsed > 30 || length / max(0.5, elapsed) > (measured > 0 ? 2 * measured + 20 : 100)
    }

    /// Gemessenes Tempo über rund 25 s gemittelt; ohne Messwert Luftlinie durch Zeit.
    private static func smoothedSpeeds(_ path: [TrackPoint]) -> [Double] {
        let times = path.map(\.t.timeIntervalSinceReferenceDate)
        let count = path.count
        var weights = [0.0]
        var sums = [0.0]
        for index in 0..<count {
            var weight = 0.0
            if path[index].speed != nil {
                let span = times[min(count - 1, index + 1)] - times[max(0, index - 1)]
                weight = Stats.clamp(span / 2, 0.1, 10)
            }
            weights.append(weights[index] + weight)
            sums.append(sums[index] + weight * (path[index].speed ?? 0))
        }

        var result: [Double] = []
        result.reserveCapacity(count)
        var low = 0
        var high = 0
        for index in 0..<count {
            while times[low] < times[index] - smoothingHalfWindow { low += 1 }
            while high + 1 < count, times[high + 1] <= times[index] + smoothingHalfWindow { high += 1 }
            let weight = weights[high + 1] - weights[low]
            if weight > 0.05 {
                result.append(max(0, (sums[high + 1] - sums[low]) / weight))
                continue
            }
            var from = low
            var to = high
            if times[to] - times[from] < smoothingHalfWindow {
                from = max(0, from - 1)
                to = min(count - 1, to + 1)
            }
            result.append(meters(path[from], path[to]) / max(1, times[to] - times[from]))
        }
        return result
    }

    /// Mittel über rund 40 s. Punkte ohne eigene Höhe übernehmen die ihrer
    /// Nachbarn; ist auch dort keine gemessen, bleibt der Wert nil.
    private static func smoothedAltitudes(_ path: [TrackPoint]) -> [Double?] {
        guard path.contains(where: { $0.altitude != nil }) else { return Array(repeating: nil, count: path.count) }
        var sums = [0.0], counts = [0]
        for point in path {
            sums.append(sums[sums.count - 1] + (point.altitude ?? 0))
            counts.append(counts[counts.count - 1] + (point.altitude == nil ? 0 : 1))
        }
        var low = 0, high = 0
        var result = path.indices.map { index -> Double? in
            while path[index].t.timeIntervalSince(path[low].t) > altitudeHalfWindow { low += 1 }
            while high + 1 < path.count, path[high + 1].t.timeIntervalSince(path[index].t) <= altitudeHalfWindow { high += 1 }
            let count = counts[high + 1] - counts[low]
            return count > 0 ? (sums[high + 1] - sums[low]) / Double(count) : nil
        }
        // Anfang und Ende sind Ortsmittelpunkte ohne Höhe.
        if result.count > 1 {
            result[0] = result[0] ?? result[1]
            result[result.count - 1] = result[result.count - 1] ?? result[result.count - 2]
        }
        return result
    }

    /// Steigung in Prozent über rund 80 m; auf kürzeren Stücken wäre sie nur Rauschen.
    private static func slopes(_ path: [TrackPoint], _ altitudes: [Double?]) -> [Double?] {
        guard altitudes.contains(where: { $0 != nil }) else { return altitudes }
        var way = [0.0]
        for index in path.indices.dropFirst() { way.append(way[index - 1] + meters(path[index - 1], path[index])) }
        var low = 0, high = 0
        return path.indices.map { index in
            while low < index, way[index] - way[low + 1] >= slopeHalfDistance { low += 1 }
            high = max(high, index)
            while high + 1 < path.count, way[high] - way[index] < slopeHalfDistance { high += 1 }
            let length = way[high] - way[low]
            guard length >= slopeMinDistance, let from = altitudes[low], let to = altitudes[high] else { return nil }
            return Stats.clamp((to - from) / length * 100, -steepest, steepest)
        }
    }

    // MARK: - Zu Fuß oder Fahrt

    private static func split(_ samples: [TrackSample]) -> [TrackRun] {
        let isTransport = transportFlags(samples)
        var runs: [TrackRun] = []
        var start = 0
        for index in 1...samples.count where index == samples.count || isTransport[index] != isTransport[start] {
            // Der Nachbar teilt sich den Grenzpunkt, sonst klafft die Linie.
            let from = max(0, start - 1)
            if index - from > 1 {
                runs.append(TrackRun(kind: isTransport[start] ? .transport : .onFoot, samples: Array(samples[from..<index])))
            }
            start = index
        }
        return runs
    }

    private static func transportFlags(_ samples: [TrackSample]) -> [Bool] {
        var flags = [Bool](repeating: false, count: samples.count)
        guard samples.contains(where: { $0.speed >= transportSpeed }) else { return flags }

        func seconds(_ a: Int, _ b: Int) -> TimeInterval { samples[b].t.timeIntervalSince(samples[a].t) }

        // Schnelle Abschnitte; über Haltestellen und Ampeln hinweg zusammengefasst.
        struct Stretch { var first: Int; var last: Int; var isCertain: Bool }
        var stretches: [Stretch] = []
        var index = 0
        while index < samples.count {
            guard samples[index].speed >= transportSpeed else {
                index += 1
                continue
            }
            let first = index
            var peak = 0.0
            while index < samples.count, samples[index].speed >= transportSpeed {
                peak = max(peak, samples[index].speed)
                index += 1
            }
            let last = index - 1
            let duration = (seconds(first, last) + seconds(max(0, first - 1), min(samples.count - 1, index))) / 2
            // Ein Sprint ist kurz, eine Fahrt hält an oder ist schneller als jeder Läufer.
            let isCertain = duration >= 60 || (peak >= certainTransportSpeed && duration >= 15)
            if let previous = stretches.last, isOneRide(samples, previous.last, first) {
                stretches[stretches.count - 1].last = last
                stretches[stretches.count - 1].isCertain = previous.isCertain || isCertain
            } else {
                stretches.append(Stretch(first: first, last: last, isCertain: isCertain))
            }
        }

        for stretch in stretches where stretch.isCertain {
            // Anfahren und Bremsen gehören zur Fahrt.
            var first = stretch.first
            while first > 0, samples[first - 1].speed > 2.5, seconds(first - 1, stretch.first) <= 60 { first -= 1 }
            var last = stretch.last
            while last + 1 < samples.count, samples[last + 1].speed > 2.5, seconds(stretch.last, last + 1) <= 60 { last += 1 }
            for index in first...last { flags[index] = true }
        }
        return flags
    }

    private static func isOneRide(_ samples: [TrackSample], _ a: Int, _ b: Int) -> Bool {
        let pause = samples[b].t.timeIntervalSince(samples[a].t)
        if pause <= 120 { return true }
        guard pause <= 600 else { return false }
        var length = 0.0
        for index in (a + 1)...b {
            length += meters(samples[index - 1].lat, samples[index - 1].lon, samples[index].lat, samples[index].lon)
        }
        // Stau, oder Radfahrt, die um die Schwelle pendelt.
        return (pause <= 300 && length < 150) || length / pause >= 4.5
    }

    // MARK: - Strecke

    private static func movement(_ samples: [TrackSample]) -> (distance: Double, time: TimeInterval) {
        var distance = 0.0
        var time = 0.0
        var anchor = 0
        var speedSum = 0.0
        for index in samples.indices.dropFirst() {
            speedSum += samples[index].speed
            let a = samples[anchor]
            let b = samples[index]
            let length = meters(a.lat, a.lon, b.lat, b.lon)
            // Erst ab einigen Metern zählen, sonst summiert sich das Zittern.
            guard length >= 8 || index == samples.count - 1 else { continue }
            let speed = speedSum / Double(index - anchor)
            let elapsed = b.t.timeIntervalSince(a.t)
            if speed >= movingSpeed {
                distance += length
                // Wartezeit an der Ampel steckt in der Zeit, aber nicht in der Bewegung.
                time += length / max(elapsed, 1) >= movingSpeed ? elapsed : min(elapsed, length / speed)
            }
            anchor = index
            speedSum = 0
        }
        return (distance, time)
    }

    /// Lässt in langen Wegstücken Punkte weg, die auf gerader Strecke weder bei
    /// Puls, Tempo noch Höhe etwas Neues zeigen: Die Karte zeichnet bis zu einem Jahr.
    private static func simplified(_ samples: [TrackSample], _ detail: Detail) -> [TrackSample] {
        guard samples.count > (detail == .fine ? 400 : 2) else { return samples }
        let tolerance = detail == .fine ? Tolerance.fine : .coarse
        var result = [samples[0]]
        var kept = 0
        for index in 1..<(samples.count - 1) {
            let a = samples[kept]
            let b = samples[index + 1]
            if b.t.timeIntervalSince(a.t) <= tolerance.duration,
               meters(a.lat, a.lon, b.lat, b.lon) <= tolerance.length,
               (kept + 1...index).allSatisfy({ isRedundant(samples[$0], a, b, tolerance) }) {
                continue
            }
            result.append(samples[index])
            kept = index
        }
        result.append(samples[samples.count - 1])
        return result
    }

    private struct Tolerance {
        var duration: TimeInterval, length: Double // längster Abstand zweier Punkte
        var offset: Double, speed: Double, bpm: Double, altitude: Double, slope: Double

        static let fine = Tolerance(duration: 30, length: 100, offset: 1.5, speed: 0.15, bpm: 1.5, altitude: 1, slope: 1)
        static let coarse = Tolerance(duration: 120, length: 400, offset: 5, speed: 0.4, bpm: 4, altitude: 4, slope: 3)
    }

    /// Weicht `p` höchstens um `limit` von der Geraden a–b ab?
    private static func isClose(_ p: Double?, _ a: Double?, _ b: Double?, _ f: Double, _ limit: Double) -> Bool {
        switch (a, p, b) {
        case (nil, nil, nil): return true
        case let (x?, y?, z?): return abs(y - (x + (z - x) * f)) <= limit
        default: return false
        }
    }

    private static func isRedundant(
        _ p: TrackSample, _ a: TrackSample, _ b: TrackSample, _ tolerance: Tolerance
    ) -> Bool {
        let span = b.t.timeIntervalSince(a.t)
        let f = span > 0 ? p.t.timeIntervalSince(a.t) / span : 0
        guard isClose(p.speed, a.speed, b.speed, f, tolerance.speed),
              isClose(p.bpm, a.bpm, b.bpm, f, tolerance.bpm),
              isClose(p.altitude, a.altitude, b.altitude, f, tolerance.altitude),
              isClose(p.slope, a.slope, b.slope, f, tolerance.slope) else { return false }
        // Abstand von der Sehne a–b in Metern.
        let scale = cos(a.lat * .pi / 180)
        let bx = (b.lon - a.lon) * scale, by = b.lat - a.lat
        let px = (p.lon - a.lon) * scale, py = p.lat - a.lat
        let square = bx * bx + by * by
        let along = square > 0 ? Stats.clamp((px * bx + py * by) / square, 0, 1) : 0
        let dx = px - along * bx, dy = py - along * by
        return sqrt(dx * dx + dy * dy) * 111_194.9266 <= tolerance.offset
    }
}

/// Puls zu beliebigen Zeitpunkten aus Minutenmitteln.
private struct PulseCurve {
    private var times: [Double] = []
    private var values: [Double] = []

    init(_ samples: [HRSample]) {
        for sample in samples.sorted(by: { $0.t < $1.t }) where sample.bpm > 0 && sample.bpm.isFinite {
            // t ist der Beginn der Minute, das Mittel gilt für ihre Mitte.
            let t = sample.t.timeIntervalSinceReferenceDate + 30
            if times.last == t { continue }
            times.append(t)
            values.append(sample.bpm)
        }
    }

    /// Index des ersten Werts ab `t`.
    private func lowerBound(_ t: Double) -> Int {
        var low = 0
        var high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] < t { low = middle + 1 } else { high = middle }
        }
        return low
    }

    func value(at date: Date) -> Double? {
        let t = date.timeIntervalSinceReferenceDate
        let after = lowerBound(t)
        if after > 0, after < times.count, times[after] - times[after - 1] <= 180 {
            let f = (t - times[after - 1]) / (times[after] - times[after - 1])
            return values[after - 1] + (values[after] - values[after - 1]) * f
        }
        let nearest = [after - 1, after]
            .filter { times.indices.contains($0) && abs(times[$0] - t) <= 120 }
            .min { abs(times[$0] - t) < abs(times[$1] - t) }
        return nearest.map { values[$0] }
    }

    func mean(from start: Date, to end: Date) -> Double? {
        let first = lowerBound(start.timeIntervalSinceReferenceDate)
        let last = lowerBound(end.timeIntervalSinceReferenceDate.nextUp)
        guard first < last else { return value(at: start.addingTimeInterval(end.timeIntervalSince(start) / 2)) }
        return values[first..<last].reduce(0, +) / Double(last - first)
    }
}
