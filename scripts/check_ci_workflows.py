#!/usr/bin/env python3
"""Validate native job admission, PR qualification artifacts and actionlint queue exceptions."""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

import yaml
from yaml.nodes import MappingNode, ScalarNode, SequenceNode

GITHUB_JOB_PREFIX = 'ritc-github-job-'
# Keep the old namespace reserved so a new job cannot bring back a fixed GitHub queue.
LEGACY_GITHUB_SLOT_PREFIX = 'ritc-macos-slot-'
GITHUB_RUNNERS = ('xcode-27', 'macos-15')
A1_LABEL = 'bitrise-runner-A1'
A2_LABEL = 'bitrise-runner-A2'
A3_LABEL = 'bitrise-runner-a3'
SWIFT_PACKAGES_JOB = ('ci.yml', 'swift-packages')
CORE_BUILD_JOB = ('ci.yml', 'ios-build')
RELEASE_BUILD_JOB = ('ci.yml', 'ios-release')
STOREKIT_BUILD_JOB = ('ios-deep.yml', 'storekit-build')
STOREKIT_JOB = ('ios-deep.yml', 'storekit')
SANITIZERS_JOB = ('ios-deep.yml', 'sanitizers')
SWIFT_CODEQL_JOB = ('ci.yml', 'ios-swift-codeql')
ARM_CODEQL_PROBE = ('ios-swift-codeql-qualification.yml', 'apple-silicon')
STOREKIT_LOCALES = ("${{ fromJSON(github.event_name == 'pull_request' && "
                   "github.event.pull_request.head.repo.full_name == github.repository && "
                   "github.repository == 'palatis3/room-in-the-cart' && vars.RITC_GITHUB_MAC_ONLY != 'true' && "
                   "!inputs.require_current_storekit && '[\"en-es\"]' || '[\"en\",\"es\"]') }}")
A2_JOBS = {CORE_BUILD_JOB, RELEASE_BUILD_JOB, STOREKIT_BUILD_JOB, STOREKIT_JOB, SANITIZERS_JOB}
PRODUCER_JOBS = {SWIFT_PACKAGES_JOB, CORE_BUILD_JOB, RELEASE_BUILD_JOB, STOREKIT_BUILD_JOB,
                 ('ios-fixtures.yml', 'build-contributor'), ('ios-fixtures.yml', 'build-dinner')}
# One reviewed routing expression, not arbitrary runner selection. Reusable
# workflows inherit their caller's event; unknown events fail back to GitHub.
FIXTURE_TRUSTED = ("vars.RITC_GITHUB_MAC_ONLY != 'true' && github.repository == 'palatis3/room-in-the-cart' && "
                   "(github.event_name == 'push' || github.event_name == 'workflow_dispatch' || "
                   "github.event_name == 'workflow_call' || github.event_name == 'schedule' || "
                   "(github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository))")
FIXTURE_RUNNER = "${{ " + FIXTURE_TRUSTED + " && '" + A1_LABEL + "' || 'xcode-27' }}"
A2_RUNNER = "${{ " + FIXTURE_TRUSTED + " && '" + A2_LABEL + "' || 'xcode-27' }}"
A3_ROUTE = "vars.RITC_BITRISE_A3_ENABLED == 'true' && matrix.provider == 'bitrise-A3'"
FIXTURE_CONSUMER_RUNNER = ("${{ " + FIXTURE_TRUSTED +
    " && (" + A3_ROUTE + " && '" + A3_LABEL + "' || matrix.provider == 'bitrise-A2' && '" + A2_LABEL +
    "' || matrix.provider == 'bitrise-A1' && '" + A1_LABEL + "') || 'xcode-27' }}")
