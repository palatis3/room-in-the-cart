"""Prepare the pinned GitHub iOS 27 runtime and verify its stability after tests."""
import argparse
import json
import os
import platform
import subprocess
import re
import time
import uuid
import hashlib
import shutil
import stat
from pathlib import Path

evidence = Path('.build/github-ios-runtime')
runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
build = '24A434'
# The successful standalone import and read-only installed-payload hash agree
# on these exact iOS 27.0/24A434 arm64 bytes.
PAYLOAD_BYTES = 8067000161
PAYLOAD_SHA256 = '5136453f500b73dc3518f262d8a51e4be0c136e38a550998febf7759de6ba0fd'
PREFERRED_CRYPTEX_ERROR = ('Error Domain=SimDiskImageErrorDomain Code=7 "Cryptex Mount Preferred" '
                           'UserInfo={NSLocalizedDescription=Cryptex Mount Preferred, unusableErrorDetail=}')

def capture(name, timeout=30):
    command = ['xcrun', 'simctl', 'runtime', 'list', '-j']
    output_path = evidence / name
    with output_path.open('wb') as output, (evidence / (name + '.stderr')).open('wb') as errors:
        # check_output and Popen's context manager can wait indefinitely after
        # killing. Retain partial evidence, but never accept a timed-out capture.
        process = subprocess.Popen(command, stdout=output, stderr=errors)
        try:
            status = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            failure = {'timeoutSeconds': timeout}
            try:
                process.kill()
            except OSError as error:
                failure.update(termination='kill-failed', error=str(error))
            else:
                try:
                    failure.update(termination='reaped', exitCode=process.wait(timeout=5))
                except subprocess.TimeoutExpired:
                    failure['termination'] = 'unreaped'
                except OSError as error:
                    failure.update(termination='reap-failed', error=str(error))
            (evidence / (name + '.timeout.json')).write_text(json.dumps(failure) + '\n')
            raise
        if status:
            raise subprocess.CalledProcessError(status, command)
    value = json.loads(output_path.read_text())
    assert isinstance(value, dict)
    return value

def targets(rows):
    return [r for r in rows.values() if r.get('runtimeIdentifier') == runtime and r.get('build') == build]

def classify_bulk_result(status, detail, before):
    """Recognize only the two observed aggregate-error forms, bound to this command."""
    if status == 30:
        assert len(before) == 1, 'Ambiguous single-runtime purge error'
        identifier, row = next(iter(before.items()))
        uuid.UUID(identifier)
        assert row.get('identifier') == identifier and row.get('deletable') is True
        assert row.get('state') == 'Ready' and row.get('kind') == 'Patchable Cryptex Disk Image'
        path = row.get('path', '')
        assert re.fullmatch(r'/System/Library/AssetsV2/com_apple_MobileAsset_[A-Za-z0-9_]+SimulatorRuntime/[A-Za-z0-9]+\.asset/AssetData', path)
        assert all(isinstance(row.get(k), str) and row[k] for k in ('runtimeIdentifier', 'build', 'version'))
        expected = [
            'An error was encountered processing the command (domain=com.apple.CoreSimulator.simdiskimaged.SimDiskImageError, code=30):',
            'Removed the runtime, but did not reclaim its MobileAsset: ' + path + '/',
            "Run 'xcrun simctl runtime scan-and-mount' to re-register the runtime, then delete it again.",
        ]
        assert detail.splitlines() == expected, 'Unknown single-runtime purge text or path'
        return [{'identifier': identifier, 'classification': 'mobileasset-not-reclaimed',
                 'form': 'single-runtime-code30', 'runtimeIdentifier': row['runtimeIdentifier'],
                 'build': row['build'], 'version': row['version'], 'path': path, 'lines': expected}]
    if status == 0:
        assert not detail.strip(), 'Unexpected successful bulk-delete output'
        return []
    assert status == 1 and detail.strip(), 'Unknown aggregate-delete exit'
    classified = []
    seen = set()
    for line in detail.splitlines():
        if not line:
            continue
        matches = []
        for identifier, row in before.items():
            assert row['identifier'] == identifier
            # P is the observed Patchable Cryptex prefix, not a generic error parser.
            if row.get('kind') != 'Patchable Cryptex Disk Image':
                continue
            platform_name = row['runtimeIdentifier'].split('.SimRuntime.', 1)[1].split('-', 1)[0]
            prefix = f"Error deleting P: {identifier} {platform_name} ({row['version']} - {row['build']}) "
            deleting = re.fullmatch(
                re.escape(prefix + '(Deleting): Attempting to delete image: ' + identifier +
                          ' (Please retry in ') + r'(0|[1-9][0-9]{0,2})' +
                re.escape('s, if the image is not removed)'), line)
            purging = (prefix + '(Ready): Removed the runtime, but did not reclaim its MobileAsset: ' +
                       row['path'].rstrip('/') + '/')
            preferred_purging = (prefix + '(Unusable - Cryptex Mount Preferred: ' + PREFERRED_CRYPTEX_ERROR +
                                 '): Removed the runtime, but did not reclaim its MobileAsset: ' + row['path'] + '/')
            if deleting and int(deleting[1]) <= 180:
                matches.append('already-deleting')
            elif (line == purging and row.get('state') == 'Ready' and
                  row['path'].startswith('/System/Library/AssetsV2/com_apple_MobileAsset_') and
                  row['path'].endswith('.asset/AssetData')):
                matches.append('mobileasset-not-reclaimed')
            elif (line == preferred_purging and row.get('state') == 'Unusable' and row.get('deletable') is True and
                  row.get('unusableSubstate') == row.get('unusableErrorMessage') == 'Cryptex Mount Preferred' and
                  row.get('unusableErrorDetail') == PREFERRED_CRYPTEX_ERROR and row.get('parentMountPath') == row['path'] and
                  platform_name in ('iOS', 'xrOS', 'tvOS', 'watchOS') and
                  row.get('platformIdentifier') == {'iOS': 'com.apple.platform.iphonesimulator',
                      'xrOS': 'com.apple.platform.xrsimulator', 'tvOS': 'com.apple.platform.appletvsimulator',
                      'watchOS': 'com.apple.platform.watchsimulator'}.get(platform_name, '') and
                  re.fullmatch(r'/System/Library/AssetsV2/com_apple_MobileAsset_[A-Za-z0-9_]+SimulatorRuntime/[A-Za-z0-9]+\.asset/AssetData', row['path'])):
                matches.append('mobileasset-not-reclaimed')
            else:
                continue
            assert identifier not in seen, 'Repeated error for one runtime'
            seen.add(identifier)
            classified.append({'identifier': identifier, 'classification': matches[-1],
                               'runtimeIdentifier': row['runtimeIdentifier'], 'build': row['build'],
                               'version': row['version'], 'path': row['path'], 'line': line})
            if deleting:
                classified[-1]['retrySeconds'] = int(deleting[1])
        assert len(matches) == 1, 'Unknown or ambiguous aggregate-delete line: ' + line
    assert classified
    return classified


