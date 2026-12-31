import SwiftUI

// MARK: - Vitalwerte auf einen Blick

/// Trainingsbereitschaft plus die wichtigsten Werte; führt zum Vitalwerte-Dashboard.
struct VitalsGlanceCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    private let rows: [VitalKind] = [.bodyBattery, .stress, .hrvStatus, .sleepScore, .recoveryTime]

    var body: some View {
        let reader = VitalReader(model)
        let readiness = reader.reading(.trainingReadiness)
        NavigationLink {
            VitalsDashboardView()
        } label: {
            SectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(model.loc("Vitalwerte", "Vitals").uppercased())
                            .font(.system(.caption, design: .rounded).weight(.semibold))
                            .kerning(1.1)
                        Spacer()
                        Text(model.loc("Alle", "All")).font(.caption)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(Theme.textSecondary)

                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                        : AnyLayout(HStackLayout(spacing: 16))
                    layout {
                        VStack(spacing: 4) {
                            VitalScoreGauge(reading: readiness)
                                .frame(width: 118, height: 118)
                            Text(readiness.kind.title(model.language))
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(readiness.status)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(readiness.color)
                        }
                        .frame(minWidth: 118)
                        VStack(spacing: 9) {
                            ForEach(rows) { row(reader.reading($0)) }
                        }
                    }
                }
            }
        }
        .buttonStyle(VitalPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(model.loc("Öffnet alle Vitalwerte", "Opens all vitals"))
    }

    private func row(_ reading: VitalReading) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(reading.color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(reading.kind.title(model.language))
                    .font(.caption)
                    .foregroundStyle(Theme.textPrimary)
                Text(reading.status)
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Text((reading.value ?? "–") + (reading.unit.isEmpty || reading.value == nil ? "" : " \(reading.unit)"))
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(reading.value == nil ? Theme.textSecondary : Theme.textPrimary)
                .lineLimit(1)
        }
    }
}

/// Karte mit Tageskurve für die Heute-Seite.
struct VitalCurveHomeCard: View {
    @Environment(AppModel.self) private var model
    let kind: VitalKind

    var body: some View {
        VitalCurveCard(kind: kind, reading: VitalReader(model).reading(kind))
    }
}

// MARK: - Wochenüberblick

struct WeeklySummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let summary = WeeklySummaryEngine.compute(
            selectedKey: model.selectedDayKey, today: DayKey.today(),
            days: model.store.days, sleep: model.sleepAnalyses, strain: model.strainResults,
            recovery: model.recoveryResults, vitals: model.vitals
        )
        let rows = summary.rows.filter { $0.current != nil }
        SectionCard(model.loc("Wochenüberblick", "Weekly summary")) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(takeaway(summary.takeaway))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.loc(
                        "\(Fmt.dayShort(summary.firstKey)) – \(Fmt.dayShort(summary.lastKey)), Mittel pro Tag, verglichen mit den 7 Tagen davor",
                        "\(Fmt.dayShort(summary.firstKey)) – \(Fmt.dayShort(summary.lastKey)), daily averages compared with the 7 days before"
                    ))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if !rows.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            if row.id != rows.first?.id {
                                Rectangle().fill(Theme.stroke).frame(height: 0.5)
                            }
                            WeeklyRowView(row: row)
                        }
                    }
                }
            }
        }
    }

    private func takeaway(_ value: WeeklyTakeaway) -> String {
        switch value {
        case .notEnoughData: return model.loc("Noch zu wenige Tage für einen Wochenüberblick.", "Not enough days for a weekly summary yet.")
        case .noComparison: return model.loc("Deine erste Woche. Der Vergleich kommt nächste Woche.", "Your first week. The comparison follows next week.")
        case .overloaded: return model.loc("Mehr Last, aber dein Körper kommt nicht hinterher: Plane leichtere Tage ein.", "More load, but your body is not keeping up: plan some easier days.")
        case .shortSleep(let minutes): return model.loc("Du hast pro Nacht \(VitalFormat.whole(minutes)) Minuten weniger geschlafen als in der Woche davor.", "You slept \(VitalFormat.whole(minutes)) minutes less per night than the week before.")
        case .moreStress: return model.loc("Dein Körper war angespannter als in der Woche davor.", "Your body was more tense than the week before.")
        case .strained: return model.loc("Deine Erholungswerte sind gesunken. Gönn dir Ruhe.", "Your recovery values have dropped. Give yourself some rest.")
        case .freshened: return model.loc("Weniger Last, bessere Erholung: Du bist frisch für die nächste harte Woche.", "Less load, better recovery: you are fresh for the next hard week.")
        case .fitter: return model.loc("Mehr Last und trotzdem besser erholt. Weiter so.", "More load and still better recovered. Keep it up.")
        case .lessActive: return model.loc("Du warst weniger aktiv als in der Woche davor.", "You were less active than the week before.")
        case .improving: return model.loc("Eine bessere Woche als die davor.", "A better week than the one before.")
        case .steady: return model.loc("Eine stabile Woche, kaum Unterschied zur davor.", "A steady week, little change from the one before.")
        case .mixed: return model.loc("Gemischte Woche: einiges besser, einiges schlechter.", "A mixed week: some things better, some worse.")
        }
    }
}

