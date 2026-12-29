import SwiftUI
import UniformTypeIdentifiers

/// Übernimmt Wege und Aufenthalte aus dem Zeitachsen-Export von Google Maps.
struct TimelineImportView: View {
    @Environment(AppModel.self) private var model
    @State private var choosesFile = false
    @State private var file: TimelineFile?
    @State private var plan: Plan?
    @State private var cutoff = Date()
    @State private var isBusy = false
    @State private var message: (text: String, isError: Bool)?
    @State private var confirmRemove = false

    private struct Plan {
        var days: [String: [ImportedSegment]]
        var trips = 0
        var stays = 0

        init(_ days: [String: [ImportedSegment]]) {
            self.days = days
            for segment in days.values.joined() {
                if segment.kind == .stay { stays += 1 } else { trips += 1 }
            }
        }
    }

    private var tracker: LocationTracker { .shared }

    private var existing: [String] {
        _ = tracker.pastRevision // TrackStore selbst ist nicht beobachtbar
        return tracker.store.importedDayKeys
    }

    var body: some View {
        let existing = self.existing
        List {
            Group {
                Section {
                    Button(file == nil
                        ? model.loc("Datei auswählen", "Choose file")
                        : model.loc("Andere Datei auswählen", "Choose another file")) { choosesFile = true }
                        .disabled(isBusy)
                    if isBusy {
                        HStack {
                            Text(model.loc("Einen Moment", "One moment")).foregroundStyle(Theme.textSecondary)
                            Spacer()
                            ProgressView()
                        }
                    }
                    if let message {
                        Label(message.text, systemImage: message.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(message.isError ? Theme.yellow : Theme.green)
                    }
                } footer: {
                    Text(model.loc(
                        "In Google Maps: Profilbild → Deine Zeitachse → ··· → Standort- und Datenschutzeinstellungen → Zeitachsendaten exportieren. Sichere die Datei in „Dateien“ und wähle sie hier aus.",
                        "In Google Maps: profile picture → Your Timeline → ··· → Location & privacy settings → Export Timeline data. Save the file to Files, then choose it here."
                    ))
                }
                if file != nil { planSection }
                if !existing.isEmpty { existingSection(existing) }
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(model.loc("Zeitachse importieren", "Import Timeline"))
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.json]) { result in
            guard case let .success(url) = result else { return }
            Task { await read(url) }
        }
        .onChange(of: cutoff) { updatePlan() }
    }

    private var planSection: some View {
        Section {
            DatePicker(
                model.loc("Nur Tage vor dem", "Only days before"),
                selection: $cutoff, in: ...Date(), displayedComponents: .date
            )
            if let plan, let first = plan.days.keys.min(), let last = plan.days.keys.max() {
                LabeledContent(model.loc("Zeitraum", "Period"), value: "\(Fmt.dayMonthYear(first)) – \(Fmt.dayMonthYear(last))")
                LabeledContent(model.loc("Tage", "Days"), value: "\(plan.days.count)")
                LabeledContent(model.loc("Wege", "Trips"), value: "\(plan.trips)")
                LabeledContent(model.loc("Aufenthalte", "Stays"), value: "\(plan.stays)")
                Button(model.loc("\(plan.days.count) Tage importieren", "Import \(plan.days.count) days")) {
                    Task { await save(plan.days) }
                }
                .fontWeight(.semibold)
                .disabled(isBusy)
            } else {
                Text(model.loc("Die Datei enthält keine Tage davor.", "The file has no days before that."))
                    .foregroundStyle(Theme.textSecondary)
            }
        } footer: {
            Text(model.loc(
                "Was Pulse selbst aufgezeichnet hat, bleibt unverändert. Google speichert nur alle paar Minuten einen Punkt, dazwischen zeichnet Pulse gerade Linien. Höhe fehlt. Die Tage folgen der jetzigen Zeitzone deines iPhones, wie dein Puls.\n\nDie Wege bleiben auf diesem iPhone. Enthält dein privates GitHub-Backup Wege, kommen auch diese dazu.",
                "Pulse's own recordings stay as they are. Google only keeps a point every few minutes, so Pulse draws straight lines in between. There is no elevation. Days follow your iPhone's current time zone, like your heart rate.\n\nThe routes stay on this iPhone. If your private GitHub backup includes routes, these are added too."
            ))
        }
    }

    private func existingSection(_ keys: [String]) -> some View {
        Section(model.loc("Importiert", "Imported")) {
            LabeledContent(model.loc("Tage", "Days"), value: "\(keys.count)")
            LabeledContent(
                model.loc("Zeitraum", "Period"),
                value: "\(Fmt.dayMonthYear(keys[0])) – \(Fmt.dayMonthYear(keys[keys.count - 1]))"
            )
            Button(model.loc("Import entfernen", "Remove import"), role: .destructive) { confirmRemove = true }
                .confirmationDialog(
                    model.loc("Importierte Wege von diesem iPhone entfernen? Eigene Aufzeichnungen bleiben.", "Remove the imported routes from this iPhone? Your own recordings stay."),
                    isPresented: $confirmRemove, titleVisibility: .visible
                ) {
                    Button(model.loc("Entfernen", "Remove"), role: .destructive) {
                        tracker.removeTimeline()
                        message = nil
                    }
                    Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
                }
        }
    }

    // MARK: - Ablauf

    private func read(_ url: URL) async {
        isBusy = true
        message = nil
        defer { isBusy = false }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<TimelineFile, Error> in
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            return Result { try TimelineFile(data: Data(contentsOf: url)) }
        }.value
        switch result {
        case let .success(loaded):
            file = loaded
            // Ab dem ersten eigenen Tag kennt Pulse den Weg genauer.
            if let first = tracker.store.firstRecordedDay.flatMap(DayKey.date) { cutoff = first }
            updatePlan()
        case let .failure(error):
            file = nil
            plan = nil
            let isEmpty = if case TimelineFile.Failure.empty = error { true } else { false }
            message = (isEmpty
                ? model.loc("In dieser Datei stehen keine Wege.", "This file contains no routes.")
                : model.loc("Das ist kein Zeitachsen-Export vom iPhone.", "This is not a Timeline export from an iPhone."), true)
        }
    }

    private func updatePlan() {
        plan = file.map { Plan($0.days(before: DayKey.string(from: cutoff))) }
    }

    private func save(_ days: [String: [ImportedSegment]]) async {
        isBusy = true
        defer { isBusy = false }
        if tracker.importTimeline(days) {
            model.keepPulseForTracks()
            file = nil
            plan = nil
            message = (model.loc("\(days.count) Tage sind jetzt auf der Karte.", "\(days.count) days are now on the map."), false)
        } else {
            message = (model.loc("Nicht alle Tage ließen sich speichern. Ist genug Speicher frei?", "Some days could not be saved. Is there enough free storage?"), true)
        }
    }
}
