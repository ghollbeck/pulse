import SwiftUI

/// Kennzahlen, die als zoombares Diagramm verfügbar sind.
enum ChartMetric: String, CaseIterable, Identifiable {
    case heartRate, stress, bodyBattery, recoveryStrain, recovery, strain, sleep, hrv, restingHR, respiration, spo2, skinTemperature, steps

    var id: String { rawValue }

    var rhythm: ChartRhythm {
        switch self {
        case .heartRate, .stress, .bodyBattery: return .intraday
        case .sleep, .hrv: return .nightly
        default: return .daily
        }
    }

    func title(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .heartRate: return de ? "Herzfrequenz" : "Heart rate"
        case .stress: return "Stress"
        case .bodyBattery: return de ? "Energiereserve" : "Energy Reserve"
        case .recoveryStrain: return "Recovery vs. Strain"
        case .recovery: return "Recovery"
        case .strain: return "Strain"
        case .sleep: return de ? "Schlafdauer vs. Bedarf" : "Sleep vs. need"
        case .hrv: return "HRV"
        case .restingHR: return de ? "Ruhepuls" : "Resting HR"
        case .respiration: return de ? "Atemfrequenz" : "Respiration"
        case .spo2: return de ? "Sauerstoffsättigung" : "Blood oxygen"
        case .skinTemperature: return de ? "Hauttemperatur" : "Skin temperature"
        case .steps: return de ? "Schritte" : "Steps"
        }
    }
}

/// Baut Diagrammdaten einmal je Datenstand und hält sie vor: 28 Tage Puls sind
/// rund 40 000 Werte.
@MainActor
final class ChartContentCache {
    static let shared = ChartContentCache()
    private var revision = -1
    private var language = PulseLanguage.en
    private var stored: [ChartMetric: ZoomChartContent] = [:]

    func content(_ metric: ChartMetric, model: AppModel) -> ZoomChartContent {
        if revision != model.chartRevision || language != model.language {
            stored = [:]
            revision = model.chartRevision
            language = model.language
        }
        if let hit = stored[metric] { return hit }
        let built = MetricContentBuilder(model: model).content(metric)
        stored[metric] = built
        return built
    }
}

@MainActor
struct MetricContentBuilder {
    let model: AppModel

    private func daily(_ value: (DayRecord) -> Double?) -> [(key: String, value: Double)] {
        model.store.sortedKeys.compactMap { key in
            guard let record = model.store.days[key], let number = value(record), number.isFinite else { return nil }
            return (key, number)
        }
    }

    private func whole(_ unit: String) -> (Double) -> String {
        { "\(Int($0.rounded()))\(unit)" }
    }

    private func decimal(_ unit: String) -> (Double) -> String {
        { String(format: "%.1f", locale: Locale(identifier: Fmt.language.localeIdentifier), $0) + unit }
    }

