import Foundation
import Observation
import UIKit

/// Zustand des Coach-Chats: Anmeldung, Einwilligung, Unterhaltungen und die
/// laufende Antwort. Unabhängig vom AppModel, das nur die Daten liefert.
@MainActor
@Observable
final class Coach {
    static let shared = Coach()
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    private enum Keys {
        /// Mit dem Ernährungstagebuch geht mehr nach außen als in der
        /// Fassung davor, deshalb fragt Pulse unter neuem Namen noch einmal.
        static let consent = "coach.consent.4"
        static let demoConsent = "coach.consent.4.demo"
        static let weather = "coach.weatherAtLocation"
        static let provider = "coach.provider"
        static let model = "coach.model."
        static let planWelcome = "coach.planWelcomeShown"
        static let revokeOpen = "coach.revocationUnconfirmed"
    }

    /// Konto ohne Tokens, für die Anzeige.
    struct Account: Identifiable, Hashable {
        let id: String
        let label: String
        let isSignedIn: Bool
        let planEnabled: Bool
        let isActive: Bool
    }

    // MARK: - Zustand

    private(set) var accounts: [Account] = []
    private(set) var hasAPIKey = false
    private(set) var provider: CoachProvider
    private(set) var models: [CoachModel] = []
    private(set) var modelSlug: String?
    private(set) var isSigningIn = false
    private(set) var isLoaded = false
    var signInError: CoachError?
    var showPlanWelcome = false
    /// Abgemeldet, aber OpenAI hat den Widerruf nicht bestätigt.
    private(set) var revocationUnconfirmed: Bool
    private(set) var consentGiven: Bool
    private(set) var demoConsentGiven: Bool

    private(set) var conversations: [CoachConversation] = []
    private(set) var current: CoachConversation?
    private(set) var isAnswering = false
    /// Während der Antwort geschickt, noch nicht beim Modell.
    private(set) var queued: [String] = []
    /// Nach einem Abbruch zurück ins Eingabefeld.
    var returnedDraft: String?
    var usesLocationForWeather: Bool {
        didSet { defaults.set(usesLocationForWeather, forKey: Keys.weather) }
    }

    /// Beide Tagebücher, in die der Coach eintragen kann.
    private struct Logs: Equatable {
        let training: TrainingLogData
        let diet: DietLogData

        @MainActor static var now: Logs { Logs(training: TrainingLog.shared.data, diet: DietLog.shared.data) }

        @MainActor func restore() throws {
            if TrainingLog.shared.data != training { try TrainingLog.shared.change { $0 = training } }
            if DietLog.shared.data != diet { try DietLog.shared.change { $0 = diet } }
        }
    }

    /// Stand der Tagebücher vor und nach einer Antwort. „Neu beantworten“ nimmt
    /// die Einträge der verworfenen Antwort zurück, statt sie zu verdoppeln.
    private struct Undo {
        let message: UUID
        let before: Logs
        var after: Logs
    }

    private var undo: Undo?
    @ObservationIgnored private var steering = CoachSteering()

    @ObservationIgnored private let auth = ChatGPTAuth()
    @ObservationIgnored private let secrets = KeychainSecrets()
    @ObservationIgnored private let store = ChatStore(directory: AppModel.dataDirectory)
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var answering: Task<Void, Never>?
    private static let keyName = "api-key"

    private init() {
        provider = defaults.string(forKey: Keys.provider).flatMap(CoachProvider.init(rawValue:)) ?? .chatGPT
        consentGiven = defaults.bool(forKey: Keys.consent)
        demoConsentGiven = defaults.bool(forKey: Keys.demoConsent)
        revocationUnconfirmed = defaults.bool(forKey: Keys.revokeOpen)
        usesLocationForWeather = defaults.object(forKey: Keys.weather) as? Bool ?? true
    }

    var activeAccount: Account? { accounts.first(where: \.isActive) }

    /// Kann gerade eine Frage beantwortet werden?
    var isReady: Bool {
        switch provider {
        case .chatGPT: return activeAccount?.planEnabled == true
        case .apiKey: return hasAPIKey
        }
    }

    var selectedModel: CoachModel? { models.first { $0.slug == modelSlug } }

    // MARK: - Laden

    /// Beim Öffnen von Chat oder Einstellungen; vorher bleibt alles unberührt.
    func load() async {
        if !isLoaded {
            conversations = store.load()
            isLoaded = true
        }
        await refreshAccess()
        if isReady, models.isEmpty { try? await loadModels() }
    }

