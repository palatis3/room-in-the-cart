import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';

export async function seedApprovedDinner(admin, {h, shopId, owner}, planner) {
  const id = randomUUID(), dinner = randomUUID(), day = '2026-12-16';
  const proposal = [{day, occurrenceId:dinner, cookId:planner.id}];
  await admin.query(`INSERT INTO ritc.dinner_agreement
    (household_id,shop_id,shopper_id,planner_id,agreement_id,shop_revision,authority_epoch,grant_revision,pair_revision,
     created_at,expires_at,occurrence_ids,source_revisions,days,shopper_days,proposal,approved)
    VALUES($1,$2,$3,$4,$5,1,1,1,1,now(),now()+interval '1 day',$6,'{1}',$7,'{}',$8,true)`,
    [h,shopId,owner.id,planner.id,id,[dinner],[day],JSON.stringify(proposal)]);
  return async (db, retired) => {
    const agreement=(await db.query(`SELECT occurrence_ids,proposal,withdrawn,approved FROM ritc.dinner_agreement
      WHERE household_id=$1 AND shop_id=$2 AND agreement_id=$3`,[h,shopId,id])).rows[0];
    assert.deepEqual(agreement,retired
      ? {occurrence_ids:null,proposal:null,withdrawn:true,approved:false}
      : {occurrence_ids:[dinner],proposal,withdrawn:false,approved:true});
  };
}

// Distinct from the adults whose erasures are replayed in the signed restore test.
export async function restoredMealPermissions(admin, family, recipient) {
  const {h, shopId, owner} = family;
  const target = randomUUID(), invite = randomUUID(), question = randomUUID(), step = randomUUID();
  const itemCheck = randomUUID(), common = [h, shopId, owner.id];
  await admin.query('INSERT INTO ritc.billing_account(household_id,purchaser_id,app_account_token) VALUES($1,$2,$3)', [h,owner.id,randomUUID()]);
  await admin.query("INSERT INTO ritc.billing_state(household_id,purchaser_id,subscription,verified_at) VALUES($1,$2,'{}',now())", [h,owner.id]);
  await admin.query("INSERT INTO ritc.billing_seat VALUES($1,1,$2,'Shopper'),($1,2,$3,'Planner')", [h,owner.id,recipient.id]);
  const checkDinner = await seedApprovedDinner(admin, family, recipient);
  await admin.query(`INSERT INTO ritc.adult_check(household_id,shop_id,shopper_id,recipient_id,source_id,check_id,
    kind,step_text,step_sender,shop_revision,authority_epoch,pair_revision,created_at,expires_at,answer,answered_at)
    VALUES($1,$2,$3,$4,$5,$6,'attendance',NULL,NULL,1,1,1,now(),now()+interval '1 day','home',now()),
          ($1,$2,$3,$4,$5,$7,'cookStep','Rinse rice',$3,1,1,1,now(),now()+interval '1 day','accepted',now())`,
    [...common,recipient.id,target,question,step]);
  await admin.query(`INSERT INTO ritc.home_item_check(household_id,shop_id,shopper_id,recipient_id,check_id,
    authority_epoch,item,asked_at,expires_at,answer,quantity,answered_at,decision)
    VALUES($1,$2,$3,$4,$5,1,'Rice',now(),now()+interval '2 hours','low',1,now(),'buy')`,
    [...common,recipient.id,itemCheck]);
  await admin.query(`INSERT INTO ritc.invite(household_id,invite_id,token_hash,kind,created_by,expires_at,
    dinner_shop_id,dinner_occurrence_id,dinner_authority_epoch)
    VALUES($1,$4,repeat('d',64),'adult_contributor',$3,now()+interval '1 day',$2,$5,1)`, [...common,invite,target]);
  const next=randomUUID(), receipt=randomUUID();
  for (const complete of [false,true]) {
    const day=complete?'2026-11-30':'2026-11-23';
    await admin.query(`INSERT INTO ritc.shared_repeat_week(household_id,shop_id,actor_id,week_start,plan_id,
      authority_epoch,grant_revision,request_digest,steps,receipts)
      VALUES($1,$2,$3,$4,$5,1,1,repeat('a',64),$6,$7)`, [...common,day,randomUUID(),
      JSON.stringify([{targetId:next},...(complete?[]:[{targetId:target}])]),{[next]:receipt}]);
    await admin.query(`INSERT INTO ritc.saved_week_change(household_id,shop_id,actor_id,week_start,plan_id,
      authority_epoch,grant_revision,initial_revision,review_digest,steps,receipts)
      VALUES($1,$2,$3,$4,$5,1,1,1,repeat('a',64),$6,$7)`, [...common,day,randomUUID(),
      JSON.stringify([{id:next},...(complete?[]:[{id:target}])]),JSON.stringify([receipt])]);
  }

  return async (db, retired) => {
    await checkDinner(db,retired);
    const checks=(await db.query(`SELECT check_id,withdrawn,answer,step_text FROM ritc.adult_check
      WHERE household_id=$1 ORDER BY kind`,[h])).rows;
    assert.deepEqual(checks,[
      {check_id:question,withdrawn:retired,answer:retired?null:'home',step_text:null},
      {check_id:step,withdrawn:retired,answer:retired?null:'accepted',step_text:retired?null:'Rinse rice'}
    ]);
    const item=(await db.query(`SELECT item,answer,quantity,answered_at IS NOT NULL AS answered,decision
      FROM ritc.home_item_check WHERE household_id=$1 AND check_id=$2`,[h,itemCheck])).rows[0];
    assert.deepEqual(item,retired
      ? {item:null,answer:null,quantity:null,answered:false,decision:null}
      : {item:'Rice',answer:'low',quantity:1,answered:true,decision:'buy'});
    const invitation=(await db.query('SELECT revoked_at IS NOT NULL AS retired FROM ritc.invite WHERE invite_id=$1',[invite])).rows[0];
    assert.equal(invitation.retired,retired);
    for (const table of ['shared_repeat_week','saved_week_change']) {
      const plans=(await db.query(`SELECT stopped,receipts FROM ritc.${table} WHERE household_id=$1 ORDER BY week_start`,[h])).rows;
      assert.deepEqual(plans.map(p=>p.stopped),[retired,false]);
      for(const plan of plans) assert.deepEqual(Object.values(plan.receipts),[receipt]);
    }
    assert.equal((await db.query('SELECT count(*)::int AS n FROM ritc.billing_seat WHERE household_id=$1',[h])).rows[0].n,2);
  };
}
