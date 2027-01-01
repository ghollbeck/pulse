import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showConnectSheet = false
    @State private var confirmReset = false
    @State private var confirmDemoEnd = false
    @State private var confirmDemoStart = false
    @State private var confirmDeleteTracks = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Group {
                    languageSection
                    appearanceSection
                    connectionSection
                    syncSection
                    GitHubBackupSection()
                    notificationsSection
                    CalendarSettingsSection()
                    CoachSettingsSection()
                    locationSection
                    MapSettingsSection()
                    ProfileFields(model: model)
                    calculationSection(model: $model)
                    demoSection
                    dataSection
                    aboutSection
                }
                .themedRows()
            }
            .themedList()
            .navigationTitle(model.loc("Einstellungen", "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(model.loc("Fertig", "Done")) { dismiss() } }
            }
            .sheet(isPresented: $showConnectSheet) {
                ConnectSheet()
            }
        }
    }

    // MARK: - Sprache

    private var languageSection: some View {
        @Bindable var model = model
        return Section {
            Picker(model.loc("Sprache", "Language"), selection: $model.language) {
                ForEach(PulseLanguage.allCases) { lang in
                    Text(lang.label).tag(lang)
                }
            }
        } header: {
            Text(model.loc("Sprache", "Language"))
        }
    }

    // MARK: - Erscheinungsbild

    private var appearanceSection: some View {
        @Bindable var model = model
        return Section {
            Picker(model.loc("Erscheinungsbild", "Appearance"), selection: $model.appearance) {
                ForEach(PulseAppearance.allCases) { appearance in
                    Text(appearance.label(model.language)).tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            Text(model.loc("Erscheinungsbild", "Appearance"))
        } footer: {
            Text(model.loc("„System“ folgt der Einstellung von iOS. Gilt auch für das Widget.", "System follows the iOS setting. Also applies to the widget."))
        }
    }

    // MARK: - Verbindung

    private var connectionSection: some View {
        Section {
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isConnected ? Theme.green : Theme.textSecondary)
                        .frame(width: 8, height: 8)
                    Text(model.isConnected ? model.loc("Verbunden", "Connected") : model.loc("Nicht verbunden", "Not connected"))
                }
            }
            Button(model.isConnected ? model.loc("Neu verbinden", "Reconnect") : model.loc("Mit Google Health verbinden", "Connect Google Health")) {
                showConnectSheet = true
            }
            if model.isConnected {
                Button(model.loc("Verbindung trennen", "Disconnect"), role: .destructive) {
                    model.disconnect()
                }
            }
        } header: {
            Text("Google Health")
        } footer: {
            if model.usesOwnGoogleProject {
                Text(model.loc("Hinweis: Solange dein Google-Cloud-Projekt im Status „Testing“ ist, läuft die Anmeldung alle 7 Tage ab und muss per „Neu verbinden“ erneuert werden.", "Note: while your Google Cloud project is in Testing status, the sign-in expires every 7 days and must be renewed via Reconnect."))
            }
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        @Bindable var model = model
        return Section(model.loc("Synchronisierung", "Sync")) {
            Button {
                Task { await model.syncNow() }
            } label: {
                HStack {
                    Text(model.syncing ? model.syncMessage : model.loc("Jetzt synchronisieren", "Sync now"))
                    Spacer()
                    if model.syncing {
                        ProgressView()
                    }
                }
            }
            .disabled(!model.isConnected || model.syncing)

            if let lastSync = model.lastSyncAt {
                LabeledContent(model.loc("Letzter Sync", "Last sync"), value: Fmt.relative(lastSync))
            }

            NavigationLink {
                HistoryView()
            } label: {
                LabeledContent(model.loc("Verlauf", "History")) {
                    Text(model.loadingHistory ? model.loc("Lädt …", "Loading …")
                        : model.historyComplete ? model.loc("Vollständig", "Complete") : model.loc("Noch nicht vollständig", "Not complete yet"))
                }
            }

            NavigationLink(model.loc("Sync-Protokoll", "Sync log")) {
                SyncLogView()
            }
        }
    }

    // MARK: - Benachrichtigungen

    private var notificationsSection: some View {
        Section {
            Toggle(model.loc("Morgendliche Recovery-Meldung", "Morning recovery notification"), isOn: Binding(
                get: { model.notificationsEnabled },
                set: { on in Task { await model.setNotifications(enabled: on) } }
            ))
        } header: {
            Text(model.loc("Benachrichtigungen", "Notifications"))
        } footer: {
            Text(model.loc("Morgens: deine Recovery nach dem Hintergrund-Sync – oder um 7:30 die Bitte, kurz zu öffnen, falls iOS den Sync noch nicht ausgeführt hat. Abends: Erinnerung ~30 min vor deiner empfohlenen Zubettgehzeit. Dazu Gesundheits-Warnungen in der Morgen-Meldung. Alles rein lokal, nichts wird geraten – Zahlen kommen nur aus echten Syncs.", "Mornings: your recovery after the background sync – or a 7:30 reminder to open the app briefly if iOS has not run the sync yet. Evenings: a reminder ~30 min before your recommended bedtime. Plus health warnings in the morning message. All local, nothing is guessed – numbers only come from real syncs."))
        }
    }

    // MARK: - Karte & Standort

    private var locationSection: some View {
        let tracker = LocationTracker.shared
        return Section {
            Toggle(model.loc("Wege aufzeichnen", "Record routes"), isOn: Binding(
                get: { tracker.isEnabled },
                set: { on in
                    if on { tracker.enable() } else { tracker.disable() }
                }
            ))
            if tracker.isEnabled {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(tracker.status == .recording ? Theme.green : Theme.yellow)
                            .frame(width: 8, height: 8)
                        Text(trackingStatusLabel(tracker.status))
                    }
                }
                if let hint = trackingHint(tracker.status) {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                switch tracker.status {
                case .needsPermission:
                    Button(model.loc("Standortzugriff erlauben", "Allow location access")) {
                        tracker.enable()
                    }
                case .denied, .whenInUseOnly, .reducedAccuracy:
                    Button(model.loc("Einstellungen öffnen", "Open Settings")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                case .off, .recording:
                    EmptyView()
                }
            }
            NavigationLink(model.loc("Google-Maps-Zeitachse importieren", "Import Google Maps Timeline")) {
                TimelineImportView()
            }
            Button(model.loc("Alle Wege löschen", "Delete all routes"), role: .destructive) {
                confirmDeleteTracks = true
            }
            .confirmationDialog(
                model.loc("Alle aufgezeichneten und importierten Wege löschen? Das lässt sich nicht rückgängig machen. Eine eingeschaltete Aufzeichnung läuft weiter.", "Delete all recorded and imported routes? This cannot be undone. Recording stays on if it is on."),
                isPresented: $confirmDeleteTracks,
                titleVisibility: .visible
            ) {
                Button(model.loc("Wege löschen", "Delete routes"), role: .destructive) {
                    tracker.deleteAllTracks()
                }
                Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
            }
        } header: {
            Text(model.loc("Karte", "Map"))
        } footer: {
            Text(model.loc("Pulse zeichnet deinen Weg den ganzen Tag auf, auch bei geschlossener App. iOS zeigt dabei die Standortanzeige. Das braucht spürbar mehr Akku, vor allem unterwegs; bleibst du an einem Ort, ortet Pulse sparsamer. Wischst du die App im App-Umschalter weg, pausiert die Aufzeichnung, bis du sie wieder öffnest.\n\nWege bleiben auf diesem iPhone und sind nicht im iOS-Backup. Ausnahme: dein privates GitHub-Backup, wenn du es eingerichtet und Wege dort eingeschaltet hast. Die Kartenbilder kommen von Apple Maps, Apple sieht also, welchen Ausschnitt du dir ansiehst.", "Pulse records your route all day, even when the app is closed. iOS shows its location indicator meanwhile. This uses noticeably more battery, mostly while you are out; when you stay in one place, Pulse locates you more sparingly. If you swipe the app away in the app switcher, recording pauses until you open it again.\n\nRoutes stay on this iPhone and are not part of its iOS backup. The exception is your private GitHub backup, if you set it up with routes switched on. Map images come from Apple Maps, so Apple sees which area you view."))
        }
    }

    private func trackingStatusLabel(_ status: LocationTracker.Status) -> String {
        switch status {
        case .off: return model.loc("Aus", "Off")
        case .needsPermission: return model.loc("Zugriff fehlt", "Needs permission")
        case .denied: return model.loc("Zugriff verweigert", "Access denied")
        case .whenInUseOnly: return model.loc("Eingeschränkt", "Limited")
        case .reducedAccuracy: return model.loc("Zu ungenau", "Not precise enough")
        case .recording: return model.loc("Zeichnet auf", "Recording")
        }
    }

    private func trackingHint(_ status: LocationTracker.Status) -> String? {
        switch status {
        case .off, .recording:
            return nil
        case .needsPermission:
            return model.loc("iOS fragt zuerst nach dem Zugriff beim Verwenden der App und danach nach „Immer“.", "iOS first asks for access while using the app, then for Always.")
        case .denied:
            return model.loc("Ohne Standortzugriff wird nichts aufgezeichnet. Erlaube in den iOS-Einstellungen unter Standort „Immer“.", "Nothing is recorded without location access. In iOS Settings, set Location to Always.")
        case .whenInUseOnly:
            return model.loc("Pulse zeichnet auf, aber beendet iOS die App im Hintergrund, startet sie nicht von selbst neu. Stelle Standort auf „Immer“, damit keine Lücken entstehen.", "Pulse is recording, but if iOS closes the app in the background it won't restart by itself. Set Location to Always to avoid gaps.")
        case .reducedAccuracy:
            return model.loc("„Genauer Standort“ ist aus. iOS liefert dann nur eine grobe Gegend, daraus entsteht kein Weg.", "Precise Location is off. iOS then only provides a rough area, which is not enough for a route.")
        }
    }

    // MARK: - Berechnung

    private func calculationSection(model: Bindable<AppModel>) -> some View {
        Section {
            Stepper(value: model.baseSleepNeedMinutes, in: 360...600, step: 15) {
                LabeledContent(self.model.loc("Basis-Schlafbedarf", "Base sleep need"), value: "\(Fmt.hm(model.wrappedValue.baseSleepNeedMinutes)) h")
            }
            if model.wrappedValue.maxHROverride > 0 {
                Stepper(value: model.maxHROverride, in: 130...220, step: 1) {
                    LabeledContent(self.model.loc("Max. Herzfrequenz", "Max heart rate"), value: "\(Int(model.wrappedValue.maxHROverride))")
                }
                Button(self.model.loc("Max. HF automatisch bestimmen", "Determine max HR automatically")) {
                    model.wrappedValue.maxHROverride = 0
                }
            } else {
                LabeledContent(self.model.loc("Max. Herzfrequenz", "Max heart rate"), value: "\(Int(model.wrappedValue.strainConfig.maxHR)) \(self.model.loc("(automatisch)", "(automatic)"))")
                Button(self.model.loc("Max. HF manuell festlegen", "Set max HR manually")) {
                    model.wrappedValue.maxHROverride = model.wrappedValue.strainConfig.maxHR.rounded()
                }
            }
        } header: {
            Text(self.model.loc("Berechnung", "Calculation"))
        } footer: {
            Text(self.model.loc("Max. HF automatisch = Tanaka-Formel (208 − 0,7 × Alter). Alter und Geschlecht bestimmen zudem die Normkurven fürs Pulse Alter. Alle Scores werden bei Änderungen sofort neu berechnet.", "Automatic max HR = Tanaka formula (208 − 0.7 × age). Age and sex also determine the Pulse Age reference curves. All scores are recalculated immediately on changes."))
        }
    }

    // MARK: - Demo

    private var demoSection: some View {
        Section(model.loc("Demo-Modus", "Demo mode")) {
            if model.demoMode {
                LabeledContent("Status", value: model.loc("Aktiv (generierte Daten)", "Active (generated data)"))
                Button(model.loc("Demo beenden & Daten löschen", "End demo & delete data"), role: .destructive) {
                    confirmDemoEnd = true
                }
                .confirmationDialog(model.loc("Demo-Daten wirklich löschen? Aufgezeichnete Wege bleiben erhalten.", "Really delete demo data? Recorded routes are kept."), isPresented: $confirmDemoEnd, titleVisibility: .visible) {
                    Button(model.loc("Löschen", "Delete"), role: .destructive) {
                        model.endDemo()
                    }
                    Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
                }
            } else {
                Button(model.loc("Demo-Daten laden", "Load demo data")) {
                    if model.hasData { confirmDemoStart = true } else { model.startDemo() }
                }
                .disabled(model.isConnected)
                .confirmationDialog(model.loc("Deine Gesundheitsdaten auf diesem iPhone durch Demo-Daten ersetzen? Wenn du die Demo beendest, wird auch dein Journal gelöscht. Das lässt sich nicht rückgängig machen.", "Replace your health data on this iPhone with demo data? Ending the demo also deletes your journal. This cannot be undone."), isPresented: $confirmDemoStart, titleVisibility: .visible) {
                    Button(model.loc("Ersetzen", "Replace"), role: .destructive) {
                        model.startDemo()
                    }
                    Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
                }
            }
        }
    }

    // MARK: - Daten

    private var dataSection: some View {
        Section {
            Button(model.loc("Alle Daten löschen", "Delete all data"), role: .destructive) {
                confirmReset = true
            }
            .confirmationDialog(
                model.loc("Alle lokalen Daten, aufgezeichneten Wege, Termine, Coach-Chats, Trainings- und Ernährungstagebuch und die Google-Verbindung löschen? Wegaufzeichnung und GitHub-Backup werden ausgeschaltet, der Coach abgemeldet. Daten auf GitHub bleiben dort.", "Delete all local data, recorded routes, events, coach chats, the training and food logs and the Google connection? Route recording and the GitHub backup are turned off and the coach is signed out. Data on GitHub stays there."),
                isPresented: $confirmReset,
                titleVisibility: .visible
            ) {
                Button(model.loc("Alles löschen", "Delete everything"), role: .destructive) {
                    model.disconnect()
                    model.resetAll()
                }
                Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
            }
        } footer: {
            Text(model.loc("Alle Daten liegen lokal auf diesem iPhone (in Application Support). Pulse hat keinen Server. Nur zwei Dinge verlassen das iPhone, und nur wenn du sie einrichtest: das GitHub-Backup in dein privates Repository und Fragen an den Coach. Die gehen mit deinen Daten an OpenAI, bei Gesprächen mit Gemini an Google, und für das Wetter geht ein grober Standort an Open-Meteo.", "All data lives on this iPhone (in Application Support). Pulse has no server. Only two things leave the iPhone, and only if you set them up: the GitHub backup to your private repository, and questions to the coach. Those go to OpenAI with your data, or to Google when you talk using Gemini, and an approximate location goes to Open-Meteo for the weather."))
        }
    }

    // MARK: - Über

    private var aboutSection: some View {
        Section {
            LabeledContent("Pulse", value: PulseVersion.text)
            LabeledContent(model.loc("Datenquelle", "Data source"), value: "Google Health API (v4)")
            NavigationLink(model.loc("Datenschutz", "Privacy policy")) { PrivacyPolicyView() }
            NavigationLink(model.loc("Methodik und Quellen", "Methods and sources")) { SourcesView() }
            NavigationLink(model.loc("Lizenzen", "Licences")) { LicensesView() }
            Link(model.loc("Hilfe und Kontakt", "Help and contact"), destination: PulseLinks.support)
        } header: {
            Text(model.loc("Über", "About"))
        } footer: {
            Text(MedicalNote.text(model.language))
        }
    }
}