QUEUE_ERROR = 'unexpected key "queue" for "concurrency" section. expected one of "cancel-in-progress", "group"'
# Every native leaf job must remain represented; new native job definitions require review.
# Provider admission lets build and package jobs use any free machine in their pool.
# Matrices retain their reviewed identities and producers. GitHub-only leaves
# use the platform's five macOS slots directly.
POLICY = {
    SWIFT_PACKAGES_JOB: 'provider',
    RELEASE_BUILD_JOB: 'provider',
    ('ios-staging.yml', 'staging-iphone'): None,
    SWIFT_CODEQL_JOB: None,
    ARM_CODEQL_PROBE: None,
    CORE_BUILD_JOB: 'provider',
    ('ci.yml', 'ios-tests'): ('${{ fromJSON(needs.ios-build.outputs.test_matrix) }}', ('shard',)),
    ('ios-fixtures.yml', 'runtime-probe'): None,
    ('ios-fixtures.yml', 'build-contributor'): 'provider',
    ('ios-fixtures.yml', 'build-dinner'): 'provider',
    ('ios-fixtures.yml', 'contributor-tests'): ('${{ fromJSON(needs.fixture-plan.outputs.contributor_matrix) }}', ('profile', 'shard')),
    ('ios-fixtures.yml', 'dinner-tests'): ('${{ fromJSON(needs.fixture-plan.outputs.dinner_matrix) }}', ('profile', 'shard')),
    ('ios-performance.yml', 'performance-build'): None,
    ('ios-performance.yml', 'simulator-signpost-control'): None,
    ('ios-performance.yml', 'performance-tests'): ('${{ fromJSON(needs.performance-build.outputs.test_matrix) }}', ('case',)),
    SANITIZERS_JOB: ([('thread', 0), ('address', 1)], 'sanitizer'),
    STOREKIT_BUILD_JOB: 'provider',
    STOREKIT_JOB: (STOREKIT_LOCALES, ('locale',)),
    ('ios-native-wire.yml', 'native-wire'): None,
    ('ios-toggle-diagnostic.yml', 'control'): None,
}
ROUTED_NATIVE_JOBS = PRODUCER_JOBS | {
    STOREKIT_JOB, SANITIZERS_JOB, ('ci.yml', 'ios-tests'), ('ios-fixtures.yml', 'contributor-tests'), ('ios-fixtures.yml', 'dinner-tests')}


def github_job_group(identity, matrix_fields=()):
    """A unique Actions job group across workflow runs, attempts and matrix rows."""
    workflow, job = identity
    arguments = ('github.run_id', 'github.run_attempt', *(f'matrix.{field}' for field in matrix_fields))
    placeholders = '-'.join('{' + str(index) + '}' for index in range(len(arguments)))
    return f"format('{GITHUB_JOB_PREFIX}{workflow.removesuffix('.yml')}-{job}-{placeholders}', {', '.join(arguments)})"


def bitrise_group(identity, expected):
    if identity == SANITIZERS_JOB:
        return "${{ " + github_job_group(identity, ('sanitizer',)) + " }}"
    if identity in (('ci.yml', 'ios-tests'), STOREKIT_JOB):
        return "${{ " + github_job_group(identity, expected[1]) + " }}"
    if expected == 'provider':
        workflow, job = identity
        route = (f"format('ritc-bitrise-producer-{workflow.removesuffix('.yml')}-{job}-{{0}}-{{1}}', "
                 "github.run_id, github.run_attempt)")
        fields = ()
    else:
        route = ("(" + A3_ROUTE + " && format('ritc-bitrise-a3-slot-{0}', matrix.pool_slot)" +
                 " || matrix.provider == 'bitrise-A2' && format('ritc-bitrise-a2-slot-{0}', matrix.pool_slot)" +
                 " || matrix.provider == 'bitrise-A1' && format('ritc-bitrise-a1-slot-{0}', matrix.pool_slot))")
        fields = expected[1]
    return "${{ " + FIXTURE_TRUSTED + " && " + route + " || " + github_job_group(identity, fields) + " }}"


def require(condition, message):
    if not condition:
        raise ValueError(message)


class WorkflowLoader(yaml.SafeLoader):
    """Safe constructors with GitHub-compatible true/false resolution, not on/off."""
    yaml_implicit_resolvers = copy.deepcopy(yaml.SafeLoader.yaml_implicit_resolvers)

    def construct_mapping(self, node, deep=False):
        result = {}
        for key_node, value_node in node.value:
            require(isinstance(key_node, ScalarNode) and key_node.tag == 'tag:yaml.org,2002:str',
                    'Workflow mapping keys must be strings; merge keys are not permitted')
            key = key_node.value
            require(key not in result, f'Duplicate YAML key {key!r} at line {key_node.start_mark.line + 1}')
            result[key] = self.construct_object(value_node, deep=deep)
        return result


for first, resolvers in WorkflowLoader.yaml_implicit_resolvers.items():
    WorkflowLoader.yaml_implicit_resolvers[first] = [item for item in resolvers if item[0] != 'tag:yaml.org,2002:bool']
WorkflowLoader.add_implicit_resolver('tag:yaml.org,2002:bool', re.compile(r'^(?:true|false)$'), list('tf'))