def original_catalog(rows):
    """Capture allowed disk-image descendants while the original payloads still exist."""
    catalog = {}
    for key, row in rows.items():
        uuid.UUID(key)
        assert row.get('identifier') == key and row.get('deletable') is True
        root = row['path']
        assert root.startswith(('/System/Library/AssetsV2/com_apple_MobileAsset_',
                                '/Library/Developer/CoreSimulator/'))
        assert '..' not in Path(root).parts
        identity = {k: row[k] for k in ('runtimeIdentifier', 'build', 'version')}
        assert all(isinstance(v, str) and v for v in identity.values())
        if root in catalog:
            assert catalog[root]['identity'] == identity, 'Shared path has conflicting identity'
            continue
        path = Path(root)
        payloads = ([root] if path.is_file() else
                    [str(p) for p in path.rglob('*.dmg') if p.is_file()])
        assert all(str(Path(p).resolve()) == p for p in payloads), 'Unexpected payload symlink'
        catalog[root] = {'identity': identity, 'payloads': sorted(payloads)}
    assert catalog
    return catalog


def validate_original_rows(rows, catalog, *, pending=False):
    for key, row in rows.items():
        uuid.UUID(key)
        assert row.get('identifier') == key and row.get('deletable') is True
        path = row.get('path')
        roots = [root for root, entry in catalog.items()
                 if path == root or (path in entry['payloads'] and row.get('parentMountPath') == root)]
        assert len(roots) == 1, 'Foreign or unrecorded original-asset path'
        for field, value in catalog[roots[0]]['identity'].items():
            assert row.get(field) == value or (pending and row.get(field) is None), 'Original identity changed: ' + field
        allowed = ('Copying', 'Verifying', 'Mounting', 'Ready', 'Unusable', 'Deleting')
        assert row.get('state') in allowed, 'Unexpected original runtime state'


def collect_cleanup_failure(catalog):
    """Read-only best effort: each disk command has its own ten-second ceiling."""
    observations = {'observedAt': time.time(), 'roots': {}, 'commands': {}}
    for root, entry in catalog.items():
        paths = {}
        for value in [root, *entry['payloads']]:
            try:
                path = Path(value)
                paths[value] = {'exists': path.exists(), 'isFile': path.is_file(), 'isDirectory': path.is_dir()}
            except Exception as error:
                paths[value] = {'error': str(error)}
        observations['roots'][root] = paths
    for name, args in [('failure-disks.plist', ['hdiutil', 'info', '-plist']),
                       ('failure-mounts.txt', ['/sbin/mount'])]:
        try:
            raw = subprocess.check_output(args, timeout=10)
            (evidence / name).write_bytes(raw)
            observations['commands'][name] = {'outcome': 'success'}
        except Exception as error:
            observations['commands'][name] = {'outcome': 'failure', 'error': str(error)}
    (evidence / 'failure-filesystem.json').write_text(json.dumps(observations, indent=2) + '\n')


def eligible_asset_recovery(first_errors, second_errors, catalog):
    """Authorize one previously unretried asset, never another bulk cleanup pass."""
    assert len(second_errors) == 1, 'Asset recovery requires exactly one second-pass error'
    error = second_errors[0]
    assert error['classification'] == 'mobileasset-not-reclaimed'
    root = error['path']
    prior_purges = {e['path'] for e in first_errors if e['classification'] == 'mobileasset-not-reclaimed'}
    assert root not in prior_purges, 'This asset already received its purge retry'
    assert root in catalog and catalog[root]['payloads'], 'No original payload recorded for this asset'
    assert all(error.get(k) == value for k, value in catalog[root]['identity'].items())
    return root


PREFERRED_SOURCE_FIELDS = ('path', 'runtimeIdentifier', 'build', 'version', 'platformIdentifier', 'kind', 'parentMountPath')