// MARK: - Verlauf

/// Wie weit die Daten bei Google wirklich zurückreichen.
struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Group {
                Section {
                    ForEach(model.historyReach, id: \.name) { row in
                        LabeledContent(row.name) {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(model.loc("seit \(Fmt.dayMonthYear(row.since))", "since \(Fmt.dayMonthYear(row.since))"))
                                Text(model.loc("\(row.days) Tage", "\(row.days) days")).font(.caption)
                            }
                        }
                    }
                } header: {
                    Text(model.loc("Vorhandene Daten", "Available data"))
                } footer: {
                    Text(model.loc(
                        "Stress, Energiereserve und Belastung brauchen Puls je Minute und einen Ruhepuls. Trainingsbereitschaft und Recovery brauchen dazu Nächte mit der Uhr. Davor lässt sich nichts nachrechnen.",
                        "Stress, Energy Reserve and load need heart rate by the minute and a resting heart rate. Training Readiness and recovery also need nights with the watch. Nothing can be calculated before that."
                    ))
                }
                Section {
                    Button {
                        Task { await model.reloadHistory() }
                    } label: {
                        HStack {
                            Text(model.syncing ? model.syncMessage : model.loc("Ganzen Verlauf neu laden", "Reload full history"))
                            Spacer()
                            if model.syncing { ProgressView() }
                        }
                    }
                    .disabled(!model.isConnected || model.syncing)
                    if model.loadingHistory {
                        ProgressView(value: model.syncFraction).tint(Theme.teal)
                    }
                } footer: {
                    Text(model.loc(
                        "Pulse fragt Google rückwärts ab, bis ein ganzes Jahr leer ist. Lass die App dabei offen; nach einer Unterbrechung geht es beim nächsten Sync weiter.",
                        "Pulse asks Google backwards until a whole year is empty. Keep the app open meanwhile; after an interruption the next sync continues."
                    ))
                }
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(model.loc("Verlauf", "History"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sync-Protokoll

struct SyncLogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Group {
                if model.syncLog.isEmpty {
                    Text(model.loc("Noch kein Sync in dieser Sitzung.", "No sync in this session yet."))
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(model.syncLog) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: entry.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(entry.isError ? Theme.yellow : Theme.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.metric)
                                    .font(.subheadline.weight(.semibold))
                                Text(entry.detail)
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(model.loc("Sync-Protokoll", "Sync log"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
