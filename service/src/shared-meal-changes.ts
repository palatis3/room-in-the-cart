import {checkPublishingMember,reviewSharedWording,sharedWordingNeedsReview} from './shared-content-filter.js';
import { z } from 'zod';
import {invitationDinnerTarget} from './lifecycle.js';
import type { Context, HouseholdRepository } from './repository.js';
import type { MealMoves } from './meal-moves.js';
import {checkIngredientChange, ingredientsChanged, mealConstraints, recipeReview} from './meal-preferences.js';
import { digest } from './database.js';
import { ServiceError, unavailable } from './errors.js';
import { requireApprovedSharedIdea,sharedIdeaDraftSchema,sharedIdeaWording } from './shared-meal-ideas.js';
import { sharedMealSchema, preserveProtectedMeal, type SharedMealValue } from './shared-meal-planning.js';

const positive = z.number().int().positive();
export const sharedMealChangeSchema = z.object({
  invitationId:z.uuid().toLowerCase().optional(),
  proposalId: z.string().uuid().transform(value => value.toLowerCase()), occurrenceId: z.string().uuid().transform(value => value.toLowerCase()), baseMealRevision: positive.nullable(),
  shopRevision: positive, authorityEpoch: positive, grantRevision: z.number().int().nonnegative(),
  approvedIdeaId: z.string().uuid().transform(value => value.toLowerCase()).optional(), approvedIdeaRevision: positive.optional(),
  preferenceReview: recipeReview.optional(), meal: sharedMealSchema, reason: z.string().trim().min(1).max(500),
}).strict().superRefine((v,ctx)=>{if(v.baseMealRevision===null ? (!v.approvedIdeaId||!v.approvedIdeaRevision) : (v.grantRevision<1||v.approvedIdeaId!==undefined||v.approvedIdeaRevision!==undefined))ctx.addIssue({code:'custom',message:'New meals require an exact approved idea; existing edits retain their original revision.'});});
export const sharedMealDismissSchema = z.object({
  proposalId: z.string().uuid().transform(value => value.toLowerCase()), shopRevision: positive, authorityEpoch: positive, grantRevision: z.number().int().nonnegative(),
}).strict();
const stale = () => new ServiceError(409, 'stale_proposal', 'Read the current shared occurrence and review this proposal again.');
function proposalWording(reason:string,meal:SharedMealValue):string[] {
  const planning=meal.planning;
  return [reason,meal.title,...(planning?.exclusions??[]),...(planning?.completedSteps??[]),
    ...(planning?.groups.map(group=>group.name)??[]),
    ...(planning?.ingredients.flatMap(ingredient=>[ingredient.name,...ingredient.exclusions,...(ingredient.quantity?[ingredient.quantity.originalLiteral]:[])])??[]),
    ...(planning?.bindings?.map(binding=>binding.quantity.originalLiteral)??[])];
}
function proposalNeedsReview(body:{reason:string;meal:SharedMealValue},ideaDraft:unknown) {
  return sharedWordingNeedsReview(...proposalWording(body.reason,body.meal)) ||
    (ideaDraft!=null && sharedWordingNeedsReview(...sharedIdeaWording(sharedIdeaDraftSchema.parse(ideaDraft))));
}

