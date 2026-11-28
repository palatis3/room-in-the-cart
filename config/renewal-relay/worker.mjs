const endpoint = 'https://room-in-the-cart-production.vercel.app/v1/renewal-notices/delivery';
const sender = 'Venture House Group <notice@renewals.roominthecart.com>';
const events = new Set(['email.sent', 'email.delivered', 'email.bounced', 'email.complained', 'email.failed', 'email.suppressed']);
const dispatchUUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const emailUUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const encoder = new TextEncoder();
const decoder = new TextDecoder('utf-8', { fatal: true });

function empty(status) {
  return new Response(null, { status, headers: { 'Cache-Control': 'no-store' } });
}

function bytes(base64) {
  return Uint8Array.from(atob(base64), character => character.charCodeAt(0));
}

function signedBytes(id, timestamp, raw) {
  const prefix = encoder.encode(`${id}.${timestamp}.`);
  const message = new Uint8Array(prefix.length + raw.length);
  message.set(prefix);
  message.set(raw, prefix.length);
  return message;
}

async function signingKey(secret, usage) {
  if (!/^whsec_[A-Za-z0-9+/]+={0,2}$/.test(secret)) throw Error('Signing key unavailable');
  const value = bytes(secret.slice(6));
  if (value.length < 16 || btoa(String.fromCharCode(...value)) !== secret.slice(6)) {
    throw Error('Signing key unavailable');
  }
  return crypto.subtle.importKey('raw', value, { name: 'HMAC', hash: 'SHA-256' }, false, [usage]);
}

async function limitedBody(body, limit) {
  if (!body) return null;
  const reader = body.getReader();
  const buffer = new Uint8Array(limit);
  let offset = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return buffer.subarray(0, offset);
    if (offset + value.length > limit) {
      await reader.cancel();
      return null;
    }
    buffer.set(value, offset);
    offset += value.length;
  }
}

async function verifiedProjection(request, key) {
  const id = request.headers.get('svix-id') ?? '';
  const timestamp = request.headers.get('svix-timestamp') ?? '';
  const signatures = request.headers.get('svix-signature') ?? '';
  if (!/^msg_[A-Za-z0-9_-]{1,150}$/.test(id) || !/^\d{10}$/.test(timestamp) ||
      Math.abs(Date.now() / 1000 - Number(timestamp)) > 300 || !signatures || signatures.length > 2048) return { status: 401 };
  const raw = await limitedBody(request.body, 65_536);
  if (!raw) return { status: 401 };
  const message = signedBytes(id, timestamp, raw);
  for (const signature of signatures.split(' ')) {
    if (/^v1,[A-Za-z0-9+/]{43}=$/.test(signature) &&
        await crypto.subtle.verify('HMAC', key, bytes(signature.slice(3)), message)) {
      try { return { status: 200, event: project(JSON.parse(decoder.decode(raw))) }; }
      catch { return { status: 422 }; }
    }
  }
  return { status: 401 };
}

function project(event) {
  if (!events.has(event?.type)) return null;
  const data = event.data;
  const dispatch = data?.tags?.renewal_dispatch;
  if (data?.from !== sender || !Array.isArray(data.to) || data.to.length !== 1 ||
      typeof dispatch !== 'string' || !dispatchUUID.test(dispatch) ||
      typeof data.email_id !== 'string' || !emailUUID.test(data.email_id)) return null;
  return { type: event.type, data: { email_id: data.email_id, tags: { renewal_dispatch: dispatch } } };
}

async function forward(event, key) {
  const id = `msg_${crypto.randomUUID()}`;
  const timestamp = String(Math.floor(Date.now() / 1000));
  const body = JSON.stringify(event);
  const digest = await crypto.subtle.sign('HMAC', key, signedBytes(id, timestamp, encoder.encode(body)));
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 8000);
  try {
    const response = await fetch(endpoint, {
      method: 'POST',
      redirect: 'manual',
      signal: controller.signal,
      headers: {
        'Content-Type': 'application/json',
        'Cache-Control': 'no-store',
        'svix-id': id,
        'svix-timestamp': timestamp,
        'svix-signature': `v1,${btoa(String.fromCharCode(...new Uint8Array(digest)))}`,
      },
      body,
    });
    if (response.status !== 200 || !response.headers.get('Content-Type')?.startsWith('application/json')) {
      await response.body?.cancel();
      return false;
    }
    const raw = await limitedBody(response.body, 512);
    return raw !== null && JSON.parse(decoder.decode(raw))?.accepted === true;
  } finally {
    clearTimeout(timeout);
  }
}

export default {
  async fetch(request, env) {
    if (env.MX_RENEWAL_RELAY_ENABLED !== 'true' || request.method !== 'POST' ||
        new URL(request.url).pathname !== '/v1/resend/renewal-status') return empty(404);
    const { RESEND_WEBHOOK_SECRET, APP_WEBHOOK_SECRET } = env;
    if (!RESEND_WEBHOOK_SECRET || !APP_WEBHOOK_SECRET || RESEND_WEBHOOK_SECRET === APP_WEBHOOK_SECRET) return empty(503);
    try {
      const { status, event } = await verifiedProjection(request, await signingKey(RESEND_WEBHOOK_SECRET, 'verify'));
      if (!event) return empty(status);
      return empty(await forward(event, await signingKey(APP_WEBHOOK_SECRET, 'sign')) ? 200 : 503);
    } catch {
      return empty(503);
    }
  },
};
