import SwiftUI

/// Abschnitt für die Einstellungen; die Details liegen eine Ebene tiefer.
struct CoachSettingsSection: View {
    @Environment(AppModel.self) private var model
    private let coach = Coach.shared

    var body: some View {
        Section {
            NavigationLink {
                CoachSettingsView()
            } label: {
                LabeledContent(model.loc("Konto, Modell, Stimme", "Account, model, voice"), value: status)
            }
        } header: {
            Text("Coach")
        } footer: {
            Text(model.loc("Der Coach schickt Gesundheitsdaten an OpenAI, bei Gesprächen mit Gemini an Google. Aber nur, wenn du zugestimmt hast und ihn etwas fragst.", "The coach sends health data to OpenAI, or to Google when you talk using Gemini, but only after you agreed and when you ask it something."))
        }
        .task { await coach.load() }
    }

    private var status: String {
        guard coach.isReady else { return model.loc("Aus", "Off") }
        return coach.provider == .chatGPT ? "ChatGPT" : model.loc("API-Schlüssel", "API key")
    }
}

struct CoachSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showKey = false
    @State private var addingVoiceKey: VoiceProvider?
    @State private var confirmDelete = false
    @State private var signingOut = false
    @State private var modelError: CoachError?
    private let coach = Coach.shared

    var body: some View {
        Form {
            Group {
                planSection
                if coach.isReady { modelSection }
                VoiceSettingsSection(adding: $addingVoiceKey)
                weatherSection
                consentSection
                keySection
                chatsSection
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle("Coach")
        .navigationBarTitleDisplayMode(.inline)
        .task { await coach.load() }
        .sheet(isPresented: $showKey) { CoachAPIKeySheet() }
        .sheet(item: $addingVoiceKey) { VoiceKeySheet(provider: $0) }
        .planWelcome(model)
    }

    // MARK: - ChatGPT

    private var planSection: some View {
        Section {
            ForEach(coach.accounts) { account in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.label).foregroundStyle(Theme.textPrimary)
                        Text(accountStatus(account)).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    if account.isActive, account.planEnabled, coach.provider == .chatGPT {
                        Image(systemName: "checkmark").foregroundStyle(Theme.green)
                            .accessibilityLabel(model.loc("Aktiv", "Active"))
                    } else {
                        Button(account.planEnabled ? model.loc("Verwenden", "Use") : account.isSignedIn ? model.loc("Erlauben", "Allow") : model.loc("Anmelden", "Sign in")) {
                            Task {
                                if account.planEnabled {
                                    await coach.activate(account.id)
                                } else {
                                    await coach.signIn(accountID: account.id, forceConsent: account.isSignedIn, language: model.language)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(coach.isSigningIn)
                    }
                }
                if account.isSignedIn {
                    Button(model.loc("Abmelden", "Sign out"), role: .destructive) {
                        signingOut = true
                        Task {
                            await coach.signOut(account.id)
                            signingOut = false
                        }
                    }
                    .disabled(signingOut)
                    .accessibilityLabel(model.loc("Abmelden: \(account.label)", "Sign out: \(account.label)"))
                }
            }
            if coach.accounts.isEmpty {
                ContinueWithChatGPTButton(fullWidth: true)
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            } else {
                Button(model.loc("Anderes ChatGPT-Konto hinzufügen", "Add another ChatGPT account")) {
                    Task { await coach.signIn(language: model.language) }
                }
                .disabled(coach.isSigningIn)
            }
            Link(model.loc("Nutzung verwalten", "Manage usage"), destination: Coach.usageURL)
        } header: {
            Text(model.loc("Deinen ChatGPT-Tarif nutzen", "Use your ChatGPT plan"))
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if let error = coach.signInError { Text(error.message(model.language)).foregroundStyle(Theme.red) }
                if coach.revocationUnconfirmed {
                    Text(model.loc("Du bist hier abgemeldet, aber OpenAI hat das nicht bestätigt. Trenne Pulse zur Sicherheit in den ChatGPT-Einstellungen.", "You are signed out here, but OpenAI did not confirm it. To be safe, disconnect Pulse in ChatGPT settings."))
                        .foregroundStyle(Theme.orange)
                }
                Text(model.loc("Fragen an den Coach laufen über das Kontingent deines ChatGPT-Tarifs. Pulse berechnet nichts und sieht deine ChatGPT-Unterhaltungen nicht.", "Questions to the coach use your ChatGPT plan. Pulse charges nothing and cannot see your ChatGPT conversations."))
            }
        }
    }

    private func accountStatus(_ account: Coach.Account) -> String {
        if account.planEnabled { return model.loc("Angemeldet", "Signed in") }
        return account.isSignedIn ? model.loc("Angemeldet, Tarif nicht erlaubt", "Signed in, plan not allowed") : model.loc("Abgemeldet", "Signed out")
    }

    // MARK: - Modell

    private var modelSection: some View {
        Section(model.loc("Modell", "Model")) {
            if coach.models.isEmpty {
                Button(model.loc("Modelle laden", "Load models")) {
                    Task {
                        do { try await coach.loadModels(); modelError = nil } catch { modelError = .from(error) }
                    }
                }
                if let modelError { Text(modelError.message(model.language)).font(.footnote).foregroundStyle(Theme.red) }
            } else {
                Picker(model.loc("Modell", "Model"), selection: Binding(
                    get: { coach.modelSlug ?? "" }, set: { coach.select(model: $0) }
                )) {
                    ForEach(coach.models) { Text($0.name).tag($0.slug) }
                }
            }
        }
    }

    // MARK: - Wetter

    private var weatherSection: some View {
        @Bindable var coach = coach
        return Section {
            Toggle(model.loc("Wetter an meinem Standort", "Weather at my location"), isOn: $coach.usesLocationForWeather).tint(Theme.teal)
        } footer: {
            Text(model.loc("Der Standort geht auf etwa 10 km gerundet an Open-Meteo.com, nie an die KI. Ausgeschaltet nennst du einfach einen Ort.", "Your location goes to Open-Meteo.com rounded to about 10 km, never to the AI. When off, just name a place."))
        }
    }

    // MARK: - Zustimmung

    private var consentSection: some View {
        Section {
            LabeledContent(model.loc("Daten an OpenAI senden", "Send data to OpenAI"),
                           value: coach.consentGiven ? model.loc("Zugestimmt", "Agreed")
                               : coach.demoConsentGiven ? model.loc("Nur Demo-Daten", "Demo data only") : model.loc("Nicht zugestimmt", "Not agreed"))
            if coach.consentGiven || coach.demoConsentGiven {
                Button(model.loc("Zustimmung widerrufen", "Withdraw consent"), role: .destructive) { coach.revokeConsent() }
            }
        } header: {
            Text(model.loc("Zustimmung", "Consent"))
        } footer: {
            Text(model.loc("Ohne Zustimmung sendet der Coach nichts. Was gesendet wird, steht im Chat, bevor du zustimmst.", "Without consent the coach sends nothing. The chat shows what is sent before you agree."))
        }
    }

    // MARK: - API-Schlüssel

    private var keySection: some View {
        Section {
            if coach.hasAPIKey {
                if coach.provider == .apiKey {
                    LabeledContent("Status", value: model.loc("In Benutzung", "In use"))
                } else {
                    Button(model.loc("API-Schlüssel verwenden", "Use API key")) {
                        coach.use(.apiKey)
                        Task { await coach.load() }
                    }
                }
                Button(model.loc("API-Schlüssel löschen", "Delete API key"), role: .destructive) {
                    Task { await coach.deleteAPIKey() }
                }
            } else {
                Button(model.loc("API-Schlüssel hinterlegen", "Add an API key")) { showKey = true }
            }
        } header: {
            Text(model.loc("Ersatz: API-Schlüssel", "Fallback: API key"))
        } footer: {
            Text(model.loc("Nur nötig, wenn dein ChatGPT-Tarif nicht nutzbar ist. Wird getrennt über dein OpenAI-API-Konto abgerechnet. Pulse wechselt nie von selbst.", "Only needed if your ChatGPT plan cannot be used. Billed separately to your OpenAI API account. Pulse never switches on its own."))
        }
    }

    // MARK: - Chats

    private var chatsSection: some View {
        Section {
            Button(model.loc("Alle Chats löschen", "Delete all chats"), role: .destructive) { confirmDelete = true }
                .disabled(coach.conversations.isEmpty)
                .confirmationDialog(model.loc("Alle Chats mit dem Coach löschen?", "Delete all chats with the coach?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button(model.loc("Löschen", "Delete"), role: .destructive) { coach.deleteAllChats() }
                    Button(model.loc("Abbrechen", "Cancel"), role: .cancel) {}
                }
        } footer: {
            Text(model.loc("Chats liegen nur auf diesem iPhone.", "Chats are stored only on this iPhone."))
        }
    }
}
