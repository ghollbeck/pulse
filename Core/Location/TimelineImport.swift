import Foundation

/// Weg oder Aufenthalt aus der Google-Maps-Zeitachse. Gespeichert werden nur Googles
/// eigene Punkte; die Linie dazwischen entsteht erst bei der Auswertung.
public struct ImportedSegment: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case onFoot, transport, stay }

    public struct Node: Codable, Hashable, Sendable {
        public var t: Date
        public var lat: Double
        public var lon: Double

        public init(t: Date, lat: Double, lon: Double) {
            self.t = t
            self.lat = lat
            self.lon = lon
        }
    }

    public var kind: Kind
    /// Chronologisch, mindestens zwei. Ein Aufenthalt hat Anfang und Ende am selben Ort.
    public var nodes: [Node]

    public init(kind: Kind, nodes: [Node]) {
        self.kind = kind
        self.nodes = nodes
    }

    public var start: Date { nodes[0].t }
    public var end: Date { nodes[nodes.count - 1].t }

    var isUsable: Bool {
        nodes.count > 1 && start < end && nodes.allSatisfy { abs($0.lat) <= 90 && abs($0.lon) <= 180 }
    }

    /// Teil zwischen zwei Zeitpunkten; Schnittstellen liegen auf der Linie.
    func clipped(from: Date, to: Date) -> ImportedSegment? {
        let first = max(from, start), last = min(to, end)
        guard first < last else { return nil }
        if first == start, last == end { return self }
        let inner = nodes.filter { $0.t > first && $0.t < last }
        return ImportedSegment(kind: kind, nodes: [position(at: first)] + inner + [position(at: last)])
    }

    func position(at time: Date) -> Node {
        guard time > start else { return Node(t: time, lat: nodes[0].lat, lon: nodes[0].lon) }
        guard let next = nodes.firstIndex(where: { $0.t >= time }), next > 0 else {
            return Node(t: time, lat: nodes[nodes.count - 1].lat, lon: nodes[nodes.count - 1].lon)
        }
        return Self.between(nodes[next - 1], nodes[next], at: time)
    }

    static func between(_ a: Node, _ b: Node, at time: Date) -> Node {
        let span = b.t.timeIntervalSince(a.t)
        let f = span > 0 ? time.timeIntervalSince(a.t) / span : 0
        // Über die Datumsgrenze den kurzen Weg nehmen.
        var turn = b.lon - a.lon
        if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
        var lon = a.lon + turn * f
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return Node(t: time, lat: a.lat + (b.lat - a.lat) * f, lon: lon)
    }
}

/// Liest „Zeitachse exportieren“ aus Google Maps auf dem iPhone.
public struct TimelineFile: Sendable {
    public enum Failure: Error { case unreadable, empty }

    public let segments: [ImportedSegment]

    public init(data: Data) throws {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { throw Failure.unreadable }
        segments = Self.segments(entries)
        guard !segments.isEmpty else { throw Failure.empty }
    }

    /// Nach Kalendertagen getrennt, nur Tage vor `cutoff`.
    public func days(before cutoff: String) -> [String: [ImportedSegment]] {
        var result: [String: [ImportedSegment]] = [:]
        for segment in segments {
            var key = DayKey.string(from: segment.start)
            while key < cutoff, let from = DayKey.date(from: key) {
                let next = DayKey.addDays(key, 1)
                guard next > key, let to = DayKey.date(from: next) else { break }
                if let part = segment.clipped(from: from, to: to) { result[key, default: []].append(part) }
                guard segment.end > to else { break }
                key = next
            }
        }
        return result
    }

    // MARK: - Googles Format

    /// Unbekannte oder kaputte Einträge bleiben leer, statt die Datei unlesbar zu machen.
    private struct Entry: Decodable {
        struct Candidate: Decodable { var type: String?; var placeLocation: String? }
        struct Activity: Decodable { var start: String?; var end: String?; var topCandidate: Candidate? }
        struct Visit: Decodable { var hierarchyLevel: String?; var topCandidate: Candidate? }
        struct PathPoint: Decodable { var point: String?; var durationMinutesOffsetFromStartTime: String? }
        enum Keys: String, CodingKey { case startTime, endTime, activity, visit, timelinePath }

