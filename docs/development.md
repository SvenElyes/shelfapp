# Developing Shelf

Back to the [README](../README.md).

## Build and test

1. Install Xcode, then `sudo xcode-select -s /Applications/Xcode.app`
2. `tools/fetch_python.sh` (once: downloads the embedded Python into the gitignored `Vendor/`; the build fails without it)
3. `brew install xcodegen && xcodegen generate && open Shelf.xcodeproj`

The `.xcodeproj` is generated from `project.yml` and not committed. Re-run `xcodegen generate` after adding files.

Run the unit tests from Xcode (⌘U) or the command line:

```sh
xcodebuild test -project Shelf.xcodeproj -scheme Shelf \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO
```

## Layout

- `Shelf/Core/`: the module protocol, the registry, and code shared between modules (Claude client, Keychain, chat views,
  the BVG client, and an embedded Python 3.14 that runs `.py` files bundled under `Shelf/`).
- `Shelf/Modules/<Name>/`: one folder per feature. Modules never import each other; a module can offer actions to the Assistant through Core.
- `ShelfTests/`: unit tests (Swift Testing).
- `project.yml`: XcodeGen spec.

## Add a module

1. Copy `Modules/Example` to `Modules/<Name>` and rename the types.
2. Add `<Name>Module()` to `ModuleRegistry.all`.
3. Optional: let the Assistant use it by adding `assistantTools` (see `Modules/Run/RunTools.swift`).

## How some things work

- **Run** keeps tracking with the screen locked (background location and audio). Distance is measured between averages of the last
  5 GPS positions, which removes the jitter that inflated raw GPS distance by about 5%. Every run also saves its raw GPS, pace
  and voice data as CSV, shareable from the run's summary.
- **Meet** runs 7 strategies for picking candidate stops (centroid, median, union, hub-weighted, Steiner, gravity, two-pass),
  then checks the real journey time from every person to every candidate with the free [BVG API](https://v6.bvg.transport.rest).
  Stops are ranked by the longest trip anyone has, then by total travel time.
- **Kieztag** reads the dates from [bsr.de/meinkieztag](https://www.bsr.de/meinkieztag), finds each venue with OpenStreetMap's Nominatim
  (falling back to BVG's geocoder) and caches it for good, then checks the door-to-door BVG trip and the walk; the faster one counts.
- **Shuffle** uses the Spotify Web API with your own developer app (PKCE sign-in, no secret). The order is a fresh uniform shuffle per pass
  through a playlist. Shelf polls the player and works out the exact second of each skip from where the next song starts, and a silent audio loop keeps it running in the background.
- **YT Audio** downloads the latest yt-dlp on first use and runs it in the embedded Python. YouTube's JavaScript challenges, which normally
  need Node or Deno, are solved in JavaScriptCore instead. The audio is saved as served, with no re-encoding.
- **Rereleases** matches cinema listings from [ovberlin.online](https://ovberlin.online) to your Letterboxd watchlist with fuzzy title matching
  (token-sorted similarity ≥ 87, with the release year as a tiebreaker).
- **Assistant** talks to the Claude API directly from the phone, with no server. Mail is read over IMAP (read-only); sending always goes
  through the iOS mail sheet so you confirm every email. Simple requests go to a fast model, complex ones to a stronger one.
