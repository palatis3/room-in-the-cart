import {z} from 'zod';
import type {Context,HouseholdRepository} from './repository.js';
import {refresh,unavailable} from './errors.js';
import {checkPublishingMember,reviewSharedWording} from './shared-content-filter.js';

const uuid=z.uuid().toLowerCase();
const answer=z.enum(['enough','low','unsure']);
const decision=z.enum(['buy','skip']);
const command=z.discriminatedUnion('action',[
  z.object({action:z.literal('ask'),id:uuid,authorityEpoch:z.int().nonnegative(),recipientId:uuid,
    recipientLabel:z.string().min(1),reviewed:z.literal(true),validUntil:z.iso.datetime(),
    item:z.string().trim().min(1).max(120).regex(/^[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+$/u)}).strict(),
  z.object({action:z.literal('answer'),id:uuid,answer,count:z.int().min(0).max(9999).optional()}).strict(),
  z.object({action:z.literal('decide'),id:uuid,answer,answeredAt:z.iso.datetime(),decision}).strict(),
  z.object({action:z.literal('withdraw'),id:uuid}).strict(),
]);
interface Adult {id:string;label:string}
interface Check {
  check_id:string;recipient_id:string;item:string|null;asked_at:Date;expires_at:Date;
  answer:z.infer<typeof answer>|null;quantity:number|null;answered_at:Date|null;decision:z.infer<typeof decision>|null;
}

function itemKey(item:string){return item.normalize('NFKC').trim().replace(/\s+/gu,' ').toLowerCase();}

// Authenticated household transactions serialize asks and replies with authority changes.
// The question is independent of list edits. It never reads the basket, budget or pantry.
export async function homeItemChecks(repo:HouseholdRepository,ctx:Context,shopId:string,method:string,body:unknown) {
  if(ctx.viewGrantId||ctx.ownRequestsOnly||ctx.member.kind!=='adult'||ctx.member.state!=='active'||!ctx.sharedContentSafety)throw unavailable();
  const boot=await repo.bootstrap(ctx);
  if(boot.shopId!==shopId||boot.grantId||!boot.capabilities.includes('home_item_checks'))throw unavailable();
  const shop=await repo.shop(ctx,shopId),viewer=ctx.member.member_id,shopper=shop.shopper_id===viewer;
  if(shop.phase!=='draft'||(!shopper&&!ctx.member.can_contribute&&!ctx.member.organizer))throw unavailable();
  const h=ctx.householdId;
  // Only the assigned shopper gets a list of eligible recipients.
  const adults=(await ctx.db.query<Adult>(`SELECT member_id AS id, alias AS label FROM ritc.member
    WHERE household_id=$1 AND member_id<>$2 AND kind='adult' AND state='active'
      AND (($2=$3 AND (organizer OR can_contribute)) OR member_id=$3)
      AND ritc.shared_content_visible($1,$2,member_id,'homeItemPair',$4,1,1)
      AND ritc.shared_content_visible($1,member_id,$2,'homeItemPair',$4,1,1)
    ORDER BY alias,member_id`,[h,viewer,shop.shopper_id,shopId])).rows;
  const read=async()=>(await ctx.db.query<Check>(`SELECT check_id,recipient_id,item,asked_at,expires_at,
      answer,quantity,answered_at,decision FROM ritc.home_item_check
    WHERE household_id=$1 AND shop_id=$2 AND shopper_id=$3 AND authority_epoch=$4 AND expires_at>$5
      AND $6::uuid IN (shopper_id,recipient_id)
      AND ritc.shared_content_visible(household_id,recipient_id,shopper_id,'homeItem',check_id,1,1)
    ORDER BY asked_at DESC,check_id`,[h,shopId,shop.shopper_id,shop.authority_epoch,ctx.now,viewer])).rows;
  const peer=(row:Check)=>adults.find(a=>a.id===(shopper?row.recipient_id:shop.shopper_id));
  let rows=await read();
  if(method==='POST'){
    const input=command.parse(body),row=rows.find(r=>r.check_id===input.id),key=[h,input.id];
    if(input.action==='ask'){
      const adult=adults.find(a=>a.id===input.recipientId);
      if(!shopper||!adult)throw unavailable();
      if(input.authorityEpoch!==shop.authority_epoch||input.recipientLabel!==adult.label)throw refresh();
      if(row){
        if(row.item!==input.item||row.recipient_id!==adult.id)throw refresh();
      }else{
        const until=Date.parse(input.validUntil);
        if(until<=ctx.now.getTime()||until>ctx.now.getTime()+60000)throw refresh();
        if(rows.length>=24||rows.some(r=>r.item&&itemKey(r.item)===itemKey(input.item)))throw refresh();
        await checkPublishingMember(ctx);
        reviewSharedWording(input.item);
        const created=await ctx.db.query(`INSERT INTO ritc.home_item_check
          (household_id,check_id,shop_id,shopper_id,recipient_id,authority_epoch,item,asked_at,expires_at)
          VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9) ON CONFLICT DO NOTHING`,
          [...key,shopId,viewer,adult.id,shop.authority_epoch,input.item,ctx.now,new Date(ctx.now.getTime()+7200000)]);
        if(!created.rowCount)throw refresh();
      }
    }else{
      if(!row||!peer(row))throw unavailable();
      if(input.action==='withdraw'){
        await ctx.db.query(`UPDATE ritc.home_item_check SET item=NULL,answer=NULL,quantity=NULL,answered_at=NULL,decision=NULL
          WHERE household_id=$1 AND check_id=$2`,key);
      }else if(!row.item)throw unavailable();
      else if(input.action==='answer'){
        if(shopper||viewer!==row.recipient_id)throw unavailable();
        if(row.answer){
          if(row.answer!==input.answer||row.quantity!==(input.count??null))throw refresh();
        }else{
          await checkPublishingMember(ctx);
          await ctx.db.query('UPDATE ritc.home_item_check SET answer=$3,quantity=$4,answered_at=$5 WHERE household_id=$1 AND check_id=$2',
            [...key,input.answer,input.count??null,ctx.now]);
        }
      }else{
        if(!shopper)throw unavailable();
        if(input.answer!==row.answer||input.answeredAt!==row.answered_at?.toISOString()||
           (row.decision&&row.decision!==input.decision))throw refresh();
        await ctx.db.query('UPDATE ritc.home_item_check SET decision=$3 WHERE household_id=$1 AND check_id=$2',[...key,input.decision]);
      }
    }
    rows=await read();
  }
  const checks=rows.flatMap(row=>{
    const adult=peer(row);
    return !adult||!row.item?[]:[{id:row.check_id,item:row.item,adult,askedAt:row.asked_at.toISOString(),
      expiresAt:row.expires_at.toISOString(),answer:row.answer,count:row.quantity,answeredAt:row.answered_at?.toISOString()??null,
      ...(shopper?{decision:row.decision}:{})}];
  });
  return {shopId,authorityEpoch:shop.authority_epoch,shopper,recipients:shopper?adults:[],checks,
    validUntil:new Date(Math.min(ctx.now.getTime()+60000,...checks.map(c=>Date.parse(c.expiresAt)))).toISOString()};
}

export async function homeItemWording(repo:HouseholdRepository,ctx:Context,id:string) {
  const row=(await ctx.db.query<{shop_id:string;shopper_id:string}>(
    'SELECT shop_id,shopper_id FROM ritc.home_item_check WHERE household_id=$1 AND check_id=$2 AND recipient_id=$3',
    [ctx.householdId,id,ctx.member.member_id])).rows[0];
  if(!row)throw unavailable();
  const page=await homeItemChecks(repo,ctx,row.shop_id,'GET',null);
  const check=page.checks.find(c=>c.id===id);
  if(!check)throw unavailable();
  return {author:row.shopper_id,revision:1,first:1,text:check.item};
}
