import Foundation

/// Sichtbares Zeitfenster eines Diagramms (Sekunden seit Referenzdatum).
public struct ChartWindow: Equatable, Sendable {
    public var start: Double
    public var span: Double
    public var end: Double { start + span }

    public init(start: Double, span: Double) {
        self.start = start
        self.span = span
    }

    /// Zoomt um `factor` (> 1 vergrößert); der Zeitpunkt an `anchor` (0…1) bleibt stehen.
    public func zoomed(by factor: Double, anchor: Double, spans: ClosedRange<Double>) -> ChartWindow {
        guard factor.isFinite, factor > 0 else { return self }
        let next = Stats.clamp(span / factor, spans.lowerBound, spans.upperBound)
        return ChartWindow(start: start + (span - next) * anchor, span: next)
    }

    /// Schiebt das Fenster in die Grenzen. Ist es breiter, liegt es rechts an.
    public func clamped(to bounds: ClosedRange<Double>) -> ChartWindow {
        guard span < bounds.upperBound - bounds.lowerBound else {
            return ChartWindow(start: bounds.upperBound - span, span: span)
        }
        return ChartWindow(start: Stats.clamp(start, bounds.lowerBound, bounds.upperBound - span), span: span)
    }

    /// Zwischenbild einer Zoomfahrt: Breite logarithmisch, und zwar um den
    /// Zeitpunkt, der in beiden Fenstern an derselben Stelle liegt.
    public static func interpolate(_ a: ChartWindow, _ b: ChartWindow, _ p: Double) -> ChartWindow {
        guard a.span > 0, b.span > 0 else { return b }
        if abs(log(b.span / a.span)) < 1e-4 {
            return ChartWindow(start: a.start + (b.start - a.start) * p, span: a.span + (b.span - a.span) * p)
        }
        let span = exp(log(a.span) + (log(b.span) - log(a.span)) * p)
        let progress = (span - a.span) / (b.span - a.span)
        return ChartWindow(start: a.start + (b.start - a.start) * progress, span: span)
    }
}

/// Zoomstufen der Auswahl über den Diagrammen.
public enum ChartLevel: String, CaseIterable, Identifiable, Sendable {
    case halfDay, day, week, month, quarter, year

    public var id: String { rawValue }

    public var span: Double {
        switch self {
        case .halfDay: return 12 * ChartMath.hour
        case .day: return ChartMath.day
        case .week: return 7 * ChartMath.day
        case .month: return 30 * ChartMath.day
        case .quarter: return 91 * ChartMath.day
        case .year: return 365 * ChartMath.day
        }
    }

    /// Stufe, die einer Fensterbreite am nächsten liegt.
    public static func nearest(to span: Double) -> ChartLevel {
        allCases.min { abs(log($0.span / max(span, 1))) < abs(log($1.span / max(span, 1))) } ?? .month
    }
}

// MARK: - Zeitachse

public struct ChartTick: Equatable, Sendable {
    public enum Kind: Int, Comparable, Sendable {
        case year, month, week, day, hour
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public let x: Double
    public let kind: Kind
    /// Abstand der Marken dieser Stufe in Sekunden, bestimmt die Einblendung.
    public let spacing: Double

    public init(x: Double, kind: Kind, spacing: Double) {
        self.x = x
        self.kind = kind
        self.spacing = spacing
    }
}

public enum ChartTicks {
    /// Achsenmarken von grob nach fein. Feinere Stufen erscheinen erst, wenn sie
    /// mindestens `minSpacing` Sekunden auseinanderliegen. Alles läuft über den
    /// Kalender, damit Zeitumstellungen keine Marken verschieben.
    public static func ticks(from start: Double, to end: Double, minSpacing: Double, calendar base: Calendar = .current) -> [ChartTick] {
        guard end > start, end - start < 20 * 366 * ChartMath.day else { return [] }
        var calendar = base
        calendar.firstWeekday = 2
        var result: [ChartTick] = []
        var seen = Set<Int>()

        func add(_ date: Date, _ kind: ChartTick.Kind, _ spacing: Double) {
            let x = date.timeIntervalSinceReferenceDate
            guard x >= start, x <= end, seen.insert(Int(x)).inserted else { return }
            result.append(ChartTick(x: x, kind: kind, spacing: spacing))
        }

        func walk(_ component: Calendar.Component, _ step: Int, _ kind: ChartTick.Kind, _ spacing: Double) {
            guard spacing >= minSpacing else { return }
            let first = Date(timeIntervalSinceReferenceDate: start)
            guard var date = calendar.dateInterval(of: component, for: first)?.start else { return }
            while date.timeIntervalSinceReferenceDate <= end {
                add(date, kind, spacing)
                guard let next = calendar.date(byAdding: component, value: step, to: date), next > date else { return }
                date = next
            }
        }

        walk(.year, 1, .year, 365 * ChartMath.day)
        // Quartalsanfänge zuerst: auf ein Jahr passen nicht alle Monatsnamen.
        if 91 * ChartMath.day >= minSpacing,
           var month = calendar.dateInterval(of: .month, for: Date(timeIntervalSinceReferenceDate: start))?.start {
            while month.timeIntervalSinceReferenceDate <= end {
                if calendar.component(.month, from: month) % 3 == 1 { add(month, .month, 91 * ChartMath.day) }
                guard let next = calendar.date(byAdding: .month, value: 1, to: month), next > month else { break }
                month = next
            }
        }
        walk(.month, 1, .month, 30 * ChartMath.day)
        walk(.weekOfYear, 1, .week, 7 * ChartMath.day)
        walk(.day, 1, .day, ChartMath.day)

        for hours in [12, 6, 3, 1] where Double(hours) * ChartMath.hour >= minSpacing {
            guard var midnight = calendar.dateInterval(of: .day, for: Date(timeIntervalSinceReferenceDate: start))?.start else { break }
            while midnight.timeIntervalSinceReferenceDate <= end {
                for hour in stride(from: hours, to: 24, by: hours) {
                    if let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: midnight) {
                        add(date, .hour, Double(hours) * ChartMath.hour)
                    }
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: midnight), next > midnight else { break }
                midnight = next
            }
        }
        return result
    }
}