    func content(_ metric: ChartMetric) -> ZoomChartContent {
        switch metric {
        case .heartRate:
            return ZoomChartContent(
                series: [heartRate()],
                domain: .fitted(minimum: 40, floor: 0),
                axisFormat: whole("")
            )
        case .stress:
            return vitalCurve(.stress)
        case .bodyBattery:
            return vitalCurve(.bodyBattery)
        case .recoveryStrain:
            var recovery = recoverySeries()
            recovery.opacity = 0.75
            var strain = ZoomSeries(
                id: "strain", name: "Strain", color: Theme.strainBlue,
                style: .line(area: false),
                lods: ChartBuilder.calendarLODs(strainPairs.map { ($0.key, $0.value * 100 / 21) }),
                format: { String(format: "%.1f", $0 * 21 / 100) }
            )
            strain.lineWidth = 2.2
            return ZoomChartContent(series: [recovery, strain, pulseContext()], domain: .fixed(0...100), axisFormat: whole(""))
        case .recovery:
            return ZoomChartContent(series: [recoverySeries(), pulseContext()], domain: .fixed(0...100), axisFormat: whole(""))
        case .strain:
            return ZoomChartContent(
                series: [
                    ZoomSeries(id: "strain", name: "Strain", color: Theme.strainBlue, style: .bars, lods: ChartBuilder.calendarLODs(strainPairs), format: decimal("")),
                    pulseContext(),
                ],
                domain: .fixed(0...21), axisFormat: whole("")
            )
        case .sleep:
            return sleep()
        case .hrv:
            return hrv()
        case .restingHR:
            return simple("rhr", metric, Theme.red, daily { $0.restingHR }, minimum: 10, axis: whole(""), format: whole(" bpm"), baseline: latestBaseline { $0.rhrBaseline })
        case .respiration:
            return simple("resp", metric, Theme.strainBlue, daily { $0.respiratoryRate }, minimum: 4, axis: decimal(""), format: decimal(model.loc(" /min", " brpm")))
        case .spo2:
            return simple("spo2", metric, Theme.teal, daily { $0.spo2Avg }, minimum: 4, axis: whole(""), format: decimal(" %"))
        case .skinTemperature:
            return simple("temp", metric, Theme.orange, daily { $0.bodyTemp }, minimum: 1.5, floor: nil, axis: decimal(""), format: decimal(" °C"))
        case .steps:
            let pairs = daily { $0.steps.map(Double.init) }
            return ZoomChartContent(
                series: [ZoomSeries(id: "steps", name: metric.title(model.language), color: Theme.green, style: .bars, lods: ChartBuilder.calendarLODs(pairs), format: whole(""))],
                domain: .fitted(minimum: 4000, floor: 0),
                axisFormat: { $0 >= 1000 ? "\(Int(($0 / 1000).rounded()))k" : "\(Int($0))" }
            )
        }
    }

    // MARK: Bausteine

    private var strainPairs: [(key: String, value: Double)] {
        daily { model.strain(for: $0.date)?.strain }
    }

    private func recoverySeries() -> ZoomSeries {
        ZoomSeries(
            id: "recovery", name: "Recovery", color: Theme.green, style: .bars,
            lods: ChartBuilder.calendarLODs(daily { model.recovery(for: $0.date).map { Double($0.score) } }),
            colorForValue: { Theme.recoveryColor(score: Int($0.rounded())) },
            format: whole(" %")
        )
    }

    /// Alle vorhandenen Pulswerte als (Zeit, Wert), chronologisch.
    private var pulse: [(t: Double, value: Double)] {
        model.store.sortedKeys
            .flatMap { model.store.days[$0]?.hrSamples ?? [] }
            .filter { $0.bpm.isFinite && $0.bpm > 0 }
            .map { (t: $0.t.timeIntervalSinceReferenceDate, value: $0.bpm) }
            .sorted { $0.t < $1.t }
    }

    private func heartRate() -> ZoomSeries {
        let samples = pulse
        let hour = ChartMath.hour
        let day = ChartMath.day
        var series = ZoomSeries(
            id: "hr", name: model.loc("Puls", "Heart rate"), color: Theme.red,
            lods: [
                ChartLOD(unit: .sample, maxSpan: 9 * hour, points: ChartBuilder.raw(samples, maxGap: 10 * 60)),
                ChartLOD(unit: .minutes, maxSpan: 1.7 * day, points: ChartBuilder.buckets(samples, size: 300, maxGap: 10 * 60)),
                ChartLOD(unit: .minutes, maxSpan: 5 * day, points: ChartBuilder.buckets(samples, size: 1200, maxGap: 40 * 60)),
                ChartLOD(unit: .hours, maxSpan: 16 * day, points: ChartBuilder.buckets(samples, size: 2 * hour, maxGap: 6 * hour)),
            ] + ChartBuilder.calendarLODs(daily { record in
                record.hrSamples.isEmpty ? nil : Stats.mean(record.hrSamples.map(\.bpm).filter { $0.isFinite && $0 > 0 })
            }),
            format: whole(" bpm")
        )
        series.lineWidth = 1.6
        series.showsRange = true
        return series
    }