def preferred_cryptex_twin(identifier, before, rows, catalog, *, previously_deleting=False, observe_pending=False):
    """Validate a same-asset Cryptex twin; staging is observable only during retirement."""
    original, row = before[identifier], rows[identifier]
    root = original['path']
    assert re.fullmatch(r'/System/Library/AssetsV2/com_apple_MobileAsset_[A-Za-z0-9_]+SimulatorRuntime/[A-Za-z0-9]+\.asset/AssetData', root)
    assert catalog[root]['payloads'], 'Preferred twin lacks a recorded original payload'
    assert original.get('kind') == 'Patchable Cryptex Disk Image'
    if previously_deleting:
        # The timeout in 144246939303 retained one of two original registrations for
        # this asset. Its original Ready peer must be gone, and the mounts must match.
        assert original.get('state') == 'Deleting'
        peers = [r for key, r in before.items() if key != identifier and r.get('path') == root]
        assert len(peers) == 1 and peers[0].get('state') == 'Ready' and peers[0]['identifier'] not in rows
        fields = ('path', 'kind', 'runtimeIdentifier', 'version', 'build', 'platformIdentifier',
                  'mountPath', 'parentMountPath', 'runtimeBundlePath')
        assert all(original.get(k) and original[k] == peers[0].get(k) == row.get(k) for k in fields)
        assert original['mountPath'] == '/Library/Developer/CoreSimulator/Volumes/tvOS_' + original['build']
        assert original['platformIdentifier'] == 'com.apple.platform.appletvsimulator'
        assert original['runtimeIdentifier'] == 'com.apple.CoreSimulator.SimRuntime.tvOS-' + original['version'].replace('.', '-')
        assert root.startswith('/System/Library/AssetsV2/com_apple_MobileAsset_appleTVOSSimulatorRuntime/')
        assert row.get('unusableErrorDetail') == PREFERRED_CRYPTEX_ERROR
    else:
        assert original.get('state') == 'Ready'
    fields = (*PREFERRED_SOURCE_FIELDS, 'identifier', 'mountPath', 'runtimeBundlePath')
    assert all(row.get(k) == original.get(k) for k in fields), 'Preferred original identity changed'
    assert row.get('parentMountPath') == root
    assert row.get('state') == 'Unusable'
    assert row.get('unusableSubstate') == row.get('unusableErrorMessage') == 'Cryptex Mount Preferred'
    twins = {key: other for key, other in rows.items() if other.get('path') == root and key != identifier}
    if observe_pending and not twins:
        return None  # The original is still outstanding.
    assert len(twins) == 1, 'Preferred original requires exactly one same-asset twin'
    key, twin = next(iter(twins.items()))
    assert key not in before, 'Preferred twin is not a new Ready registration'
    validate_original_rows({identifier: row, key: twin}, catalog)
    assert all(twin.get(k) == original.get(k) for k in PREFERRED_SOURCE_FIELDS)
    staging = observe_pending and twin['state'] in ('Copying', 'Verifying', 'Mounting')
    if staging:
        assert not twin.get('mountPath')
        mount = '/Library/Developer/CoreSimulator/Cryptex/Images/mnt/' + key
    else:
        assert twin['state'] == 'Ready', 'Preferred twin is not a new Ready registration'
        mount = twin.get('mountPath', '')
        assert mount.startswith('/private/var/run/com.apple.security.cryptexd/mnt/')
        assert mount != row.get('mountPath'), 'Preferred twin lacks a distinct Cryptex mount'
    if staging or original.get('runtimeBundlePath'):
        recorded = original.get('runtimeBundlePath', '')
        assert original.get('mountPath') and recorded.startswith(original['mountPath'] + '/')
        bundle = recorded[len(original['mountPath']):]
        assert bundle.startswith('/Library/Developer/CoreSimulator/Profiles/Runtimes/') and bundle.endswith('.simruntime')
        assert twin.get('runtimeBundlePath') == mount + bundle, 'Preferred twin changed bundle'
    if previously_deleting:
        assert twin.get('platformIdentifier') == original['platformIdentifier']
        assert twin['mountPath'] == '/private/var/run/com.apple.security.cryptexd/mnt/tvOS_' + original['build']
        bundle = '/Library/Developer/CoreSimulator/Profiles/Runtimes/tvOS ' + original['version'] + '.simruntime'
        assert original['runtimeBundlePath'] == original['mountPath'] + bundle
        assert twin.get('runtimeBundlePath') == twin['mountPath'] + bundle
    return key

def verify_image_mount(disk_state, payload, mount, other_mount):
    """Require hdiutil and mount to agree on one read-only mount of the captured DMG."""
    disks, mounts = disk_state
    images = disks['images']
    matches = [image for image in images if image.get('image-path') == payload]
    assert len(matches) == 1, 'Expected one attachment of the original payload'
    image = matches[0]
    assert image.get('writeable') is False and image.get('image-type') == 'read-only disk image'
    mounted = [e for e in image['system-entities'] if e.get('mount-point')]
    assert len(mounted) == 1 and mounted[0]['mount-point'] == mount
    device = mounted[0]['dev-entry']
    assert re.fullmatch(r'/dev/disk[0-9]+s[0-9]+', device)
    for other in images:
        if other is not image:
            assert all(e.get('mount-point') not in (mount, other_mount) and e.get('dev-entry') != device
                       for e in other.get('system-entities', [])), 'Another disk claims the runtime mount or device'
    claims = [line for line in mounts.splitlines() if line.startswith(device + ' on ') or
              any(' on ' + path + ' (' in line for path in (mount, other_mount))]
    assert len(claims) == 1 and claims[0].startswith(device + ' on ' + mount + ' (') and claims[0].endswith(')')
    flags = claims[0].rsplit(' (', 1)[1][:-1].split(', ')
    assert {'apfs', 'sealed', 'read-only'}.issubset(flags) and not {'rw', 'read-write'}.intersection(flags)


def verify_converged_twin(key, twin, before, retained, rows, catalog, original_disks, current_disks):
    """Prove both retained registrations now resolve to one of their two recorded mounts."""
    assert set(rows) == {key, twin}, 'Preferred pair changed after scan'
    original, ready = retained[key], retained[twin]
    root = original['path']
    transition = {'state', 'unusableErrorDetail', 'unusableErrorMessage', 'unusableSubstate'}
    assert {k: v for k, v in before[key].items() if k not in transition} == {
        k: v for k, v in original.items() if k not in transition}, 'Original registration changed before scan'
    assert len(catalog[root]['payloads']) == 1
    payload = catalog[root]['payloads'][0]
    assert Path(payload).is_file() and str(Path(payload).resolve()) == payload
    platform = original['runtimeIdentifier'].split('.SimRuntime.', 1)[1].split('-', 1)[0]
    assert platform in ('watchOS', 'tvOS', 'iOS', 'xrOS')
    assert original['runtimeIdentifier'] == 'com.apple.CoreSimulator.SimRuntime.' + platform + '-' + original['version'].replace('.', '-')
    expected_platform = {'watchOS': 'watchsimulator', 'tvOS': 'appletvsimulator',
                         'iOS': 'iphonesimulator', 'xrOS': 'xrsimulator'}[platform]
    assert original['platformIdentifier'] == ready['platformIdentifier'] == 'com.apple.platform.' + expected_platform
    assert original.get('unusableErrorDetail') == PREFERRED_CRYPTEX_ERROR
    name = platform + '_' + original['build']
    legacy, cryptex = original['mountPath'], ready['mountPath']
    assert legacy == '/Library/Developer/CoreSimulator/Volumes/' + name
    assert cryptex == '/private/var/run/com.apple.security.cryptexd/mnt/' + name
    bundle = '/Library/Developer/CoreSimulator/Profiles/Runtimes/' + platform + ' ' + original['version'] + '.simruntime'
    assert original['runtimeBundlePath'] == legacy + bundle and ready['runtimeBundlePath'] == cryptex + bundle
    mount = rows[key].get('mountPath')
    assert mount in (legacy, cryptex), 'Preferred pair moved to an unrecorded mount'
    for identifier in (key, twin):
        expected = {**retained[identifier], 'mountPath': mount, 'runtimeBundlePath': mount + bundle}
        assert rows[identifier] == expected, 'Preferred twin changed or pair did not converge'
    verify_image_mount(original_disks, payload, legacy, cryptex)
    verify_image_mount(current_disks, payload, mount, cryptex if mount == legacy else legacy)


