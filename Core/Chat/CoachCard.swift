import Foundation

/// Farbrolle statt fester Farbe: Das Modell wählt die Bedeutung, die App die
/// passende Farbe für Hell und Dunkel.
public enum CardTone: String, Codable, CaseIterable, Hashable, Sendable {
    case neutral, good, caution, bad, blue, purple, teal, orange
}

/// Was der Coach neben Text zeigt. Wird mit dem Chat gespeichert, deshalb
/// `Codable` und ohne Verweis auf lebende Daten.
public enum CoachCard: Codable, Hashable, Sendable {
    case chart(ChartCard)
    case flow(FlowCard)
    case breakdown(BreakdownCard)
    case scale(ScaleCard)
    case stats(StatsCard)
    case steps(StepsCardData)
    case weather(WeatherCard)
    case workout(WorkoutCard)
    case food(FoodCard)

    public var title: String {
        switch self {
        case .chart(let card): return card.title
        case .flow(let card): return card.title
        case .breakdown(let card): return card.title
        case .scale(let card): return card.title
        case .stats(let card): return card.title
        case .steps(let card): return card.title
        case .weather(let card): return card.place
        case .workout(let card): return card.workout.title ?? ""
        case .food: return ""
        }
    }

    /// Kurz für das Modell, damit es sich in Folgefragen darauf beziehen kann.
    public var summary: String {
        let kind: String
        switch self {
        case .chart(let card): kind = "\(card.style.rawValue) chart"
        case .flow: kind = "flowchart"
        case .breakdown: kind = "breakdown"
        case .scale: kind = "scale"
        case .stats: kind = "stat tiles"
        case .steps: kind = "steps"
        case .weather: kind = "weather forecast"
        case .workout(let card): kind = "logged workout \(card.workout.id.uuidString)"
        case .food(let card): kind = "logged food " + card.entries.map { "\($0.name) \($0.id.uuidString)" }.joined(separator: ", ")
        }
        return title.isEmpty ? kind : "\(kind): \(title)"
    }

    /// Bestätigt einen Eintrag im Trainings- oder Ernährungstagebuch.
    public var isLogEntry: Bool {
        switch self {
        case .workout, .food: return true
        default: return false
        }
    }
}

public struct ChartCard: Codable, Hashable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable { case line, bar, area, scatter }

    public struct Point: Codable, Hashable, Sendable {
        /// Tag „YYYY-MM-DD“, Zahl oder beliebige Beschriftung.
        public let x: String
        public let y: Double
        public init(x: String, y: Double) { self.x = x; self.y = y }
    }

    public struct Series: Codable, Hashable, Sendable {
        public let name: String
        public let tone: CardTone
        public let points: [Point]
        public init(name: String, tone: CardTone, points: [Point]) {
            self.name = name
            self.tone = tone
            self.points = points
        }
    }

    public struct Reference: Codable, Hashable, Sendable {
        public let label: String
        public let value: Double
        public init(label: String, value: Double) { self.label = label; self.value = value }
    }

    public enum Axis: Sendable { case days, numbers, labels }

    public let title: String
    public let unit: String
    public let style: Style
    public let series: [Series]
    public let reference: Reference?
    public let note: String?

    public init(title: String, unit: String, style: Style, series: [Series], reference: Reference? = nil, note: String? = nil) {
        self.title = title
        self.unit = unit
        self.style = style
        self.series = series
        self.reference = reference
        self.note = note
    }

    /// Wie die x-Werte zu lesen sind. Gemischtes gilt als Beschriftung.
    public var axis: Axis {
        let values = series.flatMap(\.points).map(\.x)
        if values.allSatisfy({ $0.count == 10 && DayKey.date(from: $0) != nil }) { return .days }
        if values.allSatisfy({ Double($0)?.isFinite == true }) { return .numbers }
        return .labels
    }
}

public struct FlowCard: Codable, Hashable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable { case start, step, decision, result }

    public struct Node: Codable, Hashable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let detail: String?
        public let shape: Shape
        public let tone: CardTone
        public init(id: String, label: String, detail: String? = nil, shape: Shape, tone: CardTone) {
            self.id = id
            self.label = label
            self.detail = detail
            self.shape = shape
            self.tone = tone
        }
    }

    public struct Edge: Codable, Hashable, Sendable {
        public let from: String
        public let to: String
        public let label: String?
        public init(from: String, to: String, label: String? = nil) {
            self.from = from
            self.to = to
            self.label = label
        }
    }

    public let title: String
    public let nodes: [Node]
    public let edges: [Edge]
    public let note: String?

    public init(title: String, nodes: [Node], edges: [Edge], note: String? = nil) {
        self.title = title
        self.nodes = nodes
        self.edges = edges
        self.note = note
    }

    /// Kanten, die im Kreis zurückführen; sie zählen nicht für die Ebenen.
    var backEdges: Set<Edge> {
        var state: [String: Int] = [:] // 1 = auf dem Weg, 2 = fertig
        var back: Set<Edge> = []
        func visit(_ id: String) {
            state[id] = 1
            for edge in edges where edge.from == id {
                switch state[edge.to] {
                case 1: back.insert(edge)
                case nil: visit(edge.to)
                default: break
                }
            }
            state[id] = 2
        }
        for node in nodes where state[node.id] == nil { visit(node.id) }
        return back
    }

    /// Ebenen von oben nach unten: jeder Knoten liegt unter allen Vorgängern.
    /// Innerhalb einer Ebene nach der mittleren Lage der Vorgänger sortiert,
    /// damit sich wenige Linien kreuzen.
    public var layers: [[Node]] {
        let back = backEdges
        let forward = edges.filter { !back.contains($0) }
        var depth = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        for _ in nodes {
            var changed = false
            for edge in forward {
                if let from = depth[edge.from], let to = depth[edge.to], to < from + 1 {
                    depth[edge.to] = from + 1
                    changed = true
                }
            }
            if !changed { break }
        }
        var result: [[Node]] = []
        var place: [String: Double] = [:]
        for level in 0...(depth.values.max() ?? 0) {
            let row = nodes.enumerated().filter { depth[$0.element.id] == level }.map { offset, node -> (Node, Double, Int) in
                let parents = forward.filter { $0.to == node.id }.compactMap { place[$0.from] }
                return (node, parents.isEmpty ? 0.5 : parents.reduce(0, +) / Double(parents.count), offset)
            }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            for (index, entry) in row.enumerated() { place[entry.0.id] = (Double(index) + 0.5) / Double(row.count) }
            if !row.isEmpty { result.append(row.map(\.0)) }
        }
        return result
    }
}

