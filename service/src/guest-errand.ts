import { createHmac, randomBytes } from 'node:crypto';
import { z } from 'zod';
import { tokenHash, type Database } from './database.js';
import { ServiceError, unavailable } from './errors.js';

// Public vocabulary only. Keep aligned with GuestErrandItem on iOS.
// No general text fields, device, shop, line, location or account identifiers.
const names = new Set((
  'milk|leche|eggs|huevos|tortillas|bread|pan|cheese|queso|apples|manzanas|bananas|plátanos|spinach|espinaca|espinacas|potatoes|papas|' +
  'rice|arroz|dry rice|arroz crudo|cooked rice|arroz cocido|beans|frijoles|dry beans|frijoles secos|cooked beans|frijoles cocidos|' +
  'chicken|pollo|tomatoes|tomates|jitomates|onions|cebollas|avocados|aguacates|carrots|zanahorias|corn|maíz|lettuce|lechuga|' +
  'butter|mantequilla|yogurt|yogur|oats|avena|flour|harina|pasta|water|agua|coffee|café|sugar|azúcar|salt|sal|oil|aceite'
).split('|'));
const item = z.strictObject({
  name: z.string().max(40).refine(value => names.has(value.toLowerCase())),
  amount: z.strictObject({
    n: z.int().min(1).max(99999), d: z.int().min(1).max(1000),
    unit: z.enum(['count','gram','kilogram','ounce','pound','milliliter','liter','fluidOunce','cup',
      'carton','bag','bottle','can','box','pack']),
  }).optional(),
});
const key = z.string().regex(/^[a-f0-9]{64}$/);
const answers = z.array(z.enum(['found','short','skipped'])).min(1).max(12);
const owner = z.strictObject({ owner: key });
const guest = z.strictObject({ guest: key });
const create = owner.extend({ reviewed: z.literal(true), items: z.array(item).min(1).max(12) });

export function errandConfiguration(env: NodeJS.ProcessEnv): string | undefined {
  if (env.GUEST_ERRANDS_ENABLED !== 'true') return;
  const origin = env.GUEST_ERRANDS_ORIGIN ?? env.WEB_ORIGIN;
  if (env.GUEST_ERRANDS_PRIVACY_APPROVAL !== 'approved-v1' ||
      !env.WEB_ORIGIN?.startsWith('https://') || new URL(env.WEB_ORIGIN).origin !== env.WEB_ORIGIN ||
      !origin?.startsWith('https://') || new URL(origin).origin !== origin ||
      !env.GUEST_ERRANDS_LIMIT_KEY || !key.safeParse(env.GUEST_ERRANDS_LIMIT_KEY).success) {
    throw new Error('Guest errands require privacy approval, a secure web origin and a dedicated rate limit key');
  }
  return env.GUEST_ERRANDS_LIMIT_KEY;
}

export async function guestErrand(pool: Database, secret: string, ip: string, action: string, input: unknown) {
  const bucket = createHmac('sha256', secret).update(ip).digest('hex');
  async function quota(name: string, limit: number, seconds: number) {
    const result = await pool.query('SELECT ritc.errand_quota($1,$2,$3) AS allowed', [name, limit, seconds]);
    if (result.rows[0]?.allowed !== true) throw new ServiceError(429, 'rate_limited', 'Try again later.');
  }
  await quota('request:' + bucket, 30, 60);
  async function exchange(token: string, payload: unknown = null, guestKey?: string) {
    const result = await pool.query('SELECT ritc.errand_exchange($1,$2,$3,$4) AS result',
      [action, tokenHash(token), guestKey ? tokenHash(guestKey) : null, payload === null ? null : JSON.stringify(payload)]);
    const value = result.rows[0]?.result;
    if (!value) throw new ServiceError(410, 'errand_ended', 'This errand is unavailable.');
    return value;
  }
  switch (action) {
    case 'create': {
      const request = create.parse(input);
      await quota('create:' + bucket, 4, 3600);
      await quota('global', 200, 3600);
      const guestKey = randomBytes(32).toString('hex');
      return { ...await exchange(request.owner, request.items, guestKey), guest: guestKey };
    }
    case 'open': return exchange(guest.parse(input).guest);
    case 'reply': {
      const request = guest.extend({ answers }).parse(input);
      return exchange(request.guest, request.answers);
    }
    case 'accept': {
      const request = owner.extend({ answers }).parse(input);
      return exchange(request.owner, request.answers);
    }
    case 'review': case 'revoke': return exchange(owner.parse(input).owner);
    default: throw unavailable();
  }
}
