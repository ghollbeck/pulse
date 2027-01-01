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
        let sessions = model.fitnessSessions(from: DayKey.addDays(TrainingAnalyzer.monday(of: DayKey.today()), -7))
        NavigationLink { TrainingView() } label: {
            SectionCard("Fitness") {
                if log.data.workouts.isEmpty, !sessions.contains(where: \.isTraining) {
                    Text(model.loc("Sag dem Coach, was du trainiert hast, z. B. „3 × 8 Bankdrücken mit 60 kg“. Hier siehst du dann deinen Fortschritt.",
                                   "Tell the coach what you trained, e.g. “3 × 8 bench press at 60 kg”. Your progress then shows up here."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.leading)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        TrainingWeekRow(sessions: sessions)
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

extension AppModel {
    /// Uhr, Trainingstagebuch und Journal zusammengeführt.
    func fitnessSessions(from: String? = nil) -> [FitnessSession] {
        FitnessSessions.build(days: store.days, log: TrainingLog.shared.data.workouts, journal: journalEntries, from: from, today: DayKey.today())
    }
}

/// Einheiten, Zeit, Gewicht und Strecke dieser Woche gegen die letzte.
struct TrainingWeekRow: View {
    @Environment(AppModel.self) private var model
    let sessions: [FitnessSession]

    var body: some View {
        let monday = TrainingAnalyzer.monday(of: DayKey.today())
        let list = sessions.filter(\.isTraining)
        let now = list.filter { $0.day >= monday }
        let before = list.filter { $0.day < monday && $0.day >= DayKey.addDays(monday, -7) }
        HStack(alignment: .top, spacing: 12) {
            StatCell(label: model.loc("Einheiten", "Sessions"), value: "\(now.count)", sub: last("\(before.count)"))
            cell(model.loc("Zeit", "Time"), now, before, { $0.totalMinutes ?? 0 }) { Fmt.hm($0) + " h" }
            cell(model.loc("Bewegt", "Volume"), now, before, { $0.logged?.volume ?? 0 }) {
                $0 >= 1000 ? TrainingFormat.number($0 / 1000, model.language) + " t" : "\(Int($0)) kg"
            }
            cell(model.loc("Strecke", "Distance"), now, before, { $0.meters.values.reduce(0, +) }) { TrainingFormat.number($0 / 1000, model.language) + " km" }
        }
    }

    @ViewBuilder
    private func cell(_ label: String, _ now: [FitnessSession], _ before: [FitnessSession], _ value: (FitnessSession) -> Double, _ text: (Double) -> String) -> some View {
        let this = now.map(value).reduce(0, +), previous = before.map(value).reduce(0, +)
        if this > 0 || previous > 0 { StatCell(label: label, value: text(this), sub: last(text(previous))) }
    }

    private func last(_ value: String) -> String { model.loc("Vorw. ", "Last wk ") + value }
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

// MARK: - Fitness

/// Was die Badges oben ausgewählt haben.
private enum FitnessPick: Hashable {
    case all
    case sport(Sport)
    case exercise(String)
}

struct TrainingView: View {
    @Environment(AppModel.self) private var model
    @State private var pick = FitnessPick.all
    @State private var viewport = ZoomViewport(days: 7, firstKey: nil, rhythm: .daily)
    @State private var measure: FitnessMeasure?
    @State private var sessions: [FitnessSession] = []
    @State private var editing: LoggedWorkout?
    @State private var showAll = false
    private let log = TrainingLog.shared

    var body: some View {
        let overview = TrainingAnalyzer.overview(log.data, today: DayKey.today(), language: model.language)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 14) {
                    if log.isUnreadable {
                        SectionCard {
                            Text(model.loc("Das Trainingstagebuch lässt sich nicht lesen. Pulse schreibt nichts hinein, damit nichts verloren geht.", "The training log cannot be read. Pulse writes nothing to it so nothing gets lost."))
                                .font(.footnote).foregroundStyle(Theme.textPrimary)
                        }
                    }
                    badges(overview).id("top")
                    content(overview) { key in
                        pick = .exercise(key)
                        withAnimation(.snappy) { scroll.scrollTo("top", anchor: .top) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Fitness")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = new } label: { Image(systemName: "plus") }
                    .accessibilityLabel(model.loc("Training eintragen", "Log training"))
                    .disabled(log.isUnreadable)
            }
        }
        .sheet(item: $editing) { WorkoutEditor(workout: $0) }
        .onAppear(perform: rebuild)
        .onChange(of: model.chartRevision) { rebuild() }
        .onChange(of: log.data) { rebuild() }
        .onChange(of: model.journalEntries.mapValues { $0.factors.intersection(JournalFactor.training + [.exercised]) }) { rebuild() }
        .onChange(of: pick) {
            measure = nil
            showAll = false
        }
    }

    private func rebuild() {
        sessions = model.fitnessSessions()
        viewport.setBounds(ZoomViewport.bounds(from: sessions.map(\.day).min()))
        // Der letzte Eintrag dieser Übung wurde gelöscht.
        if case .exercise(let key) = pick, !log.data.workouts.contains(where: { $0.exercises.contains { $0.key == key } }) { pick = .all }
    }

    /// Neuer Eintrag, passend zum gewählten Badge vorbereitet.
    private var new: LoggedWorkout {
        var key: String?
        if case .exercise(let picked) = pick { key = picked }
        if case .sport(let sport) = pick { key = ExerciseCatalog.entry(for: sport.rawValue)?.key }
        return entry(day: DayKey.today(), key: key)
    }

    private func entry(day: String, time: String? = nil, key: String?) -> LoggedWorkout {
        let known = key.flatMap { key in ExerciseCatalog.entries.first { $0.key == key } }
        let exercises = known.map { [LoggedExercise(name: model.language == .de ? $0.de : $0.en, key: $0.key, muscle: $0.muscle, sets: [TrainingSet()])] } ?? []
        return LoggedWorkout(day: day, time: time, exercises: exercises)
    }

    // MARK: Badges

    private func badges(_ overview: TrainingOverview) -> some View {
        let used = Dictionary(grouping: sessions.flatMap(\.sports), by: { $0 }).mapValues(\.count)
        let fixed: [Sport] = [.gym, .running, .basketball]
        // Oft Gemachtes zuerst; Gym, Laufen und Basketball stehen immer zur Wahl, Spaziergänge hinten.
        let sports = Sport.allCases.filter { used[$0] != nil || fixed.contains($0) }.enumerated().sorted { a, b in
            (a.element.isTraining ? 0 : 1, -(used[a.element] ?? 0), a.offset) < (b.element.isTraining ? 0 : 1, -(used[b.element] ?? 0), b.offset)
        }.map(\.element)
        return VStack(spacing: 8) {
            BadgeRow {
                FitnessBadge(text: model.loc("Alles", "All"), active: pick == .all) { pick = .all }
                ForEach(sports) { sport in
                    FitnessBadge(text: sport.label(model.language), symbol: sport.symbol, active: pick == .sport(sport) || (sport == .gym && isExercise)) { pick = .sport(sport) }
                }
            }
            if pick == .sport(.gym) || isExercise, !overview.strength.isEmpty {
                BadgeRow {
                    ForEach(overview.strength) { item in
                        FitnessBadge(text: item.name, active: pick == .exercise(item.key)) {
                            pick = pick == .exercise(item.key) ? .sport(.gym) : .exercise(item.key)
                        }
                    }
                }
            }
        }
    }

    private var isExercise: Bool {
        if case .exercise = pick { return true }
        return false
    }

    // MARK: Inhalt

    @ViewBuilder
    private func content(_ overview: TrainingOverview, open: @escaping (String) -> Void) -> some View {
        let today = DayKey.today()
        switch pick {
        case .all:
            let list = sessions.filter(\.isTraining)
            if list.isEmpty {
                empty(nil)
            } else {
                SectionCard(model.loc("Diese Woche", "This week")) {
                    VStack(alignment: .leading, spacing: 14) {
                        TrainingWeekRow(sessions: list)
                        ForEach(overview.hints, id: \.self) { TrainingHintRow(hint: $0) }
                    }
                }
                FitnessCurveCard(curves: FitnessCurves.curves(sessions, sport: nil, today: today), viewport: viewport, measure: $measure)
                times(list)
                if !overview.goals.isEmpty { SectionCard(model.loc("Ziele", "Goals")) { goals(overview.goals) } }
                if !overview.records.isEmpty { SectionCard(model.loc("Neue Bestwerte", "New records")) { records(overview.records) } }
                SectionCard(model.loc("12 Wochen", "12 weeks")) {
                    ActivityCalendar(activity: Dictionary(list.map { ($0.day, 1) }, uniquingKeysWith: +))
                }
            }
        case .sport(let sport):
            let list = sessions.filter { $0.sports.contains(sport) }
            if list.isEmpty {
                empty(sport)
            } else {
                FitnessCurveCard(curves: FitnessCurves.curves(sessions, sport: sport, today: today), viewport: viewport, measure: $measure)
                times(list)
                if sport == .gym {
                    if !overview.strength.isEmpty { SectionCard(model.loc("Kraft", "Strength")) { progress(overview.strength, open) } }
                    if overview.muscles.count >= 2 { SectionCard(model.loc("Sätze je Muskelgruppe, 7 Tage", "Sets per muscle group, 7 days")) { muscles(overview.muscles) } }
                }
                if sport == .walking {
                    Text(model.loc("Spaziergänge erkennt die Uhr von selbst. Sie zählen nicht als Training.", "Your watch detects walks on its own. They don't count as training."))
                        .font(.caption).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .exercise(let key):
            FitnessCurveCard(curves: FitnessCurves.curves(exercise: key, in: log.data.workouts), viewport: viewport, measure: $measure)
            SectionCard(model.loc("Verlauf", "History")) { history(key) }
        }
    }

    private func empty(_ sport: Sport?) -> some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: sport?.symbol ?? "dumbbell.fill").font(.title2).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                Text(sport.map { model.loc("Noch kein \($0.label(.de))", "No \($0.label(.en).lowercased()) yet") } ?? model.loc("Noch nichts eingetragen", "Nothing logged yet"))
                    .font(.headline).foregroundStyle(Theme.textPrimary)
                Text(model.loc("Workouts deiner Uhr und Häkchen aus dem Journal erscheinen hier von selbst. Alles andere trägst du mit + ein oder erzählst es dem Coach.",
                               "Workouts from your watch and journal ticks show up here on their own. Add anything else with +, or tell the coach."))
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    // MARK: Zeiten

    private func times(_ list: [FitnessSession]) -> some View {
        // Gewohnheiten zeigen sich erst über Wochen, unabhängig vom Zoom.
        let recent = list.filter { $0.day >= DayKey.addDays(DayKey.today(), -91) }
        let rows = Array(list.reversed().prefix(showAll ? 400 : 6))
        return SectionCard(model.loc("Wann du trainiert hast", "When you trained")) {
            VStack(alignment: .leading, spacing: 12) {
                if let rhythm = TrainingRhythm(recent) { Text(text(rhythm)).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary) }
                if list.contains(where: { $0.start != nil }) { TrainingTimesChart(sessions: list, viewport: viewport) }
                VStack(spacing: 0) {
                    ForEach(rows) { session in
                        Button { open(session) } label: { FitnessSessionRow(session: session) }.buttonStyle(.plain)
                        if session.id != rows.last?.id { Divider().overlay(Theme.stroke) }
                    }
                }
                if list.count > 6, !showAll {
                    Button(model.loc("Alle \(list.count) zeigen", "Show all \(list.count)")) { showAll = true }
                        .font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary).frame(maxWidth: .infinity, minHeight: 40)
                }
            }
        }
    }

    private func text(_ rhythm: TrainingRhythm) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: model.language.localeIdentifier)
        let days = rhythm.weekdays.map { rhythm.weekdays.count == 1 ? calendar.weekdaySymbols[$0 - 1] : calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        // Auf eine Viertelstunde; genauer wäre es ein Zufallswert.
        let clock = rhythm.hour.map { Fmt.clockFromMinutes(($0 * 4).rounded() * 15) }
        let time = clock.map { model.loc("gegen \($0)", "around \($0)") }
        return model.loc("Meistens ", "Mostly ") + [days.isEmpty ? nil : days, time].compactMap { $0 }.joined(separator: ", ")
    }

    /// Eingetragenes bearbeiten; zu allem anderen lassen sich Übungen nachtragen.
    private func open(_ session: FitnessSession) {
        guard !log.isUnreadable else { return }
        editing = session.logged ?? entry(day: session.day, time: session.start.map(Fmt.clock), key: session.sports.first.flatMap { ExerciseCatalog.entry(for: $0.rawValue)?.key })
    }

    private func history(_ key: String) -> some View {
        VStack(spacing: 0) {
            let list = Array(log.data.workouts.reversed().filter { $0.exercises.contains { $0.key == key } }.prefix(60))
            ForEach(list) { workout in
                Button { editing = workout } label: {
                    HStack(alignment: .top) {
                        Text(Fmt.dayShort(workout.day)).foregroundStyle(Theme.textSecondary).frame(width: 82, alignment: .leading)
                        Text(workout.exercises.filter { $0.key == key }.map { $0.summary(model.language) }.joined(separator: ", "))
                            .foregroundStyle(Theme.textPrimary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.footnote)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                if workout.id != list.last?.id { Divider().overlay(Theme.stroke) }
            }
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

    private func progress(_ items: [ExerciseProgress], _ open: @escaping (String) -> Void) -> some View {
        VStack(spacing: 0) {
            ForEach(items.prefix(8)) { item in
                Button { open(item.key) } label: { ExerciseRow(item: item) }.buttonStyle(.plain)
                if item.id != items.prefix(8).last?.id { Divider().overlay(Theme.stroke) }
            }
        }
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
