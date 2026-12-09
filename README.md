# Shelf

Personal iPhone app: a shell that hosts independent feature modules. Needs iOS 26 or newer.

## Modules

### Run
Track runs with GPS and get coached on pace through your AirPods.

- **Free run**: just run, optionally with a target pace (e.g. 6:00 /km).
- **Workouts**: build a plan from steps: run a distance at a target pace, or rest for a time.
  Swipe right on a step to duplicate it; "Repeat last 2 steps" makes intervals quick
  (e.g. 6 × 800 m @ 5:30 with 2 min rest).
- **Voice coach** (music gets quieter while it talks):
  - "Speed up" / "Slow down" when you're more than 10 s/km off target, "On pace" when you're back.
  - Every km: your split and average pace.
  - Each step: what's next ("Run 800 meters at 5:30"), "100 meters left", and "10 seconds" at the end of a rest.
- **History**: route map, km splits, and how each interval went compared to its target. Saved only inside the app.
- **Coach**: tap **Coach** under your workouts to chat with a Claude running coach. It sees your runs and workouts,
  and can create or change workouts for you ("Make me next week's intervals"). It uses the Anthropic key from the Assistant settings.
  Tap the person button in the coach's top bar to write **About me**: goals, races, injuries, when you can run. The coach reads it before every answer.

Keeps tracking with the screen locked.

#### Heart rate
AirPods Pro 3 heart rate can only be read by apps that use Apple's HealthKit, and
**free Apple developer accounts can't use HealthKit**. So there are two ways:

