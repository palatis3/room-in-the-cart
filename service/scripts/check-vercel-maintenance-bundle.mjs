import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import { readFile, readdir, realpath } from 'node:fs/promises';
import { join, resolve, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const source = fileURLToPath(new URL('../../', import.meta.url));
const output = resolve(process.argv[2] ?? join(source, '.vercel/output'));
const bundle = await realpath(join(output, 'functions/api/maintenance.func'));
const directory = 'service/src/billing/certificates';
const certificates = (await readdir(join(source, directory)))
  .filter(name => name.endsWith('.cer')).sort().map(name => join(directory, name));
assert.ok(certificates.length, 'Repository contains no Apple roots to check');

for (const entry of ['index', 'maintenance']) {
  const functionDir = await realpath(join(output, 'functions/api', entry + '.func'));
  const module = await realpath(join(functionDir, 'service/dist/billing/apple-roots.js'));
  assert.ok(module.startsWith(functionDir + sep), 'Apple root module is outside ' + entry + ' bundle');
  const { readAppleRoot } = await import(pathToFileURL(module));
  process.chdir(functionDir);
  for (const certificate of certificates) {
    const path = join(source, certificate);
    const expected = await readFile(path);
    assert.deepEqual(readAppleRoot(certificate), expected);
    assert.deepEqual(readAppleRoot('./' + certificate), expected);
    assert.deepEqual(readAppleRoot(path), expected);
  }
}
process.chdir(bundle);

const { createOperationsRuntime } = await import(pathToFileURL(join(bundle, 'service/dist/operations-runtime.js')));
const signingKey = generateKeyPairSync('ec', { namedCurve: 'prime256v1' }).privateKey;
const runtime = createOperationsRuntime({
  WORKER_DATABASE_URL: 'postgresql://fixture_worker@127.0.0.1/ritc_fixture',
  JWT_ISSUER: 'https://example.invalid/auth/v1',
  APPLE_ENVIRONMENT: 'Production',
  APPLE_APP_ID: '12345',
  APPLE_BUNDLE_ID: 'invalid.example.ritc',
  APPLE_PRODUCT_ID: 'invalid.example.ritc.annual',
  APPLE_ROOT_CA_PATHS: certificates.join(','),
  APPLE_ISSUER_ID: '5354001d-3bdf-4180-9e2d-eabcb5ff51c3',
  APPLE_KEY_ID: 'fixture-key',
  APPLE_SIGNING_KEY_PEM: signingKey.export({ type: 'pkcs8', format: 'pem' }),
  MX_RENEWAL_NOTICES_MODE: 'send',
  MX_RENEWAL_FROM: 'notice@renewals.roominthecart.com',
  MX_RENEWAL_RESEND_KEY: 'fixture-only',
  MX_RENEWAL_WEBHOOK_SECRET: 'whsec_' + Buffer.alloc(32).toString('base64'),
  MX_RENEWAL_TRACKING_DISABLED: 'true',
});
await runtime.close();
console.log('Maintenance bundle contains the Apple roots and initializes renewal send mode with fixture settings.');
