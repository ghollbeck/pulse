import SwiftUI

/// Suchen, antippen, Menge bestätigen. Ohne Suche steht oben, was oft
/// gegessen wird; das Plus trägt es mit der letzten Menge direkt ein.
struct FoodAddSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let day: String
    @State private var query = ""
    @State private var custom: FoodEntry?
    @State private var failed = false

    private static let common = ["egg", "oats", "skyr", "banana", "apple", "bread_wholegrain", "chicken_breast", "rice", "pasta", "potatoes", "salad", "cappuccino", "cola", "chocolate_milk"]

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let favourites = DietLog.shared.data.favourites(limit: trimmed.isEmpty ? 8 : 400).filter {
            trimmed.isEmpty || $0.name.localizedStandardContains(trimmed)
        }.prefix(8)
        let foods = trimmed.isEmpty ? Self.common.compactMap { id in FoodCatalog.all.first { $0.id == id } } : FoodCatalog.search(trimmed, language: model.language)
        NavigationStack {
            List {
                Group {
                    Section {
                        Button { custom = blank(trimmed) } label: {
                            Label(trimmed.isEmpty ? model.loc("Eigene Werte eingeben", "Enter your own values") : model.loc("„\(trimmed)“ mit eigenen Werten", "“\(trimmed)” with your own values"), systemImage: "square.and.pencil")
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }
                    if !favourites.isEmpty {
                        Section(model.loc("Schon gegessen", "Eaten before")) {
                            ForEach(Array(favourites)) { entry in
                                HStack(spacing: 12) {
                                    NavigationLink { AmountView(base: again(entry), portion: entry.grams, done: { dismiss() }) } label: { FoodRow(entry: untimed(entry), padding: 2) }
                                    Button { add(again(entry)) } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                                        .buttonStyle(.borderless).tint(Theme.textPrimary)
                                        .accessibilityLabel(model.loc("\(entry.name) eintragen", "Add \(entry.name)"))
                                }
                            }
                        }
                    }
                    if !foods.isEmpty {
                        Section {
                            ForEach(foods) { food in
                                NavigationLink {
                                    AmountView(base: food.entry(grams: food.portion, day: day, time: now, language: model.language), portion: food.portion, done: { dismiss() })
                                } label: {
                                    FoodRow(entry: food.entry(grams: food.portion, day: day, time: nil, language: model.language), padding: 2)
                                }
                            }
                        } header: {
                            Text(trimmed.isEmpty ? model.loc("Häufig", "Common") : model.loc("Lebensmittel", "Foods"))
                        } footer: {
                            Text(model.loc("Typische Durchschnittswerte. Die Angaben auf der Packung sind genauer.", "Typical average values. The label on the package is more accurate."))
                        }
                    }
                }
                .themedRows()
            }
            .themedList()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: model.loc("Lebensmittel suchen", "Search food"))
            .autocorrectionDisabled()
            .navigationTitle(model.loc("Essen hinzufügen", "Add food"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(model.loc("Abbrechen", "Cancel")) { dismiss() } } }
            .sheet(item: $custom) { FoodEditor(entry: $0, isNew: true, done: { dismiss() }) }
            .saveFailedAlert($failed)
        }
    }

    /// Uhrzeit nur für heute; für vergangene Tage wäre sie erfunden.
    private var now: String? { day == DayKey.today() ? Fmt.clock(Date()) : nil }

    private func blank(_ name: String) -> FoodEntry { FoodEntry(day: day, time: now, name: name, nutrients: Nutrients()) }

    private func again(_ entry: FoodEntry) -> FoodEntry {
        FoodEntry(day: day, time: now, name: entry.name, grams: entry.grams, nutrients: entry.nutrients, isEstimate: entry.isEstimate)
    }

    private func untimed(_ entry: FoodEntry) -> FoodEntry {
        var copy = entry
        copy.time = nil
        return copy
    }

    private func add(_ entry: FoodEntry) {
        do {
            try DietLog.shared.change { $0.add([entry]) }
            dismiss()
        } catch { failed = true }
    }
}

