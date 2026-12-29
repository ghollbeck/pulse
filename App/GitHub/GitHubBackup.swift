import Foundation
import Observation
import UIKit

/// Zustand des GitHub-Backups: Verbindung, automatischer Upload, Fortschritt.
/// Das Token liegt nur im Schlüsselbund und wird je Aktion frisch gelesen.
@MainActor
@Observable
final class GitHubBackup {
    static let shared = GitHubBackup()

    static let defaultRepositoryName = "pulse-health-data"

    private enum Keys {
        static let repository = "github.repository"
        static let automatic = "github.automatic"
        static let lastUpload = "github.lastUploadAt"
        static let tokenExpiry = "github.tokenExpiry"
        static let routes = "github.includeRoutes"
        static let journal = "github.includeJournal"
        static let calendar = "github.includeCalendar"
        static let service = "com.gaborhollbeck.pulse.github"
        static let account = "token"
    }

    /// „besitzer/name“, nil solange nichts eingerichtet ist.
    private(set) var repository: String?
    var automatic: Bool {
        didSet { defaults.set(automatic, forKey: Keys.automatic) }
    }
    var includesRoutes: Bool { didSet { defaults.set(includesRoutes, forKey: Keys.routes) } }
    var includesJournal: Bool { didSet { defaults.set(includesJournal, forKey: Keys.journal) } }
    var includesCalendar: Bool { didSet { defaults.set(includesCalendar, forKey: Keys.calendar) } }
    private(set) var lastUploadAt: Date?
    private(set) var tokenExpiry: Date?
    /// nil, wenn gerade nichts läuft.
    private(set) var progress: Double?
    private(set) var lastResult: GitHubUploadResult?
    var error: GitHubError?

    var isConnected: Bool { repository != nil }
    var isUploading: Bool { progress != nil }

    @ObservationIgnored private var upload: Task<Void, Never>?
    /// Ein Sync endete während eines Uploads: danach noch einmal hochladen.
    @ObservationIgnored private var uploadAgain = false
    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {
        repository = defaults.string(forKey: Keys.repository)
        automatic = defaults.bool(forKey: Keys.automatic)
        includesRoutes = defaults.object(forKey: Keys.routes) as? Bool ?? true
        includesJournal = defaults.object(forKey: Keys.journal) as? Bool ?? true
        includesCalendar = defaults.object(forKey: Keys.calendar) as? Bool ?? true
        lastUploadAt = defaults.object(forKey: Keys.lastUpload) as? Date
        tokenExpiry = defaults.object(forKey: Keys.tokenExpiry) as? Date
    }

    // MARK: - Einrichten

    /// Prüft Token und Repository; erst wenn beides passt, wird gespeichert.
    func connect(token: String, repository input: String) async throws {
        let client = try GitHubClient(token: token)
        let login = try await client.login()
        let name = try GitHubRepoName(parsing: input, defaultOwner: login)
        guard !name.isAppRepository else { throw GitHubError.ownFork }
        try await client.repository(name).checkSafe(expected: name)
        try store(token: token, repository: name, expiry: client.tokenExpiry)
    }

    func createRepository(token: String, name input: String) async throws {
        let client = try GitHubClient(token: token)
        let login = try await client.login()
        let name = try GitHubRepoName(parsing: input, defaultOwner: login)
        // POST /user/repos legt immer im eigenen Konto an.
        guard name.owner.lowercased() == login.lowercased() else { throw GitHubError.cannotCreateRepository }
        guard !name.isAppRepository else { throw GitHubError.ownFork }
        _ = try await client.createPrivateRepository(name: name.name)
        try await client.repository(name).checkSafe(expected: name)
        try store(token: token, repository: name, expiry: client.tokenExpiry)
    }

    func usableRepositories(token: String) async throws -> [String] {
        try await GitHubClient(token: token).usableRepositories().map(\.fullName)
    }

