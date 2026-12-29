import Foundation

/// Fertige Linien für eine Messgröße, eine Darstellung und eine Zoomstufe. Alle
/// Stücke gleicher Farbe liegen in einer Gruppe: So braucht auch ein ganzes Jahr
/// nur ein paar Dutzend Overlays statt Tausender.
public struct TrackGeometry: Sendable {
    public struct Coordinate: Hashable, Sendable {
        public var lat: Double
        public var lon: Double
    }

    public enum Paint: Hashable, Sendable {
        /// Weg ohne Messwert.
        case neutral
        /// Lage auf der Farbskala, 0–1.
        case level(Double)
        /// Schmaler Übergang an einem Schnitt.
        case blend(from: Double, to: Double, fraction: Double)
    }

    public struct Key: Hashable, Sendable {
        public var paint: Paint
        public var isTransport: Bool
    }

    public struct Group: Hashable, Sendable {
        public var key: Key
        public var lines: [[Coordinate]]
    }

    /// In Zeichenreihenfolge.
    public var groups: [Group]

    public init(groups: [Group]) { self.groups = groups }

    public var pointCount: Int { groups.reduce(0) { $0 + $1.lines.reduce(0) { $0 + $1.count } } }

    // Maße auf dem Bildschirm, in Punkten
    private static let tolerance = 0.5
    /// Kürzere Farbstücke wären Konfetti.
    private static let minimumBand = 8.0
    private static let minimumShade = 1.5
    private static let blendHalfLength = 3.0
    private static let blendSteps = 3

    /// `metersPerPoint`: wie viele Meter ein Bildschirmpunkt zeigt. Je weiter
    /// herausgezoomt, desto weniger Punkte und desto längere Farbstücke.
    /// Wird die umgebende Task abgebrochen, ist das Ergebnis unvollständig.
    public static func build(
        days: [TrackDay], metric: TrackMetric, scale: TrackScale?, context: TrackContext,
        style: TrackRouteStyle, metersPerPoint: Double
    ) -> TrackGeometry {
        var builder = Builder(scale: scale, style: style, metersPerPoint: max(metersPerPoint, 0.01))
        for day in days {
            if Task.isCancelled { break }
            let context = context.day(day.dayKey)
            for run in day.runs {
                builder.add(run) { context.value($0, onFoot: run.kind == .onFoot, metric) }
            }
        }
        return TrackGeometry(groups: builder.sorted(isDiverging: metric == .slope))
    }

    // MARK: - Aufbau

    private struct Piece {
        var from: Double // Meter seit Beginn
        var to: Double
        var index: Int   // Farbklasse
        var length: Double { to - from }
    }

    private struct Builder {
        let edges: [Double]
        let levels: [Double]
        let isStepped: Bool
        /// So weit muss ein Wert über die Grenze hinaus, damit die Farbe wechselt.
        let margins: [Double]
        let metersPerPoint: Double
        var groups: [Key: [[Coordinate]]] = [:]

        init(scale: TrackScale?, style: TrackRouteStyle, metersPerPoint: Double) {
            let classes = scale?.classes(style)
            edges = classes?.edges ?? []
            levels = classes?.levels ?? []
            isStepped = scale?.isStepped(style) ?? false
            if let scale, scale.isStepped(style) {
                let edges = scale.edges
                margins = edges.indices.map { i in
                    let lower = i > 0 ? edges[i] - edges[i - 1] : .infinity
                    let upper = i + 1 < edges.count ? edges[i + 1] - edges[i] : .infinity
                    return min(0.04 * (scale.high - scale.low), 0.25 * lower, 0.25 * upper)
                }
            } else {
                margins = [Double](repeating: 0, count: edges.count)
            }
            self.metersPerPoint = metersPerPoint
        }

        func sorted(isDiverging: Bool) -> [Group] {
            // Hohe Werte liegen oben, bei Steigungen die steilen in beide Richtungen.
            func rank(_ key: Key) -> (Int, Double) {
                switch key.paint {
                case .neutral: return (0, key.isTransport ? 0 : 1)
                case .level(let level):
                    return (key.isTransport ? 1 : 3, isDiverging ? abs(level - 0.5) : level)
                case .blend(let from, let to, let fraction):
                    return (key.isTransport ? 2 : 4, from + (to - from) * fraction)
                }
            }
            return groups.map { Group(key: $0.key, lines: $0.value) }.sorted { rank($0.key) < rank($1.key) }
        }

