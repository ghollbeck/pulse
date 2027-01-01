import Foundation

/// Wie dicht eine Kennzahl gemessen wird. Entscheidet, was „12 h" zeigt.
public enum ChartRhythm: Sendable {
    /// Werte rund um die Uhr: die letzten 12 Stunden.
    case intraday
    /// Nur nachts gemessen: die 12 Stunden um die nächstgelegene Nacht.
    case nightly
    /// Ein Wert pro Tag: bleibt bei der Woche.
    case daily

    /// Fenster, das diese Kennzahl zeigt, wenn `window` gewünscht ist.
    /// `nights` sind die Mitten der Nächte in Sekunden seit Referenzdatum.
    public func window(for window: ChartWindow, nights: [Double] = []) -> ChartWindow {
        switch self {
        case .intraday:
            return window
        case .daily:
            let week = ChartLevel.week.span
            guard window.span < week else { return window }
            return ChartWindow(start: window.start + (window.span - week) / 2, span: week)
        case .nightly:
            let center = window.start + window.span / 2
            guard window.span < 2 * ChartMath.day,
                  let night = nights.min(by: { abs($0 - center) < abs($1 - center) }),
                  abs(night - center) < 1.5 * ChartMath.day else { return window }
            let span = ChartLevel.halfDay.span
            return ChartWindow(start: night - span / 2, span: span)
        }
    }
}

extension ChartLevel {
    /// Stufe, auf der ein Fenster liegt; nil dazwischen oder jenseits davon.
    public static func active(_ levels: [ChartLevel], span: Double) -> ChartLevel? {
        levels.first { abs(log(max(span, 1) / $0.span)) < log(1.5) }
    }
}
