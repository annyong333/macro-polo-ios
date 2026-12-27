# Baseline for iPhone (formerly Macro Polo)

The Baseline website (https://macro-polo.vercel.app) in an iPhone app, plus what a website can't do:

- **Apple Health sync.** Every time the app opens, and in the background when Health gets new sleep, a new
  resting heart rate, a weigh-in or a workout, it sends scale readings, workouts, sleep stages and daily heart
  rate variability, resting heart rate, exercise minutes and active calories to the site's `/api/health`. The site turns these into one record per day
  (see `api/_health.js` in the macro-polo repo). The first sync covers the last 90 days.
- **Sign-in is shared with the site.** Type the passcode once in the page; the app reads it from the page's own storage.
- Coming next: a button that screen-records you scrolling through a Vitruvian workout and reads the sets from it.

## Building

There is no Mac. Everything builds in GitHub Actions from `project.yml` (XcodeGen):

- **CI build** (`.github/workflows/ci.yml`) compiles for the simulator on every push.
- **TestFlight upload** (`.github/workflows/testflight.yml`) is run by hand: `gh workflow run testflight.yml`.

One-time Apple setup is in [docs/APPLE-SETUP.md](docs/APPLE-SETUP.md). The app icon is drawn by `tools/make_icon.py`.
