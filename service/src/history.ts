import {randomUUID} from 'node:crypto';
import type {z} from 'zod';
import {HouseholdRepository,type Context} from './repository.js';
import {BillingService} from './billing/service.js';
import {digest} from './database.js';
import {checkout} from './checkout.js';
import {ServiceError,unavailable} from './errors.js';
import {appendFinancial,summarizeShop,subtotal,periodSummary,type ShopSummary} from './history-math.js';
import {observationWriteSchema,financialAppendSchema,financialReviewSchema,historyRetireSchema,periodWriteSchema,type FinancialEntry,type SourceVersion,type Period} from './history-contracts.js';
import type {GroceryCurrency} from '../../shared/contracts/service-v1.js';
import {requireMatchingCurrency,requireSupportedCurrency} from './grocery-currency.js';
// This is read authority only. A planning seat, household organizer role or meal
// permission cannot substitute for a current, explicit budget grant.
const budgetReadScope=(alias:string,member:string)=>`(${alias}.shopper_id=${member} OR EXISTS(SELECT 1 FROM ritc.shop_budget_grant g WHERE g.household_id=${alias}.household_id AND g.shop_id=${alias}.shop_id AND g.member_id=${member} AND g.enabled AND g.authority_epoch=${alias}.authority_epoch))`;
export class PriceBudgetHistory {
 constructor(private readonly repo:HouseholdRepository,private readonly billing?:BillingService){}
 private adult(ctx:Context){if(ctx.viewGrantId||ctx.member.kind!=='adult'||ctx.member.state!=='active')throw unavailable();}
 private async paid(ctx:Context){this.adult(ctx);if(!this.billing)throw new ServiceError(503,'billing_unavailable','Use current-shop Free records while membership verification is unavailable.');await this.billing.requirePaidSeat(ctx);}
 private async shop(ctx:Context,id:string,allowRetired=false,readOnly=false){this.adult(ctx);if(ctx.selectedShopId&&ctx.selectedShopId!==id)throw unavailable();const scope=readOnly?budgetReadScope('s','$3'):'s.shopper_id=$3';const s=(await ctx.db.query(`SELECT s.* FROM ritc.shop s WHERE s.household_id=$1 AND s.shop_id=$2 AND ${scope}`,[ctx.householdId,id,ctx.member.member_id])).rows[0];if(!s||(!allowRetired&&s.history_retired_at))throw unavailable();requireSupportedCurrency(ctx,s.currency);return s;}
 private async version(ctx:Context,s:Record<string,any>):Promise<SourceVersion>{const row=(await ctx.db.query('SELECT revision FROM ritc.financial_head WHERE household_id=$1 AND shop_id=$2',[ctx.householdId,s.shop_id])).rows[0];return{shopRevision:s.revision,authorityEpoch:s.authority_epoch,financialRevision:row?.revision??0};}
 private checkVersion(actual:SourceVersion,wanted:SourceVersion){if(digest(actual)!==digest(wanted))throw new ServiceError(409,'stale_source','Read the current quote, authority and financial evidence before reviewing this action.');}
 private async prior(ctx:Context,kind:string,target:string,input:{clientKey:string}){const fingerprint=digest({kind,target,...input}),old=(await ctx.db.query('SELECT payload_digest,response FROM ritc.history_mutation WHERE household_id=$1 AND actor_id=$2 AND client_key=$3',[ctx.householdId,ctx.member.member_id,input.clientKey])).rows[0];if(old&&old.payload_digest!==fingerprint)throw new ServiceError(409,'key_reused','Retry the original action or review a new action with a fresh key.');return{fingerprint,response:old?.response};}
 private async receipt(ctx:Context,kind:string,target:string,key:string,fingerprint:string,response:unknown){await ctx.db.query('INSERT INTO ritc.history_mutation(household_id,actor_id,client_key,kind,target_id,payload_digest,response) VALUES($1,$2,$3,$4,$5,$6,$7)',[ctx.householdId,ctx.member.member_id,key,kind,target,fingerprint,response]);return response;}
 private async bump(ctx:Context,shopId:string){return(await ctx.db.query('INSERT INTO ritc.financial_head(household_id,shop_id,revision) VALUES($1,$2,1) ON CONFLICT(household_id,shop_id) DO UPDATE SET revision=ritc.financial_head.revision+1 RETURNING revision',[ctx.householdId,shopId])).rows[0].revision as number;}
 private time(value:string,ctx:Context){if(Date.parse(value)>ctx.now.getTime()+300000)throw new ServiceError(422,'future_evidence','Record an observed time, not a future observation.');}
 private entry(row:Record<string,any>):FinancialEntry{return{id:row.entry_id,evidenceKey:row.evidence_key,kind:row.kind,amountMinor:Number(row.amount_minor),currency:row.currency,occurredAt:row.occurred_at.toISOString(),creditId:row.credit_id,chargeEvidenceKey:row.charge_evidence_key,holdEvidenceKey:row.hold_evidence_key,sourceText:row.source_text??'Stored evidence'};}
 private async entries(ctx:Context,shopId:string){const rows=(await ctx.db.query('SELECT entry_id,evidence_key,kind,amount_minor,currency,occurred_at,credit_id,charge_evidence_key,hold_evidence_key FROM ritc.financial_entry WHERE household_id=$1 AND shop_id=$2 ORDER BY created_at,entry_id LIMIT 2001',[ctx.householdId,shopId])).rows;if(rows.length>2000)throw new ServiceError(409,'evidence_limit','This source needs bounded archival before more evidence can be recorded.');return rows.map(r=>this.entry(r));}
 async readableShops(ctx:Context,cursor:string|null){
  this.adult(ctx);
  const scope=budgetReadScope('s','$2'),values=[ctx.householdId,ctx.member.member_id,ctx.selectedShopId??null,ctx.supportsMXN===true];
  if(cursor){const permitted=await ctx.db.query(`SELECT 1 FROM ritc.shop s WHERE s.household_id=$1 AND ${scope} AND s.history_retired_at IS NULL AND ($3::uuid IS NULL OR s.shop_id=$3) AND ($4::boolean OR s.currency='USD') AND s.shop_id=$5`,[...values,cursor]);if(!permitted.rowCount)throw unavailable();}
  const rows=(await ctx.db.query(`SELECT s.shop_id FROM ritc.shop s WHERE s.household_id=$1 AND ${scope} AND s.history_retired_at IS NULL AND ($3::uuid IS NULL OR s.shop_id=$3) AND ($4::boolean OR s.currency='USD') AND ($5::uuid IS NULL OR s.shop_id>$5) ORDER BY s.shop_id LIMIT 51`,[...values,cursor])).rows;
  return{shopIds:rows.slice(0,50).map(row=>row.shop_id as string),nextCursor:rows.length>50?rows[49].shop_id as string:null};
 }
 async financialRecord(ctx:Context,shopId:string,cursor:string|null){const s=await this.shop(ctx,shopId,false,true),sourceVersion=await this.version(ctx,s);let after:string|undefined;if(cursor){after=(await ctx.db.query('SELECT created_at::text AS created_at FROM ritc.financial_entry WHERE household_id=$1 AND shop_id=$2 AND entry_id=$3',[ctx.householdId,shopId,cursor])).rows[0]?.created_at;if(!after)throw unavailable();}
 const rows=(await ctx.db.query('SELECT * FROM ritc.financial_entry WHERE household_id=$1 AND shop_id=$2 AND ($3::timestamptz IS NULL OR (created_at,entry_id)>($3,$4::uuid)) ORDER BY created_at,entry_id LIMIT 51',[ctx.householdId,shopId,after??null,cursor])).rows;
 return{shopId,...(ctx.supportsMXN?{currency:s.currency}:{}),sourceVersion,evidenceSource:'shopper_reported' as const,entries:rows.slice(0,50).map(r=>this.entry(r)),nextCursor:rows.length>50?rows[49].entry_id:null};}
 async append(ctx:Context,shopId:string,input:z.infer<typeof financialAppendSchema>){const s=await this.shop(ctx,shopId),prior=await this.prior(ctx,'financial.append',shopId,input);if(prior.response)return prior.response;requireMatchingCurrency(input.entry.currency,s.currency);this.checkVersion(await this.version(ctx,s),input.sourceVersion);this.time(input.entry.occurredAt,ctx);const entries=await this.entries(ctx,shopId);if(entries.length>=2000)throw new ServiceError(409,'evidence_limit','Review archived source evidence before adding more.');appendFinancial(entries,input.entry);
 const e=input.entry;await ctx.db.query('INSERT INTO ritc.financial_entry(household_id,shop_id,entry_id,evidence_key,actor_id,kind,amount_minor,occurred_at,credit_id,charge_evidence_key,hold_evidence_key,source_text,currency) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)',[ctx.householdId,shopId,e.id,e.evidenceKey,ctx.member.member_id,e.kind,e.amountMinor,e.occurredAt,e.creditId,e.chargeEvidenceKey,e.holdEvidenceKey,e.sourceText,e.currency]);const financialRevision=await this.bump(ctx,shopId);
 return this.receipt(ctx,'financial.append',shopId,input.clientKey,prior.fingerprint,{entryId:e.id,shopId,sourceVersion:{shopRevision:s.revision,authorityEpoch:s.authority_epoch,financialRevision},recorded:true,evidenceSource:'shopper_reported'});
 }
 async review(ctx:Context,shopId:string,input:z.infer<typeof financialReviewSchema>){const s=await this.shop(ctx,shopId);if(input.allEvidenceEntered)await this.paid(ctx);const prior=await this.prior(ctx,'financial.review',shopId,input);if(prior.response)return prior.response;this.checkVersion(await this.version(ctx,s),input.sourceVersion);
 const reviewId=randomUUID();if(input.closeShop&&s.phase!=='closed'){await ctx.db.query("UPDATE ritc.shop SET phase='closed',revision=revision+1 WHERE household_id=$1 AND shop_id=$2",[ctx.householdId,shopId]);s.phase='closed';s.revision++;}
 const sourceVersion=await this.version(ctx,s);
 if(input.allEvidenceEntered)await ctx.db.query('INSERT INTO ritc.financial_review(household_id,shop_id,review_id,actor_id,source_version,reviewed_at) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(household_id,shop_id) DO UPDATE SET review_id=$3,actor_id=$4,source_version=$5,reviewed_at=$6',[ctx.householdId,shopId,reviewId,ctx.member.member_id,sourceVersion,ctx.now]);else await ctx.db.query('DELETE FROM ritc.financial_review WHERE household_id=$1 AND shop_id=$2',[ctx.householdId,shopId]);
 const summary=await this.summary(ctx,s);return this.receipt(ctx,'financial.review',shopId,input.clientKey,prior.fingerprint,{reviewId,shopId,sourceVersion,reviewedAt:ctx.now.toISOString(),allEvidenceEntered:input.allEvidenceEntered,appShopClosed:s.phase==='closed',reconciledEntered:summary.reconciledEntered});
 }
 async observe(ctx:Context,input:z.infer<typeof observationWriteSchema>){
  const observation=input.observation;
  const shop=await this.shop(ctx,observation.shopId);
  const prior=await this.prior(ctx,'price.observe',observation.id,input);
  if(prior.response)return prior.response;
  requireMatchingCurrency(observation.currency,shop.currency);
  this.time(observation.observedAt,ctx);
  let observationId=observation.id;
  if(observation.sourceRevision){
   if(observation.sourceRevision.shopRevision!==shop.revision || observation.sourceRevision.authorityEpoch!==shop.authority_epoch)
    throw new ServiceError(409,'stale_source','Review the current shared shop and shopper authority again.');
   const ref=observation.sourceRevision;
   // The existing household transaction already serializes authority and observation changes.
   const existing=(await ctx.db.query(`SELECT observation_id,record FROM ritc.price_observation
    WHERE household_id=$1 AND shop_id=$2 AND actor_id=$3 AND record ? 'sourceRevision'
      AND record->'sourceRevision'->>'sourceId'=$4 ORDER BY ((record->'sourceRevision'->>'revision')::bigint) DESC LIMIT 1`,
    [ctx.householdId,shop.shop_id,ctx.member.member_id,ref.sourceId])).rows[0];
   if(existing) {
    const previous=existing.record.sourceRevision.revision;
    if(previous>ref.revision || existing.record.evidenceKind!==observation.evidenceKind)
     throw new ServiceError(409,'stale_source','Review the latest published source revision.');
    if(previous===ref.revision){
     if(digest({...existing.record,sourceRevision:ref})!==digest(observation))throw new ServiceError(409,'price_conflict','This price revision already has different reviewed evidence.');
     observationId=existing.observation_id;
     return this.receipt(ctx,'price.observe',observation.id,input.clientKey,prior.fingerprint,{observationId,shopId:shop.shop_id,recorded:true});
    }
   }
  }
  await ctx.db.query('INSERT INTO ritc.price_observation(household_id,observation_id,shop_id,actor_id,record,observed_at) VALUES($1,$2,$3,$4,$5,$6)',
   [ctx.householdId,observationId,shop.shop_id,ctx.member.member_id,observation,observation.observedAt]);
  return this.receipt(ctx,'price.observe',observationId,input.clientKey,prior.fingerprint,{observationId,shopId:shop.shop_id,recorded:true});
 }
 async observations(ctx:Context,cursor:string|null){await this.paid(ctx);let after:string|undefined;if(cursor){after=(await ctx.db.query(`SELECT p.observed_at::text AS observed_at FROM ritc.price_observation p JOIN ritc.shop s USING(household_id,shop_id) WHERE p.household_id=$1 AND p.observation_id=$2 AND ${budgetReadScope('s','$3')} AND s.history_retired_at IS NULL AND p.retired_at IS NULL AND ($4::uuid IS NULL OR s.shop_id=$4) AND ($5::boolean OR s.currency='USD')`,[ctx.householdId,cursor,ctx.member.member_id,ctx.selectedShopId??null,ctx.supportsMXN===true])).rows[0]?.observed_at;if(!after)throw unavailable();}
 const rows=(await ctx.db.query(`SELECT p.observation_id,p.record FROM ritc.price_observation p JOIN ritc.shop s USING(household_id,shop_id) WHERE p.household_id=$1 AND ${budgetReadScope('s','$2')} AND s.history_retired_at IS NULL AND p.retired_at IS NULL
 AND (NOT (p.record ? 'sourceRevision') OR NOT EXISTS (SELECT 1 FROM ritc.price_observation newer
  WHERE newer.household_id=p.household_id AND newer.shop_id=p.shop_id AND newer.actor_id=p.actor_id
    AND newer.record ? 'sourceRevision' AND newer.record->'sourceRevision'->>'sourceId'=p.record->'sourceRevision'->>'sourceId'
    AND (newer.record->'sourceRevision'->>'revision')::bigint>(p.record->'sourceRevision'->>'revision')::bigint))
 AND ($3::uuid IS NULL OR s.shop_id=$3) AND ($6::boolean OR s.currency='USD') AND ($4::timestamptz IS NULL OR (p.observed_at,p.observation_id)<($4,$5::uuid)) ORDER BY p.observed_at DESC,p.observation_id DESC LIMIT 101`,[ctx.householdId,ctx.member.member_id,ctx.selectedShopId??null,after??null,cursor,ctx.supportsMXN===true])).rows;return{observations:rows.slice(0,100).map(r=>r.record),nextCursor:rows.length>100?rows[99].observation_id:null};}
 async observation(ctx:Context,id:string){const row=(await ctx.db.query('SELECT shop_id,record,retired_at FROM ritc.price_observation WHERE household_id=$1 AND observation_id=$2',[ctx.householdId,id])).rows[0];if(!row||row.retired_at)throw unavailable();await this.shop(ctx,row.shop_id,false,true);return{observation:row.record};}
 async retire(ctx:Context,shopId:string,input:z.infer<typeof historyRetireSchema>){const s=await this.shop(ctx,shopId,true),prior=await this.prior(ctx,'history.retire',shopId,input);if(prior.response)return prior.response;if(s.history_retired_at)throw unavailable();this.checkVersion(await this.version(ctx,s),input.sourceVersion);await ctx.db.query('UPDATE ritc.shop SET history_retired_at=$3 WHERE household_id=$1 AND shop_id=$2',[ctx.householdId,shopId,ctx.now]);return this.receipt(ctx,'history.retire',shopId,input.clientKey,prior.fingerprint,{shopId,retired:true});}
 private async summary(ctx:Context,s:Record<string,any>):Promise<ShopSummary>{const version=await this.version(ctx,s),entries=await this.entries(ctx,s.shop_id),review=(await ctx.db.query('SELECT source_version FROM ritc.financial_review WHERE household_id=$1 AND shop_id=$2',[ctx.householdId,s.shop_id])).rows[0];let expectation=null;if(s.quote.scope==='wholeCheckout'){const calculated=checkout(await this.repo.lines(ctx,s.shop_id),s.quote);expectation={lowerMinor:calculated.lowerBoundMinor,upperMinor:calculated.upperBoundMinor};}return summarizeShop(s.shop_id,version,entries,expectation,s.phase==='closed'&&Boolean(review&&digest(review.source_version)===digest(version)),s.currency);}
 private async permitted(ctx:Context,ids:string[],currency:GroceryCurrency){const scope=budgetReadScope('s','$3');const rows=(await ctx.db.query(`SELECT s.* FROM ritc.shop s WHERE s.household_id=$1 AND s.shop_id=ANY($2::uuid[]) AND ${scope} AND s.history_retired_at IS NULL AND ($4::uuid IS NULL OR s.shop_id=$4) AND s.currency=$5 ORDER BY s.created_at,s.shop_id`,[ctx.householdId,ids,ctx.member.member_id,ctx.selectedShopId??null,currency])).rows;const summaries=[];for(const row of rows)summaries.push(await this.summary(ctx,row));return summaries;}
 async budgets(ctx:Context,shopIds:string[],currency:GroceryCurrency){await this.paid(ctx);requireSupportedCurrency(ctx,currency);return{permitted:subtotal(await this.permitted(ctx,shopIds,currency),currency)};}
 async writePeriod(ctx:Context,input:z.infer<typeof periodWriteSchema>){await this.paid(ctx);const p=input.period,old=(await ctx.db.query('SELECT owner_id,revision,record FROM ritc.budget_period WHERE household_id=$1 AND period_id=$2',[ctx.householdId,p.id])).rows[0];if(old&&old.owner_id!==ctx.member.member_id)throw unavailable();
 requireSupportedCurrency(ctx,p.currency);
 if(old)requireMatchingCurrency(p.currency,(old.record as Period).currency);
 // Recheck every new/current source before replay; a saved receipt cannot restore lost budget access.
 const existingShopIds=old?(old.record as Period).shopIds:[];
 const sourceIds=[...new Set([...existingShopIds,...p.shopIds].map(id=>id.toLowerCase()))];
 if(sourceIds.length){
  const owned=await ctx.db.query(`SELECT shop_id,currency FROM ritc.shop WHERE household_id=$1
    AND shop_id=ANY($2::uuid[]) AND shopper_id=$3 AND history_retired_at IS NULL
    AND ($4::uuid IS NULL OR shop_id=$4)`,[ctx.householdId,sourceIds,ctx.member.member_id,ctx.selectedShopId??null]);
  if(owned.rowCount!==sourceIds.length)throw unavailable();
  for(const source of owned.rows)requireMatchingCurrency(source.currency,p.currency);
 }
 const prior=await this.prior(ctx,'period.replace',p.id,input);if(prior.response)return prior.response;
 if((old?.revision??0)!==input.baseRevision)throw new ServiceError(409,'stale_base','Read the current period before replacing the reviewed plan.');
 if(p.reviewedCompleteAt)this.time(p.reviewedCompleteAt,ctx);
 if(old){for(const reservation of (old.record as Period).reservations){if(reservation.state.kind!=='reserved'){const next=p.reservations.find(r=>r.id===reservation.id);if(!next||digest(next)!==digest(reservation))throw new ServiceError(409,'reservation_final','Keep applied or released reservation evidence; create a new reservation for a new plan.');}}}
 const revision=(old?.revision??0)+1;
 await ctx.db.query('INSERT INTO ritc.budget_period(household_id,period_id,owner_id,revision,record,updated_at) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(household_id,period_id) DO UPDATE SET revision=$4,record=$5,updated_at=$6',[ctx.householdId,p.id,ctx.member.member_id,revision,p,ctx.now]);
 await ctx.db.query('DELETE FROM ritc.budget_period_shop WHERE household_id=$1 AND period_id=$2',[ctx.householdId,p.id]);for(const id of p.shopIds)await ctx.db.query('INSERT INTO ritc.budget_period_shop(household_id,period_id,shop_id) VALUES($1,$2,$3)',[ctx.householdId,p.id,id]);
 return this.receipt(ctx,'period.replace',p.id,input.clientKey,prior.fingerprint,{periodId:p.id,revision,saved:true});
 }
 async periods(ctx:Context,cursor:string|null){
  this.adult(ctx);
  // The owner may retain a reference after losing a source. Reveal the title and
  // dates only when the same sources as a raw period read are all still readable.
  const rows=(await ctx.db.query(`SELECT p.period_id,p.revision,p.updated_at,
    CASE WHEN NOT EXISTS (
      SELECT 1 FROM jsonb_array_elements_text(p.record->'shopIds') source(id)
      WHERE NOT EXISTS (SELECT 1 FROM ritc.shop s WHERE s.household_id=p.household_id AND s.shop_id=source.id::uuid
        AND ${budgetReadScope('s','$2')} AND s.history_retired_at IS NULL
        AND ($5::uuid IS NULL OR s.shop_id=$5) AND s.currency=p.record->>'currency')
    ) THEN jsonb_build_object('title',p.record->'title','startsAt',p.record->'startsAt',
      'endsAt',p.record->'endsAt','timeZoneId',p.record->'timeZoneId') END AS heading
    FROM ritc.budget_period p WHERE p.household_id=$1 AND p.owner_id=$2 AND ($3::uuid IS NULL OR p.period_id>$3)
    AND ($4::boolean OR p.record->>'currency'='USD') ORDER BY p.period_id LIMIT 51`,
    [ctx.householdId,ctx.member.member_id,cursor,ctx.supportsMXN===true,ctx.selectedShopId??null])).rows;
  return {periods:rows.slice(0,50).map(row=>({periodId:row.period_id,revision:row.revision,
    updatedAt:row.updated_at.toISOString(),...(row.heading?{heading:row.heading}:{})})),
    nextCursor:rows.length>50?rows[49].period_id:null};
 }
 async period(ctx:Context,id:string,raw=false){if(raw)this.adult(ctx);else await this.paid(ctx);const row=(await ctx.db.query('SELECT revision,record FROM ritc.budget_period WHERE household_id=$1 AND period_id=$2 AND owner_id=$3',[ctx.householdId,id,ctx.member.member_id])).rows[0];if(!row)throw unavailable();const period=row.record as Period;requireSupportedCurrency(ctx,period.currency);
 if(raw){const permitted=(await ctx.db.query(`SELECT s.shop_id FROM ritc.shop s WHERE s.household_id=$1 AND s.shop_id=ANY($2::uuid[]) AND ${budgetReadScope('s','$3')} AND s.history_retired_at IS NULL AND ($4::uuid IS NULL OR s.shop_id=$4) AND s.currency=$5`,[ctx.householdId,period.shopIds,ctx.member.member_id,ctx.selectedShopId??null,period.currency])).rows;if(permitted.length!==period.shopIds.length)throw unavailable();return{periodId:id,revision:row.revision,period};}
 const shops=await this.permitted(ctx,period.shopIds,period.currency);
 if(shops.length!==period.shopIds.length)return{permitted:subtotal(shops,period.currency)};
 return{periodId:id,revision:row.revision,period,...periodSummary(period,shops,ctx.now)};
 }
}