def parse_workflow(path):
    require(yaml.__version__ == '6.0.3', 'Use the hash-pinned PyYAML 6.0.3 requirements')
    text = path.read_text(encoding='utf-8')
    loader = WorkflowLoader(text)
    nodes = {}
    keys = {}
    count = 0

    def walk(node, location, active):
        nonlocal count
        count += 1
        require(count <= 100000, 'Workflow YAML exceeds the bounded node traversal')
        require(id(node) not in active, 'Recursive YAML aliases are not permitted')
        active = active | {id(node)}
        nodes[location] = node
        if isinstance(node, MappingNode):
            seen = set()
            for key, value in node.value:
                require(isinstance(key, ScalarNode) and key.tag == 'tag:yaml.org,2002:str',
                        'Workflow mapping keys must be strings; merge keys are not permitted')
                require(key.value not in seen, f'Duplicate YAML key {key.value!r} at line {key.start_mark.line + 1}')
                seen.add(key.value)
                child = location + (key.value,)
                keys[child] = key
                walk(value, child, active)
        elif isinstance(node, SequenceNode):
            for index, child in enumerate(node.value):
                walk(child, location + (index,), active)

    try:
        node = loader.get_single_node()
        require(isinstance(node, MappingNode), f'Workflow must be a YAML mapping: {path}')
        walk(node, (), set())
        data = loader.construct_document(node)
    except yaml.YAMLError as error:
        raise ValueError(f'Invalid safe workflow YAML in {path}: {error}') from error
    finally:
        loader.dispose()
    return data, nodes, keys


def native_job(job):
    labels = job.get('runs-on', [])
    if labels in (FIXTURE_RUNNER, A2_RUNNER, FIXTURE_CONSUMER_RUNNER):
        return True
    if isinstance(labels, str):
        labels = [labels]
    require(isinstance(labels, list) and all(isinstance(label, str) and '${{' not in label for label in labels),
            'Review dynamic or grouped runs-on before changing the native-job inventory')
    return any(re.match(r'^(?:self-hosted$|(?:macos|xcode)(?:-|$)|bitrise-runner-)', label, re.I) for label in labels)


def nonleaf_group_is_disjoint(group):
    """Prove exclusion using literal prefixes, without evaluating GitHub expressions.

    Groups are case-insensitive. A computed suffix is allowed only after a
    nonempty literal prefix that cannot prefix (or equal) any reserved name.
    Entirely computed groups and ambiguous prefixes need explicit review.
    """
    if not isinstance(group, str) or not group:
        return False
    folded = group.casefold()
    reserved = (LEGACY_GITHUB_SLOT_PREFIX, GITHUB_JOB_PREFIX, "ritc-bitrise-")
    if any(prefix in folded for prefix in reserved):
        return False
    prefix = folded.split('${{', 1)[0]
    return bool(prefix) and all(not name.startswith(prefix) for name in reserved)


def validate_native_matrix(job, identity, expected):
    strategy = job.get('strategy', {})
    if identity == STOREKIT_JOB:
        require(strategy == {'fail-fast': False, 'matrix': {'locale': STOREKIT_LOCALES}},
                'StoreKit must keep both locales on every route and use the reviewed booking matrix')
    elif isinstance(expected, tuple):
        matrix = strategy.get('matrix')
        if isinstance(expected[0], str):
            require(matrix == expected[0], f'Unreviewed native matrix producer: {identity}')
        else:
            require(isinstance(matrix, dict) and set(matrix) == {'include'} and isinstance(matrix['include'], list),
                    f'Expected explicit native matrix rows: {identity}')
            rows = matrix['include']
            require(all(isinstance(row, dict) and type(row.get('macos_slot')) is int and
                        0 <= row['macos_slot'] < 5 for row in rows), f'Invalid native matrix metadata: {identity}')
            require([(row.get(expected[1]), row['macos_slot']) for row in rows] == expected[0],
                    f'Native matrix identity/order changed: {identity}')
    else:
        require('matrix' not in strategy, f'Unreviewed native matrix: {identity}')


