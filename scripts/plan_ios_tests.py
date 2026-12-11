#!/usr/bin/env python3
"""Build disjoint CI test shards from Xcode's flat test enumeration."""

import argparse
import json
from pathlib import Path
import re

from ci_mac_slots import with_macos_slots


MODEL_TARGET = "RoomInTheCartTests"
UI_TARGET = "RoomInTheCartUITests"
TARGETS = {MODEL_TARGET, UI_TARGET}
CORE_MAC_COUNT = 6
FULL_UI_SHARDS = 2 * CORE_MAC_COUNT
# Mean job time outside XCTest cases was 87s on main run 48478561949.
UI_JOB_OVERHEAD_SECONDS = 87
ACCESSIBILITY_AUDIT = f"{UI_TARGET}/RoomInTheCartUITests/testAutomatedAccessibilityAuditOnShopAndKnownResults"
RECOVERY_SHARD = f"ui-{FULL_UI_SHARDS + 2:02}"
RECOVERY_SELECTORS = {
    f"{UI_TARGET}/RoomInTheCartUITests/testCompactReviewRetainsBothSkipsAndInStoreDetailsDoesNotPick",
    f"{UI_TARGET}/FreeJourneyUITests/testFreeDinnerProtectedLunchShortFillRepairSettlementAndNextShop",
}
DURATIONS_PATH = Path(__file__).with_name("ios_test_durations.json")
TEST_SELECTOR = re.compile(r"[^/\s]+/[^/\s]+/[^/\s]+")


def selector(identifier):
    return identifier.removesuffix("()")


def read_identifiers(configuration, key, seen):
    cases = configuration.get(key)
    if not isinstance(cases, list):
        raise ValueError(f"Xcode enumeration must include a {key} array")
    identifiers = []
    for case in cases:
        identifier = case.get("identifier") if isinstance(case, dict) else None
        if not isinstance(identifier, str) or not TEST_SELECTOR.fullmatch(selector(identifier)):
            raise ValueError(f"Invalid Xcode test identifier in {key}: {identifier!r}")
        test_selector = selector(identifier)
        target = test_selector.split("/", 1)[0]
        if target not in TARGETS:
            raise ValueError(f"Unknown Xcode test target: {target}")
        if test_selector in seen:
            raise ValueError(f"Duplicate Xcode test selector: {test_selector}")
        seen.add(test_selector)
        identifiers.append(identifier)
    return sorted(identifiers)


def estimated_test_seconds(identifiers, durations, *, include_floors=True):
    hosted = durations["hosted_seconds"]
    local = durations["local_seconds"]
    multiplier = durations["local_multiplier"]
    default = durations["default_seconds"]
    floors = durations.get("scheduling_floor_seconds", {})
    if any(type(seconds) is not int or seconds <= 0
           for seconds in (multiplier, default, *hosted.values(), *local.values(), *floors.values())):
        raise ValueError("Test durations and the local multiplier must be positive integers")
    estimates = {}
    for identifier in identifiers:
        test_selector = selector(identifier)
        if test_selector in hosted:
            seconds = hosted[test_selector]
        elif test_selector in local:
            seconds = local[test_selector] * multiplier
        else:
            seconds = default
        estimates[identifier] = max(seconds, floors.get(test_selector, 0)) if include_floors else seconds

    return estimates


def six_mac_groups(identifiers, typical, budget, audit, recovery):
    """Balance two ordinary jobs per Mac around the dedicated audit and recovery jobs."""
    groups = [[] for _ in range(FULL_UI_SHARDS)]
    group_seconds = [0] * FULL_UI_SHARDS
    mac_seconds = [0] * CORE_MAC_COUNT
    reserved = [0] * CORE_MAC_COUNT
    # Reserve the extra jobs on separate Macs before balancing the two ordinary waves.
    mac_seconds[0] = typical[audit] + UI_JOB_OVERHEAD_SECONDS
    if recovery:
        mac_seconds[1] = sum(typical[case] for case in recovery) + UI_JOB_OVERHEAD_SECONDS
        reserved[1] = sum(budget[case] - typical[case] for case in recovery)
    regular = sorted((case for case in identifiers if case != audit),
                     key=lambda case: (-budget[case], -typical[case], case))
    for index, case in enumerate(regular):
        extra = budget[case] - typical[case]
        empty = [i for i, group in enumerate(groups) if not group]
        # Keep every named job nonempty even for a small or unusually skewed inventory.
        available = empty if len(regular) - index == len(empty) else range(FULL_UI_SHARDS)

        def priority(group):
            mac = group % CORE_MAC_COUNT
            # Spread known timeout risks between Macs, then balance their usual passing work.
            return (reserved[mac] if extra else 0, mac_seconds[mac], mac, group_seconds[group], group)

        group = min(available, key=priority)
        mac = group % CORE_MAC_COUNT
        groups[group].append(case)
        group_seconds[group] += typical[case]
        mac_seconds[mac] += typical[case]
        reserved[mac] += extra
    return [*groups, [audit]]


