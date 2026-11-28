import {randomUUID,createHash} from 'node:crypto';
import {z} from 'zod';
import type {VerifiedIdentity} from '../auth.js';
import type {Context} from '../repository.js';
import type {VerifiedSubscription} from './domain.js';
import type {NoticeProvider,RenewalConfig} from './renewal-provider.js';
import {ServiceError} from '../errors.js';

export interface NoticeContactState {scope:'unavailable'|'prospective'|'bound';emailVerified:boolean;enabled:boolean;dispatchEnabled:boolean;sandboxOnly?:boolean}
const unavailable:NoticeContactState={scope:'unavailable',emailVerified:false,enabled:false,dispatchEnabled:false};
export const contactChange=z.object({enabled:z.boolean()}).strict();
export const noNoticeRoute=()=>new ServiceError(409,'renewal_notice_unavailable','Keep using Free or manage your existing subscription in Apple settings.');
export async function requireRenewalCheckout(state:NoticeContactState,provider:NoticeProvider|null,checkoutEnabled:boolean){
  if(state.scope==='unavailable'||!state.emailVerified||!state.enabled)throw noNoticeRoute();
  if(state.sandboxOnly)return;
  if(checkoutEnabled&&state.dispatchEnabled&&provider){
    // Worker capacity is checked in the contact projection. Recheck the current
    // sending credential immediately before a real MEX purchase context is issued.
    try{if(await provider.ready(AbortSignal.timeout(2500)))return;}catch{/* Keep the Free path. */}
  }
  throw noNoticeRoute();
}
export async function renewalContact(ctx:Context,identity:VerifiedIdentity,config:RenewalConfig,sandbox:boolean,change?:boolean):Promise<NoticeContactState> {
  const key=[ctx.householdId,ctx.member.member_id];
  const sandboxOnly=sandbox&&config.sandboxHomes.has(ctx.householdId.toLowerCase());
  if(ctx.member.kind!=='adult'||ctx.ownRequestsOnly||ctx.viewGrantId)return unavailable;
  // Withdrawal always remains available, including after configuration changes.
  if(change===false)await ctx.db.query('SELECT ritc.withdraw_renewal_contact($1,$2)',key);
  if((sandbox&&!sandboxOnly)||(config.mode==='off'&&!sandboxOnly))return unavailable;
  const row=(await ctx.db.query<{purchaser_id:string;subscription:VerifiedSubscription}>(
    'SELECT purchaser_id,subscription FROM ritc.billing_state WHERE household_id=$1',[ctx.householdId])).rows[0];
  if(row&&(row.purchaser_id!==ctx.member.member_id||row.subscription.environment!==(sandboxOnly?'Sandbox':'Production')))return unavailable;
  // An elapsed cached date alone does not confirm a lapse. Membership refresh obtains
  // the current Apple status before the native app presents a new annual offer.
  const subscription=row?.subscription;
  const ended=subscription?.status==='expired'||subscription?.status==='revoked';
  if(subscription&&!ended&&(!subscription.mxAnnual||subscription.status!=='active'||subscription.expiresAt<=ctx.now.getTime()))return unavailable;
  const afterTerm=ended?subscription.transactionID:null;
  const covered=ended?undefined:subscription;
  const {rows:[user]}=await ctx.db.query<{address:string|null}>(
    'SELECT ritc.guardian_confirmed_email($1,$2,$3,$4,$5,$6) AS address',[...key,ctx.deviceId,identity.issuer,identity.subject,identity.sessionId]);
  const email=user?.address?.trim();
  const entry=(await ctx.db.query<{id:string;address_digest:Buffer;original_id:string|null;after_term:string|null;observed_purchase_ms:string|null;observed_signed_ms:string|null;sandbox_only:boolean;address_failed:boolean;live:boolean}>(
    `SELECT id,address_digest,original_id,after_term,observed_purchase_ms,observed_signed_ms,sandbox_only,address_failed,original_id IS NOT NULL OR enrolled_at>now()-interval '30 days' AS live
      FROM ritc.renewal_contact WHERE household_id=$1 AND purchaser_id=$2 FOR UPDATE`,key)).rows[0];
  if(ended&&entry?.original_id===subscription.originalTransactionID&&
     (Number(entry.observed_purchase_ms)>subscription.purchasedAt||Number(entry.observed_signed_ms)>subscription.signedAt))return unavailable;
  const digest=(id:string)=>createHash('sha256').update(id+'\n'+email!.toLowerCase()).digest();
  const matchingTerm=covered
    ? (sandboxOnly?entry?.after_term!==covered.transactionID:entry?.original_id===covered.originalTransactionID)
    : entry?.original_id===null&&entry.after_term===afterTerm;
  let enabled=Boolean(email&&entry?.live&&!entry.address_failed&&entry.sandbox_only===sandboxOnly&&entry.address_digest.equals(digest(entry.id))&&matchingTerm);
  if(change===true&&!enabled){
    if(!email||(entry?.address_failed&&entry.address_digest.equals(digest(entry.id))))throw noNoticeRoute();
    await ctx.db.query('DELETE FROM ritc.renewal_contact WHERE household_id=$1 AND purchaser_id=$2',key);
    const id=randomUUID();
    await ctx.db.query(`INSERT INTO ritc.renewal_contact(household_id,purchaser_id,id,address_digest,original_id,sandbox_only,priority_at,next_check,after_term) VALUES($1,$2,$3,$4,$5,$6,coalesce($7::timestamptz,'9999-12-31'),coalesce(greatest(now(),$7::timestamptz-interval '7 days'),now()),$8)`,
      [...key,id,digest(id),sandboxOnly?null:covered?.originalTransactionID??null,sandboxOnly,covered&&!sandboxOnly?new Date(covered.expiresAt):null,afterTerm]);
    enabled=true;
  }
  let ready=false;
  if(config.provider&&!sandboxOnly&&(covered||config.checkoutEnabled)){
    try{ready=(await ctx.db.query('SELECT ritc.renewal_delivery_ready() AS ready')).rows[0]?.ready===true;}catch{ready=false;}
  }
  return {scope:covered?'bound':'prospective',emailVerified:Boolean(email),enabled,dispatchEnabled:ready,...(sandboxOnly?{sandboxOnly:true}:{})};
}
