# Comparing CI run times

Pair full-suite runs by repository, workflow, event, and comparable test scope. Keep PR and main-push comparisons in separate reports. Use run IDs in the same order on both sides. Include slow, failed, cancelled, and retried runs in the selected window. Verify each pair’s scope against its test inventories and runner configuration.

From the repository root, this example compares two historical PR runs. Substitute the baseline and pilot runs for your evaluation.

```sh
python3 scripts/compare_ci_run_times.py --repo palatis3/room-in-the-cart \
  --event pull_request --before 48421604817 --after 48455841154 > pr-times.json
```

The command reads GitHub Actions metadata through an authenticated `gh`. Each JSON pair includes the head SHAs, links, status, conclusions, and retry count. For a main comparison use `--event push` and main-push run IDs.

- **First attempt** measures minutes from workflow creation to the first terminal result, including failures and cancellations. Check the first-attempt conclusions when interpreting shorter times.
- **Time to green** measures from the same creation timestamp to the first successful attempt, including time waiting for reruns. It is null until an attempt succeeds.
- **Runner minutes** sum observed occupied job intervals across all attempts, counting inherited jobs once. Incomplete observations are flagged. This metric measures occupied time across parallel runners and does not estimate a bill.
- **P50 and p90** use linear interpolation across runs. Each metric uses only pairs with measurements on both sides. The runner-minute summary also requires complete occupancy on both sides. Compare `matched_pairs` with `total_pairs` and inspect missing or failed runs before drawing conclusions. Negative percentage change means a shorter time. One pair describes a single observation.

## Evaluating a scheduling change

Record test counts and compare like-for-like runs on the same runner labels. Use the first hosted run to catch missing coverage or a badly loaded group. For a sustained speed claim, start with ten comparable runs per event and show the p50, p90, number of failed first attempts, and occupied runner-minutes alongside the coverage. For this pilot the target is a p50 reduction greater than 10% with stable tail time and first-attempt reliability. An incomplete pair or a single fast run cannot establish that result.

The website uses the same command with `--repo palatis3/room-in-the-cart-website`. Its browser checks run on Linux and should be evaluated separately from the native jobs.

## Repeated journey failures

Open the hosted result and identify the failing XCTest selector, locale, runtime, and first failing step. On the matching checkout, run `python3 scripts/run_local_ios_journeys.py --list`. For an ordinary iOS journey, use the same test selector and repeat the command on the same simulator. Each invocation saves its own log, selection, and result bundle under `.build/local-journeys/results/`.

```sh
python3 scripts/run_local_ios_journeys.py --device "$SIMULATOR_UUID" \
  RoomInTheCartUITests/FreeJourneyUITests/testSpanishDinnerIdeaReviewsPacksAndLeavesListEmptyAfterApproval
```

For fixture-only failures, use the matching fixture build and selectors from the hosted job. Compare screenshots, accessibility state, and the executed selector list between attempts. Record local passes and failures alongside the original hosted result.

Keep a PR in draft while iterating on a local reproduction. Use the existing `ci:smoke` label when a draft needs a hosted checkpoint. Mark the PR ready when the candidate is stable so the full suite qualifies the intended revision.

In the full suite, `ui-14` groups the compact grocery editor and the dinner/lunch settlement journey. A retry of this job runs both journeys from the same build. Once you have diagnosed the failure, retry its specific Actions job with `gh run rerun RUN_ID --job JOB_ID`. Compare the persisted outcomes and the failing locale between attempts.

Full PRs on the Bitrise M6 pools can move one regular simulator job from A3 to A1 while fixtures are running. The planner requires a lower modeled completion time under two capacity assumptions. The Actions variable `RITC_FIXTURE_POOL_TRIAL=false` disables the trial. Compare hosted queue delay and occupied minutes as well as time to green.

### Keyboard, runner queue and checkout investigations

The shopping-list name and pickup-facts replays verify the edited value, wait for the app’s Done button to settle above the real software keyboard, tap once, then verify dismissal and the value again. Replay the Spanish large-text basket and the English pickup-facts selectors on the same simulator when comparing a change. Keep the timeout, saved-state assertions and accessibility settings. The ordinary deferral-reminder journey still starts with entering groceries. The saved-offer reminder journey starts with a reviewed two-wrap checkout in its freshly reset, simulator-only workspace and exercises the price, placement, offer and reminder through the app.

GitHub’s ordinary simulator job streams its first named XCTest assertion failure or timeout as an annotation with a UTC timestamp. The remaining cases keep running. The raw log, result bundle, complete selector checks and final status are authoritative. Private fixture output continues to follow its existing visibility policy.

Use `report_ci_efficiency.py` on a full run and inspect each attempt’s `bitrise_ui_queue` alongside its `consumer_waits`. The wall-time fields count overlapping waits once per pool. They cover jobs with recorded assignments. Currently queued jobs are counted separately until their start is known. “Without observed pool work” means there was no observed execution for that label in this workflow attempt during the interval. Compare those exact UTC job timestamps with Bitrise provisioning and other workspace builds before widening a runner label. Review ten comparable PRs and ten main runs, separating first-pass reliability, runner-minutes, time to green and the slowest queue.
