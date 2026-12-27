import SwiftUI
import Charts

// MARK: - HRV über die Nacht

/// Alle 5-min-RMSSD-Werte des Hauptschlafs, ungeglättet.
struct OvernightHRVCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionCard(model.loc("HRV über die Nacht", "HRV through the night")) {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        let record = model.selectedRecord
        let samples = record.map { IntradaySeries.nightHRV($0) } ?? []

        if let summary = SeriesSummary(samples.map(\.rmssd)) {
            OvernightHRVChart(
                samples: samples,
                summary: summary,
                nightly: record?.hrvRmssd,
                sleep: record?.mainSleep
            )
        } else if let nightly = record?.hrvRmssd {
            VStack(alignment: .leading, spacing: 6) {
                OvernightHRVReading(
                    value: nightly,
                    detail: model.loc("Nachtmittel", "nightly average")
                )
                EmptyDataHint(text: model.loc(
                    "Für diese Nacht ist nur der Nachtwert verfügbar, kein Verlauf.",
                    "Only the nightly value is available for this night, no detailed readings."
                ))
            }
        } else {
            EmptyDataHint(text: model.loc(
                "Keine HRV für diese Nacht erfasst.",
                "No HRV recorded for this night."
            ))
        }
    }
}

// MARK: - Ablese-Zeile

/// Feste Höhe, damit beim Scrubben nichts springt.
private struct OvernightHRVReading: View {
    let value: Double?
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let value {
                Text("\(Int(value.rounded())) ms")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(Theme.teal)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(height: 26)
    }
}

// MARK: - Diagramm

private struct OvernightHRVBand: Identifiable {
    let id: Int
    let stage: SleepStage
    let start: Date
    let end: Date
}

private struct OvernightHRVChart: View {
    @Environment(AppModel.self) private var model

    let samples: [HRVSample] // chronologisch, nicht leer
    let summary: SeriesSummary
    let nightly: Double?
    let sleep: SleepSession?

    @State private var selectedTime: Date?

    private var points: [SeriesPoint] {
        IntradaySeries.points(samples.map { (t: $0.t, value: $0.rmssd) }, maxGap: 11 * 60)
    }

    /// Hauptschlaf, erweitert um alle Messwerte; nie mit Breite null.
    private var xDomain: ClosedRange<Date> {
        var dates = samples.map(\.t)
        if let sleep {
            dates.append(sleep.start)
            dates.append(sleep.end)
        }
        let lower = dates.min() ?? Date()
        let upper = dates.max() ?? lower
        guard upper.timeIntervalSince(lower) >= 60 else {
            return lower.addingTimeInterval(-15 * 60)...upper.addingTimeInterval(15 * 60)
        }
        return lower...upper
    }

    private var yDomain: ClosedRange<Double> {
        let lowest = min(summary.min, nightly ?? summary.min)
        let highest = max(summary.max, nightly ?? summary.max)
        return max(0, lowest - 8)...(highest + 10)
    }

    private var bands: [OvernightHRVBand] {
        let domain = xDomain
        return (sleep?.stages ?? []).enumerated().compactMap { index, span in
            let start = max(span.start, domain.lowerBound)
            let end = min(span.end, domain.upperBound)
            guard span.stage != .unknown, end > start else { return nil }
            return OvernightHRVBand(id: index, stage: span.stage, start: start, end: end)
        }
    }

    private func stage(at time: Date) -> SleepStage? {
        sleep?.stages.first { $0.start <= time && time < $0.end }?.stage
    }

    var body: some View {
        let points = self.points
        let bands = self.bands
        let selected = selectedTime.flatMap {
            IntradaySeries.nearest(points, to: $0, within: 5 * 60)
        }

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                reading(selected)
                chart(points: points, bands: bands, selected: selected)
                legend(bands)
                    .padding(.top, 2)
            }

            HStack(alignment: .top) {
                StatCell(label: "Min", value: ms(summary.min))
                StatCell(label: model.loc("Mittel", "Average"), value: ms(summary.mean), color: Theme.teal)
                StatCell(label: "Max", value: ms(summary.max))
                StatCell(label: model.loc("Messwerte", "Readings"), value: "\(summary.count)")
            }

            Text(model.loc(
                "Ein RMSSD-Wert pro 5 Minuten Schlaf. Lücken sind Zeitfenster mit zu viel Bewegung.",
                "One RMSSD value per 5 minutes of sleep. Gaps are windows with too much movement."
            ))
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Ablesung

