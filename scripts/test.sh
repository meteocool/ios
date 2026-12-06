#!/usr/bin/env bash
# Run the UI test suite on a simulator.
source "$(dirname "$0")/_common.sh"

preflight
regenerate

step "Resolving simulator"
UDID="$(booted_simulator)"

# A fresh install: the permission tests start from prompts never answered,
# which only removing the app resets for notifications.
prefix="$(cat Config/Base.xcconfig Local.xcconfig 2>/dev/null | grep '^BUNDLE_PREFIX' | tail -1 | sed 's/.*= *//' || true)"
xcrun simctl uninstall "$UDID" "$prefix.meteocool" >/dev/null 2>&1 || true

step "Testing $SCHEME"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
    -destination "id=$UDID" \
    -derivedDataPath "$BUILD_DIR/derived" \
    CODE_SIGNING_ALLOWED=NO \
    test "$@"

ok "tests passed"