async function checkPendingCapacity(ctx:Context,shopId:string,grantRevision:number,authorityEpoch:number) {
  // Using each publication's own author excludes global removals and suspensions.
  // The database forbids self-blocks, so a viewer's block cannot free a shared slot.
  const eligible=`FROM ritc.shared_meal_change c LEFT JOIN ritc.shared_meal_idea i
      ON i.household_id=c.household_id AND i.shop_id=c.shop_id AND i.idea_id=(c.body->>'approvedIdeaId')::uuid
    WHERE c.household_id=$1 AND c.shop_id=$2 AND c.grant_revision=$3 AND c.authority_epoch=$4 AND c.state='pending'
      AND ritc.shared_content_visible(c.household_id,c.actor_id,c.actor_id,'mealChange',c.moderation_id,1,1)
      AND (c.base_meal_revision IS NOT NULL OR (i.idea_id IS NOT NULL AND
        ritc.shared_content_visible(i.household_id,i.actor_id,i.actor_id,'mealIdea',i.moderation_id,1,i.revision)))`;
  const scope=[ctx.householdId,shopId,grantRevision,authorityEpoch];
  if((await ctx.db.query(`SELECT count(*)::int AS n ${eligible}`,scope)).rows[0].n<100)return;
  let cursor:string|null=null,visibleCount=0;
  type CapacityRow={proposal_id:string;body:{reason:string;meal:SharedMealValue};idea_draft:unknown};
  for(;;){
    const rows:CapacityRow[]=(await ctx.db.query<CapacityRow>(`SELECT c.proposal_id,c.body,i.draft AS idea_draft ${eligible}
      AND ($5::uuid IS NULL OR c.proposal_id>$5) ORDER BY c.proposal_id LIMIT 8`,[...scope,cursor])).rows;
    for(const row of rows){
      if(!proposalNeedsReview(row.body,row.idea_draft)&&++visibleCount>=100)
        throw new ServiceError(409,'proposal_limit','Review this planning grant before sending more changes.');
    }
    if(rows.length<8)return;
    cursor=rows[rows.length-1]!.proposal_id;
  }
}
export class SharedMealChanges {
  constructor(private readonly repo: HouseholdRepository, private readonly moves: MealMoves) {}
  async read(ctx: Context, id: string) {
    const { shop, shopper, plannerId, grantRevision } = await this.moves.context(ctx, id, true);
    const batchAt=async(offset:number)=>{
      const {rows}=await ctx.db.query(`SELECT c.proposal_id,c.moderation_id,c.body,c.original_meal,c.state,
       i.preference_revision AS idea_preference_revision,i.revision AS idea_revision,i.draft AS idea_draft,c.actor_id FROM ritc.shared_meal_change c
      LEFT JOIN ritc.shared_meal_idea i ON i.household_id=c.household_id AND i.shop_id=c.shop_id AND i.idea_id=(c.body->>'approvedIdeaId')::uuid
      JOIN ritc.member a ON a.household_id=c.household_id AND a.member_id=c.actor_id AND a.state='active'
      WHERE c.household_id=$1 AND c.shop_id=$2 AND c.authority_epoch=$3 AND c.grant_revision=$4 AND (c.actor_id=$5 OR (c.base_meal_revision IS NULL AND c.actor_id=$6))
      AND (c.base_meal_revision IS NOT NULL OR i.idea_id IS NOT NULL)
      AND (c.actor_id=$7 OR (ritc.shared_content_visible(c.household_id,$7,c.actor_id,'mealChange',c.moderation_id,1,1)
        AND (i.idea_id IS NULL OR ritc.shared_content_visible(c.household_id,$7,c.actor_id,'mealIdea',i.moderation_id,1,i.revision))))
      ORDER BY (c.state='pending') DESC,c.created_at DESC,c.proposal_id LIMIT 100 OFFSET $8`, [ctx.householdId,id,shop.authority_epoch,grantRevision,plannerId,shopper?ctx.member.member_id:plannerId,ctx.member.member_id,offset]);
      return {count:rows.length,visible:rows.filter(row=>row.actor_id===ctx.member.member_id||!proposalNeedsReview(row.body,row.idea_draft))};
    };
    let batch=await batchAt(0);
    const rows=batch.visible;
    for(let offset=100;batch.count===100&&rows.length<100;offset+=100){
      batch=await batchAt(offset);
      rows.push(...batch.visible.slice(0,100-rows.length));
    }
    const profile = await mealConstraints(ctx);
    const shopperIdentity=(await ctx.db.query(`SELECT alias FROM ritc.member WHERE household_id=$1 AND member_id=$2
      AND kind='adult' AND state='active' AND ritc.shared_content_visible($1,$3,$2,'mealPlanner',$4,1,1)
      AND ritc.shared_content_visible($1,$2,$3,'mealPlanner',$4,1,1)`,[ctx.householdId,shop.shopper_id,ctx.member.member_id,id])).rows[0];
    const shopperLabel=shopperIdentity?.alias;

    return { ...(profile.revision ? {preferenceRevision:profile.revision}:{}), shopId:id, shopRevision:shop.revision, authorityEpoch:shop.authority_epoch, grantRevision,
      ...(shopperLabel&&!sharedWordingNeedsReview(shopperLabel)?{shopperLabel}:{}), phase:shop.phase, shopper, meals:await this.repo.meals(ctx,id),
      proposals:rows.map(row => {
        const changed = !row.original_meal || ingredientsChanged(row.original_meal,row.body.meal) ||
          ((profile.settings?.timeLimit || row.body.preferenceReview) && row.original_meal.planning?.leadTimeMinutes !== row.body.meal.planning?.leadTimeMinutes);
        const revision = row.original_meal ? row.body.preferenceReview?.revision ?? null : row.idea_preference_revision;
        const bound = !row.original_meal || row.body.preferenceReview != null || profile.settings != null;
        const staleReview = bound && row.state === 'pending' && changed &&
          (revision !== profile.revision || (!row.original_meal && row.idea_revision !== row.body.approvedIdeaRevision));
        return { proposalId:row.proposal_id, request:row.body, original:row.original_meal, state:row.state,
          ...(shopper && row.actor_id!==ctx.member.member_id && ctx.sharedContentSafety ? {moderationSourceId:row.moderation_id,moderationRevision:1,canReportContent:true}:{}),
          ...(staleReview ? {requiresPreferenceReview:true}:{}) };
      }) };
  }
  async propose(ctx: Context, id: string, input: z.infer<typeof sharedMealChangeSchema>) {
    const { shop, shopper, grantRevision } = await this.moves.context(ctx,id,true);
    if (shopper && input.baseMealRevision !== null) throw unavailable();
    if(input.invitationId){
      const target=await invitationDinnerTarget(ctx,input.invitationId);
      if(shopper||input.baseMealRevision===null||target.dinner_shop_id!==id||target.dinner_occurrence_id!==input.occurrenceId||
        target.created_by!==shop.shopper_id||target.dinner_authority_epoch!==shop.authority_epoch)throw unavailable();
    }
    if (shop.authority_epoch !== input.authorityEpoch || grantRevision !== input.grantRevision) throw stale();
    const prior = (await ctx.db.query('SELECT actor_id,fingerprint FROM ritc.shared_meal_change WHERE household_id=$1 AND shop_id=$2 AND proposal_id=$3',
      [ctx.householdId,id,input.proposalId])).rows[0];
    const exactReceipt = prior?.actor_id === ctx.member.member_id && prior.fingerprint === digest(input);
    if(input.baseMealRevision===null) await requireApprovedSharedIdea(ctx,id,shop.authority_epoch,grantRevision,
      ctx.member.member_id,input.approvedIdeaId!,input.approvedIdeaRevision!,input.meal,exactReceipt);
    if (prior) {
      if (!exactReceipt) throw new ServiceError(409,'key_reused','Retry the original proposal without changes.');
      return { saved:true, proposalId:input.proposalId };
    }
    if (shop.revision !== input.shopRevision) throw stale();
    const original = (await this.repo.meals(ctx,id)).find(m => m.occurrenceId === input.occurrenceId);
    if(input.baseMealRevision===null) { if(original)throw stale(); }
    else {
      if (!original || original.revision !== input.baseMealRevision || original.meal.day !== input.meal.day || digest(original.meal) === digest(input.meal)) throw stale();
      const prior = sharedMealSchema.parse(original.meal);
      preserveProtectedMeal(prior,input.meal);
      await checkIngredientChange(ctx,prior,input.meal,input.preferenceReview);
    }
    await checkPublishingMember(ctx);
    reviewSharedWording(...proposalWording(input.reason,input.meal));
    await checkPendingCapacity(ctx,id,grantRevision,shop.authority_epoch);
    await ctx.db.query(`INSERT INTO ritc.shared_meal_change(household_id,shop_id,proposal_id,actor_id,authority_epoch,grant_revision,shop_revision,occurrence_id,base_meal_revision,body,original_meal,fingerprint)
      VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)`,
      [ctx.householdId,id,input.proposalId,ctx.member.member_id,shop.authority_epoch,grantRevision,shop.revision,input.occurrenceId,input.baseMealRevision,input,original?.meal??null,digest(input)]);
    return { saved:true, proposalId:input.proposalId };
  }
  async dismiss(ctx: Context,id: string,input: z.infer<typeof sharedMealDismissSchema>) {
    const {shop,shopper,plannerId,grantRevision} = await this.moves.context(ctx,id,true);
    if (!shopper) throw unavailable();
    if (shop.revision !== input.shopRevision || shop.authority_epoch !== input.authorityEpoch || grantRevision !== input.grantRevision) throw stale();
    const result = await ctx.db.query(`UPDATE ritc.shared_meal_change SET state='dismissed' WHERE household_id=$1 AND shop_id=$2 AND proposal_id=$3
      AND authority_epoch=$4 AND grant_revision=$5 AND (actor_id=$6 OR (base_meal_revision IS NULL AND actor_id=$7)) AND state IN ('pending','dismissed')
      AND ritc.shared_content_visible(household_id,$7,actor_id,'mealChange',moderation_id,1,1)`,
      [ctx.householdId,id,input.proposalId,shop.authority_epoch,grantRevision,plannerId,ctx.member.member_id]);
    if (!result.rowCount) throw stale();
    return {saved:true,proposalId:input.proposalId};
  }
}
/** Read-only authority check, shared by catalog, preview and commit. */
export async function requireSharedMealChange(ctx: Context, shop: {shop_id:string;revision:number;authority_epoch:number},
  proposalId:string, occurrenceId:string, baseMealRevision:number|null, meal:unknown) {
  const proposal = (await ctx.db.query(`SELECT c.body,c.original_meal,c.actor_id,c.grant_revision FROM ritc.shared_meal_change c
    LEFT JOIN ritc.meal_planner p USING(household_id,shop_id,authority_epoch)
    JOIN ritc.member a ON a.household_id=c.household_id AND a.member_id=c.actor_id AND a.state='active' AND a.kind='adult'
    WHERE c.household_id=$1 AND c.shop_id=$2 AND c.proposal_id=$3 AND c.occurrence_id=$4 AND c.shop_revision=$5
    AND c.authority_epoch=$6 AND c.base_meal_revision IS NOT DISTINCT FROM $7 AND c.state='pending'
    AND ritc.shared_content_visible(c.household_id,$8,c.actor_id,'mealChange',c.moderation_id,1,1)
    AND ((p.planner_id=c.actor_id AND p.revision=c.grant_revision)
      OR (c.base_meal_revision IS NULL AND c.actor_id=$8 AND c.grant_revision=COALESCE(p.revision,0)))`,
    [ctx.householdId,shop.shop_id,proposalId,occurrenceId,shop.revision,shop.authority_epoch,baseMealRevision,ctx.member.member_id])).rows[0];
  if (!proposal || digest(proposal.body.meal) !== digest(meal)) throw stale();
  reviewSharedWording(...proposalWording(proposal.body.reason,proposal.body.meal));
  if(baseMealRevision===null) await requireApprovedSharedIdea(ctx,shop.shop_id,shop.authority_epoch,proposal.grant_revision,
    proposal.actor_id,proposal.body.approvedIdeaId,proposal.body.approvedIdeaRevision,meal);
  else await checkIngredientChange(ctx,sharedMealSchema.parse(proposal.original_meal),proposal.body.meal,proposal.body.preferenceReview);
}
/** Consumption remains exclusively inside the successful shop.patch transaction. */
export async function consumeSharedMealChange(ctx:Context,shop:{shop_id:string;revision:number;authority_epoch:number},
 proposalId:string,occurrenceId:string,baseMealRevision:number|null,meal:unknown) {
  await requireSharedMealChange(ctx,shop,proposalId,occurrenceId,baseMealRevision,meal);
  await ctx.db.query("UPDATE ritc.shared_meal_change SET state='applied' WHERE household_id=$1 AND shop_id=$2 AND proposal_id=$3",[ctx.householdId,shop.shop_id,proposalId]);
}
