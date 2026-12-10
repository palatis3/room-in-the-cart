import unittest
from unittest.mock import Mock

from compare_ci_run_times import compare, percentile
from test_report_ci_efficiency import job, record


def attempt(run_id, jobs, **kwargs):
    item = record(run_id, jobs, **kwargs)
    item["run"].update(workflow_id=7, name="Build and test", html_url=f"https://example.org/runs/{run_id}")
    return item


def api_for(*runs):
    responses = {}
    for item in runs:
        run = item["run"]
        root = f"actions/runs/{run['id']}"
        path = f"{root}/attempts/{run['run_attempt']}"
        responses[root] = responses[path] = run
        responses[path + "/jobs?per_page=100"] = [{"jobs": item["jobs"]}]
    return Mock(api=lambda path, **_: responses[path])


class TimingComparisonTests(unittest.TestCase):
    def test_retry_preserves_first_attempt_and_does_not_recharge_inherited_jobs(self):
        passed = job(1, "check", 0, 5)
        first = attempt(10, [passed, job(2, "test", 1, 11, "failure")], end=12, result="failure")
        retry = attempt(10, [dict(passed, id=3), job(4, "test", 21, 28)], attempt=2, start=20, end=30)
        after = attempt(20, [job(5, "test", 1, 10)], end=11)
        result = compare(api_for(first, retry, after), "sample/repo", "pull_request", [10], [20])
        before = result["pairs"][0]["before"]
        self.assertEqual((before["retries"], before["first_attempt_minutes"], before["time_to_green_minutes"],
                          before["runner_minutes"]), (1, 12, 30, 22))
        self.assertEqual([a["conclusion"] for a in before["attempts"]], ["failure", "success"])
        self.assertEqual(result["summary"]["time_to_green_minutes"]["p50"]["after"], 11)

    def test_incomplete_and_cancelled_runs_cannot_supply_success_or_exact_runner_cost(self):
        cancelled = attempt(1, [], end=4, result="cancelled")
        active = attempt(2, [], result=None)
        active["run"]["status"] = "in_progress"
        result = compare(api_for(cancelled, active), "sample/repo", "pull_request", [1], [2])
        self.assertEqual(result["pairs"][0]["before"]["first_attempt_minutes"], 4)
        self.assertTrue(result["pairs"][0]["before"]["runner_minutes_incomplete"])
        for summary in result["summary"].values():
            self.assertEqual(summary["matched_pairs"], 0)
            self.assertIsNone(summary["p90"]["after"])

    def test_mismatched_cohorts_and_duplicate_ids_are_rejected(self):
        first, second = attempt(1, []), attempt(2, [])
        with self.assertRaisesRegex(ValueError, "distinct"):
            compare(api_for(), "sample/repo", "pull_request", [1], [1])
        with self.assertRaisesRegex(ValueError, "event"):
            compare(api_for(first, second), "sample/repo", "push", [1], [2])
        second["run"]["workflow_id"] = 9
        with self.assertRaisesRegex(ValueError, "workflow"):
            compare(api_for(first, second), "sample/repo", "pull_request", [1], [2])

    def test_distribution_uses_linear_interpolation(self):
        self.assertEqual(percentile([30, 10, 20], .5), 20)
        self.assertEqual(percentile([30, 10, 20], .9), 28)


if __name__ == "__main__":
    unittest.main()
