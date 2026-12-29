import Foundation

/// Besitzer und Name eines Repositorys, geprüft: nur Zeichen, die GitHub erlaubt,
/// damit nichts Fremdes in einen URL-Pfad gerät.
public struct GitHubRepoName: Hashable, Sendable {
    public let owner: String
    public let name: String

    public var fullName: String { "\(owner)/\(name)" }

    public init(owner: String, name: String) throws {
        guard Self.isValid(owner), Self.isValid(name) else { throw GitHubError.invalidRepositoryName }
        self.owner = owner
        self.name = name
    }

    /// Nimmt „name“, „besitzer/name“ oder eine eingefügte github.com-Adresse.
    public init(parsing input: String, defaultOwner: String) throws {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www.", "github.com/"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased().hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: try self.init(owner: defaultOwner, name: parts[0])
        case 2: try self.init(owner: parts[0], name: parts[1])
        default: throw GitHubError.invalidRepositoryName
        }
    }

    private static func isValid(_ part: String) -> Bool {
        guard (1...100).contains(part.count), part != ".", part != ".." else { return false }
        return part.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
        }
    }

    /// Das öffentliche Repository der App: dorthin dürfen nie Daten.
    public var isAppRepository: Bool {
        ["ghollbeck/pulse", "luraxx/pulse"].contains(fullName.lowercased())
    }
}

public struct GitHubRepository: Decodable, Sendable, Identifiable {
    public struct Permissions: Decodable, Sendable {
        public let push: Bool?
    }

    public let id: Int
    public let fullName: String
    /// Optional, damit eine Antwort ohne dieses Feld als „nicht privat“ gilt.
    public let isPrivate: Bool?
    public let visibility: String?
    public let fork: Bool?
    public let archived: Bool?
    public let defaultBranch: String?
    public let permissions: Permissions?

    enum CodingKeys: String, CodingKey {
        case id, visibility, fork, archived, permissions
        case fullName = "full_name"
        case isPrivate = "private"
        case defaultBranch = "default_branch"
    }

    /// Die harte Regel vor jedem Upload. „internal“ ist zwar `private == true`,
    /// aber für das ganze Unternehmen lesbar und zählt deshalb nicht als privat.
    public func checkSafe(expected: GitHubRepoName) throws {
        guard !expected.isAppRepository, fork != true else { throw GitHubError.ownFork }
        guard fullName.lowercased() == expected.fullName.lowercased() else { throw GitHubError.repositoryMismatch }
        guard isPrivate == true, visibility == nil || visibility == "private" else {
            throw GitHubError.repositoryNotPrivate
        }
        guard archived != true else { throw GitHubError.archived }
    }

    /// Für die Auswahlliste: nur, was `checkSafe` auch annehmen würde.
    public var isUsable: Bool {
        guard permissions?.push != false,
              let name = try? GitHubRepoName(parsing: fullName, defaultOwner: "") else { return false }
        return (try? checkSafe(expected: name)) != nil
    }
}

struct GitHubTreeEntry: Encodable {
    let path: String
    let content: String
    let mode = "100644"
    let type = "blob"
}

/// Folgt keiner Weiterleitung. Sonst könnte ein umbenanntes Repository Daten an
/// ein ungeprüftes Ziel lenken oder das Token an einen fremden Host gehen.
private final class GitHubNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Schmaler Client für die GitHub-REST-API. Das Token steht nur im
/// Authorization-Header, nie in URL, Body oder Fehlertext.
public final class GitHubClient: @unchecked Sendable {
    private static let base = "https://api.github.com"

    private let token: String
    private let session: URLSession
    private let retryDelay: TimeInterval
    private let lock = NSLock()
    private var expiry: Date?

    /// Ablaufdatum des Tokens, sofern GitHub es mitgeschickt hat.
    public var tokenExpiry: Date? {
        lock.lock()
        defer { lock.unlock() }
        return expiry
    }

    public init(token: String, configuration: URLSessionConfiguration = .ephemeral, retryDelay: TimeInterval = 2) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (20...1000).contains(trimmed.count), trimmed.unicodeScalars.allSatisfy({
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
        }) else { throw GitHubError.invalidToken }
        self.token = trimmed
        self.retryDelay = retryDelay
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration, delegate: GitHubNoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    // MARK: - Konto und Repositorys

    public func login() async throws -> String {
        struct User: Decodable { let login: String }
        return try decode(User.self, from: try await send("GET", "/user")).login
    }