        var start: Date?
        var end: Date?
        var activity: Activity?
        var visit: Visit?
        var path: [PathPoint]?

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            start = (try? box.decode(String.self, forKey: .startTime)).flatMap(TimelineFile.date)
            end = (try? box.decode(String.self, forKey: .endTime)).flatMap(TimelineFile.date)
            activity = try? box.decode(Activity.self, forKey: .activity)
            visit = try? box.decode(Visit.self, forKey: .visit)
            path = try? box.decode([PathPoint].self, forKey: .timelinePath)
        }
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// „geo:48.1,11.5“
    private static func place(_ text: String?) -> (lat: Double, lon: Double)? {
        guard let text, text.hasPrefix("geo:") else { return nil }
        let parts = text.dropFirst(4).split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2, abs(parts[0]) <= 90, abs(parts[1]) <= 180 else { return nil }
        return (parts[0], parts[1])
    }

    // MARK: - Aufbau

    private typealias Node = ImportedSegment.Node

    private static func segments(_ entries: [Entry]) -> [ImportedSegment] {
        var points: [Node] = []
        for entry in entries {
            guard let start = entry.start, let path = entry.path else { continue }
            for step in path {
                guard let place = place(step.point), let minutes = step.durationMinutesOffsetFromStartTime.flatMap(Double.init),
                      minutes.isFinite else { continue }
                points.append(Node(t: start.addingTimeInterval(minutes * 60), lat: place.lat, lon: place.lon))
            }
        }
        points.sort { $0.t < $1.t }

        var result: [ImportedSegment] = []
        for entry in entries {
            guard let start = entry.start, let end = entry.end, start < end else { continue }
            let inner = Self.points(points, after: start, before: end)
            if let activity = entry.activity {
                guard let from = place(activity.start), let to = place(activity.end) else { continue }
                let nodes = [Node(t: start, lat: from.lat, lon: from.lon)] + inner + [Node(t: end, lat: to.lat, lon: to.lon)]
                result.append(trip(nodes, type: activity.topCandidate?.type))
            } else if let visit = entry.visit, (visit.hierarchyLevel ?? "0") == "0", // Orte im Ort doppeln nur
                      let place = place(visit.topCandidate?.placeLocation) {
                result += stay(at: place, from: start, to: end, points: inner)
            }
        }
        return result.filter(\.isUsable).sorted { $0.start < $1.start }
    }

    private static func points(_ all: [Node], after start: Date, before end: Date) -> [Node] {
        var low = 0, high = all.count
        while low < high {
            let middle = (low + high) / 2
            if all[middle].t <= start { low = middle + 1 } else { high = middle }
        }
        var result: [Node] = []
        // Google rundet auf Minuten: zwei Punkte derselben Minute ergäben unendliches Tempo.
        for node in all[low...].prefix(while: { $0.t < end }) where result.last?.t != node.t { result.append(node) }
        return result
    }

    private static func meters(_ a: Node, _ b: Node) -> Double {
        TrackAnalyzer.distance(a.lat, a.lon, b.lat, b.lon)
    }

    private static func trip(_ nodes: [Node], type: String?) -> ImportedSegment {
        let length = zip(nodes, nodes.dropFirst()).reduce(0) { $0 + meters($1.0, $1.1) }
        let isOnFoot: Bool
        switch type?.lowercased() {
        case "walking", "running", "hiking", "on foot": isOnFoot = true
        case nil, "unknown", "unknown activity type":
            isOnFoot = length / nodes[nodes.count - 1].t.timeIntervalSince(nodes[0].t) < walkingLimit
        default: isOnFoot = false
        }
        let limit = isOnFoot ? 1.5 * walkingLimit : type?.lowercased() == "flying" ? flightLimit : rideLimit
        let plain = isOnFoot ? withoutSpikes(nodes, limit) : nodes
        return ImportedSegment(kind: isOnFoot ? .onFoot : .transport, nodes: withoutWrongEnds(plain, limit))
    }

    /// Schneller geht niemand über Minuten.
    private static let walkingLimit = 2.5
    private static let rideLimit = 60.0
    private static let flightLimit = 320.0

    /// Eine Minute Spielraum wegen der gerundeten Zeiten.
    private static func isTooFast(_ a: Node, _ b: Node, _ limit: Double) -> Bool {
        let length = meters(a, b)
        // Flüge stehen bei Google auch als Autofahrt.
        return length / (b.t.timeIntervalSince(a.t) + 60) > (length > 300_000 ? flightLimit : limit)
    }

    /// Google nennt Anfang und Ende eines Wegs an langen Reisetagen oft falsch, teils um
    /// Tausende Kilometer. Die Punkte dazwischen sind gemessen und gehen vor.
    private static func withoutWrongEnds(_ nodes: [Node], _ limit: Double) -> [Node] {
        var part = nodes[...]
        while part.count > 2, isTooFast(part[part.startIndex], part[part.startIndex + 1], limit) { part.removeFirst() }
        while part.count > 2, isTooFast(part[part.endIndex - 2], part[part.endIndex - 1], limit) { part.removeLast() }
        return Array(part)
    }

