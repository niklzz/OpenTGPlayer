#!/bin/bash
# Unit, snapshot and UI tests on simulators of their own (snapshot pictures depend on the device and iOS version),
# then the forum-format check.
#   scripts/test.sh --fast          logic only, no pictures or taps: while working
#   scripts/test.sh                 run everything, before a commit: UI scenarios on two simulators beside the rest
#   scripts/test.sh OpenTGPlayerUITests   only UI scenarios
#   scripts/test.sh LibraryTests    only these tests (any -only-testing name inside OpenTGPlayerTests)
#   scripts/test.sh --record ScreenSnapshotTests/testPlaylist
#     After reviewing every failed image against its reference, update this screen and rerun normally.
# Compare build/snapshot-failures/ with Tests/OpenTGPlayerTests/__Snapshots__/.
set -euo pipefail
cd "$(dirname "$0")/.."

SIM_NAME="OpenTGPlayer Tests"
SIM_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
SIM_RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-2"   # a new iOS redraws fonts: record again when moving

record=""
fast=""
only=()
for arg in "$@"; do
    case "$arg" in
        --record) record=failed ;;
        --fast) fast=1 ;;
        OpenTGPlayerUITests|OpenTGPlayerUITests/*) only+=(-only-testing "$arg") ;;
        *) only+=(-only-testing "OpenTGPlayerTests/$arg") ;;
    esac
done
if [[ -n "$fast" && $# -gt 1 ]]; then echo "--fast goes alone." >&2; exit 2; fi

if [[ -n "$record" ]]; then
    for test in "$@"; do
        [[ "$test" == --record || "$test" == ScreenSnapshotTests/test?* ]] || {
            echo "Only named snapshot tests can be recorded." >&2
            exit 2
        }
    done
    [[ -n "${only[0]:-}" ]] || {
        echo "Review all variants first, then use: scripts/test.sh --record ScreenSnapshotTests/testName" >&2
        exit 2
    }
fi

# The simulator of this name, made on the first run.
simulator() {
    local id
    id=$(xcrun simctl list devices -j | python3 -c "
import json, sys
for runtime, devices in json.load(sys.stdin)['devices'].items():
    for d in devices:
        if d['name'] == '$1' and runtime == '$SIM_RUNTIME' and d['isAvailable']: print(d['udid']); sys.exit()")
    [ -n "$id" ] || id=$(xcrun simctl create "$1" "$SIM_TYPE" "$SIM_RUNTIME")
    echo "$id"
}

# TEST_RUNNER_X reaches the tests as X.
export TEST_RUNNER_SNAPSHOT_TESTING_RECORD="${record:-missing}" TEST_RUNNER_SNAPSHOT_ARTIFACTS="$PWD/build/snapshot-failures"
xcode() {   # action, simulator, more arguments
    local action=$1 sim=$2; shift 2
    xcodebuild "$action" -project OpenTGPlayer.xcodeproj -scheme OpenTGPlayer -destination "id=$sim" \
        -testLanguage ru -testRegion RU -derivedDataPath build/test "$@" -quiet
}

sim=$(simulator "$SIM_NAME")
xcodegen generate --quiet
rm -rf build/snapshot-failures
if [[ -n "$fast" ]]; then
    xcode test "$sim" -only-testing OpenTGPlayerTests -skip-testing OpenTGPlayerTests/ScreenSnapshotTests
elif [[ -n "${only[0]:-}" ]]; then
    xcode test "$sim" "${only[@]}"
else
    # Xcode runs one test bundle after the other, so each gets a run of its own; it hands the UI classes out to
    # copies of the second simulator. Two copies: with three the simulators' own services time out under the load.
    ui=$(simulator "$SIM_NAME UI")
    xcodebuild build-for-testing -project OpenTGPlayer.xcodeproj -scheme OpenTGPlayer -destination "id=$sim" \
        -derivedDataPath build/test -quiet
    rm -rf build/test-ui.xcresult build/test-unit.xcresult
    xcode test-without-building "$ui" -only-testing OpenTGPlayerUITests -resultBundlePath build/test-ui.xcresult \
        -parallel-testing-enabled YES -parallel-testing-worker-count 2 &
    ui_run=$!
    failed=""
    xcode test-without-building "$sim" -only-testing OpenTGPlayerTests -resultBundlePath build/test-unit.xcresult || failed=1
    wait $ui_run || failed=1
    [[ -z "$failed" ]] || exit 1
fi

swiftc OpenTGPlayer/Library/ForumFormat.swift Tests/ForumFormatCheck/main.swift -o build/forumcheck && build/forumcheck