def validate_pr_qualification_artifact(gate):
    """Only a successful full PR gate can publish the proof consumed by metadata runs."""
    steps = gate['steps']
    require(steps and steps[0].get('name') == 'Verify GitHub build and test results for the selected providers' and
            'if' not in steps[0] and not steps[0].get('continue-on-error') and not gate.get('continue-on-error'),
            'The qualification gate must first require the selected build and test results')
    full = "github.event_name == 'pull_request' && needs.source-checks.outputs.core_scope == 'full'"
    artifact = 'ci-full-qualification-${{ github.run_id }}-${{ github.run_attempt }}'
    record = [step for step in steps if step.get('run') == 'python3 scripts/core_pr_qualification.py record-full']
    uploads = [step for step in steps if step.get('with', {}).get('name') == artifact]
    require(len(record) == len(uploads) == 1, 'Require one full qualification record and one attempt-specific upload')
    record, upload = record[0], uploads[0]
    require((record.get('name'), upload.get('name')) == ('Record full PR qualification', 'Upload full PR qualification'),
            'The metadata verifier requires the two full qualification step names')
    require(all(step.get('if') == full and not step.get('continue-on-error') for step in (record, upload)),
            'The qualification record and upload must require a successful full PR gate')
    circle = [step for step in steps if step.get('run') == 'python3 scripts/check_circleci_core_gate.py']
    require(len(circle) == 1 and steps.index(circle[0]) < steps.index(record) < steps.index(upload),
            'The full qualification upload must follow provider and live PR verification')
    options = upload['with']
    require(re.fullmatch(r'actions/upload-artifact@[0-9a-f]{40}', upload.get('uses', '')) and
            options.get('path') == '.build/ci-full-qualification.json' and options.get('include-hidden-files') is True and
            options.get('if-no-files-found') == 'error',
            'Upload the required qualification file from the full PR gate with a pinned action')


def validate_workflows(paths, policy=POLICY):
    allowed = {}
    actual = set()
    seen_files = set()
    for path in paths:
        require(path.name not in seen_files, 'Duplicate workflow filename')
        seen_files.add(path.name)
        data, nodes, keys = parse_workflow(path)
        root_concurrency = data.get('concurrency')
        if isinstance(root_concurrency, dict):
            require('queue' not in root_concurrency and nonleaf_group_is_disjoint(root_concurrency.get('group')),
                    'Native slots and queue compatibility are leaf-job-only, never workflow-owned')
        elif root_concurrency is not None:
            require(nonleaf_group_is_disjoint(root_concurrency), 'Workflow cannot own or compute an ambiguous native slot')
        require(isinstance(data.get('jobs'), dict), f'Missing workflow jobs: {path}')
        if path.name == 'ci.yml' and policy == POLICY:
            require('ci-gate' in data['jobs'], 'The core workflow must include its qualification gate')
            validate_pr_qualification_artifact(data['jobs']['ci-gate'])
        for name, job in data['jobs'].items():
            require(isinstance(job, dict), f'Invalid job: {name}')
            identity = (path.name, name)
            concurrency = job.get('concurrency')
            is_native = native_job(job)
            if not is_native:
                if concurrency is not None:
                    group = concurrency.get('group') if isinstance(concurrency, dict) else concurrency
                    require(not (isinstance(concurrency, dict) and 'queue' in concurrency) and
                            nonleaf_group_is_disjoint(group),
                            f'Only leaf macOS jobs may own native slots/queue compatibility: {identity}')
                continue
            actual.add(identity)
            require('uses' not in job and identity in policy, f'Unreviewed native job inventory: {identity}')
            expected = policy[identity]
            validate_native_matrix(job, identity, expected)
            if identity not in ROUTED_NATIVE_JOBS:
                runners = {SWIFT_CODEQL_JOB: ('macos-15-intel',), ARM_CODEQL_PROBE: ('macos-15',)}.get(
                    identity, GITHUB_RUNNERS)
                require(job.get('runs-on') in runners, f'Expected standard GitHub runner: {identity}')
                require('concurrency' not in job, f'GitHub native job must use provider admission: {identity}')
                continue
            runner = A2_RUNNER if identity in A2_JOBS else FIXTURE_RUNNER if identity in PRODUCER_JOBS else FIXTURE_CONSUMER_RUNNER
            require(job.get('runs-on') == runner, f'Unreviewed native provider routing: {identity}')
            require(isinstance(concurrency, dict) and set(concurrency) == {'group', 'queue', 'cancel-in-progress'},
                    f'Bitrise job needs exactly group, queue and cancel-in-progress: {identity}')
            require(concurrency['group'] == bitrise_group(identity, expected), f'Unreviewed provider admission group: {identity}')
            base = ('jobs', name, 'concurrency')
            node = nodes[base]
            require(node.start_mark.index >= keys[base].end_mark.index,
                    f'Native concurrency must be defined at its own leaf, not aliased: {identity}')
            queue_node = nodes[base + ('queue',)]
            cancel_node = nodes[base + ('cancel-in-progress',)]
            queue_key = keys[base + ('queue',)]
            require(queue_key.style is None and queue_key.value == 'queue', 'Use a direct plain queue key')
            require(isinstance(queue_node, ScalarNode) and queue_node.tag == 'tag:yaml.org,2002:str' and
                    queue_node.value == 'max' and queue_node.start_mark.index >= queue_key.end_mark.index,
                    f'Native queue must be literal max: {identity}')
            require(isinstance(cancel_node, ScalarNode) and cancel_node.tag == 'tag:yaml.org,2002:bool' and
                    cancel_node.style is None and cancel_node.value == 'false' and
                    cancel_node.start_mark.index >= keys[base + ('cancel-in-progress',)].end_mark.index,
                    f'Native cancel-in-progress must be literal false: {identity}')
            position = (str(path.resolve()), queue_key.start_mark.line + 1, queue_key.start_mark.column + 1)
            require(position not in allowed, 'Queue keys must have distinct physical source positions')
            allowed[position] = {'workflow': path.name, 'job': name, 'line': position[1], 'column': position[2]}
    require(actual == set(policy), f'Native job inventory mismatch: missing={sorted(set(policy) - actual)}, extra={sorted(actual - set(policy))}')
    return allowed


