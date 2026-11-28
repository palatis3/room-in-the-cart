import test from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes,randomUUID,createHmac} from 'node:crypto';
import pg from 'pg';
import {SupabaseSessionVerifier} from '../dist/auth.js';
import {tokenHash} from '../dist/database.js';
import {HouseholdRepository} from '../dist/repository.js';
import {createHTTPServer} from '../dist/http.js';
import {migrate} from '../scripts/migrate.mjs';
import {renewalContact,requireRenewalCheckout} from '../dist/billing/renewal-contact.js';
import {maintainRenewalNotices} from '../dist/billing/renewal-worker.js';
import {day} from '../dist/billing/renewal-facts.js';
import {BillingService} from '../dist/billing/service.js';

test('verified payer enrollment and renewal delivery under real app/worker database roles',async t=>{
  const controlURL=new URL(process.env.TEST_ADMIN_DATABASE_URL);
  assert.ok(['localhost','127.0.0.1','[::1]'].includes(controlURL.hostname)&&controlURL.pathname.startsWith('/ritc_'));
  const dbname='ritc_renewal_'+randomUUID().replaceAll('-',''),control=new pg.Pool({connectionString:controlURL.href});
  const urlFor=value=>{const u=new URL(value);u.pathname='/'+dbname;return u.href;};
  const adminURL=urlFor(controlURL),admin=new pg.Pool({connectionString:adminURL}),
    app=new pg.Pool({connectionString:urlFor(process.env.TEST_DATABASE_URL)}),
    worker=new pg.Pool({connectionString:urlFor(process.env.TEST_WORKER_DATABASE_URL)});
  await control.query('CREATE DATABASE '+dbname);
  const issuer='https://issuer.example.invalid',home=randomUUID(),otherHome=randomUUID();
  const payer={id:randomUUID(),subject:randomUUID(),device:randomUUID(),session:randomUUID(),kind:'adult'};
  const other={id:randomUUID(),subject:randomUUID(),device:randomUUID(),session:randomUUID(),kind:'adult'};
  const sends=[],deliveries=new Map();
  let ambiguous=false;
  const provider={ready:async()=>true,
    send:async(key,to,msg)=>{
      if(!deliveries.has(key))deliveries.set(key,randomUUID());
      sends.push({key,to,...msg});
      if(ambiguous)throw Error('provider reply lost');return deliveries.get(key);
    }};
  const config={mode:'send',provider,checkoutEnabled:true,sandboxHomes:new Set([otherHome])},
    dark={mode:'off',provider:null,checkoutEnabled:false,sandboxHomes:new Set()},checkoutHeld={...config,checkoutEnabled:false};
  let state={environment:'Production',originalTransactionID:'9134',transactionID:'9135',productID:'annual',appAccountToken:'',
    purchasedAt:Date.now()-300*day,signedAt:Date.now()-180*day,expiresAt:Date.now()+6.9*day,graceExpiresAt:null,status:'active',mxAnnual:true};
  state.noticeFacts={date:state.expiresAt,signedAt:state.signedAt,amountMilli:193400,currency:'MXN'};
  const gateway={current:async()=>structuredClone(state),verifyTransaction:async()=>({originalTransactionID:state.originalTransactionID,
    transactionID:state.transactionID,appAccountToken:state.appAccountToken})};
  const billing=new BillingService(gateway);
  async function run(a,fn,h=home){
    const db=await app.connect();
    try{
      await db.query('BEGIN');
      await db.query("SELECT set_config('app.household_id',$1,true),set_config('app.content_viewer',$2,true)",[h,a.id]);
      await db.query('SELECT household_id FROM ritc.household WHERE household_id=$1 FOR UPDATE',[h]);
      const result=await fn({db,householdId:h,deviceId:a.device,member:{member_id:a.id,kind:a.kind},now:new Date()});
      await db.query('COMMIT');return result;
    }catch(e){await db.query('ROLLBACK');throw e;}finally{db.release();}
  }
  const contact=(a,enabled,c=config,h=home,sandbox=false)=>run(a,ctx=>renewalContact(ctx,
    {issuer,subject:a.subject,sessionId:a.session},c,sandbox,enabled),h);
  const work=(c=config)=>maintainRenewalNotices(worker,c,gateway,issuer,'run',AbortSignal.timeout(8000));
  const due=()=>admin.query("UPDATE ritc.renewal_contact SET next_check=now()-interval '1 minute'");
  const records=async()=> (await admin.query('SELECT * FROM ritc.renewal_dispatch ORDER BY edition')).rows;
  try{
    await admin.query('CREATE SCHEMA auth; CREATE TABLE auth.users(id uuid PRIMARY KEY,email text,email_confirmed_at timestamptz); CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid NOT NULL,not_after timestamptz)');
    await migrate(adminURL);
    for(const h of [home,otherHome])await admin.query("INSERT INTO ritc.household(household_id,label) VALUES($1,'Test household')",[h]);
    for(const a of [payer,other]){
      await admin.query("INSERT INTO auth.users VALUES($1,$2,now())",[a.subject,a===payer?'current@example.invalid':'other@example.invalid']);
      await admin.query('INSERT INTO auth.sessions(id,user_id) VALUES($1,$2)',[a.session,a.subject]);
      for(const h of [home,otherHome]){
        await admin.query("INSERT INTO ritc.member(household_id,member_id,issuer,subject,alias,kind,state) VALUES($1,$2,$3,$4,'Adult','adult','active')",[h,a.id,issuer,a.subject]);
        await admin.query("INSERT INTO ritc.device(household_id,device_id,member_id,token_hash,session_id) VALUES($1,$2,$3,repeat('a',32)||replace(($2::uuid)::text,'-',''),$4)",[h,a.device,a.id,a.session]);
      }
    }
    await t.test('explicit provisional contact and isolated no-send Sandbox',async()=>{
      assert.equal((await contact(payer,undefined,dark)).scope,'unavailable');
      assert.equal((await contact(payer,undefined)).dispatchEnabled,false);
      await work();
      assert.equal((await contact(payer,undefined)).enabled,false);
      assert.deepEqual(await contact(payer,true),{scope:'prospective',emailVerified:true,enabled:true,dispatchEnabled:true});
      assert.equal((await contact({...payer,kind:'child'},undefined)).scope,'unavailable');
      const dry={...dark,sandboxHomes:new Set([otherHome])};
      assert.equal((await contact(payer,true,dry,home,true)).scope,'unavailable');
      assert.deepEqual(await contact(payer,true,dry,otherHome,true),{scope:'prospective',emailVerified:true,enabled:true,dispatchEnabled:false,sandboxOnly:true});
      assert.equal((await contact(payer,undefined,config,otherHome,false)).enabled,false);
      assert.equal((await run(other,ctx=>ctx.db.query('SELECT id FROM ritc.renewal_contact'))).rowCount,0);
      assert.equal((await run(other,ctx=>ctx.db.query('DELETE FROM ritc.renewal_contact WHERE purchaser_id=$1',[payer.id]))).rowCount,0);
      await assert.rejects(()=>worker.query('DELETE FROM ritc.renewal_dispatch WHERE false'),{code:'42501'});
      await assert.rejects(()=>app.query('SELECT * FROM ritc.renewal_dispatch'),{code:'42501'});
      await assert.rejects(()=>worker.query('SELECT email FROM auth.users'),{code:'42501'});
      await assert.rejects(()=>app.query('SELECT * FROM ritc.renewal_worker_contact($1,$2)',[randomUUID(),issuer]),{code:'42501'});
    });
    await t.test('only the verified purchaser of the verified series binds; other adults do not inherit',async()=>{
      state.appAccountToken=(await run(payer,ctx=>billing.prepare(ctx))).appAccountToken;
      await run(payer,ctx=>billing.verify(ctx,'test-only'));
      assert.equal((await contact(payer,undefined)).scope,'bound');
      assert.equal((await contact(other,undefined)).scope,'unavailable');
      const rows=await admin.query('SELECT original_id,sandbox_only FROM ritc.renewal_contact ORDER BY sandbox_only');
      assert.deepEqual(rows.rows,[{original_id:'9134',sandbox_only:false},{original_id:null,sandbox_only:true}]);
      const persisted=(await admin.query('SELECT subscription FROM ritc.billing_state')).rows[0].subscription;
      assert.equal(persisted.mxAnnual,true);assert.equal('noticeFacts' in persisted,false);
    });
    await t.test('fresh confirmation, concurrent execution, provider acknowledgment and post-dispatch correction',async()=>{
      assert.equal((await contact(payer,undefined,checkoutHeld)).dispatchEnabled,true);
      await Promise.all([work(checkoutHeld),work(checkoutHeld)]);assert.equal(deliveries.size,1);
      const [first]=await records();
      assert.equal(first.state,'accepted');assert.equal(first.purpose,'reminder');
      assert.ok(sends.every(s=>s.to==='current@example.invalid'&&s.amountMilli===193400));
      await app.query('SELECT ritc.apply_renewal_delivery($1,$2,$3)',[first.id,first.provider_id,'delivered']);
      await due();await work();assert.equal((await records())[0].state,'delivered');
      const originalDate=state.noticeFacts.date;
      state={...state,signedAt:Date.now(),noticeFacts:{...state.noticeFacts,signedAt:Date.now(),date:originalDate+day,amountMilli:205500}};
      await due();await work();assert.equal(deliveries.size,2);
      const [a,b]=await records();assert.equal(b.purpose,'correction');assert.equal(Number(b.amount_milli),205500);
      assert.equal(a.purge_at.getTime(),b.purge_at.getTime());
      await app.query('SELECT ritc.apply_renewal_delivery($1,$2,$3)',[b.id,b.provider_id,'delivered']);
      await app.query('SELECT ritc.apply_renewal_delivery($1,$2,$3)',[b.id,b.provider_id,'accepted']);
      assert.equal((await records())[1].state,'delivered');
      await due();await work();await due();await work();assert.equal(deliveries.size,2);
    });
    await t.test('unknown provider result uses its one stable key only within the guaranteed window',async()=>{
      state.noticeFacts={...state.noticeFacts,signedAt:Date.now(),amountMilli:211000};
      state.signedAt=state.noticeFacts.signedAt;
      ambiguous=true;await due();await work();
      const pending=(await records()).at(-1);assert.equal(pending.state,'attempted');
      assert.equal(deliveries.size,3);
      await due();await work();assert.equal(sends.at(-1).key,pending.id);assert.equal(deliveries.size,3);
      const count=sends.length;
      await admin.query("UPDATE ritc.renewal_dispatch SET first_attempt=now()-interval '25 hours' WHERE id=$1",[pending.id]);
      ambiguous=false;await due();assert.ok((await work()).attention>0);assert.equal(sends.length,count);
    });
    await t.test('a confirmed withdrawal of auto-renew, a late change and an uncertain restoration cannot dispatch',async()=>{
      const old=structuredClone(state),count=sends.length;
      state={...old,noticeFacts:null,autoRenewOff:true};
      await due();await work();assert.equal(sends.length,count);
      state={...old,noticeFacts:{...old.noticeFacts,date:Date.now()+4*day,signedAt:Date.now()}};
      await due();await work();assert.equal(sends.length,count);
      await admin.query('INSERT INTO ritc.renewal_restore_fence VALUES(true,now())');
      state={...old,transactionID:'9140',noticeFacts:{...old.noticeFacts,signedAt:Date.now()}};
      await due();await work();assert.equal(sends.length,count);
      await admin.query('DELETE FROM ritc.renewal_restore_fence');state=old;
    });
    await t.test('signed HTTP provider delivery recovers the lost HTTP acknowledgment without another email',async()=>{
      const entry=(await records()).at(-1),providerID=deliveries.get(entry.id),before=sends.length,key=randomBytes(32);
      const server=createHTTPServer({repository:{pool:app},renewalNotices:{...config,webhook:key}});
      await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
      const url='http://127.0.0.1:'+server.address().port+'/v1/renewal-notices/delivery';
      const raw=JSON.stringify({type:'email.delivered',data:{email_id:providerID,tags:{renewal_dispatch:entry.id}}});
      const id='msg_integration',ts=String(Math.floor(Date.now()/1000));
      const sig=createHmac('sha256',key).update(id+'.'+ts+'.'+raw).digest('base64');
      try{
        const headers={'content-type':'application/json','svix-id':id,'svix-timestamp':ts};
        assert.equal((await fetch(url,{method:'POST',headers,body:raw})).status,401);
        for(let replay=0;replay<2;replay++)assert.equal((await fetch(url,{method:'POST',headers:{...headers,'svix-signature':'v1,'+sig},body:raw})).status,200);
        const current=(await records()).at(-1);
        assert.equal(current.state,'delivered');assert.equal(current.provider_id,providerID);
        await due();await work();assert.equal(sends.length,before);
      }finally{await new Promise(resolve=>server.close(resolve));}
    });
    await t.test('withdrawal and provider address changes require new consent; deletion leaves only anonymous oversight',async()=>{
      const before=sends.length;
      const losses=async()=>Number((await admin.query('SELECT coalesce(sum(count),0) AS n FROM ritc.renewal_route_loss')).rows[0].n);
      const previousLosses=await losses();
      const withdrawSQL='SELECT ritc.withdraw_renewal_contact($1,$2)';
      await assert.rejects(()=>worker.query(withdrawSQL,[home,payer.id]),e=>e.code==='42501');
      await run(other,ctx=>ctx.db.query(withdrawSQL,[home,payer.id]));
      assert.equal((await contact(payer,undefined)).enabled,true);
      assert.equal(await losses(),previousLosses);
      for(const removed of await Promise.all([contact(payer,false,checkoutHeld),contact(payer,false,dark)]))
        assert.equal(removed.enabled,false);
      assert.equal(await losses(),previousLosses+1);
      assert.equal((await work(dark)).attention,previousLosses+1);
      // The next scheduled run must still see withdrawals after yesterday's check.
      await admin.query("UPDATE ritc.renewal_route_loss SET day=day-1 WHERE day=(now() AT TIME ZONE 'UTC')::date");
      await assert.rejects(()=>app.query('SELECT ritc.renewal_housekeeping(false)'),{code:'42501'});
      assert.equal(Number((await worker.query('SELECT ritc.renewal_housekeeping(false) AS lost')).rows[0].lost),previousLosses+1);
      assert.equal((await work(dark)).attention,previousLosses+1);
      const providerUnavailable={ready:async()=>false,send:async()=>assert.fail('Unexpected email while provider is unavailable')};
      assert.equal((await work({...config,provider:providerUnavailable})).attention,previousLosses+2);
      assert.equal((await admin.query('SELECT ready FROM ritc.renewal_worker_health')).rows[0].ready,false);
      await contact(payer,false,checkoutHeld);
      assert.equal(await losses(),previousLosses+1);
      await admin.query("UPDATE ritc.renewal_route_loss SET day=day-1 WHERE day=(now() AT TIME ZONE 'UTC')::date-1");
      assert.equal((await work(dark)).attention,0);
      await work();assert.equal(sends.length,before);
      assert.equal((await contact(payer,true)).enabled,true);
      await admin.query("UPDATE auth.users SET email='different@example.invalid' WHERE id=$1",[payer.subject]);
      await admin.query("UPDATE auth.users SET email='current@example.invalid' WHERE id=$1",[payer.subject]);
      assert.equal((await contact(payer,undefined)).enabled,false);
      assert.equal((await contact(payer,true)).enabled,true);
      await due();await work();assert.equal(sends.length,before);
      const acknowledged=(await records()).at(-1);
      // A late signed complaint for the old route must not redirect or poison a new enrollment.
      await app.query('SELECT ritc.apply_renewal_delivery($1,$2,$3)',[acknowledged.id,acknowledged.provider_id,'failed']);
      await due();await work();assert.equal(sends.length,before);
      await admin.query("UPDATE auth.users SET email='newly-confirmed@example.invalid',email_confirmed_at=clock_timestamp() WHERE id=$1",[payer.subject]);
      await contact(payer,true);
      state={...state,noticeFacts:{...state.noticeFacts,date:Date.now()+6.5*day,signedAt:Date.now()}};
      await due();await work();assert.equal(sends.length,before+1);assert.equal(sends.at(-1).to,'newly-confirmed@example.invalid');
      const replacement=(await records()).at(-1);
      await app.query('SELECT ritc.apply_renewal_delivery($1,$2,$3)',[replacement.id,replacement.provider_id,'failed']);
      assert.equal((await contact(payer,undefined)).enabled,false);
      await assert.rejects(()=>contact(payer,true),e=>e.code==='renewal_notice_unavailable');
      await admin.query("UPDATE ritc.member SET state='revoked' WHERE household_id=$1 AND member_id=$2",[home,payer.id]);
      assert.equal((await records()).length,0);
      assert.equal((await admin.query('SELECT * FROM ritc.renewal_contact WHERE household_id=$1',[home])).rowCount,0);
      assert.ok((await work(dark)).attention>0);
      assert.deepEqual((await admin.query("SELECT column_name FROM information_schema.columns WHERE table_schema='ritc' AND table_name='renewal_route_loss' ORDER BY column_name")).rows.map(r=>r.column_name),['count','day']);
    });
    await t.test('dark cleanup retires provisional contacts and expired history without provider work',async()=>{
      const sandbox={...dark,sandboxHomes:new Set([otherHome])};
      const before=(await work(dark)).attention;
      await contact(other,true,sandbox,otherHome,true);
      assert.equal((await contact(other,false,sandbox,otherHome,true)).enabled,false);
      assert.equal((await work(dark)).attention,before);
      await contact(other,true,sandbox,otherHome,true);
      await admin.query("UPDATE ritc.renewal_contact SET enrolled_at=now()-interval '31 days'");
      await admin.query(`INSERT INTO ritc.renewal_dispatch
        (household_id,purchaser_id,contact_id,original_id,term,edition,purpose,due_at,amount_milli,signed_at,purge_at)
        VALUES($1,$2,$3,'80001','80002',1,'reminder',now()-interval '31 days',85000,now()-interval '38 days',now()-interval '1 day')`,[otherHome,other.id,randomUUID()]);
      await work(dark);assert.equal((await admin.query('SELECT * FROM ritc.renewal_contact')).rowCount,0);
      assert.equal((await records()).length,0);
    });
    // These routines use the same signed status, purchase context and contact methods as HTTP.
    async function renewalFixture(series) {
      const h=randomUUID(),now=Date.now();
      await admin.query("INSERT INTO ritc.household(household_id,label) VALUES($1,'Renewal coverage')",[h]);
      for(const a of [payer,other]){
        await admin.query("INSERT INTO ritc.member(household_id,member_id,issuer,subject,alias,kind,state) VALUES($1,$2,$3,$4,'Adult','adult','active')",[h,a.id,issuer,a.subject]);
        await admin.query("INSERT INTO ritc.device(household_id,device_id,member_id,token_hash,session_id) VALUES($1,$2,$3,$5,$4)",[h,a.device,a.id,a.session,tokenHash(a.device)]);
      }
      let current={...state,environment:'Production',originalTransactionID:series,transactionID:series+'1',
        purchasedAt:now-365*day,signedAt:now-2*day,expiresAt:now+8*day,status:'active',noticeFacts:null,autoRenewOff:true};
      const apple={current:async()=>structuredClone(current),verifyTransaction:async()=>({originalTransactionID:current.originalTransactionID,transactionID:current.transactionID,appAccountToken:current.appAccountToken})};
      const service=new BillingService(apple),act=fn=>run(payer,fn,h);
      current.appAccountToken=(await act(ctx=>service.prepare(ctx))).appAccountToken;
      await act(ctx=>service.verify(ctx,'verified'));
      return {h,current,apple,service,act,read:()=>contact(payer,undefined,config,h),change:enabled=>contact(payer,enabled,config,h),
        entry:async()=>(await admin.query('SELECT id,original_id,after_term,next_check FROM ritc.renewal_contact WHERE household_id=$1',[h])).rows[0],
        wake:()=>admin.query("UPDATE ritc.renewal_contact SET next_check=now()-interval '1 minute' WHERE household_id=$1",[h]),
        verify:()=>act(ctx=>service.verify(ctx,'verified')),
        worker:()=>maintainRenewalNotices(worker,config,apple,issuer,'run',AbortSignal.timeout(8000))};
    }
    for(const [index,status] of ['expired','revoked'].entries()){
      await t.test('a confirmed '+status+' payer explicitly enrolls for a new term, without granting the old one anything',async()=>{
        const f=await renewalFixture(String(9310+index)),{current,act,h}=f,initialSends=sends.length;
        assert.equal((await f.change(true)).scope,'bound');
        await f.wake();await f.worker();
        assert.equal((await f.read()).scope,'bound');assert.equal(sends.length,initialSends); // active with auto-renew off
        current.status=status;current.signedAt=Date.now()-4000;
        if(status==='expired')current.expiresAt=Date.now()-5000;
        assert.equal((await f.verify()).snapshot.status,status);
        assert.equal((await act(ctx=>f.service.snapshot(ctx))).status,status); // restore/refresh needs no enrollment
        assert.equal(await f.entry(),undefined);
        const persisted=()=>admin.query('SELECT revision,subscription FROM ritc.billing_state WHERE household_id=$1',[h]).then(r=>r.rows[0]);
        const ended=await persisted(),offer=await f.read();
        assert.equal(offer.scope,'prospective');assert.equal(offer.enabled,false);
        assert.equal((await contact(other,undefined,config,h)).scope,'unavailable');
        assert.equal((await f.read()).enabled,false);assert.equal(await f.entry(),undefined);
        await assert.rejects(()=>requireRenewalCheckout(offer,provider,true),e=>e.code==='renewal_notice_unavailable');
        const opted=await f.change(true);assert.equal(opted.enabled,true);assert.equal(opted.scope,'prospective');
        const registration=await f.entry();assert.equal(registration.original_id,null);assert.equal(registration.after_term,current.transactionID);
        assert.deepEqual(await persisted(),ended);
        assert.equal((await act(ctx=>f.service.prepare(ctx))).appAccountToken,current.appAccountToken);
        const repo=new HouseholdRepository(app,{allowChildNetwork:false,noticeVersion:'fixture',sessionStatus:new SupabaseSessionVerifier(issuer)});
        const httpRenewal={...config};
        const server=createHTTPServer({repository:repo,billing:f.service,renewalNotices:httpRenewal,
          verifier:{verify:async token=>{const a=[payer,other].find(person=>person.session===token);assert.ok(a);return {issuer,subject:a.subject,sessionId:a.session,expiresAt:new Date(Date.now()+day)};}}});
        await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
        const route=async(a,path,method='GET',body)=>fetch('http://127.0.0.1:'+server.address().port+'/v1/households/'+h+'/billing/'+path,
          {method,headers:{'content-type':'application/json',authorization:'Bearer '+a.session,'x-device-token':a.device},...(body?{body:JSON.stringify(body)}:{})});
        try{
          assert.equal((await (await route(payer,'renewal-notice-contact')).json()).scope,'prospective');
          assert.equal((await route(other,'purchase-context','POST',{storefront:'MEX'})).status,409);
          assert.equal((await route(payer,'purchase-context','POST',{storefront:'MEX'})).status,200);
          await route(payer,'renewal-notice-contact','PUT',{enabled:false});
          assert.equal((await route(payer,'purchase-context','POST',{storefront:'MEX'})).status,409);
          const again=await route(payer,'renewal-notice-contact','PUT',{enabled:true});
          assert.deepEqual(await again.json(),opted);
          assert.equal((await route(payer,'purchase-context','POST',{storefront:'MEX'})).status,200);
          httpRenewal.checkoutEnabled=false;
          assert.equal((await (await route(payer,'renewal-notice-contact')).json()).dispatchEnabled,false);
          assert.equal((await route(payer,'purchase-context','POST',{storefront:'MEX'})).status,409);
          assert.equal((await route(payer,'purchase-context','POST',{})).status,200);
        }finally{await new Promise(resolve=>server.close(resolve));}
        const currentEnrollment=await f.entry();
        await requireRenewalCheckout(await f.read(),provider,true);
        await f.verify();assert.equal((await f.read()).enabled,true);assert.deepEqual(await f.entry(),currentEnrollment);
        await f.wake();await f.worker();assert.equal(sends.length,initialSends);
        const seatsBefore=(await admin.query('SELECT slot,member_id FROM ritc.billing_seat WHERE household_id=$1',[h])).rows;
        current.status='active';current.purchasedAt=Date.now()-1000;current.signedAt=Date.now();
        current.expiresAt=Date.now()+365*day;current.transactionID=current.originalTransactionID+'2';
        assert.equal((await f.verify()).snapshot.status,'active');
        assert.deepEqual((await admin.query('SELECT slot,member_id FROM ritc.billing_seat WHERE household_id=$1',[h])).rows,seatsBefore);
        assert.equal((await f.entry()).id,currentEnrollment.id);assert.equal((await f.entry()).original_id,current.originalTransactionID);
        assert.equal((await f.read()).scope,'bound');assert.equal(sends.length,initialSends);
        await f.change(false);
      });
    }
    await t.test('an elapsed cached term waits for verified Apple status; delay, outage and stale term do not erase an active payer',async()=>{
      const f=await renewalFixture('9340'),{current,h}=f,initialSends=sends.length;
      await f.change(true);const registration=await f.entry();
      // Before its end this was a genuine active term. Simulate advancing the database clock past its recorded expiry.
      await admin.query("UPDATE ritc.billing_state SET subscription=jsonb_set(subscription,'{expiresAt}',to_jsonb($2::bigint)) WHERE household_id=$1",[h,Date.now()-day]);
      assert.equal((await f.read()).scope,'unavailable');
      await worker.query('SELECT ritc.renewal_housekeeping(true)');assert.equal((await f.entry()).id,registration.id);
      await f.wake();
      const offline={current:async()=>{throw Error('Apple status temporarily unavailable');}};
      await maintainRenewalNotices(worker,config,offline,issuer,'run',AbortSignal.timeout(8000));
      assert.equal((await f.entry()).id,registration.id);assert.equal(sends.length,initialSends);
      current.transactionID='93402';current.purchasedAt=Date.now()-day;current.signedAt=Date.now()-2000;current.expiresAt=Date.now()+364*day;
      current.autoRenewOff=false;current.noticeFacts={date:current.expiresAt,signedAt:current.signedAt,amountMilli:100000,currency:'MXN'};
      await f.wake();await f.worker();assert.equal((await f.entry()).id,registration.id);
      assert.ok((await f.entry()).next_check.getTime()>Date.now()+350*day);assert.equal(sends.length,initialSends);
      // The normal notification has still not arrived. This old terminal response is newer
      // than the original cached row but older than the active successor this worker just verified.
      const stale={...current,status:'expired',purchasedAt:Date.now()-365*day+1000,signedAt:Date.now()-day};
      await f.wake();await maintainRenewalNotices(worker,config,{current:async()=>stale},issuer,'run',AbortSignal.timeout(8000));
      assert.equal((await f.entry()).id,registration.id);
      current.status='revoked';current.signedAt=Date.now();current.noticeFacts=null;
      await f.wake();await f.worker();assert.equal(await f.entry(),undefined);
      assert.equal(sends.length,initialSends);
    });
    await t.test('one run prioritizes 32 near renewals ahead of 31 distant enrollments and drains more than one page',async()=>{
      const fixtures=new Map(),consulted=[],start=sends.length,base=Date.now(),connection=await admin.connect();
      try {
        await connection.query('BEGIN');
        for(let i=0;i<63;i++){
          const house=randomUUID(),buyer=randomUUID(),subject=randomUUID(),token=randomUUID(),enrollment=randomUUID();
          const original=String(50000+i),isNear=i>=31,expiry=base+(isNear?6.5:183)*day;
          const verified={...state,environment:'Production',status:'active',mxAnnual:true,transactionID:original,
            purchasedAt:base-300*day,signedAt:base-180*day,expiresAt:expiry,appAccountToken:token,originalTransactionID:original};
          verified.noticeFacts={date:expiry,signedAt:verified.signedAt,amountMilli:193400,currency:'MXN'};
          fixtures.set(original,verified);
          await connection.query("INSERT INTO ritc.household(household_id,label) VALUES($1,'Term fixture')",[house]);
          await connection.query("INSERT INTO ritc.member(household_id,member_id,issuer,subject,alias,kind,state) VALUES($1,$2,$3,$4,'Adult','adult','active')",[house,buyer,issuer,subject]);
          await connection.query("INSERT INTO auth.users VALUES($1,'verified@example.invalid',now())",[subject]);
          await connection.query("INSERT INTO ritc.billing_account(household_id,purchaser_id,app_account_token) VALUES($1,$2,$3)",[house,buyer,token]);
          await connection.query("INSERT INTO ritc.billing_binding(environment,original_transaction_id,household_id,purchaser_id,app_account_token) VALUES('Production',$1,$2,$3,$4)",[original,house,buyer,token]);
          await connection.query("INSERT INTO ritc.renewal_contact(id,household_id,purchaser_id,address_digest) VALUES($1,$2,$3,sha256(convert_to(($1::uuid)::text||chr(10)||'verified@example.invalid','UTF8')))",[enrollment,house,buyer]);
          const {noticeFacts,...snapshot}=verified;
          await connection.query('INSERT INTO ritc.billing_state(household_id,purchaser_id,subscription,verified_at) VALUES($1,$2,$3,now())',[house,buyer,snapshot]);
        }
        await connection.query('COMMIT');
      }catch(error){await connection.query('ROLLBACK');throw error;}finally{connection.release();}
      assert.equal((await admin.query("SELECT count(*)::int AS n FROM ritc.renewal_contact WHERE next_check>now()+interval '100 days'")).rows[0].n,31);
      // Simulate old routine checks already queued; near renewals still win even when paginated.
      await admin.query("UPDATE ritc.renewal_contact SET next_check=now() WHERE next_check>now()+interval '100 days'");
      const current=async original=>{consulted.push(original);return structuredClone(fixtures.get(original));};
      const result=await maintainRenewalNotices(worker,config,{current},issuer,'run',AbortSignal.timeout(15000));
      assert.equal(result.checked,63);assert.equal(result.due,0);assert.equal(sends.length-start,32);
      assert.ok(consulted.slice(0,32).every(id=>Number(id)>=50031));
      assert.ok(consulted.slice(32).every(id=>Number(id)<50031));
      assert.equal((await admin.query("SELECT count(*)::int AS n FROM ritc.renewal_contact WHERE next_check>now()+interval '100 days'")).rows[0].n,31);
    });
  }finally{
    await Promise.all([admin.end(),app.end(),worker.end()]);
    try{await control.query('DROP DATABASE '+dbname);}finally{await control.end();}
  }
});
