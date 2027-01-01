import SwiftUI

extension Nutrient {
    var color: Color {
        switch self {
        case .calories: return Theme.orange
        case .protein: return Theme.strainBlue
        case .sugar: return Theme.sleepPurple
        }
    }

    /// „1.420 kcal“, „86 g“
    func text(_ value: Double, _ language: PulseLanguage) -> String {
        TrainingFormat.number(value, language, 0) + " " + unit
    }

    /// Was noch fehlt oder schon zu viel ist.
    func remainder(_ value: Double, goal: Double, _ language: PulseLanguage) -> String {
        let de = language == .de
        let left = (goal - value).rounded()
        if left >= 1 { return text(left, language) + (isLimit ? (de ? " frei" : " left") : (de ? " übrig" : " to go")) }
        if left > -1 || self == .protein { return de ? "Ziel erreicht" : "Goal reached" }
        return text(-left, language) + (de ? " drüber" : " over")
    }
}

/// Tab „Ernährung“: Kalorien, Eiweiß und Zucker des Tages gegen die Ziele,
/// darunter die Einträge und der Verlauf.
struct DietView: View {
    @Environment(AppModel.self) private var model
    @State private var day = DayKey.today()
    @State private var followsToday = true
    @State private var isAdding = false
    @State private var showGoals = false
    @State private var editing: FoodEntry?
    @Environment(\.scenePhase) private var scenePhase
    private let log = DietLog.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    dayPicker
                    if log.isUnreadable {
                        SectionCard {
                            Text(model.loc("Das Ernährungstagebuch lässt sich nicht lesen. Pulse schreibt nichts hinein, damit nichts verloren geht.", "The food log cannot be read. Pulse writes nothing to it so nothing gets lost."))
                                .font(.footnote).foregroundStyle(Theme.textPrimary)
                        }
                    } else {
                        SectionCard { DietSummary(total: log.data.total(on: day), goals: model.dietTargets) }
                        addButton
                        meals
                        if !log.data.entries.isEmpty { DietHistoryCard() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle(model.loc("Ernährung", "Diet"))
            .navigationBarTitleDisplayMode(.inline)
            .coachEntry()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showGoals = true } label: { Image(systemName: "target") }
                        .accessibilityLabel(model.loc("Tagesziele", "Daily goals"))
                        .disabled(log.isUnreadable)
                }
            }
            .sheet(isPresented: $isAdding) { FoodAddSheet(day: day) }
            .sheet(isPresented: $showGoals) { DietGoalsSheet() }
            .sheet(item: $editing) { FoodEditor(entry: $0, isNew: false) }
            // Nach Mitternacht soll nichts auf gestern landen.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, followsToday { day = DayKey.today() }
            }
        }
    }

    private var dayPicker: some View {
        HStack {
            step(-1, "chevron.left", model.loc("Vorheriger Tag", "Previous day"))
            Spacer()
            Text(Fmt.dayTitle(day)).font(.headline).foregroundStyle(Theme.textPrimary)
            Spacer()
            step(1, "chevron.right", model.loc("Nächster Tag", "Next day")).disabled(day >= DayKey.today())
        }
    }

    private func step(_ days: Int, _ symbol: String, _ label: String) -> some View {
        Button {
            day = DayKey.addDays(day, days)
            followsToday = day == DayKey.today()
        } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .tint(Theme.textPrimary)
        .accessibilityLabel(label)
    }

    private var addButton: some View {
        Button { isAdding = true } label: {
            Label(model.loc("Essen hinzufügen", "Add food"), systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(Theme.bg)
                .background(Capsule().fill(Theme.textPrimary))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var meals: some View {
        let entries = log.data.entries(on: day)
        if entries.isEmpty {
            Text(model.loc("Noch nichts eingetragen. Du kannst es auch dem Coach sagen: „Zwei Eier und ein Vollkornbrot“.", "Nothing logged yet. You can also tell the coach: “Two eggs and a slice of wholegrain bread”."))
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.vertical, 8)
        } else {
            SectionCard {
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        Button { editing = entry } label: { FoodRow(entry: entry) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(model.loc("Löschen", "Delete"), systemImage: "trash", role: .destructive) {
                                    try? log.change { data in data.entries.removeAll { $0.id == entry.id } }
                                }
                            }
                        if entry.id != entries.last?.id { Divider().overlay(Theme.stroke) }
                    }
                }
            }
        }
    }
}