    /// Zarter Tagespuls hinter Tageswerten, sobald man auf Stunden zoomt: So
    /// hat auch dort jeder Termin seinen Verlauf.
    private func pulseContext() -> ZoomSeries {
        let samples = pulse
        let values = samples.map(\.value)
        let low = (Stats.percentile(values, 0.01) ?? 45) - 8
        let high = max((Stats.percentile(values, 0.998) ?? 150) + 8, low + 40)
        return ZoomSeries(
            id: "pulseContext", name: model.loc("Puls", "Heart rate"), color: Theme.red,
            style: .line(area: false),
            lods: [ChartLOD(unit: .minutes, maxSpan: 2.6 * ChartMath.day, points: ChartBuilder.buckets(samples, size: 600, maxGap: 20 * 60))],
            ownDomain: low...high, opacity: 0.75, lineWidth: 1.3,
            format: whole(" bpm"), showsInReadout: false
        )
    }

    /// Stress und Body Battery: aus der Nähe je 5 Minuten, dann je Stunde,
    /// weiter draußen Tageswerte.
    private func vitalCurve(_ kind: VitalKind) -> ZoomChartContent {
        let isStress = kind == .stress
        let days = model.vitals.keys.sorted().compactMap { model.vitals[$0] }
        let samples = days.flatMap { isStress ? $0.stressPoints : $0.batteryPoints }
            .map { (t: $0.t.timeIntervalSinceReferenceDate, value: $0.value) }
            .sorted { $0.t < $1.t }
        let hour = ChartMath.hour
        let day = ChartMath.day
        let pairs = daily { record in model.vitals[record.date].flatMap { kind.historyValue($0, record) } }
        var series = ZoomSeries(
            id: kind.rawValue, name: kind.title(model.language), color: kind.color,
            style: isStress ? .bars : .line(area: true),
            lods: [
                ChartLOD(unit: .minutes, maxSpan: 1.6 * day, points: ChartBuilder.buckets(samples, size: isStress ? 900 : 300, maxGap: 900)),
                ChartLOD(unit: .hours, maxSpan: 9 * day, points: ChartBuilder.buckets(samples, size: (isStress ? 3 : 1) * hour, maxGap: 3 * hour)),
            ] + ChartBuilder.calendarLODs(pairs),
            colorForValue: isStress ? { StressBand($0).color } : nil,
            format: whole("")
        )
        series.lineWidth = 2.2
        let shades = days.flatMap { day in
            day.spans(.asleep, color: Theme.sleepPurple) + day.spans(.active, color: Theme.textPrimary)
        }.map { ZoomShade(x0: $0.start.timeIntervalSinceReferenceDate, x1: $0.end.timeIntervalSinceReferenceDate, color: $0.color) }
        return ZoomChartContent(series: [series], domain: .fixed(0...100), axisFormat: whole(""), shades: shades)
    }

    private func sleep() -> ZoomChartContent {
        let slept = daily { record in
            guard let analysis = model.sleep(for: record.date), analysis.hasData else { return nil }
            return analysis.sleptMinutes / 60
        }
        let need = daily { model.sleep(for: $0.date).map { $0.needMinutes / 60 } }
        let hours: (Double) -> String = { "\(Fmt.hm($0 * 60)) h" }
        // Aus der Nähe weichen die Balken den Schlafphasen.
        var bars = ZoomSeries(id: "sleep", name: model.loc("Geschlafen", "Slept"), color: Theme.sleepPurple, style: .bars, lods: calendarLODsAboveNights(slept), format: hours)
        bars.opacity = 0.95
        var line = ZoomSeries(id: "need", name: model.loc("Bedarf", "Need"), color: Theme.textPrimary, style: .dashed, lods: calendarLODsAboveNights(need), opacity: 0.65, format: hours)
        line.lineWidth = 1.5
        let spans = model.store.sortedKeys.flatMap { key in
            (model.store.days[key]?.countedSleep ?? []).flatMap(\.stages)
                .filter { $0.stage != .unknown && $0.end > $0.start }
                .map { ZoomSpan(x0: $0.start.timeIntervalSinceReferenceDate, x1: $0.end.timeIntervalSinceReferenceDate, stage: $0.stage) }
        }
        return ZoomChartContent(
            series: [bars, line], domain: .fitted(minimum: 6, floor: 0), axisFormat: { "\(Int($0.rounded())) h" },
            spans: spans, spansAsLanes: true, stageName: stageName, spanLimit: Self.nightLimit
        )
    }

