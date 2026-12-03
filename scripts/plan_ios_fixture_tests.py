#!/usr/bin/env python3
"""Plan offline UI fixture jobs from their source gates and compiled XCTest inventory."""

import argparse
import json
from pathlib import Path
import re
from statistics import median


from ci_mac_slots import with_macos_slots, with_bitrise_slots
from plan_ios_tests import UI_TARGET, DURATIONS_PATH, estimated_test_seconds, read_identifiers, selector, write_plan


UI_SOURCES = Path(__file__).resolve().parents[1] / "ios" / "UITests"
PROFILES = {
    "contributor": {
        "CONTRIBUTOR_CAPTURE_UI_FIXTURE": (
            "ContributorRequestUITests",
            "HouseholdCheckUITests",
            "CorrectionPrivacyAcceptanceUITests",
            "GuardianEnrollmentUITests",
            "HistoryGrantReadUITests",
            "HouseholdDevicesUITests",
            "HouseholdRequestPackUITests",
            "ImportRecoveryUITests",
            "MeasurementUITests",
            "PaidPickupRecoveryUITests",
            "RecipeLibraryAcceptanceUITests",
            "RecordsMediaUITests",
            "RequestDuplicateComparisonUITests",
            "SharedDeliveryUITests",
            "SharedFallbackUITests",
            "SharedMealChangeUITests",
            "SharedMealCivilDateUITests",
            "SharedMealIdeaUITests",
            "SharedStoreQuoteUITests",
            "SharedFoodEditorUITests",
            "SharedOperationUndoUITests",
            "SharedRecordsUITests",
            "SharedCreatedMealUndoUITests",
            "StapleRecallUITests",
        ),
        "STOCK_REVIEW_UI_FIXTURE": ("StockReviewUITests",),
        "AWAY_CARRYOVER_UI_FIXTURE": ("DinnerAwayCarryoverUITests",),
    },
    "dinner": {"DINNER_DECISION_UI_FIXTURE": ("DinnerDecisionSheetUITests",)},
}
# These long shared-editor journeys each get a fresh hosted runner/simulator.
# Keep whole journeys intact: no retry or assertion is removed by isolation.
ISOLATED_SUITES = {"SharedMealIdeaUITests", "SharedStoreQuoteUITests", "SharedFoodEditorUITests", "SharedOperationUndoUITests", "SharedCreatedMealUndoUITests"}
# Case groups and their measured basis are recorded in docs/CI-VALIDATION.md.
DELIVERY_SHARDS = {
    "SharedDeliveryUITests-stock-and-purchase": (
        "testShopperRecordsAndCorrectsDeliveryThenReopensIt",
        "testSpanishShopperDistinguishesFractionalUsableFoodZeroAndUnknown",
        "testShopperReviewsFreezerBatchCoverageBeforeCorrectingFiveToThree",
        "testShopperConfirmsCorrectsAndClearsTheLinkedFamilyPurchase",
        "testShopperAttributesBoughtRequestToAnotherVisibleAdultAndCanClearAttribution",
        "testShopperReviewsOnlyConfirmedPlacedPurchaseForAnotherRequestAndCanUndo",
    ),
    "SharedDeliveryUITests-recovery-cook-and-closeout": (
        "testConfirmedOrderCancelAndLostReplyRecoverOnceAfterRestart",
        "testSpanishLargestTextConfirmedOrderCancelAndLostReplyRecoverOnceAfterRestart",
        "testShopperLeavesOriginalDinnerOpenAfterAnUnresolvedReplacementPreview",
        "testMissingPlacedDinnerReturnsToCurrentCoverageInBothLanguages",
        "testShopperReplacesWednesdayAfterPickupAndKeepsTuesdaysShortage",
        "testShopperSavesDatedCookCopyAndReopensRecipientSendRecord",
        "testShopperReviewsExactEditedCookWordingBeforeReadback",
        "testShopperClosesWithPendingCreditThenLinksItToTheOriginalNetCharge",
    ),
}
# Whole suites share a contributor runner; every method still runs exactly once.
# Measured suite durations and routing history are recorded in docs/CI-VALIDATION.md.
BALANCED_SUITES = {
    # The nine guardian cases took 7–10 minutes in recent GitHub runs.
    # Group 01 finished in 14 minutes while group 05 approached its 40-minute limit.
    "contributor-balanced-01": ("DinnerAwayCarryoverUITests", "GuardianEnrollmentUITests", "RequestDuplicateComparisonUITests"),
    "contributor-balanced-02": ("ContributorRequestUITests", "ImportRecoveryUITests", "HouseholdDevicesUITests"),
    "contributor-balanced-03": ("HouseholdRequestPackUITests", "HouseholdCheckUITests", "HistoryGrantReadUITests", "PaidPickupRecoveryUITests"),
    "contributor-balanced-04": ("RecipeLibraryAcceptanceUITests", "SharedMealCivilDateUITests"),
    # On the two preceding PR 76 runs, measurement and stock took 8–9 minutes in group 02.
    "contributor-balanced-05": ("CorrectionPrivacyAcceptanceUITests", "MeasurementUITests", "SharedMealChangeUITests", "StapleRecallUITests", "StockReviewUITests"),
}
LIBRARY_PRIVACY_HELPER = f"{UI_TARGET}/LibraryPrivacyUITestCase"
MICROPHONE_PROBE = f"{UI_TARGET}/FreeJourneyUITests/testNativeMicrophoneRefusalLeavesTypedCaptureReviewable"
CONDITIONAL = re.compile(r"^[ \t]*#(?:if|elseif)\s+([^\n]+)", re.MULTILINE)
FIXTURE_GATE = re.compile(r"\b[A-Z][A-Z_0-9]*_UI_FIXTURE\b")
CLASS_DECLARATION = re.compile(r"^[ \t]*(?:@?\w+[ \t]+)*class[ \t]+(\w+)", re.MULTILINE)
TEST_DECLARATION = re.compile(r"^[ \t]*(?:\w+[ \t]+)*func[ \t]+(test\w+)\s*\(", re.MULTILINE)


