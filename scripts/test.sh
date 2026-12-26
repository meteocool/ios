#!/usr/bin/env bash
# Run the hosted unit tests and the UI tests on a simulator. Arguments go to xcodebuild, as
# -only-testing:meteocoolUITests/NativeMapUITests/testX does.
source "$(dirname "$0")/_common.sh"

preflight
regenerate

step "Resolving simulator"
UDID="$(booted_simulator)"
prefix="$(cat Config/Base.xcconfig Local.xcconfig 2>/dev/null | grep '^BUNDLE_PREFIX' | tail -1 | sed 's/.*= *//' || true)"

# A fresh install: the permission tests start from prompts never answered,
# which only removing the app resets for notifications.
fresh_install() {
    xcrun simctl uninstall "$UDID" "$prefix.meteocool" >/dev/null 2>&1 || true
}

run_tests() {
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
        -destination "id=$UDID" \
        -derivedDataPath "$BUILD_DIR/derived" \
        CODE_SIGNING_ALLOWED=NO \
        test "$@"
}

# The tests that allow location and notifications at the system's prompts
# (`onboardGrantingPermissions`). The others deny location there, which
# outlasts the test, so the whole suite runs these last, on a fresh install.
GRANTS=(
    meteocoolUITests/meteocoolUITests/testLiveActivitySettingReachesAPI
    meteocoolUITests/meteocoolUITests/testMutedAlertsReachAPI
    meteocoolUITests/meteocoolUITests/testNotificationPreferencesReachAPI
    meteocoolUITests/meteocoolUITests/testStormProximityIsNotInProduction
    meteocoolUITests/meteocoolUITests/testStormProximitySwitchReachesAPI
)

step "Testing $SCHEME"
fresh_install
if [ $# -gt 0 ]; then
    run_tests "$@"
else
    # Both passes run, whatever the first one's outcome.
    first=0
    run_tests "${GRANTS[@]/#/-skip-testing:}" || first=$?
    step "Testing $SCHEME: the tests that grant permissions, on a fresh install"
    fresh_install
    run_tests "${GRANTS[@]/#/-only-testing:}"
    [ "$first" -eq 0 ] || fail "tests failed in the first pass"
fi

ok "tests passed"
