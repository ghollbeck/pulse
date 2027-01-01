import SwiftUI

// MARK: - Karten

/// Gemeinsamer Rahmen aller Tab-Seiten: gleiche Ränder und Abstände unter dem
/// großen Titel. Die Karte hat ihren eigenen Aufbau.
struct TabPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 14) { content }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}

/// Abstände für schwebende Elemente. Zugeklappt hat das iPhone Duo oben keinen
/// und unten nur einen kleinen sicheren Bereich, weil Uhr und Leisten rechts
/// stehen; dort gilt derselbe Abstand zum Rand wie für die Leisten.
enum FloatingEdge {
    private static let railGap: CGFloat = 24

    static func top(_ inset: CGFloat) -> CGFloat { max(4, railGap - inset) }
    static func bottom(_ inset: CGFloat) -> CGFloat { inset < 50 ? railGap - inset : 8 }
}

/// Umschalter mit gleich breiten Feldern für schwebende Glasflächen.
struct GlassSwitch<Option: Hashable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { item in
                let isSelected = item == selection
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { selection = item }
                } label: {
                    Text(title(item))
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Theme.textPrimary.opacity(0.13))
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        // Nach unten etwas mehr Fläche: 44 pt zum Tippen.
                        .contentShape(Rectangle().inset(by: -4))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct SectionCard<Content: View, Accessory: View>: View {
    let title: String?
    let content: Content
    let accessory: Accessory

    /// `accessory` steht rechts neben dem Titel, z. B. der Umschalter 12 h / Woche.
    init(_ title: String?, @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                HStack(spacing: 12) {
                    Text(title.uppercased())
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .kerning(1.1)
                        .foregroundStyle(Theme.textSecondary)
                    if Accessory.self != EmptyView.self {
                        Spacer(minLength: 0)
                        accessory
                    }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.card)
                .strokeBorder(Theme.stroke, lineWidth: 0.5)
        )
    }
}

extension SectionCard where Accessory == EmptyView {
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, content: content, accessory: { EmptyView() })
    }
}

// MARK: - Gauges

struct RingGauge<Center: View>: View {
    var progress: Double // 0–1
    var color: Color
    var lineWidth: CGFloat = 16
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.003, min(1, progress))))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .padding(lineWidth / 2)
    }
}

/// 270°-Bogen für die Strain-Skala (0–21). `marker` (0–1) zeichnet einen
/// Ziel-Strich in Textfarbe auf den Bogen (wie Whoops Strain Target).
struct ArcGauge<Center: View>: View {
    var fraction: Double // 0–1
    var color: Color
    var lineWidth: CGFloat = 16
    var marker: Double? = nil
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(color.opacity(0.14), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .trim(from: 0, to: 0.75 * CGFloat(max(0.004, min(1, fraction))))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
            if let marker {
                GeometryReader { geo in
                    let radius = min(geo.size.width, geo.size.height) / 2
                    Capsule()
                        .fill(Theme.textPrimary.opacity(0.9))
                        .frame(width: 3, height: lineWidth + 8)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2 - radius)
                        // 12-Uhr-Position → Startpunkt (135°) + Anteil des 270°-Bogens.
                        .rotationEffect(.degrees(Stats.clamp(marker, 0, 1) * 270 - 135))
                }
            }
            center
        }
        .padding(lineWidth / 2)
    }
}

// MARK: - Kleinteile

struct StatCell: View {
    let label: String
    let value: String
    var sub: String? = nil
    var color: Color = Theme.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            if let sub {
                Text(sub)
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PillBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(.caption, design: .rounded).weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(color.opacity(0.16)))
            .foregroundStyle(color)
    }
}

struct EmptyDataHint: View {
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "moon.zzz")
                .font(.title2)
                .foregroundStyle(Theme.textSecondary)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

// MARK: - Tages-Übersicht (3 Ringe)

/// Konzentrische Ringe: außen Recovery, Mitte Schlaf-Performance, innen
/// Strain relativ zum Tagesziel. Einheitliche Skala: „% von dem, was heute
/// für dich richtig ist".
struct TripleRingView: View {
    var recovery: Double?      // 0–1
    var sleep: Double?         // 0–1
    var strainOfTarget: Double? // 0–1 (Strain / Tagesziel, gekappt)
    var recoveryColor: Color
    var lineWidth: CGFloat = 10

