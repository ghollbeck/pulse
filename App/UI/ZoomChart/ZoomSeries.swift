import SwiftUI

/// Eine Reihe im zoombaren Diagramm mit allen Detailstufen.
struct ZoomSeries: Identifiable {
    enum Style {
        case line(area: Bool)
        case dashed
        case bars
    }

    let id: String
    let name: String
    let color: Color
    var style: Style = .line(area: true)
    let lods: [ChartLOD]
    /// Farbe nach Wert, z. B. Ampel bei Recovery.
    var colorForValue: ((Double) -> Color)?
    /// Eigene Skala: für Begleitlinien, die nicht zur Achse gehören.
    var ownDomain: ClosedRange<Double>?
    var opacity: Double = 1
    var lineWidth: CGFloat = 2
    /// Spanne zwischen Min und Max als Fläche hinter der Linie
    var showsRange = false
    var format: (Double) -> String
    var showsInReadout = true
    /// Stufen, deren Werte sich im Fenster zusammenzählen statt mitteln, z. B. Mahlzeiten.
    var summed: Set<ChartLOD.Unit> = []
    /// Ab hier ist der Zeitraum noch nicht vorbei und drückt keinen Schnitt.
    var openFrom: Double?

    func isSum(for span: Double) -> Bool { dominant(for: span).map { summed.contains($0.unit) } ?? false }

    /// Stufe mit der größten Deckkraft; nil, wenn die Reihe hier unsichtbar ist.
    func dominant(for span: Double) -> ChartLOD? {
        let weights = ChartMath.weights(lods.map(\.maxSpan), span: span)
        guard let best = weights.indices.max(by: { weights[$0] < weights[$1] }), weights[best] > 0.05 else { return nil }
        return lods[best]
    }

    /// Die Reihe macht hier den Schlafphasen Platz und hat selbst keine Punkte.
    func isNight(for span: Double) -> Bool { dominant(for: span)?.points.isEmpty ?? false }

    func average(in window: ChartWindow) -> Double? {
        guard let lod = dominant(for: window.span) else { return nil }
        if lod.points.isEmpty {
            // Dann gilt der Tageswert dieser Nacht; sie zählt zum Tag des Aufwachens.
            return lods.first { $0.unit == .day }?.nearest(to: window.start + window.span / 2 + 3 * ChartMath.hour, tolerance: 0)?.mean
        }
        let points = lod.points[lod.visible(from: window.start, to: window.end)]
            .filter { $0.x >= window.start && $0.x <= window.end }
        guard !points.isEmpty else { return nil }
        if summed.contains(lod.unit) { return points.reduce(0) { $0 + $1.mean } }
        let closed = openFrom.map { limit in points.filter { $0.x < limit } } ?? points
        return Stats.mean((closed.isEmpty ? points : closed).map(\.mean))
    }

    func value(at time: Double, span: Double) -> Double? {
        guard let lod = dominant(for: span) else { return nil }
        return lod.nearest(to: time, tolerance: max(span * 0.02, 600))?.mean
    }
}

/// Farbige Zeitabschnitte: Schlafphasen als Hintergrund oder als Spuren.
struct ZoomSpan {
    let x0: Double
    let x1: Double
    let stage: SleepStage
}

/// Termin im Diagramm.
struct ZoomEvent: Identifiable, Equatable {
    let id: String
    let title: String
    /// Kurzer Name über dem Diagramm, z. B. „Interview"
    let label: String
    let labelWidth: CGFloat
    let importance: Int
    let x0: Double
    let x1: Double
    let level: EventImpact.Level?

    var x: Double { (x0 + x1) / 2 }

    static let labelFont = UIFont.systemFont(ofSize: 11, weight: .semibold)

    /// Breite einmal vorab messen; beim Zoomen wird bis zu 120-mal pro Sekunde gezeichnet.
    static func width(_ label: String) -> CGFloat {
        (label as NSString).size(withAttributes: [.font: labelFont]).width.rounded(.up) + 14
    }

    var color: Color {
        switch level {
        case .high: return Theme.red
        case .raised: return Theme.orange
        case .calm: return Theme.green
        case nil: return Theme.textSecondary
        }
    }
}

/// Hinterlegter Zeitraum in freier Farbe, z. B. Schlaf und Aktivität.
struct ZoomShade {
    let x0: Double
    let x1: Double
    let color: Color
}

struct ZoomChartContent {
    enum Domain {
        case fixed(ClosedRange<Double>)
        /// Folgt den sichtbaren Werten, mindestens `minimum` hoch.
        case fitted(minimum: Double, floor: Double?)
    }

    var series: [ZoomSeries]
    var domain: Domain
    var axisFormat: (Double) -> String
    /// Schlafphasen, sichtbar bis zu dieser Fensterbreite
    var spans: [ZoomSpan] = []
    var spansAsLanes = false
    var stageName: (SleepStage) -> String = { _ in "" }
    var shades: [ZoomShade] = []
    var spanLimit = 2.6 * ChartMath.day
    /// Gewohnter Bereich als ruhiges Band
    var normalRange: ClosedRange<Double>?

    var isEmpty: Bool { series.allSatisfy { $0.lods.allSatisfy(\.points.isEmpty) } }

    func domain(for window: ChartWindow) -> ClosedRange<Double>? {
        switch domain {
        case .fixed(let range):
            return range
        case .fitted(let minimum, let floor):
            var lowest = Double.infinity
            var highest = -Double.infinity
            for item in series where item.ownDomain == nil {
                guard let lod = item.dominant(for: window.span) else { continue }
                let isBars: Bool
                if case .bars = item.style { isBars = true } else { isBars = false }
                for point in lod.points[lod.visible(from: window.start, to: window.end)] {
                    let useRange = item.showsRange
                    lowest = min(lowest, isBars ? 0 : (useRange ? point.lo : point.mean))
                    highest = max(highest, useRange ? point.hi : point.mean)
                }
            }
            guard lowest.isFinite, highest.isFinite else { return nil }
            if let normalRange {
                lowest = min(lowest, normalRange.lowerBound)
                highest = max(highest, normalRange.upperBound)
            }
            let missing = max(0, minimum - (highest - lowest)) / 2
            let padding = (highest - lowest + 2 * missing) * 0.1
            var low = lowest - missing - padding
            if let floor { low = max(floor, low) }
            return low...max(highest + missing + padding, low + 1e-6)
        }
    }
}
