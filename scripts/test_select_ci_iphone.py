#!/usr/bin/env python3
"""Owned simulator provisioning checks; all simctl calls are mocked."""
import copy
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from select_ci_iphone import cleanup, main, provision, select_iphone

RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-26-2'
TYPE = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'
SOURCE = '11111111-1111-4111-8111-111111111111'
CREATED = '22222222-2222-4222-8222-222222222222'


class OwnedSimulatorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.receipt = self.root / 'test-simulator-ownership.json'
        self.env_file = self.root / 'environment'
        self.env = {'GITHUB_REPOSITORY': 'example/project', 'GITHUB_RUN_ID': '42', 'GITHUB_RUN_ATTEMPT': '2',
                    'GITHUB_JOB': 'ios-tests', 'TEST_SHARD': 'ui-01', 'DEVELOPER_DIR': '/Applications/Xcode_26.3.app/Contents/Developer',
                    'GITHUB_ENV': str(self.env_file)}
        self.environment = patch.dict(os.environ, self.env)
        self.environment.start(); self.addCleanup(self.environment.stop)
        os.environ.pop('SIMULATOR_ID', None)
        self.inventory = {RUNTIME: [{'name': 'iPhone 17', 'udid': SOURCE, 'isAvailable': True,
                                     'deviceTypeIdentifier': TYPE, 'state': 'Shutdown'}]}
        self.original = copy.deepcopy(self.inventory)
        self.runtimes = [{'identifier': RUNTIME, 'version': '26.2', 'buildversion': '23C54',
                          'bundlePath': '/Runtime/iOS26.2.simruntime', 'isAvailable': True}]
        self.calls = []
        self.created_id = CREATED
        self.runtime = RUNTIME
        self.creation_argument = RUNTIME
        self.create_error = None
        self.after_create = lambda device: None
        self.mock = patch('select_ci_iphone.subprocess.run', side_effect=self.run_simctl)
        self.mock.start(); self.addCleanup(self.mock.stop)

    def run_simctl(self, command, **kwargs):
        self.assertEqual(command[:2], ['xcrun', 'simctl'])
        self.assertEqual(kwargs, {'check': True, 'capture_output': True, 'text': True})
        args = command[2:]; self.calls.append(args)
        if args == ['list', 'runtimes', '-j']:
            result = json.dumps({'runtimes': self.runtimes})
        elif args == ['list', 'devices', '-j']:
            result = json.dumps({'devices': self.inventory})
        elif args[0] == 'create':
            if self.create_error: raise self.create_error
            self.assertEqual(args[2:], [TYPE, self.creation_argument])
            if self.created_id != SOURCE:
                device = {'name': args[1], 'udid': self.created_id, 'isAvailable': True,
                          'deviceTypeIdentifier': TYPE, 'state': 'Shutdown'}
                self.inventory[self.runtime].append(device); self.after_create(device)
            result = self.created_id + '\n'
        elif args[0] in ('shutdown', 'delete'):
            self.assertEqual(args[1:], [CREATED], 'Only the created UUID may be mutated')
            if args[0] == 'shutdown': self.inventory[self.runtime][1]['state'] = 'Shutdown'
            else: self.inventory[self.runtime] = [d for d in self.inventory[self.runtime] if d['udid'] != CREATED]
            result = ''
        else:
            self.fail(f'Unexpected simulator command: {args}')
        return subprocess.CompletedProcess(command, 0, stdout=result)

    def create(self):
        return provision(copy.deepcopy(self.original), self.receipt)

    def configure_ios27(self, provider):
        self.runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        self.original = {self.runtime: copy.deepcopy(self.original[RUNTIME])}
        self.inventory = copy.deepcopy(self.original)
        bundle = self.root / 'iOS27.simruntime'
        (bundle / 'Contents/Resources/RuntimeRoot').mkdir(parents=True)
        self.runtimes = [{'identifier': self.runtime, 'version': '27.0', 'buildversion': '24A434',
                          'bundlePath': str(bundle), 'isAvailable': True}]
        self.creation_argument = str(bundle) if provider == 'github-hosted' else self.runtime
        os.environ['RUNNER_ENVIRONMENT'] = provider
        return bundle

    def test_github27_owned_device_uses_exact_existing_bundle_and_retains_cleanup_ownership(self):
        bundle = self.configure_ios27('github-hosted')
        receipt = self.create()
        self.assertEqual(receipt['creationRuntimeArgument'], str(bundle))
        self.assertTrue(receipt['runtimeFilesystem']['runtimeRootExists'])
        self.assertEqual(receipt['runtime']['buildversion'], '24A434')
        cleanup(self.receipt)
        self.assertEqual(self.inventory, self.original)
        self.assertEqual([c for c in self.calls if c[0] in ('shutdown', 'delete')], [['delete', CREATED]])

    def test_bitrise27_owned_device_keeps_runtime_identifier_argument(self):
        self.configure_ios27('self-hosted')
        receipt = self.create()
        self.assertNotIn('creationRuntimeArgument', receipt)
        self.assertEqual(next(c[-1] for c in self.calls if c[0] == 'create'), self.runtime)

    def test_github26_owned_device_keeps_existing_identifier_path(self):
        os.environ['RUNNER_ENVIRONMENT'] = 'github-hosted'
        receipt = self.create()
        self.assertNotIn('creationRuntimeArgument', receipt)
        self.assertEqual(next(c[-1] for c in self.calls if c[0] == 'create'), RUNTIME)

    def test_missing_github27_runtime_root_records_failure_without_creation_or_fallback(self):
        bundle = self.configure_ios27('github-hosted')
        (bundle / 'Contents/Resources/RuntimeRoot').rmdir()
        with self.assertRaisesRegex(ValueError, 'bundle/root unavailable'):
            self.create()
        receipt = json.loads(self.receipt.read_text())
        self.assertEqual(receipt['creationStatus'], 'failed')
        self.assertFalse(receipt['runtimeFilesystem']['runtimeRootExists'])
        self.assertIsNone(receipt['createdUDID'])
        self.assertFalse(any(c[0] == 'create' for c in self.calls))
        cleanup(self.receipt)
        self.assertFalse(any(c[0] in ('shutdown', 'delete') for c in self.calls))

    def test_legacy_selection_and_environment_output_make_no_simctl_calls(self):
        older = 'com.apple.CoreSimulator.SimRuntime.iOS-18-5'
        data = copy.deepcopy(self.original)
        data[older] = [{'name': 'iPhone 17', 'isAvailable': True, 'udid': 'older'}]
        data[RUNTIME].insert(0, {'name': 'iPhone 16', 'isAvailable': True, 'udid': 'other'})
        with patch('sys.argv', ['select_ci_iphone.py']), patch('sys.stdin', io.StringIO(json.dumps({'devices': data}))):
            main()
        self.assertEqual(self.env_file.read_text(), f'SIMULATOR_ID={SOURCE}\n')
        self.assertEqual(select_iphone(data)[0], RUNTIME)
        self.assertEqual(self.calls, [])

    def test_explicit_runtime_device_pin_beats_newer_duo_and_never_falls_back(self):
        data = copy.deepcopy(self.original)
        data['com.apple.CoreSimulator.SimRuntime.iOS-27-1'] = [
            {'name': 'iPhone Duo', 'isAvailable': True, 'udid': 'newer'}]
        self.assertEqual(select_iphone(data, RUNTIME, 'iPhone 17')[1]['udid'], SOURCE)
        for runtime, name in [(RUNTIME, 'iPhone missing'), ('missing', 'iPhone 17'),
                              (RUNTIME, None), (None, 'iPhone 17')]:
            with self.subTest(runtime=runtime, name=name), self.assertRaises(ValueError):
                select_iphone(data, runtime, name)
        with patch.dict(os.environ, {'CI_IPHONE_RUNTIME': RUNTIME, 'CI_IPHONE_NAME': 'iPhone 17'}), \
             patch('sys.argv', ['select_ci_iphone.py']), patch('sys.stdin', io.StringIO(json.dumps({'devices': data}))):
            main()
        self.assertEqual(self.env_file.read_text(), f'SIMULATOR_ID={SOURCE}\n')
        self.assertEqual(self.calls, [])

    def test_owned_device_provisioning_honors_same_runtime_pin(self):
        self.original['com.apple.CoreSimulator.SimRuntime.iOS-27-1'] = [
            {'name': 'iPhone Duo', 'isAvailable': True, 'udid': 'newer'}]
        with patch.dict(os.environ, {'CI_IPHONE_RUNTIME': RUNTIME, 'CI_IPHONE_NAME': 'iPhone 17'}):
            receipt = self.create()
        self.assertEqual(receipt['runtime']['identifier'], RUNTIME)
        self.assertEqual(receipt['deviceTypeIdentifier'], TYPE)

    def test_create_binds_exact_runtime_type_and_owner_then_deletes_only_owned_uuid(self):
        receipt = self.create()
        self.assertEqual(receipt['runtime'], {k: self.runtimes[0][k] for k in ('identifier', 'version', 'buildversion', 'bundlePath')})
        self.assertEqual(receipt['owner'], {k: v for k, v in self.env.items() if k != 'GITHUB_ENV'})
        self.assertEqual(receipt['sourceUDID'], SOURCE)
        self.assertEqual(receipt['createdUDID'], CREATED)
        self.assertEqual(receipt['creationStatus'], 'verified')
        self.assertEqual(self.env_file.read_text(), f'SIMULATOR_ID={CREATED}\n')
        self.inventory[RUNTIME][1]['state'] = 'Booted'
        os.environ['SIMULATOR_ID'] = CREATED
        cleanup(self.receipt)
        self.assertEqual(self.inventory, self.original)
        self.assertEqual(json.loads(self.receipt.read_text())['cleanup']['status'], 'deleted')
        self.assertEqual([c for c in self.calls if c[0] in ('shutdown', 'delete')],
                         [['shutdown', CREATED], ['delete', CREATED]])
        cleanup(self.receipt)
        self.assertEqual(json.loads(self.receipt.read_text())['cleanup']['status'], 'already-absent')

    def test_ambiguous_runtime_build_or_missing_identity_refuses_before_creation(self):
        for runtimes in ([self.runtimes[0], {**self.runtimes[0], 'buildversion': '23C52'}],
                         [{**self.runtimes[0], 'isAvailable': False}],
                         [{k: v for k, v in self.runtimes[0].items() if k != 'buildversion'}]):
            with self.subTest(runtimes=runtimes):
                self.runtimes = runtimes
                self.calls.clear()
                with self.assertRaises(ValueError): self.create()
                self.assertFalse(self.env_file.exists())
                self.assertFalse(any(c[0] == 'create' for c in self.calls))

    def test_creation_failure_or_returned_image_uuid_never_falls_back(self):
        self.create_error = subprocess.CalledProcessError(1, ['xcrun', 'simctl', 'create'],
                                                        stderr='Simulator creation failed: exact cause')
        with self.assertRaises(subprocess.CalledProcessError): self.create()
        self.assertFalse(self.env_file.exists())
        self.assertIsNone(json.loads(self.receipt.read_text())['createdUDID'])
        self.assertEqual(json.loads(self.receipt.read_text())['creationStderr'],
                         'Simulator creation failed: exact cause')
        cleanup(self.receipt)
        self.assertFalse(any(c[0] in ('shutdown', 'delete') for c in self.calls))
        self.receipt.unlink(); self.create_error = None; self.created_id = SOURCE
        with self.assertRaisesRegex(ValueError, 'already present'): self.create()
        cleanup(self.receipt)
        self.assertFalse(self.env_file.exists())
        self.assertFalse(any(c[0] in ('shutdown', 'delete') for c in self.calls))

    def test_post_creation_identity_mismatch_is_not_published_or_deleted(self):
        self.after_create = lambda device: device.update(deviceTypeIdentifier='com.apple.CoreSimulator.SimDeviceType.iPhone-16')
        with self.assertRaisesRegex(ValueError, 'does not match'): self.create()
        self.assertFalse(self.env_file.exists())
        self.assertEqual(json.loads(self.receipt.read_text())['createdUDID'], CREATED)
        with self.assertRaisesRegex(ValueError, 'does not match'): cleanup(self.receipt)
        self.assertEqual(json.loads(self.receipt.read_text())['cleanup']['status'], 'failed')
        self.assertFalse(any(c[0] in ('shutdown', 'delete') for c in self.calls))

    def test_missing_type_refuses_creation_and_environment_write_failure_keeps_cleanup_identity(self):
        del self.original[RUNTIME][0]['deviceTypeIdentifier']
        with self.assertRaisesRegex(ValueError, 'exact device type'): self.create()
        self.assertEqual(self.calls, [])
        self.original[RUNTIME][0]['deviceTypeIdentifier'] = TYPE
        self.env_file.mkdir()  # Creation succeeds, but publishing its UUID cannot.
        with self.assertRaises(OSError): self.create()
        receipt = json.loads(self.receipt.read_text())
        self.assertEqual(receipt['creationStatus'], 'failed')
        self.assertEqual(receipt['createdUDID'], CREATED)
        cleanup(self.receipt)
        self.assertEqual(self.inventory, self.original)

    def test_cleanup_refuses_foreign_owner_source_uuid_name_or_environment(self):
        self.create(); original = self.receipt.read_text()
        mutations = [lambda r: r['owner'].update(GITHUB_RUN_ATTEMPT='3'),
                     lambda r: r.update(createdUDID=SOURCE), lambda r: r.update(createdName='iPhone 17')]
        for mutate in mutations:
            with self.subTest(mutate=mutate):
                row = json.loads(original); mutate(row); self.receipt.write_text(json.dumps(row)); self.calls.clear()
                with self.assertRaises(ValueError): cleanup(self.receipt)
                self.assertEqual(self.calls, [])
        self.receipt.write_text(original); os.environ['SIMULATOR_ID'] = SOURCE
        with self.assertRaisesRegex(ValueError, 'environment'): cleanup(self.receipt)
        self.assertEqual(self.calls, [])

    def test_cleanup_refuses_runtime_change_and_device_change_without_mutation(self):
        self.create()
        self.runtimes[0]['buildversion'] = '23C52'; self.calls.clear()
        with self.assertRaisesRegex(ValueError, 'runtime identity changed'): cleanup(self.receipt)
        self.assertFalse(any(c[0] in ('shutdown', 'delete') for c in self.calls))
        self.runtimes[0]['buildversion'] = '23C54'; self.inventory[RUNTIME][1]['name'] = 'unrelated'; self.calls.clear()
        with self.assertRaisesRegex(ValueError, 'does not match'): cleanup(self.receipt)
        self.assertFalse(any(c[0] in ('shutdown', 'delete') for c in self.calls))

    def test_no_receipt_or_symlink_or_existing_receipt_never_mutates_devices(self):
        cleanup(self.receipt)
        target = self.root / 'retained-original'; target.write_text('original')
        self.receipt.symlink_to(target)
        with self.assertRaises(ValueError): cleanup(self.receipt)
        with self.assertRaises(ValueError): self.create()
        self.assertEqual(target.read_text(), 'original')
        self.assertEqual(self.calls, [])

    def test_shutdown_failure_is_retained_and_never_followed_by_delete(self):
        self.create(); self.inventory[RUNTIME][1]['state'] = 'Booted'
        original = self.run_simctl
        def fail_shutdown(command, **kwargs):
            if command[2] == 'shutdown': raise subprocess.CalledProcessError(1, command)
            return original(command, **kwargs)
        with patch('select_ci_iphone.subprocess.run', side_effect=fail_shutdown):
            with self.assertRaises(subprocess.CalledProcessError): cleanup(self.receipt)
        self.assertEqual(json.loads(self.receipt.read_text())['cleanup']['status'], 'failed')
        self.assertFalse(any(c[0] == 'delete' for c in self.calls))
        self.assertEqual(len(self.inventory[RUNTIME]), 2)