    var body: some View {
        ZStack {
            ring(recovery, color: recoveryColor, inset: 0)
            ring(sleep, color: Theme.sleepPurple, inset: lineWidth + 3)
            ring(strainOfTarget, color: Theme.strainBlue, inset: 2 * (lineWidth + 3))
        }
        .padding(lineWidth / 2)
    }

    @ViewBuilder
    private func ring(_ value: Double?, color: Color, inset: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(Stats.clamp(value ?? 0, 0.004, 1)))
                .stroke(
                    color.opacity(value == nil ? 0.25 : 1),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .padding(inset)
    }
}

/// Kompakte „Heute"-Übersicht ganz oben im Dashboard (tippbar → große Ringe).
struct TodayOverviewCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationLink {
            OverviewDetailView()
        } label: {
            cardContent
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var cardContent: some View {
        let key = model.selectedDayKey
        let recovery = model.recovery(for: key)
        let sleep = model.sleep(for: key)
        let strain = model.strain(for: key)
        let target = recovery.map { StrainEngine.targetStrain(forRecovery: $0.score) }

        SectionCard {
            HStack(spacing: 18) {
                TripleRingView(
                    recovery: recovery.map { Double($0.score) / 100 },
                    sleep: (sleep?.hasData == true) ? (sleep.map { $0.performance / 100 }) : nil,
                    strainOfTarget: zip2(strain, target).map { min(1, $0.strain / max($1, 0.1)) },
                    recoveryColor: recovery.map { Theme.recoveryColor(zone: $0.zone) } ?? Theme.textSecondary
                )
                .frame(width: 116, height: 116)

                VStack(alignment: .leading, spacing: 9) {
                    overviewRow(
                        color: recovery.map { Theme.recoveryColor(zone: $0.zone) } ?? Theme.textSecondary,
                        label: "Recovery",
                        value: recovery.map { "\($0.score) %" } ?? "–"
                    )
                    overviewRow(
                        color: Theme.sleepPurple,
                        label: model.loc("Schlaf", "Sleep"),
                        value: (sleep?.hasData == true) ? "\(Int(sleep!.performance.rounded())) %" : "–"
                    )
                    overviewRow(
                        color: Theme.strainBlue,
                        label: "Strain",
                        value: strain.map { s in
                            target.map { String(format: model.loc("%.1f / Ziel %.1f", "%.1f / target %.1f"), s.strain, $0) }
                                ?? String(format: "%.1f", s.strain)
                        } ?? "–"
                    )
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func overviewRow(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
        }
    }
}

/// Kleines Helferlein: zip für zwei Optionals.
/// Recovery-Komponenten kommen mit deutschem Label aus der Engine — der
/// stabile key erlaubt die Übersetzung im UI.
func recoveryComponentLabel(_ key: String, fallback: String, _ lang: PulseLanguage) -> String {
    guard lang == .en else { return fallback }
    switch key {
    case "hrv": return "HRV"
    case "rhr": return "Resting HR"
    case "sleep": return "Sleep"
    case "resp": return "Respiration"
    default: return fallback
    }
}

func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}

// MARK: - Journal

/// Tages-Check-in: Chips, Training, Nikotin und Essen. Genutzt von der
/// Dashboard-Karte und dem Morgen-Popup.
struct JournalFactorGrid: View {
    @Environment(AppModel.self) private var model
    let dayKey: String

    var body: some View {
        let entry = model.journalEntry(for: dayKey)
        // Das alte „Trainiert“ bleibt nur dort sichtbar, wo es gesetzt ist.
        let training = JournalFactor.training + (entry.factors.contains(.exercised) ? [.exercised] : [])
        VStack(alignment: .leading, spacing: 14) {
            chips(JournalFactor.habits, entry)
            row(model.loc("Training", "Training")) { chips(training, entry) }
            row(model.loc("Nikotin", "Nicotine")) {
                levels(NicotineLevel.allCases, selected: entry.nicotine, title: model.loc("Nikotin", "Nicotine"),
                       label: { $0.label(model.language) }) { model.toggleJournal($0, on: dayKey) }
            }
            row(model.loc("Essen", "Eating")) {
                levels(EatingQuality.allCases, selected: entry.eating, title: model.loc("Essen", "Eating"),
                       label: { $0.label(model.language) }) { model.toggleJournal($0, on: dayKey) }
            }
        }
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            content()
        }
    }

    private func chips(_ factors: [JournalFactor], _ entry: JournalEntry) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 108), spacing: 8)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(factors) { factor in
                chip(factor.label(model.language), symbol: factor.symbol, active: entry.factors.contains(factor)) {
                    model.toggleJournal(factor, on: dayKey)
                }
            }
        }
    }

    private func levels<Level: Hashable>(
        _ all: [Level], selected: Level?, title: String,
        label: @escaping (Level) -> String, toggle: @escaping (Level) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            ForEach(all, id: \.self) { level in
                chip(label(level), symbol: nil, active: selected == level) { toggle(level) }
                    .accessibilityLabel("\(title): \(label(level))")
            }
        }
    }

    private func chip(_ text: String, symbol: String?, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.caption) }
                Text(text)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if symbol != nil { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: symbol == nil ? .center : .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? Theme.teal.opacity(0.20) : Theme.cardElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(active ? Theme.teal : .clear, lineWidth: 1)
            )
            .foregroundStyle(active ? Theme.teal : Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct JournalCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionCard("Journal") {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.loc("Was war los? Wirkt sich auf die Recovery der nächsten Nacht aus.", "What happened? Affects the next night\u{2019}s recovery."))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                JournalFactorGrid(dayKey: model.selectedDayKey)
            }
        }
    }
}

