import { randomUUID, createHash } from 'node:crypto';
import { z } from 'zod';
import { digest, type Database, type Transaction } from '../database.js';
import { ServiceError, accessEnded, invalid, refresh, unavailable } from '../errors.js';
import type { AppleBillingGateway, NotificationDestinations, ReviewBilling, VerifiedAppleTransaction } from './apple.js';
import {
  billingUnavailable, bindingConflict, effectiveStatus, hasPaidSeat, supersedes, validityEnd,
  type EntitlementSnapshot, type VerifiedSubscription,
} from './domain.js';

export interface BillingContext {
  db: Transaction; householdId: string;
  member: { member_id: string; kind: string }; now: Date; ownRequestsOnly?: boolean; viewGrantId?: string;
}
type FirstCheckout = { purchaser_id: string; request_id: string | null; purchase_token: string; sheet_admitted: boolean };
const checkoutPending = () => new ServiceError(409, 'household_checkout_pending', 'Refresh household access or contact membership support.');
const otherPurchaser = () => new ServiceError(409, 'purchase_context_not_purchaser', 'Refresh your own access. Use the current app version for purchase and Apple restore.');
type StateRow = { purchaser_id: string; revision: number; subscription: VerifiedSubscription; verified_at: Date };
export const billingVerifySchema = z.object({ householdId: z.string().uuid(), signedTransactionInfo: z.string().min(16).max(128_000) }).strict();
export const billingSeatsSchema = z.object({ revision: z.number().int().positive(), userIDs: z.array(z.string().uuid()).max(2) }).strict()
  .refine(value => new Set(value.userIDs.map(id => id.toLowerCase())).size === value.userIDs.length, 'Seat holders must be distinct');
export const billingNotificationSchema = z.object({ signedPayload: z.string().min(16).max(128_000) }).strict();

/** Methods except notification run inside HouseholdRepository.authorized's locked transaction.
 * The HTTP adapter must await that transaction's COMMIT before emitting durable:true.
 * This module never changes any shopper authority or household planning/data grant.
 */
