#!/bin/bash
# Unit + snapshot tests on a simulator of their own (snapshot pictures depend on the device and iOS version),
# then the forum-format check.
#   scripts/test.sh                 run everything
#   scripts/test.sh --record        draw the snapshot pictures again (after a UI change that is meant)
#   scripts/test.sh LibraryTests    only these tests (any -only-testing name inside OpenTGPlayerTests)
# A failed snapshot leaves reference / failure / difference PNGs in build/snapshot-failures/.
set -euo pipefail
cd "$(dirname "$0")/.."

SIM_NAME="OpenTGPlayer Tests"
SIM_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
SIM_RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-2"   # a new iOS redraws fonts: record again when moving

record=""
only=()
for arg in "$@"; do
    case "$arg" in
        --record) record=all ;;
        *) only+=(-only-testing "OpenTGPlayerTests/$arg") ;;
    esac
done

sim=$(xcrun simctl list devices -j | python3 -c "
import json, sys
for runtime, devices in json.load(sys.stdin)['devices'].items():
    for d in devices:
        if d['name'] == '$SIM_NAME' and runtime == '$SIM_RUNTIME' and d['isAvailable']: print(d['udid']); sys.exit()")
[ -n "$sim" ] || sim=$(xcrun simctl create "$SIM_NAME" "$SIM_TYPE" "$SIM_RUNTIME")

xcodegen generate --quiet
rm -rf build/snapshot-failures
# TEST_RUNNER_X reaches the tests as X.
TEST_RUNNER_SNAPSHOT_TESTING_RECORD="${record:-missing}" \
TEST_RUNNER_SNAPSHOT_ARTIFACTS="$PWD/build/snapshot-failures" \
xcodebuild test -project OpenTGPlayer.xcodeproj -scheme OpenTGPlayer -destination "id=$sim" \
    -testLanguage ru -testRegion RU -derivedDataPath build/test ${only[@]+"${only[@]}"} -quiet

swiftc OpenTGPlayer/Library/ForumFormat.swift Tests/ForumFormatCheck/main.swift -o build/forumcheck && build/forumcheck