    private func refreshAccess() async {
        let active = await auth.activeAccount?.clientID
        accounts = await auth.accounts.map {
            Account(id: $0.clientID, label: $0.email ?? $0.name ?? $0.clientID, isSignedIn: $0.isSignedIn,
                    planEnabled: $0.planEnabled, isActive: $0.clientID == active)
        }
        hasAPIKey = secrets.load(Self.keyName) != nil
    }

    private var credentials: CoachCredentials {
        switch provider {
        case .chatGPT: return .chatGPT(auth)
        case .apiKey: return .apiKey(secrets.load(Self.keyName).map { String(decoding: $0, as: UTF8.self) })
        }
    }

    // MARK: - Modelle

    func loadModels() async throws {
        let list = try await ResponsesClient(credentials: credentials).models()
        guard !list.isEmpty else { throw CoachError.modelUnavailable }
        models = list
        let saved = defaults.string(forKey: Keys.model + provider.rawValue)
        modelSlug = list.contains { $0.slug == saved } ? saved : list[0].slug
    }

    func select(model slug: String) {
        modelSlug = slug
        defaults.set(slug, forKey: Keys.model + provider.rawValue)
    }

    private func resetModels() {
        models = []
        modelSlug = nil
    }

    // MARK: - Zugang

    /// Wechselt ohne Browser zu einem noch angemeldeten Konto.
    func activate(_ accountID: String) async {
        await auth.activate(accountID)
        signInError = nil
        use(.chatGPT)
        await refreshAccess()
        try? await loadModels()
    }

    /// Öffnet die Anmeldeseite. `accountID` nil = neues Konto.
    func signIn(accountID: String? = nil, forceConsent: Bool = false, language: PulseLanguage) async {
        guard !isSigningIn else { return }
        isSigningIn = true
        signInError = nil
        defer { isSigningIn = false }
        do {
            let account = await auth.accounts.first { $0.clientID == accountID }
            let result = try await ChatGPTSignIn().run(auth: auth, account: account, forceConsent: forceConsent, language: language)
            if !result.planEnabled {
                signInError = .planNotEnabled
            } else if !defaults.bool(forKey: Keys.planWelcome) {
                defaults.set(true, forKey: Keys.planWelcome)
                showPlanWelcome = true
            }
        } catch is CancellationError {
            return
        } catch {
            signInError = .from(error)
            return
        }
        setRevocationUnconfirmed(false)
        use(.chatGPT)
        await refreshAccess()
        try? await loadModels()
    }

    func signOut(_ accountID: String) async {
        stop()
        let confirmed = await auth.signOut(accountID)
        setRevocationUnconfirmed(!confirmed)
        resetModels()
        await refreshAccess()
        if isReady { try? await loadModels() }
    }

    func use(_ provider: CoachProvider) {
        stop()
        self.provider = provider
        defaults.set(provider.rawValue, forKey: Keys.provider)
        resetModels()
    }

