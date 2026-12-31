import SwiftUI

/// Eintrag von Hand anlegen, korrigieren oder löschen.
struct WorkoutEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LoggedWorkout
    @State private var date: Date
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var failed = false
    private let isNew: Bool

    init(workout: LoggedWorkout) {
        _draft = State(initialValue: workout)
        _date = State(initialValue: DayKey.date(from: workout.day) ?? Date())
        isNew = !TrainingLog.shared.data.workouts.contains { $0.id == workout.id }
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        DatePicker(model.loc("Tag", "Day"), selection: $date, in: ...Date(), displayedComponents: .date)
                        timeRow
                        TextField(model.loc("Titel (optional)", "Title (optional)"), text: Binding(get: { draft.title ?? "" }, set: { draft.title = $0.isEmpty ? nil : $0 }))
                    }
                    Section(model.loc("Übungen", "Exercises")) { ExercisePicker(chosen: Set(draft.exercises.map(\.key)), toggle: toggle) }
                    ForEach($draft.exercises) { $exercise in
                        Section {
                            ForEach(exercise.sets.indices, id: \.self) { index in
                                // Beim Löschen fragt SwiftUI den alten Index noch einmal ab.
                                if exercise.sets.indices.contains(index) { setRow($exercise, index) }
                            }
                            .onDelete { exercise.sets.remove(atOffsets: $0) }
                            Button(model.loc("Satz hinzufügen", "Add set")) { exercise.sets.append(exercise.sets.last ?? TrainingSet()) }
                        } header: {
                            HStack {
                                Text(ExerciseCatalog.label(key: exercise.key, fallback: exercise.name, model.language))
                                Spacer()
                                Button(role: .destructive) { draft.exercises.removeAll { $0.id == exercise.id } } label: { Image(systemName: "trash") }
                                    .accessibilityLabel(model.loc("Übung entfernen", "Remove exercise"))
                            }
                        }
                    }
                    Section {
                        HStack {
                            TextField(model.loc("Andere Übung", "Other exercise"), text: $newName).onSubmit(addExercise)
                            Button(model.loc("Hinzufügen", "Add"), action: addExercise).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    Section {
                        TextField(model.loc("Notiz", "Note"), text: Binding(get: { draft.note ?? "" }, set: { draft.note = $0.isEmpty ? nil : $0 }), axis: .vertical)
                    } footer: {
                        if failed { Text(model.loc("Konnte nicht gespeichert werden.", "Could not be saved.")).foregroundStyle(Theme.red) }
                    }
                    if !isNew {
                        Section {
                            Button(model.loc("Einheit löschen", "Delete session"), role: .destructive) { confirmDelete = true }
                                .confirmationDialog(model.loc("Diese Einheit löschen?", "Delete this session?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                                    Button(model.loc("Löschen", "Delete"), role: .destructive) { save { data in data.workouts.removeAll { $0.id == draft.id } } }
                                    Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
                                }
                        }
                    }
                }
                .themedRows()
            }
            .themedList()
            .navigationTitle(isNew ? model.loc("Training eintragen", "Log training") : model.loc("Training", "Training"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.loc("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.loc("Sichern", "Save"), action: store).disabled(cleaned.exercises.isEmpty)
                }
            }
        }
    }

    private func setRow(_ exercise: Binding<LoggedExercise>, _ index: Int) -> some View {
        let set = exercise.sets[index]
        let muscle = exercise.wrappedValue.muscle
        let far = muscle == .cardio && [.running, .cycling, .swimming, .rowing, .hiking, .walking, .cardio].contains(Sport(exercise.wrappedValue))
        return HStack(spacing: 8) {
            Text("\(index + 1)").font(.footnote).foregroundStyle(Theme.textSecondary).frame(width: 18)
            if muscle == .cardio || muscle == .mobility {
                if far || set.wrappedValue.meters != nil { field(set.meters, "km", scale: 1000) }
                field(set.seconds, "min", scale: 60)
            } else {
                TextField("–", value: set.reps, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                Text(model.loc("Wdh.", "reps")).font(.footnote).foregroundStyle(Theme.textSecondary)
                field(set.weightKg, "kg")
                if set.wrappedValue.seconds != nil || set.wrappedValue.reps == nil { field(set.seconds, "s") }
            }
        }
    }

    private func field(_ value: Binding<Double?>, _ unit: String, scale: Double = 1) -> some View {
        HStack(spacing: 4) {
            TextField("–", value: Binding(get: { value.wrappedValue.map { $0 / scale } }, set: { value.wrappedValue = $0.map { $0 * scale } }),
                      format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
            Text(unit).font(.footnote).foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder
    private var timeRow: some View {
        if let start = draft.time.flatMap({ FitnessSessions.clock($0, on: DayKey.string(from: date)) }) {
            HStack {
                DatePicker(model.loc("Beginn", "Start"), selection: Binding(get: { start }, set: { draft.time = Fmt.clock($0) }), displayedComponents: .hourAndMinute)
                Button { draft.time = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.loc("Uhrzeit entfernen", "Remove time"))
            }
        } else {
            Button(model.loc("Uhrzeit angeben", "Add start time")) { draft.time = Fmt.clock(Date()) }
        }
    }

    private func toggle(_ entry: ExerciseCatalog.Entry) {
        if draft.exercises.contains(where: { $0.key == entry.key }) {
            draft.exercises.removeAll { $0.key == entry.key }
        } else {
            draft.exercises.append(LoggedExercise(name: model.language == .de ? entry.de : entry.en, key: entry.key, muscle: entry.muscle, sets: [TrainingSet()]))
        }
    }

    private func addExercise() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        draft.exercises.append(LoggedExercise(name: name, key: ExerciseCatalog.key(for: name), muscle: ExerciseCatalog.entry(for: name)?.muscle ?? .fullBody, sets: [TrainingSet()]))
        newName = ""
    }

    /// Ohne leere Sätze und Übungen. Sport ohne Zeit und Strecke bleibt: „war Basketball spielen“ reicht.
    private var cleaned: LoggedWorkout {
        var workout = draft
        workout.day = DayKey.string(from: date)
        for index in workout.exercises.indices {
            workout.exercises[index].sets.removeAll { ($0.reps ?? 0) <= 0 && ($0.seconds ?? 0) <= 0 && ($0.meters ?? 0) <= 0 }
        }
        workout.exercises.removeAll { $0.sets.isEmpty && $0.muscle != .cardio && $0.muscle != .mobility }
        return workout
    }

    private func store() {
        let workout = cleaned
        save { data in
            if data.workouts.contains(where: { $0.id == workout.id }) { data.replace(workout) } else { data.insert(workout) }
        }
    }

    private func save(_ work: (inout TrainingLogData) -> Void) {
        do {
            try TrainingLog.shared.change(work)
            dismiss()
        } catch {
            failed = true
        }
    }
}

/// Übungen als Badges: oben die Gruppe, darunter ihre Übungen.
private struct ExercisePicker: View {
    @Environment(AppModel.self) private var model
    let chosen: Set<String>
    let toggle: (ExerciseCatalog.Entry) -> Void
    @State private var group: MuscleGroup?

    var body: some View {
        let recent = recentEntries
        let current = group ?? (recent.isEmpty ? .cardio : nil)
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if !recent.isEmpty { tab(model.loc("Zuletzt", "Recent"), current == nil) { group = nil } }
                    ForEach([.cardio] + MuscleGroup.allCases.filter { $0 != .cardio }) { item in
                        tab(item == .cardio ? "Sport" : item.label(model.language), current == item) { group = item }
                    }
                }
            }
            BadgeFlow {
                ForEach(current.map { group in ExerciseCatalog.entries.filter { $0.muscle == group } } ?? recent, id: \.key) { entry in
                    let active = chosen.contains(entry.key)
                    Button { toggle(entry) } label: {
                        Text(model.language == .de ? entry.de : entry.en)
                            .font(.subheadline.weight(.medium)).lineLimit(1)
                            .padding(.horizontal, 12).frame(minHeight: 36)
                            .foregroundStyle(active ? Theme.bg : Theme.textPrimary)
                            .background(Capsule().fill(active ? Theme.textPrimary : Theme.cardElevated))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 6)
    }

    /// Die zwölf Übungen, die zuletzt am häufigsten vorkamen.
    private var recentEntries: [ExerciseCatalog.Entry] {
        let keys = TrainingLog.shared.data.workouts.suffix(20).flatMap(\.exercises).map(\.key)
        let counts = Dictionary(grouping: keys, by: { $0 }).mapValues(\.count)
        return ExerciseCatalog.entries.filter { counts[$0.key] != nil }.sorted { (counts[$0.key]!, $1.key) > (counts[$1.key]!, $0.key) }.prefix(12).map { $0 }
    }

    private func tab(_ text: String, _ active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.footnote.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 8).frame(minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