        mutating func add(_ run: TrackRun, value: (TrackSample) -> Double?) {
            let samples = run.samples
            guard samples.count > 1 else { return }
            let isTransport = run.kind == .transport
            let values = levels.isEmpty
                ? [Double?](repeating: nil, count: samples.count)
                : samples.map { value($0).flatMap { $0.isFinite ? $0 : nil } }

            // Abschnitte mit und ohne Messwert getrennt behandeln.
            var start = 0
            func isColored(_ index: Int) -> Bool { values[index] != nil && values[index + 1] != nil }
            for index in 0..<(samples.count - 1) {
                guard index == samples.count - 2 || isColored(index + 1) != isColored(index) else { continue }
                let path = Path(samples[start...(index + 1)])
                if isColored(index) {
                    add(path, values[start...(index + 1)].map { $0! }, isTransport)
                } else {
                    append(path, 0, path.length, Key(paint: .neutral, isTransport: isTransport))
                }
                start = index + 1
            }
        }

        private mutating func add(_ path: Path, _ values: [Double], _ isTransport: Bool) {
            let minimum = (isStepped ? minimumBand : minimumShade) * metersPerPoint
            let pieces = merged(cut(path, path.averaged(values, half: minimum / 2)), minimum: minimum)
            for piece in pieces {
                append(path, piece.from, piece.to, Key(paint: .level(levels[piece.index]), isTransport: isTransport))
            }
            guard isStepped else { return }
            // Der Schnitt bleibt scharf, nur ein paar Punkte weit laufen die Farben ineinander.
            for (a, b) in zip(pieces, pieces.dropFirst()) {
                let half = min(blendHalfLength * metersPerPoint, a.length * 0.35, b.length * 0.35)
                guard half > 0 else { continue }
                // Beide Richtungen teilen sich dieselben Gruppen.
                let isRising = a.index < b.index
                let low = levels[min(a.index, b.index)], high = levels[max(a.index, b.index)]
                let width = 2 * half / Double(blendSteps)
                for step in 0..<blendSteps {
                    let from = a.to - half + Double(step) * width
                    let part = isRising ? step : blendSteps - 1 - step
                    let fraction = Double(part + 1) / Double(blendSteps + 1)
                    append(path, from, from + width, Key(
                        paint: .blend(from: low, to: high, fraction: fraction), isTransport: isTransport
                    ))
                }
            }
        }

        private mutating func append(_ path: Path, _ from: Double, _ to: Double, _ key: Key) {
            let line = path.line(from: from, to: to, tolerance: tolerance * metersPerPoint)
            guard line.count > 1 else { return }
            groups[key, default: []].append(line)
        }

        /// Schneidet genau dort, wo der Wert eine Klassengrenze überschreitet. Bei
        /// Stufen zählt das erst, wenn er sie deutlich hinter sich lässt: Ein Puls,
        /// der um die Grenze pendelt, ließe die Farbe sonst dauernd springen.
        private func cut(_ path: Path, _ values: [Double]) -> [Piece] {
            var index = TrackScale.band(values[0], edges)
            var pieces = [Piece(from: 0, to: 0, index: index)]
            /// Stelle, an der die obere bzw. untere Grenze zuletzt überschritten wurde.
            var above: Double?, below: Double?
            func change(to next: Int, at way: Double) {
                pieces[pieces.count - 1].to = way
                pieces.append(Piece(from: way, to: way, index: next))
                index = next
                above = nil
                below = nil
            }
            for i in 1..<values.count {
                let a = values[i - 1], b = values[i]
                func crossing(_ edge: Double) -> Double {
                    let f = b == a ? 1 : Stats.clamp((edge - a) / (b - a), 0, 1)
                    return path.way[i - 1] + (path.way[i] - path.way[i - 1]) * f
                }
                while index < edges.count, b >= edges[index] {
                    if above == nil { above = crossing(edges[index]) }
                    guard b >= edges[index] + margins[index] else { break }
                    change(to: index + 1, at: above ?? path.way[i])
                }
                if index < edges.count, b < edges[index] { above = nil }
                while index > 0, b < edges[index - 1] {
                    if below == nil { below = crossing(edges[index - 1]) }
                    guard b < edges[index - 1] - margins[index - 1] || margins[index - 1] == 0 else { break }
                    change(to: index - 1, at: below ?? path.way[i])
                }
                if index > 0, b >= edges[index - 1] { below = nil }
            }
            pieces[pieces.count - 1].to = path.length
            return pieces
        }

        /// Zu kurze Stücke gehen im längeren Nachbarn auf.
        private func merged(_ pieces: [Piece], minimum: Double) -> [Piece] {
            var result: [Piece] = []
            /// Länge des Teils, der dem letzten Stück seine Klasse gab.
            var share = 0.0
            for piece in pieces {
                guard var last = result.last else {
                    result.append(piece)
                    share = piece.length
                    continue
                }
                if last.index == piece.index {
                    last.to = piece.to
                    share += piece.length
                } else if last.length < minimum {
                    last.to = piece.to
                    if piece.length > share {
                        last.index = piece.index
                        share = piece.length
                    }
                } else {
                    result.append(piece)
                    share = piece.length
                    continue
                }
                result[result.count - 1] = last
                if result.count > 1, result[result.count - 2].index == last.index {
                    result.removeLast()
                    result[result.count - 1].to = last.to
                    share = result[result.count - 1].length
                }
            }
            if result.count > 1, let last = result.last, last.length < minimum {
                result.removeLast()
                result[result.count - 1].to = last.to
            }
            return result
        }
    }