def make_plan(enumeration, durations, ui_shards=FULL_UI_SHARDS):
    if not isinstance(enumeration, dict) or not isinstance(enumeration.get("errors"), list):
        raise ValueError("Xcode enumeration must include an errors array")
    if enumeration["errors"]:
        raise ValueError(f"Xcode test enumeration reported errors: {enumeration['errors']!r}")
    configurations = enumeration.get("values")
    if not isinstance(configurations, list) or len(configurations) != 1:
        raise ValueError("Xcode enumeration must contain exactly one test configuration")
    configuration = configurations[0]
    if (not isinstance(configuration, dict) or not isinstance(configuration.get("testPlan"), str)
            or not configuration["testPlan"]):
        raise ValueError("Xcode test configuration is missing its test plan")

    seen = set()
    enabled = read_identifiers(configuration, "enabledTests", seen)
    disabled = read_identifiers(configuration, "disabledTests", seen)
    # StoreKit scenarios use their dedicated test plan. Every ordinary compiled
    # test must remain enabled so disabling a regression cannot make CI green.
    unexpected_disabled = [identifier for identifier in disabled
                           if not identifier.startswith(f"{MODEL_TARGET}/StoreKitScenarioTests/")]
    if unexpected_disabled:
        raise ValueError(f"Ordinary tests must not be disabled: {unexpected_disabled!r}")
    models = [identifier for identifier in enabled if identifier.startswith(f"{MODEL_TARGET}/")]
    ui_tests = [identifier for identifier in enabled if identifier.startswith(f"{UI_TARGET}/")]
    if not models or not ui_tests:
        raise ValueError("Xcode enumeration must contain enabled model and UI tests")
    if not 1 <= ui_shards <= len(ui_tests):
        raise ValueError(f"Cannot divide {len(ui_tests)} UI tests into {ui_shards} nonempty shards")

    estimates = estimated_test_seconds(ui_tests, durations)

    audit = next((case for case in ui_tests if selector(case) == ACCESSIBILITY_AUDIT), None)
    recovery = []
    if ui_shards == FULL_UI_SHARDS and audit:
        candidates = [case for case in ui_tests if selector(case) in RECOVERY_SELECTORS]
        if len(candidates) == len(RECOVERY_SELECTORS) and len(ui_tests) - len(candidates) >= ui_shards:
            recovery = candidates
            ui_tests = [case for case in ui_tests if case not in recovery]
    paired = ui_shards == FULL_UI_SHARDS and audit is not None and len(ui_tests) > ui_shards
    if paired:
        typical = estimated_test_seconds(ui_tests + recovery, durations, include_floors=False)
        lanes = six_mac_groups(ui_tests, typical, estimates, audit, recovery)
    else:
        # Long cases go first. Break ties by name and shard index for stable plans.
        lanes = [[] for _ in range(ui_shards)]
        totals = [0] * ui_shards
        for identifier in sorted(ui_tests, key=lambda name: (-estimates[name], name)):
            index = min(range(ui_shards), key=totals.__getitem__)
            lanes[index].append(identifier)
            totals[index] += estimates[identifier]

        # Split the five-viewport audit after balancing so unrelated cases keep
        # their previous simulator groups. A previously solo audit leaves a
        # vacancy: move one short case from the largest group if one can spare it.
        if audit is not None:
            previous = next(lane for lane in lanes if audit in lane)
            previous.remove(audit)
            if not previous:
                largest = max(lanes, key=len)
                if len(largest) > 1:
                    previous.append(largest.pop())
            lanes.append([audit])

    if recovery:
        lanes.append(recovery)

    shards = {"models": {"selector_file": "models.txt", "test_identifiers": models}}
    for index, identifiers in enumerate(lanes, start=1):
        if not identifiers:
            continue
        name = f"ui-{index:02d}"
        shards[name] = {
            "selector_file": f"{name}.txt",
            "test_identifiers": sorted(identifiers),
            "estimated_seconds": sum(estimates[case] for case in identifiers),
        }
        if paired:
            shards[name]["planning_lane"] = (index - 1) % CORE_MAC_COUNT
            shards[name]["typical_seconds"] = sum(typical[case] for case in identifiers)

    return {
        "include": with_macos_slots([
            {"shard": name, "expected_count": len(shard["test_identifiers"])}
            for name, shard in shards.items()
        ], ("shard",)),
        "test_plan": configuration["testPlan"],
        "disabled_tests": disabled,
        "shards": shards,
    }


def write_plan(plan, output_dir):
    output_dir.mkdir(parents=True, exist_ok=True)
    for shard in plan["shards"].values():
        contents = "".join(f"{selector(identifier)}\n" for identifier in shard["test_identifiers"])
        (output_dir / shard["selector_file"]).write_text(contents, encoding="utf-8")
    (output_dir / "manifest.json").write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--enumeration", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--ui-shards", type=int, default=FULL_UI_SHARDS)
    args = parser.parse_args()
    try:
        enumeration = json.loads(args.enumeration.read_text(encoding="utf-8"))
        durations = json.loads(DURATIONS_PATH.read_text(encoding="utf-8"))
        plan = make_plan(enumeration, durations, args.ui_shards)
        write_plan(plan, args.output_dir)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Could not plan iPhone tests: {error}\n")


if __name__ == "__main__":
    main()
