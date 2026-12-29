import Charts
import SwiftUI

extension MuscleGroup {
    var symbol: String {
        switch self {
        case .cardio: return "figure.run"
        case .mobility: return "figure.flexibility"
        case .core: return "figure.core.training"
        case .legs, .glutes: return "figure.strengthtraining.functional"
        default: return "dumbbell"
        }
    }
}

extension TrainingRecord {
    func text(_ language: PulseLanguage) -> String { value(value, language) }
    func gain(_ language: PulseLanguage) -> String { "+" + value(value - previous, language) }

    private func value(_ number: Double, _ language: PulseLanguage) -> String {
        switch kind {
        case .weight, .oneRepMax: return TrainingFormat.number(number, language) + " kg"
        case .reps: return "\(Int(number)) " + (language == .de ? "Wdh." : "reps")
        case .distance: return TrainingFormat.number(number / 1000, language, 2) + " km"
        }
    }

    func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch kind {
        case .weight: return de ? "Schwerster Satz" : "Heaviest set"
        case .oneRepMax: return de ? "Geschätztes Maximum" : "Estimated max"
        case .reps: return de ? "Meiste Wiederholungen" : "Most reps"
        case .distance: return de ? "Längste Strecke" : "Longest distance"
        }
    }
}

extension ProgressMeasure {
    func text(_ value: Double, _ language: PulseLanguage) -> String {
        switch self {
        case .oneRepMax, .weight: return TrainingFormat.number(value, language) + " kg"
        case .reps: return "\(Int(value)) " + (language == .de ? "Wdh." : "reps")
        case .distance: return TrainingFormat.number(value / 1000, language, 1) + " km"
        case .duration: return TrainingFormat.duration(value)
        }
    }

    func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .oneRepMax: return de ? "Geschätztes Maximum" : "Estimated max"
        case .weight: return de ? "Gewicht" : "Weight"
        case .reps: return de ? "Wiederholungen" : "Reps"
        case .distance: return de ? "Strecke" : "Distance"
        case .duration: return de ? "Dauer" : "Duration"
        }
    }
}

/// Übungen einer Einheit mit ihren Sätzen; neue Bestwerte tragen einen Pokal.
struct WorkoutRows: View {
    @Environment(AppModel.self) private var model
    let workout: LoggedWorkout
    var records: [TrainingRecord] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(workout.exercises) { exercise in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: exercise.muscle.symbol).foregroundStyle(Theme.strainBlue).frame(width: 24).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ExerciseCatalog.label(key: exercise.key, fallback: exercise.name, model.language))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary)
                        Text(exercise.summary(model.language)).font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 6)
                    if let record = records.first(where: { $0.exerciseKey == exercise.key }) {
                        Label(record.gain(model.language), systemImage: "trophy.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.yellow)
                            .accessibilityLabel(model.loc("Neuer Bestwert, ", "New record, ") + record.gain(model.language))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let note = workout.note { Text(note).font(.footnote).foregroundStyle(Theme.textSecondary) }
        }
    }
}

// MARK: - Karte auf der Heute-Seite

struct TrainingHomeCard: View {
    @Environment(AppModel.self) private var model
    private let log = TrainingLog.shared

