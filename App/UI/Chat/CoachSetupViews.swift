import SwiftUI

struct ChatGPTLogo: View {
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat = 20) { _size = ScaledMetric(wrappedValue: size) }

    var body: some View {
        Image("ChatGPTLogo").resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Anmeldeknopf nach den Vorgaben von OpenAI: ChatGPT-Logo und fester Text,
/// schwarz auf hellem und weiß auf dunklem Grund.
struct ContinueWithChatGPTButton: View {
    @Environment(AppModel.self) private var model
    var accountID: String?
    var forceConsent = false
    var fullWidth = false
    private let coach = Coach.shared

    var body: some View {
        Button {
            Task { await coach.signIn(accountID: accountID, forceConsent: forceConsent, language: model.language) }
        } label: {
            HStack(spacing: 10) {
                if coach.isSigningIn {
                    ProgressView().tint(Color(light: 0xFFFFFF, dark: 0x000000))
                } else {
                    ChatGPTLogo()
                }
                Text(model.loc("Weiter mit ChatGPT", "Continue with ChatGPT")).font(.body.weight(.medium))
            }
            .foregroundStyle(Color(light: 0xFFFFFF, dark: 0x000000))
            .padding(.horizontal, 20)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 50)
            .background(Capsule().fill(Color(light: 0x000000, dark: 0xFFFFFF)))
        }
        .buttonStyle(.plain)
        .disabled(coach.isSigningIn)
    }
}

// MARK: - Einwilligung

