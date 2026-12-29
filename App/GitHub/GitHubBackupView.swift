import SwiftUI

/// Zeile in den Einstellungen, die zum GitHub-Backup führt.
struct GitHubBackupSection: View {
    @Environment(AppModel.self) private var model
    @Bindable private var backup = GitHubBackup.shared

    var body: some View {
        Section {
            NavigationLink {
                GitHubBackupView()
            } label: {
                LabeledContent(model.loc("GitHub-Backup", "GitHub backup")) {
                    HStack(spacing: 6) {
                        if backup.isUploading {
                            ProgressView()
                        } else if backup.isConnected {
                            Circle()
                                .fill(backup.error == nil ? Theme.green : Theme.yellow)
                                .frame(width: 8, height: 8)
                        }
                        Text(status)
                    }
                }
            }
        } footer: {
            Text(model.loc("Lädt deine Daten auf Wunsch in ein eigenes, privates GitHub-Repository.", "Uploads your data to your own private GitHub repository if you want."))
        }
    }

    private var status: String {
        if backup.isUploading { return model.loc("Lädt hoch", "Uploading") }
        if !backup.isConnected { return model.loc("Aus", "Off") }
        if backup.error != nil { return model.loc("Prüfen", "Check") }
        return backup.lastUploadAt.map(Fmt.relative) ?? model.loc("Verbunden", "Connected")
    }
}

struct GitHubBackupView: View {
    @Environment(AppModel.self) private var model
    @Bindable private var backup = GitHubBackup.shared

