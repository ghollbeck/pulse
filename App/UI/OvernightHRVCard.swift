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

private struct OvernightHRVChart: View {
    @Environment(AppModel.self) private var model

    let samples: [HRVSample] // chronologisch, nicht leer
    let summary: SeriesSummary
    let nightly: Double?
    let sleep: SleepSession?

    @State private var viewport: ZoomViewport?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                if let viewport {
                    ZoomChart(
                        content: content,
                        viewport: viewport,
                        height: 200,
                        accessibilityName: model.loc("HRV-Verlauf über die Nacht", "HRV through the night")
                    )
                }
                legend
            }

            HStack(alignment: .top) {
                StatCell(label: "Min", value: ms(summary.min))
                StatCell(label: model.loc("Nachtmittel", "Nightly avg"), value: ms(nightly ?? summary.mean), color: Theme.teal)
                StatCell(label: "Max", value: ms(summary.max))
                StatCell(label: model.loc("Verlauf", "Trend"), value: drift)
            }

            Text(model.loc(
                "Kräftige Linie: geglätteter Verlauf aus den Messwerten rundherum. Zart dahinter: ein RMSSD-Wert pro 5 Minuten Schlaf. Lücken sind Zeitfenster mit zu viel Bewegung.",
                "Bold line: smoothed curve from the surrounding readings. Faint behind it: one RMSSD value per 5 minutes of sleep. Gaps are windows with too much movement."
            ))
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if viewport == nil { place() } }
        .onChange(of: samples) { place() }
    }

    private func place() {
        var times = samples.map(\.t.timeIntervalSinceReferenceDate)
        if let sleep {
            times.append(sleep.start.timeIntervalSinceReferenceDate)
            times.append(sleep.end.timeIntervalSinceReferenceDate)
        }
        guard let first = times.min(), let last = times.max() else { return }
        let start = first - 600
        let end = max(last + 600, start + ChartMath.hour)
        viewport = ZoomViewport(span: end - start, bounds: start...end, spans: min(ChartMath.hour, end - start)...(end - start))
    }

    private var readings: [(t: Double, value: Double)] {
        samples.map { (t: $0.t.timeIntervalSinceReferenceDate, value: $0.rmssd) }
    }

    private var content: ZoomChartContent {
        let format: (Double) -> String = { "\(Int($0.rounded())) ms" }
        let smooth = Smoothing.loess(readings)
        var raw = ZoomSeries(
            id: "raw", name: model.loc("Messwerte", "Readings"), color: Theme.teal,
            style: .line(area: false),
            lods: [ChartLOD(unit: .sample, maxSpan: .infinity, points: ChartBuilder.raw(readings, maxGap: 11 * 60))],
            format: format
        )
        var series = [raw]
        if !smooth.isEmpty {
            raw.opacity = 0.4
            raw.lineWidth = 1
            raw.showsInReadout = false
            var curve = ZoomSeries(
                id: "smooth", name: "HRV", color: Theme.teal,
                lods: [ChartLOD(unit: .hours, maxSpan: .infinity, points: smooth)],
                format: format
            )
            curve.lineWidth = 3
            series = [raw, curve]
        }
        let spans = (sleep?.stages ?? [])
            .filter { $0.stage != .unknown && $0.end > $0.start }
            .map { ZoomSpan(x0: $0.start.timeIntervalSinceReferenceDate, x1: $0.end.timeIntervalSinceReferenceDate, stage: $0.stage) }
        return ZoomChartContent(
            series: series,
            domain: .fitted(minimum: 20, floor: 0),
            axisFormat: { "\(Int($0.rounded()))" },
            spans: spans,
            spanLimit: .infinity
        )
    }

    /// Anfang gegen Ende der geglätteten Kurve: Steigende HRV heißt, der
    /// Körper hat sich im Lauf der Nacht erholt.
    private var drift: String {
        let curve = Smoothing.loess(readings).map(\.mean)
        guard curve.count >= 12 else { return "–" }
        let part = curve.count / 4
        let change = Stats.mean(Array(curve.suffix(part))) - Stats.mean(Array(curve.prefix(part)))
        return String(format: "%+.0f ms", change)
    }

    private func ms(_ value: Double) -> String {
        "\(Int(value.rounded())) ms"
    }

    // MARK: Legende

    @ViewBuilder
    private var legend: some View {
        let present = Set((sleep?.stages ?? []).map(\.stage))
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
        }
        .font(.caption2)
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityHidden(true)
    }
}