def cleanup_original_images(current):
    """Two bulk deletions and at most one documented, asset-specific UUID recovery."""
    import plistlib
    catalog = original_catalog(current)
    (evidence / 'original-payload-catalog.json').write_text(json.dumps(catalog, indent=2) + '\n')
    old_mounts = {r['mountPath'] for r in current.values() if r.get('mountPath')}
    receipt = {'mutationLimit': 3, 'bulkMutationLimit': 2, 'mutations': 0, 'totalDeadlineSeconds': 600, 'stage': 'preflight'}
    deadline = time.monotonic() + 600

    def save():
        (evidence / 'aggregate-cleanup.json').write_text(json.dumps(receipt, indent=2) + '\n')

    def remaining(limit):
        value = min(limit, deadline - time.monotonic())
        assert value > 0, 'Aggregate cleanup exceeded 600 seconds'
        return value

    def observe(name):
        rows = capture(name + '.json', timeout=remaining(30))
        validate_original_rows(rows, catalog, pending=True)
        old_mounts.update(r['mountPath'] for r in rows.values() if r.get('mountPath'))
        return rows

    def disk_state(name):
        raw = subprocess.check_output(['hdiutil', 'info', '-plist'], timeout=remaining(30))
        (evidence / (name + '.plist')).write_bytes(raw)
        mounts = subprocess.check_output(['/sbin/mount'], text=True, timeout=remaining(30))
        (evidence / (name + '.mounts.txt')).write_text(mounts)
        return plistlib.loads(raw), mounts

    def missing_payloads():
        return [p for entry in catalog.values() for p in entry['payloads'] if Path(p).exists()]

    def physical_absence(name, *, allow_pending=False):
        assert not missing_payloads(), 'Original payload remains'
        for root in catalog:
            path = Path(root)
            assert not path.is_file(), 'Original runtime image remains'
            assert not any(p.is_file() for p in path.rglob('*.dmg')), 'Unrecorded original payload remains'
        disks, mounts = disk_state(name)
        pending = []
        for image in disks.get('images', []):
            attached_path = image.get('image-path', '')
            roots = [root for root in catalog if attached_path == root or attached_path.startswith(root.rstrip('/') + '/')]
            image_mounts = {e['mount-point'] for e in image.get('system-entities', []) if e.get('mount-point')}
            if roots:
                assert len(roots) == 1
                root = roots[0]
                assert attached_path == root or attached_path in catalog[root]['payloads'], 'Unrecorded original image remains attached'
                assert all(m.startswith(('/Library/Developer/CoreSimulator/Volumes/',
                                         '/private/var/run/com.apple.security.cryptexd/mnt/')) for m in image_mounts), 'Unexpected original image mount path'
                old_mounts.update(image_mounts)
                pending.append('Old runtime image remains attached: ' + attached_path)
            else:
                assert not old_mounts.intersection(image_mounts), 'Foreign image occupies an old runtime mount'
        if any(os.path.ismount(m) for m in old_mounts):
            pending.append('Old runtime volume is still mounted')
        if any(' on ' + m + ' (' in mounts for m in old_mounts):
            pending.append('Old runtime mount remains')
        (evidence / (name + '-pending.json')).write_text(json.dumps(pending, indent=2) + '\n')
        if not allow_pending:
            assert not pending, '; '.join(pending)
        return not pending

    def command(name, args, *, before=None):
        receipt['stage'] = name
        if before is not None:
            if args == ['xcrun', 'simctl', 'runtime', 'delete', 'all']:
                assert receipt['mutations'] < 2, 'No third bulk deletion permitted'
            else:
                assert name == 'delete-recovered-asset' and receipt['mutations'] == 2
                assert len(before) == 1 and args == ['xcrun', 'simctl', 'runtime', 'delete', next(iter(before))]
                assert receipt.get('assetRecoveryRoot'), 'Exact deletion lacks recovery authorization'
            receipt['mutations'] += 1
            (evidence / (name + '-before.json')).write_text(json.dumps(before, indent=2) + '\n')
        save()
        with (evidence / (name + '.log')).open('w') as output:
            result = subprocess.run(args, stdout=output, stderr=subprocess.STDOUT, timeout=remaining(300 if before is not None else 60))
        (evidence / (name + '-exit.json')).write_text(json.dumps({'exit': result.returncode}) + '\n')
        if before is None:
            result.check_returncode()
        else:
            if name == 'delete-recovered-asset':
                result.check_returncode()  # No fourth mutation or further recovery on any error.
            classified = classify_bulk_result(result.returncode, (evidence / (name + '.log')).read_text(), before)
            (evidence / (name + '-classification.json')).write_text(json.dumps({
                'exit': result.returncode, 'requiresVerification': True, 'recognizedErrors': classified}, indent=2) + '\n')
            return classified

    retained_preferred = {}

    def validate_retained(rows, before, stage):
        if 'convergedPreferredTwin' in receipt:
            key, twin = receipt['convergedPreferredTwin']
            assert set(rows) == {key, twin}, 'Previously converged pair changed'
            assert rows[key].get('mountPath') == rows[twin].get('mountPath') == receipt['convergedMount'], 'Converged mount changed'

        for key in set(before).intersection(rows):
            assert key in retained_preferred, 'Original UUID returned after retirement'
            twin = retained_preferred[key]
            if twin in rows and any(rows[i].get('mountPath') != retained[i].get('mountPath') for i in (key, twin)):
                verify_converged_twin(key, twin, before, retained, rows, catalog, original_disks, disk_state(stage + '-mount'))
                receipt['convergedPreferredTwin'] = [key, twin]
                receipt['convergedMount'] = rows[key]['mountPath']
                save()
                continue
            twin = preferred_cryptex_twin(key, before, rows, catalog, previously_deleting=before[key].get('state') == 'Deleting')
            assert twin == retained_preferred[key], 'Preferred twin changed'

    def wait_retired(before, name, *, allow_recreated, recreated_catalog=None, allow_preferred=False, deleting_errors=(), retry_deleting_pair=False):
        started = time.monotonic()
        until = started + remaining(210)
        attempt = 0
        stable_pair = None
        observed_twins = {}
        retired = set()
        transient_ownership = False
        previous_eligible = None
        while True:
            rows = observe(name + '-' + str(attempt))
            if retry_deleting_pair:
                if attempt == 0 and len(rows) == 2:
                    stable_pair = rows
                elif stable_pair != rows:
                    stable_pair = None
            ready_pairs = {}
            assert not retired.intersection(rows), 'Preferred registration returned after retirement'
            for original, twin in observed_twins.items():
                retired.update({original, twin} - rows.keys())
                root = before[original]['path']
                paths = {root, *catalog[root]['payloads']}
                assert all(key in (original, twin) for key, row in rows.items() if row['path'] in paths), 'Preferred twin changed'
                if twin in rows:
                    assert all(rows[twin].get(k) == before[original].get(k) for k in PREFERRED_SOURCE_FIELDS), 'Preferred twin changed source'
            for key, row in rows.items():
                if key in before:
                    assert all(row.get(k) == before[key].get(k) for k in ('identifier', 'path', 'runtimeIdentifier', 'build', 'version'))
                    if (key in deleting_errors or before[key].get('state') == 'Copying') and row.get('state') == 'Unusable':
                        original = before[key]
                        assert original.get('state') in ('Deleting', 'Copying') and original.get('kind') == 'Patchable Cryptex Disk Image'
                        if original.get('state') == 'Copying':
                            assert original.get('runtimeBundlePath'), 'Original Copying row lacks a recorded bundle'
                        assert re.fullmatch(r'/System/Library/AssetsV2/com_apple_MobileAsset_[A-Za-z0-9_]+SimulatorRuntime/[A-Za-z0-9]+\.asset/AssetData', original['path'])
                        assert original.get('parentMountPath') == original['path']
                        assert all(row.get(k) == original.get(k) for k in ('kind', 'parentMountPath', 'runtimeBundlePath'))
                        if row.get('mountPath') != original.get('mountPath'):
                            # An asynchronous registration can publish its mount later.
                            # Bind it to the original bundle; it is still not retired.
                            mount = row.get('mountPath')
                            assert not original.get('mountPath') and isinstance(mount, str)
                            assert re.fullmatch(r'/Library/Developer/CoreSimulator/Volumes/[A-Za-z0-9]+_' + re.escape(original['build']), mount)
                            assert original.get('runtimeBundlePath', '').startswith(mount + '/Library/Developer/CoreSimulator/Profiles/Runtimes/')
                        assert row.get('unusableSubstate') == row.get('unusableErrorMessage') == 'Cryptex Mount Preferred'
                        # Still outstanding: this observation never authorizes another deletion.
                        receipt.setdefault('pendingPreferredRetirements', {})[key] = attempt
                        save()
                    elif row.get('state') != 'Deleting':
                        assert allow_preferred, 'Old registration did not enter Deleting'
                        twin = preferred_cryptex_twin(key, before, rows, catalog, observe_pending=True)
                        if twin is None:
                            assert key in observed_twins, 'Preferred original lacks an observed same-asset twin'
                        else:
                            observed_twins[key] = twin
                            if rows[twin]['state'] == 'Ready':
                                ready_pairs[key] = twin
                        if key not in ready_pairs:
                            transient_ownership = True
                else:
                    if not allow_recreated:
                        assert recreated_catalog is not None, 'Runtime recreated after final deletion; no further mutation permitted'
                        validate_original_rows({key: row}, recreated_catalog, pending=True)
            if recreated_catalog is not None:
                assert len(set(rows) - set(before)) <= 1, 'Asset recovery exposed more than one registration'
            remaining_originals = set(before).intersection(rows)
            # Observe as many validated original assets as simdiskimaged is retiring,
            # but carry at most one complete pair into the existing recovery scan.
            unpaired = any(old not in rows and twin in rows for old, twin in observed_twins.items())
            if len(observed_twins) > 1:
                transient_ownership = True
            sole_pair = len(ready_pairs) == 1 and remaining_originals == ready_pairs.keys()
            eligible = not unpaired and (not remaining_originals or sole_pair)
            # After staging or multiple pairs, confirm the eligible inventory on the next poll.
            if eligible and (not transient_ownership or previous_eligible == rows):
                if ready_pairs:
                    retained_preferred.update(ready_pairs)
                    receipt['retainedPreferredTwins'] = dict(retained_preferred)
                    save()
                return rows
            previous_eligible = rows if eligible else None
            # simctl asked us to retry in at most 180s. Give ordinary retirement
            # the full 210s first. Revalidate the sole remaining pair again after scan.
            if (retry_deleting_pair and time.monotonic() >= started + 210 and not retained_preferred
                    and stable_pair is not None and len(remaining_originals) == 1 and remaining_originals <= deleting_errors):
                key = next(iter(remaining_originals))
                if rows[key].get('state') == 'Unusable' and before[key].get('platformIdentifier') == 'com.apple.platform.appletvsimulator':
                    retained_preferred[key] = preferred_cryptex_twin(key, before, rows, catalog, previously_deleting=True)
                    receipt['retainedPreferredTwins'] = dict(retained_preferred)
                    save()
                    return rows
            assert time.monotonic() < until, 'Original deletion did not retire within 210 seconds'
            time.sleep(max(0, min(5, until - time.monotonic(), remaining(5))))
            attempt += 1

    def all_ready(rows):
        validate_original_rows(rows, catalog)
        return all(r.get('state') in ('Ready', 'Unusable') for r in rows.values())

    def payloads_registered(rows):
        for root, entry in catalog.items():
            surviving = [p for p in entry['payloads'] if Path(p).exists()]
            if surviving and not any(r.get('path') == root for r in rows.values()):
                if not all(any(r.get('path') == p for r in rows.values()) for p in surviving):
                    return False
        return True

    try:
        save()
        original_disks = disk_state('disks-before-removal')
        command('delete-all-dry-run', ['xcrun', 'simctl', 'runtime', 'delete', 'all', '--dry-run'])
        first = observe('delete-all-current')
        validate_original_rows(first, catalog)
        assert first, 'Runtime inventory disappeared before command'
        first_errors = command('delete-all', ['xcrun', 'simctl', 'runtime', 'delete', 'all'], before=first)
        retained = wait_retired(first, 'all-removal-wait', allow_recreated=True, allow_preferred=not first_errors,
                     deleting_errors={e['identifier'] for e in first_errors if e['classification'] == 'already-deleting'},
                     retry_deleting_pair=bool(first_errors) and all(e['classification'] == 'already-deleting' for e in first_errors))
        command('purge-recovery-scan', ['xcrun', 'simctl', 'runtime', 'scan-and-mount'])
        until = time.monotonic() + remaining(120)
        count = 0
        while True:
            rows = observe('recovery-settle-' + str(count))
            validate_retained(rows, first, 'recovery-settle-' + str(count))
            # Pending identities are observable but can never authorize deletion.
            known = all(all(r.get(k) for k in ('runtimeIdentifier', 'build', 'version')) for r in rows.values())
            if known and all_ready(rows) and payloads_registered(rows):
                break
            assert time.monotonic() < until, 'Recovery scan did not settle within 120 seconds'
            time.sleep(max(0, min(5, until - time.monotonic(), remaining(5))))
            count += 1
        second_errors = []
        asset_recovery_root = None
        if rows:
            second = observe('delete-recreated-current')
            assert second, 'Recreated inventory disappeared before second deletion'
            validate_retained(second, first, 'delete-recreated-current')
            if 'convergedPreferredTwin' in receipt:
                assert observe('delete-recreated-after-mount-check') == second, 'Runtime inventory changed during mount verification'
            assert all_ready(second) and payloads_registered(second), 'Recovery changed before second deletion'
            second_errors = command('delete-recreated-originals', ['xcrun', 'simctl', 'runtime', 'delete', 'all'], before=second)
            if any(e['classification'] == 'mobileasset-not-reclaimed' for e in second_errors):
                asset_recovery_root = eligible_asset_recovery(first_errors, second_errors, catalog)
                receipt['assetRecoveryRoot'] = asset_recovery_root
                save()
            wait_retired(second, 'recreated-removal-wait', allow_recreated=False,
                         recreated_catalog={asset_recovery_root: catalog[asset_recovery_root]} if asset_recovery_root else None)
        if asset_recovery_root is not None:
            root = asset_recovery_root
            scoped_catalog = {root: catalog[root]}
            command('asset-recovery-scan', ['xcrun', 'simctl', 'runtime', 'scan-and-mount'])
            until = time.monotonic() + remaining(120)
            count = 0
            while True:
                recovered = observe('asset-recovery-settle-' + str(count))
                assert len(recovered) <= 1, 'Asset recovery exposed more than one registration'
                validate_original_rows(recovered, scoped_catalog, pending=True)
                known = all(all(r.get(k) for k in ('runtimeIdentifier', 'build', 'version')) for r in recovered.values())
                if recovered and known and all_ready(recovered):
                    break
                if time.monotonic() >= until:
                    # A late registration can still authorize the exact retry. After
                    # the full window an absent asset goes to physical verification.
                    assert not recovered and not missing_payloads(), 'Asset recovery did not settle within 120 seconds'
                    break
                time.sleep(max(0, min(5, until - time.monotonic(), remaining(5))))
                count += 1
            if recovered:
                exact = observe('delete-recovered-asset-current')
                assert len(exact) == 1 and set(exact) == set(recovered), 'Recovered UUID changed before deletion'
                validate_original_rows(exact, scoped_catalog)
                assert all_ready(exact)
                for key, row in exact.items():
                    assert all(row.get(k) == recovered[key].get(k) for k in ('identifier', 'path', 'runtimeIdentifier', 'build', 'version'))
                command('delete-recovered-asset', ['xcrun', 'simctl', 'runtime', 'delete', next(iter(exact))], before=exact)
                wait_retired(exact, 'asset-recovery-removal-wait', allow_recreated=False)
        assert not observe('all-before-confirmation'), 'Runtime remains before confirmation'
        command('confirm-removal-scan', ['xcrun', 'simctl', 'runtime', 'scan-and-mount'])
        receipt['stage'] = 'physical-settle'; save()
        until = time.monotonic() + remaining(210)
        count = 0
        while True:
            assert not observe('physical-settle-' + str(count)), 'Runtime registration reappeared during physical settle'
            if physical_absence('disks-settle-' + str(count), allow_pending=True):
                break
            assert time.monotonic() < until, 'Original physical cleanup did not settle within 210 seconds'
            time.sleep(max(0, min(5, until - time.monotonic(), remaining(5))))
            count += 1
        receipt['stage'] = 'sustained-absence'; save()
        until = time.monotonic() + 60
        count = 0
        while True:
            assert not observe('all-absence-' + str(count)), 'Runtime registration reappeared'
            physical_absence('disks-absence-' + str(count))
            if time.monotonic() >= until:
                break
            time.sleep(max(0, min(5, until - time.monotonic(), remaining(5))))
            count += 1
        receipt.update(outcome='success', absenceObservations=count + 1, oldMounts=sorted(old_mounts))
        save()
        return old_mounts, count + 1
    except BaseException as error:
        receipt.update(outcome='failure', error=str(error))
        # A diagnostic failure must never replace the cleanup exception.
        try:
            save()
        except BaseException:
            pass
        try:
            collect_cleanup_failure(catalog)
        except BaseException:
            pass
        raise