/// Woraus sich etwas zusammensetzt, z. B. die Gewichte der Recovery.
public struct BreakdownCard: Codable, Hashable, Sendable {
    public struct Part: Codable, Hashable, Sendable {
        public let label: String
        public let value: Double
        public let detail: String?
        public let tone: CardTone
        public init(label: String, value: Double, detail: String? = nil, tone: CardTone) {
            self.label = label
            self.value = value
            self.detail = detail
            self.tone = tone
        }
    }

    public let title: String
    public let unit: String
    public let parts: [Part]
    public let note: String?

    public init(title: String, unit: String, parts: [Part], note: String? = nil) {
        self.title = title
        self.unit = unit
        self.parts = parts
        self.note = note
    }
}

/// Ein Wert auf einer Skala mit benannten Bereichen.
public struct ScaleCard: Codable, Hashable, Sendable {
    public struct Zone: Codable, Hashable, Sendable {
        public let label: String
        public let from: Double
        public let to: Double
        public let tone: CardTone
        public init(label: String, from: Double, to: Double, tone: CardTone) {
            self.label = label
            self.from = from
            self.to = to
            self.tone = tone
        }
    }

    public struct Marker: Codable, Hashable, Sendable {
        public let label: String
        public let value: Double
        public init(label: String, value: Double) { self.label = label; self.value = value }
    }

    public let title: String
    public let unit: String
    public let zones: [Zone]
    public let markers: [Marker]
    public let note: String?

    public init(title: String, unit: String, zones: [Zone], markers: [Marker], note: String? = nil) {
        self.title = title
        self.unit = unit
        self.zones = zones
        self.markers = markers
        self.note = note
    }
}

public struct StatsCard: Codable, Hashable, Sendable {
    public struct Stat: Codable, Hashable, Sendable {
        public let label: String
        public let value: String
        public let detail: String?
        public let tone: CardTone
        public init(label: String, value: String, detail: String? = nil, tone: CardTone) {
            self.label = label
            self.value = value
            self.detail = detail
            self.tone = tone
        }
    }

    public let title: String
    public let stats: [Stat]
    public init(title: String, stats: [Stat]) { self.title = title; self.stats = stats }
}

/// Ablauf oder Plan: nummerierte Schritte, bei einem Plan mit Zeitangabe.
public struct StepsCardData: Codable, Hashable, Sendable {
    public struct Step: Codable, Hashable, Sendable {
        public let when: String?
        public let title: String
        public let detail: String?
        public let tone: CardTone
        public init(when: String? = nil, title: String, detail: String? = nil, tone: CardTone) {
            self.when = when
            self.title = title
            self.detail = detail
            self.tone = tone
        }
    }

    public let title: String
    public let steps: [Step]
    public init(title: String, steps: [Step]) { self.title = title; self.steps = steps }
}

public struct WeatherCard: Codable, Hashable, Sendable {
    public struct Hour: Codable, Hashable, Sendable {
        /// Ortszeit am Zielort, „YYYY-MM-DDTHH:MM“.
        public let time: String
        public let temperature: Double
        public let rainChance: Double?
        public let code: Int
        public let wind: Double?
    }

    public struct Day: Codable, Hashable, Sendable {
        public let date: String
        public let low: Double
        public let high: Double
        public let rainChance: Double?
        public let rain: Double?
        public let code: Int
        public let uv: Double?
        public let sunrise: String?
        public let sunset: String?
    }

    /// Leer, wenn es das Wetter am Standort ist.
    public let place: String
    public let temperature: Double
    public let feelsLike: Double?
    public let wind: Double?
    public let code: Int
    public let hours: [Hour]
    public let days: [Day]
}

/// Bestätigung nach dem Eintragen, mit neuen Bestwerten.
public struct WorkoutCard: Codable, Hashable, Sendable {
    public enum Change: String, Codable, Sendable { case added, updated }
    public let workout: LoggedWorkout
    public let change: Change
    public let records: [TrainingRecord]

    public init(workout: LoggedWorkout, change: Change, records: [TrainingRecord]) {
        self.workout = workout
        self.change = change
        self.records = records
    }
}

/// Bestätigung nach dem Eintragen von Essen, mit dem Stand des Tages.
public struct FoodCard: Codable, Hashable, Sendable {
    public let entries: [FoodEntry]
    public let change: WorkoutCard.Change
    public let dayTotal: Nutrients
    public let goals: Nutrients

    public init(entries: [FoodEntry], change: WorkoutCard.Change, dayTotal: Nutrients, goals: Nutrients) {
        self.entries = entries
        self.change = change
        self.dayTotal = dayTotal
        self.goals = goals
    }
}