    public func repository(_ repo: GitHubRepoName) async throws -> GitHubRepository {
        try decode(GitHubRepository.self, from: try await send("GET", Self.path(repo)))
    }

    /// Private Repositorys, auf die das Token schreiben darf, zuletzt benutzte zuerst.
    public func usableRepositories() async throws -> [GitHubRepository] {
        let data = try await send("GET", "/user/repos", query: "?visibility=private&sort=pushed&per_page=100")
        return try decode([GitHubRepository].self, from: data).filter(\.isUsable)
    }

    public func createPrivateRepository(name: String) async throws -> GitHubRepository {
        struct Body: Encodable {
            let name: String
            let description = "Health data backup written by Pulse"
            let `private` = true
            let has_issues = false
            let has_projects = false
            let has_wiki = false
        }
        do {
            // Nicht wiederholen: Ein zweiter Versuch träfe auf das gerade angelegte Repository.
            let data = try await send("POST", "/user/repos", body: Body(name: name), retries: 0)
            return try decode(GitHubRepository.self, from: data)
        } catch GitHubError.forbidden, GitHubError.repositoryNotFound {
            throw GitHubError.cannotCreateRepository
        } catch GitHubError.rejected {
            throw GitHubError.repositoryExists
        }
    }

    // MARK: - Lesen

    private struct Object: Decodable { let sha: String }

    /// Commit an der Spitze des Branches, nil bei einem leeren Repository.
    func head(_ repo: GitHubRepoName, branch: String) async throws -> String? {
        struct Ref: Decodable { let object: Object }
        do {
            let data = try await send("GET", Self.path(repo) + "/git/ref/heads/" + Self.escape(branch))
            return try decode(Ref.self, from: data).object.sha
        } catch GitHubError.repositoryNotFound, GitHubError.rejected(409) {
            return nil
        }
    }

    func treeOfCommit(_ repo: GitHubRepoName, commit: String) async throws -> String {
        struct Commit: Decodable { let tree: Object }
        let data = try await send("GET", Self.path(repo) + "/git/commits/" + commit)
        return try decode(Commit.self, from: data).tree.sha
    }

    func paths(_ repo: GitHubRepoName, tree: String) async throws -> Set<String> {
        struct Entry: Decodable { let path: String }
        struct Tree: Decodable { let tree: [Entry]; let truncated: Bool? }
        let data = try await send("GET", Self.path(repo) + "/git/trees/" + tree, query: "?recursive=1")
        let decoded = try decode(Tree.self, from: data)
        guard decoded.truncated != true else { throw GitHubError.repositoryTooLarge }
        return Set(decoded.tree.map(\.path))
    }

    /// Dateiinhalt an einem festen Commit, nil wenn es die Datei nicht gibt.
    func file(_ repo: GitHubRepoName, path: String, commit: String) async throws -> Data? {
        do {
            return try await send(
                "GET", Self.path(repo) + "/contents/" + Self.escape(path), query: "?ref=" + commit,
                accept: "application/vnd.github.raw+json"
            )
        } catch GitHubError.repositoryNotFound {
            return nil
        }
    }

    // MARK: - Schreiben

    /// Erster Commit in ein leeres Repository. Die Git Data API verweigert dort
    /// jeden Aufruf (409), nur die Contents API kann den Branch anlegen.
    func createFirstFile(_ repo: GitHubRepoName, path: String, content: String, message: String) async throws -> String {
        struct Body: Encodable { let message: String; let content: String }
        struct Response: Decodable { let commit: Object }
        let body = Body(message: message, content: Data(content.utf8).base64EncodedString())
        do {
            let data = try await send("PUT", Self.path(repo) + "/contents/" + Self.escape(path), body: body, retries: 0)
            return try decode(Response.self, from: data).commit.sha
        } catch GitHubError.rejected {
            throw GitHubError.conflict // Datei oder Branch ist inzwischen doch da
        } catch GitHubError.repositoryNotFound {
            throw GitHubError.forbidden // lesbar, aber nicht beschreibbar
        }
    }

    func createTree(_ repo: GitHubRepoName, base: String, entries: [GitHubTreeEntry]) async throws -> String {
        struct Body: Encodable { let base_tree: String; let tree: [GitHubTreeEntry] }
        let data = try await write(Self.path(repo) + "/git/trees", Body(base_tree: base, tree: entries))
        return try decode(Object.self, from: data).sha
    }

