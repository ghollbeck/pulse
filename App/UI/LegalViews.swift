import SwiftUI

/// Adressen der öffentlichen Seiten. Vor der Einreichung müssen sie erreichbar sein.
enum PulseLinks {
    static let privacy = URL(string: "https://ghollbeck.github.io/pulse/privacy.html")!
    static let support = URL(string: "https://ghollbeck.github.io/pulse/")!
    static let source = URL(string: "https://github.com/ghollbeck/pulse")!
    static let original = URL(string: "https://github.com/Luraxx/pulse")!
}

/// Version aus dem Bundle, z. B. „1.0 (14)“.
enum PulseVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }
}

// MARK: - Datenschutz

/// Die vollständige Erklärung liegt in der App, damit sie auch ohne Netz da ist.
/// Die Webseite entsteht aus denselben Dateien (Tools/build_site.py).
struct PrivacyPolicyView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LegalTextView(
            title: model.loc("Datenschutz", "Privacy policy"),
            text: LegalText.load(model.language == .de ? "privacy-de" : "privacy-en")
        )
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Link(destination: PulseLinks.privacy) { Image(systemName: "safari") }
                    .accessibilityLabel(model.loc("Im Browser öffnen", "Open in browser"))
            }
        }
    }
}

// MARK: - Lizenzen

