#!/usr/bin/env python3
"""Store texts for App Store Connect. Prints JSON and checks Apple's length limits."""
import json

LISTING = {
    "copyright": "2026 Gabor Hollbeck, based on Pulse by Luraxx",
    "category": "HEALTH_AND_FITNESS",
    "en-US": {
        "name": "Pulse Gabor",
        "subtitle": "Recovery, strain and sleep",
        "privacyPolicyUrl": "https://pulse.gaborhollbeck.com/privacy",
        "supportUrl": "https://pulse.gaborhollbeck.com/support",
        "keywords": "hrv,readiness,heart rate,stress,training,workout,tracker,vo2max,journal,map,nutrition,body,energy",
        "promotionalText": "See how recovered you are, how hard your day was and how much sleep you need. Calculated on your iPhone.",
        "description": """Pulse turns the health data from your watch into a clear picture of your day: how recovered you are, how much you put your body through, and how much sleep you need tonight.

It reads your data from Google Health (Fitbit), with your permission and read-only, and calculates everything on your iPhone. No ads, no tracking, no subscription. Pulse is free.

TODAY
• Recovery from heart rate variability, resting heart rate, sleep and breathing, compared with your own baseline
• Strain from your heart rate zones, with a target that fits your recovery
• Sleep need, sleep debt, sleep stages and naps

VITALS AND TRENDS
• Stress, Energy Reserve, Training Readiness, HRV Status and VO2 max, each with an explanation
• Charts for the last 12 hours or the whole week; pinch to see months
• Pulse Age, an estimate from your fitness, sleep and heart rate

YOUR DAY ON A MAP
• Optional route recording, coloured by heart rate, pace or effort
• Calendar events in your charts, so you see when your heart rate rose

TRAINING, FOOD AND JOURNAL
• Progress curves for every sport and exercise
• Calories, protein and sugar against your goals
• A quick journal that shows what goes along with good and bad recovery

COACH (OPTIONAL)
• Ask questions about your data and get charts and plans
• Uses your own ChatGPT plan or API key, and only sends data after you agree

Want a look first? Start with demo data, without any account.

You need a Fitbit or another device that syncs to Google Health for your own data. Route recording uses location in the background and can noticeably shorten battery life.

Pulse is not a medical device. Its values are estimates and do not replace medical advice. Pulse is an independent project and is not affiliated with Google, Fitbit or OpenAI.""",
    },
    "de-DE": {
        "name": "Pulse Gabor",
        "subtitle": "Erholung, Belastung, Schlaf",
        "privacyPolicyUrl": "https://pulse.gaborhollbeck.com/datenschutz",
        "supportUrl": "https://pulse.gaborhollbeck.com/support",
        "keywords": "hrv,puls,herzfrequenz,stress,training,recovery,vo2max,tagebuch,karte,ernährung,fitness,tracker",
        "promotionalText": "Sieh, wie erholt du bist, wie anstrengend dein Tag war und wie viel Schlaf du brauchst. Berechnet auf deinem iPhone.",
        "description": """Pulse macht aus den Gesundheitsdaten deiner Uhr ein klares Bild deines Tages: wie erholt du bist, wie sehr du deinen Körper gefordert hast und wie viel Schlaf du heute Nacht brauchst.

Pulse liest deine Daten mit deiner Zustimmung aus Google Health (Fitbit), nur lesend, und berechnet alles auf deinem iPhone. Keine Werbung, kein Tracking, kein Abo. Pulse ist kostenlos.

HEUTE
• Recovery aus Herzfrequenzvariabilität, Ruhepuls, Schlaf und Atmung, verglichen mit deinem eigenen Normalbereich
• Strain aus deinen Pulszonen, mit einem Ziel, das zu deiner Erholung passt
• Schlafbedarf, Schlafschuld, Schlafphasen und Nickerchen

VITALWERTE UND TRENDS
• Stress, Energiereserve, Trainingsbereitschaft, HFV-Status und VO2max, jeweils mit Erklärung
• Diagramme für die letzten 12 Stunden oder die ganze Woche; mit zwei Fingern siehst du Monate
• Pulse Alter, eine Schätzung aus Fitness, Schlaf und Puls

DEIN TAG AUF DER KARTE
• Wegaufzeichnung auf Wunsch, gefärbt nach Puls, Tempo oder Aufwand
• Termine in deinen Diagrammen, damit du siehst, wann dein Puls gestiegen ist

TRAINING, ERNÄHRUNG UND JOURNAL
• Fortschrittskurven für jede Sportart und Übung
• Kalorien, Protein und Zucker gegen deine Ziele
• Ein kurzes Journal, das zeigt, was mit guter und schlechter Erholung zusammenfällt

COACH (OPTIONAL)
• Stell Fragen zu deinen Daten und bekomm Diagramme und Pläne
• Nutzt deinen eigenen ChatGPT-Tarif oder API-Schlüssel und sendet Daten erst nach deiner Zustimmung

Erst mal ansehen? Starte mit Demo-Daten, ganz ohne Konto.

Für eigene Daten brauchst du eine Fitbit oder ein anderes Gerät, das mit Google Health synchronisiert. Die Wegaufzeichnung nutzt den Standort im Hintergrund und kann die Akkulaufzeit spürbar verkürzen.

Pulse ist kein Medizinprodukt. Die Werte sind Schätzungen und ersetzen keinen ärztlichen Rat. Pulse ist ein unabhängiges Projekt und gehört nicht zu Google, Fitbit oder OpenAI.""",
    },
    "reviewNotes": """No account is needed to review Pulse. On the first screen tap "Let's go", then "Start with demo data first". This loads 120 days of generated sample data, and every tab works with it: Today, Map, Fitness, Diet, Trends. The app is in English or German; switch on the first screen or in Settings (gear on Today).

Own data: Google's verification of the app is still pending, so its sign-in shows an "unverified app" warning for now. Please use the demo mode for the review; the taps are above. "Connect Google Health" reads data from the user's Google Health (Fitbit) account through Google's official Google Health API, read-only, after an in-app notice. There is no Pulse server and no Pulse account.

Background location: only if the user turns on "Record routes" (Settings, Map). It records the user's route through the day to draw it on the Map tab, coloured by heart rate. iOS shows its location indicator, and recording can be switched off and deleted at any time. Demo mode shows sample routes without location access.

Background fetch: refreshes the health data for the optional morning notification.

Coach (optional, third-party AI): before the first message a screen lists what is sent to OpenAI and asks for consent, which can be withdrawn in Settings, Coach. The user connects their own ChatGPT plan or API key. Voice asks for separate consent (OpenAI or Google Gemini). With real health data the user must also confirm that the provider does not use it to train AI models. Nothing is sold in the app.

Health: Pulse is a wellness app, not a medical device. Settings, About, "Methods and sources" lists the studies behind the values. Pulse does not use HealthKit.

Licence: Pulse is based on the open-source project https://github.com/Luraxx/pulse (Apache License 2.0). Licence and notices are in Settings, About, Licences.""",
    "ageRating": {
        "advertising": False, "gambling": False, "lootBox": False, "messagingAndChat": False, "userGeneratedContent": False,
        "unrestrictedWebAccess": False, "parentalControls": False, "ageAssurance": False, "socialMedia": False,
        "datingAndRelationships": False, "sharedLocation": False,
        "healthOrWellnessTopics": True, "medicalOrTreatmentInformation": "INFREQUENT",
        "alcoholTobaccoOrDrugUseOrReferences": "INFREQUENT", "matureOrSuggestiveThemes": "INFREQUENT",
        "contests": "NONE", "gamblingSimulated": "NONE", "gunsOrOtherWeapons": "NONE", "profanityOrCrudeHumor": "NONE",
        "sexualContentGraphicAndNudity": "NONE", "sexualContentOrNudity": "NONE", "horrorOrFearThemes": "NONE",
        "violenceCartoonOrFantasy": "NONE", "violenceRealistic": "NONE", "violenceRealisticProlongedGraphicOrSadistic": "NONE",
    },
}

LIMITS = {"name": 30, "subtitle": 30, "keywords": 100, "promotionalText": 170, "description": 4000}

if __name__ == "__main__":
    for locale in ("en-US", "de-DE"):
        for field, limit in LIMITS.items():
            length = len(LISTING[locale][field])
            assert length <= limit, f"{locale} {field}: {length} > {limit}"
    assert len(LISTING["reviewNotes"]) <= 4000
    print(json.dumps(LISTING, ensure_ascii=False, indent=2))
