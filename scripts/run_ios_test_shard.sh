#!/bin/bash
set -euo pipefail
: "${SIMULATOR_ID:?Select an iPhone simulator first}"
: "${TEST_SHARD:?Choose a shard from the build manifest}"
: "${EXPECTED_TEST_COUNT:?Use the count from the build matrix}"
# Verbose system capture can add minutes to a simple local layout failure.
diagnostics="${LOCAL_TEST_DIAGNOSTICS:-on-failure}"
case "$diagnostics" in
    on-failure) ;;
    never)
        if [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ]; then
            echo 'LOCAL_TEST_DIAGNOSTICS=never is for local investigations only.' >&2
            exit 2
        fi ;;
    *) echo 'LOCAL_TEST_DIAGNOSTICS must be on-failure or never.' >&2; exit 2 ;;
esac
# CircleCI kills silent steps while Xcode waits for a simulator sysdiagnose.
# The native result bundle still retains test failures and their attachments.
if [ "${CIRCLECI:-}" = true ]; then
    diagnostics=never
fi
echo "XCTest verbose diagnostics: $diagnostics"
selection=".build/test-plan/$TEST_SHARD.txt"
test -s "$selection"
test_runs=(.build/DerivedData/Build/Products/RoomInTheCart_iphonesimulator*.xctestrun)
test "${#test_runs[@]}" -eq 1
test -f "${test_runs[0]}"
selectors=()
while IFS= read -r identifier; do
    selectors+=("-only-testing:$identifier")
done < "$selection"
stream_test_output() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        python3 -u scripts/annotate_xctest_failure.py
    else
        cat
    fi
}
run_tests() {
    local bundle="$1" log="$2"
    local native_status=0 timing=.build/test-run-timing.json
    if [ "$log" = .build/Tests-retry.log ]; then timing=.build/test-run-timing-retry.json; fi
    xcodebuild -xctestrun "${test_runs[0]}" \
        -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
        -resultBundlePath "$bundle" -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 720 \
        -maximum-test-execution-time-allowance 900 -collect-test-diagnostics "$diagnostics" \
        "${selectors[@]}" test-without-building 2>&1 | tee "$log" | stream_test_output || native_status=$?
    # Record even failed native attempts before any potentially failing JSON
    # export. Timing is diagnostic; preserve the native/strict acceptance gates.
    echo 'XCTest phase: recording native timing'
    python3 scripts/report_ios_test_timing.py --test-log "$log" --output "$timing" || \
        echo 'Native timing observation unavailable; retained log remains authoritative.' >&2
    return "$native_status"
}
retryable_bootstrap_failure() {
    local log="$1"
    # Process output can interleave with the beginning of an XCTest record.
    if grep -Eq 'Test (Case|Suite) |Restarting after unexpected exit, crash, or test timeout;|: error: -\[' "$log"; then
        return 1
    fi
    if grep -Fq 'Test crashed with signal kill before establishing connection.' "$log"; then
        return 0
    fi
    # Xcode 27.1 also reports a framework stall while preparing the UI runner.
    local runner='RoomInTheCartUITests-Runner'
    local early_exit='Early unexpected exit, operation never finished bootstrapping - no restart will be attempted\.'
    local stalled_wait='-\[XCTWaiter\(StallHandling\) handleStalledWait:\]'
    local cause="Underlying Error: The test runner crashed while preparing to run tests: $runner at $stalled_wait"
    grep -Eq "^[[:blank:]]*$runner \([0-9]+\) encountered an error \($early_exit \($cause\)\)[[:blank:]]*$" "$log"
}
result=.build/Tests.xcresult
log=.build/Tests.log
test_status=0
if ! run_tests "$result" "$log"; then
    if ! retryable_bootstrap_failure "$log"; then
        test_status=1
    else
        xcrun simctl shutdown "$SIMULATOR_ID" || true
        python3 scripts/boot_ios_simulator.py "$SIMULATOR_ID"
        result=.build/Tests-retry.xcresult
        log=.build/Tests-retry.log
        run_tests "$result" "$log" || test_status=$?
    fi
fi
# Readable failed bundles are useful too. The raw result and logs are uploaded
# even if Xcode cannot export JSON after an infrastructure failure.
echo 'XCTest phase: exporting summary'
python3 scripts/export_ios_test_results.py summary --path "$result" > .build/test-summary.json
echo 'XCTest phase: exporting test details'
python3 scripts/export_ios_test_results.py tests --path "$result" > .build/test-details.json
echo 'XCTest phase: validating results and runtime warnings'
python3 scripts/check_ios_test_results.py --selectors "$selection" --expected-count "$EXPECTED_TEST_COUNT" \
    --summary .build/test-summary.json --tests .build/test-details.json --result-bundle "$result" --test-log "$log"
echo 'XCTest phase: validation finished'
exit "$test_status"
