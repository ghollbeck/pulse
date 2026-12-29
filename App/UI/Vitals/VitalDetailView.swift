import SwiftUI

/// Detailseite eines Vitalwerts: Stand, Skala, Tagesverlauf, Einflüsse, Verlauf, Erklärung.
struct VitalDetailView: View {
    @Environment(AppModel.self) private var model
    let kind: VitalKind

    static let historyDays = 28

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
        let points = trendPoints(DayKey.keys(
            from: DayKey.addDays(model.selectedDayKey, -(Self.historyDays - 1)), to: model.selectedDayKey
        ).compactMap { key in
            model.vitals[key].flatMap { kind.historyValue($0, model.record(for: key)) }.map { (key, $0) }
        })
        return SectionCard(model.loc("Letzte \(Self.historyDays) Tage", "Last \(Self.historyDays) days")) {
            if points.count >= 2 {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(kind.historyCaption(model.language))
                        Spacer(minLength: 8)
                        Text("Ø \(VitalFormat.compact((Stats.mean(points.map(\.value)) * 10).rounded() / 10))")
                            .monospacedDigit()
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.textPrimary)
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    VitalsHistoryChart(points: points, color: kind.color)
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
                VitalsIntradayChart(
                    points: kind == .stress ? day.stressPoints : day.batteryPoints,
                    window: window,
                    color: kind.color,
                    style: kind == .stress ? .bars { StressBand($0).color } : .area,
                    spans: day.spans(.asleep, color: Theme.sleepPurple) + day.spans(.active, color: Theme.textPrimary),
                    height: height,
                    interactive: interactive
                )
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