struct LicensesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Group {
                Section {
                    Text(model.loc(
                        "Pulse baut auf dem quelloffenen Projekt „Pulse“ von Luraxx auf und wurde von Gabor Hollbeck verändert und erweitert. Es steht unter der Apache-Lizenz 2.0.",
                        "Pulse is based on the open-source project \u{201C}Pulse\u{201D} by Luraxx, changed and extended by Gabor Hollbeck. It is licensed under the Apache License 2.0."
                    ))
                    .font(.footnote)
                    Link(model.loc("Ursprüngliches Projekt", "Original project"), destination: PulseLinks.original)
                    Link(model.loc("Quelltext dieser Fassung", "Source of this version"), destination: PulseLinks.source)
                    NavigationLink("NOTICE") { LegalTextView(title: "NOTICE", text: LegalText.load("NOTICE"), monospaced: true) }
                    NavigationLink("Apache License 2.0") { LegalTextView(title: "Apache License 2.0", text: LegalText.load("LICENSE"), monospaced: true) }
                }
                Section {
                    Link("Open-Meteo.com (CC BY 4.0)", destination: URL(string: "https://open-meteo.com/en/licence")!)
                } header: {
                    Text(model.loc("Wetterdaten", "Weather data"))
                }
                Section {
                    Text(model.loc(
                        "Pulse ist ein unabhängiges, kostenloses Projekt. Es gehört nicht zu Google, Fitbit, OpenAI, GitHub, WHOOP oder Garmin und wird von ihnen weder unterstützt noch geprüft. Fitbit und Google Health sind Marken von Google LLC, ChatGPT ist eine Marke von OpenAI.",
                        "Pulse is an independent, free project. It is not affiliated with, endorsed by or reviewed by Google, Fitbit, OpenAI, GitHub, WHOOP or Garmin. Fitbit and Google Health are trademarks of Google LLC, ChatGPT is a trademark of OpenAI."
                    ))
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                } header: {
                    Text(model.loc("Marken", "Trademarks"))
                }
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(model.loc("Lizenzen", "Licences"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Methodik und Quellen

struct SourcesView: View {
    @Environment(AppModel.self) private var model

    private struct Source: Identifiable {
        let de: String
        let en: String
        let reference: String
        let url: String
        var id: String { url }
    }

    private static let sources: [Source] = [
        Source(de: "Pulse Alter und Fitnessalter: Normwerte der VO₂max", en: "Pulse Age and Fitness Age: VO₂max reference values",
               reference: "Kaminsky et al., Mayo Clin Proc 2015 (FRIEND)", url: "https://pubmed.ncbi.nlm.nih.gov/26455884/"),
        Source(de: "VO₂max und Sterblichkeit", en: "VO₂max and mortality",
               reference: "Mandsager et al., JAMA Netw Open 2018", url: "https://jamanetwork.com/journals/jamanetworkopen/fullarticle/2707428"),
        Source(de: "VO₂max aus Maximal- und Ruhepuls", en: "VO₂max from maximum and resting heart rate",
               reference: "Uth et al., Eur J Appl Physiol 2004", url: "https://pubmed.ncbi.nlm.nih.gov/14624296/"),
        Source(de: "Ruhepuls und Sterblichkeit", en: "Resting heart rate and mortality",
               reference: "Zhang et al., CMAJ 2016", url: "https://pubmed.ncbi.nlm.nih.gov/26598376/"),
        Source(de: "Maximalpuls nach Alter", en: "Maximum heart rate by age",
               reference: "Tanaka et al., J Am Coll Cardiol 2001", url: "https://pubmed.ncbi.nlm.nih.gov/11153730/"),
        Source(de: "Pulszonen aus der Herzfrequenzreserve", en: "Zones from heart rate reserve",
               reference: "Karvonen et al., Ann Med Exp Biol Fenn 1957", url: "https://pubmed.ncbi.nlm.nih.gov/13470504/"),
        Source(de: "150 Minuten Bewegung pro Woche", en: "150 minutes of activity per week",
               reference: "WHO guidelines on physical activity, 2020", url: "https://www.who.int/publications/i/item/9789240015128"),
    ]

    var body: some View {
        List {
            Group {
                Section {
                    Text(MedicalNote.text(model.language)).font(.footnote)
                }
                Section {
                    ForEach(Self.sources) { source in
                        Link(destination: URL(string: source.url)!) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(model.loc(source.de, source.en)).foregroundStyle(Theme.textPrimary)
                                Text(source.reference).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                } header: {
                    Text(model.loc("Quellen", "Sources"))
                } footer: {
                    Text(model.loc(
                        "Recovery, Strain, Stress, Energiereserve, Trainingsbereitschaft und Sleep Score sind eigene Formeln von Pulse auf Basis deiner Werte. Sie sind nicht klinisch geprüft.",
                        "Recovery, strain, stress, Energy Reserve, Training Readiness and Sleep Score are Pulse\u{2019}s own formulas based on your values. They have not been clinically validated."
                    ))
                }
            }
            .themedRows()
        }
        .themedList()
        .navigationTitle(model.loc("Methodik und Quellen", "Methods and sources"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum MedicalNote {
    static func text(_ language: PulseLanguage) -> String {
        language == .de
            ? "Pulse ist kein Medizinprodukt. Die Werte sind Schätzungen zur Orientierung und ersetzen keine ärztliche Diagnose oder Behandlung. Frag eine Ärztin oder einen Arzt, bevor du medizinische Entscheidungen triffst, und bei Beschwerden immer."
            : "Pulse is not a medical device. Its values are estimates for orientation and do not replace a diagnosis or treatment. Ask a doctor before making medical decisions, and always when you have symptoms."
    }
}

// MARK: - Textdateien

enum LegalText {
    static func load(_ name: String) -> String {
        let url = Bundle.main.url(forResource: name, withExtension: name.hasPrefix("privacy") ? "txt" : nil)
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}

/// Zeigt eine Textdatei: „# “ und „## “ sind Überschriften, „- “ Aufzählungen.
struct LegalTextView: View {
    let title: String
    let text: String
    var monospaced = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: monospaced ? 0 : 10) {
                if monospaced {
                    Text(text).font(.caption2.monospaced())
                } else {
                    ForEach(Array(text.split(separator: "\n").enumerated()), id: \.offset) { _, line in row(String(line)) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            .padding(16)
        }
        .background(Theme.bg)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func row(_ line: String) -> some View {
        if line.hasPrefix("## ") {
            Text(line.dropFirst(3)).font(.headline).padding(.top, 8).accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("# ") {
            Text(line.dropFirst(2)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                Text(markdown(String(line.dropFirst(2))))
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
        } else {
            Text(markdown(line)).font(.subheadline)
        }
    }

    private func markdown(_ line: String) -> AttributedString {
        (try? AttributedString(markdown: line)) ?? AttributedString(line)
    }
}
