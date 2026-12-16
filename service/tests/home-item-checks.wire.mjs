import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';

export function homeItemCheckTests({fixture,request,ok,admin,repository}){
  const safety={'X-Shared-Content-Safety':'1'};
  async function setup(t){
    const {sharedContentSafety,moderationRetentionDays}=repository.options;
    Object.assign(repository.options,{sharedContentSafety:true,moderationRetentionDays:2});
    t.after(()=>Object.assign(repository.options,{sharedContentSafety,moderationRetentionDays}));
    const f=await fixture(),peer=await f.otherMember(),path=f.shopPath+'/home-item-checks';
    const headers={...safety,'X-Shop-ID':f.shopId};
    const read=actor=>request(actor,path,'GET',undefined,headers);
    const post=(actor,data)=>request(actor,path,'POST',data,headers);
    const page=ok(await read(f.owner));
    const ask={action:'ask',id:randomUUID(),authorityEpoch:page.authorityEpoch,recipientId:peer.id,
      recipientLabel:'Other adult',reviewed:true,item:'Tomates',validUntil:page.validUntil};
    return {...f,peer,page,ask,path,read,post};
  }
  test('Free home checks limit the private question to one adult, reject repeats and keep the shopper decision separate',async t=>{
    const f=await setup(t),third=await f.otherMember();
    const before=ok(await request(f.owner,f.shopPath));
    const caps=ok(await request(f.peer,f.base+'/bootstrap','GET',undefined,safety)).capabilities;
    assert(caps.includes('home_item_checks'));assert(!caps.includes('adult_checks'));
    assert.equal((await request(f.peer,f.path)).status,404);
    assert.equal((await f.post(f.peer,f.ask)).status,404);
    for(const extra of [{reviewed:false},{budget:300},{item:'bad\ntext'},{item:'Te voy a matar'}])
      assert.equal((await f.post(f.owner,{...f.ask,...extra})).status,422);
    assert.equal((await f.post(f.owner,{...f.ask,recipientId:randomUUID()})).status,404);
    assert.equal((await f.post(f.owner,{...f.ask,recipientLabel:'Changed'})).status,409);
    assert.equal((await f.post(f.owner,{...f.ask,validUntil:new Date(0).toISOString()})).status,409);
    for(const r of await Promise.all([f.post(f.owner,f.ask),f.post(f.owner,f.ask)]))assert.equal(ok(r).checks.length,1);
    assert.equal((await f.post(f.owner,{...f.ask,item:'TOMATES',id:randomUUID()})).status,409);
    const pending=ok(await f.read(f.peer));
    assert.deepEqual(pending.recipients,[]);assert.equal(pending.checks[0].item,'Tomates');
    assert.equal(Date.parse(pending.checks[0].expiresAt)-Date.parse(pending.checks[0].askedAt),7200000);
    assert(!JSON.stringify(pending).includes('Fictional line'));
    assert.deepEqual(ok(await f.read(third)).checks,[]);
    const reply={action:'answer',id:f.ask.id,answer:'low',count:0};
    for(const actor of [third,f.owner])assert.equal((await f.post(actor,reply)).status,404);
    for(const count of [-1,0.5,10000])assert.equal((await f.post(f.peer,{...reply,count})).status,422);
    const replies=await Promise.all([f.post(f.peer,reply),f.post(f.peer,{...reply,answer:'unsure'})]);
    assert.deepEqual(replies.map(r=>r.status).sort(),[200,409]);
    const answer=ok(await f.read(f.owner)).checks[0];
    assert.equal(answer.count,0);assert(answer.answeredAt);
    ok(await f.post(f.peer,{...reply,answer:answer.answer}));
    const decide={action:'decide',id:f.ask.id,decision:'skip',answer:answer.answer,answeredAt:answer.answeredAt};
    assert.equal((await f.post(f.peer,decide)).status,404);
    assert.equal((await f.post(f.owner,{...decide,answeredAt:new Date(0).toISOString()})).status,409);
    assert.equal(ok(await f.post(f.owner,decide)).checks[0].decision,'skip');
    assert.equal(ok(await f.read(f.peer)).checks[0].decision,undefined);
    assert.deepEqual(ok(await request(f.owner,f.shopPath)),before);
    ok(await f.post(f.peer,{action:'withdraw',id:f.ask.id}));
    assert.equal((await f.post(f.owner,f.ask)).status,409);
    assert.deepEqual(ok(await f.read(f.owner)).checks,[]);
  });
  test('Free home checks expire and never reappear after a block, contribution revocation or shopper transfer',async t=>{
    const f=await setup(t);
    ok(await f.post(f.owner,f.ask));
    await admin.query("UPDATE ritc.home_item_check SET asked_at=now()-interval '2 hours',expires_at=now()-interval '1 second' WHERE check_id=$1",[f.ask.id]);
    assert.deepEqual(ok(await f.read(f.peer)).checks,[]);
    assert.equal((await f.post(f.peer,{action:'answer',id:f.ask.id,answer:'enough'})).status,404);
    const second={...f.ask,id:randomUUID()};
    ok(await f.post(f.owner,second));
    const block={action:'block',clientKey:randomUUID(),source:{id:second.id,revision:1,kind:'homeItem',field:'item'}};
    ok(await request(f.peer,f.base+'/moderation/actions','POST',block,safety));
    assert.deepEqual(ok(await f.read(f.owner)).recipients,[]);
    await admin.query('DELETE FROM ritc.moderation_block WHERE household_id=$1',[f.h]);
    assert.deepEqual(ok(await f.read(f.peer)).checks,[]);
    const third={...f.ask,id:randomUUID()};
    ok(await f.post(f.owner,third));
    for(const value of [false,true])await admin.query('UPDATE ritc.member SET can_contribute=$1 WHERE member_id=$2',[value,f.peer.id]);
    assert.deepEqual(ok(await f.read(f.peer)).checks,[]);
    ok(await f.post(f.owner,{...f.ask,id:randomUUID()}));
    await f.transfer(f.owner,f.peer);
    assert.deepEqual(ok(await f.read(f.peer)).checks,[]);
    assert.equal((await admin.query('SELECT FROM ritc.home_item_check WHERE household_id=$1 AND item IS NOT NULL',[f.h])).rowCount,0);
  });
  test('Free home checks allow only the addressed adult to report the reviewed wording',async t=>{
    const f=await setup(t),third=await f.otherMember(),other=await f.shop();
    ok(await f.post(f.owner,f.ask));
    assert.equal((await request(f.peer,f.path,'GET',undefined,{...safety,'X-Shop-ID':other})).status,404);
    const source={id:f.ask.id,revision:1,kind:'homeItem',field:'item'};
    const report={action:'report',clientKey:randomUUID(),source,reason:'other',text:f.ask.item};
    const submit=(actor,body)=>request(actor,f.base+'/moderation/actions','POST',body,{...safety,'X-Shop-ID':f.shopId});
    assert.equal((await submit(f.owner,report)).status,404);
    assert.equal((await submit(third,report)).status,404);
    assert.equal((await submit(f.peer,{...report,text:'Unrelated item'})).status,409);
    const receipt=ok(await submit(f.peer,report));
    await admin.query("SELECT ritc.moderation_resolve($1,'remove')",[receipt.receiptId]);
    assert.deepEqual(ok(await f.read(f.peer)).checks,[]);
    assert.deepEqual(ok(await f.read(f.owner)).checks,[]);
    assert.equal((await f.post(f.peer,{action:'answer',id:f.ask.id,answer:'enough'})).status,404);
  });
  test('Free home checks stop at checkout without changing stock or reopening after a freeze',async t=>{
    const f=await setup(t);
    ok(await f.post(f.owner,f.ask));
    const answered=ok(await f.post(f.peer,{action:'answer',id:f.ask.id,answer:'enough'})).checks[0];
    assert.equal(answered.count,null);
    const command=async kind=>{
      const current=ok(await request(f.owner,f.shopPath));
      ok(await request(f.owner,f.base+'/commands','POST',{v:1,kind,shopId:f.shopId,clientKey:randomUUID(),
        replayWindow:f.owner.window,base:{shopRevision:current.shopRevision,authorityEpoch:current.authorityEpoch},body:{}}));
    };
    await command('shop.freeze');
    assert.equal((await f.read(f.peer)).status,404);
    await command('shop.reopen');
    assert.deepEqual(ok(await f.read(f.owner)).checks,[]);
    assert.equal((await f.post(f.owner,f.ask)).status,409);
    assert.equal((await admin.query('SELECT item FROM ritc.home_item_check WHERE check_id=$1',[f.ask.id])).rows[0].item,null);
  });
  test('Free home checks count withdrawals toward 24 but start fresh under a new shopper',async t=>{
    const f=await setup(t);
    for(let i=0;i<24;i++){
      const id=randomUUID();
      ok(await f.post(f.owner,{...f.ask,id,item:'Grocery '+i}));
      if(i===0)ok(await f.post(f.owner,{action:'withdraw',id}));
    }
    assert.equal(ok(await f.read(f.owner)).checks.length,23);
    assert.equal((await f.post(f.owner,f.ask)).status,409);
    await f.transfer(f.owner,f.peer);
    const fresh=ok(await f.read(f.peer));
    assert.notEqual(fresh.authorityEpoch,f.page.authorityEpoch);
    assert.deepEqual(fresh.checks,[]);
    const ask={...f.ask,authorityEpoch:fresh.authorityEpoch,validUntil:fresh.validUntil,
      recipientId:f.owner.id,recipientLabel:fresh.recipients.find(r=>r.id===f.owner.id).label};
    assert.equal(ok(await f.post(f.peer,ask)).checks.length,1);
  });
}
