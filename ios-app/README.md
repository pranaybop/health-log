# Log for iPhone

Log is a GLP-1 and health tracker for iPhone. Version 2.0 is fully native: Today, Meds, Trends and Log are SwiftUI (`ios/App/LogNative`), Apple Health sync is native Swift, and the tab bar is a native `UITabBarController` (Liquid Glass on iOS 26). There's no web code or Capacitor left in the app (the old web app was removed Nov 26, 2026). Nothing in this folder holds a passcode, token or key. Keep it that way.

## Features

### Accounts and setup
- **Sign in** with a free email account, or Google once it's turned on in Supabase Auth (until then the app says so); the original passcode still works. Each account's rows are its own (`user_id` on every `log` table, enforced by the Edge Functions). Signing in on a phone that has the passcode links the original log to the account.
- **First run** for new accounts: about you, medications (tirzepatide, semaglutide, retatrutide, tesamorelin), optional Apple Health, food logging, daily calorie and protein targets.
- **Account sheet:** sign in or out, link the log, and the AI key used for meal logging and Ask.
- **Face ID** when you come back to the app; days follow your own time zone.
- **Offline:** the last data opens without a connection, and simple logs queue until you're back online.

### Today
- Swipe between days or tap the date to open the month picker.
- **Readiness** right under the weight: a gauge with the 0–10 score, a meter per scored signal showing better or worse than your normal, one line naming the one or two signals that moved it most, and the last 7 days.
- **Weight hero:** current weight and trend, change since start, pace as lb a week and % of body weight.
- **Goal coaching** (`LogCore/GoalCoach.swift`): a **weekly check-in** in the Food card once a week when you have a calorie target (last week's intake and scale trend against maintenance; the target moves at most 150 kcal a week; it says when the scale and your logged food disagree by 0.75 lb a week or more), a **protein** suggestion of 1.4 g per kg of goal weight, **Holding at goal** once your trend has reached the goal (goal ± 3 lb), a **This week** row (strength sessions out of 3, water and fiber today), a one-time offer to turn on the check-in and weigh-in **reminders**, and a look back **14–56 days after a GLP-1 switch** (food noise, side effects and weight trend, before and after).
- **Goal date from food:** under the weigh-in goal date, where the last week's logged calories land you against your estimated maintenance (`LogCore/CaloriePlan.swift`). The Food card suggests a daily calorie target that reaches the goal at 0.75% of body weight a week (at most 2 lb, never under 1,500 kcal), with a button to make it your target.
- **Food:** a calorie and protein ring against your targets, **Log a meal** (describe it, your AI key estimates the macros, review, save), the day's meals, and the **calorie breakdown**: where the calories came from (protein, carbs and fat by energy, with grams and %), each meal's share of the day, and protein per 100 kcal against what your targets need.
- **Under-eating** card in the evening when the day is far below target.
- **Thinking about food?** one tap logs a passing thought, strong pull or craving; can start the hunger Live Activity.
- **Side effects** in one tap with severity.
- **Medication:** estimated drug level now, last dose, next dose from the plan (overdue when missed), next injection site.
- **Daily peptides** (tesamorelin): tonight's shot with one-tap logging on a rotating belly site.
- **Retatrutide switch** card around the switch date.
- **Off your normal:** flags a day when two or more recovery signals (resting HR, HRV, breathing rate, wrist temperature) are off your own 30-day normal. Shown only when there's no Readiness card for that day, since Readiness lists the same signals.
- **Sleep** and **Body** (Apple Health) cards, the evening **check-in**, a **progress-photo prompt** after a new weigh-in ("New low" when it's the lowest yet).

### Meds
- **Next-dose card** at the top with one-tap logging when it's due.
- **Drug level** chart from a half-life model (tirzepatide 5 days, retatrutide 6). Each shot peaks at the time it was taken. The dashed line ahead follows the dose plan (its days and mg, at the time of day you usually take a shot); with no plan it uses your usual gap between shots.
- **Dose plan** from the titration sheet: next dose, vial to draw from, weeks at each step; a shot up to 3 days early counts for that week.
- **Injection sites** map with rotation, **titration** and **dosing history**, **protocol**, **vials** with supply runway (add sealed stock, edit a vial), and daily **peptide regimens**.

### Trends
- **Summary:** tiles for weight, food, maintenance, medication and recovery that open their section.
- **Ask your data:** chat with your log in the app, answered by Apple Intelligence on the phone or your own AI key (details below).
- **Weight:** smoothed trend line over weigh-ins, ranges 1M / 3M / 1Y / All / Since GLP-1, swipe back through history with the scale refitting to what's on screen, compare-with overlays (calories, steps, sleep, resting HR, HRV, food thoughts, food noise), a straight-line projection, goal line and dose markers. **Progress** (counted from your first GLP-1 shot, so years-old Apple Health weigh-ins don't count): % of the way to goal, lost and to go, pace (the same as the Weight card's), predicted goal date, 5 lb milestones (ticked on the first weigh-in at or under each, with an expected date for the rest), today's trend change, lowest trend, change over 1 week to all time. **Stall check**, **body composition** (BMI, body fat, lean mass, share of loss that was lean) and **progress photos**.
- **Food:** daily calories and protein against the GoalCoach targets (the weekly check-in calorie target, and protein at 1.4 g per kg of goal weight), the **calorie breakdown** for an average logged day in the last 30, **maintenance calories** (from food logs and weight trend, and from the Apple Watch), **protein target** hit rate, **food thoughts** by day and time.
- **Meds:** wear-off, the week after a shot, appetite by drug level, retatrutide vs tirzepatide, cycle recaps, feel report, side effects.
- **Body:** **Readiness** score (below), off your normal history, heart, everything else from Apple Health, measurements.
- **Training:** steps and workouts.
- **More:** weekly summary, pattern explorer, Earn It wall, prescriber export (CSV, print views and a 4-week coach pack).

### Log
- Apple Health sync status and backfill, today's check-in (ate / moved vs usual, how the dose feels, mood, food noise, energy, sleep), weigh-in with an optional progress photo, Earn It, reminders.
- More to log: dose (with site), side effect, measurement, vial, and a reconstitution calculator. A dose typed in units fills the mg from the vial's mg/mL (U-100, 100 units = 1 mL).

### Around the app
- **Widgets** (long-press the Home Screen › +, or the Lock Screen › Customize): **Weight trend** (trend, change since start, progress to goal; the medium size adds a 30-day sparkline, pace and goal date), **Readiness** (today's score as a gauge) and **Food today** (calories left and protein), each in Home Screen and Lock Screen sizes. Tapping one opens that screen. The app writes a small snapshot to the `group.com.pranaybop.log` app group whenever the data changes; the widgets only read it, so they show "Open the app" until it has run once. If your signing tool drops app groups, the widgets can't see the snapshot.
- **Milestones and weekly recap** (Log › Reminders): a notification when a weigh-in passes the next 5 lb mark or the goal, and Sunday at 6 PM with the week's trend change, pace and goal date.
- **Hunger Live Activity** on the Lock Screen and Dynamic Island: today's food thoughts on a timeline, calories left and drug level, with Passing / Strong / Craving buttons that log without opening the app.
- **Reminders** for shots, check-ins and weigh-ins, scheduled a day at a time and skipped once done.
- **Siri and Shortcuts:** "Log my weight in Log", "I'm thinking about food in Log".
- **Pull to refresh** on every tab (syncs the last 2 days from Apple Health first) and a background refresh.

## Progress photos

After a weigh-in, the Log tab offers an optional photo (camera or library). It’s resized to a JPEG and stored in the private `progress-photos` bucket. Trends → Weight scrolls the photos with their date and weight, and a photo can be deleted.

The bucket, its RLS policies, and the `log.progress_photos` columns are in `supabase/migrations/20261125_progress_photos.sql`.

## Readiness

Trends → Body opens with a 0–10 readiness score (`LogCore/Readiness.swift`), worked out on the phone from what Apple Health sync already stores: overnight HRV 24%, resting heart rate 20%, sleep hours 16%, deep + REM 10%, sleeping wrist temperature 8%, respiratory rate 7%, blood oxygen 5%, and the last 3 days' training load against the 4 weeks before 10%. Each signal is compared with your own last 4 weeks (median and spread), so 5 is a normal day for you. A signal with no reading, or without 7 baseline days, is left out and the remaining weights are scaled to 100%. It lists the day's calories, weight trend and days since the last shot next to the score, and names the one or two signals that moved it most. No extra tables or Shortcuts: it reads `log.daily_health`, `log.health_metrics` and `log.workouts`.

## Ask your data

Trends → **Ask** answers questions about the log inside the app. Two choices:

- **Apple AI**: Apple Intelligence's on-device model (`FoundationModels`, iOS 26, with Apple Intelligence turned on). Free and private, but its context is small, so it sees two weeks.
- **Your key**: the key saved under Account › AI (the same one meal logging uses: OpenAI, Anthropic, Google or xAI), called straight from the phone. It gets a two-week overview and lookup tools (`LogCore/AskTools.swift`: days, doses and side effects, meals, workouts, weekly averages, any Apple Health metric) (each provider's own tool-calling format), so it can answer about any date. A ChatGPT, Claude or SuperGrok subscription doesn't include API access, so this is a key from the company's developer console, billed per question.

The snapshot sent to the model is built by `DataDigest` in `LogCore/AskData.swift`. Nothing about Ask goes through Supabase.

## Making changes

Edit the screen in `ios/App/LogNative`. Because `LogNative` is an iOS-only Swift package, run its package tests in an iOS Simulator with `xcodebuild test -scheme LogNative-Package -destination "platform=iOS Simulator,name=iPhone 16 Pro" CODE_SIGNING_ALLOWED=NO` (from `ios/App/LogNative`, or via the CI workflow) rather than `swift test`. The simulator screenshots run on made-up data in `ios/screenshots/demo.json` (never real data: this repo is public). Bump `VERSION` for a release you want to tell apart. The build number goes up by one on every build.

### SwiftUI hot reload in the simulator

From the repo root, choose an iPhone UDID from `xcrun simctl list devices available` and run:

```sh
ios-app/ios/HotReload/run.sh <simulator-UDID> today
```

The first launch builds a Debug-only copy of Log from the app sources and opens the selected tab with the demo fixture. Choose `today`, `meds`, `trends`, or `log`. To start on the check-in sheet, append `-todayOpen checkin` after `today`.

Wait for “Watching for source changes,” then save a text, style, or view-body edit. The launcher streams the result and keeps the latest session log in `ios-app/ios/HotReload/DerivedData/hot-reload.log`. Confirm the change on screen. Stop the session with Control-C.

The four tab views and Today’s weight card observe reloads. For an independently updating child view, copy the guarded `@ObservedObject` declaration from `TodayHero` before starting the session. Relaunch the script after adding stored properties, changing a type or function signature, editing assets, or changing dependencies. The regular App project and release workflow have their own dependency graph.

The simulator host uses [InjectionLite](https://github.com/johnno1962/InjectionLite).

## Versions

Each build is **version** (from `VERSION`) plus **build** (the workflow's run number). It's set as the app's version in iOS (**Settings > General > iPhone Storage > Log** shows it), in the file name, the artifact name, and at the bottom of the app's Log tab with the build date.

## Get an .ipa without Xcode

For changes to `ios-app/` or the iOS workflows, **iPhone app (.ipa)** builds an unsigned `Log-<version>-<build>.ipa` on pushes to `main`, `cursor/**`, `native/**` and `claude/**`, and on pull requests to `main`. A pull request from one of those same-repo feature branches skips the duplicate package. Download the zipped build from **Artifacts** within 30 days.

Pull requests run the LogNative tests, a Debug simulator build and the demo screenshots in `ios/screenshots/base.txt`. Pushes to `main` and manual runs also run UI tests and capture every screenshot list. Fork pull requests use a GitHub-hosted Mac.

To put it on your iPhone, use a sideloading tool on a Mac or PC, which signs it with your Apple ID:

- **Sideloadly** (Mac or Windows): plug in the iPhone, drop the `.ipa` in, sign in with your Apple ID, Start.
- **AltStore** (AltServer on the Mac mini): re-signs the app over Wi-Fi every few days so it doesn't lapse.

Then on the iPhone turn on **Settings > Privacy & Security > Developer Mode** and trust your Apple ID under **Settings > General > VPN & Device Management**. With a free Apple ID the app has to be re-signed every 7 days (AltStore does this for you). Whether Apple Health access survives signing with a free Apple ID isn't guaranteed; if Health sync can't get permission, the rest of the app still works, and building from Xcode with your Apple ID is the fallback.

## What you need

- A Mac with Xcode 26 or later installed (from the App Store).
- Your iPhone and a USB-C cable (or the same Wi-Fi network after the first run).
- An Apple ID. A free one works; see "How long it lasts" below.

## Build and install

1. On the Mac, get the repo (GitHub Desktop or `git clone https://github.com/pranaybop/health-log.git`) and open `ios-app/ios/App/App.xcodeproj` in Xcode. A build from Xcode shows as "development copy" on the Log tab; set the version under the App target's **General** tab if you want one.

2. In Xcode, select the **App** target, open **Signing & Capabilities**, and pick your Apple ID under **Team** (add it in Xcode Settings > Accounts if it isn't listed). If Xcode says the bundle identifier is taken, change `com.pranaybop.log` to something unique, such as `com.yourname.log`.
3. Plug in the iPhone, choose it as the run destination at the top of the window, and press Run (⌘R).
4. The first time only, on the iPhone:
   - turn on **Settings > Privacy & Security > Developer Mode** and restart when asked;
   - trust your certificate under **Settings > General > VPN & Device Management**.
5. Open **Log** from the home screen and enter your passcode.

## How long it lasts

- **Free Apple ID:** the app stops opening after 7 days. Connect the phone and press Run in Xcode again to renew it. Your passcode and settings stay.
- **Paid Apple Developer account:** installs last a year, and **Product > Archive** then **Distribute App** can export an `.ipa` file or send the app to TestFlight.

## What's in here

| Path | Purpose |
| --- | --- |
| `VERSION` | The app version; the build number comes from the workflow run |
| `ios/App` | The Xcode project: SwiftUI screens in `LogNative`, the widgets in `LogWidgets`, icon, launch screen, iPhone-only, portrait-only |
| `ios/screenshots` | The CI simulator screenshot lists and their made-up data (`demo.json`) |

## Apple Health sync

The app reads, with HealthKit directly (`LogHealth`): steps, distance, active and resting energy, exercise minutes, stand hours, flights, cycling, resting and all-day heart rate, HRV, VO2 max, breathing rate, blood oxygen, blood pressure, glucose, body, basal and sleeping wrist temperature, sleep and sleep stages, mindful minutes, State of Mind, water, dietary energy, height, weigh-ins, body fat and workouts.

- Daily totals go to `health_sync` (`log.daily_health`), weigh-ins, body fat (with lean mass worked out from the weigh-in taken with it) and workouts too. Everything else goes to `health_metrics` (`log.health_metrics`) and shows on Trends under **More from Apple Health**.
- Steps, distance, active energy, water, dietary energy, heart rate and resting heart rate are read as daily totals. Everything else is read as samples; for things both the iPhone and the Watch count (flights, exercise minutes, resting energy), a day's total is the larger of the two, never the sum. Sleep is credited to the morning you woke up and comes from the source with the most sleep that night.
- iOS asks for permission the first time; change it later in **Settings > Health > Data Access & Devices > Log**.
- When the app opens it catches up on the last 3 days (at most every 30 minutes; 30 days the first time), then keeps backfilling history from yesterday back to 2015 or until a year turns up nothing. Backfill sends metrics, weigh-ins, body fat and workouts only; older daily totals came from the Health export and aren't touched. Its place is saved on the phone (`log.healthBackfill`), so it carries on next launch. **Backfill again** on the Log tab's Apple Health card starts over.
- **Sync Apple Health** on Today's Body card pulls 7 days; the Apple Health card on the Log tab pulls 30. Pulling down from the top of any tab syncs the last 2 days and refreshes.
- The project already has the HealthKit entitlement (`App/App.entitlements`) and the permission text in `Info.plist`. If Xcode complains about the HealthKit capability when signing, open **Signing & Capabilities** and add **HealthKit** with the + button so Xcode registers it for your team.