    @ViewBuilder
    private func reading(_ selected: SeriesPoint?) -> some View {
        if let selected {
            OvernightHRVReading(value: selected.value, detail: detail(for: selected))
        } else if let selectedTime {
            OvernightHRVReading(
                value: nil,
                detail: model.loc("Keine Messung", "No reading") + " · " + clock(selectedTime)
            )
        } else {
            OvernightHRVReading(
                value: nightly ?? summary.mean,
                detail: model.loc("Nachtmittel", "nightly average")
            )
        }
    }

    private func detail(for point: SeriesPoint) -> String {
        guard let stage = stage(at: point.t), stage != .unknown else { return clock(point.t) }
        return clock(point.t) + " · " + Theme.stageName(stage)
    }

    private func clock(_ date: Date) -> String {
        Fmt.clock(date) + model.loc(" Uhr", "")
    }

    private func ms(_ value: Double) -> String {
        "\(Int(value.rounded())) ms"
    }

    // MARK: Chart

    private func chart(points: [SeriesPoint], bands: [OvernightHRVBand], selected: SeriesPoint?) -> some View {
        let yRange = yDomain

        return Chart {
            bandMarks(bands, yRange: yRange)
            averageMark
            curveMarks(points)
            selectionMarks(selected)
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: yRange)
        .chartXSelection(value: $selectedTime)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(Fmt.clock(date))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .chartYAxis { defaultYAxis() }
        .frame(height: 190)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.loc("HRV-Verlauf über die Nacht", "HRV through the night"))
        .accessibilityValue(accessibilitySummary)
    }

    @ChartContentBuilder
    private func bandMarks(_ bands: [OvernightHRVBand], yRange: ClosedRange<Double>) -> some ChartContent {
        ForEach(bands) { band in
            RectangleMark(
                xStart: .value("Beginn", band.start),
                xEnd: .value("Ende", band.end),
                yStart: .value("unten", yRange.lowerBound),
                yEnd: .value("oben", yRange.upperBound)
            )
            .foregroundStyle(Theme.stageColor(band.stage).opacity(0.13))
        }
    }

    @ChartContentBuilder
    private var averageMark: some ChartContent {
        if let nightly {
            RuleMark(y: .value("Nachtmittel", nightly))
                .foregroundStyle(Theme.textPrimary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }

    @ChartContentBuilder
    private func curveMarks(_ points: [SeriesPoint]) -> some ChartContent {
        ForEach(points) { point in
            LineMark(
                x: .value("Zeit", point.t),
                y: .value("HRV", point.value),
                series: .value("Abschnitt", point.segment)
            )
            .foregroundStyle(Theme.teal)
            .interpolationMethod(.linear)
            .lineStyle(StrokeStyle(lineWidth: 1.4))
        }
        ForEach(points) { point in
            PointMark(
                x: .value("Zeit", point.t),
                y: .value("HRV", point.value)
            )
            .foregroundStyle(Theme.teal)
            .symbolSize(12)
        }
    }

    @ChartContentBuilder
    private func selectionMarks(_ selected: SeriesPoint?) -> some ChartContent {
        if let selected {
            RuleMark(x: .value("Zeit", selected.t))
                .foregroundStyle(Theme.textSecondary.opacity(0.45))
                .lineStyle(StrokeStyle(lineWidth: 1))
            PointMark(
                x: .value("Zeit", selected.t),
                y: .value("HRV", selected.value)
            )
            .foregroundStyle(Theme.teal)
            .symbolSize(70)
        }
    }

    private var accessibilitySummary: String {
        let average = Int((nightly ?? summary.mean).rounded())
        let lowest = Int(summary.min.rounded())
        let highest = Int(summary.max.rounded())
        return model.loc(
            "Nachtmittel \(average) Millisekunden, Minimum \(lowest), Maximum \(highest), \(summary.count) Messwerte",
            "Nightly average \(average) milliseconds, minimum \(lowest), maximum \(highest), \(summary.count) readings"
        )
    }

    // MARK: Legende

    @ViewBuilder
    private func legend(_ bands: [OvernightHRVBand]) -> some View {
        let present = Set(bands.map(\.stage))
        let stages = [SleepStage.awake, .rem, .light, .deep].filter { present.contains($0) }

        HStack(spacing: 10) {
            ForEach(stages, id: \.self) { stage in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.stageColor(stage).opacity(0.45))
                        .frame(width: 9, height: 9)
                    Text(Theme.stageName(stage))
                }
            }
            if nightly != nil {
                HStack(spacing: 4) {
                    HStack(spacing: 2) {
                        Capsule().frame(width: 5, height: 1.5)
                        Capsule().frame(width: 5, height: 1.5)
                    }
                    Text(model.loc("Nachtmittel", "Nightly avg"))
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityHidden(true)
    }
}