def source_inventory(directory):
    gates = {suite: gate for profile in PROFILES.values() for gate, suites in profile.items() for suite in suites}
    inventory = {}
    for path in sorted(directory.rglob("*.swift")):
        source = path.read_text(encoding="utf-8")
        active_gates = {gate for condition in CONDITIONAL.findall(source) for gate in FIXTURE_GATE.findall(condition)}
        if not active_gates:
            continue
        if len(active_gates) != 1 or not active_gates.issubset(gates.values()):
            raise ValueError(f"Unrecognized or mixed fixture gates in {path.name}: {sorted(active_gates)}")
        gate, = active_gates
        classes = list(CLASS_DECLARATION.finditer(source))
        for index, declaration in enumerate(classes):
            end = classes[index + 1].start() if index + 1 < len(classes) else len(source)
            methods = TEST_DECLARATION.findall(source, declaration.end(), end)
            if not methods:
                continue
            suite = declaration[1]
            if gates.get(suite) != gate:
                raise ValueError(f"Undeclared fixture suite or wrong profile: {suite} under {gate} in {path.name}")
            if suite in inventory or len(methods) != len(set(methods)):
                raise ValueError(f"Duplicate fixture suite or test method: {suite}")
            inventory[suite] = {f"{UI_TARGET}/{suite}/{method}" for method in methods}
    missing = sorted(set(gates) - set(inventory))
    if missing:
        raise ValueError(f"Declared fixture suites are missing from source: {missing}")
    return inventory


def suites_for(profile):
    return sorted(suite for suites in PROFILES[profile].values() for suite in suites)


