from datetime import datetime, timedelta, timezone
import unittest
from unittest.mock import Mock

from report_ci_efficiency import collect, CORE, summarize


def stamp(minute):
    return (datetime(2026, 12, 1, tzinfo=timezone.utc) + timedelta(minutes=minute)).isoformat()


def job(job_id, name, start, end, result="success", family="xcode-27"):
    return {"id": job_id, "name": name, "runner_id": 31, "labels": [family], "conclusion": result,
            "started_at": stamp(start), "completed_at": stamp(end),
            "steps": [{"name": "Set up job", "started_at": stamp(start), "completed_at": stamp(start),
                       "conclusion": "success"}]}


def record(run_id, jobs, *, attempt=1, start=0, end=60, result="success"):
    return {"run": {"id": run_id, "run_attempt": attempt, "head_sha": "f" * 40,
                    "event": "pull_request", "status": "completed", "conclusion": result,
                    "created_at": stamp(0), "run_started_at": stamp(start), "updated_at": stamp(end)}, "jobs": jobs}


def report(*attempts):
    return summarize({"repo": "sample/repo", "attempts": attempts})


class EfficiencyTests(unittest.TestCase):
    def test_nested_core_ends_before_specialists_and_paired_locales_use_one_runner_wait(self):
        prefix = "PR iOS deep checks / "
        core = [job(i, name, 1, 5) for i, name in enumerate(sorted(CORE), 1)]
        shard = job(20, "ios-tests (ui-01, 2)", 8, 15)
        producer = job(21, prefix + "Build shared LocalStoreKit test products", 2, 10)
        pair = job(22, prefix + "StoreKit en-es", 19, 42)
        for name, start, end in (("Run StoreKit scenarios", 24, 28), ("Run Spanish StoreKit scenarios", 32, 38)):
            pair["steps"].append({"name": name, "conclusion": "success", "started_at": stamp(start), "completed_at": stamp(end)})
        data = report(record(1, [*core, shard, producer, pair, job(23, "CI gate", 43, 44)], end=45))
        current = data["attempts"][0]
        self.assertEqual((current["core_minutes_from_run_creation"], current["ci_gate_minutes_from_run_creation"],
                          data["all_selected_minutes"]), (15, 44, 45))
        ui, storekit = current["consumer_waits"]
        self.assertEqual(ui["ready_to_start_minutes"], 3)
        self.assertEqual(storekit["ready_to_start_minutes"], 9)
        self.assertEqual(storekit["locales"]["es"]["start_after_runner_minutes"], 13)
        self.assertEqual(current["storekit_locales_with_step_metadata"], ["en", "es"])

    def test_queue_counts_overlapping_waits_once_and_keeps_pool_activity_separate(self):
        family = "bitrise-runner-A2"
        left = dict(job(1, "ios-tests (ui-01, 2)", 12, 22, family=family), created_at=stamp(1))
        right = dict(job(2, "ios-tests (ui-02, 3)", 15, 20, family=family), created_at=stamp(1))
        fixture = job(3, "PR fixtures / example", 3, 9, family=family)
        other = job(4, "ios-build", 1, 12, family="bitrise-runner-A1")
        pending = dict(job(5, "ios-tests (ui-03, 2)", 1, 1, family=family),
                       status="queued", conclusion=None, runner_id=0, steps=[])
        data = report(record(17, [left, right, fixture, other, pending]))
        queue = data["attempts"][0]["bitrise_ui_queue"]["bitrise-runner-a2"]
        self.assertEqual(queue["measured_ui_assignments"], 2)
        self.assertEqual(queue["currently_queued_ui_jobs"], 1)
        self.assertEqual(queue["longest_assignment_wait_minutes"], 14)
        self.assertEqual(queue["wall_minutes_waiting_for_assignment"], 14)
        self.assertEqual(queue["wall_minutes_waiting_without_observed_pool_work"], 5)
        fixture.update(status="in_progress", completed_at=None)
        live = report(record(17, [left, right, fixture]))
        self.assertIsNone(live["attempts"][0]["bitrise_ui_queue"]["bitrise-runner-a2"]
                          ["wall_minutes_waiting_without_observed_pool_work"])

    def test_legacy_siblings_and_release_nested_producer_names_do_not_cross_scopes(self):
        core = record(1, [job(1, "ios-build", 1, 6), job(2, "ios-tests (ui-01, 4)", 10, 15)])
        deep = record(2, [job(3, "Build shared LocalStoreKit test products", 5, 9),
                          job(4, "StoreKit en", 20, 24), job(5, "StoreKit es", 25, 30)])
        release = record(3, [job(6, "Core build and tests / ios-build", 5, 10),
                             job(7, "Core build and tests / ios-tests (ui-01, 4)", 15, 20),
                             job(8, "Unrelated caller / ios-tests (ui-02, 4)", 16, 22)])
        data = report(core, deep, release)
        self.assertEqual([j["ready_to_start_minutes"] for a in data["attempts"] for j in a["consumer_waits"]],
                         [4, 11, 16, 5, None])
        self.assertIsNone(data["attempts"][0]["core_minutes_from_run_creation"])
        self.assertEqual(data["attempts"][1]["storekit_locales_with_step_metadata"], [])

    def test_reruns_keep_first_failed_step_and_do_not_rebill_inherited_jobs_or_human_wait(self):
        build = dict(job(1, "ios-build", 0, 6), run_attempt=1)
        first = job(2, "ios-tests (ui-01, 8)", 8, 20, "failure")
        first["steps"].append({"name": "Exercise UI", "conclusion": "failure", "completed_at": stamp(17)})
        gate = job(3, "CI gate", 1, 2, "failure")
        initial = record(45, [build, first, gate], end=20, result="failure")
        # Actions sometimes clones the old runner record with a new job ID and current attempt.
        inherited_build = dict(build, id=93, run_attempt=2)
        retry = record(45, [inherited_build, gate, job(4, first["name"], 105, 115)], attempt=2, start=100, end=116)
        data = report(retry, initial)
        self.assertEqual(data["first_useful_failure"]["minutes"], 17)
        self.assertEqual(data["first_useful_failure"]["failed_step"], "Exercise UI")
        self.assertEqual(data["attempts"][1]["consumer_waits"][0]["ready_to_start_minutes"], 5)
        self.assertEqual(data["attempts"][1]["attempt_minutes"], 16)
        self.assertEqual(data["attempts"][1]["inherited_jobs"], 2)
        self.assertEqual(data["runner_families"]["xcode-27"]["runner_minutes"], 29)
        self.assertEqual(data["all_selected_minutes"], 116)

    def test_cancelled_run_counts_completed_work_and_excludes_unstarted_placeholder(self):
        started = job(1, "ios-build", 8, 14, family="bitrise-runner-A2")
        runnerless = dict(job(2, "ios-tests (ui-01, 4)", 0, 38, "cancelled", "bitrise-runner-A2"),
                          runner_id=0, steps=[])
        unknown = dict(runnerless, id=3, labels=["macos-15-intel"])
        skipped = dict(runnerless, id=4, conclusion="skipped")
        data = report(record(1, [started, runnerless, unknown, skipped], result="cancelled"))
        mac = data["runner_families"]["bitrise-runner-a2"]
        self.assertEqual((mac["runner_minutes"], mac["cancelled_runner_minutes"],
                          mac["cancelled_jobs_without_measured_start"]), (6, 6, 1))
        self.assertTrue(mac["lower_bound"])
        self.assertIsNone(data["runner_families"]["macos-15-intel"]["cancelled_runner_minutes"])
        self.assertIsNone(data["attempts"][0]["consumer_waits"][0]["ready_to_start_minutes"])

    def test_live_jobs_report_observed_step_lower_bound_and_unknown_completion(self):
        running = job(1, "source-checks", 10, 15)
        running["completed_at"] = running["conclusion"] = None
        running["steps"][0]["completed_at"] = stamp(12)
        item = record(1, [running])
        item["run"].update(status="in_progress", conclusion=None)
        data = report(item)
        self.assertIsNone(data["all_selected_minutes"])
        self.assertIsNone(data["all_selected_successful"])
        self.assertEqual(data["runner_families"]["xcode-27"]["runner_minutes"], 2)
        self.assertTrue(data["runner_families"]["xcode-27"]["lower_bound"])

    def test_missing_evidence_reported_by_only_failing_gate_is_visible(self):
        gate = job(11, "StoreKit build and both locales gate", 5, 6, "failure")
        signal = report(record(88, [gate], result="failure"))["first_useful_failure"]
        self.assertTrue(signal["gate_only"])
        self.assertEqual((signal["job_id"], signal["minutes"], signal["failed_step"]), (11, 6, None))

    def test_requested_runs_fetch_every_attempt_and_all_job_pages(self):
        old = record(9, [], result="failure")["run"]
        new = record(9, [], attempt=2)["run"]
        api = Mock()
        api.api.side_effect = [new, old, [{"jobs": [1]}, {"jobs": [2]}], [{"jobs": [3]}]]
        result = collect(api, "sample/repo", None, [9, 9], "pull_request")
        self.assertEqual([a["jobs"] for a in result["attempts"]], [[1, 2], [3]])
        self.assertEqual(api.api.call_args_list[-1].kwargs, {"pages": True})

    def test_rejects_incomplete_attempt_history_and_mixed_revision(self):
        with self.assertRaisesRegex(ValueError, "Missing or duplicate"):
            report(record(1, [], attempt=2))
        bad = record(2, [])
        bad["run"]["head_sha"] = "c" * 40
        with self.assertRaisesRegex(ValueError, "head SHA"):
            report(record(1, []), bad)
        with self.assertRaisesRegex(ValueError, "No selected"):
            report()


if __name__ == "__main__":
    unittest.main()
