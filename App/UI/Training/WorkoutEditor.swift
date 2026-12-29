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
        isNew = workout.exercises.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        DatePicker(model.loc("Tag", "Day"), selection: $date, in: ...Date(), displayedComponents: .date)
                        TextField(model.loc("Titel (optional)", "Title (optional)"), text: Binding(get: { draft.title ?? "" }, set: { draft.title = $0.isEmpty ? nil : $0 }))
                    }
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
                            TextField(model.loc("Neue Übung, z. B. Kniebeuge", "New exercise, e.g. squat"), text: $newName).onSubmit(addExercise)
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
        let cardio = exercise.wrappedValue.muscle == .cardio
        return HStack(spacing: 8) {
            Text("\(index + 1)").font(.footnote).foregroundStyle(Theme.textSecondary).frame(width: 18)
            if cardio {
                field(set.meters, "km", scale: 1000)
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

    private func addExercise() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        draft.exercises.append(LoggedExercise(name: name, key: ExerciseCatalog.key(for: name), muscle: ExerciseCatalog.entry(for: name)?.muscle ?? .fullBody, sets: [TrainingSet()]))
        newName = ""
    }

    /// Ohne leere Sätze und Übungen.
    private var cleaned: LoggedWorkout {
        var workout = draft
        workout.day = DayKey.string(from: date)
        for index in workout.exercises.indices {
            workout.exercises[index].sets.removeAll { ($0.reps ?? 0) <= 0 && ($0.seconds ?? 0) <= 0 && ($0.meters ?? 0) <= 0 }
        }
        workout.exercises.removeAll { $0.sets.isEmpty }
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