- **Free account (the default):** start an **Outdoor Run in Apple's Fitness app** at the same time as your Shelf run.
  Fitness reads your AirPods heart rate (you'll see it on the lock screen). After the run, open it in Shelf's
  history and tap **Import heart rate**. This runs a Shortcut that copies the heart rate into Shelf:
  average, max, per km and per interval. Set up the shortcut once, as described below.
- **Paid account ($99/year):** heart rate shows live in Shelf, and the voice coach says it every km.
  In `project.yml`, uncomment the two lines under "Live AirPods heart rate", then run `xcodegen generate`.

#### Set up the "Shelf Heart Rate" shortcut (once)
On your iPhone, open the **Shortcuts** app and tap **+**. Name it exactly **Shelf Heart Rate**,
then add these actions in order (use the search bar at the bottom to find each one):

1. **Find Health Samples**
   - Type: **Heart Rate**
   - Add filter: **Start Date** · **is in the last** · **1 day**
   - Sort by: **Start Date**, Order: **Oldest First**
2. **Repeat with Each** (it fills in "Health Samples" by itself)
3. Inside the repeat, **Format Date**
   - Tap the date field, pick **Repeat Item**, then tap it again and choose **Start Date**
   - Date Format: **ISO 8601**, and turn on **Include ISO 8601 Time**
4. Still inside the repeat, **Text**. Fill it with:
   **Formatted Date** `;` **Repeat Item → Value** (a semicolon between them, no spaces)
5. After **End Repeat**, add **Combine Text**: **Repeat Results** combined with **New Lines**
6. **URL Encode** (Combined Text)
7. **Text**: type `shelf://run/heartrate?samples=` and add **URL Encoded Text** right after it
8. **Open URLs** (Text)

The first time it runs, allow it to read Health data and to open Shelf.
Import on the same day as the run, because the shortcut only looks back 1 day.
If a step looks different on your phone, ask Claude.

### Lift
Log strength workouts.

- **Workouts**: a name and a list of exercises (e.g. "Push day": Bench press, Overhead press, Dips).
- **Start** one to log it. Tap an exercise to open it; each set has a kg and a reps box. Last time's numbers show in grey.
  A set counts (and turns green) once you type into it; a box you leave empty takes the grey number. **Add set** adds a row, swipe left to delete one.
- **Close** keeps the workout going (resume it from the Lift screen), **Finish** saves it to **History**.

### Meet
Find the fairest BVG stop for 2–6 people to meet at in Berlin.

- Type each person's start (a stop name or an address), choose when you leave, and tap **Find meeting point**.
- Every search runs all 7 ways of picking candidate stops (centroid, median, union, hub-weighted, Steiner, gravity, two-pass)
  and checks the real journey time from every person to every candidate.
- **Best meeting points**: ranked by the longest trip anyone has, then by total travel time. Tap one to see it on the map.
- **Strategies compared**: each strategy's best stop; the star marks the one that found the overall winner.
- A search takes a minute or two, because it looks up a few hundred journeys from the free BVG API.

### Rereleases
Older films playing in Berlin cinemas in their original language that are on your Letterboxd watchlist.

- Type your Letterboxd username at the bottom and tap **Done**. Your watchlist has to be public
  (on letterboxd.com: **Settings → Privacy → Your Watchlist → visible to anyone**).
- **On your watchlist**: films older than about 6 months, with every showtime. "Year from Letterboxd" means the cinema
  listing had no year, so double-check it isn't a remake with the same title.
- **Now showing** / **Coming up**: other watchlist films playing today or later this week, any age. Tap one for showtimes.
- Pull down to refresh. Listings come from [ovberlin.online](https://ovberlin.online) and cover about a week ahead.

### Assistant
A Claude assistant for your Notion tasks, calendar, Gmail and TU Berlin mail, LoL games and web search. It runs entirely on the phone, with no server.

- Ask in plain words: "What's on today?", "Move the thesis task to Friday", "Any important unread mail?", "Reply to Jürgen that I'll be late".
- Claude can't send mail itself. It writes the email as a card; tap **Review & send** to open it in the iOS mail sheet and send it from there.
- **Evening check-in**: a notification at 9 pm (change it in settings). Tap it and the warden asks about today's events and logs your LoL games
  to the calendar. You can also start it from the **⋯** menu.
- **Runs**: it can read your runs from the Run module ("How did this morning's run go, km by km?") and create, change or delete
  workouts ("Make me 6 × 800 m at 5:30 with 2 min rest"). New workouts appear in Run, ready to start. It can't delete runs.
  At the check-in, a "Run" event in your calendar is ticked off without asking if Shelf logged a run that day.
- Each day starts a fresh conversation for Claude. Older messages stay on screen until you clear them.

#### Set it up (once)
1. On your Mac, open `claude-assistant/.env` and add these lines for mail:
   ```
   GMAIL_ADDRESS=you@gmail.com
   GMAIL_APP_PASSWORD=abcd efgh ijkl mnop
   TU_EMAIL=you@campus.tu-berlin.de
   TU_USERNAME=yourtuname
   TU_PASSWORD=...
   ```
   Create the Gmail app password at **myaccount.google.com → Security → 2-Step Verification → App passwords**. Your normal Gmail password won't work.
2. Select the whole file and copy it (⌘A, ⌘C). The iPhone gets the clipboard too if both use the same Apple ID with Handoff on.
3. In Shelf, open **Assistant**. The settings open by themselves the first time. Tap **Paste**, then **Done**.
4. Allow notifications (for the check-in) and, on the first calendar question, **Full Access** to calendars.

Keys are saved in the iPhone Keychain, not in the app. For League of Legends, put a fresh Riot API key in settings: development keys expire every 24 hours.

## Put it on your iPhone (first time)
1. **Xcode → Settings → Accounts → +** and sign in with your Apple ID. A free one is fine.
2. Plug in your iPhone, tap **Trust**, and enter your passcode.
3. On the iPhone: **Settings → Privacy & Security → Developer Mode** → on. It restarts; confirm with **Turn On**.
4. Open `Shelf.xcodeproj`, click the **Shelf** project in the sidebar → **Signing & Capabilities** → **Team**: pick your account.
5. At the top of Xcode, choose your iPhone as the device and press **▶** (⌘R).
6. The first time, the iPhone blocks the app: **Settings → General → VPN & Device Management** → your Apple ID → **Trust**. Press ▶ again.

With a free account the app stops opening after 7 days. Plug in your phone and press ▶ again to renew it.
Your runs are kept.

## For development

### Layout
- `Shelf/Core/`: module protocol, registry, and shared code
- `Shelf/Modules/<Name>/`: one folder per feature. Modules never import each other; a module can offer actions to the Assistant through Core.
- `project.yml`: XcodeGen spec (the `.xcodeproj` is generated, not committed)

### Add a module
1. Copy `Modules/Example` to `Modules/<Name>` and rename the types.
2. Add `<Name>Module()` to `ModuleRegistry.all`.
3. Optional: let the Assistant use it by adding `assistantTools` (see `Modules/Run/RunTools.swift`).

The other folders next to `Shelf/` in `programming/` are separate projects, not module candidates.

### Build
1. Install Xcode, then `sudo xcode-select -s /Applications/Xcode.app`
2. `brew install xcodegen && xcodegen generate && open Shelf.xcodeproj`
