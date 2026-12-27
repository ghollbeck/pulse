import Foundation

/// Kennzahlen einer Messreihe innerhalb eines Zeitfensters.
public struct SeriesSummary: Equatable, Sendable {
    public let min: Double
    public let max: Double
    public let mean: Double
    public let count: Int

    public init?(_ values: [Double]) {
        guard let lowest = values.min(), let highest = values.max() else { return nil }
        self.min = lowest
        self.max = highest
        self.mean = Stats.mean(values)
        self.count = values.count
    }
}

/// Ein Diagrammpunkt mit Abschnittsnummer: Punkte verschiedener Abschnitte
/// werden nicht verbunden (Uhr abgelegt, verworfene HRV-Fenster).
public struct SeriesPoint: Hashable, Identifiable, Sendable {
    public let t: Date
    public let value: Double
    public let segment: Int

    public var id: Date { t }

    public init(t: Date, value: Double, segment: Int) {
        self.t = t
        self.value = value
        self.segment = segment
    }
}

/// Aufbereitung der Verlaufsreihen (Puls über 12/24 h, HRV über die Nacht).
public enum IntradaySeries {
    /// Fenster der letzten `hours` Stunden. Für heute endet es jetzt, für
    /// vergangene Tage um Mitternacht am Tagesende.
    public static func window(dayKey: String, hours: Int, now: Date = Date()) -> DateInterval? {
        guard hours > 0,
              let dayStart = DayKey.date(from: dayKey),
              let dayEnd = DayKey.date(from: DayKey.addDays(dayKey, 1)),
              now > dayStart else { return nil }
        let end = Swift.min(dayEnd, now)
        return DateInterval(start: end.addingTimeInterval(-Double(hours) * 3600), end: end)
    }

    /// Puls-Samples im Fenster, auch über Mitternacht hinweg, chronologisch.
    public static func heartRate(days: [String: DayRecord], in window: DateInterval) -> [HRSample] {
        DayKey.keys(from: DayKey.string(from: window.start), to: DayKey.string(from: window.end))
            .flatMap { days[$0]?.hrSamples ?? [] }
            .filter { $0.t >= window.start && $0.t <= window.end }
            .sorted { $0.t < $1.t }
    }

    /// Alle HRV-Fenster des Hauptschlafs. Ohne Schlaf-Session: alle Messwerte
    /// der Nacht.
    public static func nightHRV(_ record: DayRecord) -> [HRVSample] {
        let samples = (record.hrvSamples ?? []).sorted { $0.t < $1.t }
        guard let sleep = record.mainSleep else { return samples }
        // Der Zeitstempel ist der Beginn des 5-min-Fensters und kann knapp
        // vor dem Einschlafzeitpunkt liegen.
        let start = sleep.start.addingTimeInterval(-5 * 60)
        return samples.filter { $0.t >= start && $0.t <= sleep.end }
    }

    /// Teilt eine chronologische Reihe an Lücken größer als `maxGap`.
    public static func points(_ samples: [(t: Date, value: Double)], maxGap: TimeInterval) -> [SeriesPoint] {
        var segment = 0
        var previous: Date?
        return samples.map { sample in
            if let previous, sample.t.timeIntervalSince(previous) > maxGap { segment += 1 }
            previous = sample.t
            return SeriesPoint(t: sample.t, value: sample.value, segment: segment)
        }
    }

    /// Nächstgelegener Punkt zur Ableseposition; nil, wenn dort eine Lücke ist.
    public static func nearest(_ points: [SeriesPoint], to time: Date, within tolerance: TimeInterval) -> SeriesPoint? {
        guard let hit = points.min(by: {
            abs($0.t.timeIntervalSince(time)) < abs($1.t.timeIntervalSince(time))
        }), abs(hit.t.timeIntervalSince(time)) <= tolerance else { return nil }
        return hit
    }
}