/// Morgen-Popup: kurzer Check-in für gestern, sobald neue Daten da sind.
struct JournalPromptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let dayKey: String

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(Fmt.dayTitle(dayKey))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(model.loc("Kurzer Check-in: Was war los? Je vollständiger dein Journal, desto besser werden deine Korrelationen.", "Quick check-in: what happened? The more complete your journal, the better your correlations."))
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                    JournalFactorGrid(dayKey: dayKey)
                    Button {
                        dismiss()
                    } label: {
                        Text(model.loc("Fertig", "Done"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.teal))
                            .foregroundStyle(Theme.onAccent)
                    }
                    .padding(.top, 6)
                }
                .padding(20)
            }
            .background(Theme.bg)
            .navigationTitle("Journal")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Intensitätszonen

struct ZoneBarsView: View {
    let zoneMinutes: [Double]

    var body: some View {
        let maxMinutes = max(zoneMinutes.max() ?? 1, 1)
        VStack(spacing: 8) {
            ForEach(Array(zoneMinutes.enumerated().reversed()), id: \.offset) { index, minutes in
                HStack(spacing: 10) {
                    Text(StrainEngine.zoneLabels(Fmt.language)[index])
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 80, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.cardElevated)
                            Capsule()
                                .fill(zoneColor(index))
                                .frame(width: max(3, geo.size.width * CGFloat(minutes / maxMinutes)))
                        }
                    }
                    .frame(height: 8)
                    Text(minutes >= 1 ? "\(Int(minutes.rounded())) min" : "–")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 52, alignment: .trailing)
                }
            }
        }
    }

    private func zoneColor(_ index: Int) -> Color {
        [Theme.textSecondary, Theme.teal, Theme.green, Theme.yellow, Theme.orange, Theme.red][min(index, 5)]
    }
}

// MARK: - Schlafphasen-Timeline (Hypnogramm)

/// Hypnogramm im „fließenden" Stil: pro Phase eine Zeile mit Label + Dauer,
/// abgerundete Blöcke, verbunden durch dünne Übergangssäulen.
struct StagesTimelineView: View {
    let session: SleepSession

    private let lanes: [SleepStage] = [.awake, .rem, .light, .deep]
    private let rowHeight: CGFloat = 38
    private let blockHeight: CGFloat = 18

    private func laneIndex(_ stage: SleepStage) -> Int {
        lanes.firstIndex(of: stage == .unknown ? .light : stage) ?? 2
    }

