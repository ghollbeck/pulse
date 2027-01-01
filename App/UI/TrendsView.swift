import SwiftUI

/// Verläufe und nächtliche Messwerte in einem Tab. Umgeschaltet wird unten,
/// damit oben wie auf jeder Seite der Titel steht.
struct TrendsTab: View {
    @Environment(AppModel.self) private var model
    @State private var showsHealth = false
    @State private var bottomInset: CGFloat = 80

    var body: some View {
        NavigationStack {
            Group {
                if showsHealth { HealthMonitorView() } else { TrendsView() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { viewSwitch }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
            .navigationTitle(name(showsHealth))
            .navigationBarTitleDisplayMode(.large)
            .coachEntry()
        }
    }

    private var viewSwitch: some View {
        GlassSwitch(label: model.loc("Ansicht", "View"), options: [false, true], selection: $showsHealth, title: name)
            .padding(5)
            .frame(maxWidth: 260)
            .trackGlass(in: Capsule())
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.bottom, FloatingEdge.bottom(bottomInset))
    }

    private func name(_ health: Bool) -> String { health ? model.loc("Gesundheit", "Health") : "Trends" }
}

/// Alle Diagramme bewegen sich gemeinsam: Zoomt man eines, zoomen alle.
/// 12 h / Woche steht nur an Karten, an denen es etwas ändert.
struct TrendsView: View {
    @Environment(AppModel.self) private var model
    @State private var group: ZoomGroup?

    private static let metrics: [ChartMetric] = [
        .recoveryStrain, .heartRate, .stress, .bodyBattery, .hrv, .sleep, .restingHR, .steps, .respiration, .spo2,
    ]

    var body: some View {
        TabPage {
            if model.hasData, let group {
                LazyVStack(spacing: 14) {
                    ForEach(Self.metrics) { metric in
                        let content = ChartContentCache.shared.content(metric, model: model)
                        if !content.isEmpty {
                            SectionCard(metric.title(model.language)) {
                                MetricChart(metric: metric, viewport: group.viewport(for: metric))
                            } accessory: {
                                if metric.rhythm != .daily { ZoomLevelPicker(viewport: group.intraday, onShow: group.show, compact: true) }
                            }
                        }
                    }
                    EventImpactCard()
                    journalInsightsCard
                    Text(model.loc(
                        "12 h und Woche gelten für alle Diagramme mit diesem Schalter; Schlaf und HRV zeigen bei 12 h die Nacht. Zwei Finger zoomen bis auf Monate, Halten liest ab. Termine antippen für Details.",
                        "12 h and Week apply to every chart with that switch; sleep and HRV show the night at 12 h. Pinch to zoom out to months, hold to read values. Tap an event for details."
                    ))
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                }
            } else if !model.hasData {
                EmptyDataHint(text: model.loc("Keine Daten vorhanden.", "No data available."))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { CalendarToggle() }
        }
        .onAppear(perform: prepare)
        .onChange(of: model.chartRevision) { prepare() }
    }

    private func prepare() {
        if let group { group.update(model: model) } else { group = ZoomGroup(model: model) }
    }

    private var journalInsightsCard: some View {
        SectionCard(model.loc("Journal-Korrelationen", "Journal correlations")) {
            let ready = model.recoveryDayCount >= JournalEngine.assessmentMinRecoveryDays
            if model.journalInsights.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    EmptyDataHint(text: model.loc("Hake im Tab Heute deine Faktoren ab. Ein Zusammenhang erscheint, sobald ein Faktor an mind. 5 Tagen an- UND 5 Tagen abgehakt war.", "Check off factors in the Today tab. A correlation appears once a factor was checked on at least 5 days AND unchecked on 5 days."))
                    if !ready {
                        assessmentProgress
                    }
                }
            } else {
                VStack(spacing: 12) {
                    ForEach(model.journalInsights) { insight in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Label(insight.factor.label(model.language), systemImage: insight.factor.symbol)
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(insight.confidence == .solid ? model.loc("belastbar", "solid") : model.loc("Tendenz", "trend"))
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(insight.confidence == .solid
                                        ? Theme.green.opacity(0.16)
                                        : Theme.cardElevated))
                                    .foregroundStyle(insight.confidence == .solid ? Theme.green : Theme.textSecondary)
                                Spacer()
                                Text(String(format: "%+.0f", insight.delta))
                                    .font(.system(.subheadline, design: .rounded).monospacedDigit().weight(.bold))
                                    .foregroundStyle(insight.delta < 0 ? Theme.red : Theme.green)
                            }
                            Text(model.loc("Ø Recovery danach: \(Int(insight.avgWith.rounded())) % mit · \(Int(insight.avgWithout.rounded())) % ohne (\(insight.daysWith)/\(insight.daysWithout) Tage)", "Avg recovery after: \(Int(insight.avgWith.rounded())) % with · \(Int(insight.avgWithout.rounded())) % without (\(insight.daysWith)/\(insight.daysWithout) days)"))
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    if !ready {
                        assessmentProgress
                    }
                    Text(model.loc("Differenz in Recovery-Punkten am Folgetag, stärkster Effekt zuerst. Belastbar heißt: Differenz größer als das Doppelte ihres Standardfehlers. Korrelation, kein Beweis.", "Difference in next-day recovery points, strongest effect first. Solid means: difference exceeds twice its standard error. Correlation, not proof."))
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary.opacity(0.8))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var assessmentProgress: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.loc("Monats-Auswertung ab \(JournalEngine.assessmentMinRecoveryDays) Recovery-Tagen – aktuell \(min(model.recoveryDayCount, JournalEngine.assessmentMinRecoveryDays))/\(JournalEngine.assessmentMinRecoveryDays).", "Monthly assessment from \(JournalEngine.assessmentMinRecoveryDays) recovery days – currently \(min(model.recoveryDayCount, JournalEngine.assessmentMinRecoveryDays))/\(JournalEngine.assessmentMinRecoveryDays)."))
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
            ProgressView(
                value: Double(min(model.recoveryDayCount, JournalEngine.assessmentMinRecoveryDays)),
                total: Double(JournalEngine.assessmentMinRecoveryDays)
            )
            .tint(Theme.teal)
        }
    }
}
