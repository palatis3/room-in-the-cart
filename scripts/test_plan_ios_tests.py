import json
from pathlib import Path
import tempfile
import unittest

from plan_ios_tests import (
    ACCESSIBILITY_AUDIT, RECOVERY_SELECTORS, RECOVERY_SHARD, MODEL_TARGET, UI_TARGET, UI_JOB_OVERHEAD_SECONDS, make_plan, selector, write_plan,
)


MODEL = f"{MODEL_TARGET}/ModelTests/testModel()"
DISABLED = f"{MODEL_TARGET}/StoreKitScenarioTests/testLocalOffer()"
UI_TESTS = [f"{UI_TARGET}/JourneyTests/test{letter}()" for letter in "ABCDE"]
DURATIONS = {
    "hosted_seconds": {selector(UI_TESTS[0]): 100},
    "local_seconds": {selector(UI_TESTS[0]): 1, selector(UI_TESTS[1]): 20},
    "local_multiplier": 4,
    "default_seconds": 30,
}


def enumeration(enabled, disabled=(DISABLED,)):
    return {
        "errors": [],
        "values": [{
            "testPlan": "RoomInTheCart",
            "enabledTests": [{"identifier": identifier} for identifier in enabled],
            "disabledTests": [{"identifier": identifier} for identifier in disabled],
        }],
    }


