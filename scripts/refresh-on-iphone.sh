#!/bin/zsh
# Rebuilds Shelf and reinstalls it on the iPhone over Wi-Fi, so the free
# Personal Team signature (7 days) never runs out. App data is kept.
# Run by hand:  ./scripts/refresh-on-iphone.sh
# Log:          ~/Library/Logs/shelf-refresh.log

set -uo pipefail
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

PROJECT="/Users/elyles/Desktop/programming/Shelf/Shelf.xcodeproj"
SCHEME="Shelf"
BUNDLE_ID="com.elyles.shelf"
DEVICE_ID="00008120-000268A0367B601E"   # "Elyes iphone"
BUILD_DIR="$HOME/Library/Caches/shelf-refresh"
APP="$BUILD_DIR/Build/Products/Debug-iphoneos/Shelf.app"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
LOG="$HOME/Library/Logs/shelf-refresh.log"
ATTEMPTS=${ATTEMPTS:-6}          # how many install tries if the phone isn't reachable
WAIT_MINUTES=30      # pause between tries

exec >>"$LOG" 2>&1
echo "=== $(date) ==="

notify() { /usr/bin/osascript -e "display notification \"$1\" with title \"Shelf refresh\""; }

# Make sure the generated project matches the files on disk.
(cd "${PROJECT:h}" && /opt/homebrew/bin/xcodegen generate --quiet) || { notify "xcodegen failed ❌"; exit 1; }

# Xcode keeps reusing a cached profile until it expires, so a weekly rebuild
# would only add the days that profile has left. Remove Shelf's cached profile
# so the build fetches a fresh 7-day one.
for f in "$PROFILES"/*.mobileprovision(N); do
  id=$(/usr/bin/security cms -D -i "$f" 2>/dev/null | /usr/bin/plutil -extract Entitlements.application-identifier raw - 2>/dev/null)
  [[ $id == *".$BUNDLE_ID" ]] && { echo "Removing cached profile ${f:t}"; rm -f "$f"; }
done

# Build for "any iPhone": the phone isn't needed (or woken) until the install.
if ! /usr/bin/xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Debug \
       -destination "generic/platform=iOS" -derivedDataPath "$BUILD_DIR" \
       -allowProvisioningUpdates build -quiet; then
  notify "Build failed ❌ (see ~/Library/Logs/shelf-refresh.log)"
  exit 1
fi

# A signed-out Xcode silently reuses the old profile, so check it really is fresh.
EXPIRES=$(/usr/bin/security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null \
          | /usr/bin/plutil -extract ExpirationDate raw - 2>/dev/null)
DAYS_LEFT=$(( ($(/bin/date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$EXPIRES" +%s 2>/dev/null || echo 0) - $(/bin/date +%s)) / 86400 ))
echo "Profile expires $EXPIRES ($DAYS_LEFT days left)"
if (( DAYS_LEFT < 5 )); then
  notify "Profile not renewed ❌ Open Xcode › Settings › Accounts and sign in"
  exit 1
fi

for i in $(seq 1 $ATTEMPTS); do
  echo "Install attempt $i/$ATTEMPTS"
  if /usr/bin/xcrun devicectl device install app --device "$DEVICE_ID" "$APP"; then
    echo "OK"
    notify "Shelf reinstalled on iPhone ✅ (good until ${EXPIRES%%T*})"
    exit 0
  fi
  if (( i == 1 )); then
    # Usually: after an Xcode update the phone must be unlocked once.
    notify "Unlock your iPhone so Shelf can be reinstalled 🔓"
  fi
  echo "Failed, retrying in $WAIT_MINUTES min"
  [[ $i -lt $ATTEMPTS ]] && sleep $((WAIT_MINUTES * 60))
done

notify "Couldn't install on the iPhone ❌ (see ~/Library/Logs/shelf-refresh.log)"
exit 1
