import {z} from 'zod';
import {ServiceError, unavailable} from './errors.js';
import {ReceiptAssistance} from './receipt-assistance.js';
import type {Context} from './repository.js';

// Public catalog v1. Keep codes and ingredient sets identical to the local matcher.
// Do not derive this table from household recipes or filter it by personal preferences.
const recipesV1 = {
  d01: ['cooked_rice', 'cooked_beans', 'corn'],
  d02: ['dry_pasta', 'tomato_sauce', 'peas'],
  d03: ['tortillas', 'cooked_beans', 'cabbage'],
  d04: ['ground_beef', 'peas', 'corn'],
  d05: ['ground_beef', 'corn', 'tortillas'],
  d06: ['ground_beef', 'cooked_rice', 'peas'],
  d07: ['cooked_beans', 'corn', 'tortillas'],
  d08: ['eggs', 'cooked_rice', 'peas'],
  d09: ['dry_pasta', 'ground_beef', 'tomato_sauce'],
  d10: ['eggs', 'tortillas', 'cheese'],
  d11: ['cooked_rice', 'cooked_beans', 'salsa'],
  d12: ['bread', 'cheese', 'tomato'],
  d13: ['tuna', 'dry_pasta', 'peas'],
  d14: ['eggs', 'potatoes', 'cheese'],
  d15: ['cooked_beans', 'tomato_sauce', 'corn']
} as const;
const recipesV2 = {
  ...recipesV1,
  d16: ['eggs', 'tortillas', 'spinach'],
  d17: ['tuna', 'spinach', 'tortillas'],
  d18: ['tomato', 'cooked_beans', 'salsa'],
  d19: ['tuna', 'tomato', 'cabbage'],
  d20: ['cooked_beans', 'ready_peas', 'cheese'],
  d21: ['spinach', 'potatoes', 'tortillas'],
  d22: ['eggs', 'tomato', 'salsa'],
  d23: ['cheese', 'corn', 'potatoes'],
  d24: ['cooked_rice', 'tuna', 'spinach'],
  d25: ['cheese', 'tortillas'],
  d26: ['tomato', 'eggs'],
  d27: ['cooked_beans', 'salsa'],
  d28: ['tuna', 'bread'],
  d29: ['cooked_beans', 'peas', 'cheese']
} as const;

const distinct = (values: readonly string[]) => new Set(values).size === values.length;

// Each protocol version owns both allowlists. Older clients cannot submit
// ingredients or receive dishes introduced by newer catalog revisions.
function catalog<V extends 1 | 2>(version: V, recipes: Readonly<Record<string, readonly string[]>>) {
  const codes = Object.keys(recipes);
  const ingredients = [...new Set(Object.values(recipes).flat())];
  const request = z.strictObject({
    version: z.literal(version), requestID: z.uuidv4().toLowerCase(), issuedAt: z.int().positive(),
    consent: z.literal(true), locale: z.enum(['en', 'es']),
    ingredients: z.array(z.enum(ingredients)).min(2).max(8).refine(distinct)
  });
  const response = z.strictObject({dishes: z.array(z.enum(codes)).max(3).refine(distinct)});
  const schema = {type: 'object', additionalProperties: false, required: ['dishes'],
    properties: {dishes: {type: 'array', maxItems: 3, items: {type: 'string', enum: codes}}}};
  const instructions = 'Rank up to three distinct dish codes from catalog v' + version + ' by fit to the selected ingredients. ' +
    'Each dish must match at least two distinct selected ingredients. Prefer more matches. ' +
    'Return an empty array if none fit. Do not add any advice or text.';
  return {recipes, request, response, schema, instructions};
}
const catalogs = {1:catalog(1, recipesV1), 2:catalog(2, recipesV2)};
const request = z.discriminatedUnion('version', [catalogs[1].request, catalogs[2].request]);
const failure = () => new ServiceError(503, 'language_suggestion_unavailable', 'Continue with local dinner ideas.');

export function configuredPantryIdeas(env: NodeJS.ProcessEnv, transport: typeof fetch = fetch) {
  if (env.PANTRY_IDEAS_ENABLED !== 'true') return;
  const key = env.OPENAI_API_KEY;
  if (!key || !/^[!-~]+$/.test(key)) return;
  const dailyAccountRequests = Number(env.PANTRY_IDEAS_ACCOUNT_DAILY_REQUESTS);
  const dailyMicros = Number(env.PANTRY_IDEAS_DAILY_USD_MICROS);
  const maxRequestMicros = Number(env.PANTRY_IDEAS_MAX_REQUEST_USD_MICROS);
  // Reserve the full operator cap. Floor covers 4,096 input and 256 output tokens at
  // $0.75/$4.50 per million. Revalidate pricing and the bounded template before rollout.
  if (![dailyAccountRequests, dailyMicros, maxRequestMicros].every(n => Number.isSafeInteger(n) && n > 0 && n <= 2_147_483_647)
      || maxRequestMicros < 5_000 || maxRequestMicros > dailyMicros) return;
  return new ReceiptAssistance({dailyAccountRequests, dailyMicros, maxRequestMicros, maxLanguageMicros: maxRequestMicros},
    'gpt-5.4-mini', key, transport);
}

// This purpose has no generic sourceLines field. Parse the complete envelope before
// touching any quota, and construct the provider payload from public fields alone.
export const pantryIdeasRoute = {
  kind: 'pantry-ideas',
  parse(raw: unknown) {
    const {version, requestID, issuedAt, locale, ingredients} = request.parse(raw);
    const {recipes, response, schema, instructions} = catalogs[version];
    const selected = new Set(ingredients);
    const eligible = Object.entries(recipes)
      .filter(([, foods]) => foods.filter(food => selected.has(food)).length >= 2)
      .map(([code]) => code);
    let scope: string | undefined;
    return {
      requestID, issuedAt, needsProvider: eligible.length > 0,
      async checkScope(ctx: Context) {
        const age = ctx.now.getTime() - issuedAt;
        if (age < -15_000 || age > 300_000) throw failure();
        const current = JSON.stringify([ctx.householdId, ctx.member.member_id, ctx.deviceId, ctx.selectedShopId, ctx.member.organizer]);
        scope ??= current;
        if (scope !== current) throw unavailable();
      },
      async run(transport: ReceiptAssistance, signal: AbortSignal) {
        signal.throwIfAborted();
        if (!eligible.length) return {version, requestID, dishes: []};
        // Sorting strips any selection order or local pantry ordering.
        const content = JSON.stringify({locale, ingredients: ingredients.sort(), recipes});
        let raw: unknown;
        try {
          raw = await transport.structuredText(content, signal, instructions, 'pantry_ideas_v' + version, schema, 256);
        } catch { throw failure(); }
        const result = response.safeParse(raw);
        if (!result.success || result.data.dishes.some(code => !eligible.includes(code))) throw failure();
        return {version, requestID, dishes: result.data.dishes};
      }
    };
  }
};