private struct WeeklyRowView: View {
    @Environment(AppModel.self) private var model
    let row: WeeklyRow

    var body: some View {
        if let kind {
            NavigationLink { VitalDetailView(kind: kind) } label: { content(chevron: true) }
                .buttonStyle(.plain)
        } else {
            content(chevron: false)
        }
    }

    private func content(chevron: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { name; Spacer(minLength: 8); numbers }
            VStack(alignment: .leading, spacing: 4) { name; numbers }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityText)
        .accessibilityAddTraits(chevron ? .isButton : [])
    }

    private var name: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 20)
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
        }
    }

    private var numbers: some View {
        HStack(spacing: 10) {
            Text(row.current.map(format) ?? "–")
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            HStack(spacing: 3) {
                if let trend = row.trend, trend == .up || trend == .down {
                    Image(systemName: trend == .up ? "arrow.up" : "arrow.down")
                        .font(.caption2.weight(.bold))
                    Text(deltaText)
                } else {
                    Text(row.trend == nil ? deltaText : (Fmt.language == .de ? "ähnlich" : "similar"))
                }
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(deltaColor)
            .frame(minWidth: 62, alignment: .trailing)
        }
        .lineLimit(1)
    }

    private var deltaColor: Color {
        switch row.improved {
        case .some(true): return Theme.green
        case .some(false): return Theme.orange
        case .none: return Theme.textSecondary
        }
    }

    private var deltaText: String {
        guard let delta = row.delta else { return "–" }
        // Prozent nur, wo die Einheit wenig sagt.
        if row.metric == .load || row.metric == .steps, let previous = row.previous, previous > 0 {
            return "\(VitalFormat.whole(abs(delta) / previous * 100)) %"
        }
        // Differenz zweier Prozentwerte: Punkte, nicht Prozent.
        if row.metric == .recovery { return VitalFormat.whole(abs(delta)) }
        return format(abs(delta))
    }

    private var accessibilityText: String {
        let value = row.current.map(format) ?? "–"
        guard let trend = row.trend else { return value }
        switch trend {
        case .steady: return model.loc("\(value), unverändert", "\(value), unchanged")
        case .up: return model.loc("\(value), \(deltaText) mehr", "\(value), up \(deltaText)")
        case .down: return model.loc("\(value), \(deltaText) weniger", "\(value), down \(deltaText)")
        }
    }

    private func format(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        switch row.metric {
        case .sleep: return "\(Fmt.hm(value)) h"
        case .recovery: return "\(VitalFormat.whole(value)) %"
        case .intensity: return "\(VitalFormat.whole(value)) min"
        case .restingHR: return "\(VitalFormat.whole(value)) \(model.loc("S/min", "bpm"))"
        case .hrv: return "\(VitalFormat.whole(value)) ms"
        case .bodyBattery, .stress, .load, .steps: return VitalFormat.whole(value)
        }
    }

    private var kind: VitalKind? {
        switch row.metric {
        case .sleep: return .sleepScore
        case .bodyBattery: return .bodyBattery
        case .stress: return .stress
        case .load: return .acuteLoad
        case .intensity: return .intensityMinutes
        case .restingHR: return .restingHR
        case .hrv: return .hrvStatus
        case .recovery, .steps: return nil
        }
    }

    private var label: String {
        switch row.metric {
        case .sleep: return model.loc("Schlaf", "Sleep")
        case .bodyBattery: return model.loc("Energiereserve, Höchststand", "Energy Reserve high")
        case .recovery: return "Recovery"
        case .stress: return "Stress"
        case .load: return model.loc("Belastung", "Load")
        case .intensity: return model.loc("Intensitätsminuten", "Intensity minutes")
        case .steps: return model.loc("Schritte", "Steps")
        case .restingHR: return model.loc("Ruhepuls", "Resting HR")
        case .hrv: return "HRV"
        }
    }

    private var symbol: String {
        switch row.metric {
        case .recovery: return "arrow.clockwise.heart"
        case .steps: return "shoeprints.fill"
        default: return kind?.symbol ?? "circle"
        }
    }
}
