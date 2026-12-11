#!/usr/bin/env python3
"""Choose manual Dinner diagnostics only after validating the complete compiled inventory."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import shutil

from ci_mac_slots import with_macos_slots, with_bitrise_slots
from plan_ios_fixture_tests import UI_SOURCES, fixture_job_estimates, matrix as fixture_matrix, source_inventory
from plan_ios_tests import (
    ACCESSIBILITY_AUDIT, CORE_MAC_COUNT, DURATIONS_PATH, FULL_UI_SHARDS,
    RECOVERY_SELECTORS, RECOVERY_SHARD, UI_JOB_OVERHEAD_SECONDS, make_plan, selector, write_plan,
)

DINNER = (
    'RoomInTheCartUITests/FreeJourneyUITests/testFirstPickupCanStartFromDinnersAndReviewAnEditablePattern',
    'RoomInTheCartUITests/FreeJourneyUITests/testSpanishDinnerIdeaReviewsPacksAndLeavesListEmptyAfterApproval',
)


def select_work(inventory, durations, event, scope):
    # This validates every enabled/disabled test, including cases outside Dinner.
    full = make_plan(inventory, durations)
    audit = full['shards'].get(f'ui-{FULL_UI_SHARDS + 1:02}', {})
    if [selector(case) for case in audit.get('test_identifiers', [])] != [ACCESSIBILITY_AUDIT]:
        raise ValueError(f'The compiled inventory must include the ordinary accessibility audit: {ACCESSIBILITY_AUDIT}')
    recovery = full['shards'].get(RECOVERY_SHARD, {})
    if {selector(case) for case in recovery.get('test_identifiers', [])} != RECOVERY_SELECTORS:
        raise ValueError('The compiled inventory must include both focused recovery journeys')
    if scope == 'full':
        return full, full
    if scope != 'dinner' or event != 'workflow_dispatch':
        raise ValueError('Only an explicit manual dispatch may select the dinner scope')
    identifiers = [identifier for shard in full['shards'].values()
                   for identifier in shard['test_identifiers'] if selector(identifier) in DINNER]
    if {selector(identifier) for identifier in identifiers} != set(DINNER):
        raise ValueError('Both original Dinner journeys must exist in the compiled inventory')
    shards = {'models': full['shards']['models'],
              'ui-01': {'selector_file': 'ui-01.txt', 'test_identifiers': sorted(identifiers)}}
    selected = {**full, 'scope': 'manual dinner diagnostic', 'shards': shards,
                'include': with_macos_slots([
                    {'shard': name, 'expected_count': len(shard['test_identifiers'])}
                    for name, shard in shards.items()], ('shard',))}
    return full, selected


def fixture_lane_seconds(a3_enabled):
    inventory = source_inventory(UI_SOURCES)
    weights = fixture_job_estimates(inventory)
    totals = Counter()
    for row in fixture_matrix(inventory, a3_enabled=a3_enabled)["include"]:
        lane = (row["provider"].removeprefix("bitrise-"), row["pool_slot"])
        totals[lane] += weights[row["shard"]]
    return totals


def route_paired_consumers(rows, shards, a3_enabled):
    """Submit one ordinary job per planned Mac, the two focused jobs, then the second wave."""
    by_mac = [[] for _ in range(CORE_MAC_COUNT)]
    for row in rows:
        by_mac[shards[row["shard"]]["planning_lane"]].append(row)

    def duration(row):
        return shards[row["shard"]]["typical_seconds"] + UI_JOB_OVERHEAD_SECONDS

    def order(row):
        return (-duration(row), row["shard"])

    routes = with_bitrise_slots(
        [{"mac": str(i)} for i in range(CORE_MAC_COUNT)], ("mac",),
        [sum(map(duration, group)) for group in by_mac], first_pool="A2", a3_enabled=a3_enabled)
    audit_name = f"ui-{FULL_UI_SHARDS + 1:02}"
    short_jobs = {audit_name, RECOVERY_SHARD}
    first, focused, second = [], [], []
    for group, route in zip(by_mac, routes):
        routed = [{**row, "provider": route["provider"], "pool_slot": route["pool_slot"]} for row in group]
        focused.extend(row for row in routed if row["shard"] in short_jobs)
        longer, shorter = sorted((row for row in routed if row["shard"] not in short_jobs), key=order)
        first.append(longer)
        second.append(shorter)
    # Pool labels express eligibility. Start order and physical Macs remain the runner's choice.
    return sorted(first, key=order) + focused + sorted(second, key=order)


def trial_fixture_pool_route(rows, weights, fixture_load):
    """Move at most one ordinary job. Compare pool loads under two observed/plausible capacity mixes."""
    lanes = Counter(fixture_load)
    for row in rows:
        lanes[(row["provider"].removeprefix("bitrise-"), row["pool_slot"])] += weights[row["shard"]]
    totals = Counter()
    for (pool, _), seconds in lanes.items():
        totals[pool] += seconds
    target_slot = min((slot for pool, slot in lanes if pool == "A1"),
                      key=lambda slot: (lanes["A1", slot], slot), default=0)

    # Equal capacity and the simultaneous A1/A2/A3 peaks observed on #168.
    # Neither scenario promises available machines at dispatch.
    def peak(load, capacities):
        return max(load.get(pool, 0) / slots for pool, slots in zip(("A1", "A2", "A3"), capacities))

    mixes = ((1, 1, 1), (4, 3, 5))
    before = [peak(totals, capacities) for capacities in mixes]
    # rows are longest-first; keep both dedicated jobs on their original routes.
    for index, row in enumerate(rows):
        if row["provider"] != "bitrise-A3" or row["shard"] in (f"ui-{FULL_UI_SHARDS + 1:02}", RECOVERY_SHARD):
            continue
        seconds = weights[row["shard"]]
        after = {**totals, "A1": totals["A1"] + seconds, "A3": totals["A3"] - seconds}
        if all(peak(after, capacities) < old for capacities, old in zip(mixes, before)):
            print(f'Fixture routing trial: {row["shard"]} from A3 to A1 slot {target_slot}.')
            return [*rows[:index], {**row, "provider": "bitrise-A1", "pool_slot": target_slot}, *rows[index + 1:]]
    print("Fixture routing trial: retaining the existing pool assignments.")
    return rows


def route_consumers(rows, seconds, a3_enabled, fixture_load=None, *, trial=False):
    def route(queued=None):
        return with_bitrise_slots(rows, ("shard",), seconds, first_pool="A2",
                                  a3_enabled=a3_enabled, queued_seconds=queued)

    def projected_finish(routed):
        totals = Counter(fixture_load)
        for row, weight in zip(routed, seconds):
            lane = (row["provider"].removeprefix("bitrise-"), row["pool_slot"])
            totals[lane] += weight
        return max(totals.values())

    chosen = route()
    if fixture_load:
        joint = route(fixture_load)
        before, after = projected_finish(chosen), projected_finish(joint)
        if after < before:
            chosen = joint
        print(f"Longest modeled lane including fixtures: {before}s independently, {min(before, after)}s selected.")
    # Main has no PR fixture load, but still competes for Macs. Submit long
    # jobs early on both paths. Routing never changes the selected tests.
    ordered = [row for _, row in sorted(zip(seconds, chosen), key=lambda pair: (-pair[0], pair[1]["shard"]))]
    if trial and fixture_load and a3_enabled:
        weights = {row["shard"]: duration for row, duration in zip(rows, seconds)}
        return trial_fixture_pool_route(ordered, weights, fixture_load)
    return ordered


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--plan-dir', type=Path, default=Path('.build/test-plan'))
    parser.add_argument('--github-output', type=Path, required=True)
    args = parser.parse_args()
    try:
        scope = os.environ.get('REQUESTED_IOS_SCOPE', 'full')
        full, selected = select_work(
            json.loads((args.plan_dir / 'test-enumeration.json').read_text()),
            json.loads(DURATIONS_PATH.read_text()), os.environ.get('GITHUB_EVENT_NAME', ''),
            scope)
        if json.loads((args.plan_dir / 'manifest.json').read_text()) != full:
            raise ValueError('The discovered full plan changed before scope selection')
        if selected != full:
            retained = args.plan_dir / 'full-plan'
            retained.mkdir()  # Refuse stale evidence or a second selection.
            for path in [args.plan_dir / 'manifest.json', *args.plan_dir.glob('*.txt')]:
                shutil.copyfile(path, retained / path.name)
            for path in args.plan_dir.glob('*.txt'):
                path.unlink()
            write_plan(selected, args.plan_dir)
        # The producer keeps its model work. Preserve all UI rows and balance
        # their existing estimates across enabled pools; GitHub routing remains in YAML.
        consumers = [dict(row) for row in selected['include'] if row['shard'] != 'models']
        seconds = [selected['shards'][row['shard']].get('estimated_seconds',
                   len(selected['shards'][row['shard']]['test_identifiers']) * 300) for row in consumers]
        provider = os.environ.get('IOS_PROVIDER', 'github')
        a3_enabled = os.environ.get('RITC_BITRISE_A3_ENABLED') == 'true'
        fixture_load = None
        if provider == 'github' and scope == 'full' and os.environ.get('SCHEDULE_WITH_FIXTURES') == 'true':
            fixture_load = fixture_lane_seconds(a3_enabled)
        paired = all('planning_lane' in selected['shards'][row['shard']] for row in consumers)
        if (paired and provider == 'github' and scope == 'full' and not fixture_load
                and os.environ.get('RUNNER_ENVIRONMENT') == 'self-hosted'):
            consumers = route_paired_consumers(consumers, selected['shards'], a3_enabled)
        else:
            trial = (os.environ.get('FIXTURE_POOL_TRIAL') == 'true'
                     and os.environ.get('GITHUB_EVENT_NAME') == 'pull_request'
                     and os.environ.get('RUNNER_NAME', '').startswith('vm-pool-g2-mac-m6-'))
            consumers = route_consumers(consumers, seconds, a3_enabled, fixture_load, trial=trial)
        if provider == 'circleci':
            delegated = {'ui-01', 'ui-02', 'ui-03'}
            expected = {f'ui-{i:02}' for i in range(1, FULL_UI_SHARDS + 3)}
            if scope != 'full' or {row['shard'] for row in consumers} != expected:
                raise ValueError('CircleCI requires the complete ordinary UI plan and its dedicated accessibility and recovery shards')
            consumers = [row for row in consumers if row['shard'] not in delegated]
            print('CircleCI runs ' + ', '.join(sorted(delegated)) + ' from the same full plan.')
        elif provider != 'github':
            raise ValueError(f'Unknown iOS test provider: {provider}')
        model_count = len(selected['shards']['models']['test_identifiers'])
        with args.github_output.open('a', encoding='utf-8') as output:
            print('matrix=' + json.dumps({'include': consumers}), file=output)
            print('model_count=' + str(model_count), file=output)
        print(json.dumps({'scope': selected.get('scope', 'full'),
                          'producer_model_count': model_count, 'include': consumers}))
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f'Cannot select core iOS work: {error}\n')


if __name__ == '__main__':
    main()
