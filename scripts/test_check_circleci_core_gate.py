import copy
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from check_ci_workflows import parse_workflow
from check_circleci_core_gate import CIRCLECI_BOT_ID, CONTEXTS, completed_workflow, main

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = '5c182c81-7749-4e37-87ff-130ed7bbb144'
JOB = 'b3fe4b21-713f-4773-8825-0a5df824cb3c'
TARGET = f'https://app.circleci.com/workflow/{WORKFLOW}/job/{JOB}'


class CircleGateTests(unittest.TestCase):
    def setUp(self):
        self.statuses = [dict(context=name, creator={'id': CIRCLECI_BOT_ID}, state='success',
                              target_url=TARGET) for name in CONTEXTS]
        self.workflow = parse_workflow(ROOT / '.github/workflows/ci.yml')[0]

    def test_accepts_one_complete_workflow_and_requires_latest_status(self):
        self.assertEqual(completed_workflow(self.statuses), WORKFLOW)
        self.assertIsNone(completed_workflow(self.statuses[1:]))
        for state in ('pending', 'failure', 'error', 'cancelled'):
            statuses = [dict(self.statuses[0], state=state), *self.statuses]
            if state == 'pending':
                self.assertIsNone(completed_workflow(statuses))
            else:
                with self.assertRaises(ValueError):
                    completed_workflow(statuses)
        for changed in ({'creator': {'id': 123}}, {'target_url': 'https://example.com/'},
                        {'target_url': TARGET.replace(WORKFLOW, JOB)}):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                completed_workflow([dict(self.statuses[0], **changed), *self.statuses])

    def test_reads_all_pages_for_the_immutable_dispatch_sha(self):
        sha = '1' * 40
        with patch.dict(os.environ, GITHUB_SHA=sha), patch('subprocess.check_output',
                return_value=json.dumps([self.statuses[:1], self.statuses[1:]])) as gh:
            main()
        gh.assert_called_once_with(['gh', 'api', '--paginate', '--slurp',
                                    f'repos/palatis3/room-in-the-cart/commits/{sha}/statuses?per_page=100'], text=True)
        with patch.dict(os.environ, GITHUB_SHA='main'), patch('subprocess.check_output') as gh:
            with self.assertRaises(ValueError):
                main()
            gh.assert_not_called()

    def test_provider_selection_requires_a_trusted_exact_candidate(self):
        inputs = self.workflow['on']['workflow_dispatch']['inputs']['ios_provider']
        self.assertEqual(inputs['options'], ['github', 'circleci'])
        self.assertEqual(inputs['default'], 'github')
        self.assertNotIn('ios_provider', self.workflow['on']['workflow_call']['inputs'])
        jobs = self.workflow['jobs']
        route = next(s for s in jobs['source-checks']['steps'] if s.get('id') == 'route')
        self.assertEqual(route['env']['IOS_PROVIDER'], "${{ inputs.ios_provider || 'github' }}")
        self.assertEqual(route['env']['CORE_SCOPE'], '${{ steps.qualification.outputs.scope }}')
        canonical = dict(IOS_PROVIDER='circleci', GITHUB_EVENT_NAME='workflow_dispatch',
                         GITHUB_REPOSITORY='palatis3/room-in-the-cart',
                         GITHUB_REF='refs/heads/codex/circleci-performance', IOS_SCOPE='full',
                         RELEASE_METADATA='', RITC_GITHUB_MAC_ONLY='true', GITHUB_SHA='1' * 40,
                         CIRCLECI_PR_HEAD_SHA='', PR_HEAD_SHA='', PR_REPO='', CORE_SCOPE='full')
        pr = dict(IOS_PROVIDER='github', GITHUB_EVENT_NAME='pull_request',
                  PR_REPO=canonical['GITHUB_REPOSITORY'], PR_HEAD_SHA='3' * 40, CIRCLECI_PR_HEAD_SHA='3' * 40)
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / 'out'
            for changes, expected in [
                ({}, 'circleci'), ({'IOS_PROVIDER': 'github'}, 'github'), ({'IOS_PROVIDER': 'bogus'}, None),
                ({'GITHUB_EVENT_NAME': 'pull_request'}, None), ({'GITHUB_EVENT_NAME': 'workflow_call'}, None),
                ({'GITHUB_EVENT_NAME': 'push'}, None), ({'GITHUB_REPOSITORY': 'someone/fork'}, None),
                ({'GITHUB_REF': 'refs/heads/main'}, None), ({'GITHUB_REF': 'refs/tags/codex/circleci-performance'}, None),
                ({'IOS_SCOPE': 'dinner'}, None), ({'RELEASE_METADATA': 'true'}, None),
                (pr, 'circleci'), ({**pr, 'CORE_SCOPE': 'draft-linux'}, 'github'),
                ({**pr, 'CORE_SCOPE': 'draft-smoke'}, 'github'), ({**pr, 'CORE_SCOPE': 'metadata'}, 'github'),
                ({**pr, 'CORE_SCOPE': ''}, 'github'), ({**pr, 'CORE_SCOPE': 'invalid'}, 'github'),
                ({**pr, 'CIRCLECI_PR_HEAD_SHA': '2' * 40}, 'github'),
                ({**pr, 'CIRCLECI_PR_HEAD_SHA': ''}, 'github'),
                ({**pr, 'CIRCLECI_PR_HEAD_SHA': canonical['GITHUB_SHA']}, 'github'), ({**pr, 'PR_REPO': 'someone/fork'}, 'github'),
                ({**pr, 'GITHUB_EVENT_NAME': 'push'}, 'github'), ({**pr, 'RELEASE_METADATA': 'true'}, 'github'),
                ({**pr, 'GITHUB_EVENT_NAME': 'workflow_dispatch'}, 'github'),
            ]:
                with self.subTest(changes=changes):
                    output.write_text('')
                    result = subprocess.run(['bash', '-e', '-c', route['run']], capture_output=True,
                        env={**os.environ, **canonical, **changes, 'GITHUB_OUTPUT': str(output)})
                    self.assertEqual(result.returncode == 0, expected is not None)
                    self.assertEqual(output.read_text(), f'provider={expected}\n' if expected else '')
        full = "needs.source-checks.outputs.core_scope == 'full'"
        self.assertEqual(set(jobs['swift-packages']['if'].split(' && ')),
                         {full, "needs.source-checks.outputs.ios_provider == 'github'"})
        self.assertEqual(set(jobs['ios-build']['if'].split(' || ')),
                         {full, "needs.source-checks.outputs.core_scope == 'draft-smoke'"})
        for consumer in ('ios-tests', 'ios-model-results'):
            self.assertEqual(set(jobs[consumer]['needs']), {'source-checks', 'ios-build'})
            self.assertEqual(jobs[consumer]['if'], full)
        step = next(s for s in jobs['ios-build']['steps'] if s.get('id') == 'plan')
        self.assertEqual(step['env']['IOS_PROVIDER'], '${{ needs.source-checks.outputs.ios_provider }}')

    def test_split_gate_requires_provider_statuses_and_all_remaining_github_jobs(self):
        gate = self.workflow['jobs']['ci-gate']
        self.assertIn("'CircleCI-assisted CI gate'", gate['name'])
        self.assertEqual(gate['if'], 'always()')
        self.assertEqual(gate['permissions'], {'contents': 'read', 'statuses': 'read', 'pull-requests': 'read',
                                               'actions': 'read'})
        circle = next(s for s in gate['steps'] if s.get('run') == 'python3 scripts/check_circleci_core_gate.py')
        self.assertEqual(circle['if'], "needs.source-checks.outputs.ios_provider == 'circleci'")
        freshness = next(s for s in gate['steps'] if s.get('run') == 'python3 scripts/core_pr_qualification.py record-full')
        self.assertEqual(set(freshness['if'].split(' && ')),
                         {"github.event_name == 'pull_request'", "needs.source-checks.outputs.core_scope == 'full'"})
        self.assertLess(gate['steps'].index(circle), gate['steps'].index(freshness))
        for step in (circle, freshness):
            self.assertNotIn('continue-on-error', step)
        required = {'typescript', 'service-postgres', 'source-checks', 'swift-packages', 'ios-release',
                    'ios-swift-codeql', 'ios-build', 'ios-tests', 'pr-deep', 'pr-fixtures'}
        self.assertEqual(set(gate['needs']), required)
        self.assertEqual(gate['env']['JOB_RESULTS'], '${{ toJSON(needs) }}')
        code = gate['steps'][0]['run']
        def passes(jobs):
            env = {**os.environ, 'JOB_RESULTS': json.dumps(jobs), 'GITHUB_EVENT_NAME': 'pull_request',
                   'PR_METADATA_EDIT': 'false'}
            return subprocess.run(['bash', '-e', '-c', code], capture_output=True, env=env).returncode == 0

        for provider in ('circleci', 'github'):
            results = {name: {'result': 'success'} for name in required}
            results['source-checks']['outputs'] = {'ios_provider': provider, 'core_scope': 'full',
                                                   'pr_deep': 'true', 'pr_fixtures': 'true'}
            results['ios-build']['outputs'] = {'model_result': 'success'}
            if provider == 'circleci':
                results['swift-packages']['result'] = 'skipped'
            self.assertTrue(passes(results), provider)
            for name, job in results.items():
                with self.subTest(provider=provider, missing=name):
                    incomplete = dict(results)
                    del incomplete[name]
                    self.assertFalse(passes(incomplete))
                for value in ('failure', 'cancelled', 'skipped' if job['result'] == 'success' else 'success'):
                    with self.subTest(provider=provider, name=name, value=value):
                        changed = copy.deepcopy(results)
                        changed[name]['result'] = value
                        self.assertFalse(passes(changed))
            for scope in ('draft-smoke', 'draft-linux', 'metadata', '', None):
                with self.subTest(provider=provider, scope=scope):
                    changed = copy.deepcopy(results)
                    changed['source-checks']['outputs']['core_scope'] = scope
                    self.assertFalse(passes(changed))


if __name__ == '__main__':
    unittest.main()
