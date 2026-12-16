import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';

const today=Date.now();
const dayAfter=offset=>new Date(today+offset*86400000).toISOString().slice(0,10);
const days=[0,1,3].map(dayAfter);
const expiry=()=>new Date(Date.now()+167*3600000).toISOString().replace(/\.\d+Z$/,'Z');
const meal=(title,day,extra={})=>({title,day,portions:3,kind:'dinner',protected:false,...extra});
const identity=({id,roundId})=>({id,roundId});
const cleared={withdrawn:true,occurrence_ids:null,source_revisions:null,days:null,shopper_days:null,proposal:null,approved:false};

export function dinnerAgreementTests({fixture,request,ok,admin,runtime,subscriptions}){
  async function prepared(){
    const f=await fixture(),planner=await f.otherMember();
    const path=f.shopPath+'/dinner-agreement';
    const read=(actor=f.owner)=>request(actor,path);
    const post=(actor,body)=>request(actor,path,'POST',body);
    const advertised=async actor=>ok(await request(actor,f.base+'/bootstrap')).capabilities.includes('dinner_agreement');
    const grant=async plannerId=>{
      const {authorityEpoch,grantRevision}=ok(await request(f.owner,f.shopPath+'/meal-plan'));
      ok(await request(f.owner,f.shopPath+'/meal-plan/planner','PUT',{authorityEpoch,grantRevision,plannerId}));
    };
    const edit=async(occurrenceId,value)=>{
      const {shopRevision,authorityEpoch,quote,lines,meals}=ok(await request(f.owner,f.shopPath));
      const baseMealRevision=meals.find(m=>m.occurrenceId===occurrenceId)?.revision??null;
      ok(await request(f.owner,f.base+'/commands','POST',{v:1,kind:'shop.patch',shopId:f.shopId,
        clientKey:randomUUID(),replayWindow:f.owner.window,base:{shopRevision,authorityEpoch},
        body:{quote,lines,mealEdit:{occurrenceId,baseMealRevision,meal:value}}}));
    };
    assert(!await advertised(f.owner));
    assert.equal((await read()).data.error.code,'membership_inactive');
    const subscription=await f.paid();
    assert(await advertised(f.owner));
    assert.equal(ok(await read()).plannerAdult,null);
    await f.seats([f.owner.id,planner.id]);
    assert.equal(ok(await read()).plannerAdult,null);
    assert.equal((await read(planner)).status,404);
    assert(!await advertised(planner));
    await grant(planner.id);
    assert(await advertised(planner));
    const bean=randomUUID(),rice=randomUUID(),other=randomUUID(),lunch=randomUUID();
    await edit(bean,meal('Sopa de frijol',days[0],{protected:true}));
    await edit(rice,meal('Arroz',null));
    await edit(other,meal('Unselected dinner',days[1]));
    await edit(lunch,meal('Private lunch',days[2],{kind:'lunch'}));
    const shortlist=async()=>{
      const {shopRevision,authorityEpoch,grantRevision,pairRevision}=ok(await read());
      return {action:'shortlist',id:randomUUID(),plannerId:planner.id,shopRevision,authorityEpoch,grantRevision,pairRevision,
        occurrenceIds:[bean,rice],days,shopperDays:[days[0]],expiresAt:expiry()};
    };
    const start=async()=>ok(await post(f.owner,await shortlist())).agreement;
    const respond=(agreement)=>({action:'propose',...identity(agreement),proposal:[
      {day:days[0],occurrenceId:bean,cookId:f.owner.id},
      {day:days[1],occurrenceId:rice,cookId:planner.id},
      {day:days[2],fallback:'noCook'},
    ]});
    const stored=async id=>(await admin.query(`SELECT withdrawn,occurrence_ids,source_revisions,days,shopper_days,proposal,approved
      FROM ritc.dinner_agreement WHERE household_id=$1 AND shop_id=$2 AND agreement_id=$3`,[f.h,f.shopId,id])).rows[0];
    return {...f,path,read,post,grant,advertised,edit,shortlist,start,respond,stored,subscription,planner,bean,rice,other,lunch};
  }

  test('dinner agreement shares only selected dinners and the proposed cooks and fallback, with separate shopper approval',async()=>{
    const f=await prepared(),before=ok(await request(f.owner,f.shopPath));
    const page=ok(await f.read());
    assert.equal(page.memberId,f.owner.id);
    assert.equal(page.phase,'draft');
    assert.deepEqual(page.shopperAdult,{id:f.owner.id,label:'Adult'});
    assert.deepEqual(page.plannerAdult,{id:f.planner.id,label:'Other adult'});
    assert.equal(page.dinners.find(d=>d.id===f.bean).fixedDay,true);
    assert.equal(page.dinners.find(d=>d.id===f.rice).day,null);
    assert.equal(page.dinners.length,3);
    assert.deepEqual(ok(await f.read(f.planner)).dinners,[]);
    const input=await f.shortlist();
    const [first,second]=await Promise.all([f.post(f.owner,input),f.post(f.owner,input)]);
    const current=ok(first).agreement;
    assert.deepEqual(ok(second).agreement,current);
    assert.equal(current.proposal,null);
    assert.equal(current.approved,false);
    const incoming=ok(await f.read(f.planner));
    assert.equal(incoming.memberId,f.planner.id);
    assert.equal(incoming.shopper,false);
    assert.deepEqual(incoming.agreement,current);
    assert.deepEqual(incoming.dinners.map(d=>d.id),[f.bean,f.rice]);
    assert.doesNotMatch(JSON.stringify(incoming),/Unselected|Private lunch|portions|Fictional line|quote|planning|billing|veto/);
    const reply=f.respond(current),approve={...reply,action:'approve'};
    assert.equal((await f.post(f.owner,reply)).status,404);
    assert.equal((await f.post(f.planner,approve)).status,404);
    assert.equal((await f.post(f.owner,approve)).status,409);
    for(const result of await Promise.all([f.post(f.planner,reply),f.post(f.planner,reply)])){
      const received=ok(result).agreement;
      assert.deepEqual(received.proposal,reply.proposal);
      assert.equal(received.approved,false);
    }
    assert.deepEqual(ok(await f.read()).agreement.proposal,reply.proposal);
    const changed=structuredClone(approve);
    changed.proposal[2].fallback='leftovers';
    assert.equal((await f.post(f.owner,changed)).status,409);
    for(const result of await Promise.all([f.post(f.owner,approve),f.post(f.owner,approve)]))
      assert.equal(ok(result).agreement.approved,true);
    assert.equal(ok(await f.post(f.planner,reply)).agreement.approved,true);
    assert.deepEqual(ok(await request(f.owner,f.shopPath)),before);
    const withdraw={action:'withdraw',...identity(current)};
    for(const actor of [f.planner,f.planner,f.owner])assert.equal(ok(await f.post(actor,withdraw)).agreement,null);
    assert.deepEqual(ok(await f.read(f.planner)).dinners,[]);
    assert.deepEqual(await f.stored(current.id),cleared);
    for(const [actor,payload] of [[f.owner,input],[f.planner,reply],[f.owner,approve]])
      assert.equal((await f.post(actor,payload)).status,409);
  });

  test('dinner agreement refuses private annotations, stale shortlists, non-dinners, reassigned protected meals and invented cook claims',async()=>{
    const f=await prepared(),input=await f.shortlist();
    assert.equal((await f.post(f.planner,input)).status,404);
    for(const key of ['shopRevision','grantRevision','authorityEpoch','pairRevision'])
      assert.equal((await f.post(f.owner,{...input,[key]:input[key]+1})).status,409);
    for(const extra of [{plannerId:randomUUID()},{occurrenceIds:[f.lunch]},{occurrenceIds:[randomUUID()]}])
      assert.equal((await f.post(f.owner,{...input,...extra})).status,404);
    for(const extra of [{occurrenceIds:[f.bean,f.bean]},{days:[days[1]],shopperDays:[]},{days:[days[0],days[0]]},
      {days:[days[0],dayAfter(7)]},{days:[]},{shopperDays:[dayAfter(4)]},{expiresAt:new Date(0).toISOString()},
      {expiresAt:days[2]+'T09:59:59Z'},
      {expiresAt:new Date(Date.now()+193*3600000).toISOString()},{votes:[]},{occurrenceIds:[]}]){
      assert.equal((await f.post(f.owner,{...input,...extra})).status,422);
    }
    const current=ok(await f.post(f.owner,input)).agreement;
    const reply=f.respond(current),[a,b,c]=reply.proposal;
    for(const extra of [{id:randomUUID()},{shopperDays:[]},{occurrenceIds:[f.rice]}])
      assert.equal((await f.post(f.owner,{...input,...extra})).status,409);
    for(const proposal of [[a,b],[a,b,{day:b.day,fallback:'leftovers'}],[a,b,{...c,fallback:'secret'}],
      [a,b,{...c,cookId:f.planner.id}],[a,{...b,occurrenceId:f.other},c],[a,{...b,cookId:f.owner.id},c],
      [a,{...b,cookId:randomUUID()},c],[a,{...b,occurrenceId:f.bean},c],
      [{...a,day:b.day},{...b,day:a.day},c],[a,{...b,veto:true},c],[a,{...b,fallback:'noCook'},c]]){
      assert.equal((await f.post(f.planner,{...reply,proposal})).status,422);
    }
    for(const field of ['veto','votes','availableDays','reason']){
      const result=await f.post(f.planner,{...reply,[field]:'private answer'});
      assert.equal(result.status,422);
      assert(!JSON.stringify(result).includes('private answer'));
    }
    assert.equal((await f.stored(current.id)).proposal,null);
    const proposals=[reply,{...reply,proposal:days.map(day=>({day,fallback:'leftovers'}))}];
    const results=await Promise.all(proposals.map(p=>f.post(f.planner,p)));
    assert.deepEqual(results.map(r=>r.status).sort(),[200,409]);
    assert.deepEqual(ok(await f.read()).agreement.proposal,proposals[results.findIndex(r=>r.status===200)].proposal);
  });

  test('dinner agreement admits a single competing shortlist and suppresses unsafe or blocked source titles',async()=>{
    const f=await prepared(),third=await f.otherMember();
    const unsafe=randomUUID(),blocked=randomUUID();
    for(const [id,title] of [[unsafe,'Te voy a matar'],[blocked,'Blocked dinner']]){
      await admin.query(`INSERT INTO ritc.shared_meal_revision(household_id,shop_id,occurrence_id,revision,actor_id,meal)
        VALUES($1,$2,$3,1,$4,$5)`,[f.h,f.shopId,id,third.id,meal(title,days[0])]);
    }
    const page=ok(await f.read());
    assert(!page.dinners.some(d=>d.id===unsafe));
    assert(page.dinners.some(d=>d.id===blocked));
    const input=await f.shortlist();
    assert.equal((await f.post(f.owner,{...input,occurrenceIds:[unsafe]})).status,404);
    const competing=[{...input,occurrenceIds:[blocked]},{...input,id:randomUUID(),occurrenceIds:[blocked,f.rice]}];
    const results=await Promise.all(competing.map(list=>f.post(f.owner,list)));
    assert.deepEqual(results.map(r=>r.status).sort(),[200,409]);
    const current=ok(await f.read(f.planner)).agreement;
    assert.equal(current.id,competing[results.findIndex(r=>r.status===200)].id);
    await admin.query('INSERT INTO ritc.moderation_block(household_id,viewer_id,author_id) VALUES($1,$2,$3)',[f.h,f.planner.id,third.id]);
    assert.equal(ok(await f.read(f.planner)).agreement,null);
    assert.deepEqual(await f.stored(current.id),cleared);
    assert(!ok(await f.read()).dinners.some(d=>d.id===blocked));
  });

  test('dinner agreement rechecks the enrolled workspace, current grant, named pair, paid status and authority before replay',async()=>{
    const f=await prepared(),third=await f.otherMember(),ask=await f.shortlist();
    assert.equal((await f.read(third)).data.error.code,'membership_inactive');
    assert.equal((await request(f.planner,f.path,'GET',undefined,{'X-View-Grant-ID':randomUUID()})).status,404);
    const current=ok(await f.post(f.owner,ask)).agreement,reply=f.respond(current);
    ok(await f.post(f.planner,reply));
    await f.grant(null);
    assert.equal((await f.read(f.planner)).status,404);
    assert.equal(ok(await f.read()).plannerAdult,null);
    assert.deepEqual(await f.stored(current.id),cleared);
    await f.grant(f.planner.id);
    assert.equal((await f.post(f.owner,ask)).status,409);
    const next=await f.start(),late=f.respond(next);
    await f.seats([f.owner.id,third.id]);
    assert.equal(await f.stored(next.id),undefined);
    assert.equal((await f.read(f.planner)).data.error.code,'membership_inactive');
    assert.equal((await f.read(third)).status,404);
    await f.seats([f.owner.id,f.planner.id]);
    const replacement=ok(await f.post(f.owner,{...await f.shortlist(),id:next.id})).agreement;
    assert.notEqual(replacement.roundId,next.roundId);
    assert.equal((await f.post(f.planner,late)).status,409);
    assert.equal((await f.post(f.owner,{action:'withdraw',...identity(next)})).status,409);
    assert.equal(ok(await f.read()).agreement.proposal,null);
    await f.transfer(f.owner,f.planner);
    assert.equal((await f.read()).status,404);
    assert.deepEqual(await f.stored(next.id),cleared);
    const other=await prepared(),started=await other.start(),subscription=subscriptions.get(other.subscription);
    subscriptions.set(other.subscription,{...subscription,status:'revoked',signedAt:subscription.signedAt+1});
    assert(!await other.advertised(other.owner));
    assert.deepEqual(await other.stored(started.id),cleared);
    assert.equal((await other.post(other.planner,other.respond(started))).data.error.code,'membership_inactive');
  });

  test('dinner agreement rechecks meal revisions, closes on source erasure, revocation, block and freeze, and survives unrelated edits',async()=>{
    const f=await prepared(),current=await f.start(),reply=f.respond(current);
    ok(await f.post(f.planner,reply));
    ok(await f.post(f.owner,{...reply,action:'approve'}));
    await f.edit(f.other,meal('Another dinner',days[2]));
    assert.equal(ok(await f.read(f.planner)).agreement.approved,true);
    await f.edit(f.rice,meal('Cilantro rice',days[1]));
    assert.deepEqual(await f.stored(current.id),cleared);
    assert.equal((await f.post(f.planner,reply)).status,409);
    for(const [revoke,restore] of [
      ['UPDATE ritc.member SET can_contribute=false WHERE household_id=$1 AND member_id=$2',
       'UPDATE ritc.member SET can_contribute=true WHERE household_id=$1 AND member_id=$2'],
      ['INSERT INTO ritc.moderation_block(household_id,viewer_id,author_id) VALUES($1,$2,$3)',
       'DELETE FROM ritc.moderation_block WHERE household_id=$1 AND viewer_id=$2 AND author_id=$3'],
    ]){
      const next=await f.start(),args=[f.h,f.planner.id,...(revoke.includes('moderation')?[f.owner.id]:[])];
      await admin.query(revoke,args);
      assert.equal((await f.read(f.planner)).status,404);
      assert.equal(ok(await f.read()).plannerAdult,null);
      await admin.query(restore,args);
      assert.deepEqual(await f.stored(next.id),cleared);
      assert.equal(ok(await f.read(f.planner)).agreement,null);
    }
    const frozen=await f.start();
    await admin.query("UPDATE ritc.shop SET phase='frozen' WHERE household_id=$1",[f.h]);
    assert.equal(ok(await f.read()).agreement,null);
    assert.deepEqual(ok(await f.read()).dinners,[]);
    assert(await f.advertised(f.planner));
    assert.deepEqual(await f.stored(frozen.id),cleared);
    await admin.query("UPDATE ritc.shop SET phase='draft' WHERE household_id=$1",[f.h]);
    const latest=await f.start();
    await admin.query('DELETE FROM ritc.shared_meal_revision WHERE household_id=$1 AND occurrence_id=$2',[f.h,f.bean]);
    assert.deepEqual(await f.stored(latest.id),cleared);
  });

  async function changePhase(f,kind){
    const {shopRevision,authorityEpoch}=ok(await request(f.owner,f.shopPath));
    const body=kind==='shop.reportPlaced'?{occurredAt:new Date().toISOString()}:{};
    return ok(await request(f.owner,f.base+'/commands','POST',{v:1,kind,shopId:f.shopId,
      clientKey:randomUUID(),replayWindow:f.owner.window,base:{shopRevision,authorityEpoch},body}));
  }

  test('dinner agreement retains only the approved roster across freeze and placement, with withdrawal available to either adult',async()=>{
    const f=await prepared();
    const shortlist={...await f.shortlist(),occurrenceIds:[f.bean,f.rice,f.other],shopperDays:[days[0],days[1]],
      expiresAt:new Date(Date.now()+191*3600000).toISOString()};
    const current=ok(await f.post(f.owner,shortlist)).agreement;
    const reply=f.respond(current),approval={...reply,action:'approve'};
    ok(await f.post(f.planner,reply));
    ok(await f.post(f.owner,approval));
    for(const [phase,kind] of [['frozen','shop.freeze'],['placed','shop.reportPlaced']]){
      await changePhase(f,kind);
      for(const actor of [f.owner,f.planner]){
        assert(await f.advertised(actor));
        const view=ok(await f.read(actor));
        assert.equal(view.phase,phase);
        assert.deepEqual(view.agreement,{...current,approved:true,proposal:reply.proposal,
          occurrenceIds:[f.bean,f.rice],shopperDays:[days[0]]});
        assert.deepEqual(view.dinners.map(d=>d.id),[f.bean,f.rice]);
        assert(!JSON.stringify(view).includes('Unselected dinner'));
      }
      for(const [actor,command] of [[f.owner,shortlist],[f.planner,reply],[f.owner,approval]])
        assert.equal((await f.post(actor,command)).status,404);
    }
    for(const actor of [f.planner,f.owner]){
      const withdrawn=ok(await f.post(actor,{action:'withdraw',...identity(current)}));
      assert.equal(withdrawn.agreement,null);
      assert.deepEqual(withdrawn.dinners,[]);
    }
    assert.deepEqual(await f.stored(current.id),cleared);
  });

  test('dinner agreement keeps a fallback-only roster on placement until permission loss',async()=>{
    const f=await prepared(),current=await f.start();
    const reply={...f.respond(current),proposal:days.map(day=>({day,fallback:'leftovers'}))};
    ok(await f.post(f.planner,reply));
    ok(await f.post(f.owner,{...reply,action:'approve'}));
    await changePhase(f,'shop.reportPlaced');
    const settled=ok(await f.read(f.planner));
    assert.equal(settled.phase,'placed');
    assert.deepEqual(settled.dinners,[]);
    assert.deepEqual(settled.agreement.occurrenceIds,[]);
    assert.deepEqual(settled.agreement.shopperDays,[]);
    assert.deepEqual(settled.agreement.proposal,reply.proposal);
    await f.grant(null);
    assert.equal((await f.read(f.planner)).status,404);
    assert.deepEqual(await f.stored(current.id),cleared);
  });

  test('dinner agreement retires a settled roster when a placed dinner is replaced or a shop closes',async()=>{
    for(const action of ['recover','close']){
      const f=await prepared(),current=await f.start(),reply=f.respond(current);
      ok(await f.post(f.planner,reply));
      ok(await f.post(f.owner,{...reply,action:'approve'}));
      const receipt=await changePhase(f,'shop.reportPlaced');
      assert(ok(await f.read()).agreement.approved);
      if(action==='recover'){
        await admin.query(`INSERT INTO ritc.meal_recovery_revision(household_id,shop_id,recovery_revision,
          operation_id,occurrence_id,source_meal_revision,previous_revision_id,new_revision_id,placed_revision,
          authority_epoch,supply_revision,pantry_revision,actor_id,created_at,current_meal,intent,decision_digest,need_ids)
          SELECT s.household_id,s.shop_id,1,$3,m.occurrence_id,m.revision,$5,$6,s.placed_revision,
            s.authority_epoch,0,0,s.shopper_id,now(),$7,'{}',repeat('a',64),'{}'
          FROM ritc.shop s JOIN ritc.shared_meal_revision m USING(household_id,shop_id)
          WHERE s.household_id=$1 AND s.shop_id=$2 AND m.occurrence_id=$4`,
          [f.h,f.shopId,receipt.operationId,f.rice,randomUUID(),randomUUID(),meal('Revised dinner',days[1])]);
        assert.equal(ok(await f.read()).agreement,null);
      }else{
        await admin.query("UPDATE ritc.shop SET phase='closed' WHERE household_id=$1",[f.h]);
        assert.equal((await f.read()).status,404);
      }
      assert.deepEqual(await f.stored(current.id),cleared);
    }
  });

  test('dinner agreement RLS and SQL grants isolate the pair and bounded maintenance removes expired facts',async()=>{
    const f=await prepared(),third=await f.otherMember(),current=await f.start();
    const db=await runtime.connect();
    const count=async(h,viewer)=>{
      await db.query("SELECT set_config('app.household_id',$1,true),set_config('app.content_viewer',$2,true)",[h,viewer]);
      return (await db.query('SELECT agreement_id FROM ritc.dinner_agreement WHERE household_id=$1',[f.h])).rowCount;
    };
    try{
      await db.query('BEGIN');
      const flags=(await db.query("SELECT relrowsecurity,relforcerowsecurity FROM pg_class WHERE oid='ritc.dinner_agreement'::regclass")).rows[0];
      assert(flags.relrowsecurity&&flags.relforcerowsecurity);
      assert.equal(await count(f.h,third.id),0);
      assert.equal(await count(randomUUID(),f.owner.id),0);
      assert.equal(await count(f.h,f.planner.id),1);
      assert.equal(await count(f.h,f.owner.id),1);
      await assert.rejects(db.query("UPDATE ritc.dinner_agreement SET proposal=$2 WHERE household_id=$1",[f.h,JSON.stringify(f.respond(current).proposal)]),e=>e.code==='42501');
      await db.query('ROLLBACK');
      await admin.query("UPDATE ritc.dinner_agreement SET created_at=now()-interval '2 hours',expires_at=now()-interval '1 second' WHERE household_id=$1",[f.h]);
      await db.query('BEGIN');
      assert.equal(await count(f.h,f.planner.id),0);
      await db.query('ROLLBACK');
      assert.equal(ok(await f.read()).agreement,null);
      assert.equal((await f.post(f.planner,f.respond(current))).status,409);
      await admin.query('SELECT * FROM ritc.maintenance_prepare_auth(100)');
      assert.equal(await f.stored(current.id),undefined);
    }finally{
      await db.query('ROLLBACK');db.release();
    }
  });
}
