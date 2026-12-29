import Foundation

/// Alles, was beim GitHub-Backup schiefgehen kann. Die Fälle tragen absichtlich
/// weder Antworttexte noch Header noch das Token: was hier nicht drinsteht, kann
/// auch nicht in einer Meldung oder einem Log landen.
public enum GitHubError: Error, Equatable, Sendable {
    case invalidToken
    case invalidRepositoryName
    case unauthorized
    case forbidden
    case repositoryNotFound
    case repositoryNotPrivate
    case ownFork
    case repositoryMismatch
    case archived
    case cannotCreateRepository
    case repositoryExists
    case demoData
    case noData
    case newerSchema
    case repositoryTooLarge
    case conflict
    case rejected(Int)
    case rateLimited(until: Date?)
    case offline
    case network
    case server(Int)
    case badResponse
    case keychain
    case cancelled

    public func message(_ language: PulseLanguage) -> String {
        func loc(_ de: String, _ en: String) -> String { language == .de ? de : en }
        switch self {
        case .invalidToken:
            return loc("Das sieht nicht nach einem GitHub-Token aus. Es beginnt mit „github_pat_“ oder „ghp_“.",
                       "This does not look like a GitHub token. It starts with github_pat_ or ghp_.")
        case .invalidRepositoryName:
            return loc("Ungültiger Repository-Name. Erlaubt sind Buchstaben, Ziffern, Punkt, Minus und Unterstrich.",
                       "Invalid repository name. Use letters, digits, dots, hyphens and underscores.")
        case .unauthorized:
            return loc("GitHub lehnt das Token ab (401). Es ist abgelaufen, widerrufen oder unvollständig kopiert. Erstelle ein neues und verbinde erneut.",
                       "GitHub rejected the token (401). It has expired, was revoked or was not copied completely. Create a new one and connect again.")
        case .forbidden:
            return loc("Dem Token fehlt die Berechtigung (403). Nötig ist „Contents: Read and write“ für dieses Repository.",
                       "The token lacks permission (403). It needs Contents: Read and write for this repository.")
        case .repositoryNotFound:
            return loc("Repository nicht gefunden (404). Entweder gibt es das Repository noch nicht, oder das Token hat keinen Zugriff darauf.",
                       "Repository not found (404). Either it does not exist yet, or the token has no access to it.")
        case .repositoryNotPrivate:
            return loc("Dieses Repository ist nicht privat. Pulse lädt Gesundheitsdaten nur in private Repositorys hoch. Es wurde nichts mehr hochgeladen.",
                       "This repository is not private. Pulse only uploads health data to private repositories. The upload was stopped.")
        case .ownFork:
            return loc("Das ist ein Fork oder das Repository der App selbst. Nimm ein eigenes, privates Repository nur für deine Daten.",
                       "This is a fork or the app's own repository. Use a separate private repository just for your data.")
        case .repositoryMismatch:
            return loc("GitHub antwortet mit einem anderen Repository. Vermutlich wurde es umbenannt oder verschoben. Trenne die Verbindung und verbinde es neu.",
                       "GitHub answered with a different repository. It was probably renamed or moved. Disconnect and connect it again.")
        case .archived:
            return loc("Das Repository ist archiviert und damit schreibgeschützt.", "The repository is archived and therefore read-only.")
        case .cannotCreateRepository:
            return loc("Dieses Token darf keine Repositorys anlegen. Lege es über den Link auf GitHub an und gib dem Token Zugriff darauf.",
                       "This token may not create repositories. Create it on GitHub using the link and give the token access to it.")
        case .repositoryExists:
            return loc("GitHub konnte das Repository nicht anlegen. Wahrscheinlich gibt es den Namen schon, und das Token hat noch keinen Zugriff darauf.",
                       "GitHub could not create the repository. The name probably exists already and the token has no access to it yet.")
        case .demoData:
            return loc("Im Demo-Modus wird nichts hochgeladen: Das sind erfundene Daten. Beende die Demo und verbinde Google Health.",
                       "Nothing is uploaded in demo mode because the data is made up. End the demo and connect Google Health.")
        case .noData:
            return loc("Es gibt noch keine Daten zum Hochladen. Synchronisiere zuerst mit Google Health.",
                       "There is no data to upload yet. Sync with Google Health first.")
        case .newerSchema:
            return loc("Das Repository wurde von einer neueren Pulse-Version geschrieben. Aktualisiere die App.",
                       "The repository was written by a newer version of Pulse. Update the app.")
        case .repositoryTooLarge:
            return loc("Das Repository enthält zu viele Dateien, um es sicher zu prüfen. Nimm ein eigenes Repository nur für Pulse.",
                       "The repository has too many files to check safely. Use a repository just for Pulse.")
        case .conflict:
            return loc("Das Repository wurde gleichzeitig von woanders geändert. Es wurde nichts überschrieben, versuche es noch einmal.",
                       "The repository was changed from elsewhere at the same time. Nothing was overwritten, please try again.")
        case .rejected(let code):
            return loc("GitHub hat die Änderung abgelehnt (\(code)). Vielleicht verhindert eine Branch-Regel direkte Commits.",
                       "GitHub rejected the change (\(code)). A branch rule may be blocking direct commits.")
        case .rateLimited(let until):
            guard let until else {
                return loc("GitHub bremst gerade (Anfragelimit). Versuche es in ein paar Minuten erneut.",
                           "GitHub is limiting requests. Try again in a few minutes.")
            }
            let minutes = max(1, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
            return loc("GitHub bremst gerade (Anfragelimit). Versuche es in etwa \(minutes) min erneut.",
                       "GitHub is limiting requests. Try again in about \(minutes) min.")
        case .offline:
            return loc("Keine Internetverbindung. Der nächste Upload holt alles nach.",
                       "No internet connection. The next upload catches up on everything.")
        case .network:
            return loc("GitHub war nicht erreichbar. Der nächste Upload holt alles nach.",
                       "Could not reach GitHub. The next upload catches up on everything.")
        case .server(let code):
            return loc("GitHub hat gerade eine Störung (\(code)). Versuche es später erneut.",
                       "GitHub is having problems (\(code)). Try again later.")
        case .badResponse:
            return loc("Unerwartete Antwort von GitHub. Es wurde nichts überschrieben.",
                       "Unexpected response from GitHub. Nothing was overwritten.")
        case .keychain:
            return loc("Das Token konnte nicht im Schlüsselbund gespeichert werden.", "The token could not be saved in the Keychain.")
        case .cancelled:
            return loc("Upload unterbrochen. Das Repository ist unverändert, der nächste Upload holt alles nach.",
                       "Upload interrupted. The repository is unchanged, the next upload catches up on everything.")
        }
    }
}
