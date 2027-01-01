# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- **Every tab is built the same way**: large title at the top, coach on the left, the page's own
  actions on the right, same margins. Diet has the day strip from Today and adds food with +.
- **12 h / Week sits on the chart it changes**, in the card's title row. Trends / Health moved to the
  bottom of the page. Charts with one value per day no longer have a switch that does nothing.
- **Map on the iPhone Duo**: the controls line up with the other pages and the tab bar.
- **12 hours or a week** is the one range switch for time charts. Pinching still zooms out to months.
  At 12 hours, sleep and HRV show the night and the Diet history shows meals by time of day. Charts
  with one value per day stay on the week.
- **Calendar events have names** above the charts, such as "Presentation" or "Interview": at most
  three, the most important ones first, instead of a row of dots.
- **Ready for the App Store, version 1.0**: privacy policy, licences, methods and sources inside the
  app, a clear notice before the Google sign-in, German and English permission texts, and no more
  German messages when the app runs in English.
- **No AI training on health data**: before real data goes to the coach or a voice conversation, you
  confirm that OpenAI or Google may not use it to train models. Everyone is asked once more.
- **The Google sign-in explains the “unverified app” warning** and that you can use your own client ID.
- **Loading demo data asks first** when Pulse already holds your own health data.
- **Your age comes from Google Health** until you set it yourself. Settings show where it comes from, and
  one tap switches back to Google's. Name, sex and birthday are no longer
  looked for, because Google's interface does not offer them. The age from Google is forgotten when you disconnect, start the demo or delete all
  data. In demo mode the coach gets a sample profile. Delete all data also resets your body data.
- **Energy Reserve** is the new name for what was called Body Battery, which is Garmin's brand name.
  Values, history and backup files stay the same.
- A build can include a Google client ID, so people can sign in without their own Google project.

### Added

- **Fitness tab**: pick a sport or an exercise as a badge and see its progress curve (sessions, time,
  distance, pace, heart rate, strain, estimated max, weight, reps, volume), and when you trained.
  Watch workouts, the training log and journal ticks merge into one session, so nothing counts twice.
- **Workouts keep their sport**: Pulse reads Google's sport type, average heart rate, calories and
  distance, and fetches them once for older workouts. Before, most showed up as "Workout".
- **Exercise badges and start time** when you log training by hand.
- **Calendar switch on Today**. Settings moved behind the gear on Today, Health into *Trends*.
- **Diet tab**: calories, protein and sugar per day against your goals, with history. Add food from
  a built-in list, from what you ate before, with your own values, or by telling the coach.
- **Bigger journal**: nicotine (few, mid, lots), eating (bad, mid, good), and training as cardio, gym
  or basketball. Ticks never add to strain or the training log.
- **Interrupted nights**: waking at 6 and sleeping again from 7 to 10 is one night now, for sleep
  stages, efficiency, consistency, Sleep Score and Body Battery. Naps count towards the day's sleep.
- **Google Maps Timeline import**: *More → Map* reads the Timeline export from the iPhone and adds
  the days before Pulse started recording. Pulse's own routes stay untouched.
- **Voice mode**: talk to the coach through OpenAI GPT-Live or Google Gemini Live, with your own
  API key (*More → Coach → Voice*). Keys stay in the iPhone's keychain. Pulse stores no audio.
- **Rich answers**: the coach draws charts, flowcharts, scales, breakdowns, plans and weather
  forecasts (Open-Meteo) right in the chat.
- **Training log by prompt**: tell the coach "bench 3 x 8 at 80 kg" and it saves the session, finds
  records and tracks goals. The *Training* card on Today opens an overview that adapts to what you do.
- **Coach loop** modelled on the Pi agent core: parallel look-ups, writes one at a time, and new
  messages while it is still working.
- **Full history**: loads everything Google Health still has, in the background of the first sync,
  and keeps it. *More → History* shows how far each kind of data reaches back.
- **Backup of everything**: routes, 5-minute stress and Body Battery, step timing, journal and
  calendar events go into the private GitHub backup, each with its own switch.
- **Vitals under the names Garmin uses**: Training Readiness, Body Battery, Stress, HRV Status,
  Sleep Score, Recovery Time, Training Status, Acute Load, Intensity Minutes, VO2 Max and
  Fitness Age, each with ranges, history and an explanation. The values are Pulse's own
  estimates, not Garmin's algorithms.
- **Weekly summary** on Today: the last seven full days against the seven before.
- **Zoomable charts everywhere**: pinch from 12 hours to a year. Detail changes on the way
  from single readings to days, weeks and months. All charts on Trends zoom together.
- **Smoothed overnight HRV curve** (local regression) over the 5-minute readings.
- **Calendar events in charts**: connect Google Calendar or the iPhone's calendars, see
  events as dots and how your heart rate compared with the hours around them.
- **Map metrics and overviews**: speed, pace, HR zone, effort, stress, Body Battery, elevation, slope,
  time of day and more; week, month and year with every route overlaid; smooth or stepped colours.