/// Einmalig vor der ersten Nachricht: was wann an OpenAI geht.
struct CoachConsentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var trainingIsOff = false

    /// Daten aus Google Health dürfen keine KI-Modelle trainieren. Pulse kann die
    /// Einstellung bei OpenAI nicht abfragen, also bestätigt sie der Nutzer.
    private var needsTrainingOff: Bool { !model.demoMode }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(model.loc("Der Coach nutzt OpenAI", "The coach uses OpenAI"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(model.demoMode
                    ? model.loc("Du bist im Demo-Modus: an OpenAI gehen erzeugte Beispieldaten, das Alter, Geschlecht, die Größe und das Gewicht aus deinem Profil und deine Nachrichten. Bevor echte Daten gesendet werden, fragt Pulse noch einmal.", "You are in demo mode: generated sample data, the age, sex, height and weight in your profile and your messages go to OpenAI. Pulse asks again before any real data is sent.")
                    : model.loc("Deine Gesundheitsdaten bleiben sonst auf deinem iPhone. Für Antworten müssen Gesundheitsdaten zu OpenAI, und das passiert nur mit deiner Zustimmung.", "Your health data otherwise stays on your iPhone. To answer you, some of it has to go to OpenAI, and that only happens with your consent."))
                    .foregroundStyle(Theme.textSecondary)

                point("arrow.up.circle", model.loc("Was gesendet wird", "What is sent"), model.loc(
                    "Deine Nachrichten und der bisherige Chat, dazu die Ortszeit. Alter, Geschlecht, Größe, Gewicht. Recovery, Belastung, Schlaf, Puls, HRV, Atmung, SpO₂, Hauttemperatur, VO₂max, Schritte, Workouts, dein Trainings- und dein Ernährungstagebuch. Journal-Einträge, auch Alkohol, Nikotin, Essen, Krankheit und Sex. Ist dein Kalender verbunden, auch Titel und Zeiten deiner Termine; das lässt sich in den Einstellungen beim Kalender abschalten.",
                    "Your messages and the chat so far, plus your local time. Age, sex, height, weight. Recovery, strain, sleep, heart rate, HRV, breathing, SpO₂, skin temperature, VO₂max, steps, workouts, your training log and your food log. Journal entries, including alcohol, nicotine, eating, illness and sex. If your calendar is connected, the titles and times of your events too; you can turn that off under Settings, Calendar."))
                point("clock", model.loc("Wann", "When"), model.loc(
                    "Nur wenn du eine Nachricht sendest oder neu beantworten lässt. Dann gehen eine Übersicht der letzten vier Wochen mit und die Daten, die der Coach dafür nachschlägt, auch ältere. Du siehst jeden Schritt.",
                    "Only when you send a message or ask for a new answer. It includes an overview of the last four weeks and whatever the coach looks up for it, which can be older. You see every step."))
                point("hand.raised", model.loc("Was nie gesendet wird", "What is never sent"), model.loc(
                    "Deine Wege, dein genauer Standort, dein Name und deine Google-Anmeldung.",
                    "Your routes, your exact location, your name and your Google sign-in."))
                point("cloud.sun", model.loc("Wetter", "Weather"), model.loc(
                    "Fragst du nach dem Wetter, geht dein auf etwa 10 km gerundeter Standort an Open-Meteo. OpenAI bekommt nur die Vorhersage, nicht den Ort. Abschaltbar unter „Einstellungen → Coach“.",
                    "When you ask about the weather, your location rounded to about 10 km goes to Open-Meteo. OpenAI only gets the forecast, not the place. You can turn this off under Settings → Coach."))
                point("building.2", model.loc("Bei OpenAI", "At OpenAI"), model.loc(
                    "Die Daten laufen über dein eigenes OpenAI-Konto, es gelten dessen Bedingungen. Pulse bittet darum, Antworten nicht zu speichern. OpenAI kann Daten trotzdem zeitweise aufbewahren, zum Beispiel zur Missbrauchskontrolle.",
                    "The data goes through your own OpenAI account under its terms. Pulse asks OpenAI not to store responses. OpenAI may still keep data for a while, for example to check for abuse."))
                if needsTrainingOff {
                    point("brain", model.loc("Kein KI-Training", "No AI training"), model.loc(
                        "Deine Gesundheitsdaten sollen keine KI-Modelle trainieren. Schalte dafür in ChatGPT unter „Einstellungen → Datenkontrollen“ die Option „Das Modell für alle verbessern“ aus. Bei einem API-Schlüssel darf das Teilen von Daten mit OpenAI nicht eingeschaltet sein. Pulse kann das nicht selbst prüfen.",
                        "Your health data should not train AI models. In ChatGPT, go to Settings → Data controls and turn off \u{201C}Improve the model for everyone\u{201D}. With an API key, sharing data with OpenAI must not be turned on. Pulse cannot check this itself."))
                }
                point("arrow.uturn.backward", model.loc("Widerrufen", "Taking it back"), model.loc(
                    "Jederzeit unter „Einstellungen → Coach“. Chats liegen nur auf diesem iPhone und lassen sich dort löschen.",
                    "Any time under Settings → Coach. Chats are stored only on this iPhone and can be deleted there."))

                Link(model.loc("Datenschutz bei OpenAI", "OpenAI privacy policy"), destination: URL(string: "https://openai.com/policies/privacy-policy/")!)
                    .font(.footnote)
                Text(model.loc("Der Coach ist eine KI und kein Arzt. Antworten können falsch sein.", "The coach is an AI, not a doctor. Answers can be wrong."))
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                if needsTrainingOff {
                    Toggle(model.loc("Training ist in jedem OpenAI-Konto aus, das ich hier nutze", "Training is off in every OpenAI account I use here"), isOn: $trainingIsOff)
                        .font(.subheadline)
                        .tint(Theme.teal)
                        .padding(.bottom, 8)
                }
                Button {
                    Coach.shared.giveConsent(demo: model.demoMode)
                } label: {
                    Text(model.loc("Zustimmen", "Agree")).frame(maxWidth: .infinity)
                }
                .buttonStyle(CoachPrimaryButton())
                .disabled(needsTrainingOff && !trainingIsOff)
                Button(model.loc("Nicht jetzt", "Not now")) { dismiss() }
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .background(Theme.bg)
        }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Verbinden

struct CoachConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var showKey = false
    @State private var showVoice = false
    private let coach = Coach.shared

    /// Angemeldet, aber die Nutzung des Tarifs fehlt.
    private var needsPlan: Bool { coach.activeAccount.map { $0.isSignedIn && !$0.planEnabled } ?? false }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 40))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 48)
                    .accessibilityHidden(true)
                Text(needsPlan ? model.loc("ChatGPT-Tarif erlauben", "Allow your ChatGPT plan") : model.loc("Dein Coach", "Your coach"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(needsPlan
                    ? CoachError.planNotEnabled.message(model.language)
                    : model.loc("Frag alles zu Schlaf, Erholung und Training. Der Coach nutzt das Kontingent deines ChatGPT-Tarifs, Pulse selbst kostet nichts.", "Ask anything about sleep, recovery and training. The coach uses your ChatGPT plan; Pulse itself charges nothing."))
                    .foregroundStyle(Theme.textSecondary)
                ContinueWithChatGPTButton(
                    accountID: coach.activeAccount?.id ?? (coach.accounts.count == 1 ? coach.accounts[0].id : nil),
                    forceConsent: needsPlan, fullWidth: true
                )
                .padding(.top, 8)
                if let error = coach.signInError, error != .planNotEnabled {
                    Text(error.message(model.language)).font(.footnote).foregroundStyle(Theme.red)
                }
                if !coach.accounts.isEmpty {
                    Button(model.loc("Anderes ChatGPT-Konto", "Use a different ChatGPT account")) {
                        Task { await coach.signIn(language: model.language) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(minHeight: 44)
                    .disabled(coach.isSigningIn)
                }
                Button(model.loc("Stattdessen API-Schlüssel verwenden", "Use an API key instead")) { showKey = true }
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: 44)
                Button(model.loc("Nur sprechen, mit eigenem Schlüssel", "Just talk, with your own key")) { showVoice = true }
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: 44)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 24)
        }
        .sheet(isPresented: $showKey) { CoachAPIKeySheet() }
        .fullScreenCover(isPresented: $showVoice) { VoiceView() }
    }
}