    var body: some View {
        Form {
            Group {
                if model.demoMode {
                    Section {
                        Label(GitHubError.demoData.message(model.language), systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Theme.yellow)
                    }
                }
                if backup.isConnected {
                    GitHubConnectedSections()
                } else {
                    GitHubSetupSections()
                }
                contentSection
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(model.loc("GitHub-Backup", "GitHub backup"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var contentSection: some View {
        Section {
            row("checkmark", Theme.green, model.loc("Tageswerte, Schlaf mit Phasen, Workouts, Puls je Minute, HRV der Nacht und die berechneten Scores", "Daily values, sleep with stages, workouts, heart rate per minute, overnight HRV and the computed scores"))
            row("checkmark", Theme.green, model.loc("Stress und Body Battery alle 5 Minuten, Schritte im Tagesverlauf", "Stress and Body Battery every 5 minutes, steps through the day"))
            row("checkmark", Theme.green, model.loc("Alter, Geschlecht, Größe, Gewicht, Maximalpuls und Schlafbedarf, weil die Scores davon abhängen", "Age, sex, height, weight, max heart rate and sleep need, because the scores depend on them"))
            Toggle(model.loc("Aufgezeichnete Wege", "Recorded routes"), isOn: $backup.includesRoutes)
            Toggle(model.loc("Journal", "Journal"), isOn: $backup.includesJournal)
            Toggle(model.loc("Kalendertermine", "Calendar events"), isOn: $backup.includesCalendar)
        } header: {
            Text(model.loc("Was hochgeladen wird", "What is uploaded"))
        } footer: {
            Text(model.loc("Pulse hebt den Puls je Minute nur 28 Tage auf. Auf GitHub bleibt er dauerhaft: Ein vollständiger Tag wird nie durch einen gekürzten ersetzt.\n\nWege zeigen, wo du wohnst und arbeitest. Ausschalten stoppt neue Uploads; was schon auf GitHub liegt, bleibt dort.", "Pulse keeps heart rate per minute for 28 days only. On GitHub it stays for good: a complete day is never replaced by a trimmed one.\n\nRoutes show where you live and work. Switching something off stops new uploads; what is already on GitHub stays there."))
        }
    }

    private func row(_ symbol: String, _ color: Color, _ text: String) -> some View {
        Label {
            Text(text).font(.footnote)
        } icon: {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color)
        }
    }
}

// MARK: - Verbunden

private struct GitHubConnectedSections: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDisconnect = false
    @Bindable private var backup = GitHubBackup.shared

    var body: some View {
        Section {
            if let repository = backup.repository, let url = URL(string: "https://github.com/\(repository)") {
                Link(destination: url) {
                    HStack {
                        Label(repository, systemImage: "lock.fill")
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .accessibilityHint(model.loc("Öffnet das Repository auf GitHub", "Opens the repository on GitHub"))
            }
            Toggle(model.loc("Nach jedem Sync hochladen", "Upload after every sync"), isOn: $backup.automatic)
            if let expiry = backup.tokenExpiry {
                LabeledContent(model.loc("Token läuft ab", "Token expires")) {
                    Text(Fmt.relative(expiry))
                        .foregroundStyle(expiry.timeIntervalSinceNow < 14 * 86400 ? Theme.yellow : Theme.textSecondary)
                }
            }
        } header: {
            Text(model.loc("Privates Repository", "Private repository"))
        } footer: {
            Text(model.loc("Vor jedem Upload prüft Pulse, ob das Repository noch privat ist. Wenn nicht, wird nichts hochgeladen.", "Before every upload Pulse checks that the repository is still private. If not, nothing is uploaded."))
        }

        Section {
            Button {
                backup.uploadNow(model)
            } label: {
                HStack {
                    Text(backup.isUploading ? model.loc("Lädt hoch…", "Uploading…") : model.loc("Jetzt hochladen", "Upload now"))
                    Spacer()
                    if let progress = backup.progress {
                        Text("\(Int(progress * 100)) %")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .disabled(backup.isUploading || model.demoMode || !model.hasData)
            if let progress = backup.progress {
                ProgressView(value: progress)
                    .tint(Theme.teal)
                    .accessibilityLabel(model.loc("Upload-Fortschritt", "Upload progress"))
            }
            if let last = backup.lastUploadAt {
                LabeledContent(model.loc("Letzter Upload", "Last upload"), value: Fmt.relative(last))
            }
            if let error = backup.error {
                Text(error.message(model.language))
                    .font(.footnote)
                    .foregroundStyle(Theme.red)
            }
        } footer: {
            if let result = backup.lastResult, backup.error == nil, !backup.isUploading {
                Text(summary(result))
            }
        }

        Section {
            Button(model.loc("Verbindung trennen", "Disconnect"), role: .destructive) {
                confirmDisconnect = true
            }
            .confirmationDialog(
                model.loc("Token von diesem iPhone entfernen? Die Daten auf GitHub bleiben dort.", "Remove the token from this iPhone? The data on GitHub stays there."),
                isPresented: $confirmDisconnect,
                titleVisibility: .visible
            ) {
                Button(model.loc("Trennen", "Disconnect"), role: .destructive) {
                    backup.disconnect()
                }
                Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
            }
        }
    }

    private func summary(_ result: GitHubUploadResult) -> String {
        var text: String
        switch result.uploadedDays {
        case 0 where result.extraFiles > 0: text = model.loc("Weitere Dateien aktualisiert.", "Other files updated.")
        case 0: text = model.loc("Alles war schon aktuell.", "Everything was already up to date.")
        case 1: text = model.loc("1 Tag aktualisiert.", "1 day updated.")
        default: text = model.loc("\(result.uploadedDays) Tage aktualisiert.", "\(result.uploadedDays) days updated.")
        }
        if result.skippedDays > 0 {
            text += " " + model.loc("\(result.skippedDays) Datei(en) auf GitHub sind unlesbar und blieben unberührt.", "\(result.skippedDays) file(s) on GitHub are unreadable and were left alone.")
        }
        return text
    }
}

// MARK: - Einrichten

private struct GitHubSetupSections: View {
    @Environment(AppModel.self) private var model
    @State private var name = GitHubBackup.defaultRepositoryName
    @State private var token = ""
    @State private var choices: [String]?
    @State private var working = false
    @State private var error: GitHubError?
    @Bindable private var backup = GitHubBackup.shared

    var body: some View {
        Section {
            TextField(GitHubBackup.defaultRepositoryName, text: $name)
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel(model.loc("Name des Repositorys", "Repository name"))
            if let newRepositoryURL {
                externalLink(model.loc("Privates Repository anlegen", "Create private repository"), newRepositoryURL)
            }
        } header: {
            Text(model.loc("1. Repository", "1. Repository"))
        } footer: {
            Text(model.loc("Der Link füllt auf GitHub Name und „Private“ schon aus. Dort nur noch „Create repository“ antippen. Hast du schon eins, trage den Namen ein.", "The link fills in the name and Private on GitHub. Just tap Create repository there. If you already have one, enter its name."))
        }

        Section {
            externalLink(model.loc("Token erstellen", "Create token"), Self.newTokenURL)
            SecureField("github_pat_…", text: $token)
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel(model.loc("GitHub-Token", "GitHub token"))
        } header: {
            Text(model.loc("2. Token", "2. Token"))
        } footer: {
            Text(model.loc("Auf der GitHub-Seite unter Repository access „Only select repositories“ wählen und dein Repository aussuchen. Unter Permissions muss „Contents: Read and write“ stehen, der Link füllt das aus. Klassische Tokens mit dem Recht „repo“ gehen auch, gelten aber für alle deine Repositorys.\n\nDas Token bleibt im Schlüsselbund dieses iPhones.", "On the GitHub page, choose Only select repositories under Repository access and pick your repository. Permissions must show Contents: Read and write, which the link fills in. Classic tokens with the repo scope work too, but cover all your repositories.\n\nThe token stays in this iPhone's Keychain."))
        }

        Section {
            Button {
                run { try await backup.connect(token: token, repository: name) }
            } label: {
                HStack {
                    Text(working ? model.loc("Prüfe…", "Checking…") : model.loc("Verbinden", "Connect"))
                    Spacer()
                    if working { ProgressView() }
                }
            }
            .disabled(working || token.isEmpty || name.isEmpty)
            Button(model.loc("Aus meinen Repositorys wählen", "Choose from my repositories")) {
                run { choices = try await backup.usableRepositories(token: token) }
            }
            .disabled(working || token.isEmpty)
            if let error {
                Text(error.message(model.language))
                    .font(.footnote)
                    .foregroundStyle(Theme.red)
                if error == .repositoryNotFound {
                    Button(model.loc("Mit diesem Token anlegen", "Create it with this token")) {
                        run { try await backup.createRepository(token: token, name: name) }
                    }
                    .disabled(working)
                }
            }
        } footer: {
            Text(model.loc("Danach lädt Pulse nach jedem Sync automatisch hoch. Das kannst du jederzeit ausschalten.", "From then on Pulse uploads automatically after every sync. You can turn that off at any time."))
        }

        if let choices {
            Section(model.loc("Private Repositorys", "Private repositories")) {
                if choices.isEmpty {
                    Text(model.loc("Das Token hat auf kein privates Repository Zugriff.", "The token has no access to any private repository."))
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(choices, id: \.self) { choice in
                    Button {
                        name = choice
                        self.choices = nil
                    } label: {
                        Label(choice, systemImage: "lock.fill")
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
            }
        }
    }

    private func externalLink(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote)
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        error = nil
        Task {
            do {
                try await action()
            } catch let failure as GitHubError {
                error = failure
            } catch {
                self.error = .badResponse
            }
            working = false
        }
    }

    /// Legt das Repository im eigenen Konto an, privat vorausgewählt.
    private var newRepositoryURL: URL? {
        guard let repo = try? GitHubRepoName(parsing: name, defaultOwner: "me") else { return nil }
        return URL(string: "https://github.com/new?name=\(repo.name)&visibility=private&description=Pulse+health+data")
    }

    private static let newTokenURL = URL(string: "https://github.com/settings/personal-access-tokens/new?name=Pulse+backup&description=Health+data+backup+from+the+Pulse+app&expires_in=366&contents=write")!
}
