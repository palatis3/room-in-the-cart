import {z} from 'zod';
import {namedAdultScope} from './adult-checks.js';
import type {BillingService} from './billing/service.js';
import {digest} from './database.js';
import {invalid,refresh,unavailable} from './errors.js';
import type {Context,HouseholdRepository} from './repository.js';
import {checkPublishingMember,sharedWordingNeedsReview} from './shared-content-filter.js';

const uuid=z.uuid().toLowerCase();
const revision=z.int().nonnegative();
const day=z.iso.date().refine(value=>!value.startsWith('0000-'));
const unique=(values:string[])=>new Set(values).size===values.length;
const sorted=(values:string[])=>values.sort();
const shortlist=z.object({
  action:z.literal('shortlist'),id:uuid,plannerId:uuid,
  shopRevision:revision,authorityEpoch:revision,pairRevision:revision,grantRevision:revision,
  expiresAt:z.iso.datetime({offset:true}),
  occurrenceIds:z.array(uuid).min(1).max(21).refine(unique).transform(sorted),
  days:z.array(day).min(1).max(7).refine(unique).transform(sorted),
  shopperDays:z.array(day).max(7).refine(unique).transform(sorted),
}).strict();

// A reply contains only the schedule the planner chose to disclose. Reject
// extra fields even inside a row. Never attach a ballot or rejection reason.
const night=z.object({
  day,occurrenceId:uuid.nullish(),cookId:uuid.nullish(),
  fallback:z.enum(['leftovers','noCook','takeout']).nullish(),
}).strict().transform(row=>{
  if(row.occurrenceId && row.cookId && !row.fallback)
    return {day:row.day,occurrenceId:row.occurrenceId,cookId:row.cookId};
  if(row.fallback && !row.occurrenceId && !row.cookId)
    return {day:row.day,fallback:row.fallback};
  throw invalid();
});
const schedule=z.array(night).min(1).max(7).transform(rows=>rows.sort((a,b)=>a.day.localeCompare(b.day)));
const round={id:uuid,roundId:uuid};
const command=z.discriminatedUnion('action',[
  shortlist,
  z.object({action:z.literal('propose'),...round,proposal:schedule}).strict(),
  z.object({action:z.literal('approve'),...round,proposal:schedule}).strict(),
  z.object({action:z.literal('withdraw'),...round}).strict(),
]);
type Proposal=z.infer<typeof schedule>;
interface Dinner {id:string;revision:number;label:string;day:string|null;fixedDay:boolean}
interface Agreement {
  id:string;roundId:string;expiresAt:Date;shopRevision:number;
  occurrenceIds:string[];sourceRevisions:number[];days:string[];shopperDays:string[];
  proposal:Proposal|null;approved:boolean;
}

async function eligibleDinners(ctx:Context,shopId:string,shopperId:string,plannerId:string,ids:string[]|null) {
  if(ids?.length===0)return [];
  // Check the author of the current meal as well as the two participants.
  // Filtering before selecting the latest revision could revive an old title.
  const result=await ctx.db.query<Dinner>(`
    SELECT occurrence_id AS id,revision,meal->>'title' AS label,meal->>'day' AS day,
      (meal @> '{"protected":true}' OR meal->'planning' ? 'deadline'
       OR meal @> '{"planning":{"groups":[{"protected":true}]}}') IS TRUE AS "fixedDay"
    FROM (SELECT DISTINCT ON (occurrence_id) occurrence_id,revision,actor_id,meal
      FROM ritc.shared_meal_revision WHERE household_id=$1 AND shop_id=$2
      AND ($3::uuid[] IS NULL OR occurrence_id=ANY($3))
      ORDER BY occurrence_id,revision DESC) latest
    WHERE meal->>'kind'='dinner'
      AND ritc.shared_content_visible($1,$4,actor_id,'dinnerAgreement',occurrence_id,1,revision)
      AND ritc.shared_content_visible($1,$5,actor_id,'dinnerAgreement',occurrence_id,1,revision)
    ORDER BY day,id`,[ctx.householdId,shopId,ids,shopperId,plannerId]);
  return result.rows.filter(row=>!sharedWordingNeedsReview(row.label));
}