    var body: some View {
        let overview = TrainingAnalyzer.overview(log.data, today: DayKey.today(), language: model.language)
        let today = log.data.workouts.filter { $0.day == model.selectedDayKey }
        NavigationLink { TrainingView() } label: {
            SectionCard("Training") {
                if log.data.workouts.isEmpty {
                    Text(model.loc("Sag dem Coach, was du trainiert hast, z. B. „3 × 8 Bankdrücken mit 60 kg“. Hier siehst du dann deinen Fortschritt.",
                                   "Tell the coach what you trained, e.g. “3 × 8 bench press at 60 kg”. Your progress then shows up here."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.leading)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        TrainingWeekRow(overview: overview)
                        if let workout = today.last {
                            Divider().overlay(Theme.stroke)
                            WorkoutRows(workout: workout, records: TrainingAnalyzer.records(in: workout, all: log.data.workouts))
                        } else if let hint = overview.hints.first {
                            TrainingHintRow(hint: hint)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// Einheiten, Sätze und Gewicht (oder Strecke) dieser Woche.
struct TrainingWeekRow: View {
    @Environment(AppModel.self) private var model
    let overview: TrainingOverview

    var body: some View {
        if let week = overview.weeks.last {
            let before = overview.weeks.dropLast().last
            HStack(alignment: .top, spacing: 12) {
                StatCell(label: model.loc("Einheiten", "Sessions"), value: "\(week.sessions)", sub: before.map { last("\($0.sessions)") })
                if week.sets > 0 || (before?.sets ?? 0) > 0 {
                    StatCell(label: model.loc("Sätze", "Sets"), value: "\(week.sets)", sub: before.map { last("\($0.sets)") })
                }
                if week.volume > 0 || (before?.volume ?? 0) > 0 {
                    StatCell(label: model.loc("Bewegt", "Volume"), value: tons(week.volume), sub: before.map { last(tons($0.volume)) })
                }
                if week.cardioMeters > 0 || (before?.cardioMeters ?? 0) > 0 {
                    StatCell(label: model.loc("Strecke", "Distance"), value: km(week.cardioMeters), sub: before.map { last(km($0.cardioMeters)) })
                }
            }
        }
    }

    private func last(_ value: String) -> String { model.loc("Vorw. ", "Last wk ") + value }
    private func tons(_ kg: Double) -> String {
        kg >= 1000 ? TrainingFormat.number(kg / 1000, model.language) + " t" : "\(Int(kg)) kg"
    }
    private func km(_ meters: Double) -> String { TrainingFormat.number(meters / 1000, model.language) + " km" }
}

struct TrainingHintRow: View {
    @Environment(AppModel.self) private var model
    let hint: TrainingOverview.Hint

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.footnote).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.leading)
        }
    }

    private var symbol: String {
        switch hint {
        case .neglected: return "clock.arrow.circlepath"
        case .plateau: return "equal.circle"
        case .rising: return "arrow.up.right.circle"
        case .jump: return "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch hint {
        case .rising: return Theme.green
        case .jump: return Theme.orange
        default: return Theme.textSecondary
        }
    }

    private var text: String {
        switch hint {
        case .neglected(let group, let days):
            return model.loc("\(group.label(.de)) zuletzt vor \(days) Tagen trainiert.", "\(group.label(.en)) last trained \(days) days ago.")
        case .plateau(let name, let count):
            return model.loc("\(name): seit \(count) Einheiten etwa gleich stark.", "\(name): about the same for \(count) sessions.")
        case .rising(let name, let percent):
            return model.loc("\(name): \(Int(percent.rounded())) % stärker als in den drei Einheiten davor.", "\(name): up \(Int(percent.rounded()))% on the three sessions before.")
        case .jump(let percent):
            return model.loc("Letzte Woche \(Int(percent.rounded())) % mehr Gewicht bewegt als üblich.", "You moved \(Int(percent.rounded()))% more weight last week than usual.")
        }
    }
}

// MARK: - Trainingsseite

/// Passt sich den Einträgen an: Welche Abschnitte erscheinen und in welcher
/// Reihenfolge, bestimmt `TrainingAnalyzer.overview`.
struct TrainingView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: LoggedWorkout?
    @State private var showAll = false
    private let log = TrainingLog.shared

    var body: some View {
        let overview = TrainingAnalyzer.overview(log.data, today: DayKey.today(), language: model.language)
        ScrollView {
            VStack(spacing: 14) {
                if log.isUnreadable {
                    SectionCard {
                        Text(model.loc("Das Trainingstagebuch lässt sich nicht lesen. Pulse schreibt nichts hinein, damit nichts verloren geht.", "The training log cannot be read. Pulse writes nothing to it so nothing gets lost."))
                            .font(.footnote).foregroundStyle(Theme.textPrimary)
                    }
                } else if log.data.workouts.isEmpty {
                    empty
                }
                ForEach(overview.sections, id: \.self) { section(for: $0, overview) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Training")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = LoggedWorkout(day: DayKey.today(), exercises: []) } label: { Image(systemName: "plus") }
                    .accessibilityLabel(model.loc("Training eintragen", "Log training"))
                    .disabled(log.isUnreadable)
            }
        }
        .sheet(item: $editing) { WorkoutEditor(workout: $0) }
    }

    private var empty: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "dumbbell").font(.title2).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                Text(model.loc("Noch nichts eingetragen", "Nothing logged yet")).font(.headline).foregroundStyle(Theme.textPrimary)
                Text(model.loc("Erzähl dem Coach, was du gemacht hast, getippt oder gesprochen: „Bankdrücken 3 × 8 mit 60 kg, danach 5 km gelaufen in 27 Minuten“. Diese Seite baut sich dann aus deinen Einträgen auf.",
                               "Tell the coach what you did, typed or spoken: “Bench press 3 × 8 at 60 kg, then ran 5 km in 27 minutes”. This page then builds itself from your entries."))
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    @ViewBuilder
    private func section(for kind: TrainingOverview.Section, _ overview: TrainingOverview) -> some View {
        switch kind {
        case .goals: SectionCard(model.loc("Ziele", "Goals")) { goals(overview.goals) }
        case .records: SectionCard(model.loc("Neue Bestwerte", "New records")) { records(overview.records) }
        case .week:
            SectionCard(model.loc("Diese Woche", "This week")) {
                VStack(alignment: .leading, spacing: 14) {
                    TrainingWeekRow(overview: overview)
                    ForEach(overview.hints, id: \.self) { TrainingHintRow(hint: $0) }
                }
            }
        case .muscles: SectionCard(model.loc("Sätze je Muskelgruppe, 7 Tage", "Sets per muscle group, 7 days")) { muscles(overview.muscles) }
        case .exercises: SectionCard(model.loc("Kraft", "Strength")) { progress(overview.strength) }
        case .cardio: SectionCard(model.loc("Ausdauer & Beweglichkeit", "Cardio & mobility")) { progress(overview.cardio) }
        case .volume: SectionCard(model.loc("Bewegtes Gewicht je Woche", "Weight moved per week")) { volume(overview.weeks) }
        case .calendar: SectionCard(model.loc("12 Wochen", "12 weeks")) { ActivityCalendar(activity: overview.activity) }
        case .sessions: SectionCard(model.loc("Einheiten", "Sessions")) { sessions }
        }
    }

    private func goals(_ goals: [GoalProgress]) -> some View {
        VStack(spacing: 14) {
            ForEach(goals) { item in
                let measure: ProgressMeasure = item.goal.kind == .oneRepMax ? .oneRepMax : item.goal.kind == .reps ? .reps : .distance
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(ExerciseCatalog.label(key: item.goal.exerciseKey, fallback: item.goal.exerciseName, model.language))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text("\(item.current.map { measure.text($0, model.language) } ?? "–") / \(measure.text(item.goal.target, model.language))")
                            .font(.system(.footnote, design: .rounded).weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    }
                    ProgressView(value: item.fraction).tint(item.fraction >= 1 ? Theme.green : Theme.strainBlue)
                    HStack {
                        Text(measure.label(model.language))
                        Spacer()
                        if let day = item.goal.byDay { Text(model.loc("bis ", "by ") + Fmt.dayShort(day)) }
                    }
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
                .contextMenu {
                    Button(model.loc("Ziel löschen", "Delete goal"), systemImage: "trash", role: .destructive) {
                        try? log.change { data in data.goals.removeAll { $0.id == item.goal.id } }
                    }
                }
            }
        }
    }

    private func records(_ records: [TrainingRecord]) -> some View {
        VStack(spacing: 12) {
            ForEach(Array(records.prefix(4).enumerated()), id: \.offset) { _, record in
                HStack(spacing: 12) {
                    Image(systemName: "trophy.fill").foregroundStyle(Theme.yellow).frame(width: 26).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ExerciseCatalog.label(key: record.exerciseKey, fallback: record.exerciseName, model.language))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary)
                        Text("\(record.label(model.language)) · \(Fmt.dayShort(record.day))").font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(record.text(model.language)).font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(Theme.textPrimary)
                        Text(record.gain(model.language)).font(.caption).foregroundStyle(Theme.green)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func muscles(_ muscles: [TrainingOverview.Muscle]) -> some View {
        let top = max(muscles.map { max(Double($0.sets), $0.usual) }.max() ?? 1, 1)
        return VStack(spacing: 10) {
            ForEach(muscles) { muscle in
                HStack(spacing: 10) {
                    Text(muscle.group.label(model.language)).font(.footnote).foregroundStyle(Theme.textPrimary).frame(width: 82, alignment: .leading)
                    GeometryReader { area in
                        Capsule().fill(Theme.cardElevated)
                        Capsule().fill(Theme.strainBlue).frame(width: muscle.sets == 0 ? 0 : max(6, area.size.width * Double(muscle.sets) / top))
                        if muscle.usual > 0 {
                            Rectangle().fill(Theme.textPrimary).frame(width: 2, height: 14)
                                .offset(x: min(area.size.width - 2, area.size.width * muscle.usual / top), y: -3)
                        }
                    }
                    .frame(height: 8)
                    Text("\(muscle.sets)").font(.system(.footnote, design: .rounded).weight(.semibold)).foregroundStyle(Theme.textPrimary).frame(width: 26, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.loc("\(muscle.group.label(.de)): \(muscle.sets) Sätze, üblich \(Int(muscle.usual.rounded()))", "\(muscle.group.label(.en)): \(muscle.sets) sets, usually \(Int(muscle.usual.rounded()))"))
            }
            Text(model.loc("Strich = dein Schnitt der vier Wochen davor", "Line = your average over the four weeks before"))
                .font(.caption2).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func progress(_ items: [ExerciseProgress]) -> some View {
        VStack(spacing: 0) {
            ForEach(items.prefix(showAll ? 60 : 5)) { item in
                NavigationLink { ExerciseDetailView(exerciseKey: item.key) } label: { ExerciseRow(item: item) }.buttonStyle(.plain)
                if item.id != items.prefix(showAll ? 60 : 5).last?.id { Divider().overlay(Theme.stroke) }
            }
            if items.count > 5, !showAll {
                Button(model.loc("Alle \(items.count) zeigen", "Show all \(items.count)")) { showAll = true }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary).frame(minHeight: 40)
            }
        }
    }

    private func volume(_ weeks: [TrainingOverview.Week]) -> some View {
        Chart(weeks, id: \.start) { week in
            BarMark(x: .value("w", DayKey.date(from: week.start) ?? Date(), unit: .weekOfYear), y: .value("kg", week.volume))
                .cornerRadius(3)
                .foregroundStyle(week.start == weeks.last?.start ? Theme.strainBlue.opacity(0.45) : Theme.strainBlue)
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: model.language.localeIdentifier)))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel { if let kg = value.as(Double.self) { Text(TrainingFormat.number(kg / 1000, model.language) + " t") } }
            }
        }
        .frame(height: 150)
    }

    private var sessions: some View {
        VStack(spacing: 0) {
            let list = Array(log.data.workouts.reversed().prefix(showAll ? 400 : 6))
            ForEach(list) { workout in
                Button { editing = workout } label: {
                    HStack(spacing: 12) {
                        Image(systemName: workout.exercises.first?.muscle.symbol ?? "dumbbell").foregroundStyle(Theme.strainBlue).frame(width: 26).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(workout.displayTitle(model.language)).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                            Text(details(workout)).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if workout.id != list.last?.id { Divider().overlay(Theme.stroke) }
            }
        }
    }

    /// Mit Puls und Belastung, wenn die Uhr zur selben Zeit etwas aufgezeichnet hat.
    private func details(_ workout: LoggedWorkout) -> String {
        var parts = [Fmt.dayShort(workout.day), workout.setCount == 1 ? model.loc("1 Satz", "1 set") : model.loc("\(workout.setCount) Sätze", "\(workout.setCount) sets")]
        if workout.volume > 0 { parts.append("\(TrainingFormat.number(workout.volume, model.language, 0)) kg") }
        let recorded = model.store.days[workout.day]?.workouts ?? []
        let match = recorded.count == 1 ? recorded.first : recorded.first { item in
            workout.time.map { abs(minutes($0) - minutes(Fmt.clock(item.start))) <= 60 } ?? false
        }
        if let heart = match?.averageHR { parts.append("Ø \(Int(heart.rounded())) bpm") }
        if let strain = match?.strain { parts.append("Strain \(TrainingFormat.number(strain, model.language))") }
        return parts.joined(separator: " · ")
    }

    private func minutes(_ clock: String) -> Int {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1000
    }
}

private struct ExerciseRow: View {
    @Environment(AppModel.self) private var model
    let item: ExerciseProgress

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(item.lastSets).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if item.points.count > 1 {
                Chart(Array(item.points.suffix(12).enumerated()), id: \.offset) { index, point in
                    LineMark(x: .value("i", index), y: .value("v", point.value)).foregroundStyle(color).interpolationMethod(.monotone)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: .automatic(includesZero: false))
                .frame(width: 56, height: 26)
                .accessibilityHidden(true)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(item.measure.text(item.latest, model.language)).font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(Theme.textPrimary)
                if let change = item.change {
                    Text("\(change >= 0 ? "+" : "")\(TrainingFormat.number(change, model.language)) %").font(.caption).foregroundStyle(color)
                }
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch item.trend {
        case .up: return Theme.green
        case .down: return Theme.orange
        default: return Theme.textSecondary
        }
    }
}

/// Zwölf Wochen als Raster, Montag oben.
private struct ActivityCalendar: View {
    @Environment(AppModel.self) private var model
    let activity: [String: Int]

    var body: some View {
        let today = DayKey.today()
        let start = DayKey.addDays(TrainingAnalyzer.monday(of: today), -77)
        let top = Double(max(activity.values.max() ?? 1, 1))
        HStack(spacing: 5) {
            ForEach(0..<12, id: \.self) { week in
                VStack(spacing: 5) {
                    ForEach(0..<7, id: \.self) { day in
                        let key = DayKey.addDays(start, week * 7 + day)
                        let count = activity[key] ?? 0
                        RoundedRectangle(cornerRadius: 4)
                            .fill(key > today ? Color.clear : count == 0 ? Theme.cardElevated : Theme.strainBlue.opacity(0.35 + 0.65 * Double(count) / top))
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.loc("\(activity.keys.filter { $0 >= start }.count) Trainingstage in 12 Wochen", "\(activity.keys.filter { $0 >= start }.count) training days in 12 weeks"))
    }
}

// MARK: - Eine Übung

struct ExerciseDetailView: View {
    @Environment(AppModel.self) private var model
    let exerciseKey: String
    private let log = TrainingLog.shared

    var body: some View {
        ScrollView {
            if let item = TrainingAnalyzer.progress(of: exerciseKey, in: log.data.workouts, language: model.language) {
                VStack(spacing: 14) {
                    SectionCard(item.measure.label(model.language)) {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .top) {
                                StatCell(label: model.loc("Zuletzt", "Latest"), value: item.measure.text(item.latest, model.language))
                                StatCell(label: model.loc("Bestwert", "Best"), value: item.measure.text(item.best, model.language))
                                StatCell(label: model.loc("Einheiten", "Sessions"), value: "\(item.sessions)")
                            }
                            if item.points.count > 1 { chart(item) }
                            if item.measure == .oneRepMax {
                                Text(model.loc("Aus Gewicht und Wiederholungen geschätzt (Epley), bis 12 Wiederholungen.", "Estimated from weight and reps (Epley), up to 12 reps."))
                                    .font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    SectionCard(model.loc("Verlauf", "History")) {
                        VStack(spacing: 10) {
                            ForEach(log.data.workouts.reversed().filter { $0.exercises.contains { $0.key == exerciseKey } }.prefix(60)) { workout in
                                HStack(alignment: .top) {
                                    Text(Fmt.dayShort(workout.day)).foregroundStyle(Theme.textSecondary).frame(width: 74, alignment: .leading)
                                    Text(workout.exercises.filter { $0.key == exerciseKey }.map { $0.summary(model.language) }.joined(separator: ", ")).foregroundStyle(Theme.textPrimary)
                                    Spacer(minLength: 0)
                                }
                                .font(.footnote)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .padding(16)
                .navigationTitle(item.name)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }

    private func chart(_ item: ExerciseProgress) -> some View {
        let scale = item.measure == .distance ? 1000.0 : item.measure == .duration ? 60 : 1
        return Chart(item.points, id: \.day) { point in
            let date = DayKey.date(from: point.day) ?? Date()
            LineMark(x: .value("d", date), y: .value("v", point.value / scale)).foregroundStyle(Theme.strainBlue).interpolationMethod(.monotone)
            PointMark(x: .value("d", date), y: .value("v", point.value / scale)).foregroundStyle(Theme.strainBlue).symbolSize(24)
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: model.language.localeIdentifier)))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel()
            }
        }
        .frame(height: 190)
    }
}
