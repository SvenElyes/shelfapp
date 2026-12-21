# Shelf

Personal iPhone app (SwiftUI, iOS 26+, Swift 6): a shell that hosts independent feature modules. Bundle ID `com.elyles.shelf`.
The user is new to iOS development and signs with a **free Apple ID (personal team)**. Keep device-setup instructions step by step.

## Layout
- `Shelf/ShelfApp.swift`, `Shelf/ShelfView.swift` – app entry and home grid of modules. `ShelfRouter.open` routes `shelf://` links (and notifications
  carrying a `url` in userInfo, via `NotificationLinks`) to `AppModule.handle(_:)`; a module can call `ShelfRouter.shared.show(id)` to bring itself on screen.
- `Shelf/Core/` – `AppModule` protocol, `ModuleRegistry`, `ModuleTool` + `JSONValue` (actions modules offer the Assistant); shared code (networking/storage/theme) goes here.
  Claude: `ClaudeClient` (Messages API over raw HTTP + tool-use loop, `ClaudeClient.storedKey`), `Keychain`, and `ChatViews` (bubble, reply text, status, input bar), used by the Assistant and Run's coach.
  Networking (`Core/Networking/HTTPClient.swift`): every HTTP request goes through `HTTPClient.send`, which retries per a `RetryPolicy`
  (`.standard`: 429/5xx/529 and dropped connections, doubling waits from 1 s, honours `Retry-After` up to 30 s; offline fails at once),
  logs method/host/status/duration with `os.Logger` (category `http`; path private, headers never), and returns the final response whatever its status,
  so each API wrapper throws its own errors (`requireOK()` → `HTTPError` when there's nothing special to say).
  Requests that aren't safe to repeat (creating a Notion page, Spotify next/queue, token refresh) use `.postSafe` (only 429 is retried).
  Auth (Spotify's 401 refresh) and rate limits (Nominatim's 1 request/s) stay in the wrappers. Not used by IMAP (a stream) or the yt-dlp download.
  Transit (`Core/Transit/`, used by Meet and Kieztag): `BVGClient`, `Stop`, `TransitPlace` (a picked stop/address/POI), `TransitJourney`,
  `BVGClient.suggestions(for:)` (debounced `/locations` lookup for a `.task(id:)`) and `TransitSuggestionRow`.
- `Shelf/Modules/<Name>/` – one folder per feature
- `tools/make_icon.py` – draws the app icon with Pillow: `python3 tools/make_icon.py $PWD/Shelf/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (also writes an `-small.png` preview next to it; delete that one)
- `Shelf/Core/Python/` – embedded Python 3.14 (BeeWare's `Python.xcframework`, in gitignored `Vendor/`; get it with `tools/fetch_python.sh`, needed before any build).
  `ShelfPython.c` (bridging header `ShelfPython.h`) starts the interpreter and calls `module.function(str) -> str`; `PythonRuntime` runs calls one at a time off the main actor.
  `.py` files under `Shelf/` are bundle resources, importable by module name. `tools/install_python.sh` (post-build phase) copies the stdlib into the app
  and wraps each `.so` as a signed framework. It handles one architecture per build, hence `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`.
- `ShelfTests/` – unit tests (Swift Testing, hosted in the app, `@testable import Shelf`). One file per area; no network, Keychain,
  EventKit or HealthKit. API responses are inline JSON strings. Dates are built with `Calendar.current` so tests pass in any time zone.
  Seams for tests: every API wrapper has `var http: HTTPClient`; `FakeHTTP` (in `HTTPClientTests.swift`) gives one that answers with canned
  responses and records requests and waits without sleeping. Watch for caches outside the client (e.g. `LeagueClient` keeps the Riot account id in UserDefaults).
  Other seams: `AssistantKeys.parseEnv` (no Keychain), `JourneysResponse.minutes`,
  and a few helpers widened from `private` to internal (`centroid`, `unique`, `Place`, `NotionTasks.parse`, `LeagueClient.session`, `RunModule.pace/steps`).
- `ShelfMac/` – the Mac app (target `ShelfMac`, bundle ID `com.elyles.shelf.mac`, macOS 26): a window with a sidebar of modules. Compiles `Shelf/Core`
  (minus `Python/` and the iPhone `ModuleRegistry.swift`) plus only the module folders listed under `ShelfMac.sources` in `project.yml`; its own
  `ShelfMac/ModuleRegistry.swift` lists them. So far: BVG (Meet). To bring a module over: add its folder there and to that list, build the `ShelfMac` scheme,
  and fix iPhone-only APIs with a wrapper in `Core/Platform.swift` (e.g. `inlineNavigationTitle()`) or `#if os(iOS)`. Mac and iPhone keep separate data.
  Build: `xcodebuild -project Shelf.xcodeproj -scheme ShelfMac -destination 'platform=macOS' -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build`,
  then `open build/Build/Products/Debug/ShelfMac.app`.
- `project.yml` – XcodeGen spec. `Shelf.xcodeproj` is generated and gitignored; never edit it by hand.
  `Shelf/Info.plist` is generated from `info:`; edit it there.
  Usage-description strings go in `INFOPLIST_KEY_*` build settings; keys Xcode doesn't support that way (e.g. `UIBackgroundModes`, `CFBundleURLTypes`) go under `info.properties`.
  `Shelf/Shelf.entitlements` (HealthKit) is a checked-in file, only used when `CODE_SIGN_ENTITLEMENTS` is uncommented.

## Modules
- `Run` – GPS run tracking, distance-based pace workouts, voice coaching. Own SwiftData store (`ModelConfiguration("Run")`).
  - `RunSession` holds all live logic (pace window, step progression, cues); views only read it.
  - Heart rate, two paths:
    - **Live** (`HeartRateMonitor`): AirPods Pro 3 heart rate only reaches apps through an `HKWorkoutSession` on iPhone (iOS 26+).
      HealthKit can't be signed by free personal teams, so this is behind the `LIVE_HEART_RATE` compilation condition.
      It's off by default; enabling it means uncommenting two lines in `project.yml`. Workouts are discarded at the end, so nothing is saved to Health.
    - **Import** (`HeartRateImport`, default): the user runs Apple's Fitness app alongside. After the run, a Shortcut named "Shelf Heart Rate"
      reads the readings Fitness saved to Health and opens `shelf://run/heartrate?samples=<ISO8601>;<bpm>\n…`. Samples are matched to runs by wall-clock time
      (`RunRecord.timeRange`, `RunSplit.endedAt`, `StepResult.startedAt/endedAt`). Shortcut setup steps live in docs/setup.md; keep the URL format in sync with them.
  - Voice cues only at finished stretches, never on live pace (GPS speed was too jumpy; the user found "Speed up/Slow down" messy and wants as few words as possible):
    free runs get "Kilometer N, <split>, <verdict>"; a plan step's end gets "Done, <time>, <verdict>." merged into the next step's announcement;
    run steps ≥ 2 km also get a cue per km of the step. Verdict (`RunFormat.paceVerdict`) is "on pace" within 1% of target time, else "N seconds slow/fast".
    Whole-run km splits in a plan are recorded but not spoken. Live pace/`paceStatus` only feeds the screen.
  - Pace: average GPS (Doppler) speed over the window when enough readings have `speedAccuracy` ≤ 1.5 m/s, else distance between GPS points. Both are logged.
  - Distance (`DistanceTracker`, shared by live runs and `RunRecord.recalculateDistance()`, which re-measures a logged run from its gps CSV): measured between averages of the last 5 accepted positions. Raw point-to-point distance overstated a real 4.1 km run by ~5% (jitter); speed-integrated distance is logged alongside for comparison.
    To check distance changes against a recorded run, compile `Modules/Run/*.swift` (minus views) with a small `main.swift` via `xcrun -sdk iphonesimulator swiftc -swift-version 6 -target arm64-apple-ios26.0-simulator` and run it with `xcrun simctl spawn booted`.
  - Debug logs (`RunDebugLog`): every run (saved or discarded) writes `Documents/RunLogs/<yyyy-MM-dd_HH-mm-ss>/` with `-gps.csv`, `-ticks.csv` (per-second pace math), `-events.csv` (cues, skipped cues, steps, config),
    plus `Run <yyyy-MM-dd HH-mm>.csv` (all three merged, one row per second), which the run summary's share button sends. Pull from the phone with
    `xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer --domain-identifier com.elyles.shelf --source Documents/RunLogs --destination <dir>`.
    The simulator reports `speedAccuracy` −1, so it always uses position pace.
  - Assistant actions (`RunTools.swift`): get_runs, get_run_details (id = start time in epoch seconds), get_run_plans,
    create/update/delete_run_plan, all on `RunModule.container.mainContext`. Runs are read-only on purpose (deleting one can't be undone).
    Its `assistantInstructions` tell the warden to confirm a running event without asking when get_runs shows a run that day.
    The tools are `RunModule.tools`, shared by the Assistant and the coach.
  - Coach (`Coach*.swift`): a separate Claude chat in a sheet, opened from its own row between Workouts and Voice coach. Always `claude-sonnet-5-5` (effort medium), tools = `RunModule.tools`.
    `CoachContext` builds the context sent with every request (the user's About me note from `CoachProfileView`, now, last 10 runs, saved plans) as titled sections; new context goes there.
    Chat in `Documents/run-coach-chat.json`, last 20 messages sent, no daily reset. It shares only Core code with the Assistant, never its chat or prompt.
    Uses the Anthropic key saved in the Assistant settings.
  - Simulator: no heart rate. Fake a run with `xcrun simctl location booted start --speed=3.03 <lat,lon> <lat,lon>` (3.03 m/s ≈ 5:30/km).
    `xcrun simctl openurl` shows an "Open in Shelf?" prompt you can't tap from the CLI, so call `module.handle(url)` from a temporary debug hook instead.

- `Lift` – strength workouts. Own SwiftData store (`ModelConfiguration("Lift")`): `LiftWorkout` (template: name + exercise names) and
  `LiftSession` (exercises with sets of reps × kg, 0 kg = bodyweight; lists stored as JSON like `RunPlan`). No Assistant tools yet.
  - Tabs at the bottom (`LiftTabsView`): Workouts (Resume + templates), History (finished sessions), Exercises.
  - Exercises have no record of their own: **same name = same exercise** across workouts and sessions, compared by `LiftExerciseName.key`
    (trimmed, single spaces, any case). `LiftExercises` (pure, tested) builds the list (`all`), name `suggestions`, and `rename`, which rewrites the
    name in every workout and session through `setExercises` (renaming onto an existing name merges the two; unreadable records are left alone).
    An exercise's screen is its history: every finished session that logged it, with each set. Names are offered while typing (editor chips,
    the session's Add exercise sheet) so spellings stay the same.
  - `LiftSessionView`: one row per exercise, one expanded at a time; sets are kg/reps boxes whose grey placeholders are last time's sets
    (`LiftSession.lastSets`: newest finished session with that exercise name, any case, matched row by row).
    No confirm button (the user didn't want one): a row counts once anything is typed into it, and its other empty box takes the placeholder. Counted rows are tinted green.
  - Kinds (`LiftExerciseKind`): weight × reps (default), reps only, time. Belongs to the exercise (by name key), not the workout; saved in
    `Application Support/Lift/exercise-kinds.json` via `LiftExerciseKinds.shared` (only non-default kinds are stored; `renamed` moves it with a rename).
    Picked with `LiftKindMenu` in the workout editor, the Kind row on an exercise's screen, and the segmented picker in a session's Add exercise sheet.
    A timed set is `LiftSet(weight: 0, reps: 0, seconds:)`, typed in whole seconds (the user wanted no stopwatch or m:ss for now).
    Placeholders only come from sets that fit the kind (`lastSets(for:kind:in:)`); display goes by what each set holds, so switching a kind never rewrites history.
  - A session is inserted on Start and saved on every change (typed sets only); `endDate == nil` means in progress, shown as "Resume" on the home screen.
    Finish drops exercises without sets, and with no sets at all asks to discard instead of deleting silently.

- `BVG` ("Meet") – fairest Berlin public-transport stop for 2–6 people to meet at. Swift port of the sibling `programming/bvg/` Python project
  (which still exists and works on its own; it was the reference, nothing is shared at runtime). No persistence beyond `@AppStorage("bvg.*")` inputs.
  - `BVGClient` (in Core, shared with Kieztag): `HTTPClient` calls to `v6.bvg.transport.rest` (no key). HAFAS "no route"/bad-input errors come back as 4xx/5xx with
    `isHafasError: true, isCausedByServer: false`; those mean "no connection" and are not retried (`shouldRetry` veto). 429, real 5xx and dropped connections are retried 3× with backoff.
  - Input: typing shows `/locations` suggestions (stops, addresses, POIs) under the focused field. A picked `TransitPlace` is stored on the
    `MeetStart` (saved as JSON in `bvg.people`) and resolved exactly; unpicked text falls back to the first match.
  - `MeetingStrategy`: 7 candidate-generation strategies (centroid, median, union, hub-weighted, steiner, gravity, two-pass), listed in `MeetingStrategies.all`.
  - `MeetSearch`: every search runs all strategies, scores the union of their candidates once (8 concurrent journey requests), ranks by
    (worst trip, total), and reports each strategy's best stop. Typical cost: a few hundred journey calls, ~1–2 min.
    Candidates are merged by station name before scoring (one platform per station). Scoring goes nearest-first and drops a candidate
    once one trip exceeds the `shownCount`-th best worst trip, so a strategy whose best stop is outside the top list shows "missed top" instead.

- `Kieztag` – which upcoming BSR Kieztag (bulky-waste day) is quickest to reach from one address, by BVG or on foot. Swift port of
  `programming/bvg/kieztag.py` + `bsr.py` (still work on their own; nothing shared at runtime). Inputs in `@AppStorage("kieztag.*")`.
  - `KieztagPage`: scrapes `bsr.de/meinkieztag` (one table per district, hand-edited cells) with a small tag tokenizer and NSRegularExpression
    (Python-compatible `\w`/`\b`, lookbehind). Reproduces `parse_page` exactly: checked by diffing both on the same saved page (71/71 rows equal).
    `query` must match Python's, because the geocode cache is keyed on `query|plz`; re-check that way after changing either parser.
    Last page in `Caches/kieztag-page.html` (offline fallback).
  - `KieztagGeocoder` (actor): Nominatim (structured, then free text, 1 request/s per its usage policy) then BVG's geocoder, Berlin bounds only.
    Results (found or not) cached forever in `Application Support/kieztag-geocode.json`, in `bsr.py`'s format. The bundled
    `kieztag-geocode-seed.json` is a copy of the Python cache so a fresh install locates nothing it already knows; refresh it by copying
    `programming/bvg/.cache/geocode.json` after running `bsr.py`. Network failures aren't cached (retried on the next refresh).
  - `KieztagStore`: three stages, each shown in the status section: dates, venue lookups (in the background, soonest first; results fill in as
    venues are found), commutes (6 at a time; door to door, leaving at the start time; walking wins when faster). Pull to refresh retries failed ones.
    Unlocated Kieztage are listed under "Still being located" so nothing silently goes missing from the ranking.

- `Rereleases` – older films playing in Berlin (OV/OmU) that are on the user's Letterboxd watchlist. Swift port of the sibling
  `programming/cinema_oldmovies/` Python project (still works on its own; nothing shared at runtime). Persistence: `@AppStorage("rereleases.username")`
  and the last feed in `Caches/rereleases-movies.json` (fallback when ovberlin.online is unreachable).
  - `MovieFeed`: `ovberlin.online/movies.json`, a third-party feed (~326 listings, ~half without a year). `Watchlist`: scrapes
    `letterboxd.com/<user>/watchlist/page/N/` with a browser User-Agent (RSS is behind a Cloudflare challenge), regex on `data-item-name`/`data-item-link`.
  - `TitleMatcher` reproduces `match.py` exactly (rapidfuzz `token_sort_ratio` ≥ 87, year ±, year-less listings checked against the Letterboxd year).
    Checked by diffing both on the same feed + watchlist; re-check that way after changing either. Matching runs off the main actor
    (~1 s in a debug build; the length pre-check and bit-parallel LCS are what keep it there).

- `Assistant` – Claude agent with tools (Notion tasks + warden log, calendar, mail, LoL, Tavily search). On-device port of the sibling
  `programming/claude-assistant/` Telegram bot (still there as reference; nothing shared at runtime). No server.
  - `ClaudeAgent`: on top of Core's `ClaudeClient` (raw HTTP, no Swift SDK, `anthropic-version: 2026-10-21`). A Haiku call classifies each request:
    simple → `claude-haiku-5-5` (effort low), complex → `claude-sonnet-5-5` (effort medium, `fallbacks: "default"` + beta `server-side-fallback-2026-07-01`).
    Assistant content goes back unchanged within a turn (thinking blocks included); across turns only text is kept (`AssistantStore.apiHistory`:
    today's messages, last 12), so there are never earlier thinking blocks to invalidate. Tool definitions are a static JSON string in
    `AssistantTools` with `cache_control` on the last tool (cache hit verified: ~3.9k tokens).
  - Keys live in the Keychain (`AssistantKeys`), entered in settings or pasted as a `.env` (`PasteButton`, no paste prompt).
    The Keychain needs a signed build: simulator builds with `CODE_SIGNING_ALLOWED=NO` can't save keys; build with
    `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=` to test with keys.
  - Calendar: EventKit (`CalendarTool`), full access. Event ids are `<eventIdentifier>@<start epoch>` so one occurrence of a repeating event can be found.
  - Mail: iOS doesn't expose the Mail app's accounts, so `IMAPConnection` (URLSessionStreamTask, TLS 993) + `MailClient` read Gmail (app password,
    `X-GM-RAW` search, `X-GM-THRID` threads in the `\All` mailbox) and TU Berlin (`mail.tu-berlin.de`). Read-only: EXAMINE + BODY.PEEK.
    `MailMessage` parses MIME (Latin-1 round-trip of raw bytes, multipart, base64/QP, charsets, encoded words, HTML → text).
    Sending: `compose_email` only creates an `EmailDraft` card; the user sends it through `MFMailComposeViewController` (mailto: fallback).
  - Check-in: `CheckInReminder` schedules a daily local notification with `userInfo["url"] = shelf://assistant/checkin`;
    `NotificationLinks` (Core) routes it like a link, and `ShelfRouter.show` pushes the module.
  - Chat history: `Documents/assistant-chat.json` (last 200 messages). Each reply stores the tools it ran (`ChatMessage.actions`);
    `apiHistory` prepends them as a note, otherwise Claude sees its earlier "done" with no tool calls and decides it made it up.
  - Other modules: `AssistantTools.moduleTools` collects every module's `assistantTools` (appended after the built-in tools,
    cache breakpoint on the last one), and `ClaudeAgent` appends their `assistantInstructions` to the system prompt.
    The Assistant never names another module in code.
  - To test pure-Foundation parts (MIME, IMAP, Notion) outside the app, compile those files with `swiftc` plus a `main.swift`.

- `YouTubeAudio` ("YT Audio") – saves a YouTube video's audio track as `.m4a` (stereo AAC as served, no re-encoding, no ffmpeg) to `Documents/YouTube Audio/`
  (visible in the Files app via `UIFileSharingEnabled`). Personal use only; YouTube's terms don't allow downloading, so this can never ship on the App Store.
  - Runs real yt-dlp in an embedded Python (Core's `PythonRuntime`). yt-dlp isn't bundled: `YouTubeAudioStore` downloads the release zip
    (`github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp`) to `Application Support/YouTubeAudio/yt-dlp`, and Python imports from that zip.
    "Update yt-dlp" swaps the file; the new version is used after the app restarts (Python can't unload an imported module).
  - `Python/shelf_audio.py`: `load`/`status`/`probe`/`download`, JSON string in and out. YouTube's JS challenges normally need Deno/Node as a
    subprocess, which iOS forbids; `JavaScriptCoreJCP` subclasses yt-dlp's `EJSBaseJCP` and runs the same solver script in JavaScriptCore via ctypes.
    The solver scripts ship inside the yt-dlp zip (`yt_dlp_ejs`). If yt-dlp renames that provider API, this class is what breaks.
  - To test the Python side without the app: run `shelf_audio.py` with Homebrew `python3.14 -I` on the Mac (macOS has JavaScriptCore too),
    adding its folder to `sys.path` and calling `load` with a downloaded `yt-dlp` file.

- `Spotify` ("Shuffle") – a Spotify remote with a truly random shuffle and an exact log of every play/skip. Spotify's app plays the audio
  (third-party iOS apps can't stream Spotify); Shelf picks the order and watches. Web API only, no Spotify iOS SDK. Own SwiftData store (`ModelConfiguration("Spotify")`, `SpotifyPlay`).
  - Spotify rules (2026): Premium required (Personal tier), max 5 users, only playlists the user owns/collaborates on return songs (others metadata only),
    refresh tokens die 6 months after sign-in (`invalid_grant` → signed out). Playlist fields were renamed Feb 2026 (`tracks`→`items`, `track`→`item`); `APIEntry`/`APIPlaylist` decode both.
  - Auth (`SpotifyAuth`): PKCE with the user's own Client ID (`@AppStorage("spotify.clientID")`), tokens in the Keychain. Redirect URI is
    `http://127.0.0.1:43821/callback`: custom schemes are reported rejected by Spotify and Universal Links need a paid team, so `LoopbackServer`
    (NWListener on loopback) catches the code and 302s to `shelf://spotify/signed-in`, which closes the `ASWebAuthenticationSession`.
    Simulator apps share the Mac's loopback, so the server can be tested with `curl http://127.0.0.1:43821/callback?...` from the Mac.
  - `ShuffleQueue`: uniform permutation per source, one pass through before a new one, saved per source in `Application Support/Spotify/queues.json`.
    Virtual indices (`count..<2*count` = next pass, drawn lazily). `reconcile` drops removed songs and puts new ones among the unplayed.
    Every session start (`shuffleRest`) redraws the order of the songs not yet played this pass, because songs Spotify played while Shelf was closed went unseen and would otherwise come back first, in the same order.
  - `SpotifyPlayer`: plays the first 50 as a `uris` list (Spotify shuffle and context repeat forced off), adds 10 to Spotify's queue when the last sent song plays,
    and puts the shuffle back if autoplay takes over.
    Device: this iPhone by default (the "Smartphone" device; Spotify is opened via `spotify:` if it isn't listed), or a device picked by name under Play on (`spotify.deviceName`); picking one mid-session transfers playback (`PUT /me/player`). Polls `GET /me/player` every 5 s while playing (and at the expected song end), kept alive in the
    background by `SilentAudio` (silent loop, `.mixWithOthers`). Only songs Shelf sent count as the shuffle (`SpotifyPlayer.match`, tested). After starting, samples are ignored until Shelf's first song plays (≤ 20 s), because a just-opened Spotify app first resumes its old song. A song outside the order doesn't end the session: same Spotify context = it came from Spotify's queue (counts as next), other context = switched away; either way it's logged under source `outside` (kept out of the stats). Paused 30 min → ends.
  - `PlayTracker` (pure, tested): exact skip point from the next song's progress (`change = sampleTime − newProgress`), so poll timing doesn't matter.
    Outcomes: completed (within 5 s + crossfade setting of the end), skipped, back, switched, stopped, restarted (same song back to ~0:00 after ≥ 3 s: ends the play, starts a new one; dragging back to mid-song is only `seeked`; near the end it's repeat-one = completed); flags seeked/approximate (gap > 30 s).
  - Smart Shuffle (`smart_shuffle`) and shuffle are switched off after `play` and whenever a sample shows them. Polls every 1 s in a song's first 20 s and for 10 s after any change (skips cluster there), every 4 s later, at the expected end, 10 s paused (`SpotifyPlayer.pollInterval`, tested). A forward jump of 2–20 sent songs while Spotify's shuffle was off logs the songs in between as skipped with `positionBoundMs` (heard for less than the gap between looks, shown as "under 0:01"). New `SpotifyPlay` fields need a default value (lightweight migration).
  - `SpotifySessionLog`: one CSV per session in `Documents/SpotifyLogs/` (every sample, how it was matched, commands, logged plays). Pull with `devicectl device copy from … --source Documents/SpotifyLogs`; the store is `Library/Application Support/Spotify.store` (sqlite).
  - Stats (`SpotifyStats`, pure) count only completed + skipped plays of the shuffle. A true shuffle repeats a song once per round, so the stats lead with every skip and its point, then artists (min 1 play); per-song patterns need ≥ 2 plays. History exports every play as CSV and allows deleting a wrong play. Stats/History are pushed screens, so they get `.modelContainer(SpotifyModule.container)` explicitly (a module's `rootView` container doesn't reach screens pushed onto the shell's stack).
  - **Known issue, deferred on purpose:** Run's `VoiceCoach` sets the shared audio session to `.duckOthers` and deactivates it after each cue.
    Using Run and Shuffle together can keep Spotify ducked and stop the silent loop (unlogged stretch). Fix with one audio-session coordinator in Core.

## Rules
- Modules must never import each other. Shared code goes in `Core/`.
  The one way across: a module may offer actions to the Assistant via `AppModule.assistantTools` / `assistantInstructions` (Core types only).
- No direct `URLSession` requests: use `HTTPClient` (see Networking above), with `.postSafe` for anything that isn't safe to send twice.
- Add a module: copy `Modules/Example` to `Modules/<Name>`, rename the types, add `<Name>Module()` to `ModuleRegistry.all`.
- Sibling folders in `programming/` are separate projects, not module candidates (unless the user asks, as with `bvg/` → `BVG` + `Kieztag` and `cinema_oldmovies/` → `Rereleases`).
- New files/folders under `Shelf/` are picked up automatically, but re-run `xcodegen generate` after adding them (and after any `project.yml` change).
- Saved data (see docs/development.md, "Saved data"): new fields in saved Codable types are optional, never renamed (`StoredDataTests` must keep passing
  unedited); change JSON-in-record data only through `setSteps`/`updateDetails`/`setExercises`; JSON files go through `JSONFile`; SwiftData stores open
  through `StoreOpener` with their `…SchemaV1` (non-additive model changes need a V2 + migration stage). Use `path(percentEncoded: false)` for file paths.
- Don't add capabilities that free personal teams can't sign (HealthKit, iCloud, push, …) without putting them behind a switch like `LIVE_HEART_RATE`.

## Dev workflow
Xcode may not be the active developer dir (switching needs `sudo xcode-select -s /Applications/Xcode.app`), so prefix commands with `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
tools/fetch_python.sh                  # once: embedded Python into Vendor/ (~130 MB, not committed)
xcodegen generate                      # regenerate Shelf.xcodeproj

# build for the simulator (no signing needed)
xcodebuild -project Shelf.xcodeproj -scheme Shelf \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

# run in the simulator
xcrun simctl boot "iPhone 18 Pro"      # skip if already booted
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Shelf.app
xcrun simctl launch booted com.elyles.shelf
xcrun simctl io booted screenshot /tmp/shelf.png   # quick visual check

# run the unit tests
xcodebuild test -project Shelf.xcodeproj -scheme Shelf \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO
```

Loop: edit Swift → `xcodegen generate` (only if files were added) → build → install + launch → screenshot.
To reach a screen without tapping, add a temporary env-gated hook in `ShelfApp` (`SIMCTL_CHILD_<VAR>=1 xcrun simctl launch …`) and remove it afterwards.

**Install and run things yourself; don't ask the user to do it manually in Xcode.** Build with `xcodebuild` (add `-allowProvisioningUpdates` and `-destination 'id=<UDID>'` for a real iPhone, UDID from `xcrun devicectl list devices`), then `xcrun devicectl device install app --device <UDID> <path-to-Shelf.app>` and `xcrun devicectl device process launch --device <UDID> com.elyles.shelf`.
Only hand off steps that need the physical phone or an Apple login (trusting the developer profile, Developer Mode, unlocking the phone).

Running on a real iPhone: steps are in docs/setup.md ("Put it on your iPhone"). README.md is the friendly overview with screenshots in docs/screenshots/; setup and technical details go in docs/. Free-account installs expire after 7 days. `scripts/refresh-on-iphone.sh` rebuilds and reinstalls over Wi-Fi (log `~/Library/Logs/shelf-refresh.log`); a LaunchAgent (`scripts/com.elyles.shelf-refresh.plist`, copied to `~/Library/LaunchAgents/`) runs it every Saturday 10:00 via `open -a Terminal`, because macOS blocks background jobs from reading ~/Desktop.
If Xcode is signed out of the Apple ID ("No Accounts" / "missing Xcode-Username"), the build silently reuses the old profile and the install still "succeeds", so the script checks the embedded profile's expiry and fails when < 5 days remain. The fix is the user signing in again under Xcode › Settings › Accounts.
Xcode reuses a cached profile until it expires, so the script deletes Shelf's profile from `~/Library/Developer/Xcode/UserData/Provisioning Profiles/` before building (otherwise a weekly run only renews what's left). It builds for `generic/platform=iOS` (no phone needed) and retries only the install. After an Xcode update the phone must be unlocked once so the new developer disk image can mount; locked, the install fails with CoreDeviceError 12040/10003.

On GitHub: `SvenElyes/shelfapp` (main). Run the unit tests after changing parsing, matching or Run logic.
