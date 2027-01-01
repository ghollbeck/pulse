import SwiftUI

/// Detailseite eines Vitalwerts: Stand, Skala, Tagesverlauf, Einflüsse, Verlauf, Erklärung.
struct VitalDetailView: View {
    @Environment(AppModel.self) private var model
    let kind: VitalKind


    @ScaledMetric(relativeTo: .largeTitle) private var valueSize: CGFloat = 50

    var body: some View {
        let reading = VitalReader(model).reading(kind)
        ZStack {
            Theme.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    DayChips()
                    hero(reading)
                    intradayCard
                    contributors(reading)
                    scaleCard(reading)
                    historyCard
                    explanationCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .navigationTitle(kind.title(model.language))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Stand

    private func hero(_ reading: VitalReading) -> some View {
        SectionCard {
            VStack(spacing: 12) {
                if reading.segments.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: kind.symbol)
                            .font(.title)
                            .foregroundStyle(reading.color)
                            .accessibilityHidden(true)
                        valueText(reading, size: kind == .trainingStatus ? valueSize * 0.68 : valueSize)
                    }
                    .padding(.vertical, 12)
                } else {
                    VitalBandGauge(
                        segments: reading.segments, fraction: reading.fraction,
                        activeIndex: reading.activeIndex, lineWidth: 16
                    ) {
                        valueText(reading, size: valueSize)
                            .padding(.horizontal, 34)
                    }
                    .frame(width: 210, height: 210)
                    .padding(.bottom, -20) // der Bogen ist unten offen
                }
                PillBadge(text: reading.status, color: reading.color)
                Text(reading.note)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.title(model.language))
        .accessibilityValue("\(reading.accessibilityValue). \(reading.note)")
    }

    private func valueText(_ reading: VitalReading, size: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(reading.value ?? "–")
                .font(.system(size: min(size, 72), weight: .bold, design: .rounded))
                .foregroundStyle(reading.value == nil ? Theme.textSecondary : Theme.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if !reading.unit.isEmpty {
                Text(reading.unit)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    // MARK: Tagesverlauf

    @ViewBuilder
    private var intradayCard: some View {
        if kind == .bodyBattery || kind == .stress, let day = model.vitals[model.selectedDayKey], !day.curve.isEmpty {
            SectionCard(model.loc("Tagesverlauf", "Through the day")) {
                VStack(alignment: .leading, spacing: 14) {
                    VitalsCurve(day: day, kind: kind, height: 190)
                    if kind == .stress, let stress = day.stress {
                        StressDistribution(stress: stress)
                    }
                }
            }
        }
    }

    // MARK: Einflüsse

    @ViewBuilder
    private func contributors(_ reading: VitalReading) -> some View {
        if !reading.factors.isEmpty || !reading.facts.isEmpty {
            SectionCard(reading.factors.isEmpty ? "Details" : model.loc("Einflussfaktoren", "Contributing factors")) {
                VStack(alignment: .leading, spacing: 16) {
                    if !reading.facts.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .topLeading)], alignment: .leading, spacing: 14) {
                            ForEach(reading.facts) { fact in
                                StatCell(label: fact.label, value: fact.value)
                                    .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    ForEach(reading.factors) { factor in
                        VitalFactorBar(label: factor.label, detail: factor.detail, score: factor.score)
                    }
                }
            }
        }
    }

    // MARK: Skala

    @ViewBuilder
    private func scaleCard(_ reading: VitalReading) -> some View {
        if kind == .trainingStatus {
            let current = model.vitals[model.selectedDayKey]?.trainingStatus?.status
            SectionCard(model.loc("Alle Zustände", "All statuses")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(TrainingStatus.allCases, id: \.self) { status in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Circle().fill(status.color).frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(status.label(model.language))
                                    .font(.subheadline.weight(status == current ? .semibold : .regular))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(status.meaning(model.language))
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(status == current ? Theme.cardElevated : .clear)
                        )
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(status == current ? .isSelected : [])
                    }
                }
                .padding(.horizontal, -10)
            }
        } else if !reading.segments.isEmpty {
            SectionCard(kind == .acuteLoad ? model.loc("Belastungsverhältnis", "Load ratio") : model.loc("Bereiche", "Ranges")) {
                VitalBandLegend(segments: reading.segments, activeIndex: reading.activeIndex)
            }
        }
    }

    // MARK: Verlauf

    private var historyCard: some View {
        let points = trendPoints(model.vitals.keys.sorted().compactMap { key in
            model.vitals[key].flatMap { kind.historyValue($0, model.record(for: key)) }.map { (key, $0) }
        })
        return SectionCard(model.loc("Verlauf", "History")) {
            if points.count >= 2 {
                VStack(alignment: .leading, spacing: 10) {
                    Text(kind.historyCaption(model.language))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                    TrendZoomChart(
                        name: kind.title(model.language), points: points, color: kind.color,
                        minimumRange: kind.minimumChartRange, format: VitalFormat.compact
                    )
                }
            } else {
                EmptyDataHint(text: model.loc("Noch zu wenige Tage für einen Verlauf.", "Not enough days for a history yet."))
            }
        }
    }

