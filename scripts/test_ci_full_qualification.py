from copy import deepcopy
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler
from zipfile import ZipFile

import ci_full_qualification as ci


class FullQualificationTests(unittest.TestCase):
    def setUp(self):
        self.candidate = {"pr": 42, "tree": "a" * 40,
                          "base": {"repo": "owner/app", "ref": "main", "sha": "b" * 40},
                          "head": {"repo": "fork/app", "ref": "feature", "sha": "c" * 40}}
        self.run = {"id": 444, "run_number": 33, "run_attempt": 2, "path": ".github/workflows/ci.yml",
                    "event": "pull_request", "display_title": "Build and test · full suite (PR #42)", "head_branch": "feature",
                    "head_sha": "c" * 40, "head_repository": {"full_name": "fork/app"},
                    "repository": {"full_name": "owner/app"}, "pull_requests": [],
                    "created_at": "2026-11-05T12:00:10Z", "status": "completed", "conclusion": "success"}
        self.ready = {"id": 55, "event": "ready_for_review", "created_at": "2026-11-05T12:00:00Z"}
        self.gate = {"name": "CI gate", "run_attempt": 2, "run_id": 444,
                     "status": "completed", "conclusion": "success",
                     "steps": [{"name": name, "conclusion": "success"}
                               for name in ("Record full PR qualification", "Upload full PR qualification")]}
        self.api = Mock()
        self.runs = [self.run]
        self.events = [self.ready]
        self.api.json.side_effect = self.get
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        # Override the output only within this test; the ZIP keeps its production filename.
        receipt_patch = patch.object(ci, "RECEIPT", Path(self.tmp.name) / ci.RECEIPT.name)
        receipt_patch.start()
        self.addCleanup(receipt_patch.stop)
        environment = patch.dict(os.environ, {"GITHUB_RUN_ID": "444", "GITHUB_RUN_ATTEMPT": "2"})
        environment.start()
        self.addCleanup(environment.stop)
        self.time = 0
        self.live_check = Mock()

    def get(self, path):
        if path == "actions/runs/444":
            return self.run
        if path == "issues/42/events?per_page=100&page=1":
            return self.events
        if path == "actions/runs/444/attempts/2/jobs?per_page=15&page=1":
            return {"jobs": [{"name": "native tests"}] * 15, "total_count": 16}
        if path == "actions/runs/444/attempts/2/jobs?per_page=15&page=2":
            return {"jobs": [self.gate], "total_count": 16}
        if path == "actions/runs/444/artifacts?name=ci-full-qualification-444-2&per_page=2":
            return {"artifacts": [self.artifact], "total_count": 1}
        if path == f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={'c' * 40}&per_page=100&page=1":
            return {"workflow_runs": self.runs, "total_count": len(self.runs)}
        if path == "pulls/42":
            return {"state": "open", "draft": False}
        self.fail(f"Unexpected endpoint {path}")

    def record(self, action="synchronize", updated="2026-11-05T11:00:00Z"):
        ci.record_full(self.api, self.candidate, "d" * 40, {"action": action, "pull_request": {"updated_at": updated}})
        return json.loads(ci.RECEIPT.read_text())

    def upload(self, receipt, filename=None):
        archive = BytesIO()
        with ZipFile(archive, "w") as zipped:
            zipped.writestr(filename or ci.RECEIPT.name, json.dumps(receipt))
        data = archive.getvalue()
        self.artifact = {"id": 60, "name": "ci-full-qualification-444-2", "expired": False,
                         "size_in_bytes": len(data), "digest": "sha256:" + hashlib.sha256(data).hexdigest()}
        self.api.read.side_effect = lambda path, limit: data if (path, limit) == (
            "actions/artifacts/60/zip", ci.ZIP_LIMIT) else self.fail(path)

    def advance(self, delta):
        self.time += delta

    def verify(self, sleep=None):
        ci.verify_metadata(self.api, self.candidate, self.live_check,
                           now=lambda: self.time, sleep=sleep or self.advance)

    def test_record_new_ready_or_synchronize_and_reject_previous_cycle_rerun(self):
        self.assertEqual(self.record()["attempt"], 2)  # Synchronize need not refresh updated_at.
        self.run["created_at"] = self.ready["created_at"]
        self.assertEqual(self.record("ready_for_review", self.ready["created_at"])["cycle"]["id"], 55)
        with self.assertRaisesRegex(ValueError, "ambiguously"):
            self.record("synchronize", self.ready["created_at"])
        self.events.append({**self.ready, "id": 56, "created_at": "2026-11-06T12:00:00Z"})
        with self.assertRaisesRegex(ValueError, "predates"):
            self.record("ready_for_review", self.ready["created_at"])

    def test_reuses_a_full_attempt_for_a_regenerated_merge_tree_even_with_empty_fork_pr_links(self):
        self.upload(self.record())
        self.runs.append({**self.run, "id": 445, "run_number": 34, "display_title": "Build and test · PR metadata"})
        self.events.append({"id": 57, "event": "labeled", "created_at": "2026-11-06T12:00:00Z"})
        self.verify()
        self.assertEqual(self.live_check.call_count, 2)
        self.assertEqual(self.time, 0)

    def test_delayed_lifecycle_webhook_cannot_claim_a_later_ready_transition(self):
        for action in ("ready_for_review", "reopened", "edited", "opened"):
            with self.subTest(action=action), self.assertRaisesRegex(ValueError, "current PR cycle"):
                self.record(action=action, updated="2026-11-05T11:59:59Z")
        self.assertEqual(self.record(action="ready_for_review", updated=self.ready["created_at"])["cycle"]["id"], 55)
        self.assertEqual(self.record(action="synchronize", updated="2026-11-05T11:59:59Z")["cycle"]["id"], 55)

    def test_selects_own_pr_when_two_targets_share_an_unassociated_fork_head(self):
        self.upload(self.record())
        other = {**self.run, "id": 445, "run_number": 34, "display_title": "Build and test · full suite (PR #43)"}
        self.runs.append(other)
        for status, conclusion in (("in_progress", None), ("completed", "failure"), ("completed", "success")):
            with self.subTest(status=status, conclusion=conclusion):
                other.update(status=status, conclusion=conclusion)
                self.verify()
                self.assertEqual(self.time, 0)
        with patch.dict(self.run, {"display_title": other["display_title"]}), self.assertRaises(ValueError):
            self.record()

    def test_never_carries_a_receipt_across_a_new_cycle_or_changed_candidate(self):
        receipt = self.record()
        cycle = ci.lifecycle(self.api, 42)
        for key, change in (("pr", 99), ("tree", "0" * 40), ("head", {**self.candidate["head"], "repo": "other/app"}),
                            ("base", {**self.candidate["base"], "ref": "release"})):
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "receipt differs"):
                self.upload({**receipt, "candidate": {**self.candidate, key: change}})
                ci.verify_receipt(self.api, self.run, self.candidate, cycle)
        for key, change in (("cycle", None), ("run_id", 445), ("attempt", 1), ("merge", "invalid")):
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "receipt differs"):
                self.upload({**receipt, key: change})
                ci.verify_receipt(self.api, self.run, self.candidate, cycle)
        self.upload(receipt)
        self.events.extend([{**self.ready, "id": 70, "event": "convert_to_draft", "created_at": "2026-11-06T11:00:00Z"},
                            {**self.ready, "id": 71, "created_at": "2026-11-06T12:00:00Z"}])
        with self.assertRaisesRegex(ValueError, "receipt differs"):
            self.verify()

    def test_rejects_wrong_attempt_step_artifact_digest_and_zip(self):
        receipt = self.record()
        self.upload(receipt)
        cycle = ci.lifecycle(self.api, 42)
        for overrides in ({"name": "PR metadata checks"}, {"run_attempt": 1}, {"conclusion": "failure"},
                          {"steps": [{**step, "conclusion": "skipped"} for step in self.gate["steps"]]}):
            with self.subTest(overrides=overrides), patch.dict(self.gate, overrides), self.assertRaises(ValueError):
                ci.verify_receipt(self.api, self.run, self.candidate, cycle)
        for overrides in ({"expired": True}, {"size_in_bytes": ci.ZIP_LIMIT + 1}, {"digest": "sha256:incorrect"},
                          {"name": "ci-full-qualification-444-1"}):
            with self.subTest(overrides=overrides), patch.dict(self.artifact, overrides), self.assertRaises(ValueError):
                ci.verify_receipt(self.api, self.run, self.candidate, cycle)
        self.upload(receipt, "../ci-full-qualification.json")
        with self.assertRaisesRegex(ValueError, "ZIP contents"):
            ci.verify_receipt(self.api, self.run, self.candidate, cycle)

    def test_waits_for_the_latest_full_and_fails_closed_if_it_fails(self):
        original = deepcopy(self.run)
        newer = {**original, "id": 445, "run_number": 34, "status": "queued", "conclusion": None}
        self.runs.append(newer)
        def finish(delta):
            self.advance(delta)
            newer.update(status="completed", conclusion="failure")
        with self.assertRaisesRegex(ValueError, "445 concluded failure"):
            self.verify(finish)
        self.assertGreaterEqual(self.time, 90)
        self.api.read.assert_not_called()

    def test_new_full_can_appear_after_initial_failure(self):
        self.upload(self.record())
        old = {**self.run, "id": 440, "run_number": 31, "conclusion": "failure"}
        self.runs = [old]
        def arrive(delta):
            self.advance(delta)
            self.runs = [self.run, old]
        self.verify(arrive)
        self.assertEqual(self.time, 30)

    def test_new_attempt_or_live_change_during_verification_cannot_pass(self):
        self.upload(self.record())
        rerun = {**self.run, "run_attempt": 3, "conclusion": "cancelled"}
        original = self.api.json.side_effect
        def snapshot(path):
            data = original(path)
            if path.startswith("actions/runs/444/artifacts"):
                self.runs = [rerun]
            return data
        self.api.json.side_effect = snapshot
        with self.assertRaisesRegex(ValueError, "cancelled"):
            self.verify()
        self.runs = [self.run]
        self.api.json.side_effect = original
        self.live_check.side_effect = [None, ValueError("retargeted")]
        with self.assertRaisesRegex(ValueError, "retargeted"):
            self.verify()

    def test_excludes_other_workflows_branches_prs_and_event_types(self):
        for override in ({"display_title": "Build and test · draft Linux checks"}, {"path": "release.yml"},
                         {"head_sha": "f" * 40}, {"head_branch": "different"},
                         {"head_repository": {"full_name": "another/app"}}, {"event": "workflow_dispatch"},
                         {"repository": {"full_name": "another/app"}}, {"pull_requests": [{"number": 43}]}):
            with self.subTest(override=override):
                self.runs = [{**self.run, **override}]
                self.assertIsNone(ci.latest_full(self.api, self.candidate))
        with self.assertRaisesRegex(ValueError, "No full"):
            self.verify()

    def test_download_is_bounded_and_does_not_forward_or_log_credentials(self):
        api = ci.GitHub("owner/app")
        err = HTTPError("https://store.invalid/?secret=hidden", 502, "Bad Gateway", {}, BytesIO(b""))
        with patch.dict(os.environ, {"GH_TOKEN": "secret"}), patch.object(ci.time, "sleep"), patch.object(
                ci, "urlopen", side_effect=[err, BytesIO(b"ok")]) as get:
            self.assertEqual(api.read("actions/artifacts/60/zip", 2), b"ok")
            request = get.call_args.args[0]
            self.assertEqual(request.get_header("Authorization"), "Bearer secret")
            redirected = HTTPRedirectHandler().redirect_request(request, None, 302, "", {}, "https://store.invalid/")
            self.assertFalse(redirected.has_header("Authorization"))
        with patch.dict(os.environ, {"GH_TOKEN": "secret"}), patch.object(
                ci, "urlopen", return_value=BytesIO(b"oversized")), self.assertRaisesRegex(ValueError, "size limit"):
            api.read("test", 2)
        with patch.dict(os.environ, {"GH_TOKEN": "secret"}), patch.object(ci.time, "sleep"), patch.object(
                ci, "urlopen", side_effect=err), self.assertRaises(RuntimeError) as failure:
            api.read("test", 2)
        self.assertNotIn("hidden", str(failure.exception))


if __name__ == "__main__":
    unittest.main()
