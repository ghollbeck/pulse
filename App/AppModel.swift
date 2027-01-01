import Foundation
import Observation
import AuthenticationServices
import BackgroundTasks
import UIKit

/// Zentrales App-Modell: hält Store, Auth, Einstellungen und die berechneten
/// Whoop-Metriken (Recovery, Strain, Schlaf) für alle Views bereit.
@MainActor
@Observable
final class AppModel {
    // MARK: - Einstellungen (in UserDefaults persistiert)

    private enum Keys {
        static let clientID = "google.clientID"
        static let onboarded = "app.onboarded"
        static let demoMode = "app.demoMode"
        static let historyCursor = "sync.historyCursor"
        static let historyDone = "sync.historyDone"
        /// Sportart, Puls und Strecke älterer Workouts sind nachgeladen.
        static let workoutDetails = "sync.workoutDetails.v1"
        static let sleepNeed = "calc.sleepNeedMinutes"
        static let age = "calc.age"
        static let sex = "calc.sex"
        /// Das Geschlecht kam aus dem Google-Profil, nicht vom Nutzer.
        static let ageFromGoogle = "calc.ageFromGoogle"
        /// Nur noch zum Vergessen: frühere Versionen suchten auch das Geschlecht.
        static let sexFromGoogle = "calc.sexFromGoogle"
        static let heightCm = "profile.heightCm"
        static let weightKg = "profile.weightKg"
        static let maxHR = "calc.maxHROverride"
        static let lastSync = "sync.lastSyncAt"
        static let notifications = "notify.enabled"
        static let connectedAt = "auth.connectedAt"
        static let moduleOrder = "dashboard.moduleOrder"
        static let hiddenModules = "dashboard.hiddenModules"
        static let language = "app.language"
        static let appearance = "app.appearance"
    }

    /// Identifier des Hintergrund-Sync-Tasks (muss in Info.plist unter
    /// BGTaskSchedulerPermittedIdentifiers stehen).
    /// So viele Tage prüft jeder Sync neu; Älteres lädt einmalig der Verlauf.
    private static let recentDays = 30

    static let refreshTaskID = "com.gaborhollbeck.pulse.refresh"