class PlanIOSTests(unittest.TestCase):
    def test_every_enabled_case_appears_once_in_manifest_and_selector_files(self):
        new_ui = f"{UI_TARGET}/NewSuite/testNewCase()"
        new_model = f"{MODEL_TARGET}/NewModels/testNewCase()"
        enabled = [MODEL, new_model, *UI_TESTS, new_ui]
        plan = make_plan(enumeration(enabled), DURATIONS, 3)

        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "plan"
            write_plan(plan, output)
            manifest = json.loads((output / "manifest.json").read_text())
            self.assertEqual(manifest["include"][0], {"shard": "models", "expected_count": 2, "macos_slot": 0})
            self.assertEqual(manifest["disabled_tests"], [DISABLED])
            original_identifiers = []
            selectors = []
            for job in manifest["include"]:
                shard = manifest["shards"][job["shard"]]
                identifiers = shard["test_identifiers"]
                lines = (output / shard["selector_file"]).read_text().splitlines()
                self.assertEqual(job["expected_count"], len(lines))
                self.assertEqual(lines, [identifier[:-2] for identifier in identifiers])
                self.assertTrue(lines)
                target = MODEL_TARGET if job["shard"] == "models" else UI_TARGET
                self.assertTrue(all(line.startswith(f"{target}/") for line in lines))
                original_identifiers.extend(identifiers)
                selectors.extend(lines)

        self.assertCountEqual(original_identifiers, enabled)
        self.assertEqual(len(selectors), len(set(selectors)))

    def test_greedy_duration_balancing_is_stable_and_prefers_hosted_measurements(self):
        enabled = [MODEL, *UI_TESTS]
        plan = make_plan(enumeration(enabled), DURATIONS, 2)
        reversed_plan = make_plan(enumeration(reversed(enabled)), DURATIONS, 2)
        self.assertEqual(plan, reversed_plan)
        self.assertEqual(plan["shards"]["ui-01"]["test_identifiers"], [UI_TESTS[0], UI_TESTS[3]])
        self.assertEqual(plan["shards"]["ui-01"]["estimated_seconds"], 130)
        self.assertEqual(
            plan["shards"]["ui-02"]["test_identifiers"], [UI_TESTS[1], UI_TESTS[2], UI_TESTS[4]]
        )
        self.assertEqual(plan["shards"]["ui-02"]["estimated_seconds"], 140)

    def test_full_plan_balances_six_macs_preserves_risk_budgets_and_isolates_audit(self):
        audit = ACCESSIBILITY_AUDIT + "()"
        for size in (12, 150):
            with self.subTest(size=size):
                regular = [f"{UI_TARGET}/Suite/testCase{i:03}()" for i in range(size)]
                enabled = [MODEL, audit, *regular]
                floors = {selector(case): 720 for case in regular[:3]}
                durations = {**DURATIONS, "hosted_seconds": {ACCESSIBILITY_AUDIT: 141},
                             "scheduling_floor_seconds": floors}
                plan = make_plan(enumeration(enabled), durations)
                self.assertEqual(plan, make_plan(enumeration(reversed(enabled)), durations))
                shards = plan["shards"]
                self.assertEqual(shards["ui-13"]["test_identifiers"], [audit])
                self.assertEqual(shards["ui-13"]["planning_lane"], 0)
                self.assertCountEqual([case for shard in shards.values() for case in shard["test_identifiers"]], enabled)
                runtime = [0] * 6
                risk_macs = []
                for index in range(1, 14):
                    shard = shards[f"ui-{index:02}"]
                    cases = shard["test_identifiers"]
                    self.assertTrue(cases)
                    lane = shard["planning_lane"]
                    self.assertEqual(lane, (index - 1) % 6)
                    risk = sum(selector(c) in floors for c in cases)
                    risk_macs.extend([lane] * risk)
                    self.assertEqual(shard["estimated_seconds"], shard["typical_seconds"] + risk * (720 - 30))
                    runtime[lane] += shard["typical_seconds"] + UI_JOB_OVERHEAD_SECONDS
                self.assertEqual(len(set(risk_macs)), 3)
                if size == 150:
                    self.assertLessEqual(max(runtime) - min(runtime), durations["default_seconds"])

    def test_recovery_and_accessibility_jobs_are_independent_and_cover_each_case_once(self):
        cases = [MODEL, ACCESSIBILITY_AUDIT + "()", *(name + "()" for name in sorted(RECOVERY_SELECTORS)),
                 *(f"{UI_TARGET}/Suite/testCase{i}()" for i in range(30))]
        plan = make_plan(enumeration(cases), DURATIONS)
        shards = plan["shards"]
        self.assertCountEqual([name for group in shards.values() for name in group["test_identifiers"]], cases)
        self.assertEqual({selector(case) for case in shards[RECOVERY_SHARD]["test_identifiers"]}, RECOVERY_SELECTORS)
        self.assertEqual(shards["ui-13"]["test_identifiers"], [ACCESSIBILITY_AUDIT + "()"])
        self.assertNotEqual(shards["ui-13"]["planning_lane"], shards[RECOVERY_SHARD]["planning_lane"])
        self.assertEqual(make_plan(enumeration(reversed(cases)), DURATIONS), plan)

    def test_scheduling_floors_reserve_space_and_preserve_larger_measurements(self):
        durations = {**DURATIONS, "scheduling_floor_seconds": {
            selector(UI_TESTS[0]): 80, selector(UI_TESTS[2]): 120}}
        plan = make_plan(enumeration([MODEL, *UI_TESTS]), durations, 2)["shards"]
        self.assertEqual(plan["ui-01"]["test_identifiers"], [UI_TESTS[2], UI_TESTS[3], UI_TESTS[4]])
        self.assertEqual(plan["ui-01"]["estimated_seconds"], 180)
        self.assertEqual(plan["ui-02"]["test_identifiers"], [UI_TESTS[0], UI_TESTS[1]])
        self.assertEqual(plan["ui-02"]["estimated_seconds"], 180)
        self.assertEqual(durations["hosted_seconds"][selector(UI_TESTS[0])], 100)
        with self.assertRaisesRegex(ValueError, "positive integers"):
            make_plan(enumeration([MODEL, *UI_TESTS]), {**DURATIONS, "scheduling_floor_seconds": {
                selector(UI_TESTS[0]): 0}}, 2)

    def test_isolated_audit_keeps_other_cases_in_their_balanced_groups(self):
        audit = ACCESSIBILITY_AUDIT + "()"
        stand_in = f"{UI_TARGET}/JourneyTests/testSameWeight()"
        durations = {**DURATIONS, "hosted_seconds": {
            **DURATIONS["hosted_seconds"], ACCESSIBILITY_AUDIT: 57, selector(stand_in): 57}}
        before = make_plan(enumeration([MODEL, *UI_TESTS, stand_in]), durations, 2)
        after = make_plan(enumeration([MODEL, *UI_TESTS, audit]), durations, 2)
        self.assertEqual(after["shards"]["ui-03"], {
            "selector_file": "ui-03.txt", "test_identifiers": [audit], "estimated_seconds": 57})
        for name, old in before["shards"].items():
            expected_cases = [case for case in old["test_identifiers"] if case != stand_in]
            self.assertEqual(after["shards"][name]["test_identifiers"], expected_cases)
            if name != "models":
                expected_seconds = old["estimated_seconds"] - (57 if stand_in in old["test_identifiers"] else 0)
                self.assertEqual(after["shards"][name]["estimated_seconds"], expected_seconds)
        with self.assertRaisesRegex(ValueError, "Duplicate Xcode test selector"):
            make_plan(enumeration([MODEL, *UI_TESTS, audit, ACCESSIBILITY_AUDIT]), durations, 2)

    def test_solo_audit_fills_its_previous_group_only_if_another_case_can_move(self):
        durations = {**DURATIONS, "hosted_seconds": {ACCESSIBILITY_AUDIT: 1000}}
        for general, capacity, expected_counts in (
            ([], 1, {"ui-02": 1}),
            (UI_TESTS[:1], 2, {"ui-02": 1, "ui-03": 1}),
            (UI_TESTS[:3], 2, {"ui-01": 1, "ui-02": 2, "ui-03": 1}),
        ):
            with self.subTest(general=general):
                plan = make_plan(enumeration([MODEL, ACCESSIBILITY_AUDIT, *general]), durations, capacity)
                self.assertEqual({r["shard"]: r["expected_count"] for r in plan["include"]
                                  if r["shard"] != "models"}, expected_counts)
                audit_group = plan["shards"][f"ui-{capacity + 1:02d}"]
                self.assertEqual(audit_group["test_identifiers"], [ACCESSIBILITY_AUDIT])
                self.assertCountEqual([case for shard in plan["shards"].values()
                                       for case in shard["test_identifiers"]], [MODEL, ACCESSIBILITY_AUDIT, *general])

    def test_rejects_duplicate_selectors_including_after_normalization(self):
        for source in (
            enumeration([MODEL, UI_TESTS[0], UI_TESTS[0]]),
            enumeration([MODEL, UI_TESTS[0], selector(UI_TESTS[0])]),
            enumeration([MODEL, UI_TESTS[0]], [UI_TESTS[0]]),
        ):
            with self.subTest(source=source):
                with self.assertRaisesRegex(ValueError, "Duplicate Xcode test selector"):
                    make_plan(source, DURATIONS, 1)

    def test_rejects_invalid_or_incomplete_enumeration(self):
        source = enumeration([MODEL, UI_TESTS[0]])
        invalid = (
            ({**source, "errors": ["enumeration failed"]}, "reported errors"),
            ({**source, "values": source["values"] * 2}, "exactly one test configuration"),
            (enumeration([]), "enabled model and UI tests"),
            (enumeration([MODEL]), "enabled model and UI tests"),
            (enumeration([UI_TESTS[0]]), "enabled model and UI tests"),
            (enumeration([MODEL, "OtherTarget/Suite/testCase()"]), "Unknown Xcode test target"),
            (enumeration([MODEL, f"{UI_TARGET}/Suite"]), "Invalid Xcode test identifier"),
        )
        for data, message in invalid:
            with self.subTest(message=message):
                with self.assertRaisesRegex(ValueError, message):
                    make_plan(data, DURATIONS, 1)
        with self.assertRaisesRegex(ValueError, "2 nonempty shards"):
            make_plan(source, DURATIONS, 2)

    def test_rejects_invalid_duration_data(self):
        with self.assertRaisesRegex(ValueError, "positive integers"):
            make_plan(enumeration([MODEL, UI_TESTS[0]]), {**DURATIONS, "default_seconds": 0}, 1)

    def test_rejects_disabled_ordinary_tests_even_when_enabled_counts_still_look_valid(self):
        for disabled in (f"{MODEL_TARGET}/ModelTests/testHiddenRegression()", UI_TESTS[1],
                         f"{MODEL_TARGET}/StoreKitScenarioTestsLookalike/testHiddenRegression()"):
            with self.subTest(disabled=disabled):
                with self.assertRaisesRegex(ValueError, "Ordinary tests must not be disabled"):
                    make_plan(enumeration([MODEL, UI_TESTS[0]], [DISABLED, disabled]), DURATIONS, 1)


if __name__ == "__main__":
    unittest.main()
