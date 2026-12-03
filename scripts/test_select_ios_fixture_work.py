import copy
import json
import unittest

from plan_ios_fixture_tests import matrix
from select_ios_fixture_work import PAIR, check_job_results, select_work


class FixtureWorkSelectionTests(unittest.TestCase):
    def setUp(self):
        self.full = matrix()

    def test_default_keeps_every_group_and_both_build_profiles(self):
        for event in ("pull_request", "workflow_call", "workflow_dispatch", "push"):
            with self.subTest(event=event):
                result = select_work(event, "", self.full)
                self.assertEqual(result["matrix"], self.full)
                self.assertTrue(result["build_contributor"])
                self.assertTrue(result["build_dinner"])
                self.assertEqual(result["scope"], "full fixture suite")

    def test_every_manual_group_keeps_identity_slot_and_only_its_profile(self):
        before = copy.deepcopy(self.full)
        for row in self.full["include"]:
            with self.subTest(shard=row["shard"]):
                result = select_work("workflow_dispatch", row["shard"], self.full)
                self.assertEqual(result["matrix"], {"include": [row]})
                self.assertEqual(result["build_contributor"], row["profile"] == "contributor")
                self.assertEqual(result["build_dinner"], row["profile"] == "dinner")
                self.assertEqual(result["scope"], "targeted diagnostic")
                for profile in ("contributor", "dinner"):
                    self.assertEqual(result[f"{profile}_matrix"]["include"],
                                     [row] if row["profile"] == profile else [])
        self.assertEqual(self.full, before)

    def test_multiple_manual_groups_share_builds_and_preserve_planner_order(self):
        rows = self.full["include"]
        selected = [row for row in rows if row["profile"] == "contributor"][:2]
        for group in (selected, selected + [next(row for row in rows if row["profile"] == "dinner")]):
            request = ", ".join(row["shard"] for row in reversed(group))
            work = select_work("workflow_dispatch", request, self.full)
            self.assertEqual(work["matrix"]["include"], [row for row in rows if row in group])
            self.assertTrue(work["build_contributor"])
            self.assertEqual(work["build_dinner"], any(row["profile"] == "dinner" for row in group))

    def test_partition_preserves_every_original_row_and_slot_exactly_once(self):
        work = select_work("pull_request", "", self.full)
        parts = [row for profile in ("contributor", "dinner")
                 for row in work[f"{profile}_matrix"]["include"]]
        self.assertCountEqual(parts, self.full["include"])
        for profile in ("contributor", "dinner"):
            self.assertEqual(work[f"{profile}_matrix"]["include"],
                             [row for row in self.full["include"] if row["profile"] == profile])

    def test_non_manual_runs_cannot_narrow_coverage(self):
        shard = self.full["include"][0]["shard"]
        for event in ("pull_request", "workflow_call", "push", "", "schedule"):
            with self.subTest(event=event), self.assertRaises(ValueError):
                select_work(event, shard, self.full)

    def test_matched_diagnostic_keeps_both_members_on_the_same_profile_and_lane(self):
        for options in ({}, {"a3_enabled": True}, {"github_mac_only": True}):
            full = matrix(**options)
            control = select_work("workflow_dispatch", "", full, "pair-control")
            shared = select_work("workflow_dispatch", "", full, "pair-shared")
            self.assertFalse(control["build_dinner"] or shared["build_dinner"])
            group = control["contributor_matrix"]["include"]
            self.assertEqual([r["shard"] for r in group], list(PAIR))
            self.assertEqual([{k: v for k, v in r.items() if k != "shard"} for r in group],
                             [{k: v for k, v in group[0].items() if k != "shard"}] * 2)
            self.assertTrue(all(r["fresh_simulator"] for r in group))
            self.assertEqual(shared["contributor_matrix"]["include"], [{**group[0], "paired_shard": PAIR[1]}])
            self.assertTrue(all("paired_shard" not in r and "fresh_simulator" not in r for r in full["include"]))

    def test_pair_diagnostics_cannot_override_existing_retry_or_reusable_coverage(self):
        for event, shard, layout in (("pull_request", "", "pair-shared"), ("workflow_call", "", "pair-control"),
                                     ("workflow_dispatch", PAIR[0], "pair-shared"), ("workflow_dispatch", "", "other")):
            with self.subTest(event=event, shard=shard, layout=layout), self.assertRaises(ValueError):
                select_work(event, shard, self.full, layout)
        incomplete = {"include": [row for row in self.full["include"] if row["shard"] != PAIR[0]]}
        with self.assertRaises(ValueError):
            select_work("workflow_dispatch", "", incomplete, "pair-shared")

    def test_invalid_or_ambiguous_selection_fails_before_building(self):
        invalid = ("contributor-balanced-01,missing", "contributor-balanced-01,",
                   "contributor-balanced-01,contributor-balanced-01", "missing", "*",
                   "../contributor-balanced-01", "contributor-balanced-01\nmatrix={}", None)
        for shard in invalid:
            with self.subTest(shard=shard), self.assertRaises(ValueError):
                select_work("workflow_dispatch", shard, self.full)
        row = self.full["include"][0]
        with self.assertRaises(ValueError):
            select_work("workflow_dispatch", row["shard"], {"include": [row, row]})
        with self.assertRaises(ValueError):
            select_work("workflow_dispatch", "", {"include": []})


class FixtureJobGateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        full = matrix()
        cls.full = select_work("workflow_call", "", full)
        cls.manual = [select_work("workflow_dispatch", row["shard"], full)
                      for row in (full["include"][0], next(r for r in full["include"] if r["profile"] == "dinner"))]
        cls.pair = select_work("workflow_dispatch", "", full, "pair-shared")

    @staticmethod
    def results(work):
        jobs = {"fixture-plan": {"result": "success", "outputs": {}}}
        for profile in ("contributor", "dinner"):
            selected = work[f"build_{profile}"]
            jobs["fixture-plan"]["outputs"][f"build_{profile}"] = str(selected).lower()
            jobs["fixture-plan"]["outputs"][f"{profile}_matrix"] = json.dumps(work[f"{profile}_matrix"])
            for name in (f"build-{profile}", f"{profile}-tests"):
                jobs[name] = {"result": "success" if selected else "skipped"}
        return jobs

    def test_full_and_explicit_manual_scopes_pass_only_their_intended_jobs(self):
        for work in [self.full, *self.manual, self.pair]:
            check_job_results(self.results(work), work)
        for work in [*self.manual, self.pair]:
            with self.assertRaises(ValueError):
                check_job_results(self.results(work), self.full)
        jobs = self.results(self.full)
        # Both profiles succeeded, but the contributor matrix omitted some groups.
        jobs["fixture-plan"]["outputs"]["contributor_matrix"] = json.dumps(self.manual[0]["contributor_matrix"])
        with self.assertRaises(ValueError):
            check_job_results(jobs, self.full)

    def test_failed_cancelled_or_unexpectedly_skipped_required_job_fails(self):
        for work in [self.full, *self.manual, self.pair]:
            original = self.results(work)
            for name, job in original.items():
                for outcome in ("failure", "cancelled", "skipped", "success"):
                    if outcome == job["result"]:
                        continue
                    jobs = copy.deepcopy(original)
                    jobs[name]["result"] = outcome
                    with self.subTest(scope=work["scope"], name=name, outcome=outcome), self.assertRaises(ValueError):
                        check_job_results(jobs, work)

    def test_missing_or_invalid_selection_cannot_pass(self):
        for value in (None, True, "", "unknown", "false"):
            jobs = self.results(self.full)
            jobs["fixture-plan"]["outputs"]["build_dinner"] = value
            with self.subTest(value=value), self.assertRaises(ValueError):
                check_job_results(jobs, self.full)


if __name__ == "__main__":
    unittest.main()
