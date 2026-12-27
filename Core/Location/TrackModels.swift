import Foundation

/// Ein aufgezeichneter GPS-Punkt.
public struct TrackPoint: Hashable, Sendable {
    public var t: Date
    public var lat: Double
    public var lon: Double
    /// Horizontale Genauigkeit in Metern.
    public var accuracy: Double
    /// Vom GPS gemessene Geschwindigkeit in m/s, falls gültig.
    public var speed: Double?

    public init(t: Date, lat: Double, lon: Double, accuracy: Double, speed: Double? = nil) {
        self.t = t
        self.lat = lat
        self.lon = lon
        self.accuracy = accuracy
        self.speed = speed
    }
}

/// Wonach die Karte eingefärbt wird.
public enum TrackMetric: String, CaseIterable, Sendable {
    case pulse
    case pace
}

/// Aufbereiteter Punkt: geglättete Geschwindigkeit, zugeordneter Puls.
public struct TrackSample: Hashable, Sendable {
    public var t: Date
    public var lat: Double
    public var lon: Double
    public var speed: Double // m/s, geglättet
    public var bpm: Double?  // nil = Uhr nicht getragen / noch nicht synchronisiert

    public init(t: Date, lat: Double, lon: Double, speed: Double, bpm: Double?) {
        self.t = t
        self.lat = lat
        self.lon = lon
        self.speed = speed
        self.bpm = bpm
    }
}

/// Zusammenhängendes Wegstück ohne Aufzeichnungslücke.
public struct TrackRun: Hashable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case onFoot
        /// Auto, Bahn, Rad: zählt nicht zu Tempo und Gehstrecke.
        case transport
    }

    public var kind: Kind
    public var samples: [TrackSample] // chronologisch, mindestens 2

    public var id: Date { samples.first?.t ?? .distantPast }

    public init(kind: Kind, samples: [TrackSample]) {
        self.kind = kind
        self.samples = samples
    }
}

/// Aufenthalt an einem Ort (Zuhause, Büro, Café …).
public struct TrackStay: Hashable, Identifiable, Sendable {
    public var lat: Double
    public var lon: Double
    public var start: Date
    public var end: Date
    /// Mittlerer Puls während des Aufenthalts.
    public var bpm: Double?

    public var id: Date { start }
    public var minutes: Double { max(0, end.timeIntervalSince(start) / 60) }

    public init(lat: Double, lon: Double, start: Date, end: Date, bpm: Double?) {
        self.lat = lat
        self.lon = lon
        self.start = start
        self.end = end
        self.bpm = bpm
    }
}

/// Fertig ausgewerteter Tag für die Karte.
public struct TrackDay: Hashable, Identifiable, Sendable {
    public var dayKey: String
    public var runs: [TrackRun]
    public var stays: [TrackStay]
    /// Nur zu Fuß, in Metern.
    public var distance: Double
    /// Nur zu Fuß und in Bewegung, in Sekunden.
    public var movingTime: TimeInterval

    public var id: String { dayKey }
    public var isEmpty: Bool { runs.isEmpty && stays.isEmpty }

    public init(dayKey: String, runs: [TrackRun], stays: [TrackStay], distance: Double, movingTime: TimeInterval) {
        self.dayKey = dayKey
        self.runs = runs
        self.stays = stays
        self.distance = distance
        self.movingTime = movingTime
    }
}