    // MARK: Erklärung

    private var explanationCard: some View {
        let text = kind.explanation(model.language)
        return SectionCard(model.loc("Was der Wert bedeutet", "What this means")) {
            VStack(alignment: .leading, spacing: 12) {
                Text(text.what)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                Text(text.how)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                Label(kind.disclaimer(model.language), systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Tageskurve mit Legende

/// Body-Battery- oder Stress-Kurve des Tages, mit Schlaf und Aktivität hinterlegt.
struct VitalsCurve: View {
    @Environment(AppModel.self) private var model
    let day: VitalsDay
    let kind: VitalKind
    var height: CGFloat = 130
    var interactive = true

    var body: some View {
        if let window = day.dayWindow {
            VStack(alignment: .leading, spacing: 8) {
                if interactive {
                    VitalsZoomCurve(kind: kind, window: window)
                } else {
                    halfDay
                }
                HStack(spacing: 14) {
                    legend(Theme.sleepPurple.opacity(0.35), model.loc("Schlaf", "Sleep"))
                    legend(Theme.textPrimary.opacity(0.25), model.loc("Aktivität", "Activity"))
                }
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            }
        }
    }

    /// Die letzten 12 Stunden des Tages; morgens gehört der Vorabend dazu.
    @ViewBuilder
    private var halfDay: some View {
        if let window = IntradaySeries.window(dayKey: day.dateKey, hours: 12) {
            let days = [model.vitals[DayKey.addDays(day.dateKey, -1)], day].compactMap { $0 }
            let points = days.flatMap { kind == .stress ? $0.stressPoints : $0.batteryPoints }
            let spans = days.flatMap { $0.spans(.asleep, color: Theme.sleepPurple) + $0.spans(.active, color: Theme.textPrimary) }
            VitalsIntradayChart(
                points: IntradaySeries.points(points.filter { window.contains($0.t) }.map { (t: $0.t, value: $0.value) }, maxGap: 900),
                window: window,
                color: kind.color,
                style: kind == .stress ? .bars { StressBand($0).color } : .area,
                spans: spans.filter { $0.end > window.start && $0.start < window.end }.map {
                    VitalsSpan(start: max($0.start, window.start), end: min($0.end, window.end), color: $0.color)
                },
                height: height,
                interactive: false
            )
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(text)
        }
    }
}

/// Zeit je Stressstufe als geteilter Balken mit Zeilen.
struct StressDistribution: View {
    @Environment(AppModel.self) private var model
    let stress: StressDay

    var body: some View {
        let rows = StressBand.allCases.map { ($0.label(model.language), $0.color, stress.bandMinutes[$0.rawValue]) }
            + [(model.loc("Aktivität", "Activity"), Theme.textSecondary, stress.activeMinutes)]
        let total = max(rows.reduce(0) { $0 + $1.2 }, 1)
        VStack(spacing: 12) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(rows.filter { $0.2 > 0 }, id: \.0) { row in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(row.1)
                            .frame(width: max(2, (geo.size.width - 8) * CGFloat(row.2 / total)))
                    }
                }
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            VStack(spacing: 6) {
                ForEach(rows, id: \.0) { row in
                    HStack {
                        Circle().fill(row.1).frame(width: 8, height: 8)
                        Text(row.0).foregroundStyle(Theme.textPrimary)
                        Spacer(minLength: 8)
                        Text(VitalFormat.duration(row.2)).foregroundStyle(Theme.textPrimary)
                        Text("\(VitalFormat.whole(row.2 / total * 100)) %")
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 40, alignment: .trailing)
                    }
                    .font(.caption.monospacedDigit())
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Tageskurve, die sich bis auf Wochen und Monate herauszoomen lässt.
private struct VitalsZoomCurve: View {
    @Environment(AppModel.self) private var model
    let kind: VitalKind
    let window: DateInterval
    @State private var viewport: ZoomViewport?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let viewport {
                ZoomLevelPicker(viewport: viewport)
                MetricChart(metric: kind == .stress ? .stress : .bodyBattery, viewport: viewport)
            }
        }
        .onAppear {
            guard viewport == nil else { return }
            viewport = ZoomViewport(
                span: ChartLevel.halfDay.span, end: min(window.end, Date()).timeIntervalSinceReferenceDate,
                bounds: ZoomViewport.bounds(from: model.availableKeys.first)
            )
        }
        .onChange(of: window) { _, day in viewport?.follow(day) }
    }
}

private extension VitalKind {
    /// Kleinste Höhe der Skala, damit winzige Schwankungen nicht dramatisch wirken.
    var minimumChartRange: Double {
        switch self {
        case .trainingStatus: return 1
        case .vo2max, .fitnessAge, .respiration, .pulseOx: return 4
        case .restingHR: return 10
        case .recoveryTime: return 24
        case .acuteLoad, .intensityMinutes: return 40
        default: return 30
        }
    }
}