def shard_members(profile, inventory):
    groups = {}
    balanced = BALANCED_SUITES if profile == "contributor" else {}
    assigned = {}
    for name, owners in balanced.items():
        if name in inventory or name in DELIVERY_SHARDS or not owners:
            raise ValueError(f"Invalid balanced fixture group: {name}")
        for suite in owners:
            if suite not in suites_for(profile) or suite not in inventory:
                raise ValueError(f"Balanced fixture suite is outside {profile}: {suite}")
            if suite in {"RecordsMediaUITests", "SharedDeliveryUITests"} or suite in ISOLATED_SUITES:
                raise ValueError(f"Fixture suite must remain isolated: {suite}")
            if suite in assigned:
                raise ValueError(f"Fixture suite belongs to multiple balanced groups: {suite}")
            assigned[suite] = name
    for suite in suites_for(profile):
        if suite in assigned:
            name = assigned[suite]
            owners = balanced[name]
            groups[name] = (owners, set().union(*(inventory[owner] for owner in owners)))
        elif suite == "SharedDeliveryUITests":
            assigned_methods = set()
            for name, methods in DELIVERY_SHARDS.items():
                members = {f"{UI_TARGET}/{suite}/{method}" for method in methods}
                if not members or len(members) != len(methods) or assigned_methods & members:
                    raise ValueError(f"Empty or duplicate shared delivery assignment: {name}")
                assigned_methods.update(members)
                groups[name] = ((suite,), members)
            if assigned_methods != inventory[suite]:
                raise ValueError(f"Shared delivery groups differ from source: "
                                 f"missing {sorted(inventory[suite] - assigned_methods)}, "
                                 f"extra {sorted(assigned_methods - inventory[suite])}")
        elif suite in ISOLATED_SUITES:
            for identifier in sorted(inventory[suite]):
                groups[f"{suite}-{identifier.rsplit('/', 1)[1]}"] = ((suite,), {identifier})
        else:
            # Records retains its exact standalone shard name and private upload.
            groups[suite] = ((suite,), inventory[suite])
    return groups


def fixture_job_estimates(inventory=None):
    """Occupied runner seconds, including setup. Unmeasured groups use their case estimates."""
    inventory = source_inventory(UI_SOURCES) if inventory is None else inventory
    timing_path = Path(__file__).with_name("fixtures") / "ios-fixture-job-seconds.json"
    timings = json.loads(timing_path.read_text(encoding="utf-8"))
    durations = json.loads(DURATIONS_PATH.read_text(encoding="utf-8"))
    estimates = {}
    for profile in PROFILES:
        for shard, (_, members) in shard_members(profile, inventory).items():
            samples = timings["seconds"].get(shard, [])
            if samples and (len(samples) != len(timings["run_ids"]) or
                            any(value is not None and (type(value) is not int or value <= 0) for value in samples)):
                raise ValueError(f"Invalid hosted fixture timings for {shard}")
            measured = [sample for sample in samples if sample is not None]
            estimates[shard] = (round(median(measured)) if measured
                                else sum(estimated_test_seconds(members, durations).values()))
    return estimates


def matrix(inventory=None, *, github_mac_only=False, a3_enabled=False):
    inventory = source_inventory(UI_SOURCES) if inventory is None else inventory
    estimates = fixture_job_estimates(inventory)
    groups = [{"profile": profile, "shard": shard} for profile in PROFILES
              for shard in shard_members(profile, inventory)]
    # Queue the long bookings first as well as assigning them to separate lanes.
    groups.sort(key=lambda row: (-estimates[row["shard"]], row["shard"]))
    rows = with_macos_slots(groups, ("profile", "shard"))
    if github_mac_only:
        return {"include": [{**row, "provider": "github"} for row in rows]}
    seconds = [estimates[row["shard"]] for row in rows]
    return {"include": with_bitrise_slots(rows, ("profile", "shard"), seconds, a3_enabled=a3_enabled)}


def read_enabled_identifiers(configuration, profile, seen):
    cases = configuration.get("enabledTests")
    if profile == "contributor" and isinstance(cases, list):
        # Xcode 26.3 lists this methodless base XCTestCase as a flat suite entry.
        helper = [case for case in cases if isinstance(case, dict) and case.get("identifier") == LIBRARY_PRIVACY_HELPER]
        if len(helper) > 1:
            raise ValueError(f"Duplicate Xcode test selector: {LIBRARY_PRIVACY_HELPER}")
        if helper:
            configuration = {**configuration, "enabledTests": [case for case in cases if case != helper[0]]}
    return read_identifiers(configuration, "enabledTests", seen)


