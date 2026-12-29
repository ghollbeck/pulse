import SwiftUI
import Charts

/// Zeitspanne, die im Tagesverlauf hinterlegt wird (Schlaf, Aktivität).
struct VitalsSpan: Identifiable {
    let start: Date
    let end: Date
    let color: Color
    var id: Date { start }
}

/// Einziges Diagramm für alle Verläufe innerhalb eines Tages (Skala 0–100).
struct VitalsIntradayChart: View {
    enum Style {
        case area
        /// Ein Balken je 5 Minuten, Farbe nach Wert.
        case bars((Double) -> Color)
    }

    let points: [SeriesPoint]
    let window: DateInterval
    let color: Color
    var style: Style = .area
    var spans: [VitalsSpan] = []
    var height: CGFloat = 150
    /// Auf Karten, die als Ganzes antippbar sind, würde Scrubben stören.
    var interactive = true

    @State private var selectedDate: Date?

    var body: some View {
        if interactive {
            chart.chartXSelection(value: $selectedDate)
        } else {
            chart
        }
    }

    private var chart: some View {
        Chart {
            ForEach(spans) { span in
                RectangleMark(
                    xStart: .value("Beginn", span.start), xEnd: .value("Ende", span.end),
                    yStart: .value("unten", 0), yEnd: .value("oben", 100)
                )
                .foregroundStyle(span.color.opacity(0.12))
            }
            switch style {
            case .area: areaMarks
            case .bars(let colorFor): barMarks(colorFor)
            }
            if let hit = selectedDate.flatMap({ IntradaySeries.nearest(points, to: $0, within: 600) }) {
                RuleMark(x: .value("Zeit", hit.t))
                    .foregroundStyle(Theme.textSecondary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ChartCallout(title: Fmt.clock(hit.t), value: VitalFormat.whole(hit.value))
                    }
            }
        }
        .chartXScale(domain: window.start...window.end, range: .plotDimension(padding: 0))
        .chartYScale(domain: 0...100, range: .plotDimension(padding: 0))
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(Fmt.clock(date)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 25, 50, 75, 100]) { _ in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel().foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.language == .de ? "Tagesverlauf" : "Course of the day")
        .accessibilityValue(accessibilitySummary)
    }

    @ChartContentBuilder
    private var areaMarks: some ChartContent {
        ForEach(points) { point in
            AreaMark(
                x: .value("Zeit", point.t),
                yStart: .value("Basis", 0),
                yEnd: .value("Wert", point.value),
                series: .value("Abschnitt", point.segment)
            )
            .foregroundStyle(LinearGradient(
                colors: [color.opacity(0.38), color.opacity(0.04)],
                startPoint: .top, endPoint: .bottom
            ))
            LineMark(
                x: .value("Zeit", point.t),
                y: .value("Wert", point.value),
                series: .value("Abschnitt", point.segment)
            )
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        if let last = points.last {
            PointMark(x: .value("Zeit", last.t), y: .value("Wert", last.value))
                .foregroundStyle(color)
                .symbolSize(50)
        }
    }

    private func barMarks(_ colorFor: @escaping (Double) -> Color) -> some ChartContent {
        ForEach(points) { point in
            RectangleMark(
                xStart: .value("Beginn", point.t),
                xEnd: .value("Ende", point.t.addingTimeInterval(270)),
                yStart: .value("unten", 0),
                yEnd: .value("Wert", max(2, point.value))
            )
            .foregroundStyle(colorFor(point.value))
        }
    }

    private var accessibilitySummary: String {
        guard let last = points.last, let summary = SeriesSummary(points.map(\.value)) else { return "" }
        let (a, b, c) = (VitalFormat.whole(last.value), VitalFormat.whole(summary.min), VitalFormat.whole(summary.max))
        return Fmt.language == .de
            ? "Zuletzt \(a) um \(Fmt.clock(last.t)) Uhr, zwischen \(b) und \(c)"
            : "Latest \(a) at \(Fmt.clock(last.t)), between \(b) and \(c)"
    }
}

private struct ChartCallout: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Theme.textSecondary)
            Text(value).fontWeight(.semibold).foregroundStyle(Theme.textPrimary)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardElevated))
    }
}

// MARK: - Aufbereitung

extension VitalsDay {
    /// Der ganze Kalendertag, damit Kurven verschiedener Tage vergleichbar sind.
    var dayWindow: DateInterval? {
        guard let start = DayKey.date(from: dateKey),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return nil }
        return DateInterval(start: start, end: end)
    }

    var batteryPoints: [SeriesPoint] {
        IntradaySeries.points(curve.map { (t: $0.t, value: $0.battery) }, maxGap: 900)
    }

    var stressPoints: [SeriesPoint] {
        IntradaySeries.points(curve.compactMap { point in point.stress.map { (t: point.t, value: $0) } }, maxGap: 900)
    }

    func spans(_ state: VitalsActivityState, color: Color) -> [VitalsSpan] {
        var result: [VitalsSpan] = []
        var start: Date?
        var end = Date.distantPast
        for point in curve where point.state == state {
            if let open = start, point.t.timeIntervalSince(end) > 60 {
                result.append(VitalsSpan(start: open, end: end, color: color))
                start = nil
            }
            if start == nil { start = point.t }
            end = point.t.addingTimeInterval(300)
        }
        if let start { result.append(VitalsSpan(start: start, end: end, color: color)) }
        return result
    }
}

// MARK: - Zahlen

/// Formatierung ohne Absturz: `Int(NaN)` bricht ab.
enum VitalFormat {
    static func whole(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        return "\(Int(Stats.clamp(value, -1e9, 1e9).rounded()))"
    }

    static func decimal(_ value: Double, _ digits: Int = 1) -> String {
        guard value.isFinite else { return "–" }
        return String(format: "%.\(digits)f", locale: Locale(identifier: Fmt.language.localeIdentifier), value)
    }

    /// Große Werte ganz, kleine mit einer Nachkommastelle.
    static func compact(_ value: Double) -> String {
        abs(value) >= 100 || value == value.rounded() ? whole(value) : decimal(value)
    }

    static func duration(_ minutes: Double) -> String {
        guard minutes.isFinite else { return "–" }
        return minutes < 60 ? "\(whole(minutes)) min" : "\(Fmt.hm(minutes)) h"
    }
}
