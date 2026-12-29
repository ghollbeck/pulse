import Foundation

public struct GitHubUploadResult: Sendable, Equatable {
    /// Neu geschriebene oder geänderte Tage.
    public var uploadedDays: Int
    public var unchangedDays: Int
    /// Tage, deren Datei im Repository unlesbar ist und deshalb unberührt blieb.
    public var skippedDays: Int
    /// Weitere Dateien wie Wege und Termine
    public var extraFiles = 0
    /// nil, wenn es nichts zu tun gab.
    public var commit: String?
}

/// Lädt die Tagesdaten in genau einem Commit hoch. Bis zum letzten Schritt, dem
/// Weiterschieben des Branches, ist im Repository nichts zu sehen: Ein Abbruch
/// lässt es also immer im vorherigen, gültigen Zustand.
public struct GitHubUploader: Sendable {
    private let client: GitHubClient
    private let repo: GitHubRepoName
    /// Dateien gehen direkt im Tree-Aufruf mit, statt je Datei einen Blob-Aufruf
    /// zu brauchen: GitHub erlaubt nur 80 schreibende Anfragen pro Minute.
    private let maxBatchBytes: Int

    public init(client: GitHubClient, repo: GitHubRepoName, maxBatchBytes: Int = 2_000_000) {
        self.client = client
        self.repo = repo
        self.maxBatchBytes = maxBatchBytes
    }

