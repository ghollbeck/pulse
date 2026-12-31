import SwiftUI

struct SleepDetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    if let sleep = model.sleep(for: model.selectedDayKey), sleep.hasData {
                        heroCard(sleep)
                        sessionsCard
                        statsCard(sleep)
                        if let session = model.selectedRecord?.mainSleep, !session.stages.isEmpty {
                            SectionCard(model.loc("Schlafphasen", "Sleep stages")) {
                                StagesTimelineView(session: session)
                            }
                            SectionCard(model.loc("Verteilung", "Distribution")) {
                                StageDistributionView(stageMinutes: sleep.stageMinutes)
                            }
                        }
                        OvernightHRVCard()
                        trendCard
                    } else {
                        EmptyDataHint(text: model.loc("Kein Schlaf für diesen Tag erfasst.", "No sleep recorded for this day."))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .navigationTitle(model.loc("Schlaf", "Sleep"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func heroCard(_ sleep: SleepAnalysis) -> some View {
        SectionCard {
            HStack(spacing: 20) {
                RingGauge(
                    progress: sleep.performance / 100,
                    color: Theme.sleepPurple,
                    lineWidth: 14
                ) {
                    VStack(spacing: 0) {
                        Text("\(Int(sleep.performance.rounded()))")
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.textPrimary)
                        Text("%")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 132, height: 132)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Fmt.hm(sleep.sleptMinutes)) h")
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(model.loc("von \(Fmt.hm(sleep.needMinutes)) h Bedarf", "of \(Fmt.hm(sleep.needMinutes)) h needed"))
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if let bed = sleep.bedTime, let wake = sleep.wakeTime {
                        Label("\(Fmt.clock(bed)) – \(Fmt.clock(wake))\(model.loc(" Uhr", ""))", systemImage: "moon.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if let parts = model.selectedRecord?.nightSleep, parts.count > 1 {
                        let awake = zip(parts, parts.dropFirst()).reduce(0) { $0 + $1.1.start.timeIntervalSince($1.0.end) / 60 }
                        Label(model.loc("\(parts.count) Teile, \(Int(awake.rounded())) min wach dazwischen", "\(parts.count) parts, \(Int(awake.rounded())) min up in between"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if sleep.napMinutes > 1 {
                        Label(model.loc("inkl. \(Int(sleep.napMinutes.rounded())) min Nickerchen", "incl. \(Int(sleep.napMinutes.rounded())) min nap"), systemImage: "powersleep")
                            .font(.caption)
                            .foregroundStyle(Theme.teal)
                    }
                }
            }
        }
    }

    private func statsCard(_ sleep: SleepAnalysis) -> some View {
        SectionCard(model.loc("Kennzahlen", "Key figures")) {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    StatCell(
                        label: model.loc("Schlafschuld", "Sleep debt"),
                        value: "\(Fmt.hm(sleep.debtAfterMinutes)) h",
                        color: sleep.debtAfterMinutes > 60 ? Theme.orange : Theme.textPrimary
                    )
                    StatCell(
                        label: model.loc("Effizienz", "Efficiency"),
                        value: sleep.efficiency.map { "\(Int($0.rounded())) %" } ?? "–"
                    )
                    StatCell(
                        label: model.loc("Konsistenz", "Consistency"),
                        value: sleep.consistency.map { "\(Int($0.rounded())) %" } ?? "–"
                    )
                }
                HStack(spacing: 12) {
                    StatCell(
                        label: model.loc("Erholsam (Tief + REM)", "Restorative (deep + REM)"),
                        value: "\(Fmt.hm(sleep.restorativeMinutes)) h",
                        color: Theme.sleepPurple
                    )
                    StatCell(
                        label: model.loc("Tiefschlaf", "Deep sleep"),
                        value: "\(Fmt.hm(sleep.stageMinutes[.deep] ?? 0)) h"
                    )
                    StatCell(
                        label: "REM",
                        value: "\(Fmt.hm(sleep.stageMinutes[.rem] ?? 0)) h"
                    )
                }
            }
        }
    }

    /// Jeder gezählte Schlaf des Tages, sobald es mehr als einer ist.
    @ViewBuilder
    private var sessionsCard: some View {
        if let record = model.selectedRecord, record.countedSleep.count > 1 {
            let naps = Set(record.naps.map(\.id))
            let night = record.nightSleep
            SectionCard(model.loc("Alles, was zählt", "Everything counted")) {
                VStack(spacing: 8) {
                    ForEach(record.countedSleep, id: \.id) { session in
                        let isNap = naps.contains(session.id)
                        HStack {
                            Image(systemName: isNap ? "powersleep" : "moon.fill")
                                .foregroundStyle(isNap ? Theme.teal : Theme.sleepPurple)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(isNap ? model.loc("Nickerchen", "Nap")
                                    : session.id == night.first?.id ? model.loc("Nacht", "Night")
                                    : model.loc("Weitergeschlafen", "Back to sleep"))
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.textPrimary)
                                Text("\(Fmt.clock(session.start)) – \(Fmt.clock(session.end))\(model.loc(" Uhr", ""))")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text("\(Fmt.hm(session.minutesAsleep)) h")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(Theme.textPrimary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var trendCard: some View {
        MetricChartCard(title: model.loc("Schlaf-Verlauf", "Sleep over time"), metric: .sleep, days: 14, endingAt: model.selectedDayKey, note: model.loc("Zoome auf eine Nacht, um die Schlafphasen zu sehen.", "Zoom in on a night to see its sleep stages."))
    }
}