export class BillingService {
  constructor(private readonly apple: AppleBillingGateway | null, private readonly review?: ReviewBilling, private readonly notifications?: NotificationDestinations,
    private readonly trialHousehold?: string) {}
  usesReviewSandbox(householdId:string):boolean { return this.review?.householdIDs.has(householdId.toLowerCase())===true; }
  private gateway(householdId: string): AppleBillingGateway {
    if (this.review?.householdIDs.has(householdId.toLowerCase())) return this.review.sandbox;
    if (!this.apple) throw billingUnavailable();
    return this.apple;
  }
  private adult(ctx: BillingContext): void { if (ctx.member.kind !== 'adult' || ctx.viewGrantId || ctx.ownRequestsOnly) throw accessEnded(); }
  private async row(ctx: BillingContext): Promise<StateRow | undefined> {
    return (await ctx.db.query<StateRow>('SELECT purchaser_id,revision,subscription,verified_at FROM ritc.billing_state WHERE household_id=$1 FOR UPDATE', [ctx.householdId])).rows[0];
  }
  private async firstCheckout(ctx: BillingContext): Promise<FirstCheckout | undefined> {
    return (await ctx.db.query<FirstCheckout>(
      'SELECT purchaser_id,request_id,purchase_token,sheet_admitted FROM ritc.billing_first_checkout WHERE household_id=$1', [ctx.householdId])).rows[0];
  }
  private trialEnabled(ctx: BillingContext): boolean {
    return ctx.householdId === this.trialHousehold && this.usesReviewSandbox(ctx.householdId);
  }
  /** Legacy builds used an indistinguishable call on browse and immediately before payment. */
  async legacyContext(ctx: BillingContext) {
    this.adult(ctx); this.gateway(ctx.householdId);
    const current = await this.row(ctx);
    if ((!current && this.trialEnabled(ctx)) || (await this.firstCheckout(ctx))?.request_id) throw otherPurchaser();
    return this.prepare(ctx);
  }
  async prepare(ctx: BillingContext): Promise<{ appAccountToken: string; checkoutAccountToken?: string }> {
    this.adult(ctx); this.gateway(ctx.householdId);
    const current = await this.row(ctx);
    if (current && current.purchaser_id !== ctx.member.member_id) throw otherPurchaser();
    await ctx.db.query(`INSERT INTO ritc.billing_account(household_id,purchaser_id,app_account_token) VALUES($1,$2,$3)
      ON CONFLICT(household_id,purchaser_id) DO NOTHING`, [ctx.householdId, ctx.member.member_id, randomUUID()]);
    const result = await ctx.db.query('SELECT app_account_token FROM ritc.billing_account WHERE household_id=$1 AND purchaser_id=$2', [ctx.householdId, ctx.member.member_id]);
    const claim = await this.firstCheckout(ctx);
    return { appAccountToken: result.rows[0].app_account_token as string,
      ...(claim?.purchaser_id === ctx.member.member_id ? {checkoutAccountToken: claim.purchase_token} : {}) };
  }
  async claim(ctx: BillingContext, requestID: string) {
    const identity = await this.prepare(ctx);
    const sandboxOnly = this.usesReviewSandbox(ctx.householdId);
    if ((await this.firstCheckout(ctx))?.request_id) throw checkoutPending();
    if (!this.trialEnabled(ctx)) {
      // Public clients retain the existing storefront policy while the trial is evaluated.
      return { requestID, appAccountToken: identity.appAccountToken, purchaseToken: identity.checkoutAccountToken ?? identity.appAccountToken, requiresPermit: false, sandboxOnly };
    }
    const existing = await this.row(ctx);
    if (existing) {
      // A different device may have activated or renewed since the offer was read.
      const snapshot = await this.snapshot(ctx);
      if (snapshot.status !== 'expired' && snapshot.status !== 'revoked') throw refresh();
      return { requestID, appAccountToken: identity.appAccountToken, purchaseToken: identity.checkoutAccountToken ?? identity.appAccountToken, requiresPermit: false, sandboxOnly };
    }
    const purchaseToken = randomUUID();
    const result = await ctx.db.query(`INSERT INTO ritc.billing_first_checkout(household_id,purchaser_id,request_id,purchase_token)
      VALUES ($1,$2,$3,$4) ON CONFLICT (household_id) DO NOTHING`, [ctx.householdId,ctx.member.member_id,requestID,purchaseToken]);
    if (!result.rowCount) throw checkoutPending();
    return { requestID, appAccountToken: identity.appAccountToken, purchaseToken, requiresPermit: true, sandboxOnly };
  }
  async admitSheet(ctx: BillingContext, requestID: string) {
    this.adult(ctx); this.gateway(ctx.householdId);
    if (!this.trialEnabled(ctx) || await this.row(ctx)) throw checkoutPending();
    const result = await ctx.db.query(`UPDATE ritc.billing_first_checkout SET sheet_admitted=true
      WHERE household_id=$1 AND purchaser_id=$2 AND request_id=$3 AND NOT sheet_admitted`, [ctx.householdId,ctx.member.member_id,requestID]);
    if (!result.rowCount) throw checkoutPending();
    return { requestID };
  }
  async cancelClaim(ctx: BillingContext, requestID: string, unopenedOnly = false) {
    this.adult(ctx);
    // Idempotent, including a delayed duplicate cancellation after a new claim.
    await ctx.db.query(`DELETE FROM ritc.billing_first_checkout
      WHERE household_id=$1 AND purchaser_id=$2 AND request_id IS NOT NULL
      AND ((NOT $4 AND request_id=$3) OR ($4 AND NOT sheet_admitted AND purchase_token=$3))`, [ctx.householdId,ctx.member.member_id,requestID,unopenedOnly]);
    return { received: true };
  }
  private async assertToken(ctx: BillingContext, transaction: VerifiedAppleTransaction): Promise<string> {
    const account = await ctx.db.query('SELECT app_account_token FROM ritc.billing_account WHERE household_id=$1 AND purchaser_id=$2', [ctx.householdId, ctx.member.member_id]);
    const canonical = account.rows[0]?.app_account_token as string | undefined;
    if (!canonical) throw bindingConflict();
    if (canonical !== transaction.appAccountToken) {
      const claim = await this.firstCheckout(ctx);
      if (claim?.purchaser_id !== ctx.member.member_id || claim.purchase_token !== transaction.appAccountToken || (claim.request_id && !claim.sheet_admitted)) throw bindingConflict();
    }
    return canonical;
  }
  private async bind(ctx: BillingContext, state: VerifiedSubscription, canonical: string): Promise<void> {
    // Called only with a cryptographically verified current Apple transaction.
    // Erasure must not turn a previously bound original purchase into new household authority.
    await ctx.db.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))',['apple-retired:'+state.environment+'\n'+state.originalTransactionID]);
    if((await ctx.db.query('SELECT ritc.purchase_retired($1,$2) AS retired',[state.environment,state.originalTransactionID])).rows[0]?.retired)throw bindingConflict();
    // Global unique key arbitrates cross-household races even though RLS hides foreign rows.
    await ctx.db.query(`INSERT INTO ritc.billing_binding(environment,original_transaction_id,household_id,purchaser_id,app_account_token)
      VALUES($1,$2,$3,$4,$5) ON CONFLICT(environment,original_transaction_id) DO NOTHING`,
    [state.environment,state.originalTransactionID,ctx.householdId,ctx.member.member_id,canonical]);
    const binding = await ctx.db.query(`SELECT purchaser_id,app_account_token FROM ritc.billing_binding
      WHERE environment=$1 AND original_transaction_id=$2 AND household_id=$3`, [state.environment,state.originalTransactionID,ctx.householdId]);
    if (binding.rows[0]?.purchaser_id !== ctx.member.member_id || binding.rows[0]?.app_account_token !== canonical) throw bindingConflict();
  }
  private async apply(ctx: BillingContext, next: VerifiedSubscription): Promise<StateRow> {
    const {noticeFacts: _privateDispatchFacts, autoRenewOff: _autoRenewOff, ...entitlement} = next;
    next = { ...entitlement, status: effectiveStatus(next, ctx.now.getTime()) };
    const canonical = await this.assertToken(ctx, next);
    const existing = await this.row(ctx);
    if (existing && (existing.purchaser_id !== ctx.member.member_id || existing.subscription.environment !== next.environment)) throw bindingConflict();
    const claim = await this.firstCheckout(ctx);
    if (claim?.request_id && claim.purchaser_id !== ctx.member.member_id) throw bindingConflict();
    await this.bind(ctx, next, canonical);
    if (claim?.request_id && claim.purchase_token === next.appAccountToken) {
      await ctx.db.query('UPDATE ritc.billing_first_checkout SET request_id=NULL WHERE household_id=$1 AND request_id=$2', [ctx.householdId,claim.request_id]);
    }
    const same = existing && digest(existing.subscription) === digest(next);
    if (!existing) {
      await ctx.db.query('INSERT INTO ritc.billing_state(household_id,purchaser_id,subscription,verified_at) VALUES($1,$2,$3,$4)', [ctx.householdId,ctx.member.member_id,next,ctx.now]);
      await ctx.db.query('INSERT INTO ritc.billing_seat(household_id,slot,member_id,display_name) SELECT $1,1,member_id,alias FROM ritc.member WHERE household_id=$1 AND member_id=$2', [ctx.householdId,ctx.member.member_id]);
    } else if (existing.subscription.mxAnnual===undefined && next.mxAnnual!==undefined
      && digest({...existing.subscription,mxAnnual:next.mxAnnual})===digest(next)) {
      await ctx.db.query('UPDATE ritc.billing_state SET subscription=$2,verified_at=$3 WHERE household_id=$1',[ctx.householdId,next,ctx.now]);
    } else if (supersedes(next, existing.subscription)) {
      await ctx.db.query('UPDATE ritc.billing_state SET subscription=$2,verified_at=$3,revision=revision+1 WHERE household_id=$1', [ctx.householdId,next,ctx.now]);
    } else if (same) {
      await ctx.db.query('UPDATE ritc.billing_state SET verified_at=$2 WHERE household_id=$1', [ctx.householdId,ctx.now]);
    }
    const result = (await this.row(ctx))!;
    if(_privateDispatchFacts && next.mxAnnual && next.environment==='Production' && result.subscription.signedAt===next.signedAt) {
      await ctx.db.query('SELECT ritc.schedule_verified_renewal($1,$2,$3,$4,$5)',
        [ctx.householdId,ctx.member.member_id,next.originalTransactionID,next.signedAt,_privateDispatchFacts.date]);
    }
    const key = createHash('sha256').update(JSON.stringify(next)).digest('hex');
    await this.audit(ctx, 'verified', key, result.revision);
    return result;
  }
  private async audit(ctx: BillingContext, kind: 'verified' | 'notification' | 'seats_changed', key: string, revision: number): Promise<void> {
    await ctx.db.query(`INSERT INTO ritc.billing_event(household_id,event_id,kind,event_key,actor_id,revision,occurred_at)
      VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT(household_id,kind,event_key) DO NOTHING`, [ctx.householdId,randomUUID(),kind,key,ctx.member.member_id,revision,ctx.now]);
  }
  private async project(ctx: BillingContext, state?: StateRow): Promise<EntitlementSnapshot> {
    const claim = await this.firstCheckout(ctx);
    const checkout = claim?.request_id ? { checkoutPending: true as const, ...(claim.purchaser_id === ctx.member.member_id && !claim.sheet_admitted
      ? { unopenedCheckoutToken: claim.purchase_token } : {}) } : {};
    if (!state) return { ...checkout, householdID: ctx.householdId, purchaserID: ctx.member.member_id, revision: 0, status: 'free',
      expiresAt: null, graceExpiresAt: null, verifiedAt: ctx.now.toISOString(), validUntil: ctx.now.toISOString(), seats: [] };
    const removed = await ctx.db.query(`DELETE FROM ritc.billing_seat s USING ritc.member m
      WHERE s.household_id=$1 AND m.household_id=s.household_id AND m.member_id=s.member_id AND (m.state<>'active' OR m.kind<>'adult') RETURNING s.slot`, [ctx.householdId]);
    if (removed.rowCount) {
      await ctx.db.query('UPDATE ritc.billing_state SET revision=revision+1 WHERE household_id=$1',[ctx.householdId]);
      state = (await this.row(ctx))!;
      await this.audit(ctx,'seats_changed',String(state.revision),state.revision);
    }
    const result = await ctx.db.query(`SELECT s.member_id,s.display_name FROM ritc.billing_seat s JOIN ritc.member m USING(household_id,member_id)
      WHERE s.household_id=$1 AND m.kind='adult' AND m.state='active' ORDER BY s.slot`, [ctx.householdId]);
    return { ...checkout, householdID: ctx.householdId, purchaserID: state.purchaser_id, revision: state.revision,
      status: effectiveStatus(state.subscription, ctx.now.getTime()), expiresAt: new Date(state.subscription.expiresAt).toISOString(),
      graceExpiresAt: state.subscription.graceExpiresAt === null ? null : new Date(state.subscription.graceExpiresAt).toISOString(),
      verifiedAt: state.verified_at.toISOString(), validUntil: new Date(validityEnd(state.subscription,state.verified_at.getTime(),ctx.now.getTime())).toISOString(),
      seats: result.rows.map(row => ({ userID: row.member_id as string, displayName: row.display_name as string, isAdult: true })) };
  }
  async verify(ctx: BillingContext, signedTransactionInfo: string): Promise<{ acceptedTransactionID: string; durable: true; snapshot: EntitlementSnapshot }> {
    this.adult(ctx);
    const gateway = this.gateway(ctx.householdId);
    const submitted = await gateway.verifyTransaction(signedTransactionInfo);
    await this.assertToken(ctx, submitted);
    // Even a valid old receipt must not resurrect a subscription already refunded by Apple.
    const current = await gateway.current(submitted.originalTransactionID);
    if (current.originalTransactionID !== submitted.originalTransactionID || current.appAccountToken !== submitted.appAccountToken) throw bindingConflict();
    const state = await this.apply(ctx, current);
    await ctx.db.query(`INSERT INTO ritc.billing_delivery(environment,transaction_id,household_id,purchaser_id,original_transaction_id,accepted_at)
      VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(environment,transaction_id) DO NOTHING`,
    [current.environment,submitted.transactionID,ctx.householdId,ctx.member.member_id,submitted.originalTransactionID,ctx.now]);
    const receipt = await ctx.db.query('SELECT purchaser_id FROM ritc.billing_delivery WHERE environment=$1 AND transaction_id=$2 AND household_id=$3', [current.environment,submitted.transactionID,ctx.householdId]);
    if (receipt.rows[0]?.purchaser_id !== ctx.member.member_id) throw bindingConflict();
    return { acceptedTransactionID: submitted.transactionID, durable: true, snapshot: await this.project(ctx,state) };
  }
  /** Read refresh doubles as a missing-notification reconciliation path. */
  async snapshot(ctx: BillingContext): Promise<EntitlementSnapshot> {
    this.adult(ctx);
    let state = await this.row(ctx);
    if (state && state.purchaser_id !== ctx.member.member_id) {
      const ownSeat = await ctx.db.query(`SELECT 1 FROM ritc.billing_seat s
        JOIN ritc.member m USING(household_id,member_id)
        WHERE s.household_id=$1 AND s.member_id=$2 AND m.kind='adult' AND m.state='active'`,
        [ctx.householdId,ctx.member.member_id]);
      // A contributor without a seat receives the same own Free projection whether
      // another adult has a subscription or not; never reveal the paid roster.
      if (!ownSeat.rowCount) return this.project(ctx);
    }
    if (state) {
      const current = await this.gateway(ctx.householdId).current(state.subscription.originalTransactionID);
      const purchaserContext = { ...ctx, member: { member_id: state.purchaser_id, kind: 'adult' } };
      state = await this.apply(purchaserContext,current);
    }
    return this.project(ctx,state);
  }
  async replaceSeats(ctx: BillingContext, input: unknown): Promise<EntitlementSnapshot> {
    this.adult(ctx);
    const parsed = billingSeatsSchema.safeParse(input); if (!parsed.success) throw invalid();
    const before = await this.row(ctx);
    if (!before || before.purchaser_id !== ctx.member.member_id) throw accessEnded();
    if (before.revision !== parsed.data.revision) throw refresh();
    // Reconcile before seat assignment; expired/revoked/retry/unknown cannot add paid access.
    const next = await this.gateway(ctx.householdId).current(before.subscription.originalTransactionID);
    const state = await this.apply(ctx,next);
    const snapshot = await this.project(ctx,state);
    if (!['active','grace'].includes(snapshot.status) || Date.parse(snapshot.validUntil) <= ctx.now.getTime()) throw new ServiceError(403,'membership_inactive','Keep using Free or restore the membership.');
    for (const id of parsed.data.userIDs) {
      const member = await ctx.db.query("SELECT member_id FROM ritc.member WHERE household_id=$1 AND member_id=$2 AND kind='adult' AND state='active'", [ctx.householdId,id]);
      if (!member.rowCount) throw invalid();
    }
    await ctx.db.query('DELETE FROM ritc.billing_seat WHERE household_id=$1', [ctx.householdId]);
    for (const [slot,id] of parsed.data.userIDs.entries()) await ctx.db.query('INSERT INTO ritc.billing_seat(household_id,slot,member_id,display_name) SELECT $1,$2,member_id,alias FROM ritc.member WHERE household_id=$1 AND member_id=$3', [ctx.householdId,slot+1,id]);
    await ctx.db.query('UPDATE ritc.billing_state SET revision=revision+1 WHERE household_id=$1', [ctx.householdId]);
    const result = (await this.row(ctx))!;
    await this.audit(ctx,'seats_changed',String(result.revision),result.revision);
    return this.project(ctx,result);
  }
  async seatCandidates(ctx: BillingContext): Promise<{ adults: EntitlementSnapshot['seats'] }> {
    this.adult(ctx);
    const state = await this.row(ctx);
    if (!state || state.purchaser_id !== ctx.member.member_id) throw accessEnded();
    const result = await ctx.db.query("SELECT member_id,alias FROM ritc.member WHERE household_id=$1 AND kind='adult' AND state='active' ORDER BY alias,member_id",[ctx.householdId]);
    return { adults: result.rows.map(row => ({ userID: row.member_id as string, displayName: row.alias as string, isAdult: true })) };
  }
  /** Call in addition to the operation's independent data-grant / shopper checks. */
  async requirePaidSeat(ctx: BillingContext): Promise<void> {
    const snapshot = await this.snapshot(ctx);
    if (!hasPaidSeat(snapshot,ctx.member.member_id,ctx.now)) throw new ServiceError(403,'membership_inactive','Use the Free manual path or manage named adult seats.');
  }
  async notification(pool: Database, signedPayload: string, destination: 'primary' | 'reviewSandbox' = 'primary', reviewHousehold?: string): Promise<{ accepted: true }> {
    const gateway = destination === 'reviewSandbox' ? this.review?.sandbox : this.apple;
    const verifier = (destination === 'reviewSandbox' ? this.notifications?.sandbox : this.notifications?.primary) ?? gateway;
    if (!verifier) throw billingUnavailable();
    const notification = await verifier.verifyNotification(signedPayload);
    if (notification.kind === 'TEST') return { accepted: true };
    if (notification.kind === 'RESCIND_CONSENT') {
      if (reviewHousehold) throw unavailable();
      await pool.query(`INSERT INTO ritc.apple_consent_notification(environment, notification_id, signed_at)
        VALUES ($1,$2,$3) ON CONFLICT DO NOTHING`, [notification.environment, notification.notificationID, new Date(notification.signedAt)]);
      return { accepted: true };
    }
    if (!gateway) throw billingUnavailable();
    const transaction = notification.transaction;
    const db = await pool.connect();
    try {
      await db.query('BEGIN');
      await db.query("SELECT set_config('app.billing_token',$1,true)", [transaction.appAccountToken]);
      const account = (await db.query<{ household_id: string; purchaser_id: string }>(
         `SELECT household_id,purchaser_id FROM ritc.billing_account WHERE app_account_token=$1
         UNION SELECT household_id,purchaser_id FROM ritc.billing_first_checkout WHERE purchase_token=$1`, [transaction.appAccountToken])).rows[0];
      // Do not acknowledge delivery before the purchaser has established their binding context.
      if (!account) throw new ServiceError(503,'billing_context_pending','Retry notification delivery.');
      // The verified token identifies the household. Only that household's configured
      // Apple environment may reconcile a purchase, even before its first delivery.
      if (reviewHousehold && account.household_id !== reviewHousehold) throw unavailable();
      if (this.gateway(account.household_id) !== gateway) throw bindingConflict();
      const current = await gateway.current(transaction.originalTransactionID);
      if (current.originalTransactionID !== transaction.originalTransactionID || current.appAccountToken !== transaction.appAccountToken) throw bindingConflict();
      await db.query("SELECT set_config('app.household_id',$1,true)", [account.household_id]);
      await db.query('SELECT household_id FROM ritc.household WHERE household_id=$1 FOR UPDATE', [account.household_id]);
      const member = (await db.query('SELECT member_id,kind,state FROM ritc.member WHERE household_id=$1 AND member_id=$2', [account.household_id,account.purchaser_id])).rows[0];
      if (!member || member.kind !== 'adult') throw accessEnded();
      const ctx: BillingContext = { db, householdId: account.household_id, member: { member_id: account.purchaser_id, kind: 'adult' }, now: new Date() };
      const existing = await this.row(ctx);
      // Revoked household membership cannot receive newly minted seats; existing billing state still reconciles refunds/expiry.
      if (!existing && member.state !== 'active') throw accessEnded();
      const state = await this.apply(ctx,current);
      await this.audit(ctx,'notification',notification.notificationID,state.revision);
      await db.query('COMMIT');
      return { accepted: true };
    } catch (error) { await db.query('ROLLBACK'); throw error; }
    finally { db.release(); }
  }
}