    /// App-Sprache; wirkt sofort auf alle Texte (kein Neustart nötig).
    var language: PulseLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Keys.language)
            Fmt.language = language
            PulseLanguage.current = language
            recomputeAll() // AgeEngine-Komponenten tragen lokalisierte Texte
        }
    }

    /// Hell, Dunkel oder wie iOS; wirkt sofort in der App und im Widget.
    var appearance: PulseAppearance {
        didSet {
            guard appearance != oldValue else { return }
            defaults.set(appearance.rawValue, forKey: Keys.appearance)
            WidgetBridge.publish(appearance: appearance)
        }
    }

    /// Kurzform für zweisprachige Texte direkt am Verwendungsort.
    func loc(_ de: String, _ en: String) -> String {
        language == .de ? de : en
    }

    var clientID: String {
        didSet { defaults.set(clientID, forKey: Keys.clientID) }
    }
    var onboarded: Bool {
        didSet { defaults.set(onboarded, forKey: Keys.onboarded) }
    }
    var demoMode: Bool {
        didSet {
            defaults.set(demoMode, forKey: Keys.demoMode)
            TrainingLog.shared.use(demo: demoMode)
            DietLog.shared.use(demo: demoMode)
        }
    }
    var baseSleepNeedMinutes: Double {
        didSet {
            defaults.set(baseSleepNeedMinutes, forKey: Keys.sleepNeed)
            recomputeAll()
        }
    }
    private static let defaultAge = 30
    var age: Int {
        didSet {
            defaults.set(age, forKey: Keys.age)
            defaults.removeObject(forKey: Keys.ageFromGoogle)
            ageFromGoogle = false
            recomputeAll()
        }
    }
    private(set) var ageFromGoogle: Bool
    private(set) var loadingGoogleAge = false
    private(set) var googleAgeError: String?

    private func setGoogleAge(_ value: Int) {
        age = value // löst recomputeAll() aus
        defaults.set(true, forKey: Keys.ageFromGoogle)
        ageFromGoogle = true
        googleAgeError = nil
    }

    /// Ersetzt das eingetragene Alter erst, wenn Google wirklich eins liefert.
    func useGoogleAge() async {
        guard isConnected, !demoMode, !loadingGoogleAge else { return }
        loadingGoogleAge = true
        googleAgeError = nil
        defer { loadingGoogleAge = false }
        do {
            let profile = try await HealthAPIClient(auth: auth, config: oauthConfig).fetchProfile()
            guard isConnected, !demoMode else { return }
            if let value = profile.age {
                setGoogleAge(value)
            } else {
                googleAgeError = loc("In deinem Google-Profil steht kein Alter. Pulse nutzt weiter dein eigenes.", "Your Google profile has no age. Pulse keeps using your own.")
            }
        } catch {
            googleAgeError = loc("Das Alter konnte nicht von Google geladen werden. Bitte versuch es noch einmal.", "Could not load your age from Google. Please try again.")
        }
    }
    var sex: BiologicalSex {
        didSet {
            defaults.set(sex.rawValue, forKey: Keys.sex)
            defaults.removeObject(forKey: Keys.sexFromGoogle)
            recomputeAll()
        }
    }

    /// Daten aus dem Google-Profil enden mit der Verbindung; eigene Angaben bleiben.
    private func forgetGoogleProfile() {
        googleAgeError = nil
        if ageFromGoogle { resetAge() }
        if defaults.bool(forKey: Keys.sexFromGoogle) { sex = .unspecified }
    }

    /// Ohne gespeicherten Wert gilt das Alter als nicht angegeben, Google darf es setzen.
    private func resetAge() {
        age = Self.defaultAge
        defaults.removeObject(forKey: Keys.age)
    }
    /// Körpergröße in cm (Profil; fließt aktuell in keine Score-Berechnung ein).
    var heightCm: Double {
        didSet { defaults.set(heightCm, forKey: Keys.heightCm) }
    }
    /// Gewicht in kg (Profil; VO₂max ist bereits pro kg normalisiert).
    var weightKg: Double {
        didSet { defaults.set(weightKg, forKey: Keys.weightKg) }
    }
    /// 0 = automatisch (Tanaka-Formel)
    var maxHROverride: Double {
        didSet {
            defaults.set(maxHROverride, forKey: Keys.maxHR)
            recomputeAll()
        }
    }
    var lastSyncAt: Date? {
        didSet {
            if let lastSyncAt {
                defaults.set(lastSyncAt.timeIntervalSince1970, forKey: Keys.lastSync)
            } else {
                defaults.removeObject(forKey: Keys.lastSync)
            }
        }
    }
    /// Opt-in für morgendliche Recovery-Benachrichtigung + Hintergrund-Sync.
    private(set) var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Keys.notifications) }
    }
    /// Zeitpunkt der letzten Verbindung (für die 7-Tage-Ablaufwarnung).
    private(set) var connectedAt: Date? {
        didSet {
            if let connectedAt {
                defaults.set(connectedAt.timeIntervalSince1970, forKey: Keys.connectedAt)
            } else {
                defaults.removeObject(forKey: Keys.connectedAt)
            }
        }
    }

    // MARK: - Laufzeit-Zustand

    /// Ganzer Verlauf geladen? Der Zeiger merkt sich nach einem Abbruch, bis zu
    /// welchem Tag er schon da ist.
    private(set) var historyComplete: Bool {
        didSet { defaults.set(historyComplete, forKey: Keys.historyDone) }
    }
    private(set) var loadingHistory = false
    private var historyCursor: String? {
        didSet { defaults.set(historyCursor, forKey: Keys.historyCursor) }
    }
    private(set) var syncing = false
    private(set) var syncMessage = ""
    private(set) var syncFraction: Double = 0
    var lastError: String?
    private(set) var syncLog: [SyncLogEntry] = []
    var selectedDayKey: String
    /// Tag, für den das Morgen-Journal-Popup gezeigt werden soll (i. d. R. gestern).
    var journalPromptDay: String?

    // MARK: - Dashboard-Anpassung

    /// Reihenfolge ALLER Module (auch ausgeblendeter).
    private(set) var moduleOrder: [DashboardModule] = DashboardModule.allCases {
        didSet { defaults.set(moduleOrder.map(\.rawValue), forKey: Keys.moduleOrder) }
    }
    /// Ausgeblendete Module.
    private(set) var hiddenModules: Set<DashboardModule> = [] {
        didSet { defaults.set(hiddenModules.map(\.rawValue), forKey: Keys.hiddenModules) }
    }

    var visibleModules: [DashboardModule] {
        moduleOrder.filter { !hiddenModules.contains($0) }
    }

    func moveModules(from source: IndexSet, to destination: Int) {
        moduleOrder.move(fromOffsets: source, toOffset: destination)
    }

    func setModule(_ module: DashboardModule, visible: Bool) {
        if visible {
            hiddenModules.remove(module)
        } else {
            hiddenModules.insert(module)
        }
    }

    // MARK: - Daten & abgeleitete Metriken

    let store: MetricsStore
    let journal: JournalStore
    let auth = GoogleAuth()
    /// Zählt jede Neuberechnung; daran erkennen Diagramme neue Daten.
    private(set) var chartRevision = 0
    private(set) var strainResults: [String: StrainResult] = [:]
    private(set) var sleepAnalyses: [String: SleepAnalysis] = [:]
    private(set) var recoveryResults: [String: RecoveryResult] = [:]
    private(set) var ageResults: [String: AgeResult] = [:]
    /// Body Battery, Stress, Trainingsbereitschaft … je Tag, siehe VitalsEngine.
    private(set) var vitals: [String: VitalsDay] = [:]
    private(set) var journalInsights: [FactorInsight] = []
    /// Observabler Spiegel der Journal-Einträge. JournalStore ist eine normale
    /// Klasse (nicht @Observable) — ohne diesen Spiegel würden Toggles in der
    /// UI nicht sichtbar, weil SwiftUI keine Änderung mitbekommt.
    private(set) var journalEntries: [String: JournalEntry] = [:]

    /// Zuletzt für Tage mit Weg gesicherter Puls, siehe `keepPulseForTracks()`.
    @ObservationIgnored var savedPulse: [String: [HRSample]] = [:]
    @ObservationIgnored var pulseSaving: Task<Void, Never>?
    /// Vor dem ersten Entsperren gestartet: Daten und Einstellungen fehlen in dieser
    /// Instanz. PulseApp ersetzt sie beim Öffnen, vorher darf sie nichts speichern.
    let launchedLocked = LocationTracker.launchedBeforeFirstUnlock

    private let defaults = UserDefaults.standard

    static let dataDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Pulse", isDirectory: true)

    init() {
        let directory = Self.dataDirectory
        store = MetricsStore(directory: directory)
        journal = JournalStore(directory: directory)

        // Lokale Konstante, damit unten nicht self.language (Observable-Getter)
        // gelesen wird, bevor alle Stored Properties initialisiert sind.
        let initialLanguage = defaults.string(forKey: Keys.language).flatMap(PulseLanguage.init(rawValue:))
            ?? .systemDefault
        language = initialLanguage
        Fmt.language = initialLanguage
        PulseLanguage.current = initialLanguage
        appearance = PulseAppearance(stored: defaults.string(forKey: Keys.appearance))

        clientID = defaults.string(forKey: Keys.clientID) ?? ""
        onboarded = defaults.bool(forKey: Keys.onboarded)
        demoMode = defaults.bool(forKey: Keys.demoMode)
        historyComplete = defaults.bool(forKey: Keys.historyDone)
        historyCursor = defaults.string(forKey: Keys.historyCursor)
        baseSleepNeedMinutes = (defaults.object(forKey: Keys.sleepNeed) as? Double) ?? 456
        age = (defaults.object(forKey: Keys.age) as? Int) ?? Self.defaultAge
        ageFromGoogle = defaults.bool(forKey: Keys.ageFromGoogle)
        sex = (defaults.string(forKey: Keys.sex)).flatMap(BiologicalSex.init(rawValue:)) ?? .unspecified
        heightCm = (defaults.object(forKey: Keys.heightCm) as? Double) ?? 175
        weightKg = (defaults.object(forKey: Keys.weightKg) as? Double) ?? 75
        maxHROverride = (defaults.object(forKey: Keys.maxHR) as? Double) ?? 0
        lastSyncAt = (defaults.object(forKey: Keys.lastSync) as? Double).map(Date.init(timeIntervalSince1970:))
        notificationsEnabled = defaults.bool(forKey: Keys.notifications)
        connectedAt = (defaults.object(forKey: Keys.connectedAt) as? Double).map(Date.init(timeIntervalSince1970:))
        selectedDayKey = DayKey.today()

        // Modul-Reihenfolge laden; neue Module hinter ihrem Vorgänger aus
        // der Standardreihenfolge einfügen, damit sie nicht ganz unten landen.
        var order = (defaults.stringArray(forKey: Keys.moduleOrder) ?? [])
            .compactMap(DashboardModule.init(rawValue:))
        let defaultOrder = DashboardModule.allCases
        for (index, module) in defaultOrder.enumerated() where !order.contains(module) {
            if index > 0, let previous = order.firstIndex(of: defaultOrder[index - 1]) {
                order.insert(module, at: previous + 1)
            } else {
                order.append(module)
            }
        }
        moduleOrder = order
        hiddenModules = Set(
            (defaults.stringArray(forKey: Keys.hiddenModules) ?? [])
                .compactMap(DashboardModule.init(rawValue:))
        )

        TrainingLog.shared.use(demo: demoMode)
        DietLog.shared.use(demo: demoMode)

        // Demo-Daten älterer Versionen enthalten noch keinen HRV-Verlauf.
        if demoMode, !store.days.values.contains(where: { $0.hrvSamples != nil }) {
            store.replaceAll(Self.demoDays())
            store.save()
        }

        recomputeAll()
        keepPulseForTracks()
    }

    // MARK: - Abgeleitete Konfiguration

    var oauthConfig: GoogleOAuthConfig {
        GoogleOAuthConfig(clientID: usesOwnGoogleProject ? clientID : Self.bundledClientID)
    }

    /// Client-ID aus dem Build (Einstellung PULSE_GOOGLE_CLIENT_ID), kein Geheimnis.
    /// Leer heißt: Jeder trägt die ID seines eigenen Google-Projekts ein.
    static let bundledClientID = (Bundle.main.object(forInfoDictionaryKey: "PulseGoogleClientID") as? String ?? "")
        .trimmingCharacters(in: .whitespaces)

    var usesOwnGoogleProject: Bool {
        Self.bundledClientID.isEmpty || !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isConnected: Bool {
        auth.isConnected
    }

    var strainConfig: StrainConfig {
        StrainConfig(age: age, maxHROverride: maxHROverride > 0 ? maxHROverride : nil)
    }

    var sleepConfig: SleepEngineConfig {
        var config = SleepEngineConfig()
        config.baselineNeedMinutes = baseSleepNeedMinutes
        return config
    }

    var hasData: Bool {
        !store.days.isEmpty
    }

    var availableKeys: [String] {
        store.sortedKeys
    }

    // MARK: - Zugriff für Views

    func record(for key: String) -> DayRecord? {
        store.days[key]
    }

    func recovery(for key: String) -> RecoveryResult? {
        recoveryResults[key]
    }

    func sleep(for key: String) -> SleepAnalysis? {
        sleepAnalyses[key]
    }

    func strain(for key: String) -> StrainResult? {
        strainResults[key]
    }

    func ageResult(for key: String) -> AgeResult? {
        ageResults[key]
    }

    // MARK: - Journal

    func journalEntry(for key: String) -> JournalEntry {
        // Aus dem observablen Spiegel lesen, nicht aus dem Store — sonst
        // bemerkt SwiftUI die Änderung nach einem Toggle nicht.
        journalEntries[key] ?? JournalEntry(date: key)
    }

    func toggleJournal(_ factor: JournalFactor, on key: String) {
        journal.toggle(factor, on: key)
        journal.save()
        recomputeJournalInsights()
    }

    func toggleJournal(_ level: NicotineLevel, on key: String) {
        journal.toggle(level, on: key)
        journal.save()
        recomputeJournalInsights()
    }

    func toggleJournal(_ quality: EatingQuality, on key: String) {
        journal.toggle(quality, on: key)
        journal.save()
        recomputeJournalInsights()
    }

    private func recomputeJournalInsights() {
        journalEntries = journal.entries
        let recoveryByDay = recoveryResults.mapValues { $0.score }
        journalInsights = JournalEngine.insights(entries: journal.entries, recoveryByDay: recoveryByDay)
    }

    /// Anzahl Tage mit Recovery — Grundlage für die Monats-Auswertung (ab 28).
    var recoveryDayCount: Int {
        recoveryResults.count
    }

    /// Zeigt das Journal-Popup für gestern — höchstens 1× pro Tag, nur wenn
    /// gestern Daten hat und noch nichts eingetragen wurde.
    func maybeShowJournalPrompt() {
        guard hasData, journalPromptDay == nil else { return }
        let yesterday = DayKey.addDays(DayKey.today(), -1)
        guard journal.entry(for: yesterday).isEmpty,
              let record = store.days[yesterday],
              record.restingHR != nil || !record.sleepSessions.isEmpty || record.steps != nil else { return }
        let promptedKey = "journal.promptedFor"
        guard defaults.string(forKey: promptedKey) != yesterday else { return }
        defaults.set(yesterday, forKey: promptedKey)
        journalPromptDay = yesterday
    }

    /// Plant die Routine-Benachrichtigungen neu (nach jedem Sync):
    /// Morgen-Wecker für morgen 7:30 (ersetzt den heutigen) und die
    /// Zubettgeh-Erinnerung für heute Abend.
    func rescheduleRoutineNotifications() {
        guard notificationsEnabled else { return }
        PulseNotifications.scheduleMorningReminder(language: language)
        if let bed = bedtimeTonight?.recommendedBedtimeMinutes {
            PulseNotifications.scheduleBedtimeReminder(bedtimeMinutes: bed, language: language)
        } else {
            PulseNotifications.cancelBedtimeReminder()
        }
    }

    // MARK: - Health-Warnung & Zubettgeh-Empfehlung

    /// Proaktive Gesundheitswarnung für den ausgewählten Tag (nil = alles im Rahmen).
    var healthAlert: HealthAlert? {
        let records = store.chronological(upTo: selectedDayKey, count: 10)
        return HealthMonitor.alert(records: records, language: language)
    }

    /// Empfehlung für die kommende Nacht (aus Schlafschuld, heutigem Strain,
    /// gewohnter Aufwachzeit). nil ohne genug Historie.
    var bedtimeTonight: BedtimeRecommendation? {
        guard hasData else { return nil }
        let today = DayKey.today()
        let debt = sleepAnalyses[today]?.debtAfterMinutes
            ?? store.sortedKeys.last.flatMap { sleepAnalyses[$0]?.debtAfterMinutes }
            ?? 0
        let strainToday = strainResults[today]?.strain ?? 0
        let recentWakes = store.chronological(upTo: today, count: 7)
            .compactMap { sleepAnalyses[$0.date]?.wakeTime }
        guard !recentWakes.isEmpty else { return nil }
        return SleepEngine.bedtimeRecommendation(
            currentDebtMinutes: debt,
            strainToday: strainToday,
            recentWakeTimes: recentWakes,
            config: sleepConfig
        )
    }

    var selectedRecord: DayRecord? {
        record(for: selectedDayKey)
    }

    /// Health-Monitor-Status für den ausgewählten Tag.
    var healthStatuses: [HealthMetricStatus] {
        guard let record = selectedRecord else { return [] }
        let history = store.history(before: selectedDayKey, days: 45)
        return HealthMonitor.evaluate(today: record, history: history)
    }

    /// Werte einer Metrik der letzten `count` Tage bis zum ausgewählten Tag.
    func trend(_ count: Int, endingAt key: String? = nil, _ value: (DayRecord) -> Double?) -> [(key: String, value: Double)] {
        let end = key ?? selectedDayKey
        let start = DayKey.addDays(end, -(count - 1))
        return DayKey.keys(from: start, to: end).compactMap { dayKey in
            guard let record = store.days[dayKey], let v = value(record) else { return nil }
            return (dayKey, v)
        }
    }

    // MARK: - Neuberechnung

    func recomputeAll() {
        var strains: [String: StrainResult] = [:]
        var strainScalar: [String: Double] = [:]
        for (key, record) in store.days {
            let result = StrainEngine.dayStrain(record: record, restingHR: record.restingHR, config: strainConfig)
            strains[key] = result
            strainScalar[key] = result.strain
        }
        strainResults = strains

        sleepAnalyses = SleepEngine.analyze(days: store.days, config: sleepConfig, strainByDay: strainScalar)

        // Workout-Strains in die Records schreiben
        for (_, record) in store.days where !record.workouts.isEmpty {
            var updated = record
            for index in updated.workouts.indices {
                updated.workouts[index].strain = StrainEngine.workoutStrain(
                    workout: updated.workouts[index],
                    daySamples: record.hrSamples,
                    restingHR: record.restingHR,
                    config: strainConfig
                )
            }
            store.upsert(updated)
        }

        // Recovery chronologisch mit wachsender Historie
        var recoveries: [String: RecoveryResult] = [:]
        var history: [DayRecord] = []
        let keys = store.sortedKeys
        history.reserveCapacity(keys.count)
        for key in keys {
            guard let record = store.days[key] else { continue }
            recoveries[key] = RecoveryEngine.compute(
                dateKey: key,
                today: record,
                history: history.count > 365 ? Array(history.suffix(365)) : history,
                sleepPerformance: sleepAnalyses[key]?.performance
            )
            history.append(record)
        }
        recoveryResults = recoveries
        recomputeJournalInsights()

        // Biologisches „Pulse Alter" je Tag aus dem 30-Tage-Fenster.
        var ages: [String: AgeResult] = [:]
        let pulse = PulseHistogram(store.days)
        let records = keys.compactMap { store.days[$0] }
        var first = 0
        for (index, key) in keys.enumerated() {
            let from = DayKey.addDays(key, -(AgeEngine.calibrationNeed - 1))
            while first < index, records[first].date < from { first += 1 }
            let window = Array(records[first...index])
            guard !window.isEmpty else { continue }
            let sleepPerf = window.compactMap { record -> Double? in
                guard let analysis = sleepAnalyses[record.date], analysis.hasData else { return nil }
                return analysis.performance
            }
            let inputs = AgeInputs(
                chronoAge: age,
                sex: sex,
                vo2maxValues: window.compactMap { $0.vo2max },
                rmssdValues: window.compactMap { $0.hrvRmssd },
                restingHRValues: window.compactMap { $0.restingHR },
                observedMaxHR: pulse.maximum(for: window),
                maxHROverride: maxHROverride > 0 ? maxHROverride : nil,
                sleepPerformances: sleepPerf,
                stepsValues: window.compactMap { $0.steps.map(Double.init) },
                validDayCount: window.filter { $0.hrvRmssd != nil || $0.restingHR != nil }.count
            )
            ages[key] = AgeEngine.compute(dateKey: key, inputs: inputs, language: language)
        }
        ageResults = ages
        vitals = VitalsEngine.compute(VitalsInputs(
            days: store.days, sleep: sleepAnalyses, strain: strainResults,
            recovery: recoveryResults, ages: ages,
            maxHR: strainConfig.maxHR, age: age, sex: sex
        ))

        if store.days[selectedDayKey] == nil, let last = keys.last {
            selectedDayKey = last
        }

        chartRevision += 1
        CalendarModel.shared.dataChanged(days: store.days, demo: demoMode)

        // Tages-Snapshot für die Widgets aktualisieren.
        let today = DayKey.today()
        let todayRecovery = recoveryResults[today]
        let todaySleep = sleepAnalyses[today]
        WidgetBridge.publish(
            recovery: todayRecovery,
            sleepPerformance: (todaySleep?.hasData == true) ? todaySleep?.performance : nil,
            strain: strainResults[today]?.strain,
            strainTarget: todayRecovery.map { StrainEngine.targetStrain(forRecovery: $0.score) },
            language: language,
            appearance: appearance
        )
    }

    /// Beispieldaten mit Terminen, die den Puls sichtbar bewegen.
    private static func demoDays() -> [String: DayRecord] {
        DemoCalendar.applyPulse(to: DemoData.generate(daysBack: 120, seed: 42), daysBack: 28)
    }

    // MARK: - Aktionen

    func startDemo() {
        keepPulseForTracks() // echte Daten werden gleich ersetzt
        forgetGoogleProfile()
        store.replaceAll(Self.demoDays())
        store.save()
        demoMode = true
        onboarded = true
        selectedDayKey = DayKey.today()
        lastError = nil
        recomputeAll()
        LocationTracker.shared.contentChanged()
    }

    func connect() async {
        lastError = nil
        let config = oauthConfig
        guard config.isValid, let scheme = config.reversedClientScheme else {
            lastError = AuthError.invalidClientID.errorDescription
            return
        }
        let pkce = PKCE()
        let state = UUID().uuidString
        guard let url = auth.authorizationURL(config: config, pkce: pkce, state: state) else {
            lastError = loc("Die Anmeldeseite konnte nicht geöffnet werden.", "Could not open the sign-in page.")
            return
        }
        do {
            let callback = try await WebAuthenticator.shared.authenticate(url: url, callbackScheme: scheme)
            guard let code = GoogleAuth.extractCode(from: callback, expectedState: state) else {
                lastError = loc("Google hat keine gültige Antwort geschickt. Bitte noch einmal versuchen.", "Google did not send a valid answer. Please try again.")
                return
            }
            _ = try await auth.exchange(code: code, pkce: pkce, config: config)
            connectedAt = Date()
            if notificationsEnabled, let connectedAt {
                if usesOwnGoogleProject { PulseNotifications.scheduleTokenExpiry(connectedAt: connectedAt, language: language) }
                scheduleBackgroundRefresh()
            }
            if demoMode {
                store.wipe()
                demoMode = false
            }
            onboarded = true
            recomputeAll()
            LocationTracker.shared.contentChanged()
            await syncNow()
        } catch let error as AuthError {
            lastError = error.errorDescription
        } catch {
            let nsError = error as NSError
            let cancelled = nsError.domain == ASWebAuthenticationSessionError.errorDomain
                && nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
            if !cancelled {
                lastError = error.localizedDescription
            }
        }
    }

    func syncNow(daysBackOverride: Int? = nil, hrDaysBackOverride: Int? = nil) async {
        guard !syncing else { return }
        guard isConnected else {
            lastError = AuthError.notConnected.errorDescription
            return
        }
        syncing = true
        syncMessage = loc("Starte…", "Starting…")
        syncFraction = 0

        // Sync gegen Display-Sperre absichern und beim App-Wechsel noch
        // ~30 s im Hintergrund weiterlaufen lassen (Teilergebnisse werden
        // ohnehin nach jeder Phase gespeichert).
        UIApplication.shared.isIdleTimerDisabled = true
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "pulse.sync") {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        defer {
            syncing = false
            UIApplication.shared.isIdleTimerDisabled = false
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
            }
        }

        let client = HealthAPIClient(auth: auth, config: oauthConfig)
        let engine = SyncEngine(client: client)

        // Phase 1: alle Tagesmetriken — danach sofort speichern und anzeigen.
        let daily = await engine.syncDailyMetrics(
            existingDays: store.days,
            daysBack: daysBackOverride ?? Self.recentDays
        ) { [weak self] progress in
            Task { @MainActor in
                self?.syncMessage = progress.message
                self?.syncFraction = progress.fraction * 0.55
            }
        }
        store.replaceAll(daily.updatedDays)
        keepPulseForTracks()
        store.save()
        syncLog = daily.log
        let ageIsOwn = defaults.object(forKey: Keys.age) != nil && !ageFromGoogle
        if !ageIsOwn, let profileAge = daily.profile?.age {
            setGoogleAge(profileAge)
        } else {
            recomputeAll()
        }

        // Phase 2: Intraday-Herzfrequenz — nur fehlende Tage, parallel.
        let hr = await engine.syncIntradayHeartRate(
            existingDays: store.days,
            hrDaysBack: hrDaysBackOverride ?? Self.recentDays
        ) { [weak self] progress in
            Task { @MainActor in
                self?.syncMessage = progress.message
                self?.syncFraction = 0.55 + progress.fraction * 0.45
            }
        }
        store.replaceAll(hr.updatedDays)
        keepPulseForTracks()
        store.save()
        syncLog = daily.log + hr.log
        lastSyncAt = Date()
        recomputeAll()
        LocationTracker.shared.contentChanged()

        if daily.hadErrors || hr.hadErrors {
            lastError = loc("Sync mit Warnungen abgeschlossen. Details stehen im Sync-Protokoll.", "Sync finished with warnings. Details are in the sync log.")
        }

        if !historyComplete, daysBackOverride == nil {
            await loadHistory(engine)
        }
        if !defaults.bool(forKey: Keys.workoutDetails), let found = await engine.workoutDetails(for: store.days),
           isConnected, !demoMode {
            for (key, workouts) in found {
                guard var record = store.days[key] else { continue }
                record.workouts = workouts
                store.upsert(record)
            }
            store.save()
            defaults.set(true, forKey: Keys.workoutDetails)
            recomputeAll()
        }

        rescheduleRoutineNotifications()
        maybeShowJournalPrompt()
        await CalendarModel.shared.refresh(clientID: clientID)
        GitHubBackup.shared.syncFinished(self)
    }

    /// Lädt alles, was Google noch hat, in Abschnitten von 90 Tagen rückwärts.
    /// Jeder Abschnitt wird sofort gespeichert. Ende nach einem Jahr ohne Daten.
    private func loadHistory(_ engine: SyncEngine) async {
        loadingHistory = true
        defer { loadingHistory = false }
        let chunk = 90
        let oldest = "2009-01-01" // davor gab es keine Fitbit
        var end = historyCursor ?? DayKey.today()
        var emptyChunks = 0
        var log: [SyncLogEntry] = []
        while end > oldest {
            let start = DayKey.addDays(end, -(chunk - 1))
            let label = loc("Verlauf laden: ", "Loading history: ") + Fmt.monthYear(start)
            syncMessage = label
            syncFraction = 0
            let result = await engine.syncHistory(existingDays: store.days, endingAt: end, days: chunk) { [weak self] fraction in
                Task { @MainActor in
                    guard self?.loadingHistory == true else { return }
                    self?.syncMessage = label
                    self?.syncFraction = fraction
                }
            }
            // Währenddessen beendet oder gelöscht: nichts zurückschreiben.
            guard isConnected, !demoMode else { return }
            store.replaceAll(result.days)
            keepPulseForTracks()
            store.save()
            recomputeAll()
            guard !result.failed else {
                syncLog += log + result.log.filter(\.isError)
                lastError = loc("Der Verlauf ist noch nicht vollständig. Der nächste Sync macht hier weiter.", "Your history isn't complete yet. The next sync continues from here.")
                return
            }
            log.append(SyncLogEntry(metric: loc("Verlauf", "History"), detail: "\(Fmt.monthYear(start)): \(result.daysWithData) \(loc("Tage", "days"))"))
            emptyChunks = result.daysWithData == 0 ? emptyChunks + 1 : 0
            end = DayKey.addDays(start, -1)
            historyCursor = end
            if emptyChunks >= 4 { break }
        }
        syncLog += log
        historyComplete = true
        historyCursor = nil
        LocationTracker.shared.contentChanged()
    }

    /// Beim Öffnen: ein noch unvollständiger Verlauf lädt von selbst weiter.
    func resumeHistoryIfNeeded() async {
        guard onboarded, isConnected, !demoMode, !historyComplete, !syncing else { return }
        await syncNow()
    }

    /// Verlauf noch einmal von vorn, z. B. nachdem alte Daten bei Google ankamen.
    func reloadHistory() async {
        historyCursor = nil
        historyComplete = false
        await syncNow()
    }

    /// Erster Tag je Messgröße: So weit reichen die Daten wirklich zurück.
    var historyReach: [(name: String, since: String, days: Int)] {
        let keys = store.sortedKeys
        func reach(_ name: String, _ has: (DayRecord) -> Bool) -> (name: String, since: String, days: Int)? {
            let hits = keys.filter { store.days[$0].map(has) == true }
            return hits.first.map { (name, $0, hits.count) }
        }
        return [
            reach(loc("Minutenpuls", "Minute heart rate")) { $0.hrSamples.count >= 300 },
            reach("HRV") { $0.hrvRmssd != nil },
            reach(loc("Schlaf", "Sleep")) { !$0.sleepSessions.isEmpty },
            reach(loc("Ruhepuls", "Resting HR")) { $0.restingHR != nil },
            reach(loc("Workouts", "Workouts")) { !$0.workouts.isEmpty },
            reach(loc("Schritte", "Steps")) { ($0.steps ?? 0) > 0 },
        ].compactMap { $0 }
    }

    func disconnect() {
        auth.disconnect()
        connectedAt = nil
        forgetGoogleProfile()
        PulseNotifications.cancelTokenExpiry()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
    }

    /// „Alle Daten löschen“: auch Wege und Chats, Aufzeichnung und Coach-Anmeldung enden.
    func resetAll() {
        LocationTracker.shared.disable()
        LocationTracker.shared.deleteAllTracks()
        CalendarModel.shared.disconnect()
        GitHubBackup.shared.disconnect()
        Coach.shared.wipe()
        TrainingLog.shared.wipe()
        DietLog.shared.wipe()
        resetAge()
        sex = .unspecified
        heightCm = 175
        weightKg = 75
        maxHROverride = 0
        resetMetrics()
    }

    /// Demo beenden: aufgezeichnete Wege sind echt und bleiben.
    func endDemo() {
        resetMetrics()
    }

    private func resetMetrics() {
        savedPulse = [:]
        store.wipe()
        journal.wipe()
        syncLog = []
        lastSyncAt = nil
        connectedAt = nil
        historyCursor = nil
        historyComplete = false
        demoMode = false
        onboarded = false
        lastError = nil
        PulseNotifications.cancelAll()
        recomputeAll()
        LocationTracker.shared.contentChanged()
    }

    // MARK: - Benachrichtigungen & Hintergrund-Sync

    func setNotifications(enabled: Bool) async {
        if enabled {
            let granted = await PulseNotifications.requestAuthorization()
            notificationsEnabled = granted
            if granted {
                if usesOwnGoogleProject, let connectedAt { PulseNotifications.scheduleTokenExpiry(connectedAt: connectedAt, language: language) }
                scheduleBackgroundRefresh()
            }
        } else {
            notificationsEnabled = false
            PulseNotifications.cancelAll()
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
        }
    }

    /// Plant den nächsten Hintergrund-Sync. iOS entscheidet über den realen
    /// Zeitpunkt – „ab früh morgens" ist nur ein Wunsch, keine Garantie.
    func scheduleBackgroundRefresh() {
        guard notificationsEnabled, isConnected else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Self.nextEarlyMorning()
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Aufgerufen vom `.backgroundTask`-Handler: leichter Sync + Morgen-Notification.
    func performBackgroundRefresh() async {
        guard !launchedLocked else { return }
        scheduleBackgroundRefresh() // sofort den nächsten Lauf einplanen
        guard isConnected else { return }
        await syncNow(daysBackOverride: 3, hrDaysBackOverride: 1)
        guard notificationsEnabled, await PulseNotifications.isAuthorized() else { return }
        let today = DayKey.today()
        if let rec = recovery(for: today) {
            let sleepText = sleep(for: today).flatMap { $0.hasData ? "\(Fmt.hm($0.sleptMinutes)) h" : nil }
            let yesterday = DayKey.addDays(today, -1)
            let journalPending = journal.entry(for: yesterday).isEmpty && store.days[yesterday] != nil
            let alertMessage = HealthMonitor.alert(records: store.chronological(upTo: today, count: 10), language: language)?.message
            PulseNotifications.postRecoverySummary(
                recovery: rec.score,
                sleep: sleepText,
                journalPending: journalPending,
                alertMessage: alertMessage,
                language: language
            )
        }
    }

    private static func nextEarlyMorning(hour: Int = 6, minute: Int = 30) -> Date {
        let cal = Calendar.current
        let now = Date()
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour
        comps.minute = minute
        let target = cal.date(from: comps) ?? now.addingTimeInterval(6 * 3600)
        return target > now ? target : (cal.date(byAdding: .day, value: 1, to: target) ?? now.addingTimeInterval(6 * 3600))
    }
}