- **GitHub backup**: uploads your Google data to a private repository of your own. Public
  repositories are refused.
- **Stress** counts walking as activity, uses a scale tuned on real days, and is green when low.
- **Coach**: chat about your data with your ChatGPT plan (Sign in with ChatGPT) or an API key.
  Opt-in; nothing is sent before you agree.
- **Map of your day**: optional all-day GPS recording, also in the background, with the
  path coloured by heart rate or pace. Routes stay on the iPhone. Switch, status and
  *Delete all routes* are under *More → Map*.
- **Light mode**: *More → Appearance* switches between System, Light and Dark. It applies
  immediately, including the map and the widget. Dark stays the default.
- **Heart rate over the last 12 or 24 hours** on Today and on the strain page, at
  1-minute resolution and across midnight.
- **Overnight HRV curve** with every 5-minute reading Google Health provides, on Today,
  recovery and sleep.
- **Ready-made `Pulse.ipa`** on every GitHub release, built by GitHub Actions, for
  installing with SideStore, AltStore or iloader without a Mac. Guide in
  [`SIDELOADING.md`](SIDELOADING.md) ([#1](https://github.com/Luraxx/pulse/issues/1)).
- The *Connect Google Health* screen shows the app's bundle ID, which the Google iOS
  client has to match.
- **Share as image**: a workout or the day summary as a 1080×1920 story card or a
  transparent sticker for your own photo, rendered on device and shared through the
  system share sheet (Instagram, Messages, Save Image). Share buttons on Today, on the
  strain page and on every workout
  ([#5](https://github.com/Luraxx/pulse/issues/5)).

### Fixed

- Crash right after connecting Google Health, caused by a recovery score that was not a
  finite number. Zero and non-finite readings are now ignored, also in data that is
  already saved.
- HRV is read from the field names in the current Google Health reference
  (`rootMeanSquareOfSuccessiveDifferencesMilliseconds`).
- The home-screen widget keeps working after sideloading: the App Group is taken from
  what the signing tool registered instead of a fixed name.
- The app version follows the release tag instead of a fixed 1.0.

## [0.1.0] - 2026-07-22

First public release. Everything runs on device, no server and no subscription.

### Metrics

- **Recovery score (1–99 %)** from HRV, resting heart rate, sleep performance and
  respiration, each scored against a personal 30-day baseline.
- **Strain (0–21)** from heart-rate-reserve zones on a logarithmic scale, including
  strain per workout and a daily strain target derived from recovery.
- **Sleep** with need, debt, performance, consistency, efficiency, a flowing stage
  hypnogram and a bedtime recommendation for tonight.
- **Pulse Age**, a biological age estimate anchored on VO₂max (measured by Google
  Health, or estimated through the heart-rate ratio method) mapped against
  sex- and age-specific reference norms, blended with an HRV-based age and capped
  corrections from resting HR, sleep and activity.
- **Health monitor** for resting HR, HRV, respiration, SpO₂ and skin temperature inside
  a personal baseline band, with a proactive warning when several values drift or one
  value stays off for days.
- **Journal** with behaviour factors and correlations against the next day's recovery,
  following Whoop's assessment thresholds (5 days on and 5 days off per factor,
  monthly view from 28 recovery days) and labelled solid or trend.
- **Trends** over 7, 30 and 90 days, with resolution adapting to the range: daily
  values, 7-day averages, and weekly means for the long view.

### App

- Two home-screen widgets: recovery ring (small) and a daily overview with three rings
  (medium).
- Background sync with a morning recovery notification, a bedtime reminder, health
  warnings and a heads-up before the Google connection expires.
- Customizable Today page: modules can be reordered and hidden.
- English and German, switchable in the app without a restart.
- Demo mode with 120 days of realistic sample data, no Fitbit required.

### Under the hood

- Built against the Google Health API v4, which replaces the Fitbit Web API being shut
  down in September 2026. Tolerant decoding with candidate keys and read-variant
  fallback, plus a per-metric sync log.
- Two-phase sync: daily metrics first (saved and displayed immediately), then intraday
  heart rate. Completed days are skipped on later syncs and requests are throttled to
  stay under Google's per-user rate limit.
- OAuth with PKCE, no client secret. Tokens in the keychain, all data as JSON in
  Application Support.
- Self-test suite covering the metric core, runnable without Xcode.

### Known limitations

- The Google Cloud project stays in testing mode for personal use, so the sign-in
  expires every 7 days and has to be renewed with one tap.
- Not distributed through the App Store. Build it yourself with Xcode; a free Apple ID
  works but the build expires after 7 days.
- Sleep-derived values only appear after a night wearing the band, and Pulse Age needs
  roughly 30 days before it leaves the calibrating state.
- The in-app sync log is still German only.

[Unreleased]: https://github.com/Luraxx/pulse/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/Luraxx/pulse/releases/tag/v0.1.0
