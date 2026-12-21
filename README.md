# Shelf

**One iPhone app for the little things I actually use every day.**

Shelf is a personal toolbox: a home screen of small, focused apps (I call them modules) that live side by side in one place.
A running coach in your ears, a gym log, a way to find the fairest place to meet friends in Berlin, the nearest bulky-waste day,
a heads-up when an old film on your watchlist hits the big screen, a Spotify shuffle that's actually random,
and a Claude assistant that knows your calendar, tasks and mail.

<p align="center">
  <img src="docs/screenshots/home.png" width="230" alt="Shelf home screen">
  <img src="docs/screenshots/run.png" width="230" alt="Run">
  <img src="docs/screenshots/assistant.png" width="230" alt="Assistant">
</p>

## What's on the shelf

### 🏃 Run
GPS run tracking with a voice coach in your AirPods.
Go for a free run with a target pace, or build workouts like *6 × 800 m at 5:30 with 2 min rest* and let the coach
talk you through every step. It stays quiet in between and only speaks at a kilometer or a step change:
"Kilometer 3, 5:08, 8 seconds slow" or "Done, 3:58, on pace. Rest, 2 minutes."
Afterwards you get a route map, km splits and heart rate. There's even a Claude running coach to chat with,
who sees your history and can plan next week's intervals for you.

### 🏋️ Lift
A no-fuss gym log. Make a workout once ("Push day": bench, overhead press, dips), start it, and type your sets.
Last time's numbers show up in grey, so you always know what to beat.
Exercises can be weight × reps, reps only (pull-ups) or timed in seconds (planks).
An exercise is the same in every workout it's in, so the Exercises tab shows each one's full history: every session, every set.

### 🚇 Meet
Two to six friends, all over Berlin: where should you meet?
Meet tries seven different strategies, checks the real BVG journey time for everyone,
and suggests the stop where nobody's trip is unfairly long.

### 🛋️ Kieztag
Berlin's BSR holds Kieztage: a truck parks in a neighbourhood for an afternoon and takes your old furniture and junk for free.
Enter your address and Kieztag lists the upcoming ones, sorted by how quickly you can get there by BVG or on foot.

### 🎬 Rereleases
Older films on your Letterboxd watchlist that are playing in Berlin cinemas this week, in the original language.
Never miss *In the Mood for Love* on the big screen again.

### 🔀 Shuffle
Spotify's shuffle isn't random. This one is: every song in a playlist plays once, in a truly random order, before anything repeats.
Spotify still does the playing; Shelf picks the order and logs every song you finish or skip, down to the second you skipped it,
so you can see which songs you always skip.

### 🎵 YT Audio
Paste a YouTube link and get the audio as an `.m4a` in the Files app, ready for offline listening.
It runs the real [yt-dlp](https://github.com/yt-dlp/yt-dlp) inside the app and updates it with one tap.
For personal use only: YouTube's terms don't allow downloading, which is also why this could never be on the App Store.

### ✨ Assistant
A Claude assistant for your day: "What's on today?", "Move the thesis task to Friday", "Any important unread mail?".
It works with your calendar, Notion tasks, Gmail and university mail, your runs, and the web.
It drafts emails for you to review and send, and checks in every evening to see how the day went.
Everything runs on the phone, with no server in between.

<p align="center">
  <img src="docs/screenshots/lift.png" width="230" alt="Lift">
  <img src="docs/screenshots/meet.png" width="230" alt="Meet">
</p>

## Try it

Shelf needs iOS 26 or newer and a Mac with Xcode. A free Apple ID is enough to put it on your own iPhone.

👉 **[Setup guide](docs/setup.md)**: installing on your iPhone, adding your keys for the Assistant, heart rate for runs, your Letterboxd watchlist, and connecting Spotify.

## Build your own module

Every module is a self-contained folder, so adding your own idea takes a copy and a rename.
See **[docs/development.md](docs/development.md)** for how it's put together, how to add a module, and how to run the tests.
