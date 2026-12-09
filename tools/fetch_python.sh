#!/bin/sh
# Downloads the embeddable Python for iOS (BeeWare's Python-Apple-support) into Vendor/.
# Needed once before building; the framework is ~130 MB, so it isn't committed.
# To move to a newer build, change TAG and re-run.
set -e
TAG=3.14-b15
VERSION=${TAG%-*}
BUILD=${TAG#*-}
DEST="$(cd "$(dirname "$0")/.." && pwd)/Vendor"

if [ -f "$DEST/Python.xcframework/.tag" ] && [ "$(cat "$DEST/Python.xcframework/.tag")" = "$TAG" ]; then
    echo "Python $TAG already in $DEST"
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
curl -fL -o "$TMP/python.tar.gz" \
    "https://github.com/beeware/Python-Apple-support/releases/download/$TAG/Python-$VERSION-iOS-support.$BUILD.tar.gz"
tar -xzf "$TMP/python.tar.gz" -C "$TMP"
mkdir -p "$DEST"
rm -rf "$DEST/Python.xcframework"
mv "$TMP/Python.xcframework" "$DEST/"
echo "$TAG" > "$DEST/Python.xcframework/.tag"
echo "Installed Python $TAG in $DEST"
