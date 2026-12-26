"""Check that PR qualification and unfiltered release calls cover native inputs."""
from pathlib import Path
import unittest

from check_ci_workflows import parse_workflow
from select_ci_specialists import load_rules, selected_workflows

ROOT = Path(__file__).resolve().parents[1]
WORKFLOWS = ROOT / ".github/workflows"
SPECIALISTS = {"ios-deep.yml": "deep", "ios-fixtures.yml": "fixtures"}
APP_WORKFLOWS = (*SPECIALISTS, "ios-performance.yml")


def workflow(name):
    return parse_workflow(WORKFLOWS / name)[0]


def selects(name, changed_paths):
    if name in SPECIALISTS:
        rules = load_rules(ROOT / "scripts/ci_specialist_paths.json")
        return selected_workflows(changed_paths, rules)[SPECIALISTS[name]]
    patterns = workflow(name)["on"]["pull_request"]["paths"]
    return any(path.startswith(pattern[:-2]) if pattern.endswith("/**") else path == pattern
               for path in changed_paths for pattern in patterns)


class CITriggerCoverageTests(unittest.TestCase):
    def test_app_source_and_package_changes_keep_full_fixture_regressions(self):
        for workflow in ("ios-fixtures.yml",):
            for path in ("ios/App/FutureComposition.swift", "ios/Features/Dinners/FutureEditor.swift",
                         "ios/Packages/LocalStore/Sources/LocalStore/FutureStore.swift",
                         "ios/Tests/FutureModelTests.swift", "ios/UITests/FutureJourneyUITests.swift",
                         "ios/Resources/Localizable.xcstrings", "ios/RoomInTheCart.xcodeproj/project.pbxproj"):
                with self.subTest(workflow=workflow, path=path):
                    self.assertTrue(selects(workflow, [path]))

    def test_shared_generation_and_configuration_inputs_select_native_regressions(self):
        for workflow in ("ios-fixtures.yml",):
            for path in ("shared/contracts/theme.json", "shared/fixtures/checkout.json",
                         "config/public-contact.json", "scripts/generate_xcode_project.py",
                         "scripts/app_configuration.py", "scripts/select_ci_iphone.py",
                         "scripts/check_built_app.py", "scripts/check_ios_test_results.py"):
                with self.subTest(workflow=workflow, path=path):
                    self.assertTrue((ROOT / path).is_file(), path)
                    self.assertTrue(selects(workflow, [path]))

    def test_deep_checks_follow_billing_packages_and_shared_build_inputs(self):
        for path in ("ios/Features/Membership/MembershipStoreKit.swift",
                     "ios/Features/Household/HouseholdModel.swift",
                     "ios/App/MembershipCoordinator.swift", "ios/App/MembershipEntryView.swift",
                     "ios/App/RoomInTheCartApp.swift", "ios/Tests/MembershipTests.swift",
                     "ios/Tests/StoreKitScenarioTests.swift", "ios/Tests/LocalStoreKit.xctestplan",
                     "ios/Packages/LocalStore/Package.swift", "scripts/generate_xcode_project.py",
                     "scripts/app_configuration.py", "scripts/check_ci_xcode27.sh"):
            with self.subTest(path=path):
                self.assertTrue((ROOT / path).is_file(), path)
                self.assertTrue(selects("ios-deep.yml", [path]))
        for path in ("ios/Features/Dinners/FutureEditor.swift", "ios/UITests/FutureJourneyUITests.swift",
                     "scripts/test_app_scroll_observation.py", "docs/CURRENT-HANDOFF.md"):
            with self.subTest(path=path):
                self.assertFalse(selects("ios-deep.yml", [path]))
        self.assertTrue(selects("ios-deep.yml", ["docs/CURRENT-HANDOFF.md",
                                               "ios/Features/Membership/MembershipStoreKit.swift"]))

    def test_performance_is_explicit_and_still_mandatory_in_release(self):
        self.assertEqual(set(workflow("ios-performance.yml")["on"]), {"workflow_call", "workflow_dispatch"})
        release = workflow("release-checks.yml")["jobs"]
        self.assertEqual(release["performance"]["uses"], "./.github/workflows/ios-performance.yml")
        self.assertIs(release["performance"]["with"]["enforce_baselines"], True)

    def test_wire_contract_changes_select_native_integration(self):
        for path in ("shared/contracts/service-v1.d.ts", "service/src/repository.ts",
                     "ios/Packages/HouseholdClient/Package.swift", ".node-version",
                     "scripts/run_ios_native_wire.sh"):
            with self.subTest(path=path):
                self.assertTrue((ROOT / path).is_file(), path)
                self.assertTrue(selects("ios-native-wire.yml", [path]))

    def test_check_changes_select_their_own_workflow(self):
        for workflow in ("ios-deep.yml", "ios-fixtures.yml", "ios-native-wire.yml"):
            with self.subTest(workflow=workflow):
                self.assertTrue(selects(workflow, [f".github/workflows/{workflow}"]))

    def test_wire_and_staging_keep_path_filters_and_run_on_readiness(self):
        for name, job_id in (("ios-native-wire.yml", "native-wire"), ("ios-staging.yml", "staging-iphone")):
            with self.subTest(name=name):
                data = workflow(name)
                pr = data["on"]["pull_request"]
                self.assertEqual(set(pr["types"]), {"opened", "reopened", "synchronize", "ready_for_review",
                                                    "converted_to_draft", "edited"})
                self.assertIn(".github/workflows/" + name, pr["paths"])
                job = data["jobs"][job_id]
                condition = "!github.event.pull_request.draft && (github.event.action != 'edited' || github.event.changes.base)"
                if name == "ios-staging.yml":
                    condition += " && github.event.pull_request.head.repo.full_name == github.repository"
                self.assertEqual(job["if"], "github.event_name != 'pull_request' || (" + condition + ")")
                metadata = "github.event_name == 'pull_request' && github.event.action == 'edited' && !github.event.changes.base"
                self.assertIn(metadata + " && '-metadata' || ''", data["concurrency"]["group"])
                self.assertIn(metadata, job["name"])
                self.assertEqual(job["runs-on"], "xcode-27")

    def test_staging_build_boot_and_tests_have_separate_budgets_and_preserve_evidence(self):
        job = workflow("ios-staging.yml")["jobs"]["staging-iphone"]
        steps = job["steps"]
        phases = []
        for operation in ("build-for-testing", "boot_ios_simulator.py", "test-without-building"):
            matches = [i for i, step in enumerate(steps) if operation in step.get("run", "")]
            self.assertEqual(len(matches), 1, operation)
            phases.append(matches[0])
        self.assertLess(phases[0], phases[1])
        self.assertLess(phases[1], phases[2])
        budgets = [int(steps[i]["timeout-minutes"]) for i in phases]
        self.assertTrue(all(t > 0 for t in budgets))
        self.assertGreater(int(job["timeout-minutes"]), sum(budgets))
        self.assertTrue(all("$SIMULATOR_ID" in steps[i]["run"] for i in phases))
        after = steps[phases[-1] + 1:]
        self.assertTrue(any("check_ios_test_results.py" in step.get("run", "")
                            and "--expected-count 4" in step["run"] for step in after))
        self.assertTrue(any(step.get("uses", "").startswith("actions/upload-artifact@")
                            and "always()" in step.get("if", "")
                            and step["with"]["path"] == ".build/staging-results/" for step in after))

    def test_docs_only_and_mixed_changes_remain_distinct(self):
        docs = ["README.md", "docs/CURRENT-HANDOFF.md", "docs/evidence/native/new-result.json"]
        for workflow in ("ios-fixtures.yml",):
            with self.subTest(workflow=workflow):
                self.assertFalse(selects(workflow, docs))
                self.assertTrue(selects(workflow, docs + ["ios/App/FutureComposition.swift"]))

    def test_required_core_security_and_release_entry_points_stay_unfiltered(self):
        for name in ("ci.yml", "security.yml"):
            triggers = workflow(name)["on"]
            self.assertIn("pull_request", triggers)
            self.assertIn("workflow_dispatch", triggers)
            self.assertFalse(set(triggers["pull_request"] or {}) - {"types"})
        security_pr = workflow("security.yml")["on"]["pull_request"] or {}
        if "types" in security_pr:
            self.assertTrue({"opened", "reopened", "synchronize"} <= set(security_pr["types"]))
        lifecycle = workflow("ci.yml")["on"]["pull_request"]["types"]
        self.assertEqual(set(lifecycle), {"opened", "reopened", "synchronize", "ready_for_review",
                                          "converted_to_draft", "edited", "labeled"})

        release_jobs = workflow("release-checks.yml")["jobs"]
        callers = {job["uses"]: job_id for job_id, job in release_jobs.items() if "uses" in job}
        for name in (*APP_WORKFLOWS, "ios-native-wire.yml"):
            self.assertTrue({"workflow_dispatch", "workflow_call"} <= set(workflow(name)["on"]))
            reusable = "./.github/workflows/" + name
            self.assertIn(reusable, callers)
            caller = callers[reusable]
            self.assertNotIn("if", release_jobs[caller], name)
            self.assertIn(caller, release_jobs["release-checks"]["needs"], name)
        self.assertIs(release_jobs["diagnostics"]["with"]["require_current_storekit"], True)

    def test_specialists_have_one_ready_pr_caller_and_no_independent_pr_launch(self):
        core_jobs = workflow("ci.yml")["jobs"]
        for name, family in SPECIALISTS.items():
            with self.subTest(name=name):
                self.assertEqual(set(workflow(name)["on"]), {"workflow_dispatch", "workflow_call"})
                self.assertEqual([job_id for job_id, job in core_jobs.items()
                                  if job.get("uses") == "./.github/workflows/" + name], ["pr-" + family])
                self.assertIn("pr-" + family, core_jobs["ci-gate"]["needs"])
                caller = core_jobs["pr-" + family]
                self.assertEqual(caller["needs"], "source-checks")
                self.assertEqual(caller["if"], f"needs.source-checks.outputs.pr_{family} == 'true'")
                self.assertEqual(core_jobs["source-checks"]["outputs"]["pr_" + family],
                                 "${{ steps.pr-specialist-plan.outputs." + family + " }}")
        self.assertIs(core_jobs["pr-deep"]["with"]["require_current_storekit"], False)
        self.assertNotIn("with", core_jobs["pr-fixtures"])
        classifier = next(step for step in core_jobs["source-checks"]["steps"] if step.get("id") == "pr-specialist-plan")
        self.assertEqual(set(classifier["if"].split(" && ")),
                         {"github.event_name == 'pull_request'", "steps.qualification.outputs.scope == 'full'"})
        self.assertIn('scripts/select_ci_specialists.py --base "$PR_BASE" --head "$PR_HEAD" --merge "$GITHUB_SHA"',
                      classifier["run"])


if __name__ == "__main__":
    unittest.main()