/// Ring für die Kalorien, Balken für Eiweiß und Zucker.
struct DietSummary: View {
    @Environment(AppModel.self) private var model
    let total: Nutrients
    let goals: Nutrients

    var body: some View {
        HStack(spacing: 20) {
            RingGauge(progress: total.kcal / max(goals.kcal, 1), color: Nutrient.calories.color, lineWidth: 11) {
                VStack(spacing: 1) {
                    Text(TrainingFormat.number(total.kcal, model.language, 0))
                        .font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(Theme.textPrimary)
                        .contentTransition(.numericText())
                    Text(model.loc("von \(goal)", "of \(goal)")).font(.caption2).foregroundStyle(Theme.textSecondary)
                }
                .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 18)
            }
            .frame(width: 136, height: 136)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.loc("Kalorien: ", "Calories: ") + "\(Nutrient.calories.text(total.kcal, model.language)), " + model.loc("Ziel ", "goal ") + goal)
            VStack(alignment: .leading, spacing: 18) {
                row(.protein)
                row(.sugar)
            }
        }
        .animation(.snappy, value: total)
    }

    private var goal: String { Nutrient.calories.text(goals.kcal, model.language) }

    private func row(_ nutrient: Nutrient) -> some View {
        let value = total[nutrient], goal = goals[nutrient]
        let over = nutrient.isLimit && value > goal
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(nutrient.label(model.language)).font(.footnote).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                Text(nutrient.text(value, model.language)).font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(Theme.textPrimary)
            }
            GeometryReader { area in
                Capsule().fill(nutrient.color.opacity(0.14))
                Capsule().fill(over ? Theme.red : nutrient.color).frame(width: value <= 0 ? 0 : max(6, area.size.width * min(1, value / max(goal, 1))))
            }
            .frame(height: 6)
            Text(nutrient.remainder(value, goal: goal, model.language)).font(.caption2).foregroundStyle(over ? Theme.red : Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct FoodRow: View {
    @Environment(AppModel.self) private var model
    let entry: FoodEntry
    /// Listen bringen eigenen Abstand mit.
    var padding: CGFloat = 10

    var body: some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer(minLength: 0)
                Text(Nutrient.calories.text(entry.nutrients.kcal, model.language))
                    .font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(Theme.textPrimary).fixedSize()
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(details).lineLimit(1)
                Spacer(minLength: 0)
                Text(DietText.macros(entry.nutrients, model.language)).lineLimit(1).layoutPriority(1)
            }
            .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, padding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        [entry.time, entry.grams.map { TrainingFormat.number($0, model.language, 0) + " g" }, entry.isEstimate ? model.loc("geschätzt", "estimate") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

enum DietText {
    static func macros(_ value: Nutrients, _ language: PulseLanguage) -> String {
        // Mitten im Satz schreibt Englisch klein, Deutsch groß.
        [Nutrient.protein, .sugar].map { nutrient in
            let label = nutrient.label(language)
            return "\(TrainingFormat.number(value[nutrient], language, 0)) g \(language == .de ? label : label.lowercased())"
        }.joined(separator: " · ")
    }
}

/// Woche: Balken je Tag mit Ziellinie, Tage ohne Eintrag bleiben leer.
/// 12 Stunden: was man wann gegessen hat.
private struct DietHistoryCard: View {
    @Environment(AppModel.self) private var model
    @State private var nutrient = Nutrient.calories
    @State private var viewport: ZoomViewport?

    var body: some View {
        SectionCard(model.loc("Verlauf", "History")) {
            VStack(alignment: .leading, spacing: 14) {
                Picker(model.loc("Wert", "Value"), selection: $nutrient) {
                    ForEach(Nutrient.allCases) { Text($0.label(model.language)).tag($0) }
                }
                .pickerStyle(.segmented)
                if let viewport {
                    ZoomLevelPicker(viewport: viewport)
                    ZoomChart(content: content, viewport: viewport, height: 170, accessibilityName: nutrient.label(model.language))
                        .id(nutrient)
                }
                Text((nutrient.isLimit ? model.loc("Gestrichelt: Obergrenze ", "Dashed: daily limit ") : model.loc("Gestrichelt: Tagesziel ", "Dashed: daily goal "))
                    + nutrient.text(model.dietTargets[nutrient], model.language))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .onAppear {
            let bounds = ZoomViewport.bounds(from: DietLog.shared.data.entries.map(\.day).min())
            if let viewport { viewport.setBounds(bounds) } else { viewport = ZoomViewport(span: ChartLevel.week.span, bounds: bounds) }
        }
    }

    private static let mealLimit = 1.6 * ChartMath.day

    private var content: ZoomChartContent {
        let data = DietLog.shared.data
        let today = DayKey.today()
        let nutrient = nutrient
        let language = model.language
        let goal = model.dietTargets[nutrient]
        let days = data.totals(from: "", to: today).map { (key: $0.day, value: $0.total[nutrient]) }

        // Gleichzeitig Eingetragenes ist eine Mahlzeit.
        var byTime: [Double: Double] = [:]
        for entry in data.entries {
            guard let time = entry.eatenAt?.timeIntervalSinceReferenceDate else { continue }
            byTime[time, default: 0] += entry.nutrients[nutrient]
        }
        let meals: [ChartPoint] = byTime.keys.sorted().map { time in
            let amount = byTime[time] ?? 0
            return ChartPoint(x0: time - 1200, x1: time + 1200, lo: amount, mean: amount, hi: amount)
        }
        let mealLOD = ChartLOD(unit: .sample, maxSpan: Self.mealLimit, points: meals)
        let noGoal = ChartLOD(unit: .sample, maxSpan: Self.mealLimit, points: [])
        var bars = ZoomSeries(
            id: nutrient.rawValue, name: nutrient.label(language), color: nutrient.color, style: .bars,
            lods: [mealLOD] + ChartBuilder.calendarLODs(days),
            colorForValue: { nutrient.isLimit && $0 > goal ? Theme.red : nutrient.color },
            format: { nutrient.text($0, language) }
        )
        bars.summed = [.sample]
        // Heute ist noch nicht vorbei und würde den Schnitt drücken.
        bars.openFrom = DayKey.date(from: today)?.timeIntervalSinceReferenceDate

        let first = min(days.first?.key ?? today, DayKey.addDays(today, -14))
        let goals = DayKey.keys(from: first, to: today).map { (key: $0, value: goal) }
        let line = ZoomSeries(
            id: "goal", name: model.loc("Ziel", "Goal"), color: Theme.textSecondary, style: .dashed,
            lods: [noGoal] + ChartBuilder.calendarLODs(goals),
            lineWidth: 1,
            format: { nutrient.text($0, language) }, showsInReadout: false
        )
        return ZoomChartContent(
            series: [bars, line],
            domain: .fitted(minimum: max(goal * 0.2, 1), floor: 0),
            axisFormat: { TrainingFormat.number($0, language, 0) }
        )
    }
}

private extension FoodEntry {
    /// Ohne Uhrzeit zählt, wann es eingetragen wurde, sofern am selben Tag.
    var eatenAt: Date? {
        if let time {
            let parts = time.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, let midnight = DayKey.date(from: day) else { return nil }
            return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: midnight)
        }
        return DayKey.string(from: loggedAt) == day ? loggedAt : nil
    }
}

/// Eigene Ziele; leere Felder folgen dem Vorschlag aus dem Profil.
private struct DietGoalsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var goals = DietLog.shared.data.goals
    @State private var failed = false

    var body: some View {
        let suggested = model.suggestedDiet
        NavigationStack {
            Form {
                Section {
                    row(.calories, $goals.kcal, suggested)
                    row(.protein, $goals.protein, suggested)
                    row(.sugar, $goals.sugar, suggested)
                } footer: {
                    Text(model.loc(
                        "Leere Felder nutzen den Vorschlag: Kalorien aus Alter, Größe, Gewicht und Geschlecht in deinem Profil (Mifflin-St Jeor, normal aktiver Tag), Eiweiß mit 1,6 g je kg. Zucker ist eine Obergrenze und zählt allen Zucker wie auf der Packung, auch aus Obst; 90 g ist der EU-Referenzwert. Das sind grobe Schätzungen, keine medizinische Beratung.",
                        "Empty fields use the suggestion: calories from the age, height, weight and sex in your profile (Mifflin-St Jeor, a normally active day), protein at 1.6 g per kg. Sugar is an upper limit and counts all sugar as on a food label, including fruit; 90 g is the EU reference intake. These are rough estimates, not medical advice."
                    ))
                }
                .themedRows()
            }
            .themedList()
            .navigationTitle(model.loc("Tagesziele", "Daily goals"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.loc("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(model.loc("Sichern", "Save"), action: save) }
            }
            .saveFailedAlert($failed)
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ nutrient: Nutrient, _ value: Binding<Double?>, _ suggested: Nutrients) -> some View {
        NumberRow(label: nutrient.isLimit ? model.loc("Zucker, höchstens", "Sugar, at most") : nutrient.label(model.language), unit: nutrient.unit, value: value,
                  placeholder: TrainingFormat.number(suggested[nutrient], model.language, 0))
    }

    private func save() {
        var goals = goals
        if (goals.kcal ?? 0) <= 0 { goals.kcal = nil }
        if (goals.protein ?? 0) <= 0 { goals.protein = nil }
        // 0 g Zucker ist ein mögliches Ziel.
        do {
            try DietLog.shared.change { $0.goals = goals }
            dismiss()
        } catch { failed = true }
    }
}

/// Zeile mit Zahl. Übernimmt schon beim Tippen, Komma und Punkt gehen beide.
struct NumberRow: View {
    @Environment(AppModel.self) private var model
    let label: String
    let unit: String
    @Binding var value: Double?
    var placeholder = "0"
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text(label).foregroundStyle(Theme.textPrimary)
            TextField(placeholder, text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .accessibilityLabel(label)
            Text(unit).foregroundStyle(Theme.textSecondary).frame(minWidth: 32, alignment: .leading)
        }
        .onAppear { text = shown }
        .onChange(of: text) { if focused { value = parsed } }
        .onChange(of: value) { if !focused || value != parsed { text = shown } }
    }

    private var parsed: Double? {
        guard let number = Double(text.replacingOccurrences(of: ",", with: ".")), number.isFinite, number >= 0 else { return nil }
        return min(number, 20_000)
    }

    /// Ohne Tausenderpunkt, sonst läse `parsed` ihn als Komma.
    private var shown: String {
        guard let value else { return "" }
        let rounded = (value * 10).rounded() / 10
        let plain = rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
        return model.language == .de ? plain.replacingOccurrences(of: ".", with: ",") : plain
    }
}

private struct SaveFailedAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.alert(model.loc("Konnte nicht gesichert werden", "Could not be saved"), isPresented: $isPresented) {
            Button("OK", role: .cancel) {}
        }
    }
}

extension View {
    func saveFailedAlert(_ isPresented: Binding<Bool>) -> some View { modifier(SaveFailedAlert(isPresented: isPresented)) }
}