def classify_diagnostics(diagnostics, allowed):
    require(isinstance(diagnostics, list), 'Expected a JSON array of actionlint diagnostics')
    exempted, unexpected, seen = [], [], set()
    for diagnostic in diagnostics:
        require(isinstance(diagnostic, dict), 'Malformed actionlint diagnostic')
        filename = diagnostic.get('filepath')
        position = (str(Path(filename).resolve()), diagnostic.get('line'), diagnostic.get('column')) if isinstance(filename, str) else None
        exact = (position in allowed and diagnostic.get('message') == QUEUE_ERROR and
                 diagnostic.get('kind') == 'syntax-check' and type(diagnostic.get('line')) is int and
                 type(diagnostic.get('column')) is int and diagnostic.get('end_column') == position[2] + 5)
        if exact and position not in seen:
            exempted.append(diagnostic)
            seen.add(position)
        else:
            unexpected.append(diagnostic)
    require(seen == set(allowed), 'Pinned actionlint did not report exactly the validated queue-key positions')
    return exempted, unexpected


def lint_workflows(paths, actionlint, policy=POLICY):
    before = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}
    report = {'passed': False, 'actionlintVersion': None, 'validationErrors': [], 'exemptedQueueDiagnostics': [],
              'unexpectedDiagnostics': [], 'sourceSHA256': before}
    allowed = {}
    try:
        allowed = validate_workflows(paths, policy)
    except (OSError, ValueError, TypeError, KeyError) as error:
        report['validationErrors'].append(str(error))
    # Run the entire pinned linter on every original workflow, even if strict YAML/slot validation failed.
    version = subprocess.run([str(actionlint), '-version'], capture_output=True, text=True, timeout=15, check=False)
    report['actionlintVersion'] = version.stdout.strip()
    require(version.returncode == 0 and version.stdout.splitlines() and
            version.stdout.splitlines()[0] == '1.7.12', 'Expected pinned actionlint 1.7.12')
    args = [str(actionlint), '-no-color', '-shellcheck=', '-pyflakes=', '-format', '{{json .}}', *map(str, paths)]
    result = subprocess.run(args, capture_output=True, text=True, timeout=90, check=False)
    report.update(actionlintArguments=args, actionlintExit=result.returncode, actionlintStderr=result.stderr,
                  actionlintStdout=result.stdout)
    try:
        require(not result.stderr, 'actionlint produced unexpected stderr')
        diagnostics = json.loads(result.stdout)
        if diagnostics is None:
            diagnostics = []
        report['actionlintDiagnostics'] = diagnostics
        require(result.returncode == (1 if diagnostics else 0), 'Unexpected actionlint process exit')
        if report['validationErrors']:
            report['unexpectedDiagnostics'] = diagnostics
        else:
            exempted, unexpected = classify_diagnostics(diagnostics, allowed)
            report.update(exemptedQueueDiagnostics=exempted, unexpectedDiagnostics=unexpected)
        require(before == {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths},
                'Workflow source changed during validation')
    except (ValueError, TypeError, KeyError) as error:
        report['validationErrors'].append(str(error))
    report['passed'] = not report['validationErrors'] and not report['unexpectedDiagnostics']
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--actionlint', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    paths = sorted(path for path in Path('.github/workflows').iterdir() if path.suffix in ('.yml', '.yaml'))
    try:
        report = lint_workflows(paths, args.actionlint)
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + '\n')
        if not report['passed']:
            print(json.dumps(report, indent=2), file=sys.stderr)
            return 1
        print(f'All workflow checks passed; {len(report["exemptedQueueDiagnostics"])} queue nodes independently validated.')
        return 0
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f'Workflow validation failed: {error}\n')


if __name__ == '__main__':
    sys.exit(main())