function validateNights(rows:Proposal,current:Agreement,dinners:Dinner[],shopperId:string,plannerId:string) {
  const chosen=new Set<string>();
  if(rows.length!==current.days.length)throw invalid();
  for(const [index,row] of rows.entries()){
    if(row.day!==current.days[index])throw invalid();
    if(row.fallback)continue;
    const dinner=dinners.find(item=>item.id===row.occurrenceId);
    if(!dinner||!current.occurrenceIds.includes(dinner.id)||chosen.has(dinner.id)||
       (dinner.fixedDay && row.day!==dinner.day))throw invalid();
    if(row.cookId!==plannerId && !(row.cookId===shopperId && current.shopperDays.includes(row.day)))throw invalid();
    chosen.add(dinner.id);
  }
}

/** The household transaction serializes this route with seat, grant and shop
 * changes. An agreement has no authority to edit a dinner or the basket. */
export async function dinnerAgreementRoute(repo:HouseholdRepository,billing:BillingService|undefined,
                                           ctx:Context,shopId:string,method:string,body:unknown) {
  const {shop,shopper,pair,pairRevision,snapshot,recipientId}=await namedAdultScope(repo,billing,ctx,shopId,['draft','frozen','placed']);
  const draft=shop.phase==='draft';
  const key=[ctx.householdId,shopId];
  const grant=(await ctx.db.query<{planner_id:string|null;revision:number}>(`
    SELECT planner_id,revision FROM ritc.meal_planner WHERE household_id=$1 AND shop_id=$2 AND authority_epoch=$3`,
    [...key,shop.authority_epoch])).rows[0];
  const me={id:ctx.member.member_id,label:ctx.member.alias};
  const shopperAdult=shopper?me:pair;
  const plannerAdult=pair && grant?.planner_id===recipientId ? (shopper?pair:me) : null;
  if(!shopperAdult||(!plannerAdult && (!shopper||method==='POST')))throw unavailable();
  const grantRevision=grant?.revision??0;
  const scope={householdId:ctx.householdId,memberId:me.id,shopId,phase:shop.phase,shopRevision:shop.revision,
    authorityEpoch:shop.authority_epoch,grantRevision,pairRevision,shopper,shopperAdult,plannerAdult};
  const validUntil=Math.min(ctx.now.getTime()+60000,Date.parse(snapshot.validUntil));
  if(!plannerAdult)return {...scope,dinners:[],agreement:null,validUntil:new Date(validUntil).toISOString()};

  const basis=[...key,shopperAdult.id,plannerAdult.id,shop.authority_epoch,grantRevision,pairRevision];
  const read=async()=>(await ctx.db.query<Agreement>(`
    SELECT agreement_id AS id,round_id AS "roundId",shop_revision AS "shopRevision",expires_at AS "expiresAt",
      occurrence_ids AS "occurrenceIds",source_revisions AS "sourceRevisions",
      to_json(days) AS days,to_json(shopper_days) AS "shopperDays",proposal,approved
    FROM ritc.dinner_agreement WHERE household_id=$1 AND shop_id=$2 AND shopper_id=$3 AND planner_id=$4
      AND authority_epoch=$5 AND grant_revision=$6 AND pair_revision=$7 AND NOT withdrawn
      AND expires_at>$8 AND ($9::boolean OR approved) ORDER BY created_at DESC LIMIT 1`,[...basis,ctx.now,draft])).rows[0];
  let current=await read();
  const dinners=await eligibleDinners(ctx,shopId,shopperAdult.id,plannerAdult.id,shopper&&draft?null:current?.occurrenceIds??[]);
  const withdraw=async(id:string,roundId:string)=>{
    const result=await ctx.db.query(`UPDATE ritc.dinner_agreement SET withdrawn=true
      WHERE household_id=$1 AND shop_id=$2 AND shopper_id=$3 AND planner_id=$4 AND authority_epoch=$5
      AND grant_revision=$6 AND pair_revision=$7 AND agreement_id=$8 AND round_id=$9`,[...basis,id,roundId]);
    if(!result.rowCount)throw refresh();
  };
  const sourcesChanged=(agreement:Agreement)=>agreement.occurrenceIds.some((id,index)=>
    dinners.find(d=>d.id===id)?.revision!==agreement.sourceRevisions[index]);
  if(current && sourcesChanged(current)){
    // A source can become invisible independently of the participants' grant.
    await withdraw(current.id,current.roundId);
    current=undefined;
  }

  if(method==='POST'){
    const input=command.parse(body);
    if(!draft && input.action!=='withdraw')throw unavailable();
    if(input.action==='shortlist'){
      if(!shopper||input.plannerId!==plannerAdult.id)throw unavailable();
      if(input.authorityEpoch!==shop.authority_epoch||input.grantRevision!==grantRevision||
        input.pairRevision!==pairRevision)throw refresh();
      const expiresAt=new Date(input.expiresAt);
      const lastDay=Date.parse(input.days.at(-1)!);
      // No time zone is uploaded. Even in UTC+14, the midnight after
      // the last scheduled dinner cannot be earlier than 10:00 UTC that day.
      if(expiresAt<=ctx.now || expiresAt.getTime()-ctx.now.getTime()>192*3600000 ||
        expiresAt.getTime()<lastDay+10*3600000 || lastDay-Date.parse(input.days[0]!)>=7*86400000 ||
        input.shopperDays.some(value=>!input.days.includes(value)))throw invalid();
      if(current){
        if(input.id!==current.id || current.shopRevision!==input.shopRevision ||
          expiresAt.getTime()!==current.expiresAt.getTime() || digest(input.occurrenceIds)!==digest(current.occurrenceIds) ||
          digest(input.days)!==digest(current.days) || digest(input.shopperDays)!==digest(current.shopperDays))throw refresh();
      }else{
        if(input.shopRevision!==shop.revision)throw refresh();
        const revisions=input.occurrenceIds.map(id=>{
          const source=dinners.find(item=>item.id===id);
          if(!source)throw unavailable();
          if(source.fixedDay && (!source.day || !input.days.includes(source.day)))throw invalid();
          return source.revision;
        });
        await checkPublishingMember(ctx);
        const result=await ctx.db.query(`INSERT INTO ritc.dinner_agreement
          (household_id,shop_id,shopper_id,planner_id,authority_epoch,grant_revision,pair_revision,
           agreement_id,shop_revision,created_at,expires_at,occurrence_ids,source_revisions,days,shopper_days)
          VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15) ON CONFLICT DO NOTHING`,
          [...basis,input.id,shop.revision,ctx.now,expiresAt,input.occurrenceIds,revisions,input.days,input.shopperDays]);
        if(!result.rowCount)throw refresh();
      }
    }else if(input.action==='withdraw'){
      await withdraw(input.id,input.roundId);
    }else{
      if(shopper!==(input.action==='approve'))throw unavailable();
      // The server issues a fresh round ID even if a client reuses its UUID
      // after the previous seats have been removed and their rows erased.
      if(!current||current.id!==input.id||current.roundId!==input.roundId)throw refresh();
      validateNights(input.proposal,current,dinners,shopperAdult.id,plannerAdult.id);
      if(current.proposal && digest(current.proposal)!==digest(input.proposal))throw refresh();
      if(shopper&&!current.proposal)throw refresh();
      if(!current.proposal || (shopper&&!current.approved)){
        await checkPublishingMember(ctx);
        const write=shopper?'approved=true':'proposal=$5';
        const result=await ctx.db.query(`UPDATE ritc.dinner_agreement SET ${write}
          WHERE household_id=$1 AND shop_id=$2 AND agreement_id=$3 AND round_id=$4 AND NOT withdrawn`,
          [...key,current.id,current.roundId,...(shopper?[]:[JSON.stringify(input.proposal)])]);
        if(!result.rowCount)throw refresh();
      }
    }
    current=await read();
  }

  const agreement=current?{id:current.id,roundId:current.roundId,expiresAt:current.expiresAt.toISOString(),
    occurrenceIds:current.occurrenceIds,days:current.days,shopperDays:current.shopperDays,
    proposal:current.proposal,approved:current.approved}:null;
  // The cook needs the settled roster after checkout. Keep the shortlist
  // and unclaimed offers of help out of the frozen and placed projections.
  if(!draft && agreement?.proposal){
    agreement.occurrenceIds=agreement.proposal.flatMap(row=>row.occurrenceId?[row.occurrenceId]:[]);
    agreement.shopperDays=agreement.proposal.filter(row=>row.cookId===shopperAdult.id).map(row=>row.day);
  }
  return {...scope,dinners:shopper&&draft?dinners:dinners.filter(d=>agreement?.occurrenceIds.includes(d.id)),agreement,
    validUntil:new Date(Math.min(validUntil,current?.expiresAt.getTime()??validUntil)).toISOString()};
}