    private func store(token: String, repository name: GitHubRepoName, expiry: Date?) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keychain.save(Data(trimmed.utf8), service: Keys.service, account: Keys.account) else {
            throw GitHubError.keychain
        }
        repository = name.fullName
        defaults.set(name.fullName, forKey: Keys.repository)
        remember(expiry: expiry)
        automatic = true
        error = nil
    }

    /// Entfernt das Token und stoppt einen laufenden Upload. Was schon auf GitHub
    /// liegt, bleibt dort.
    func disconnect() {
        upload?.cancel()
        uploadAgain = false
        Keychain.delete(service: Keys.service, account: Keys.account)
        for key in [Keys.repository, Keys.automatic, Keys.lastUpload, Keys.tokenExpiry] {
            defaults.removeObject(forKey: key)
        }
        repository = nil
        automatic = false
        lastUploadAt = nil
        tokenExpiry = nil
        lastResult = nil
        error = nil
    }

    private func remember(expiry: Date?) {
        tokenExpiry = expiry
        defaults.set(expiry, forKey: Keys.tokenExpiry)
    }

    // MARK: - Hochladen

    /// Aufgerufen am Ende jedes Syncs.
    func syncFinished(_ model: AppModel) {
        guard isConnected, automatic, !model.demoMode, !model.launchedLocked, model.hasData else { return }
        if isUploading {
            uploadAgain = true
        } else {
            uploadNow(model)
        }
    }

    func uploadNow(_ model: AppModel) {
        guard !isUploading, let repository else { return }
        error = nil
        guard !model.demoMode else {
            error = .demoData
            return
        }
        guard let data = Keychain.load(service: Keys.service, account: Keys.account),
              let client = try? GitHubClient(token: String(decoding: data, as: UTF8.self)),
              let name = try? GitHubRepoName(parsing: repository, defaultOwner: "") else {
            error = .unauthorized
            return
        }
        var input = Self.snapshot(model)
        input.extras = ExportExtras.vitals(model.vitals)
        if let training = ExportExtras.training(TrainingLog.shared.data) { input.extras.append(training) }
        if includesJournal, let journal = ExportExtras.journal(model.journalEntries) { input.extras.append(journal) }
        if includesCalendar, CalendarModel.shared.isConnected,
           let events = ExportExtras.calendar(CalendarModel.shared.visibleEvents, impacts: CalendarModel.shared.impacts) {
            input.extras.append(events)
        }
        if includesRoutes {
            LocationTracker.shared.saveBuffer()
            input.extras += ExportExtras.routes(LocationTracker.shared.store)
        }
        progress = 0

        // iOS gibt nach dem Verlassen der App rund 30 s. Reicht das nicht, wird
        // abgebrochen; der nächste Upload fängt mit dem Rest an.
        var background: UIBackgroundTaskIdentifier = .invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "pulse.github") { [weak self] in
            self?.upload?.cancel()
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }

        upload = Task { [weak self] in
            let outcome = await Self.run(client: client, name: name, input: input) { value in
                Task { @MainActor in
                    guard let self, self.isUploading else { return }
                    self.progress = max(self.progress ?? 0, value)
                }
            }
            if let self {
                self.finish(outcome, repository: repository, expiry: client.tokenExpiry, model: model)
            }
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
                background = .invalid
            }
        }
    }

    private func finish(
        _ outcome: Result<GitHubUploadResult, GitHubError>, repository uploaded: String, expiry: Date?, model: AppModel
    ) {
        progress = nil
        upload = nil
        guard repository == uploaded else { return } // inzwischen getrennt
        if let expiry { remember(expiry: expiry) }
        switch outcome {
        case .success(let result):
            lastResult = result
            lastUploadAt = Date()
            defaults.set(lastUploadAt, forKey: Keys.lastUpload)
        case .failure(let failure):
            error = failure
        }
        if uploadAgain {
            uploadAgain = false
            if case .success = outcome { syncFinished(model) }
        }
    }

    /// Kodieren, Prüfsummen und Netz laufen nicht auf dem Main Actor.
    private nonisolated static func run(
        client: GitHubClient, name: GitHubRepoName, input: ExportInput,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> Result<GitHubUploadResult, GitHubError> {
        do {
            return .success(try await GitHubUploader(client: client, repo: name).upload(input, progress: progress))
        } catch let error as GitHubError {
            return .failure(error)
        } catch {
            return .failure(.badResponse)
        }
    }

    private static func snapshot(_ model: AppModel) -> ExportInput {
        let days = model.store.days
        let scores = days.reduce(into: [String: ExportScores]()) { result, day in
            result[day.key] = ExportScores(
                record: day.value, recovery: model.recovery(for: day.key), strain: model.strain(for: day.key),
                sleep: model.sleep(for: day.key), age: model.ageResult(for: day.key),
                vitals: model.vitals[day.key]
            )
        }
        // Fehlt der Minutenpuls eines Tages, sinkt sein Strain und damit auch der
        // Schlafbedarf der Tage danach. Eine Woche Abstand hält das heraus.
        let reliableDays = max(1, model.store.hrRetentionDays - 7)
        return ExportInput(
            days: days, scores: scores,
            scoresReliableFrom: DayKey.addDays(DayKey.today(), -reliableDays),
            settings: ExportSettings(
                age: model.age, sex: model.sex, maxHeartRate: model.strainConfig.maxHR,
                baseSleepNeedMinutes: model.baseSleepNeedMinutes,
                heightCm: model.heightCm, weightKg: model.weightKg
            ),
            isDemo: model.demoMode
        )
    }
}
