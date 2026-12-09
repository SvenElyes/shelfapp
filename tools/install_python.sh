#!/bin/sh
# Xcode build phase: copies Python's standard library into the app and turns its
# compiled modules (.so) into signed frameworks, which is the only form iOS will load.
# Uses the helper that ships with the framework (Vendor/Python.xcframework/build/utils.sh).
set -e

# Simulator builds made with CODE_SIGNING_ALLOWED=NO have no identity; sign ad hoc instead.
if [ -z "$EXPANDED_CODE_SIGN_IDENTITY" ]; then
    export EXPANDED_CODE_SIGN_IDENTITY=-
fi

. "$PROJECT_DIR/Vendor/Python.xcframework/build/utils.sh"
install_python Vendor/Python.xcframework