    private var sortedStages: [StageSpan] {
        session.stages.sorted { $0.start < $1.start }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                // Label-Spalte: Phase + Dauer, je Zeile so hoch wie eine Lane.
                VStack(spacing: 0) {
                    ForEach(lanes, id: \.self) { stage in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Circle().fill(Theme.stageColor(stage)).frame(width: 7, height: 7)
                                Text(Theme.stageName(stage))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                            }
                            Text(durationText(session.minutes(in: stage)))
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: rowHeight)
                    }
                }
                .frame(width: 74)

                hypnogram
                    .frame(height: CGFloat(lanes.count) * rowHeight)
            }

            HStack {
                Text(Fmt.clock(session.start))
                Spacer()
                Text(Fmt.clock(midTime))
                Spacer()
                Text(Fmt.clock(session.end))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        }
    }

    private var hypnogram: some View {
        Canvas { context, size in
            let total = session.end.timeIntervalSince(session.start)
            guard total > 0, size.width > 0 else { return }

            func xPos(_ date: Date) -> CGFloat {
                CGFloat(date.timeIntervalSince(session.start) / total) * size.width
            }
            func laneCenter(_ i: Int) -> CGFloat {
                CGFloat(i) * rowHeight + rowHeight / 2
            }

            let spans = sortedStages
            let cornerRadius: CGFloat = 5

            // 1. Pill-Tracks je Lane (dezenter Hintergrund).
            for i in lanes.indices {
                let track = CGRect(x: 0, y: laneCenter(i) - blockHeight / 2, width: size.width, height: blockHeight)
                context.fill(Path(roundedRect: track, cornerRadius: blockHeight / 2), with: .color(Theme.cardElevated))
            }

            // 2. Übergangssäulen: EINE einheitliche, dezente Farbe. Sie docken
            //    Kante-an-Kante an und ragen 3 px in die Blöcke, die sie danach
            //    überdecken → nahtloser Anschluss ohne sichtbaren Versatz.
            for i in 0..<max(0, spans.count - 1) {
                let from = laneIndex(spans[i].stage)
                let to = laneIndex(spans[i + 1].stage)
                // Zwischen zwei Teilen der Nacht lag man nicht im Bett.
                guard from != to, spans[i + 1].start.timeIntervalSince(spans[i].end) < 5 * 60 else { continue }
                let x = xPos(spans[i + 1].start)
                let top = min(laneCenter(from), laneCenter(to)) + blockHeight / 2 - 3
                let bottom = max(laneCenter(from), laneCenter(to)) - blockHeight / 2 + 3
                guard bottom > top else { continue }
                let riser = CGRect(x: x - 1.25, y: top, width: 2.5, height: bottom - top)
                context.fill(Path(roundedRect: riser, cornerRadius: 1.25), with: .color(Theme.textSecondary.opacity(0.4)))
            }

            // 3. Blöcke je Phase: FESTER Eckradius → auch kurze Phasen bleiben
            //    saubere Rechtecke (keine Kreise).
            for span in spans {
                let i = laneIndex(span.stage)
                let x0 = xPos(span.start)
                let x1 = xPos(span.end)
                let block = CGRect(x: x0, y: laneCenter(i) - blockHeight / 2,
                                   width: max(6, x1 - x0), height: blockHeight)
                context.fill(Path(roundedRect: block, cornerRadius: cornerRadius),
                             with: .color(Theme.stageColor(span.stage)))
            }
        }
    }

    private var midTime: Date {
        Date(timeIntervalSince1970: (session.start.timeIntervalSince1970 + session.end.timeIntervalSince1970) / 2)
    }

    private func durationText(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        if m < 60 { return Fmt.language == .de ? "\(m) Min." : "\(m) min" }
        return "\(m / 60) h \(m % 60) min"
    }
}

// MARK: - Phasen-Verteilung

struct StageDistributionView: View {
    let stageMinutes: [SleepStage: Double]

    private var orderedStages: [(SleepStage, Double)] {
        [SleepStage.deep, .rem, .light, .awake].compactMap { stage in
            guard let minutes = stageMinutes[stage], minutes > 0 else { return nil }
            return (stage, minutes)
        }
    }

    var body: some View {
        let total = max(orderedStages.reduce(0) { $0 + $1.1 }, 1)
        VStack(spacing: 12) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(orderedStages, id: \.0) { stage, minutes in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Theme.stageColor(stage))
                            .frame(width: max(2, geo.size.width * CGFloat(minutes / total)))
                    }
                }
            }
            .frame(height: 10)

            VStack(spacing: 6) {
                ForEach(orderedStages, id: \.0) { stage, minutes in
                    HStack {
                        Circle().fill(Theme.stageColor(stage)).frame(width: 8, height: 8)
                        Text(Theme.stageName(stage))
                            .font(.caption)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text("\(Fmt.hm(minutes)) h")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)
                        Text("\(Int((minutes / total * 100).rounded())) %")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
    }
}
