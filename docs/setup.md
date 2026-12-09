# Setting up Shelf

Everything you need to get Shelf onto your iPhone and connect the pieces that need a bit of setup.
Back to the [README](../README.md).

- [Put it on your iPhone](#put-it-on-your-iphone)
- [Assistant: keys and accounts](#assistant-keys-and-accounts)
- [Run: heart rate](#run-heart-rate)
- [Rereleases: your Letterboxd watchlist](#rereleases-your-letterboxd-watchlist)
- [Shuffle: connect Spotify](#shuffle-connect-spotify)

## Put it on your iPhone

You need a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

1. In the project folder, run `tools/fetch_python.sh` (once: downloads the ~130 MB Python that YT Audio runs on), then `xcodegen generate`, then open `Shelf.xcodeproj`.
2. **Xcode → Settings → Accounts → +** and sign in with your Apple ID. A free one is fine.
3. Plug in your iPhone, tap **Trust**, and enter your passcode.
4. On the iPhone: **Settings → Privacy & Security → Developer Mode** → on. It restarts; confirm with **Turn On**.
5. In Xcode, click the **Shelf** project in the sidebar → **Signing & Capabilities** → **Team**: pick your account.
6. At the top of Xcode, choose your iPhone as the device and press **▶** (⌘R).
7. The first time, the iPhone blocks the app: **Settings → General → VPN & Device Management** → your Apple ID → **Trust**. Press ▶ again.

With a free account the app stops opening after 7 days. Plug in your phone and press ▶ again to renew it. Your data is kept.

## Assistant: keys and accounts

The Assistant needs an [Anthropic API key](https://console.anthropic.com/). Everything else is optional: add only what you want it to use.

| What | Setting | Where to get it |
|---|---|---|
| Claude | Anthropic API key | console.anthropic.com |
| Notion tasks | Notion token, tasks database ID (and optionally a habit log database ID) | notion.so/my-integrations |
| Gmail | Gmail address + app password | myaccount.google.com → Security → 2-Step Verification → App passwords (your normal password won't work) |
| TU Berlin mail | TU address, username, password | your TU account |
| League of Legends | Riot API key + Riot ID (`Name#TAG`) | developer.riotgames.com (development keys expire every 24 hours) |
| Web search | Tavily API key | tavily.com |

Open **Assistant** and the settings appear by themselves the first time. Type the keys in, or paste them all at once
from a `.env` file:

```
ANTHROPIC_API_KEY=...
NOTION_TOKEN=...
NOTION_TASKS_DB_ID=...
GMAIL_ADDRESS=you@gmail.com
GMAIL_APP_PASSWORD=abcd efgh ijkl mnop
TU_EMAIL=you@campus.tu-berlin.de
TU_USERNAME=...
TU_PASSWORD=...
```

Copy the file on your Mac (⌘A, ⌘C); with the same Apple ID and Handoff on, the iPhone gets the clipboard too. Tap **Paste**, then **Done**.
Keys are stored in the iPhone Keychain, never in the app's code.

Then allow notifications (for the evening check-in) and, on the first calendar question, **Full Access** to calendars.

## Run: heart rate

AirPods Pro 3 heart rate can only be read through Apple's HealthKit, and **free Apple developer accounts can't use HealthKit**. So there are two ways:

- **Free account (the default):** start an **Outdoor Run in Apple's Fitness app** alongside your Shelf run.
  Afterwards, open the run in Shelf and tap **Import heart rate**. A Shortcut copies the readings into Shelf: average, max, per km and per interval.
- **Paid account:** heart rate shows live during the run and the voice coach reads it out every km.
  In `project.yml`, uncomment the two lines under "Live AirPods heart rate", then run `xcodegen generate`.

### The "Shelf Heart Rate" shortcut (once)

Open the **Shortcuts** app, tap **+**, name it exactly **Shelf Heart Rate**, and add these actions in order
(use the search bar at the bottom to find each one):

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
Import on the same day as the run: the shortcut only looks back 1 day.

## Rereleases: your Letterboxd watchlist

Type your Letterboxd username at the bottom of the Rereleases screen and tap **Done**.
Your watchlist has to be public: on letterboxd.com, **Settings → Privacy → Your Watchlist → visible to anyone**.

## Shuffle: connect Spotify

Shuffle needs **Spotify Premium** and your own free Spotify developer app (Spotify doesn't let other apps in without one). About 3 minutes, once.

1. Open [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard) and log in with your Spotify account. Accept the terms if asked.
2. Tap **Create app**. Name and description can be anything.
3. Under **Redirect URIs**, paste exactly `http://127.0.0.1:43821/callback` and tap **Add**. (The Shuffle screen has a copy button for it.)
4. Under **APIs used**, tick **Web API**. Save.
5. Open the app's **Settings** and copy the **Client ID**. There's no secret to copy.
6. In Shelf, open **Shuffle**, paste the Client ID, tap **Save**, then **Sign in** and allow access.

Good to know:
- Spotify plays the music; Shelf decides the order and logs what happens. Keep Shelf open in the background (don't swipe it away) while you listen, or that stretch isn't logged.
- Only playlists you made (and Liked Songs) can be shuffled. To shuffle someone else's playlist, copy its songs into a playlist of your own.
- Spotify signs Shelf out after 6 months; just sign in again.
- If you use crossfade in Spotify, set the same number of seconds in Shuffle's settings, so songs fading out aren't counted as skips.