def refresh_user_service(expected):
    """Refresh the current user service once, before any simulator creation or boot."""
    assert os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
    assert os.environ.get('GITHUB_ACTIONS') == 'true'
    assert platform.system() == 'Darwin' and platform.machine() == 'arm64'
    assert os.environ.get('DEVELOPER_DIR') == '/Applications/Xcode_27.1.app/Contents/Developer'
    uid = os.getuid()
    assert uid != 0
    p = evidence
    pattern = r'com\.apple\.CoreSimulator\.CoreSimulatorService'
    receipt = {'uid': uid, 'signal': 'TERM', 'scope': 'one pre-create refresh, no sudo or escalation'}
    def save():
        (p / 'service-refresh.json').write_text(json.dumps(receipt, indent=2) + '\n')
    def pids():
        r = subprocess.run(['/usr/bin/pgrep', '-u', str(uid), '-x', pattern], capture_output=True, text=True, timeout=10)
        assert r.returncode in (0, 1), r.stderr
        return [int(s) for s in r.stdout.split()]
    def inventory(name):
        raw = subprocess.check_output(['xcrun', 'simctl', 'list', '-j'], text=True, timeout=60)
        (p / name).write_text(raw)
        d = json.loads(raw)
        assert all(v['state'] == 'Shutdown' for rows in d['devices'].values() for v in rows), 'A simulator is active; do not refresh its service'
        targets = [r for r in d['runtimes'] if r['identifier'] == expected['runtimeIdentifier']]
        assert len(targets) == 1 and targets[0].get('isAvailable') is True
        r = targets[0]
        assert r['buildversion'] == expected['build'] and r['bundlePath'] == expected['runtimeBundlePath']
        assert Path(r['runtimeRoot']).is_dir(), 'RuntimeRoot is unavailable'
        raw = subprocess.check_output(['xcrun', 'simctl', 'runtime', 'list', '-j'], text=True, timeout=30)
        (p / (name + '.images.json')).write_text(raw)
        rows = json.loads(raw)
        targets = [r for r in rows.values() if r.get('runtimeIdentifier') == expected['runtimeIdentifier'] and r.get('build') == expected['build']]
        assert len(targets) == 1
        r = targets[0]
        for key in ('identifier', 'build', 'runtimeIdentifier', 'path', 'mountPath', 'runtimeBundlePath', 'state', 'kind'):
            assert r.get(key) == expected.get(key), key
        assert r['kind'] == 'Disk Image' and r['state'] == 'Ready'
        assert not r.get('parentMountPath') and not r.get('parentIdentifier')
        assert Path(r['path']).is_file() and Path(r['mountPath']).is_dir() and Path(r['runtimeBundlePath']).is_dir()
    try:
        inventory('service-before.json')
        old = pids(); assert len(old) == 1, old
        detail = subprocess.check_output(['/bin/ps', '-p', str(old[0]), '-o', 'uid=', '-o', 'comm='], text=True, timeout=10).strip()
        owner, command = detail.split(None, 1)
        assert int(owner) == uid and Path(command).name == 'com.apple.CoreSimulator.CoreSimulatorService', detail
        receipt.update(oldPids=old, oldProcess=detail, beforeVerified=True, signalSent=False); save()
        result = subprocess.run(['/usr/bin/pkill', '-TERM', '-u', str(uid), '-x', pattern], capture_output=True, text=True, timeout=10)
        receipt.update(signalSent=True, signalExit=result.returncode, signalStderr=result.stderr); save()
        result.check_returncode()
        deadline = time.monotonic() + 60
        while set(old).intersection(pids()):
            assert time.monotonic() < deadline, 'Original service did not exit; no escalation permitted'
            time.sleep(1)
        receipt['oldExited'] = True; save()
        inventory('service-after.json')
        new = pids(); assert len(new) == 1 and not set(old).intersection(new), new
        receipt.update(newPids=new, afterVerified=True, outcome='success'); save()
    except BaseException as error:
        receipt.update(outcome='failure', error=str(error)); save(); raise


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def payload_identity(info):
    assert stat.S_ISREG(info.st_mode), 'Payload must be a regular file'
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def preserve_original_payload(before):
    selected = targets(before)
    assert any(r.get('state') == 'Ready' for r in selected)
    assert len({r['path'] for r in selected}) == 1, 'Ambiguous original target asset'
    assert all(r.get('version') == '27.0' and
               r.get('platformIdentifier') == 'com.apple.platform.iphonesimulator' and
               r.get('kind') in ('Patchable Cryptex Disk Image', 'Disk Image') and
               r.get('supportedArchitectures') == ['arm64'] for r in selected)
    root = selected[0]['path']
    catalog = original_catalog(before)
    payloads = catalog[root]['payloads']
    assert len(payloads) == 1, 'Expected one original disk-image payload'
    source = Path(payloads[0])
    assert source.resolve() == source
    relative_payload = str(source.relative_to(root))
    identity = payload_identity(source.lstat())
    assert identity[2] == PAYLOAD_BYTES, 'Original payload size differs from qualified image'
    export = Path('.build/runtime-export')
    export.mkdir()
    saved_image = export.resolve() / source.name
    assert not str(saved_image).startswith(('/System/Library/AssetsV2/', '/Library/Developer/CoreSimulator/'))
    with os.fdopen(os.open(source, os.O_RDONLY | os.O_NOFOLLOW), 'rb') as original, saved_image.open('xb') as saved:
        assert payload_identity(os.fstat(original.fileno())) == identity, 'Original payload was replaced'
        shutil.copyfileobj(original, saved, 1024 * 1024)
        assert payload_identity(os.fstat(original.fileno())) == identity, 'Original payload changed during copy'
    assert payload_identity(source.lstat()) == identity, 'Original payload was replaced during copy'
    assert saved_image.stat().st_size == PAYLOAD_BYTES and sha256(saved_image) == PAYLOAD_SHA256, 'Saved payload differs from qualified image'
    (evidence / 'saved-payload.json').write_text(json.dumps({
        'mode': 'copy-original', 'source': str(source), 'sourceRoot': root,
        'relativePayload': relative_payload, 'sourceIdentity': identity,
        'path': str(saved_image), 'bytes': PAYLOAD_BYTES, 'sha256': PAYLOAD_SHA256}) + '\n')
    return saved_image, source, identity, catalog