struct CoachAPIKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: CoachError?
    @State private var checking = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("sk-…", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let error { Text(error.message(model.language)).foregroundStyle(Theme.red) }
                        Text(model.loc("Für den Fall, dass die Anmeldung mit ChatGPT nicht geht. Jede Frage wird über dein OpenAI-API-Konto abgerechnet, unabhängig vom ChatGPT-Tarif. Der Schlüssel liegt nur im Schlüsselbund dieses iPhones.", "For when signing in with ChatGPT does not work. Every question is billed to your OpenAI API account, separate from any ChatGPT plan. The key is stored only in this iPhone's keychain."))
                    }
                }
                .themedRows()
            }
            .themedList()
            .navigationTitle(model.loc("API-Schlüssel", "API key"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.loc("Abbrechen", "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if checking {
                        ProgressView()
                    } else {
                        Button(model.loc("Prüfen & sichern", "Check & save"), action: save)
                            .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        checking = true
        error = nil
        Task {
            do {
                try await Coach.shared.save(apiKey: key)
                dismiss()
            } catch {
                self.error = .from(error)
            }
            checking = false
        }
    }
}

extension View {
    /// Einmaliger Hinweis nach der ersten Anmeldung, wie von OpenAI verlangt.
    func planWelcome(_ model: AppModel, active: Bool = true) -> some View {
        alert(
            model.loc("Du nutzt deinen ChatGPT-Tarif", "You're using your ChatGPT plan"),
            isPresented: Binding(get: { active && Coach.shared.showPlanWelcome }, set: { if !$0 { Coach.shared.showPlanWelcome = false } })
        ) {
            Button(model.loc("Verstanden", "Got it")) {}
        } message: {
            Text(model.loc("Fragen an den Coach zählen zum Kontingent deines ChatGPT-Tarifs. Du verwaltest das in den ChatGPT-Einstellungen unter Nutzung.", "Questions to the coach count towards your ChatGPT plan. You can manage this in ChatGPT settings under Usage."))
        }
    }
}
