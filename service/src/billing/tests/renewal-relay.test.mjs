import assert from 'node:assert/strict';
import { createHmac, randomBytes, randomUUID } from 'node:crypto';
import test from 'node:test';
import { recordRenewalDelivery, webhookKey } from '../../../dist/billing/renewal-webhook.js';
import worker from '../../../../config/renewal-relay/worker.mjs';

const sourceKey = randomBytes(32);
const appKey = randomBytes(32);
const env = {
  MX_RENEWAL_RELAY_ENABLED: 'true',
  RESEND_WEBHOOK_SECRET: `whsec_${sourceKey.toString('base64')}`,
  APP_WEBHOOK_SECRET: `whsec_${appKey.toString('base64')}`,
};
const url = 'https://candidate-relay.example.invalid/v1/resend/renewal-status';
const canonical = 'https://room-in-the-cart-production.vercel.app/v1/renewal-notices/delivery';
const provider = randomUUID();
const dispatch = randomUUID();
const owned = 'Venture House Group <notice@renewals.roominthecart.com>';

function sign(key, id, timestamp, body) {
  return `v1,${createHmac('sha256', key).update(`${id}.${timestamp}.${body}`).digest('base64')}`;
}

function source(type = 'email.delivered', fields = {}, { key = sourceKey, age = 0 } = {}) {
  const body = JSON.stringify({ type, data: {
    from: owned, to: ['synthetic@example.invalid'], subject: 'Fixture subject',
    email_id: provider, tags: { renewal_dispatch: dispatch, extra: 'Fixture extra' },
    bounce: { message: 'Fixture bounce' }, ...fields,
  } });
  const id = `msg_${randomUUID()}`;
  const timestamp = String(Math.floor(Date.now() / 1000) - age);
  return new Request(url, { method: 'POST', body, headers: {
    'svix-id': id, 'svix-timestamp': timestamp, 'svix-signature': sign(key, id, timestamp, body),
  } });
}

function verifiedProjection(target, options) {
  assert.equal(target, canonical);
  assert.equal(options.redirect, 'manual');
  assert.deepEqual(Object.keys(options.headers).sort(), [
    'Cache-Control', 'Content-Type', 'svix-id', 'svix-signature', 'svix-timestamp',
  ].sort());
  const { headers, body } = options;
  assert.equal(headers['svix-signature'], sign(appKey, headers['svix-id'], headers['svix-timestamp'], body));
  const event = JSON.parse(body);
  assert.deepEqual(Object.keys(event), ['type', 'data']);
  assert.deepEqual(Object.keys(event.data), ['email_id', 'tags']);
  assert.deepEqual(Object.keys(event.data.tags), ['renewal_dispatch']);
  return event;
}

test('off by default, rejects bad signatures, and ignores another brand with the same signed tag', async t => {
  const orig = t.mock.method(globalThis, 'fetch', async () => assert.fail('Unexpected forwarded callback'));
  const consoleMocks = ['log', 'error', 'warn', 'info', 'debug'].map(method => t.mock.method(console, method));
  const otherBrand = source('email.delivered', { from: 'Other brand <notices@example.invalid>' });
  const otp = source('email.delivered', { from: 'Room in the Cart <otp@auth.roominthecart.com>' });
  for (const request of [otherBrand, otp, source('email.delivered', { tags: {} }),
    source('email.delivered', { tags: { renewal_dispatch: 'not-a-dispatch' } }), source('email.opened')]) {
    const response = await worker.fetch(request, env);
    assert.equal(response.status, 200);
    assert.equal(await response.text(), '');
  }
  assert.equal((await worker.fetch(source('email.delivered', {}, { key: appKey }), env)).status, 401);
  assert.equal((await worker.fetch(source('email.delivered', {}, { age: 301 }), env)).status, 401);
  assert.equal((await worker.fetch(source(), {})).status, 404);
  assert.equal((await worker.fetch(source(), { ...env, APP_WEBHOOK_SECRET: env.RESEND_WEBHOOK_SECRET })).status, 503);
  assert.equal(orig.mock.callCount(), 0);
  assert.equal(consoleMocks.reduce((sum, mock) => sum + mock.mock.callCount(), 0), 0);
});

test('signed projection reaches only the canonical verifier; the app owns membership and duplicate safety', async t => {
  const changes = [];
  const rows = new Map([[dispatch, { state: 'attempted', provider: null }]]);
  const pool = { async query(sql, [id, email, outcome]) {
    assert.equal(sql, 'SELECT ritc.apply_renewal_delivery($1,$2,$3)');
    const row = rows.get(id);
    if (row && (row.provider === null || row.provider === email) &&
        (row.state === 'attempted' || row.state === 'accepted' && outcome !== 'accepted' ||
          row.state === 'delivered' && outcome === 'failed')) {
      row.provider = email;
      row.state = outcome;
      changes.push(outcome);
    }
  } };
  const origin = t.mock.method(globalThis, 'fetch', async (target, options) => {
    verifiedProjection(target, options);
    await recordRenewalDelivery(pool, webhookKey(env.APP_WEBHOOK_SECRET), Buffer.from(options.body), options.headers);
    return Response.json({ accepted: true });
  });
  const delivered = source();
  assert.equal((await worker.fetch(delivered.clone(), env)).status, 200);
  assert.equal((await worker.fetch(delivered, env)).status, 200);
  assert.equal((await worker.fetch(source('email.bounced', { email_id: randomUUID() }), env)).status, 200);
  assert.equal((await worker.fetch(source('email.bounced', { tags: { renewal_dispatch: randomUUID() } }), env)).status, 200);
  assert.equal((await worker.fetch(source('email.bounced'), env)).status, 200);
  assert.equal((await worker.fetch(source('email.sent'), env)).status, 200);
  assert.equal(origin.mock.callCount(), 6);
  assert.deepEqual(changes, ['delivered', 'failed']);
  assert.deepEqual([...rows.values()], [{ state: 'failed', provider }]);
});

test('temporarily unavailable, redirected, and ambiguous app responses request provider retry', async t => {
  const replies = [new Response(null, { status: 503 }), new Response(null, { status: 302 }),
    new Response('<h1>Unrelated page</h1>'), Response.json({ accepted: false }),
    Response.json({ accepted: true })];
  const origin = t.mock.method(globalThis, 'fetch', async (target, options) => {
    const event = verifiedProjection(target, options);
    assert.equal(event.type, 'email.suppressed');
    assert.equal(event.data.email_id, provider);
    return replies.shift();
  });
  const responseStatuses = [];
  for (let attempt = 0; attempt < 5; attempt++) {
    responseStatuses.push((await worker.fetch(source('email.suppressed'), env)).status);
  }
  assert.deepEqual(responseStatuses, [503, 503, 503, 503, 200]);
  assert.equal(origin.mock.callCount(), 5);
});