    private func stageName(_ stage: SleepStage) -> String {
        switch stage {
        case .awake: return model.loc("Wach", "Awake")
        case .rem: return "REM"
        case .light: return model.loc("Leicht", "Light")
        case .deep: return model.loc("Tief", "Deep")
        default: return ""
        }
    }

    private static let nightLimit = 2.2 * ChartMath.day

    /// Wie `calendarLODs`, aber beim Nahzoom blendet die Reihe fast aus.
    private func calendarLODsAboveNights(_ pairs: [(key: String, value: Double)]) -> [ChartLOD] {
        [ChartLOD(unit: .sample, maxSpan: Self.nightLimit, points: [])] + ChartBuilder.calendarLODs(pairs)
    }

    private func hrv() -> ZoomChartContent {
        let readings = model.store.sortedKeys
            .compactMap { model.store.days[$0] }
            .flatMap { IntradaySeries.nightHRV($0) }
            .map { (t: $0.t.timeIntervalSinceReferenceDate, value: $0.rmssd) }
            .sorted { $0.t < $1.t }
        var series = ZoomSeries(
            id: "hrv", name: "HRV", color: Theme.teal,
            lods: [ChartLOD(unit: .sample, maxSpan: 4 * ChartMath.day, points: Smoothing.loess(readings))]
                + ChartBuilder.calendarLODs(daily { $0.hrvRmssd }),
            format: whole(" ms")
        )
        series.lineWidth = 2.2
        // Einzelwerte bleiben hinter der geglätteten Kurve sichtbar.
        let raw = ZoomSeries(
            id: "hrvRaw", name: model.loc("Messwerte", "Readings"), color: Theme.teal,
            style: .line(area: false),
            lods: [ChartLOD(unit: .sample, maxSpan: 4 * ChartMath.day, points: ChartBuilder.raw(readings, maxGap: 11 * 60))],
            opacity: 0.35, lineWidth: 1,
            format: whole(" ms"), showsInReadout: false
        )
        let baseline = latestBaseline { $0.hrvBaseline }.map { exp($0.mean - $0.sd)...exp($0.mean + $0.sd) }
        return ZoomChartContent(series: [series, raw], domain: .fitted(minimum: 20, floor: 0), axisFormat: whole(""), normalRange: baseline)
    }

    private func latestBaseline(_ pick: (RecoveryResult) -> Baseline?) -> Baseline? {
        for key in model.store.sortedKeys.reversed() {
            if let result = model.recovery(for: key), let baseline = pick(result) { return baseline }
        }
        return nil
    }

    private func simple(
        _ id: String, _ metric: ChartMetric, _ color: Color, _ pairs: [(key: String, value: Double)],
        minimum: Double, floor: Double? = 0,
        axis: @escaping (Double) -> String, format: @escaping (Double) -> String, baseline: Baseline? = nil
    ) -> ZoomChartContent {
        ZoomChartContent(
            series: [ZoomSeries(id: id, name: metric.title(model.language), color: color, lods: ChartBuilder.calendarLODs(pairs), format: format), pulseContext()],
            domain: .fitted(minimum: minimum, floor: floor),
            axisFormat: axis,
            normalRange: baseline.map { ($0.mean - $0.sd)...($0.mean + $0.sd) }
        )
    }
}

