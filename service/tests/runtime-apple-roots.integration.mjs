import assert from 'node:assert/strict';
import {mkdtemp, rm, writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';
import {createRuntime} from '../dist/runtime.js';

test('the public service starts with bundled Apple roots and rejects unavailable or invalid custom roots', async () => {
  const database = process.env.TEST_DATABASE_URL;
  assert.ok(database, 'A disposable runtime database is required');
  const roots = ['AppleIncRootCertificate.cer', 'AppleRootCA-G2.cer', 'AppleRootCA-G3.cer']
    .map(name => 'service/src/billing/certificates/' + name);
  const env = {
    DATABASE_URL: database, APPLE_BUNDLE_ID: 'invalid.example.ritc',
    APPLE_ENVIRONMENT: 'Production', APPLE_APP_ID: '12345', APPLE_ROOT_CA_PATHS: roots.join(','),
  };
  const previous = process.cwd();
  const directory = await mkdtemp(join(tmpdir(), 'ritc-public-apple-roots-'));
  try {
    process.chdir(directory);
    const runtime = await createRuntime(env);
    try {
      await new Promise(resolve => runtime.server.listen(0, '127.0.0.1', resolve));
      const response = await fetch('http://127.0.0.1:' + runtime.server.address().port + '/health');
      assert.equal(response.status, 200);
      assert.equal((await response.json()).status, 'running');
    } finally {
      await new Promise(resolve => runtime.server.close(resolve));
      await runtime.close();
    }

    const custom = join(directory, 'AppleRootCA-G3.cer');
    const options = {...env, APPLE_ROOT_CA_PATHS: [roots[0], custom].join(',')};
    await assert.rejects(createRuntime(options), {code: 'ENOENT', path: custom});
    await writeFile(custom, 'invalid certificate');
    await assert.rejects(createRuntime(options), /PEM|certificate|ASN1/i);
  } finally {
    process.chdir(previous);
    await rm(directory, {recursive: true, force: true});
  }
});
