"""Manual CodeQL runner qualification contracts. No network or CodeQL execution."""
import copy
import importlib.util
import io
import re
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

from check_ci_workflows import parse_workflow

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts/swift-codeql-qualification"
SPEC = importlib.util.spec_from_file_location("qualification", SCRIPTS / "compare.py")
probe = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(probe)


class WorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        workflows = ROOT / ".github/workflows"
        cls.candidate = parse_workflow(workflows / "ios-swift-codeql-qualification.yml")[0]
        cls.protected = parse_workflow(workflows / "ci.yml")[0]["jobs"]["ios-swift-codeql"]
        cls.job = cls.candidate["jobs"]["apple-silicon"]

    def test_manual_only_read_only_standard_runner_with_strict_host_checks(self):
        self.assertEqual(set(self.candidate["on"]), {"workflow_dispatch"})
        self.assertEqual(self.candidate["permissions"], {"contents": "read", "actions": "read", "security-events": "read"})
        self.assertEqual(set(self.candidate["jobs"]), {"apple-silicon"})
        self.assertEqual(self.job["runs-on"], "macos-15")
        self.assertEqual(self.job["env"]["DEVELOPER_DIR"], self.protected["env"]["DEVELOPER_DIR"])
        self.assertEqual(self.protected["runs-on"], "macos-15-intel")
        self.assertIn("github.repository == 'palatis3/room-in-the-cart'", self.job["if"])
        self.assertIn("github.event.repository.default_branch", self.job["if"])
        self.assertNotIn("permissions", self.job)
        self.assertNotIn("continue-on-error", self.job)
        steps = self.job["steps"]
        self.assertEqual(steps[0]["with"], {"ref": "${{ github.sha }}", "persist-credentials": False})
        host = next(step["run"] for step in steps if step.get("id") == "baseline")
        for guard in ("RUNNER_DEBUG", "git rev-parse HEAD", '$(uname -m)" = arm64', "sysctl.proc_translated",
                      "-productVersion", "17C529", probe.SWIFT):
            self.assertIn(guard, host)
        for step in steps:
            if "uses" in step:
                self.assertRegex(step["uses"], r"@[a-f0-9]{40}$")
            self.assertNotIn("continue-on-error", step)
        retained = [step["with"] for step in steps if step.get("uses", "").startswith("actions/upload-artifact@")]
        self.assertEqual(len(retained), 1)
        self.assertEqual(retained[0]["path"], "${{ runner.temp }}/swift-qualification-evidence")

    def test_same_default_suite_no_publishing_and_same_protected_release_scripts(self):
        def action(job, name):
            return next(step for step in job["steps"] if step.get("uses", "").startswith(f"github/codeql-action/{name}@"))
        init = action(self.job, "init")
        analyze = action(self.job, "analyze")
        for name, step in (("init", init), ("analyze", analyze)):
            self.assertEqual(step["uses"], action(self.protected, name)["uses"])
        self.assertEqual({k: v for k, v in init["with"].items() if k not in {"tools", "debug", "db-location"}},
                         {k: v for k, v in action(self.protected, "init")["with"].items() if k != "debug"})
        self.assertEqual(init["with"]["tools"], "${{ steps.baseline.outputs.bundle }}")
        self.assertIs(init["with"]["debug"], False)
        self.assertEqual(analyze["with"]["upload"], "never")
        self.assertIs(analyze["with"]["upload-database"], False)
        self.assertNotEqual(analyze["with"]["category"], action(self.protected, "analyze")["with"]["category"])
        compile_step = next(s for s in self.job["steps"] if "using Rosetta" in s.get("name", ""))
        self.assertIn('arch -x86_64 /bin/bash -eo pipefail "$RUNNER_TEMP/swift-compile.sh"', compile_step["run"])
        for key, name in [("preflight", "Validate Release Swift settings before tracing"), ("compile", probe.BUILD)]:
            expected = next(step["run"] for step in self.protected["steps"] if step.get("name") == name)
            actual = subprocess.check_output(["ruby", SCRIPTS / "protected-step.rb", key], cwd=ROOT, text=True)
            self.assertEqual(actual, expected)


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.repo = "owner/repo"
        self.sha = "d" * 40
        self.run = dict(id=123, repository={"full_name": self.repo, "id": 321},
                        head_repository={"full_name": self.repo, "id": 321},
                        path=".github/workflows/ci.yml", event="push", head_branch="main",
                        head_sha=self.sha, status="completed", conclusion="success")
        self.job = dict(name="ios-swift-codeql", run_id=123, head_sha=self.sha, conclusion="success", labels=["macos-15-intel"],
                        steps=[{"name": s, "conclusion": "success", "started_at": f"2026-12-02T00:0{i}:00Z",
                                "completed_at": f"2026-12-02T00:0{i}:30Z"} for i, s in enumerate((probe.INIT, probe.BUILD, probe.ANALYZE))])
        self.groups = {"App": {"ios/App/Main.swift"}}
        self.build = " /usr/bin/swiftc -module-name App -target arm64-apple-ios27.0\n** BUILD SUCCEEDED **"
        self.loc = {"physicalLocation": {"artifactLocation": {"uri": "ios/App/Main.swift"}, "region": {"startLine": 1}}}
        self.note = {"descriptor": {"id": "swift/diagnostics/successfully-extracted-files"}, "locations": [self.loc]}
        self.sarif = {"version": "2.1.0", "runs": [{
            "tool": {"driver": {"name": "CodeQL", "semanticVersion": "2.27.6"},
                     "extensions": [{"name": "codeql/swift-queries", "semanticVersion": "1.4.2+abcdef", "rules": [{"id": "swift/security"}]}]},
            "properties": {"codeqlConfigSummary": {"disableDefaultQueries": False}}, "results": [],
            "invocations": [{"executionSuccessful": True, "toolExecutionNotifications": [self.note]}]}]}

    def result(self):
        return probe.summarize(self.sarif, self.build, self.groups, {"App"})

    def test_successful_same_commit_provenance_and_scan_interval(self):
        _, times = probe.baseline_job(self.run, [self.job], self.repo, "main", self.sha)
        self.assertEqual(times, {"init": 30, "build": 30, "analyze": 30, "scan": 150})
        for changes in ({"head_sha": "x"}, {"head_branch": "feature"}, {"event": "pull_request"},
                        {"path": ".github/workflows/other.yml"}, {"conclusion": "failure"}, {"head_repository": {"full_name": "fork/repo"}}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                probe.baseline_job({**self.run, **changes}, [self.job], self.repo, "main", self.sha)
        for changes in ({"labels": ["macos-15"]}, {"head_sha": "x"}, {"steps": self.job["steps"][:2]}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                probe.baseline_job(self.run, [{**self.job, **changes}], self.repo, "main", self.sha)

    def test_selective_retry_finds_original_completed_intel_execution(self):
        run = {**self.run, "run_attempt": 3, "run_started_at": "2026-12-02T02:00:00Z", "updated_at": "2026-12-02T02:10:00Z"}
        job = {**self.job, "id": 31, "run_attempt": 3, "started_at": "2026-12-02T00:00:00Z",
               "completed_at": "2026-12-02T00:03:00Z"}
        original = {**job, "id": 11, "run_attempt": 1}
        attempt1 = {**run, "run_attempt": 1, "conclusion": "failure", "run_started_at": job["started_at"],
                    "updated_at": "2026-12-02T00:05:00Z"}
        attempt2 = {**attempt1, "run_attempt": 2, "run_started_at": "2026-12-02T01:00:00Z",
                    "updated_at": "2026-12-02T01:10:00Z"}
        def resolve(producer):
            with patch.object(probe, "api", side_effect=[[{"jobs": [job]}], attempt2, attempt1, [{"jobs": [producer]}]]):
                return probe.intel_execution(run, self.repo, "main", self.sha)[0]

        self.assertEqual(resolve(original), original)
        for changes in ({"run_id": 456}, {"run_attempt": 2}, {"completed_at": "2026-12-02T00:04:00Z"},
                        {"head_sha": "f" * 40}, {"conclusion": "failure"}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                resolve({**original, **changes})
        with patch.object(probe, "api", side_effect=[[{"jobs": [original]}]]) as fetch:
            self.assertEqual(probe.intel_execution({**attempt1, "conclusion": "success"}, self.repo, "main", self.sha)[0], original)
            self.assertEqual(fetch.call_count, 1)

    def test_only_unique_unexpired_artifacts_of_same_run_and_intel_execution_are_selected(self):
        job = {**self.job, "run_attempt": 1, "started_at": "2026-12-02T01:00:00Z", "completed_at": "2026-12-02T01:10:00Z"}
        source = dict(id=123, repository_id=321, head_repository_id=321, head_sha=self.sha, head_branch="main")
        debug = dict(name="debug-artifacts", created_at="2026-12-02T01:09:00Z", expired=False, workflow_run=source)
        logs = {**debug, "name": "iphone-swift-codeql-build-logs-1"}
        other_attempt = {**debug, "created_at": "2026-12-02T02:00:00Z"}
        self.assertEqual(probe.intel_artifacts([other_attempt, debug, logs], self.run, job), [debug, logs])
        invalid = [[debug], [logs], [debug, logs, {**debug, "id": 2}], [debug, logs, {**logs, "id": 3}],
                   [debug, {**logs, "name": "iphone-swift-codeql-build-logs-2"}], [other_attempt, logs],
                   [debug, {**logs, "expired": True}]]
        for changes in ({"id": 999}, {"head_sha": "e" * 40}, {"head_branch": "feature"},
                        {"repository_id": 333}, {"head_repository_id": 444}):
            invalid.append([debug, {**logs, "workflow_run": {**source, **changes}}])
        for rows in invalid:
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                probe.intel_artifacts(rows, self.run, job)

    def test_artifacts_from_another_attempt_or_without_digest_are_rejected_before_download(self):
        job = {"started_at": "2026-12-02T01:00:00Z", "completed_at": "2026-12-02T01:10:00Z"}
        artifact = {"created_at": "2026-12-02T01:08:00Z", "expired": False, "digest": "sha256:" + "a" * 64}
        with patch.object(probe.subprocess, "run") as download:
            for changes in ({"created_at": "2026-12-02T00:59:00Z"}, {"expired": True}, {"digest": ""}):
                with self.subTest(changes=changes), self.assertRaises(ValueError):
                    probe.get_artifact("repo", {**artifact, **changes}, job, ROOT, [])
            download.assert_not_called()

    def test_database_is_finalized_traced_swift_at_the_exact_sha(self):
        metadata = f"primaryLanguage: swift\nfinalised: true\ncreationMetadata:\n  sha: {self.sha}\n  cliVersion: 2.27.6\n  buildMode: manual\n"
        self.assertEqual(probe.database_metadata(metadata, self.sha), "2.27.6")
        for old, new in (("true", "false"), ("manual", "none"), (self.sha, "older"), ("swift", "javascript"), ("2.27.6", "latest")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                probe.database_metadata(metadata.replace(old, new), self.sha)

    def test_extractor_requires_real_target_and_invocation(self):
        lines = [f'INFO [extractor/main] calling extractor with arguments "-c -target {target} -module-name {module} -o obj"\n'
                 for module, target in (("Production", "arm64-apple-ios26.0"), ("Simulator", "arm64-apple-ios26.0-simulator"),
                                        ("Manifest", "arm64-apple-macos15.0"))]
        lines.append("plain build log -target arm64-apple-ios26.0 -module-name Fake ")
        self.assertEqual(probe.extractor_modules(io.BytesIO("".join(lines).encode())), {"Production"})

    def test_zero_findings_still_requires_complete_successful_extraction_for_each_module(self):
        self.assertEqual(self.result()["production"]["App"]["files"], 1)
        with self.assertRaisesRegex(ValueError, "extractor invocation"):
            probe.summarize(self.sarif, self.build, self.groups, {"Other"})
        with self.assertRaisesRegex(ValueError, "compilation"):
            probe.summarize(self.sarif, "** BUILD SUCCEEDED **", self.groups, {"App"})
        self.note["descriptor"]["id"] = "cli/expected-extracted-files/swift"
        with self.assertRaisesRegex(ValueError, "lack successful extraction"):
            self.result()

    def test_findings_rules_and_extraction_diagnostics_compare_as_distinct_fields(self):
        first = self.result()
        run = self.sarif["runs"][0]
        run["results"].append({"ruleId": "swift/security", "message": {"text": "private example"}, "locations": [self.loc]})
        run["tool"]["extensions"][0]["rules"].append({"id": "swift/other"})
        run["invocations"][0]["toolExecutionNotifications"].append(
            {"descriptor": {"id": "swift/diagnostics/extraction-errors"}, "message": {"text": "example"}})
        changed = self.result()
        self.assertEqual({k for k in first if first[k] != changed[k]}, {"findingFingerprints", "packs", "extractionDiagnosticFingerprints"})
        self.assertNotIn("private example", repr(changed))
        run["results"].append(copy.deepcopy(run["results"][0]))
        self.assertEqual(len(self.result()["findingFingerprints"]), 2)

    def test_inventory_covers_every_current_production_module_and_excludes_tests(self):
        tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT, text=True).split("\0")
        groups = probe.production_files(tracked)
        self.assertTrue({"RoomInTheCart", "RoomInTheCartShare", "RoomInTheCartWidget", "CoreDomain", "DeviceSurfaces",
                         "HouseholdClient", "LocalStore", "RecordArchive"}.issubset(groups))
        self.assertFalse(any("/Tests/" in path for paths in groups.values() for path in paths))


if __name__ == "__main__":
    unittest.main()
