import Foundation
import Observation

/// Ernährungstagebuch der App, aufgebaut wie `TrainingLog`: Der Coach trägt
/// über `access` ein, der Tab über `change`; beide schreiben sofort.
@MainActor
@Observable
final class DietLog {
    static let shared = DietLog()

    private(set) var data = DietLogData()
    /// Die Datei ist da, lässt sich aber nicht lesen. Dann wird nichts
    /// geschrieben, damit nichts verloren geht.
    private(set) var isUnreadable = false
    private(set) var isDemo = false
    @ObservationIgnored private var store: DietStore?

    private init() {}

    func use(demo: Bool) {
        guard store == nil || demo != isDemo else { return }
        isDemo = demo
        let store = DietStore(directory: AppModel.dataDirectory, demo: demo)
        self.store = store
        do {
            data = try store.load() ?? (demo ? DemoDiet.make(today: DayKey.today()) : DietLogData())
            isUnreadable = false
        } catch {
            data = DietLogData()
            isUnreadable = true
        }
    }

    func change(_ work: (inout DietLogData) throws -> Void) throws {
        guard let store, !isUnreadable else { throw DietLogError.unreadable }
        var copy = data
        try work(&copy)
        guard copy != data else { return }
        do { try store.save(copy) } catch { throw DietLogError.notSaved }
        data = copy
    }

    func access(demo: Bool) -> DietLogAccess {
        DietLogAccess(
            read: { try await MainActor.run { try DietLog.shared.checked(demo).data } },
            update: { work in try await MainActor.run { try DietLog.shared.checked(demo).change(work) } }
        )
    }

    private func checked(_ demo: Bool) throws -> DietLog {
        guard demo == isDemo else { throw CoachToolError("The food log was switched meanwhile. Nothing was saved.") }
        guard !isUnreadable else { throw CoachToolError("The food log file cannot be read. Nothing was saved. Tell the user.") }
        return self
    }

    /// Teil von „Alle Daten löschen“.
    func wipe() {
        for demo in [true, false] { DietStore(directory: AppModel.dataDirectory, demo: demo).wipe() }
        store = nil
        use(demo: isDemo)
    }
}

extension AppModel {
    /// Vorschlag aus dem Profil und, was davon überschrieben ist.
    var suggestedDiet: Nutrients { DietGoals.suggested(age: age, sex: sex, heightCm: heightCm, weightKg: weightKg) }
    var dietTargets: Nutrients { DietLog.shared.data.goals.resolved(suggestedDiet) }
}
