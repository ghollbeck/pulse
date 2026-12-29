import SwiftUI

/// Alle Vitalwerte des gewählten Tages, jede Karte führt zur Detailseite.
struct VitalsDashboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let reader = VitalReader(model)
        ZStack {
            Theme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DayChips()
                    ReadinessCard(reading: reader.reading(.trainingReadiness))
                    VitalCurveCard(kind: .bodyBattery, reading: reader.reading(.bodyBattery))
                    VitalCurveCard(kind: .stress, reading: reader.reading(.stress))
                    group(model.loc("Erholung", "Recovery"), [.hrvStatus, .sleepScore, .recoveryTime, .restingHR], reader)
                    group("Training", [.trainingStatus, .acuteLoad, .intensityMinutes, .vo2max], reader)
                    group(model.loc("Gesundheit", "Health"), [.fitnessAge, .respiration, .pulseOx], reader)
                    Text(model.loc(
                        "Namen und Stufen wie in Garmin Connect, die Werte sind eigene Schätzungen von Pulse aus deinen Google-Health-Daten. Kein medizinischer Rat.",
                        "Names and levels as in Garmin Connect; the values are Pulse\u{2019}s own estimates from your Google Health data. Not medical advice."
                    ))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .navigationTitle(model.loc("Vitalwerte", "Vitals"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func group(_ title: String, _ kinds: [VitalKind], _ reader: VitalReader) -> some View {
        Text(title)
            .font(.system(.title3, design: .rounded).weight(.bold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2),
            spacing: 12
        ) {
            ForEach(kinds) { VitalTile(reading: reader.reading($0)) }
        }
    }
}

// MARK: - Kacheln

struct VitalTile: View {
    @Environment(AppModel.self) private var model
    let reading: VitalReading
    @ScaledMetric(relativeTo: .title2) private var minHeight: CGFloat = 100

    var body: some View {
        NavigationLink {
            VitalDetailView(kind: reading.kind)
        } label: {
            SectionCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: reading.kind.symbol)
                            .foregroundStyle(reading.value == nil ? Theme.textSecondary : reading.color)
                        Text(reading.kind.title(model.language))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(.caption.weight(.semibold))
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(reading.value ?? "–")
                            .font(.system(reading.kind == .trainingStatus ? .title3 : .title, design: .rounded).weight(.bold))
                            .foregroundStyle(reading.value == nil ? Theme.textSecondary : Theme.textPrimary)
                            .contentTransition(.numericText())
                        Text(reading.unit)
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    Text(reading.status)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(reading.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if !reading.segments.isEmpty {
                        VitalBandBar(segments: reading.segments, fraction: reading.fraction, activeIndex: reading.activeIndex)
                    }
                }
                .frame(minHeight: minHeight, alignment: .topLeading)
            }
        }
        .buttonStyle(VitalPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(reading.kind.title(model.language))
        .accessibilityValue(reading.accessibilityValue)
        .accessibilityAddTraits(.isButton)
    }
}

/// Dezentes Nachgeben beim Antippen; ohne Bewegung nur eine Abdunklung.
struct VitalPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// Trainingsbereitschaft mit Skala und den Einflussfaktoren.
struct ReadinessCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let reading: VitalReading

    var body: some View {
        NavigationLink {
            VitalDetailView(kind: .trainingReadiness)
        } label: {
            SectionCard(reading.kind.title(model.language)) {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                    : AnyLayout(HStackLayout(spacing: 18))
                layout {
                    VitalScoreGauge(reading: reading)
                        .frame(width: 128, height: 128)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(reading.status)
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .foregroundStyle(reading.color)
                        Text(reading.note)
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let weakest = reading.factors.min(by: { $0.score < $1.score }), weakest.score < 60 {
                            Text(model.loc("Bremst am meisten: \(weakest.label)", "Holding you back most: \(weakest.label)"))
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .buttonStyle(VitalPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(reading.kind.title(model.language))
        .accessibilityValue("\(reading.accessibilityValue). \(reading.note)")
        .accessibilityAddTraits(.isButton)
    }
}

struct VitalScoreGauge: View {
    let reading: VitalReading

    var body: some View {
        VitalBandGauge(
            // Ohne Wert bleibt ein grauer Bogen stehen statt einer leeren Fläche.
            segments: reading.segments.isEmpty
                ? [VitalSegment(id: 0, label: "", range: "", color: Theme.textSecondary, upper: 1)]
                : reading.segments,
            fraction: reading.fraction, activeIndex: reading.activeIndex, lineWidth: 11
        ) {
            Text(reading.value ?? "–")
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .foregroundStyle(reading.value == nil ? Theme.textSecondary : Theme.textPrimary)
                .contentTransition(.numericText())
        }
    }
}

/// Breite Karte mit Tageskurve für Body Battery und Stress.
struct VitalCurveCard: View {
    @Environment(AppModel.self) private var model
    let kind: VitalKind
    let reading: VitalReading

    var body: some View {
        NavigationLink {
            VitalDetailView(kind: kind)
        } label: {
            SectionCard(kind.title(model.language)) {
                if reading.value == nil {
                    EmptyDataHint(text: reading.note)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) { headline; Spacer(minLength: 8); sideFacts }
                            VStack(alignment: .leading, spacing: 6) { HStack(alignment: .firstTextBaseline, spacing: 10) { headline }; sideFacts }
                        }
                        if let day = model.vitals[model.selectedDayKey] {
                            VitalsCurve(day: day, kind: kind, interactive: false)
                        }
                    }
                }
            }
        }
        .buttonStyle(VitalPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(kind.title(model.language))
        .accessibilityValue("\(reading.accessibilityValue). \(reading.note)")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var headline: some View {
        Text(reading.value ?? "–")
            .font(.system(.largeTitle, design: .rounded).weight(.bold))
            .foregroundStyle(Theme.textPrimary)
            .contentTransition(.numericText())
        Text(reading.status)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(reading.color)
            .lineLimit(1)
    }

    @ViewBuilder
    private var sideFacts: some View {
        if kind == .bodyBattery {
            HStack(spacing: 12) {
                ForEach(reading.facts.prefix(2)) { fact in
                    Label(fact.value, systemImage: fact.value.hasPrefix("+") ? "arrow.up" : "arrow.down")
                        .labelStyle(TightLabelStyle())
                }
            }
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        } else if let latest = reading.facts.last {
            Text("\(latest.label) \(latest.value)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }
}

private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.caption2)
            configuration.title
        }
    }
}
