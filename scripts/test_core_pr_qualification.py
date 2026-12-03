import copy
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

from check_ci_workflows import parse_workflow
from core_pr_qualification import SMOKE, scope_for, smoke_journeys, verify_candidate


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/core_pr_qualification.py"
NUMBER = 42
REF = "refs/pull/42/merge"
SHA = "c" * 40
PARENTS = ["a" * 40, "b" * 40]


def pr_event(action="ready_for_review", draft=False):
    return {"action": action, "number": NUMBER, "pull_request": {
        "number": NUMBER, "draft": draft, "state": "open",
        "base": {"ref": "main", "sha": PARENTS[0], "repo": {"full_name": "owner/project"}},
        "head": {"ref": "feature", "sha": PARENTS[1], "repo": {"full_name": "contributor/project"}},
    }}


class CoreQualificationTests(unittest.TestCase):
    def test_draft_lifecycle_requalifies_on_readiness_and_retargeting(self):
        cases = [
            ("opened", True, "draft-smoke"), ("reopened", True, "draft-linux"),
            ("synchronize", True, "draft-linux"), ("converted_to_draft", True, "draft-linux"),
            ("ready_for_review", False, "full"), ("opened", False, "full"),
            ("reopened", False, "full"), ("synchronize", False, "full"),
        ]
        workflow = parse_workflow(ROOT / ".github/workflows/ci.yml")[0]
        for action, draft, expected in cases:
            with self.subTest(action=action, draft=draft):
                self.assertIn(action, workflow["on"]["pull_request"]["types"])
                self.assertEqual(scope_for("pull_request", pr_event(action, draft)), expected)
        for draft, retarget in [(False, "full"), (True, "draft-linux")]:
            event = pr_event("edited", draft)
            event["changes"] = {"title": {"from": "Previous title"}}
            self.assertEqual(scope_for("pull_request", event), "metadata")
            event["changes"]["base"] = {"ref": {"from": "previous-target"}}
            self.assertEqual(scope_for("pull_request", event), retarget)
        for draft in (True, False):
            for label in ("ci:smoke", "CI:Smoke", "documentation"):
                event = {**pr_event("labeled", draft), "label": {"name": label}}
                self.assertEqual(scope_for("pull_request", event),
                                 "draft-smoke" if draft and label.casefold() == "ci:smoke" else "metadata")
        for event_name in ("push", "workflow_dispatch", "workflow_call"):
            self.assertEqual(scope_for(event_name, {}), "full")
        for bad in (pr_event("opened", None), pr_event("converted_to_draft", False),
                    pr_event("ready_for_review", True), pr_event("closed", False)):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                scope_for("pull_request", bad)
        with self.assertRaises(ValueError):
            scope_for("pull_request_target", pr_event())

    def test_only_the_current_open_ready_candidate_can_complete_a_pr_gate(self):
        event = pr_event()
        current = copy.deepcopy(event["pull_request"])
        verify_candidate(event, current, REF, SHA, SHA, PARENTS)
        for side in ("head", "base"):
            for key, value in (("sha", "d" * 40), ("ref", "different-name"),
                               ("repo", {"full_name": "other/project"})):
                with self.subTest(side=side, key=key), self.assertRaises(ValueError):
                    live = copy.deepcopy(current)
                    live[side][key] = value
                    verify_candidate(event, live, REF, SHA, SHA, PARENTS)
        for live in ({**current, "state": "closed"}, {**current, "draft": True},
                     {**current, "draft": None}, {**current, "number": NUMBER + 1}):
            with self.subTest(live=live), self.assertRaises(ValueError):
                verify_candidate(event, live, REF, SHA, SHA, PARENTS)
        for ref, sha, checkout, parents in (
                (REF, SHA, SHA, list(reversed(PARENTS))), (REF, SHA, SHA, PARENTS[:1]),
                (REF, SHA, SHA, PARENTS + ["d" * 40]), (REF, PARENTS[1], SHA, PARENTS),
                ("refs/heads/feature", SHA, SHA, PARENTS)):
            with self.subTest(ref=ref, sha=sha, parents=parents), self.assertRaises(ValueError):
                verify_candidate(event, current, ref, sha, checkout, parents)
        # Re-running the old smoke workflow after readiness still has a draft opening payload.
        with self.assertRaises(ValueError):
            verify_candidate(pr_event("opened", True), current, REF, SHA, SHA, PARENTS)

    def test_verify_reads_both_parents_from_a_depth_one_checkout_and_live_pr(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            repo, shallow = root / "repo", root / "shallow"
            repo.mkdir()

            def git(*args):
                return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()

            git("init", "-q")
            git("config", "user.name", "CI Test")
            git("config", "user.email", "ci@example.test")
            git("commit", "--allow-empty", "-qm", "base")
            git("switch", "-qc", "feature")
            receipt = repo / "ios/Features/Pantry/PantryReceipts.swift"
            receipt.parent.mkdir(parents=True)
            receipt.touch()
            git("add", ".")
            git("commit", "-qm", "feature")
            head = git("rev-parse", "HEAD")
            git("switch", "-qc", "target", "HEAD~")
            git("commit", "--allow-empty", "-qm", "target")
            base = git("rev-parse", "HEAD")
            git("merge", "-q", "--no-ff", "feature", "-m", "test merge")
            sha = git("rev-parse", "HEAD")
            subprocess.run(["git", "clone", "-q", "--depth=1", repo.as_uri(), str(shallow)], check=True)
            event = pr_event()
            event["pull_request"]["base"]["sha"] = base
            event["pull_request"]["head"]["sha"] = head
            (root / "event").write_text(json.dumps(event))
            live = root / "live"
            live.write_text(json.dumps(event["pull_request"]))
            fake = root / "gh"
            fake.write_text('#!/bin/sh\ntest "$1" = api && test "$2" = repos/owner/project/pulls/42 && cat "$LIVE_PR"\n')
            fake.chmod(0o755)
            env = {**os.environ, "PATH": str(root) + os.pathsep + os.environ["PATH"],
                   "GITHUB_REPOSITORY": "owner/project", "GITHUB_REF": REF, "GITHUB_SHA": sha,
                   "GITHUB_EVENT_PATH": str(root / "event"), "LIVE_PR": str(live)}

            def verify():
                return subprocess.run([sys.executable, str(SCRIPT), "verify"], cwd=shallow,
                                      env=env, capture_output=True, text=True)

            result = verify()
            self.assertEqual(result.returncode, 0, result.stderr)
            live.write_text(json.dumps({**event["pull_request"], "draft": True}))
            self.assertNotEqual(verify().returncode, 0)

            # Source planning has depth two and preflights the live draft before booking a Mac.
            subprocess.run(["git", "-C", str(shallow), "fetch", "-q", "--depth=2"], check=True)
            event.update(action="labeled", label={"name": "ci:smoke"})
            event["pull_request"]["draft"] = True
            (root / "event").write_text(json.dumps(event))
            output = root / "out"
            env["GITHUB_OUTPUT"] = str(output)
            plan = subprocess.run([sys.executable, str(SCRIPT), "smoke-plan"], cwd=shallow,
                                  env=env, capture_output=True, text=True)
            self.assertEqual(plan.returncode, 0, plan.stderr)
            outputs = dict(line.split("=", 1) for line in output.read_text().splitlines())
            self.assertEqual(outputs["count"], "1")
            self.assertEqual(json.loads(outputs["selectors"]), [SMOKE["receipts"]])
            # A checkpoint rerun for an earlier head goes stale even while the PR remains a draft.
            updated = copy.deepcopy(event["pull_request"])
            updated["head"]["sha"] = "e" * 40
            live.write_text(json.dumps(updated))
            stale = subprocess.run([sys.executable, str(SCRIPT), "verify-draft"], cwd=shallow,
                                   env=env, capture_output=True, text=True)
            self.assertNotEqual(stale.returncode, 0)

    def test_changed_areas_choose_at_most_two_deterministic_real_native_journeys(self):
        paths = {"receipts": "ios/Features/Pantry/PantryReceiptAcquisition.swift",
                 "dinners": "ios/Features/Tonight/PantryMealDiscovery.swift",
                 "shop": "ios/Features/Shop/ComparisonView.swift",
                 "stock": "ios/Features/History/HistoryViews.swift"}
        self.assertEqual(smoke_journeys(["web/new.ts"]), [SMOKE["dinners"], SMOKE["shop"]])
        for area, path in paths.items():
            self.assertEqual(smoke_journeys([path]), [SMOKE[area]])
        mixed = [*paths.values(), "ios/Features/Shop/Editor.swift", "ios/Features/Shop/Menu.swift",
                 "ios/Features/Dinners/Meal.swift"]
        self.assertEqual(smoke_journeys(mixed), [SMOKE["shop"], SMOKE["dinners"]])
        self.assertEqual(smoke_journeys(reversed(mixed)), smoke_journeys(mixed))
        self.assertEqual(len(set(SMOKE.values())), 4)
        for selector in SMOKE.values():
            target, suite, test = selector.split("/")
            self.assertEqual(target, "RoomInTheCartUITests")
            source = (ROOT / "ios/UITests" / f"{suite}.swift").read_text()
            self.assertIn(f"func {test}()", source)

    def test_ready_metadata_uses_the_required_gate_and_never_books_a_mac(self):
        workflow = parse_workflow(ROOT / ".github/workflows/ci.yml")[0]
        jobs = workflow["jobs"]
        gate = jobs["ci-gate"]
        self.assertEqual(gate["runs-on"], "ubuntu-24.04")
        checkout = next(s for s in gate["steps"] if s.get("uses", "").startswith("actions/checkout@"))
        verify = next(s for s in gate["steps"] if s.get("run") == "python3 scripts/core_pr_qualification.py verify-metadata")
        self.assertEqual(verify["env"]["GH_TOKEN"], "${{ github.token }}")
        self.assertNotIn("continue-on-error", verify)
        self.assertLess(gate["steps"].index(checkout), gate["steps"].index(verify))
        for action, draft, label, retarget, name, uses_proof in (
            ("edited", False, "", False, "CI gate", True),
            ("labeled", False, "ci:smoke", False, "CI gate", True),
            ("labeled", False, "documentation", False, "CI gate", True),
            ("edited", True, "", False, "PR metadata checks", False),
            ("labeled", True, "documentation", False, "PR metadata checks", False),
            ("labeled", True, "ci:smoke", False, "Draft native checkpoint", False),
            ("edited", False, "", True, "CI gate", False),
            ("ready_for_review", False, "", False, "CI gate", False),
        ):
            with self.subTest(action=action, draft=draft, label=label, retarget=retarget):
                event = {**pr_event(action, draft), "label": {"name": label}}
                if retarget:
                    event["changes"] = {"base": {"ref": {"from": "previous-target"}}}
                scope = scope_for("pull_request", event)
                context = {
                    "github.event_name": "pull_request", "github.event.action": action,
                    "github.event.pull_request.draft": draft, "github.event.label.name": label,
                    "github.event.changes.base": retarget, "inputs.ios_provider": "", "inputs.ios_scope": "",
                    "needs.source-checks.outputs.core_scope": "" if scope == "metadata" else scope,
                    "needs.source-checks.outputs.ios_provider": "" if scope == "metadata" else "github",
                    "needs.source-checks.outputs.pr_deep": "", "needs.source-checks.outputs.pr_fixtures": "",
                }

                def evaluate(condition):
                    expr = condition.removeprefix("${{ ").removesuffix(" }}")
                    for token, value in context.items():
                        expr = expr.replace(token, repr(value))
                    expr = re.sub(r"!(?!=)", " not ", expr).replace("&&", "and").replace("||", "or")
                    return eval(expr.strip(), {"__builtins__": {}})

                context["env.PR_METADATA_EDIT"] = "true" if evaluate(gate["env"]["PR_METADATA_EDIT"]) else "false"
                self.assertEqual(evaluate(gate["name"]), name)
                self.assertEqual(evaluate(verify["if"]), uses_proof)
                self.assertEqual(evaluate(gate["timeout-minutes"]), 185 if uses_proof else 95)
                if uses_proof:
                    self.assertTrue(evaluate(checkout["if"]))
                    self.assertEqual([job for job in jobs if job != "ci-gate" and evaluate(jobs[job]["if"])], [])

    def test_smoke_selection_reaches_strict_runner_and_is_diagnostic_only(self):
        workflow = parse_workflow(ROOT / ".github/workflows/ci.yml")[0]
        jobs = workflow["jobs"]
        smoke = next(step for step in jobs["ios-build"]["steps"] if step.get("id") == "draft-smoke")
        self.assertEqual(smoke["if"], "needs.source-checks.outputs.core_scope == 'draft-smoke'")
        self.assertEqual(smoke["env"]["TEST_SHARD"], "draft-smoke")
        self.assertEqual(smoke["env"]["EXPECTED_TEST_COUNT"], "${{ needs.source-checks.outputs.smoke_count }}")
        self.assertEqual(smoke["env"]["SMOKE_SELECTORS"], "${{ needs.source-checks.outputs.smoke_selectors }}")
        self.assertIn("grep -Fx 'profile=draft-smoke'", smoke["run"])
        self.assertIn("> .build/test-plan/draft-smoke.txt", smoke["run"])
        self.assertIn("bash scripts/run_ios_test_shard.sh", smoke["run"])
        self.assertNotIn("continue-on-error", smoke)
        self.assertEqual(jobs["ios-build"]["outputs"]["smoke_result"], "${{ steps.draft-smoke.outcome }}")
        self.assertIn("labeled", workflow["on"]["pull_request"]["types"])
        gate = jobs["ci-gate"]
        self.assertIn("'Draft native checkpoint'", gate["name"])
        self.assertIn("'draft-checkpoint'", workflow["concurrency"]["group"])
        for expr in (workflow["concurrency"]["group"], gate["name"]):
            self.assertIn("github.event.label.name == 'ci:smoke' && github.event.pull_request.draft", expr)
        verify = next(s for s in gate["steps"] if s.get("run") == "python3 scripts/core_pr_qualification.py verify-draft")
        self.assertEqual(verify["if"], "github.event.action == 'labeled' && needs.source-checks.outputs.core_scope == 'draft-smoke'")
        code = gate["steps"][0]["run"]
        results = {name: {"result": "skipped"} for name in gate["needs"]}
        for job in ("typescript", "service-postgres", "source-checks", "ios-build"):
            results[job]["result"] = "success"
        results["source-checks"]["outputs"] = {"core_scope": "draft-smoke", "ios_provider": "github"}
        def gate_ok(metadata, checkpoint, outcome):
            results["ios-build"]["outputs"] = {"smoke_result": outcome}
            env = {**os.environ, "GITHUB_EVENT_NAME": "pull_request", "JOB_RESULTS": json.dumps(results),
                   "PR_METADATA_EDIT": metadata, "DRAFT_CHECKPOINT": checkpoint}
            return subprocess.run(["bash", "-e", "-c", code], env=env, capture_output=True).returncode == 0
        self.assertTrue(gate_ok("true", "true", "success"))
        for outcome in ("skipped", "cancelled", "failure", ""):
            self.assertFalse(gate_ok("true", "true", outcome))
        self.assertFalse(gate_ok("false", "false", "success"))
        results["ios-tests"]["result"] = "success"
        self.assertFalse(gate_ok("true", "true", "success"))
        for name in results:
            results[name] = {"result": "skipped"}
        self.assertTrue(gate_ok("true", "false", "skipped"))
        self.assertFalse(gate_ok("false", "false", "skipped"))


if __name__ == "__main__":
    unittest.main()