def prepare():
    assert os.environ.get('GITHUB_REPOSITORY') == 'palatis3/room-in-the-cart'
    assert os.getuid() != 0
    before = capture('before.json')
    saved_image, source, identity, catalog = preserve_original_payload(before)
    saved_identity = payload_identity(saved_image.lstat())
    devices = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', '-j'], text=True, timeout=30))
    assert all(d['state'] == 'Shutdown' for rows in devices['devices'].values() for d in rows)
    current = capture('all-before-removal.json')
    assert current, 'No preloaded runtimes to isolate'
    validate_original_rows(current, catalog)
    assert payload_identity(source.lstat()) == identity, 'Original payload changed before cleanup'
    assert payload_identity(saved_image.lstat()) == saved_identity, 'Saved payload changed before cleanup'
    old_mounts, absence_observations = cleanup_original_images(current)
    assert saved_image.is_file() and sha256(saved_image) == PAYLOAD_SHA256
    (evidence / 'all-removal-verified.json').write_text(json.dumps({'registrations': 0, 'oldMounts': sorted(old_mounts),
        'absenceObservations': absence_observations, 'savedPayloadSha256': PAYLOAD_SHA256}) + '\n')
    def original_rows(rows):
        # No other preloaded runtime is allowed to return during this experiment.
        return [r for r in rows.values() if r.get('runtimeIdentifier') != runtime or r.get('build') != build]
    disk_image = saved_image
    (evidence / 'import-input.json').write_text(json.dumps({
        'mode': 'direct-dmg', 'path': str(disk_image.resolve()),
        'relativePayload': str(source.relative_to(targets(before)[0]['path']))}) + '\n')
    with (evidence / 'import.log').open('w') as log:
        subprocess.run(['sudo', '-n', '/usr/bin/env',
                        'DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer',
                        '/usr/bin/xcodebuild', '-importPlatform', str(disk_image.resolve())],
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    after = capture('after-import.json')
    assert not original_rows(after), 'Original asset reappeared during import'
    installed = targets(after)
    assert len(installed) == 1 and installed[0].get('state') == 'Ready'
    target = installed[0]
    assert target.get('kind') == 'Disk Image', target
    assert not target.get('parentMountPath') and not target.get('parentIdentifier'), target
    assert target.get('mountPath') and Path(target['mountPath']).is_dir()
    path = target.get('path', '')
    assert path.startswith('/Library/Developer/CoreSimulator/') and '/Images/' in path, path
    assert Path(path).exists() and Path(target['runtimeBundlePath']).is_dir()
    assert 'arm64' in target.get('supportedArchitectures', [])
    (evidence / 'target.json').write_text(json.dumps(target, indent=2) + '\n')
    refresh_user_service(target)
    print('Imported iOS 27.0/24A434 runtime and refreshed user service verified.')


def verify():
    current = capture('after-tests.json')
    before = json.loads((evidence / 'target.json').read_text())
    # Preserve physical availability even when registry mount metadata vanishes.
    # This is diagnostic evidence only: the identity/mount assertions below stay strict.
    filesystem = {'observedAt': time.time(), 'paths': {}}
    for key in ('path', 'mountPath', 'runtimeBundlePath'):
        value = before.get(key)
        filesystem['paths'][key] = {
            'path': value,
            'exists': Path(value).exists() if value else None,
            'isDirectory': Path(value).is_dir() if value else None,
        }
        if key == 'mountPath':
            filesystem['paths'][key]['isMount'] = os.path.ismount(value) if value else None
    (evidence / 'verification-filesystem.json').write_text(json.dumps(filesystem, indent=2) + '\n')
    installed = targets(current)
    assert len(current) == 1, 'An unused runtime reappeared'
    assert len(installed) == 1, 'Expected exactly one target registration'
    after = installed[0]
    assert after['state'] == 'Ready'
    assert after.get('kind') == 'Disk Image', after
    assert not after.get('parentMountPath') and not after.get('parentIdentifier'), after
    assert after.get('mountPath') and Path(after['mountPath']).is_dir()
    for key in ('identifier', 'build', 'runtimeIdentifier', 'path', 'mountPath', 'runtimeBundlePath'):
        assert before.get(key) == after.get(key), 'Runtime changed during tests: ' + key
    assert Path(after['path']).exists() and Path(after['runtimeBundlePath']).is_dir()
    print('Imported runtime identity, mount and bundle retained.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=('prepare', 'verify'))
    args = parser.parse_args()
    assert os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
    assert os.environ.get('GITHUB_ACTIONS') == 'true'
    assert platform.system() == 'Darwin' and platform.machine() == 'arm64'
    assert os.environ.get('CI_IPHONE_RUNTIME') == runtime
    assert os.environ.get('DEVELOPER_DIR') == '/Applications/Xcode_27.1.app/Contents/Developer'
    evidence.mkdir(parents=True, exist_ok=True)
    if args.operation == 'prepare':
        prepare()
    else:
        verify()


if __name__ == '__main__':
    main()