/// Menge wählen: Portionen antippen oder Gramm eingeben. Ohne bekannte Menge
/// zählen nur Portionen.
private struct AmountView: View {
    @Environment(AppModel.self) private var model
    let base: FoodEntry
    let portion: Double?
    let done: () -> Void
    @State private var factor = 1.0
    @State private var grams: Double?
    @State private var failed = false

    init(base: FoodEntry, portion: Double?, done: @escaping () -> Void) {
        self.base = base
        self.portion = portion
        self.done = done
        _grams = State(initialValue: portion)
    }

    private var entry: FoodEntry {
        var copy = base
        copy.nutrients = base.nutrients * factor
        copy.grams = base.grams.map { $0 * factor }
        return copy
    }

    var body: some View {
        Form {
            Group {
                Section { DietValues(value: entry.nutrients) }
                Section {
                    if let portion {
                        NumberRow(label: model.loc("Menge", "Amount"), unit: "g", value: Binding(
                            get: { grams },
                            set: { grams = $0; factor = ($0 ?? 0) / portion }
                        ))
                    }
                    HStack(spacing: 8) {
                        ForEach([0.5, 1, 1.5, 2, 3], id: \.self) { value in
                            Button {
                                factor = value
                                grams = portion.map { $0 * value }
                            } label: {
                                Text(value == 0.5 ? "½" : value == 1.5 ? "1½" : "\(Int(value))")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .foregroundStyle(factor == value ? Theme.bg : Theme.textPrimary)
                                    .background(Capsule().fill(factor == value ? Theme.textPrimary : Theme.cardElevated))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(model.loc("\(TrainingFormat.number(value, .de)) Portionen", "\(TrainingFormat.number(value, .en)) portions"))
                            .accessibilityAddTraits(factor == value ? .isSelected : [])
                        }
                    }
                } header: {
                    Text(model.loc("Portionen", "Portions"))
                } footer: {
                    if let portion { Text(model.loc("1 Portion = \(Int(portion)) g", "1 portion = \(Int(portion)) g")) }
                }
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(base.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button(model.loc("Eintragen", "Add"), action: add).disabled(factor <= 0) }
        }
        .saveFailedAlert($failed)
    }

    private func add() {
        let entry = entry
        do {
            try DietLog.shared.change { $0.add([entry]) }
            done()
        } catch { failed = true }
    }
}

/// Die drei Werte nebeneinander.
struct DietValues: View {
    @Environment(AppModel.self) private var model
    let value: Nutrients

    var body: some View {
        HStack {
            ForEach(Nutrient.allCases) { nutrient in
                VStack(spacing: 3) {
                    Text(TrainingFormat.number(value[nutrient], model.language, nutrient == .calories ? 0 : 1))
                        .font(.system(.title2, design: .rounded).weight(.bold)).foregroundStyle(nutrient.color)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(nutrient == .calories ? "kcal" : "g " + (model.language == .de ? nutrient.label(.de) : nutrient.label(.en).lowercased())).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 6)
    }
}

/// Eigene Werte eingeben oder einen Eintrag korrigieren.
struct FoodEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FoodEntry
    @State private var kcal: Double?
    @State private var protein: Double?
    @State private var sugar: Double?
    @State private var grams: Double?
    /// Letzte gültige Menge, auf die sich die Werte beziehen.
    @State private var scaledFor: Double?
    @State private var date: Date
    @State private var hasTime: Bool
    @State private var confirmDelete = false
    @State private var failed = false
    private let isNew: Bool
    private let done: () -> Void

    init(entry: FoodEntry, isNew: Bool, done: @escaping () -> Void = {}) {
        self.isNew = isNew
        self.done = done
        _draft = State(initialValue: entry)
        _kcal = State(initialValue: isNew ? nil : entry.nutrients.kcal)
        _protein = State(initialValue: isNew ? nil : entry.nutrients.protein)
        _sugar = State(initialValue: isNew ? nil : entry.nutrients.sugar)
        _grams = State(initialValue: entry.grams)
        _scaledFor = State(initialValue: isNew ? nil : entry.grams)
        _hasTime = State(initialValue: entry.time != nil)
        let midnight = DayKey.date(from: entry.day) ?? Date()
        let clock = (entry.time ?? "12:00").split(separator: ":").compactMap { Int($0) }
        _date = State(initialValue: Calendar.current.date(bySettingHour: clock.first ?? 12, minute: clock.last ?? 0, second: 0, of: midnight) ?? midnight)
    }

    private var nutrients: Nutrients { Nutrients(kcal: kcal ?? 0, protein: protein ?? 0, sugar: sugar ?? 0) }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField(model.loc("Name", "Name"), text: $draft.name)
                        NumberRow(label: model.loc("Menge", "Amount"), unit: "g", value: $grams, placeholder: "–")
                    }
                    Section {
                        NumberRow(label: Nutrient.calories.label(model.language), unit: "kcal", value: $kcal)
                        NumberRow(label: Nutrient.protein.label(model.language), unit: "g", value: $protein)
                        NumberRow(label: Nutrient.sugar.label(model.language), unit: "g", value: $sugar)
                    } footer: {
                        if !nutrients.isPlausible {
                            Text(model.loc("Passt nicht ganz: Eiweiß und Zucker haben je 4 kcal pro Gramm.", "Does not quite add up: protein and sugar have 4 kcal per gram each.")).foregroundStyle(Theme.orange)
                        } else {
                            Text(scaledFor == nil
                                ? model.loc("Werte für die ganze Menge, nicht je 100 g.", "Values for the whole amount, not per 100 g.")
                                : model.loc("Änderst du die Menge, rechnen sich die Werte mit um.", "Change the amount and the values follow."))
                        }
                    }
                    Section {
                        DatePicker(model.loc("Tag", "Day"), selection: $date, in: ...Date.now.addingTimeInterval(86_400), displayedComponents: .date)
                        Toggle(model.loc("Uhrzeit", "Time"), isOn: $hasTime)
                        if hasTime { DatePicker(model.loc("Um", "At"), selection: $date, displayedComponents: .hourAndMinute) }
                    }
                    if !isNew {
                        Section {
                            Button(model.loc("Eintrag löschen", "Delete entry"), role: .destructive) { confirmDelete = true }
                                .confirmationDialog(model.loc("Diesen Eintrag löschen?", "Delete this entry?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                                    Button(model.loc("Löschen", "Delete"), role: .destructive) { save { data in data.entries.removeAll { $0.id == draft.id } } }
                                    Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
                                }
                        }
                    }
                }
                .themedRows()
            }
            .themedList()
            .navigationTitle(isNew ? model.loc("Eigene Werte", "Your own values") : model.loc("Eintrag", "Entry"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.loc("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(model.loc("Sichern", "Save"), action: store).disabled(name.isEmpty || kcal == nil) }
            }
            .onChange(of: grams) { rescale() }
            .saveFailedAlert($failed)
        }
    }

    private func rescale() {
        guard let old = scaledFor, let new = grams, old > 0, new > 0 else { return }
        kcal = kcal.map { $0 * new / old }
        protein = protein.map { $0 * new / old }
        sugar = sugar.map { $0 * new / old }
        scaledFor = new
    }

    private func store() {
        var entry = draft
        entry.name = name
        entry.grams = (grams ?? 0) > 0 ? grams : nil
        if entry.nutrients != nutrients, scaledFor == nil || scaledFor == draft.grams { entry.isEstimate = false }
        entry.nutrients = nutrients
        entry.day = min(DayKey.string(from: date), DayKey.today())
        entry.time = hasTime ? Fmt.clock(date) : nil
        save { $0.upsert(entry) }
    }

    private func save(_ work: (inout DietLogData) -> Void) {
        do {
            try DietLog.shared.change(work)
            dismiss()
            done()
        } catch { failed = true }
    }
}

/// Karte im Chat nach dem Eintragen durch den Coach.
struct FoodCardView: View {
    @Environment(AppModel.self) private var model
    let card: FoodCard

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Theme.green).accessibilityHidden(true)
                Text(card.change == .added ? model.loc("Eingetragen", "Logged") : model.loc("Korrigiert", "Updated"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                if let day = card.entries.first?.day { Text(Fmt.dayShort(day)).font(.caption).foregroundStyle(Theme.textSecondary) }
            }
            VStack(spacing: 0) { ForEach(card.entries) { FoodRow(entry: $0) } }
            Divider().overlay(Theme.stroke)
            DietSummary(total: card.dayTotal, goals: card.goals)
        }
    }
}
