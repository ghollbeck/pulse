# App Store release

`make_listing.py` holds the store texts, review notes and age rating answers.
`Tools/build_site.py` builds the support and privacy pages from the texts inside the app.

## App Privacy answers

Tracking: no. All purposes: App Functionality only.

| Data type | Linked to the user | Why |
| --- | --- | --- |
| Health, Fitness | Yes | Coach (OpenAI, Gemini), GitHub backup |
| Precise Location | Yes | Recorded routes in the user's GitHub backup |
| Coarse Location | No | Weather from Open-Meteo, rounded to about 10 km |
| Audio Data | Yes | Talking to the coach |
| Other User Content | Yes | Coach messages, journal, calendar events |

Pulse itself has no server. The answers cover what goes to services the user connects.

## Other declarations

- Encryption: only standard system encryption (HTTPS, hashes, signature checks), so exempt.
- Regulated medical device: no.
- Content rights: uses third-party content (Apple Maps, Open-Meteo CC BY 4.0), with permission.

## Google sign-in for everyone

The four Google Health permissions are restricted. Until Google has verified the app, a project is
limited to 100 users and shows a warning; in Testing mode only listed test users can sign in at all.

1. In Google Cloud, set the home page to https://pulse.gaborhollbeck.com, the privacy
   policy to https://pulse.gaborhollbeck.com/privacy, and verify the domain in Search Console.
2. Request verification. A demo video of the sign-in and a reason for each permission are required.
3. Google decides whether a paid security assessment (CASA) is needed. Its policy ties it to products
   that move data off the user's device; the coach and the GitHub backup do that.
4. Put the iOS client ID into `PULSE_GOOGLE_CLIENT_ID` in `project.yml` and build again.

Reasons for each permission:

- `health_metrics_and_measurements.readonly`: heart rate, HRV, resting heart rate, breathing, SpO₂ and
  skin temperature are the inputs for recovery, strain, stress and the health monitor.
- `sleep.readonly`: sleep times and stages for sleep need, debt, performance and the hypnogram.
- `activity_and_fitness.readonly`: workouts, steps and VO₂max for strain, training progress and Pulse Age.
- `profile.readonly`: age, for the reference curves and the estimated maximum heart rate. The API offers no name, sex or birthday.