    func createCommit(_ repo: GitHubRepoName, message: String, tree: String, parent: String) async throws -> String {
        struct Body: Encodable { let message: String; let tree: String; let parents: [String] }
        let data = try await write(Self.path(repo) + "/git/commits", Body(message: message, tree: tree, parents: [parent]))
        return try decode(Object.self, from: data).sha
    }

    /// Schiebt den Branch weiter, nie mit force. Hat sich der Branch bewegt,
    /// antwortet GitHub mit 422 („not a fast forward“) oder 409.
    func moveHead(_ repo: GitHubRepoName, branch: String, to commit: String) async throws {
        struct Body: Encodable { let sha: String; let force = false }
        do {
            _ = try await send(
                "PATCH", Self.path(repo) + "/git/refs/heads/" + Self.escape(branch),
                body: Body(sha: commit), retries: 0
            )
        } catch GitHubError.repositoryNotFound {
            throw GitHubError.forbidden
        }
    }

    /// Bäume und Commits hängen an nichts, bis der Branch sie zeigt. Doppelt
    /// angelegte schaden nicht, deshalb darf hier wiederholt werden.
    private func write<B: Encodable>(_ path: String, _ body: B) async throws -> Data {
        do {
            return try await send("POST", path, body: body)
        } catch GitHubError.repositoryNotFound {
            throw GitHubError.forbidden
        }
    }

    // MARK: - HTTP

    private static func path(_ repo: GitHubRepoName) -> String {
        "/repos/\(repo.owner)/\(repo.name)"
    }

    private static func escape(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError.badResponse
        }
    }

    private func send(_ method: String, _ path: String, query: String = "") async throws -> Data {
        try await send(method, path, query: query, body: String?.none)
    }

    private func send(_ method: String, _ path: String, query: String = "", accept: String) async throws -> Data {
        try await send(method, path, query: query, body: String?.none, accept: accept)
    }

    private func send<B: Encodable>(
        _ method: String, _ path: String, query: String = "", body: B?,
        accept: String = "application/vnd.github+json", retries: Int = 1
    ) async throws -> Data {
        guard let url = URL(string: Self.base + path + query) else { throw GitHubError.invalidRepositoryName }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Pulse-iOS", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try JSONEncoder().encode(body)
            } catch {
                throw GitHubError.badResponse
            }
        }

        var attempt = 0
        while true {
            do {
                return try await sendOnce(request)
            } catch let error as GitHubError {
                switch error {
                case .server, .network:
                    guard attempt < retries else { throw error }
                    attempt += 1
                    do {
                        try await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
                    } catch {
                        throw GitHubError.cancelled
                    }
                default:
                    throw error
                }
            }
        }
    }

    private func sendOnce(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw GitHubError.cancelled
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: throw GitHubError.offline
            default: throw GitHubError.network
            }
        } catch is CancellationError {
            throw GitHubError.cancelled
        } catch {
            throw GitHubError.network
        }
        guard let http = response as? HTTPURLResponse else { throw GitHubError.badResponse }
        noteExpiry(http)

        switch http.statusCode {
        case 200..<300: return data
        case 300..<400: throw GitHubError.repositoryMismatch
        case 401: throw GitHubError.unauthorized
        case 403, 429:
            if let limit = Self.rateLimit(http, data: data) { throw limit }
            throw GitHubError.forbidden
        case 404: throw GitHubError.repositoryNotFound
        case 500...: throw GitHubError.server(http.statusCode)
        default: throw GitHubError.rejected(http.statusCode)
        }
    }

    /// 403 heißt bei GitHub „keine Berechtigung“ oder „zu viele Anfragen“.
    private static func rateLimit(_ http: HTTPURLResponse, data: Data) -> GitHubError? {
        if let seconds = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) {
            return .rateLimited(until: Date().addingTimeInterval(seconds))
        }
        if http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
            let reset = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init)
            return .rateLimited(until: reset.map(Date.init(timeIntervalSince1970:)))
        }
        let mentionsLimit = String(decoding: data.prefix(2000), as: UTF8.self).lowercased().contains("rate limit")
        return http.statusCode == 429 || mentionsLimit ? .rateLimited(until: nil) : nil
    }

    private func noteExpiry(_ http: HTTPURLResponse) {
        // Format: „2027-01-28 09:15:00 UTC“ oder mit „+0100“ statt „UTC“.
        guard let raw = http.value(forHTTPHeaderField: "GitHub-Authentication-Token-Expiration") else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss zzz"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                lock.lock()
                expiry = date
                lock.unlock()
                return
            }
        }
    }
}