    public func upload(
        _ input: ExportInput,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> GitHubUploadResult {
        guard !input.isDemo else { throw GitHubError.demoData }
        guard !repo.isAppRepository else { throw GitHubError.ownFork }

        let days = input.days.values.compactMap { record in
            DayDocument(record: record, scores: input.scores[record.date], timeZone: input.timeZone.identifier)
        }.sorted { $0.date < $1.date }
        guard !days.isEmpty else { throw GitHubError.noData }

        do {
            return try await attempt(input, days: days, progress: progress)
        } catch GitHubError.conflict {
            // Jemand war schneller: einmal auf dem neuen Stand von vorn, nie mit force.
            return try await attempt(input, days: days, progress: progress)
        }
    }

    private func checkedRepository() async throws -> GitHubRepository {
        try Self.checkCancelled()
        let info = try await client.repository(repo)
        try info.checkSafe(expected: repo)
        return info
    }

    private func attempt(
        _ input: ExportInput, days: [DayDocument], progress: (@Sendable (Double) -> Void)?
    ) async throws -> GitHubUploadResult {
        progress?(0.02)
        let info = try await checkedRepository()
        let branch = info.defaultBranch ?? "main"

        let readmeText = ExportReadme.text
        let head: String
        if let existing = try await client.head(repo, branch: branch) {
            head = existing
        } else {
            head = try await client.createFirstFile(
                repo, path: "README.md", content: readmeText, message: "docs: describe the data format"
            )
        }
        let baseTree = try await client.treeOfCommit(repo, commit: head)
        let existingPaths = try await client.paths(repo, tree: baseTree)

        func read(_ path: String) async throws -> Data? {
            try Self.checkCancelled()
            return existingPaths.contains(path) ? try await client.file(repo, path: path, commit: head) : nil
        }

        let oldManifest = try ExportManifest.decode(try await read(ExportManifest.path)) ?? ExportManifest()
        var manifest = oldManifest
        var csv = DailyCSV(parsing: try await read(DailyCSV.path))
        progress?(0.1)

        // 1. Was hat sich geändert?
        var files: [GitHubTreeEntry] = []
        var written: [String] = []
        var unchanged = 0
        var skipped = 0
        let yesterday = Self.yesterday(in: input.timeZone)
        for (index, local) in days.enumerated() {
            let key = local.date
            let reliable = key >= input.scoresReliableFrom
            let source = local.fingerprint(includingScores: reliable)
            let entry = oldManifest.days[key]
            if entry?.source == source, csv.rows[key] != nil {
                unchanged += 1
                continue
            }

            var day = local
            // Alte Tage behalten die Zeitzone, in der sie entstanden sind.
            if key < yesterday, let zone = entry?.timeZone { day.timeZone = zone }

            var needsFile = true
            // Jede vorhandene Datei wird gelesen und zusammengeführt, auch wenn das
            // Manifest sie nicht kennt. So kann kein ärmerer Tag einen reicheren ersetzen.
            if let data = try await read(DayDocument.path(key)) {
                guard let remote = DayDocument.decode(data), remote.date == key else {
                    skipped += 1
                    continue
                }
                day = day.merged(over: remote, scoresReliable: reliable)
                needsFile = day.fingerprint(includingScores: true) != remote.fingerprint(includingScores: true)
            }

            let oldRow = csv.rows[key]
            if needsFile || oldRow == nil { csv.set(day) }
            manifest.days[key] = ExportManifest.Day(
                source: source, heartRateSamples: day.heartRateSamples.count,
                hrvSamples: day.hrvSamples.count, timeZone: day.timeZone
            )
            if needsFile {
                files.append(GitHubTreeEntry(path: DayDocument.path(key), content: try day.json()))
                written.append(key)
            } else {
                unchanged += 1
                if oldRow == nil { written.append(key) }
            }
            progress?(0.1 + 0.4 * Double(index + 1) / Double(days.count))
        }

        var extraSources = oldManifest.extras ?? [:]
        var extrasWritten = 0
        for extra in input.extras where extraSources[extra.path] != extra.source {
            try Self.checkCancelled()
            let local = extra.content()
            var text = local
            if let data = try await read(extra.path) {
                let remote = String(decoding: data, as: UTF8.self)
                text = ExportExtra.merge(remote: remote, local: local, replacesFrom: extra.replacesFrom)
                if text == remote {
                    extraSources[extra.path] = extra.source
                    continue
                }
            }
            files.append(GitHubTreeEntry(path: extra.path, content: text))
            extraSources[extra.path] = extra.source
            extrasWritten += 1
        }
        if !extraSources.isEmpty { manifest.extras = extraSources }

        let readme = try await readmeEntry(text: readmeText, known: oldManifest.readme, read: read)
        if let entry = readme.entry { files.append(entry) }
        guard !written.isEmpty || extrasWritten > 0 || readme.entry != nil || manifest.settings != input.settings else {
            return GitHubUploadResult(uploadedDays: 0, unchangedDays: unchanged, skippedDays: skipped, extraFiles: 0, commit: nil)
        }
        manifest.readme = readme.record
        manifest.settings = input.settings
        manifest.updatedAt = Date()
        if !written.isEmpty { files.append(GitHubTreeEntry(path: DailyCSV.path, content: csv.text())) }
        files.append(GitHubTreeEntry(path: ExportManifest.path, content: try manifest.json()))

        // 2. Hochladen, zunächst unsichtbar.
        var tree = baseTree
        let batches = Self.batches(files, maxBytes: maxBatchBytes)
        for (index, batch) in batches.enumerated() {
            try Self.checkCancelled()
            tree = try await client.createTree(repo, base: tree, entries: batch)
            progress?(0.5 + 0.4 * Double(index + 1) / Double(batches.count))
        }
        let commit = try await client.createCommit(repo, message: Self.message(written, extras: extrasWritten), tree: tree, parent: head)

        // 3. Noch einmal prüfen, ob das Repository privat ist, dann sichtbar machen.
        _ = try await checkedRepository()
        do {
            try await client.moveHead(repo, branch: branch, to: commit)
        } catch GitHubError.rejected(let code) where code == 409 || code == 422 {
            // Nur wenn sich der Branch wirklich bewegt hat, lohnt ein neuer Versuch;
            // sonst verbietet eine Branch-Regel den Commit.
            guard try await client.head(repo, branch: branch) == head else { throw GitHubError.conflict }
            throw GitHubError.rejected(code)
        }
        progress?(1)
        return GitHubUploadResult(
            uploadedDays: written.count, unchangedDays: unchanged, skippedDays: skipped, extraFiles: extrasWritten, commit: commit
        )
    }

    /// Eine fremde README bleibt stehen, die Beschreibung landet dann in `data/`.
    private func readmeEntry(
        text: String, known: ExportManifest.Readme?, read: (String) async throws -> Data?
    ) async throws -> (entry: GitHubTreeEntry?, record: ExportManifest.Readme) {
        let sum = sha256(Data(text.utf8))
        if let known, known.sha256 == sum { return (nil, known) }

        var path = "README.md"
        if let data = try await read(path) {
            let existing = String(decoding: data, as: UTF8.self)
            if existing == text { return (nil, .init(path: path, sha256: sum)) }
            // „Add a README“ auf GitHub legt nur Name und Beschreibung an.
            let isStub = existing.count < 300 && existing.hasPrefix("# \(repo.name)")
            if !existing.contains(ExportReadme.marker) && !isStub { path = "data/README.md" }
        }
        return (GitHubTreeEntry(path: path, content: text), .init(path: path, sha256: sum))
    }

    // MARK: - Helfer

    private static func checkCancelled() throws {
        if Task.isCancelled { throw GitHubError.cancelled }
    }

    private static func yesterday(in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = zone
        return formatter.string(from: Date().addingTimeInterval(-24 * 3600))
    }

    static func batches(_ files: [GitHubTreeEntry], maxBytes: Int) -> [[GitHubTreeEntry]] {
        var result: [[GitHubTreeEntry]] = []
        var size = 0
        for file in files {
            let bytes = file.content.utf8.count
            if result.isEmpty || size + bytes > maxBytes {
                result.append([])
                size = 0
            }
            result[result.count - 1].append(file)
            size += bytes
        }
        return result
    }

    static func message(_ keys: [String], extras: Int = 0) -> String {
        guard let first = keys.first, let last = keys.last else {
            return extras > 0 ? "data: update \(extras) extra file\(extras == 1 ? "" : "s")" : "data: update description and settings"
        }
        if first == last { return "data: update \(first)" }
        return "data: update \(keys.count) days (\(first) to \(last))"
    }
}