    // MARK: - Weg in Metern

    private struct Path {
        let lat: [Double], lon: [Double]
        let x: [Double], y: [Double]
        /// Zurückgelegte Meter bis zu jedem Punkt.
        let way: [Double]
        var length: Double { way[way.count - 1] }

        init(_ samples: ArraySlice<TrackSample>) {
            let scale = 111_195 * cos((samples.first?.lat ?? 0) * .pi / 180)
            let origin = samples.first?.lon ?? 0
            lat = samples.map(\.lat)
            lon = samples.map(\.lon)
            x = samples.map { ($0.lon - origin) * scale }
            y = samples.map { $0.lat * 111_195 }
            var way = [0.0]
            way.reserveCapacity(x.count)
            for i in 1..<x.count { way.append(way[i - 1] + hypot(x[i] - x[i - 1], y[i] - y[i - 1])) }
            self.way = way
        }

        /// Mittel über `half` Meter vor und nach jedem Punkt, nach Strecke gewichtet.
        func averaged(_ values: [Double], half: Double) -> [Double] {
            var sums = [0.0], weights = [0.0]
            sums.reserveCapacity(values.count + 1)
            weights.reserveCapacity(values.count + 1)
            for i in values.indices {
                let weight = max(0.01, (way[min(i + 1, way.count - 1)] - way[max(0, i - 1)]) / 2)
                sums.append(sums[i] + values[i] * weight)
                weights.append(weights[i] + weight)
            }
            var low = 0, high = 0
            return values.indices.map { i in
                while way[i] - way[low] > half { low += 1 }
                while high + 1 < way.count, way[high + 1] - way[i] <= half { high += 1 }
                high = max(high, i)
                return (sums[high + 1] - sums[low]) / (weights[high + 1] - weights[low])
            }
        }

        /// Teilstück mit interpolierten Enden, nach Douglas-Peucker ausgedünnt.
        func line(from: Double, to: Double, tolerance: Double) -> [Coordinate] {
            guard to > from else { return [] }
            let first = firstIndex(after: from), end = max(first, firstIndex(notBefore: to))
            var xs = [Double](), ys = [Double](), points = [Coordinate]()
            func add(at distance: Double, before index: Int) {
                let b = min(max(index, 1), way.count - 1), a = b - 1
                let f = way[b] > way[a] ? Stats.clamp((distance - way[a]) / (way[b] - way[a]), 0, 1) : 0
                xs.append(x[a] + (x[b] - x[a]) * f)
                ys.append(y[a] + (y[b] - y[a]) * f)
                points.append(Coordinate(lat: lat[a] + (lat[b] - lat[a]) * f, lon: lon[a] + (lon[b] - lon[a]) * f))
            }
            add(at: from, before: first)
            for i in first..<end {
                xs.append(x[i])
                ys.append(y[i])
                points.append(Coordinate(lat: lat[i], lon: lon[i]))
            }
            add(at: to, before: end)
            return Self.simplified(points, xs, ys, tolerance)
        }

        private func firstIndex(after distance: Double) -> Int { search { $0 > distance } }
        private func firstIndex(notBefore distance: Double) -> Int { search { $0 >= distance } }

        private func search(_ matches: (Double) -> Bool) -> Int {
            var low = 0, high = way.count
            while low < high {
                let middle = (low + high) / 2
                if matches(way[middle]) { high = middle } else { low = middle + 1 }
            }
            return low
        }

        private static func simplified(_ points: [Coordinate], _ x: [Double], _ y: [Double], _ tolerance: Double) -> [Coordinate] {
            guard points.count > 2 else { return points }
            var keep = [Bool](repeating: false, count: points.count)
            keep[0] = true
            keep[points.count - 1] = true
            var stack = [(0, points.count - 1)]
            while let (a, b) = stack.popLast() {
                guard b - a > 1 else { continue }
                let dx = x[b] - x[a], dy = y[b] - y[a]
                let square = dx * dx + dy * dy
                var worst = tolerance * tolerance, split = -1
                for i in (a + 1)..<b {
                    let px = x[i] - x[a], py = y[i] - y[a]
                    let f = square > 0 ? Stats.clamp((px * dx + py * dy) / square, 0, 1) : 0
                    let ex = px - f * dx, ey = py - f * dy
                    let distance = ex * ex + ey * ey
                    if distance > worst {
                        worst = distance
                        split = i
                    }
                }
                guard split > 0 else { continue }
                keep[split] = true
                stack.append((a, split))
                stack.append((split, b))
            }
            return points.indices.filter { keep[$0] }.map { points[$0] }
        }
    }
}
