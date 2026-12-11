import json
import os
import sys
from pathlib import Path
import subprocess
import tempfile
import unittest

from check_ci_workflows import parse_workflow
from select_ci_specialists import load_rules, merge_paths, selected_workflows


class SpecialistSelectionTests(unittest.TestCase):
    def test_checks_all_paths_in_large_changes_and_uses_directory_boundaries(self):
        paths = [f"docs/guide-{i}.md" for i in range(350)] + ["ios/Features/Household/Child.swift"]
        self.assertEqual(selected_workflows(paths, load_rules()), {"deep": True, "fixtures": True})
        self.assertEqual(selected_workflows(["ios/Features/HouseholdNotes/Notes.swift"], load_rules()),
                         {"deep": False, "fixtures": True})
        self.assertEqual(selected_workflows(["docs/ios/Packages/example.md"], load_rules()),
                         {"deep": False, "fixtures": False})

    def test_core_only_tools_do_not_start_fixtures_but_a_mixed_change_does(self):
        core_files = ["scripts/run_local_ios_journeys.py", "scripts/test_run_local_ios_journeys.py",
                      "scripts/select_ios_core_work.py", "scripts/test_select_ios_core_work.py",
                      "scripts/test_ci_joint_schedule.py"]
        rules = load_rules()
        self.assertFalse(selected_workflows(core_files, rules)["fixtures"])
        for shared in ["scripts/unknown_tool.py", "scripts/select_ci_iphone.py",
                       "scripts/plan_ios_fixture_tests.py", "ios/UITests/FutureJourney.swift"]:
            self.assertTrue(selected_workflows([*core_files, shared], rules)["fixtures"])
        self.assertTrue(selected_workflows(["scripts/select_ci_specialists.py"], rules)["fixtures"])

    def test_reviewed_recipes_for_classifying_the_classifier_and_its_caller(self):
        for path in (".github/workflows/ci.yml", "scripts/ci_specialist_paths.json", "scripts/select_ci_specialists.py"):
            with self.subTest(path=path):
                self.assertTrue(all(selected_workflows([path], load_rules()).values()))
        with tempfile.TemporaryDirectory() as directory:
            invalid = Path(directory) / "rules.json"
            for bad in ({"fixtures": ["ios/**"]}, {"deep": [], "fixtures": ["ios/**"]},
                        {"deep": ["ios/*/swift"], "fixtures": ["ios/**"]}):
                invalid.write_text(json.dumps(bad))
                with self.assertRaises(ValueError):
                    load_rules(invalid)

    def test_protected_gate_requires_exact_specialist_results_from_that_run(self):
        path = Path(__file__).resolve().parents[1] / ".github/workflows/ci.yml"
        gate = parse_workflow(path)[0]["jobs"]["ci-gate"]
        script = next(s["run"] for s in gate["steps"] if "JOB_RESULTS" in s.get("run", ""))
        code = script.split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
        for decision, result, accepted in [
            ("true", "success", True), ("true", "skipped", False), ("true", "failure", False),
            ("true", "cancelled", False), ("true", None, False), ("false", "skipped", True),
            ("false", "success", False), ("", "skipped", False),
        ]:
            for family in ("deep", "fixtures"):
                with self.subTest(family=family, decision=decision, result=result):
                    jobs = {name: {"result": "success"} for name in gate["needs"]}
                    outputs = {"core_scope": "full", "ios_provider": "github", "pr_deep": "true", "pr_fixtures": "true"}
                    outputs["pr_" + family] = decision
                    jobs["source-checks"]["outputs"] = outputs
                    jobs["ios-build"]["outputs"] = {"model_result": "success"}
                    if result is None:
                        del jobs["pr-" + family]
                    else:
                        jobs["pr-" + family]["result"] = result
                    checked = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True,
                                             env={**os.environ, "GITHUB_EVENT_NAME": "pull_request",
                                                  "JOB_RESULTS": json.dumps(jobs)})
                    self.assertEqual(checked.returncode == 0, accepted, checked.stderr)

    def test_merge_diff_keeps_removed_paths_and_checks_both_parents(self):
        with tempfile.TemporaryDirectory() as directory:
            repo = Path(directory)

            def git(*args):
                return subprocess.check_output(["git", "-c", "user.name=CI", "-c", "user.email=ci@example.invalid",
                                                "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null",
                                                *args], cwd=repo, stderr=subprocess.DEVNULL, text=True).strip()

            git("init", "-q", "-b", "base")
            old = repo / "ios/Features/Household/Removed.swift"
            old.parent.mkdir(parents=True)
            old.write_text("old")
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            git("switch", "-qc", "topic")
            (repo / "docs").mkdir()
            git("mv", str(old.relative_to(repo)), "docs/moved name.md")
            git("commit", "-qm", "move")
            head = git("rev-parse", "HEAD")
            git("switch", "-q", "base")
            git("merge", "--no-ff", "-qm", "test merge", head)
            merge = git("rev-parse", "HEAD")
            paths = merge_paths(repo, base, head, merge)
            self.assertCountEqual(paths, [str(old.relative_to(repo)), "docs/moved name.md"])
            self.assertTrue(all(selected_workflows(paths, load_rules()).values()))
            for parents in [(head, base, merge), (base, head, head), ("main", head, merge)]:
                with self.subTest(parents=parents), self.assertRaises(ValueError):
                    merge_paths(repo, *parents)


if __name__ == "__main__":
    unittest.main()