// MARK: - Fertige Diagramme

/// Diagramm einer Kennzahl mit Terminen. Ohne eigenes `viewport` zoomt es allein.
struct MetricChart: View {
    @Environment(AppModel.self) private var model
    let metric: ChartMetric
    let viewport: ZoomViewport
    var height: CGFloat = 190
    var showsEvents = true
    var compactReadout = false

    private let calendar = CalendarModel.shared
    @State private var openEvent: CalendarEvent?

    var body: some View {
        let content = ChartContentCache.shared.content(metric, model: model)
        if content.isEmpty {
            EmptyDataHint(text: model.loc("Noch keine Werte.", "No values yet."))
        } else {
            ZoomChart(
                content: content,
                viewport: viewport,
                events: showsEvents ? calendar.chartEvents : [],
                height: height,
                compactReadout: compactReadout,
                accessibilityName: metric.title(model.language),
                onSelectEvent: { id in openEvent = calendar.event(id) }
            )
            .sheet(item: $openEvent) { EventDetailSheet(event: $0) }
        }
    }
}

/// Karte mit eigener Stufenauswahl, für Detailseiten.
struct MetricChartCard: View {
    @Environment(AppModel.self) private var model
    let title: String
    let metric: ChartMetric
    var endingAt: String?
    var note: String?
    @State private var viewport: ZoomViewport?

    var body: some View {
        SectionCard(title) {
            if let viewport {
                if metric.rhythm == .daily { DailyRangeBar(viewport: viewport) }
                MetricChart(metric: metric, viewport: viewport)
            }
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
        } accessory: {
            if let viewport, metric.rhythm != .daily { ZoomLevelPicker(viewport: viewport, compact: true) }
        }
        .onAppear {
            guard viewport == nil else { return }
            let bounds = ZoomViewport.bounds(from: model.availableKeys.first)
            let end = endingAt.flatMap { DayKey.date(from: DayKey.addDays($0, 1)) }?.timeIntervalSinceReferenceDate
            let next = ZoomViewport(span: ChartLevel.week.span, end: end, bounds: bounds, rhythm: metric.rhythm)
            next.nights = model.nightCenters
            viewport = next
        }
        .onChange(of: endingAt) { _, key in
            guard let start = key.flatMap(DayKey.date(from:)),
                  let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return }
            viewport?.follow(DateInterval(start: start, end: end))
        }
    }
}

/// Zoombares Diagramm für beliebige Tageswerte, z. B. die Vitalwerte.
struct TrendZoomChart: View {
    @Environment(AppModel.self) private var model
    let name: String
    let points: [TrendPoint]
    let color: Color
    var bars = false
    var fixedDomain: ClosedRange<Double>?
    var minimumRange: Double = 10
    var colorForValue: ((Double) -> Color)?
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    var height: CGFloat = 170
    @State private var viewport: ZoomViewport?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let viewport {
                DailyRangeBar(viewport: viewport)
                ZoomChart(
                    content: ZoomChartContent(
                        series: [ZoomSeries(
                            id: name, name: name, color: color,
                            style: bars ? .bars : .line(area: true),
                            lods: ChartBuilder.calendarLODs(points.map { ($0.key, $0.value) }),
                            colorForValue: colorForValue, format: format
                        )],
                        domain: fixedDomain.map { .fixed($0) } ?? .fitted(minimum: minimumRange, floor: 0),
                        axisFormat: minimumRange < 5
                            ? { String(format: "%.1f", locale: Locale(identifier: Fmt.language.localeIdentifier), $0) }
                            : { "\(Int($0.rounded()))" }
                    ),
                    viewport: viewport,
                    height: height,
                    accessibilityName: name
                )
            }
        }
        .onAppear {
            if viewport == nil { viewport = ZoomViewport(days: 7, firstKey: points.first?.key, rhythm: .daily) }
        }
    }
}
