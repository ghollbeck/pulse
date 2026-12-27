import SwiftUI
import Charts
import Observation

/// Herzfrequenz der letzten 12 oder 24 Stunden in voller Minutenauflösung.
struct HeartRateCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("heartRate.windowHours") private var windowHours = 24

    var body: some View {
        let hours = windowHours == 12 ? 12 : 24
        let window = IntradaySeries.window(dayKey: model.selectedDayKey, hours: hours)
        let data = window.flatMap {
            HeartRateSeriesData(
                samples: IntradaySeries.heartRate(days: model.store.days, in: $0),
                window: $0,
                tickHours: hours == 12 ? 3 : 6
            )
        }

        SectionCard(model.loc("Herzfrequenz", "Heart rate")) {
            VStack(alignment: .leading, spacing: 12) {
                Picker(model.loc("Zeitraum", "Time range"), selection: $windowHours) {
                    Text("12 h").tag(12)
                    Text("24 h").tag(24)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if let window {
                    Text(rangeText(window))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }

                if let data {
                    HeartRateContent(data: data)
                } else {
                    EmptyDataHint(text: model.loc(
                        "Keine Herzfrequenzdaten in diesem Zeitraum.",
                        "No heart rate data in this time range."
                    ))
                }
            }
        }
    }

    /// Mit Datum, weil Beginn und Ende bei 24 h dieselbe Uhrzeit haben.
    private func rangeText(_ window: DateInterval) -> String {
        [window.start, window.end]
            .map { "\(Fmt.dayShort(DayKey.string(from: $0))) \(Fmt.clock($0))" }
            .joined(separator: " – ")
    }
}

// MARK: - Aufbereitete Daten

struct HeartRateSeriesData: Equatable, Sendable {
    /// Ab dieser Lücke gilt die Uhr als abgelegt, die Linie wird unterbrochen.
    static let maxGap: TimeInterval = 10 * 60

    let window: DateInterval
    let points: [SeriesPoint]
    /// Abschnitte aus nur einem Punkt: ein LineMark allein wäre unsichtbar.
    let isolated: [SeriesPoint]
    let latest: SeriesPoint
    let summary: SeriesSummary
    let ticks: [Date]

    init?(samples: [HRSample], window: DateInterval, tickHours: Int) {
        let points = IntradaySeries.points(
            samples.map { (t: $0.t, value: $0.bpm) },
            maxGap: Self.maxGap
        )
        guard let latest = points.last,
              let summary = SeriesSummary(points.map(\.value)) else { return nil }
        self.window = window
        self.points = points
        self.latest = latest
        self.summary = summary
        self.isolated = Dictionary(grouping: points, by: \.segment)
            .values
            .compactMap { $0.count == 1 ? $0.first : nil }
            .sorted { $0.t < $1.t }
        self.ticks = Self.ticks(in: window, every: tickHours)
    }

    var xDomain: ClosedRange<Date> { window.start...window.end }
    var yDomain: ClosedRange<Double> { (summary.min - 8)...(summary.max + 12) }

    /// Nächstgelegener Messpunkt; nil innerhalb einer Lücke.
    func point(at time: Date) -> SeriesPoint? {
        IntradaySeries.nearest(points, to: time, within: Self.maxGap / 2)
    }

    /// Achsenmarken auf vollen Uhrzeiten (0, 3, 6 … bzw. 0, 6, 12 …).
    private static func ticks(in window: DateInterval, every step: Int) -> [Date] {
        let calendar = Calendar.current
        guard var tick = calendar.dateInterval(of: .hour, for: window.start)?.start else { return [] }
        var result: [Date] = []
        while tick <= window.end {
            if tick >= window.start, calendar.component(.hour, from: tick) % step == 0 {
                result.append(tick)
            }
            tick = tick.addingTimeInterval(3600)
        }
        return result
    }
}

/// Ableseposition. Als eigenes Objekt, damit beim Scrubben nur Ablesezeile
/// und Markierung neu gezeichnet werden, nicht die Linie.
@Observable
final class HeartRateSelection {
    var time: Date?
}

// MARK: - Inhalt

private struct HeartRateContent: View {
    @Environment(AppModel.self) private var model
    let data: HeartRateSeriesData
    @State private var selection = HeartRateSelection()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeartRateReadout(data: data, selection: selection)

