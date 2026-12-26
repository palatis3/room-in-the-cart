"""Primary toolchain migration contracts; no native tool is executed."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from check_ci_workflows import (ARM_CODEQL_PROBE, SWIFT_CODEQL_JOB, FIXTURE_CONSUMER_RUNNER, FIXTURE_RUNNER,
                                A2_RUNNER, SWIFT_PACKAGES_JOB, SANITIZERS_JOB, RELEASE_BUILD_JOB, CORE_BUILD_JOB, A2_JOBS,
                                POLICY, ROUTED_NATIVE_JOBS, native_job, parse_workflow)
from check_ios_performance import compare_baseline

ROOT = Path(__file__).resolve().parents[1]
DEVELOPER = '/Applications/Xcode_27.1.app/Contents/Developer'
RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'


class Xcode27MigrationTests(unittest.TestCase):
    def test_every_native_job_migrates_except_required_supported_swift_security(self):
        seen = set()
        for path in (ROOT / '.github/workflows').glob('*.yml'):
            workflow, _, _ = parse_workflow(path)
            for name, job in workflow['jobs'].items():
                if not native_job(job):
                    continue
                key = (path.name, name)
                seen.add(key)
                env = {**workflow.get('env', {}), **job.get('env', {})}
                if key in (SWIFT_CODEQL_JOB, ARM_CODEQL_PROBE):
                    self.assertEqual(job['runs-on'], 'macos-15-intel' if key == SWIFT_CODEQL_JOB else 'macos-15')
                    self.assertEqual(env['DEVELOPER_DIR'], '/Applications/Xcode_26.3.app/Contents/Developer')
                    self.assertNotIn('CI_IPHONE_RUNTIME', env)
                    self.assertNotIn('CI_IPHONE_NAME', env)
                    init = next(s for s in job['steps'] if s.get('uses', '').startswith('github/codeql-action/init@'))
                    self.assertEqual(init['with']['build-mode'], 'manual')
                    self.assertEqual(init['with']['languages'], 'swift')
                else:
                    runner = A2_RUNNER if key in A2_JOBS else (FIXTURE_CONSUMER_RUNNER if name.endswith('-tests') else FIXTURE_RUNNER) if key in ROUTED_NATIVE_JOBS else 'xcode-27'
                    self.assertEqual(job['runs-on'], runner, key)
                    self.assertEqual(env['DEVELOPER_DIR'], DEVELOPER, key)
                    if key == ('ios-deep.yml', 'storekit'):
                        # Only execution uses the qualified PR compatibility runtime;
                        # the shared producer and every other native job retain 27.0.
                        self.assertNotIn('CI_IPHONE_RUNTIME', env)
                        self.assertEqual(env['REQUIRE_CURRENT_STOREKIT'], '${{ inputs.require_current_storekit }}')
                        self.assertEqual(sum(step.get('id') == 'storekit-runtime' for step in job['steps']), 1)
                    else:
                        self.assertEqual(env['CI_IPHONE_RUNTIME'], RUNTIME, key)
                    self.assertEqual(env['CI_IPHONE_NAME'], 'iPhone 17', key)
                    checkout = next(i for i, step in enumerate(job['steps'])
                                    if step.get('uses', '').startswith('actions/checkout@'))
                    guard = [i for i, step in enumerate(job['steps'])
                             if 'bash scripts/check_ci_xcode27.sh' in step.get('run', '').splitlines()]
                    self.assertEqual(guard, [checkout + 1], key)
                    self.assertNotIn('continue-on-error', job)
        self.assertEqual(seen, set(POLICY))
        self.assertFalse((ROOT / '.github/workflows/ios-xcode27.yml').exists())

    def test_routed_native_preflight_rejects_other_runtime_builds_on_both_providers(self):
        for workflow, name in sorted(ROUTED_NATIVE_JOBS):
            jobs = parse_workflow(ROOT / '.github/workflows' / workflow)[0]['jobs']
            step = next(s for s in jobs[name]['steps'] if s.get('name') == 'Require the reviewed Xcode 27.1 toolchain')
            command = step['run']
            self.assertIn('if [ "${RUNNER_ENVIRONMENT:-}" = self-hosted ]; then', command)
            self.assertIn('bitrise_xcode=/Applications/Xcode-27.1.0.app/Contents/Developer', command)
            self.assertIn('Build version 27A9275', command)
            if (workflow, name) in {RELEASE_BUILD_JOB, CORE_BUILD_JOB}:
                producer = jobs[name]
                self.assertEqual(producer['timeout-minutes'], 90 if name == 'ios-build' else 45)
                steps = producer['steps']
                cache = next(s for s in steps if s.get('id') == 'compilation-cache')
                self.assertEqual(cache['run'], 'bash scripts/activate_bitrise_xcode_cache.sh')
                self.assertEqual(cache['if'], "runner.environment == 'self-hosted' && vars.RITC_BITRISE_CACHE_ENABLED == 'true'")
                self.assertIs(cache['continue-on-error'], True)
                self.assertEqual(cache['timeout-minutes'], 3)
                warning = next(s for s in steps if s.get('name') == 'Report unavailable optional compilation cache')
                self.assertEqual(warning['if'], "steps.compilation-cache.outcome == 'failure'")
                self.assertIn('::warning::', warning['run'])
                build = next(s for s in steps if s.get('id') == 'build' or s.get('name') == 'Compile unsigned Release for iPhone')
                self.assertLess(steps.index(step), steps.index(cache))
                self.assertLess(steps.index(cache), steps.index(warning))
                self.assertLess(steps.index(warning), steps.index(build))
                self.assertNotIn('continue-on-error', build)
                self.assertNotIn('if', build)
                if name == 'ios-build':
                    self.assertIn('set -o pipefail', build['run'])
                    self.assertIn('build-for-testing', build['run'])
                else:
                    self.assertEqual(build['shell'], 'bash')  # GitHub's explicit bash shell retains -eo pipefail.
                    self.assertEqual(build['timeout-minutes'], 30)
                    self.assertIn('CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO archive', build['run'])
                    verify = next(s for s in steps if s.get('name') == 'Verify the archived iPhone app, embedded extensions and crash symbols')
                    self.assertLess(steps.index(build), steps.index(verify))
                    self.assertNotIn('if', verify)
                    self.assertIn('-archivePath .build/RoomInTheCart.xcarchive', build['run'])
                    self.assertIn('scripts/check_built_app.py .build/RoomInTheCart.xcarchive', verify['run'])
            for diagnostic in ('sw_vers', 'uname -m', '/Applications/Xcode*.app'):
                self.assertLess(command.index(diagnostic), command.index('bash scripts/check_ci_xcode27.sh'))
            if (workflow, name) in {SWIFT_PACKAGES_JOB, SANITIZERS_JOB}:
                # Both SwiftPM jobs run on the macOS host, without an iOS simulator.
                self.assertNotIn('runtime_identity', command)
                if (workflow, name) == SANITIZERS_JOB:
                    run = next(s for s in jobs[name]['steps'] if s.get('id') == 'package-tests')
                    self.assertIn('swift test --package-path "$package" --sanitize="$SANITIZER"', run['run'])
                    self.assertNotIn('xcodebuild test', run['run'])
                continue
            if (workflow, name) == ('ios-deep.yml', 'storekit'):
                # Billing checks its policy-selected OS after loading the shared products.
                setup = next(s for s in jobs[name]['steps'] if s.get('id') == 'storekit-runtime')
                self.assertIn('exact = [r for r in matches if r["buildversion"] == build]', setup['run'])
                continue
            code = command.split("python3 - <<'PYCODE'\n", 1)[1].rsplit('\nPYCODE', 1)[0]
            for version, build, passes in [('27.0', '24A434', True), ('27.0', '24A435', False), ('27.1', '24A434', False)]:
                with self.subTest(job=name, version=version, build=build), \
                        patch('select_ci_iphone.runtime_identity', return_value={'version': version, 'buildversion': build}) as identity, \
                        patch.dict(os.environ, {'CI_IPHONE_RUNTIME': RUNTIME}):
                    if passes:
                        exec(code, {})
                    else:
                        with self.assertRaises(SystemExit): exec(code, {})
                    identity.assert_called_once_with(RUNTIME)

    def test_actual_toolchain_guard_rejects_drift_without_running_native_tools(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)
            for name, text in [('uname', '#!/bin/sh\nprintf "%s\\n" "$FAKE_ARCH"\n'),
                               ('xcodebuild', '#!/bin/sh\nprintf "%s\\n" "$FAKE_XCODE"\n')]:
                file = path / name
                file.write_text(text)
                file.chmod(0o755)
            good = 'Xcode 27.1\nBuild version 27A9275'
            for developer, arch, xcode, expected in [(DEVELOPER, 'arm64', good, 0),
                    ('/Applications/Xcode.app/Contents/Developer', 'arm64', good, 1),
                    (DEVELOPER, 'x86_64', good, 1), (DEVELOPER, 'arm64', 'Xcode 27.2\nBuild version other', 1)]:
                result = subprocess.run(['/bin/bash', str(ROOT / 'scripts/check_ci_xcode27.sh')],
                    env={**os.environ, 'PATH': str(path) + ':/usr/bin:/bin', 'DEVELOPER_DIR': developer,
                         'FAKE_ARCH': arch, 'FAKE_XCODE': xcode}, capture_output=True, text=True)
                self.assertEqual(result.returncode, expected, result.stderr)

    def test_performance_release_cannot_inherit_old_environment_approval(self):
        baseline = json.loads((ROOT / 'scripts/ios_performance_baselines.json').read_text())
        old = baseline['profiles'][0]['environment']
        self.assertEqual(old['xcode'], 'Xcode 26.3\nBuild version 17C529')
        new = {**old, 'xcode': 'Xcode 27.1\nBuild version 27A9275', 'osVersion': '27.0'}
        with self.assertRaisesRegex(ValueError, 'exactly one approved baseline'):
            compare_baseline(baseline, new, 'launch', {'responsiveLaunchMedianSeconds': 1})
        release = parse_workflow(ROOT / '.github/workflows/release-checks.yml')[0]
        self.assertTrue(release['jobs']['performance']['with']['enforce_baselines'])
        performance = parse_workflow(ROOT / '.github/workflows/ios-performance.yml')[0]
        self.assertTrue(performance['on']['workflow_call']['inputs']['enforce_baselines']['default'])
        self.assertEqual(performance['env']['ENFORCE_BASELINES'],
                         "${{ inputs.enforce_baselines }}")
        gate = parse_workflow(ROOT / '.github/workflows/ci.yml')[0]['jobs']['ci-gate']
        self.assertIn('ios-swift-codeql', gate['needs'])


if __name__ == '__main__':
    unittest.main()
