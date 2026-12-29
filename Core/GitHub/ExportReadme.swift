/// README im Daten-Repository. Englisch, weil auch Skripte und KI-Assistenten sie lesen.
enum ExportReadme {
    /// Erkennt eine README, die Pulse geschrieben hat und ersetzen darf.
    static let marker = "<!-- written by Pulse, changes are overwritten -->"

    static let text = """
    \(marker)
    # Pulse health data

    Private backup of the data the Pulse iOS app reads from the Google Health API (Fitbit),
    plus the scores Pulse computes from it. Written by the app, one commit per upload.

    **This is personal health data. Keep this repository private.**

    ## Files

    | Path | Content |
    |---|---|
    | `data/daily.csv` | One row per day: daily values, sleep totals and computed scores. Start here. |
    | `data/days/YYYY/YYYY-MM-DD.json` | Everything for one day, including heart rate and HRV samples, sleep stages and workouts. |
    | `data/manifest.json` | Bookkeeping: sample counts and checksums per day, and the settings used for the scores. |

    Do not edit `data/`: the app merges into these files and relies on the manifest.

    ## Time

    - A day is a calendar day in the phone's time zone at the time of the upload. It is stored as
      `timeZone` in the JSON and `time_zone` in the CSV.
    - Timestamps are ISO 8601 with the UTC offset of that zone, e.g. `2026-01-31T07:15:00+01:00`.
    - Night values (HRV, respiratory rate, SpO2, skin temperature, sleep) belong to the day of
      waking up. HRV samples from 18:00 on count towards the next day.
    - The most recent day is usually incomplete until the next upload.

    ## Day file

    Missing values are left out. `schemaVersion` is currently 1.

    | Field | Meaning |
    |---|---|
    | `daily.hrvRmssdMs` | Mean overnight HRV (RMSSD), ms |
    | `daily.restingHeartRateBpm` | Resting heart rate, beats/min. If Google has none: 5th percentile of the night |
    | `daily.respiratoryRatePerMin` | Breaths/min during sleep |
    | `daily.spo2AvgPercent`, `daily.spo2MinPercent` | Overnight blood oxygen, % |
    | `daily.skinTemperatureCelsius` | Nightly skin temperature as delivered by Google, °C |
    | `daily.vo2maxMlPerKgMin` | Cardio fitness, ml/kg/min |
    | `daily.steps` | Steps |
    | `sleep[]` | Sessions with `minutesAsleep`, `minutesAwake`, `isMainSleep` and `stages[]` (`awake`, `light`, `deep`, `rem`, `unknown`) |
    | `workouts[]` | Name, start, end, average heart rate, calories (kcal) |
    | `hrvSamples[]` | `t` = start of the window (Fitbit: 5 min, asleep only), `rmssdMs` |
    | `heartRateSamples[]` | `t` = minute, `bpm` = mean of that minute. Isolated one-minute spikes are smoothed |
    | `scores` | Computed by Pulse, not by Google, see below |

    ## Scores

    | JSON (`scores.`) | CSV | Scale |
    |---|---|---|
    | `recovery` | `recovery` | 1–99 %. `recoveryCalibrating` is true while the baseline is too short |
    | `strain` | `strain` | 0–21. `strainEstimated` is true if there was no minute heart rate that day |
    | `strainZoneMinutes` | – | Minutes in six intensity zones, very light to maximal |
    | `sleepPerformance` | `sleep_performance` | Sleep achieved / needed, % |
    | `sleepNeedMinutes`, `sleepDebtMinutes` | `sleep_need_min`, `sleep_debt_min` | Minutes |
    | `sleepConsistency`, `sleepEfficiency` | `sleep_consistency`, `sleep_efficiency` | % |
    | `pulseAge`, `fitnessAge` | `pulse_age`, `fitness_age` | Years |
    | `workouts[]` | – | Strain per workout, linked by `id` |

    The settings behind the scores (age, sex, maximum heart rate, base sleep need) are in the
    manifest. Older days keep the scores they had when their heart rate was complete.

    ## Good to know

    - The app keeps minute heart rate for a few weeks only. Days uploaded later than that have
      `heartRateSamples: []`. Samples that are already here are never removed.
    - An empty list or missing value means "no data", not zero.
    - Recorded routes and journal entries are not included, they do not come from Google.

    ```python
    import json, pandas as pd
    daily = pd.read_csv("data/daily.csv", parse_dates=["date"])
    day = json.load(open("data/days/2026/2026-01-31.json"))
    hr = pd.DataFrame(day["heartRateSamples"])
    ```

    """
}