            HeartRatePlot(data: data, selection: selection)
                .equatable()
                .frame(height: 180)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.loc("Herzfrequenz-Verlauf", "Heart rate chart"))
                .accessibilityValue(accessibilitySummary)

            HStack(alignment: .top, spacing: 12) {
                StatCell(label: model.loc("Minimum", "Minimum"), value: bpm(data.summary.min))
                StatCell(label: model.loc("Durchschnitt", "Average"), value: bpm(data.summary.mean))
                StatCell(label: model.loc("Maximum", "Maximum"), value: bpm(data.summary.max))
            }
        }
    }

    private var accessibilitySummary: String {
        let low = bpm(data.summary.min)
        let mean = bpm(data.summary.mean)
        let high = bpm(data.summary.max)
        let last = bpm(data.latest.value)
        let time = Fmt.clock(data.latest.t)
        return model.loc(
            "Zuletzt \(last) um \(time) Uhr. Minimum \(low), Durchschnitt \(mean), Maximum \(high).",
            "Latest \(last) at \(time). Minimum \(low), average \(mean), maximum \(high)."
        )
    }

    private func bpm(_ value: Double) -> String {
        "\(Int(value.rounded())) bpm"
    }
}

/// Ablesezeile: letzter Messwert, beim Scrubben der gewählte.
private struct HeartRateReadout: View {
    @Environment(AppModel.self) private var model
    let data: HeartRateSeriesData
    let selection: HeartRateSelection
    @ScaledMetric(relativeTo: .title) private var height: CGFloat = 36

    var body: some View {
        let selected = selection.time
        let point = selected.map { data.point(at: $0) } ?? data.latest
        let time = point?.t ?? selected ?? data.latest.t

        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(point.map { "\(Int($0.value.rounded()))" } ?? "–")
                .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.red)
            Text(caption(time: time, isLatest: selected == nil))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .frame(height: height)
        .accessibilityElement(children: .combine)
    }

    private func caption(time: Date, isLatest: Bool) -> String {
        let clock = Fmt.clock(time)
        return isLatest
            ? model.loc("bpm · zuletzt \(clock) Uhr", "bpm · latest \(clock)")
            : model.loc("bpm · \(clock) Uhr", "bpm · \(clock)")
    }
}

// MARK: - Diagramm

/// Statische Linie (bis zu 1441 Punkte). Liest `selection.time` bewusst nicht.
private struct HeartRatePlot: View, Equatable {
    let data: HeartRateSeriesData
    let selection: HeartRateSelection

    nonisolated static func == (lhs: HeartRatePlot, rhs: HeartRatePlot) -> Bool {
        lhs.data == rhs.data
    }

    var body: some View {
        Chart {
            ForEach(data.points) { point in
                LineMark(
                    x: .value("Zeit", point.t),
                    y: .value("Puls", point.value),
                    series: .value("Abschnitt", point.segment)
                )
                .foregroundStyle(Theme.red)
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            }
            ForEach(data.isolated) { point in
                PointMark(
                    x: .value("Zeit", point.t),
                    y: .value("Puls", point.value)
                )
                .foregroundStyle(Theme.red)
                .symbolSize(12)
            }
        }
        .chartXScale(domain: data.xDomain, range: .plotDimension(padding: 0))
        .chartYScale(domain: data.yDomain, range: .plotDimension(padding: 0))
        .chartXAxis {
            AxisMarks(values: data.ticks) { value in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(Fmt.clock(date))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .chartYAxis { defaultYAxis() }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame {
                    let frame = geo[anchor]
                    HeartRateScrubLayer(data: data, selection: selection)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
    }
}

/// Leichtes Diagramm mit denselben Skalen genau über der Plotfläche: nimmt die
/// Auswahl entgegen und zeichnet nur die Markierung.
private struct HeartRateScrubLayer: View {
    let data: HeartRateSeriesData
    @Bindable var selection: HeartRateSelection

    var body: some View {
        let hit = selection.time.flatMap { data.point(at: $0) }
        let ruleTime = selection.time.map { time in
            hit?.t ?? min(max(time, data.window.start), data.window.end)
        }

        Chart {
            // Unsichtbar: hält die Skalen auch ohne Auswahl aufgespannt.
            PointMark(
                x: .value("Zeit", data.latest.t),
                y: .value("Puls", data.latest.value)
            )
            .foregroundStyle(Color.clear)

            if let ruleTime {
                RuleMark(x: .value("Zeit", ruleTime))
                    .foregroundStyle(Theme.textSecondary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            if let hit {
                PointMark(
                    x: .value("Zeit", hit.t),
                    y: .value("Puls", hit.value)
                )
                .foregroundStyle(Theme.red)
                .symbolSize(70)
            }
        }
        .chartXScale(domain: data.xDomain, range: .plotDimension(padding: 0))
        .chartYScale(domain: data.yDomain, range: .plotDimension(padding: 0))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXSelection(value: $selection.time)
    }
}