    /// Prüft den Schlüssel über die Modellliste, bevor er gespeichert bleibt.
    func save(apiKey: String) async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = try await ResponsesClient(credentials: .apiKey(key)).models()
        guard !list.isEmpty else { throw CoachError.modelUnavailable }
        guard secrets.save(Data(key.utf8), Self.keyName) else { throw CoachError.signInFailed("Keychain") }
        use(.apiKey)
        await refreshAccess()
        try? await loadModels()
    }

    func deleteAPIKey() async {
        secrets.delete(Self.keyName)
        if provider == .apiKey { use(.chatGPT) }
        await refreshAccess()
    }

    private func setRevocationUnconfirmed(_ value: Bool) {
        revocationUnconfirmed = value
        defaults.set(value, forKey: Keys.revokeOpen)
    }

    // MARK: - Einwilligung

    func hasConsent(demo: Bool) -> Bool { demo ? demoConsentGiven || consentGiven : consentGiven }

    func giveConsent(demo: Bool) {
        if demo { demoConsentGiven = true } else { consentGiven = true }
        defaults.set(true, forKey: demo ? Keys.demoConsent : Keys.consent)
    }

    /// Ab sofort geht nichts mehr an OpenAI, bis erneut zugestimmt wird.
    func revokeConsent() {
        stop()
        consentGiven = false
        demoConsentGiven = false
        defaults.removeObject(forKey: Keys.consent)
        defaults.removeObject(forKey: Keys.demoConsent)
        VoiceSettings.shared.revokeConsent()
    }

    // MARK: - Unterhaltungen

    func newChat() {
        stop()
        current = nil
    }

    func open(_ conversation: CoachConversation) {
        guard conversation.id != current?.id else { return }
        stop()
        current = conversation
    }

    func delete(_ id: UUID) {
        if current?.id == id { newChat() }
        store.delete(id)
        conversations.removeAll { $0.id == id }
    }

    func deleteAllChats() {
        newChat()
        store.wipe()
        conversations = []
    }

    /// Unterhaltungen mit Demo-Daten laufen nicht mit echten weiter.
    func canContinue(demo: Bool) -> Bool { current.map { $0.isDemo == demo } ?? true }

    // MARK: - Fragen

    func send(_ text: String, model: AppModel) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, hasConsent(demo: model.demoMode), canContinue(demo: model.demoMode) else { return }
        guard !isAnswering else {
            // Ist die Antwort gerade fertig, wird daraus gleich eine neue Frage.
            _ = steering.add(text)
            queued.append(text)
            return
        }
        var conversation = current ?? CoachConversation(isDemo: model.demoMode)
        conversation.append(CoachMessage(user: text))
        answer(conversation, model: model)
    }

    /// Stellt die letzte Frage noch einmal.
    func retry(model: AppModel) {
        guard !isAnswering, hasConsent(demo: model.demoMode), canContinue(demo: model.demoMode),
              var conversation = current, canRetry else { return }
        if let undo, undo.message == conversation.messages.last?.id, undo.before != undo.after {
            guard (try? undo.before.restore()) != nil else { return }
        }
        if conversation.messages.last?.isUser == false { conversation.messages.removeLast() }
        guard conversation.messages.last?.isUser == true else { return }
        answer(conversation, model: model)
    }

    /// Eine Antwort, die etwas eingetragen hat, lässt sich nur wiederholen,
    /// solange sich das zurücknehmen lässt.
    var canRetry: Bool {
        guard let last = current?.messages.last, !last.isUser else { return true }
        if let undo, undo.message == last.id { return undo.before == undo.after || Logs.now == undo.after }
        return !last.cards.contains(where: \.isLogEntry)
    }

    func stop() {
        guard isAnswering else { return }
        answering?.cancel()
        answering = nil
        finish(.stopped)
        returnQueued()
    }

    private func returnQueued() {
        _ = steering.drain()
        if !queued.isEmpty { returnedDraft = queued.joined(separator: "\n") }
        queued = []
    }

    /// Alle Werkzeuge: Gesundheitsdaten, Tagebücher, Karten und Wetter.
    func registry(_ model: AppModel) -> CoachToolRegistry {
        let demo = model.demoMode
        return .standard.adding(TrainingTools.all(TrainingLog.shared.access(demo: demo)) + DietTools.all(DietLog.shared.access(demo: demo)) + [WeatherTool {
            guard await Coach.shared.usesLocationForWeather else { return nil }
            return await CoachLocation.shared.current()
        }])
    }

    /// Der Agent hinter der Stimme: mit derselben Anmeldung wie der Chat,
    /// sonst mit dem Schlüssel, der für die Stimme hinterlegt ist.
    func voiceAgent(_ model: AppModel, fallbackKey: String?) async throws -> (agent: CoachAgent, model: String) {
        if isReady {
            if modelSlug == nil { try await loadModels() }
            return (CoachAgent(client: ResponsesClient(credentials: credentials), registry: registry(model)), modelSlug ?? "")
        }
        guard let fallbackKey else { throw CoachError.notSignedIn }
        let client = ResponsesClient(credentials: .apiKey(fallbackKey))
        guard let first = try await client.models().first else { throw CoachError.modelUnavailable }
        return (CoachAgent(client: client, registry: registry(model)), first.slug)
    }

    /// Hängt ein gesprochenes Stück an den offenen Chat an.
    func append(spoken messages: [CoachMessage], demo: Bool) {
        guard !messages.isEmpty else { return }
        if isAnswering || !canContinue(demo: demo) { newChat() }
        var conversation = current ?? CoachConversation(isDemo: demo)
        messages.forEach { conversation.append($0) }
        current = conversation
        persist()
    }

    private func answer(_ start: CoachConversation, model: AppModel) {
        let turns = start.turns
        let snapshot = model.coachSnapshot
        var conversation = start
        let message = CoachMessage(answerAt: Date())
        conversation.append(message)
        current = conversation
        persist()
        isAnswering = true
        undo = Undo(message: message.id, before: .now, after: .now)
        let steering = CoachSteering()
        self.steering = steering
        let registry = registry(model)

        // Beim Wechsel in eine andere App darf die Antwort noch fertig werden.
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "pulse.coach") {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        answering = Task {
            var failure: CoachError?
            do {
                if modelSlug == nil { try await loadModels() }
                try Task.checkCancellation()
                let agent = CoachAgent(client: ResponsesClient(credentials: credentials), registry: registry)
                try await consume(agent.run(turns: turns, snapshot: snapshot, model: modelSlug ?? "", steering: steering))
            } catch {
                failure = .from(error)
            }
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            // Nach stop() gehört der Zustand schon der nächsten Aktion.
            guard !Task.isCancelled else { return }
            answering = nil
            finish(failure == nil ? .done : .failed, error: failure)
            if failure != nil {
                returnQueued()
            } else if !queued.isEmpty {
                let next = queued.joined(separator: "\n")
                queued = []
                send(next, model: model)
            }
            if [.sessionExpired, .notSignedIn, .planNotEnabled].contains(failure) { await refreshAccess() }
        }
    }

    /// Bündelt die vielen kleinen Textstücke, damit die Ansicht ruhig bleibt.
    private func consume(_ events: AsyncThrowingStream<CoachEvent, Error>) async throws {
        var pending = ""
        var lastUpdate = ContinuousClock.now
        func flush() {
            guard !pending.isEmpty else { return }
            update { $0.apply(.textDelta(pending)) }
            pending = ""
            lastUpdate = .now
        }
        do {
            for try await event in events {
                try Task.checkCancellation()
                if case .textDelta(let delta) = event {
                    pending += delta
                    if lastUpdate.duration(to: .now) > .milliseconds(60) { flush() }
                } else {
                    flush()
                    if case .steered(let text) = event { split(at: text) } else { update { $0.apply(event) } }
                }
            }
        } catch {
            if !Task.isCancelled { flush() }
            throw error
        }
        try Task.checkCancellation()
        flush()
    }

    /// Eine Zwischenfrage ist angekommen: Was bis hier steht, bleibt als eigene
    /// Antwort, danach beginnt eine neue.
    private func split(at text: String) {
        guard var conversation = current, let last = conversation.messages.indices.last else { return }
        if let index = queued.firstIndex(of: text) { queued.remove(at: index) }
        if conversation.messages[last].parts.isEmpty {
            conversation.messages.remove(at: last)
        } else {
            conversation.messages[last].finish(.done)
        }
        let message = CoachMessage(answerAt: Date())
        conversation.append(CoachMessage(user: text))
        conversation.append(message)
        current = conversation
        undo = Undo(message: message.id, before: .now, after: .now)
        persist()
    }

    private func update(_ change: (inout CoachMessage) -> Void) {
        guard var conversation = current, let last = conversation.messages.indices.last,
              !conversation.messages[last].isUser else { return }
        change(&conversation.messages[last])
        current = conversation
    }

    private func finish(_ state: CoachMessage.State, error: CoachError? = nil) {
        isAnswering = false
        undo?.after = .now
        update { $0.finish(state, error: error) }
        persist()
    }

    private func persist() {
        guard let current else { return }
        store.save(current)
        conversations.removeAll { $0.id == current.id }
        conversations.insert(current, at: 0)
    }

    // MARK: - Alles löschen

    /// Teil von „Alle Daten löschen“: Chats, Einwilligung, Schlüssel, Anmeldung.
    func wipe() {
        deleteAllChats()
        revokeConsent()
        VoiceSettings.shared.wipe()
        secrets.delete(Self.keyName)
        use(.chatGPT)
        for provider in [CoachProvider.chatGPT, .apiKey] { defaults.removeObject(forKey: Keys.model + provider.rawValue) }
        defaults.removeObject(forKey: Keys.planWelcome)
        accounts = []
        hasAPIKey = false
        Task {
            let confirmed = await auth.wipe()
            setRevocationUnconfirmed(!confirmed)
        }
    }
}

extension AppModel {
    /// Alles, was der Coach sehen darf. Wege gehören nicht dazu.
    var coachSnapshot: CoachSnapshot {
        var snapshot = CoachSnapshot(
            days: store.days, recovery: recoveryResults, sleep: sleepAnalyses, strain: strainResults, ages: ageResults,
            journal: journalEntries.filter { !$0.value.isEmpty }, insights: journalInsights, bedtime: bedtimeTonight,
            // Im Demo-Modus geht ein festes Beispielprofil mit, nie das eigene.
            profile: demoMode ? .sample : .init(
                age: age, sex: sex, heightCm: heightCm, weightKg: weightKg,
                maxHR: strainConfig.maxHR, maxHRIsManual: maxHROverride > 0, baseSleepNeedMinutes: baseSleepNeedMinutes
            ),
            language: language, isDemo: demoMode, lastSync: lastSyncAt
        )
        snapshot.vitals = vitals
        if CalendarModel.shared.sharesWithCoach, !demoMode {
            snapshot.events = CalendarModel.shared.visibleEvents
            snapshot.eventImpacts = CalendarModel.shared.impacts
        }
        return snapshot
    }
}
