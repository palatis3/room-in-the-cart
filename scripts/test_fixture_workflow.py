import os
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest

from check_ci_workflows import FIXTURE_CONSUMER_RUNNER, FIXTURE_RUNNER, POLICY, bitrise_group, parse_workflow
from prepare_ios_fixture_member import expected_count
from select_ios_fixture_work import PAIR


class FixtureDependencyTests(unittest.TestCase):
    def test_paired_shard_keeps_products_and_isolates_receipts_selectors_and_results(self):
        with TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            plan = root / ".build/test-plan"
            plan.mkdir(parents=True)
            (root / "scripts").mkdir()
            products = root / ".build/DerivedData/Build/Products"
            products.mkdir(parents=True)
            rows = {}
            for index, shard in enumerate(PAIR, 1):
                cases = [f"RoomInTheCartUITests/FixtureTests/testCase{i}()" for i in range(index)]
                rows[shard] = {"test_identifiers": cases, "selector_file": f"{shard}.txt"}
                (plan / f"{shard}.txt").write_text("".join(case[:-2] + "\n" for case in cases))
            (plan / "manifest.json").write_text(json.dumps({"profile": "contributor", "shards": rows}))
            prior_receipt = root / ".build/test-simulator-ownership.json"
            prior_receipt.write_text("first simulator")
            self.assertEqual(expected_count(root, "contributor", PAIR[0]), 1)
            with self.assertRaises(ValueError):
                expected_count(root, "dinner", PAIR[1], paired=True)
            with self.assertRaises(ValueError):
                expected_count(root, "contributor", PAIR[0], paired=True)
            self.assertEqual(expected_count(root, "contributor", PAIR[1], paired=True), 2)
            member = root / ".build/fixture-pair"
            self.assertEqual((member / ".build/DerivedData/Build/Products").resolve(), products)
            self.assertEqual((member / "scripts").resolve(), root / "scripts")
            self.assertFalse((member / ".build/test-simulator-ownership.json").exists())
            self.assertEqual(prior_receipt.read_text(), "first simulator")
            self.assertEqual(expected_count(member, "contributor", PAIR[1]), 2)
            self.assertFalse((member / f".build/test-plan/{PAIR[0]}.txt").exists())
            (member / f".build/test-plan/{PAIR[1]}.txt").write_text("different\n")
            with self.assertRaises(ValueError):
                expected_count(member, "contributor", PAIR[1])
            self.assertEqual(expected_count(root, "contributor", PAIR[1]), 2)

    def test_second_member_continues_after_first_failure_and_keeps_its_own_artifact(self):
        path = Path(__file__).resolve().parents[1] / ".github/workflows/ios-fixtures.yml"
        workflow = parse_workflow(path)[0]
        steps = workflow["jobs"]["contributor-tests"]["steps"]
        by_id = {step["id"]: step for step in steps if "id" in step}
        self.assertIn("steps.fixture_test_toolchain.outcome == 'success'", by_id["fixture_download"]["if"])
        self.assertEqual(by_id["paired_device"]["if"],
                         "${{ !cancelled() && matrix.paired_shard && steps.fixture_products.outcome == 'success' }}")
        self.assertIn("--create-owned", by_id["paired_device"]["run"])
        self.assertIn("steps.paired_device.outcome == 'success'", by_id["paired_boot"]["if"])
        native = next(step for step in steps if step.get("name") == "Run the paired fixture and verify its complete selection")
        self.assertEqual(native["if"], "${{ !cancelled() && steps.paired_boot.outcome == 'success' }}")
        self.assertEqual(native["env"]["TEST_SHARD"], "${{ matrix.paired_shard }}")
        self.assertEqual(native["working-directory"], ".build/fixture-pair")
        self.assertEqual(native["run"], "bash scripts/run_ios_test_shard.sh")
        self.assertNotIn("continue-on-error", native)
        cleanup = next(step for step in steps if step.get("name") == "Clean up the paired fixture iPhone")
        self.assertIn("--cleanup-owned .build/fixture-pair/.build/test-simulator-ownership.json", cleanup["run"])
        self.assertLess(steps.index(native), steps.index(cleanup))
        self.assertLess(steps.index(cleanup), steps.index(by_id["paired_upload"]))
        self.assertIn("matrix.paired_shard", by_id["paired_upload"]["with"]["name"])
        self.assertTrue(all(path.startswith(".build/fixture-pair/.build/")
                            for path in by_id["paired_upload"]["with"]["path"].splitlines()))
        retry = next(step for step in steps if step.get("name") == "Retry the paired fixture result upload")
        self.assertEqual(retry["with"]["path"], by_id["paired_upload"]["with"]["path"])
        self.assertNotIn("continue-on-error", retry)

    def test_profiles_wait_only_for_their_own_build_and_keep_the_same_runner(self):
        workflow, _, _ = parse_workflow(Path(__file__).resolve().parents[1] /
                                       ".github/workflows/ios-fixtures.yml")
        jobs = workflow["jobs"]
        plan = next(step for step in jobs["fixture-plan"]["steps"] if step.get("id") == "plan")
        self.assertEqual(plan["env"]["RITC_BITRISE_A3_ENABLED"], "${{ vars.RITC_BITRISE_A3_ENABLED }}")
        for profile in ("contributor", "dinner"):
            build_identity = ("ios-fixtures.yml", f"build-{profile}")
            test_identity = ("ios-fixtures.yml", f"{profile}-tests")
            job = jobs[f"{profile}-tests"]
            self.assertEqual(job["runs-on"], FIXTURE_CONSUMER_RUNNER)
            self.assertEqual(jobs[f"build-{profile}"]["runs-on"], FIXTURE_RUNNER)
            self.assertEqual(jobs[f"build-{profile}"]["concurrency"]["group"],
                             bitrise_group(build_identity, POLICY[build_identity]))
            self.assertEqual(job["needs"], ["fixture-plan", f"build-{profile}"])
            self.assertEqual(job["if"], f"needs.fixture-plan.outputs.build_{profile} == 'true'")
            self.assertEqual(job["strategy"]["matrix"],
                             "${{ fromJSON(needs.fixture-plan.outputs." + profile + "_matrix) }}")
            self.assertEqual(job["env"]["TEST_PRODUCTS_ARTIFACT"],
                             "${{ needs.build-" + profile + ".outputs.artifact }}")
            self.assertEqual(job["concurrency"], {"group": bitrise_group(test_identity, POLICY[test_identity]),
                                                  "queue": "max", "cancel-in-progress": False})
            self.assertFalse(job["strategy"]["fail-fast"])
            self.assertTrue(any("bash scripts/run_ios_test_shard.sh" in step.get("run", "")
                                for step in job["steps"]))
        self.assertEqual(jobs["contributor-tests"]["env"]["RECORDS_BUILD_WORKSPACE"],
                         "${{ needs.build-contributor.outputs.workspace }}")
        self.assertEqual(jobs["build-contributor"]["outputs"]["workspace"], "${{ github.workspace }}")
        self.assertEqual(jobs["contributor-tests"]["steps"], jobs["dinner-tests"]["steps"])
        self.assertEqual(set(jobs["fixture-gate"]["needs"]),
                         {"fixture-plan", "build-contributor", "build-dinner", "contributor-tests", "dinner-tests"})
        regular = "github.event_name != 'workflow_dispatch' || inputs.layout != 'runtime-probe'"
        self.assertEqual(jobs["fixture-plan"]["if"], regular)
        self.assertEqual(jobs["fixture-gate"]["if"], f"always() && ({regular})")

    def test_runtime_probe_is_manual_and_preserves_evidence_without_running_fixtures(self):
        workflow = parse_workflow(Path(__file__).resolve().parents[1] / ".github/workflows/ios-fixtures.yml")[0]
        inputs = workflow["on"]["workflow_dispatch"]["inputs"]
        self.assertIn("runtime-probe", inputs["layout"]["options"])
        self.assertEqual(inputs["layout"]["default"], "standard")
        self.assertIn("inputs.layout == 'runtime-probe' && 'runtime-probe' || github.workflow",
                      workflow["concurrency"]["group"])
        jobs = workflow["jobs"]
        probe = jobs["runtime-probe"]
        self.assertEqual(probe["if"], "github.event_name == 'workflow_dispatch' && inputs.layout == 'runtime-probe'")
        self.assertEqual(probe["runs-on"], "xcode-27")
        self.assertNotIn("strategy", probe)
        self.assertNotIn("needs", probe)
        reject, checkout, preflight, prepare, verify, diagnostics, upload = probe["steps"]
        self.assertEqual(reject["if"], "inputs.shard != ''")
        self.assertNotEqual(subprocess.run(["bash", "-e", "-c", reject["run"]], capture_output=True).returncode, 0)
        self.assertEqual(checkout["id"], "checkout")
        self.assertEqual(checkout["with"]["sparse-checkout"], "scripts")
        self.assertEqual(preflight["run"], jobs["build-contributor"]["steps"][1]["run"])
        self.assertEqual(prepare["run"], "python3 scripts/prepare_github_ios_runtime.py prepare")
        self.assertEqual(verify["run"], "python3 scripts/prepare_github_ios_runtime.py verify")
        for step in (prepare, verify):
            self.assertNotIn("continue-on-error", step)
        self.assertEqual(diagnostics["run"], "python3 scripts/collect_github_runtime_diagnostics.py")
        for step in (diagnostics, upload):
            self.assertEqual(step["if"], "always() && steps.checkout.outcome == 'success'")
        self.assertTrue(upload["uses"].startswith("actions/upload-artifact@"))
        self.assertEqual(upload["with"]["path"], ".build/github-ios-runtime/")
        self.assertEqual(upload["with"]["if-no-files-found"], "error")

    def test_private_records_step_keeps_raw_output_private_and_propagates_both_failures(self):
        workflow, _, _ = parse_workflow(Path(__file__).resolve().parents[1] / ".github/workflows/ios-fixtures.yml")
        steps = workflow["jobs"]["contributor-tests"]["steps"]
        run = next(step["run"] for step in steps if step.get("name") == "Run selected fixture tests and require complete execution")
        with TemporaryDirectory() as folder:
            root = Path(folder)
            (root / ".build").mkdir()
            (root / "scripts").mkdir()
            private = "private fixture canary"
            (root / "scripts/run_ios_test_shard.sh").write_text(
                'echo "$PRIVATE"\necho "$PRIVATE" >&2\n'
                'if [[ -n "$GITHUB_STEP_SUMMARY" ]]; then echo "$PRIVATE" >> "$GITHUB_STEP_SUMMARY"; fi\n'
                'exit "$RUN_STATUS"\n')
            (root / "scripts/report_records_media_test.py").write_text(
                'import os, sys\nprint(os.environ["PRIVATE"], file=sys.stderr)\n'
                'assert sys.argv[1:] == [".build", os.environ["RUN_STATUS"], os.environ["TEST_SHARD"]]\n'
                'print("safe result")\nsys.exit(int(os.environ["REPORT_STATUS"]))\n')
            summary = root / "summary"
            for shard in ("SharedRecordsUITests", "RecordsMediaUITests"):
                for run_status, report_status in ((0, 0), (0, 1), (7, 0)):
                    with self.subTest(shard=shard, run=run_status, report=report_status):
                        summary.write_text("")
                        result = subprocess.run(["bash", "-e", "-c", run], cwd=root, capture_output=True, text=True,
                            env={**os.environ, "RUNNER_TEMP": folder, "GITHUB_STEP_SUMMARY": str(summary),
                                 "TEST_SHARD": shard, "RUN_STATUS": str(run_status),
                                 "REPORT_STATUS": str(report_status), "PRIVATE": private})
                        self.assertEqual(result.returncode, run_status or report_status)
                        self.assertEqual(summary.read_text(), "safe result\n")
                        self.assertEqual((root / ".build/records-test-report.md").read_text(), "safe result\n")
                        self.assertNotIn(private, result.stdout + result.stderr)
                        self.assertEqual((root / "records-fixture.log").read_text().count(private), 3)

    def test_runtime_evidence_upload_precedes_large_results_after_owned_cleanup(self):
        workflow, _, _ = parse_workflow(Path(__file__).resolve().parents[1] /
                                       ".github/workflows/ios-fixtures.yml")
        for job in ("contributor-tests", "dinner-tests"):
            with self.subTest(job=job):
                steps = workflow["jobs"][job]["steps"]
                diagnostics = next(s for s in steps if s.get("name") == "Retain GitHub runtime diagnostics")
                cleanup = next(s for s in steps if "--cleanup-owned" in s.get("run", ""))
                runtime, = [s for s in steps if s.get("name") == "Upload GitHub runtime evidence"]
                results = next(s for s in steps if s.get("id") == "fixture_results_upload")
                self.assertLess(steps.index(diagnostics), steps.index(cleanup))
                self.assertLess(steps.index(cleanup), steps.index(runtime))
                self.assertLess(steps.index(runtime), steps.index(results))
                self.assertEqual(runtime["if"], "always() && steps.imported-runtime.outcome != 'skipped' && "
                                 "matrix.shard != 'RecordsMediaUITests' && matrix.shard != 'SharedRecordsUITests'")
                self.assertIs(runtime["continue-on-error"], True)
                self.assertEqual(runtime["with"]["path"].splitlines(),
                                 [".build/github-ios-runtime", ".build/test-simulator-ownership.json"])

    def test_failed_result_upload_retries_only_the_same_non_media_files(self):
        workflow, _, _ = parse_workflow(Path(__file__).resolve().parents[1] /
                                       ".github/workflows/ios-fixtures.yml")
        steps = workflow["jobs"]["contributor-tests"]["steps"]
        upload = next(step for step in steps if step.get("id") == "fixture_results_upload")
        retry = next(step for step in steps if step.get("name") == "Retry fixture result upload")
        exclusion = "matrix.shard != 'RecordsMediaUITests' && matrix.shard != 'SharedRecordsUITests'"
        self.assertIn(exclusion, upload["if"])
        private = next(step for step in steps if step.get("name") == "Retain privacy-safe Records verification")
        self.assertIn("matrix.shard == 'SharedRecordsUITests'", private["if"])
        self.assertEqual(set(private["with"]["path"].splitlines()),
                         {".build/records-test-report.md", ".build/test-simulator-ownership.json", ".build/test-plan/"})
        self.assertEqual(retry["if"], "${{ !cancelled() && " + exclusion + " && "
                                    "steps.fixture_results_upload.outcome == 'failure' }}")
        self.assertTrue(upload["continue-on-error"])
        self.assertFalse(retry.get("continue-on-error", False))
        self.assertEqual(retry["uses"], upload["uses"])
        self.assertEqual(retry["with"]["path"], upload["with"]["path"])
        self.assertEqual(retry["with"]["name"], upload["with"]["name"] + "-retry")
        self.assertEqual(retry["with"]["if-no-files-found"], "error")


if __name__ == "__main__":
    unittest.main()