    /// Einzelne Fehlortungen, die einen Fußweg um Kilometer verlängern.
    private static func withoutSpikes(_ nodes: [Node], _ limit: Double) -> [Node] {
        var result = [nodes[0]]
        for index in nodes.indices.dropFirst().dropLast() {
            let last = result[result.count - 1], node = nodes[index], next = nodes[index + 1]
            if isTooFast(last, node, limit), isTooFast(node, next, limit) { continue }
            result.append(node)
        }
        return result + [nodes[nodes.count - 1]]
    }

    /// Google nennt manchmal auch die Anfahrt schon „Aufenthalt“. Zeigen die Punkte
    /// eine zusammenhängende Strecke, wird daraus wieder ein Weg.
    private static func stay(
        at place: (lat: Double, lon: Double), from start: Date, to end: Date, points: [Node]
    ) -> [ImportedSegment] {
        let minimumLength = 400.0
        var result: [ImportedSegment] = []
        var now = start
        func rest(until time: Date, at place: (lat: Double, lon: Double)) {
            guard time.timeIntervalSince(now) >= 120 else { return }
            result.append(ImportedSegment(kind: .stay, nodes: [
                Node(t: now, lat: place.lat, lon: place.lon), Node(t: time, lat: place.lat, lon: place.lon),
            ]))
        }

        var first = 0
        while first < points.count {
            var last = first
            while last + 1 < points.count {
                let elapsed = points[last + 1].t.timeIntervalSince(points[last].t)
                guard elapsed <= 600, meters(points[last], points[last + 1]) / elapsed >= 0.5 else { break }
                last += 1
            }
            let net = meters(points[first], points[last])
            let elapsed = points[last].t.timeIntervalSince(points[first].t)
            if net >= minimumLength, net / elapsed >= 0.7 {
                // Beginnt die Fahrt weit weg, war man vorher dort und nicht schon am Ziel.
                let from = points[first]
                let isAway = TrackAnalyzer.distance(place.lat, place.lon, from.lat, from.lon) > 250
                rest(until: from.t, at: isAway ? (from.lat, from.lon) : place)
                result.append(ImportedSegment(
                    kind: net / elapsed < walkingLimit ? .onFoot : .transport, nodes: Array(points[first...last])
                ))
                now = points[last].t
            }
            first = last + 1
        }
        rest(until: end, at: place)
        return result
    }
}

// MARK: - Auswertung

extension TrackAnalyzer {
    /// Wegstücke und Aufenthalte aus importierten Abschnitten. Zwischen Googles Punkten
    /// verläuft eine gerade Linie, alle 30 s ein Wert, damit der Puls sie einfärben kann.
    static func samples(of segment: ImportedSegment, bpm: (Date) -> Double?) -> [TrackSample] {
        let nodes = segment.nodes
        var dense: [ImportedSegment.Node] = [nodes[0]]
        for (a, b) in zip(nodes, nodes.dropFirst()) {
            let span = b.t.timeIntervalSince(a.t)
            let steps = max(1, Int((span / 30).rounded(.up)))
            for step in 1...steps {
                dense.append(step == steps ? b : ImportedSegment.between(a, b, at: a.t.addingTimeInterval(span * Double(step) / Double(steps))))
            }
        }
        var way = [0.0]
        for (a, b) in zip(dense, dense.dropFirst()) { way.append(way[way.count - 1] + distance(a.lat, a.lon, b.lat, b.lon)) }

        // Über gut zwei Minuten gemittelt, Googles Zeiten sind auf Minuten gerundet.
        var low = 0, high = 0
        return dense.indices.map { index in
            let node = dense[index]
            while node.t.timeIntervalSince(dense[low].t) > 75 { low += 1 }
            while high + 1 < dense.count, dense[high + 1].t.timeIntervalSince(node.t) <= 75 { high += 1 }
            let seconds = dense[high].t.timeIntervalSince(dense[low].t)
            return TrackSample(
                t: node.t, lat: node.lat, lon: node.lon,
                speed: seconds > 0 ? (way[high] - way[low]) / seconds : 0, bpm: bpm(node.t)
            )
        }
    }

    /// Was Pulse selbst aufgezeichnet hat, geht vor: Importiertes füllt nur davor und danach.
    static func outside(_ recorded: [TrackPoint], _ segments: [ImportedSegment]) -> [ImportedSegment] {
        guard let first = recorded.first?.t, let last = recorded.last?.t else { return segments }
        return segments.flatMap {
            [$0.clipped(from: .distantPast, to: first), $0.clipped(from: last, to: .distantFuture)].compactMap { $0 }
        }
    }
}
