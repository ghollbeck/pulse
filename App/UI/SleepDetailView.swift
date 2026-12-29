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
                        napsCard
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
                    if sleep.napMinutes > 1 {
                        Label(model.loc("\(Int(sleep.napMinutes.rounded())) min Nickerchen", "\(Int(sleep.napMinutes.rounded())) min nap"), systemImage: "powersleep")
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

    @ViewBuilder
    private var napsCard: some View {
        if let record = model.selectedRecord, !record.naps.isEmpty {
            SectionCard(model.loc("Nickerchen", "Naps")) {
                VStack(spacing: 8) {
                    ForEach(record.naps, id: \.id) { nap in
                        HStack {
                            Image(systemName: "powersleep")
                                .foregroundStyle(Theme.teal)
                            Text("\(Fmt.clock(nap.start)) – \(Fmt.clock(nap.end))\(model.loc(" Uhr", ""))")
                                .font(.subheadline)
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text("\(Int(nap.minutesAsleep.rounded())) min")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
        }
    }

    private var trendCard: some View {
        MetricChartCard(title: model.loc("Schlaf-Verlauf", "Sleep over time"), metric: .sleep, days: 14, endingAt: model.selectedDayKey, note: model.loc("Zoome auf eine Nacht, um die Schlafphasen zu sehen.", "Zoom in on a night to see its sleep stages."))
    }
}