class OwnedSimulatorWorkflowTests(unittest.TestCase):
    def test_shell_isolation_selects_only_exact_shards_without_fallback(self):
        from check_ci_workflows import parse_workflow
        root = Path(__file__).resolve().parents[1]
        isolated = [('ci.yml', 'ios-tests', ('ui-01', 'ui-05', 'ui-13', 'ui-14')),
                    ('ios-fixtures.yml', 'contributor-tests', ('contributor-balanced-01', 'SharedFallbackUITests')),
                    ('ci.yml', 'ios-build', ()),
                    ('ios-fixtures.yml', 'build-contributor', ()),
                    ('ios-fixtures.yml', 'build-dinner', ())]
        # Reproduce hosted source-check inheritance even when this module runs locally.
        with patch.dict(os.environ, RUNNER_ENVIRONMENT='github-hosted', GITHUB_ACTIONS='true'), \
             tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            # Run the actual workflow shell with inert CLI replacements only.
            for name, source in {
                'swift': '#!/bin/sh\nexit 0\n',
                'xcrun': '#!/bin/sh\nprintf \'{"devices":{}}\\n\'\n',
                'python3': '#!/bin/sh\ncat >/dev/null\nprintf "%s\\n" "$@" >> "$CAPTURE"\nexit "${SELECTOR_EXIT:-0}"\n',
            }.items():
                executable = folder / name
                executable.write_text(source); executable.chmod(0o755)
            for workflow_name, job, owned_shards in isolated:
                workflow, _, _ = parse_workflow(root / '.github/workflows' / workflow_name)
                shell = next(s['run'] for s in workflow['jobs'][job]['steps'] if '--create-owned' in s.get('run', ''))
                for provider in (None, 'self-hosted', 'github-hosted'):
                    for shard in ['models', *[f'ui-{i:02d}' for i in range(1, 14)],
                                  *[f'contributor-balanced-{i:02d}' for i in range(1, 11)],
                                  'RecordsMediaUITests', 'SharedDeliveryUITests-recovery-cook-and-closeout',
                                  'SharedFallbackUITests', *[shard + '-extra' for shard in owned_shards], '']:
                        with self.subTest(workflow=workflow_name, provider=provider, shard=shard):
                            capture = folder / 'arguments'; capture.write_text('')
                            env = dict(os.environ, PATH=str(folder) + ':/usr/bin:/bin', CAPTURE=str(capture),
                                       TEST_SHARD=shard, SELECTOR_EXIT='0')
                            if provider is None:
                                env.pop('RUNNER_ENVIRONMENT', None)
                            else:
                                env['RUNNER_ENVIRONMENT'] = provider
                            result = subprocess.run(['/bin/bash', '-eo', 'pipefail', '-c', shell], env=env,
                                                    capture_output=True, text=True, timeout=10)
                            self.assertEqual(result.returncode, 0, result.stderr)
                            expected = ['scripts/select_ci_iphone.py']
                            if provider == 'github-hosted' or shard in owned_shards:
                                expected += ['--create-owned', '.build/test-simulator-ownership.json']
                            self.assertEqual(capture.read_text().splitlines(), expected)
                    failure_shards = (*owned_shards, 'models') if provider == 'github-hosted' else owned_shards
                    for shard in failure_shards:
                        with self.subTest(workflow=workflow_name, provider=provider, failure=shard):
                            capture.write_text(''); env.update(TEST_SHARD=shard, SELECTOR_EXIT='17')
                            result = subprocess.run(['/bin/bash', '-eo', 'pipefail', '-c', shell], env=env,
                                                    capture_output=True, text=True, timeout=10)
                            self.assertEqual(result.returncode, 17)
                            self.assertEqual(capture.read_text().splitlines(),
                                             ['scripts/select_ci_iphone.py', '--create-owned', '.build/test-simulator-ownership.json'])

    def test_simulator_jobs_opt_in_and_cleanup_precedes_receipt_upload(self):
        from check_ci_workflows import parse_workflow
        root = Path(__file__).resolve().parents[1]
        producers = {('ci.yml', 'ios-build'), ('ios-fixtures.yml', 'build-contributor'),
                     ('ios-fixtures.yml', 'build-dinner')}
        expected = producers | {('ci.yml', 'ios-tests'), ('ios-fixtures.yml', 'contributor-tests'),
                    ('ios-fixtures.yml', 'dinner-tests'), ('ios-performance.yml', 'performance-tests')}
        observed = set()
        default_callers = set()
        for path in sorted((root / '.github/workflows').glob('*.yml')):
            workflow, _, _ = parse_workflow(path)
            for job_name, job in workflow['jobs'].items():
                key = (path.name, job_name)
                steps = job.get('steps', [])
                if key in {('ios-fixtures.yml', 'contributor-tests'), ('ios-fixtures.yml', 'dinner-tests')}:
                    # The optional second booking has an independent workspace and receipt.
                    start = next(i for i, step in enumerate(steps) if step.get('id') == 'paired_device')
                    paired = steps[start:]
                    steps = steps[:start]
                    create, = [step for step in paired if '--create-owned' in step.get('run', '')]
                    clean, = [step for step in paired if '--cleanup-owned' in step.get('run', '')]
                    native, = [step for step in paired if 'scripts/run_ios_test_shard.sh' in step.get('run', '')]
                    self.assertTrue(create['run'].strip().endswith('--create-owned .build/test-simulator-ownership.json'))
                    self.assertIn('cd .build/fixture-pair', create['run'])
                    self.assertIn('--cleanup-owned .build/fixture-pair/.build/test-simulator-ownership.json', clean['run'])
                    self.assertLess(paired.index(create), paired.index(native))
                    self.assertLess(paired.index(native), paired.index(clean))
                    for i, step in enumerate(paired):
                        if 'actions/upload-artifact@' in step.get('uses', ''):
                            self.assertLess(paired.index(clean), i)
                            self.assertIn('.build/fixture-pair/.build/test-*.json', step['with']['path'].splitlines())
                create = [i for i, s in enumerate(steps) if '--create-owned' in s.get('run', '')]
                clean = [i for i, s in enumerate(steps) if '--cleanup-owned' in s.get('run', '')]
                if key not in expected:
                    self.assertEqual(create, [], key); self.assertEqual(clean, [], key)
                    for step in steps:
                        for line in step.get('run', '').splitlines():
                            if 'python3 scripts/select_ci_iphone.py' in line:
                                self.assertTrue(line.rstrip().endswith('python3 scripts/select_ci_iphone.py'), key)
                                default_callers.add(key)
                    continue
                observed.add(key)
                self.assertEqual(len(create), 1); self.assertEqual(len(clean), 1)
                self.assertEqual(steps[create[0]]['timeout-minutes'], 8)
                if key in producers:
                    build = next(i for i, s in enumerate(steps) if s.get('id') == 'build')
                    self.assertLess(create[0], build)
                    self.assertLess(build, clean[0])
                    self.assertEqual(steps[clean[0]]['if'], "always() && runner.environment == 'github-hosted'")
                    self.assertEqual(steps[clean[0]]['timeout-minutes'], 2)
                    evidence = next(i for i, s in enumerate(steps) if s.get('name') == 'Upload GitHub runtime evidence')
                    self.assertLess(clean[0], evidence)
                    self.assertIn('.build/test-simulator-ownership.json', steps[evidence]['with']['path'].splitlines())
                    continue
                performance = key == ('ios-performance.yml', 'performance-tests')
                boot_command = 'scripts/prepare_ios_performance_simulator.py' if performance else 'scripts/prepare_ios_simulator.sh wait'
                test_command = 'test-without-building' if performance else 'bash scripts/run_ios_test_shard.sh'
                boot = next(i for i, s in enumerate(steps) if boot_command in s.get('run', ''))
                run = next(i for i, s in enumerate(steps) if test_command in s.get('run', ''))
                self.assertLess(create[0], boot); self.assertLess(boot, run); self.assertLess(run, clean[0])
                self.assertEqual(steps[boot]['timeout-minutes'], 8)
                if key == ('ci.yml', 'ios-tests'):
                    self.assertEqual(steps[run]['timeout-minutes'],
                                     "${{ inputs.ios_scope != 'dinner' && matrix.expected_count > 1 && 50 || 40 }}")
                else:
                    self.assertEqual(steps[run]['timeout-minutes'], 30 if performance else 40)
                self.assertEqual(steps[clean[0]]['if'], 'always() && inputs.fresh_performance_simulator' if performance else 'always()')
                self.assertEqual(steps[clean[0]]['timeout-minutes'], 2)
                for i, step in enumerate(steps):
                    if step.get('name') == 'Retain speech runtime diagnostics': self.assertLess(i, clean[0])
                    if 'actions/upload-artifact@' not in step.get('uses', ''): continue
                    self.assertLess(clean[0], i)
                    paths = step['with']['path'].splitlines()
                    if performance:
                        self.assertEqual(paths, ["${{ inputs.observe_app_scroll_signposts && (steps.observation_archive.outputs.artifact_path || '.build/app-observation-portable/report/') || '.build/performance/' }}"])
                    else:
                        self.assertTrue({'.build/test-simulator-ownership.json', '.build/test-*.json'}.intersection(paths),
                                        f'{key}: upload must include the simulator ownership receipt')
        self.assertEqual(observed, expected)
        self.assertIn(('ios-performance.yml', 'performance-build'), default_callers)


if __name__ == '__main__':
    unittest.main()