def make_plan(enumeration, profile, inventory):
    if not isinstance(enumeration, dict) or enumeration.get("errors") != []:
        raise ValueError("Xcode enumeration is invalid or reported errors")
    values = enumeration.get("values")
    if not isinstance(values, list) or len(values) != 1 or not isinstance(values[0], dict):
        raise ValueError("Xcode enumeration must contain exactly one test configuration")
    configuration = values[0]
    test_plan = configuration.get("testPlan")
    if not isinstance(test_plan, str) or not test_plan:
        raise ValueError("Xcode test configuration is missing its test plan")
    seen = set()
    enabled = read_enabled_identifiers(configuration, profile, seen)
    disabled = read_identifiers(configuration, "disabledTests", seen)

    suites = suites_for(profile)
    other_suites = set(inventory) - set(suites)
    for identifier in enabled + disabled:
        test_selector = selector(identifier)
        if test_selector.startswith(LIBRARY_PRIVACY_HELPER + "/"):
            raise ValueError(f"The library privacy fixture helper must not contain test methods: {identifier}")
        target, suite, _ = test_selector.split("/")
        if test_selector == MICROPHONE_PROBE or (target == UI_TARGET and suite in other_suites):
            raise ValueError(f"Incompatible test compiled for {profile}: {identifier}")

    selected_by_suite = {}
    for suite in suites:
        prefix = f"{UI_TARGET}/{suite}/"
        selected_disabled = [identifier for identifier in disabled if identifier.startswith(prefix)]
        if selected_disabled:
            raise ValueError(f"Fixture tests must not be disabled: {selected_disabled}")
        selected = [identifier for identifier in enabled if identifier.startswith(prefix)]
        actual = {selector(identifier) for identifier in selected}
        expected = inventory[suite]
        if not selected or actual != expected:
            raise ValueError(f"Compiled fixture tests differ for {suite}. "
                             f"Missing {sorted(expected - actual)}; extra {sorted(actual - expected)}")
        selected_by_suite[suite] = selected

    shards = {}
    for shard, (owners, members) in shard_members(profile, inventory).items():
        ownership = {"suite": owners[0]} if len(owners) == 1 else {"suites": list(owners)}
        shards[shard] = {**ownership, "selector_file": f"{shard}.txt",
                         "test_identifiers": sorted(identifier for owner in owners
                                                    for identifier in selected_by_suite[owner]
                                                    if selector(identifier) in members)}
    planned = [selector(identifier) for shard in shards.values() for identifier in shard["test_identifiers"]]
    expected = set().union(*(inventory[suite] for suite in suites))
    if len(planned) != len(set(planned)) or set(planned) != expected:
        raise ValueError("Fixture groups must cover every selected method exactly once")
    return {"profile": profile, "test_plan": test_plan, "shards": shards}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("matrix", help="validate the source inventory and print the fixture journey matrix")
    conditions = commands.add_parser("conditions", help="print the Swift compilation conditions")
    conditions.add_argument("profile", choices=PROFILES)
    plan = commands.add_parser("plan", help="validate compiled tests and write exact selectors")
    plan.add_argument("profile", choices=PROFILES)
    plan.add_argument("--enumeration", type=Path, required=True)
    plan.add_argument("--output-dir", type=Path, required=True)
    try:
        args = parser.parse_args()
        if args.command == "conditions":
            print(" ".join(("DEBUG", *PROFILES[args.profile])))
        else:
            inventory = source_inventory(UI_SOURCES)
            if args.command == "matrix":
                print(json.dumps(matrix(inventory), separators=(",", ":")))
            else:
                enumeration = json.loads(args.enumeration.read_text(encoding="utf-8"))
                write_plan(make_plan(enumeration, args.profile, inventory), args.output_dir)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Could not plan iPhone fixture tests: {error}\n")


if __name__ == "__main__":
    main()
