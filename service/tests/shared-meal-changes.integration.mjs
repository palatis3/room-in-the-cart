import {fakeSignedTransactionInfo} from './billing-fixture.mjs';
import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import pg from 'pg';
import {migrate} from '../scripts/migrate.mjs';
import {randomUUID} from 'node:crypto';
import {generateKeyPair,exportJWK,createLocalJWKSet,SignJWT} from 'jose';
import {HouseholdRepository} from '../dist/repository.js';
import {JWTIdentityVerifier,SupabaseSessionVerifier} from '../dist/auth.js';
import {BillingService} from '../dist/billing/service.js';
import {createHTTPServer} from '../dist/http.js';
const admin=new pg.Pool({connectionString:process.env.TEST_ADMIN_DATABASE_URL}),runtime=new pg.Pool({connectionString:process.env.TEST_DATABASE_URL}),subscriptions=new Map();let verifiedCalls=0;
const gateway={verifyTransaction:async value=>{const current=subscriptions.get(value);if(!current)throw Error('fixture signature');return current;},current:async id=>{verifiedCalls++;const value=subscriptions.get(id);if(!value)throw Error('fixture unavailable');return value;},verifyNotification:async()=>{throw Error('unused');}};
const issuer='https://history.fixture.invalid',audience='authenticated';const {publicKey,privateKey}=await generateKeyPair('ES256'),jwk=await exportJWK(publicKey);jwk.kid='history';
const verifier=new JWTIdentityVerifier({issuer,audience,jwksUrl:issuer+'/keys'},createLocalJWKSet({keys:[jwk]})),repo=new HouseholdRepository(runtime,{allowChildNetwork:false,noticeVersion:'fixture',sharedContentSafety:true,moderationRetentionDays:30,sessionStatus:new SupabaseSessionVerifier(issuer)}),billing=new BillingService(gateway),server=createHTTPServer({repository:repo,verifier,billing,maxRequestsPerMinute:20000});let origin;
before(async()=>{if(!process.env.TEST_DATABASE_URL||!process.env.TEST_ADMIN_DATABASE_URL)throw Error('Explicit isolated local database URLs required');await admin.query('CREATE SCHEMA IF NOT EXISTS auth; CREATE TABLE IF NOT EXISTS auth.sessions(id uuid PRIMARY KEY,user_id uuid NOT NULL,not_after timestamptz)');await migrate(process.env.TEST_ADMIN_DATABASE_URL);await new Promise(r=>server.listen(0,'127.0.0.1',r));origin='http://127.0.0.1:'+server.address().port;});after(async()=>{await new Promise(r=>server.close(r));await Promise.all([admin.end(),runtime.end()]);});
async function actor(){const subject=randomUUID(),session=randomUUID();await admin.query('INSERT INTO auth.sessions(id,user_id) VALUES($1,$2)',[session,subject]);const token=await new SignJWT({session_id:session}).setProtectedHeader({alg:'ES256',kid:jwk.kid}).setIssuer(issuer).setSubject(subject).setAudience(audience).setIssuedAt().setExpirationTime('1h').sign(privateKey);return{subject,session,token};}
async function call(a,path,method='GET',body,headers={}){const r=await fetch(origin+path,{method,headers:{Authorization:'Bearer '+a.token,...(a.device?{'X-Device-Token':a.device}:{}),...(body===undefined?{}:{'Content-Type':'application/json'}),...headers},...(body===undefined?{}:{body:JSON.stringify(body)})});return{status:r.status,data:await r.json()};}
function ok(r,status=200){assert.equal(r.status,status,JSON.stringify(r.data));return r.data;}
async function enroll(a,h){a.device=ok(await call(a,`/v1/households/${h}/devices`,'POST',{}),201).deviceToken;a.window=ok(await call(a,`/v1/households/${h}/replay-windows`,'POST',{})).id;}
async function fixture(createInitialShop=true){const owner=await actor(),created=ok(await call(owner,'/v1/households','POST',{clientKey:randomUUID(),label:'History fixture',alias:'Adult',adultAttestation:true}),201),h=created.householdId,base=`/v1/households/${h}`;owner.id=created.memberId;await enroll(owner,h);
 const shop=async(price=10000)=>{const id=randomUUID(),quote={currency:'USD',scope:'wholeCheckout',complete:true,capMinor:100000,capScope:'wholeCheckout',fee:{kind:'fixed',amountMinor:0},taxesMinor:0,depositsMinor:0,discountsMinor:0,observedAt:new Date(Date.now()-60000).toISOString(),expiresAt:new Date(Date.now()+3600000).toISOString()};ok(await call(owner,base+'/commands','POST',{v:1,replayWindow:owner.window,clientKey:randomUUID(),shopId:id,kind:'shop.create',base:{shopRevision:0,authorityEpoch:0},body:{quote,lines:[{lineId:randomUUID(),originalItem:'Private basket source',packs:1,unitPriceMinor:price,feeEligible:true}]}}));return id;};
 const shopId=createInitialShop?await shop():null;async function paid(){const token=ok(await call(owner,base+'/billing/purchase-context','POST',{})).appAccountToken,original=fakeSignedTransactionInfo(),now=Date.now();subscriptions.set(original,{environment:'Sandbox',originalTransactionID:original,transactionID:original,appAccountToken:token,productID:'fixture.household.yearly',purchasedAt:now,signedAt:now,expiresAt:now+3600000,graceExpiresAt:null,status:'active'});ok(await call(owner,'/v1/billing/verify','POST',{householdId:h,signedTransactionInfo:original}));return original;}
 const version=async(id=shopId)=>ok(await call(owner,base+`/shops/${id}/financial-evidence`)).sourceVersion;
 const financial=async(entry,id=shopId)=>{const input={clientKey:randomUUID(),sourceVersion:await version(id),entry};return{input,result:ok(await call(owner,base+`/shops/${id}/financial-evidence`,'POST',input))};};
 return{owner,h,base,shopId,shop,paid,version,financial};}

async function mealFixture({day = '2026-11-05', deadline} = {}) {
 const f=await fixture(),path=f.base+'/shops/'+f.shopId,changePath=path+'/meal-plan/changes';
 const planner=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 planner.id=ok(await call(planner,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'Planner'})).memberId;
 await enroll(planner,f.h);await f.paid();const seats=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:seats.revision,userIDs:[f.owner.id,planner.id]}));
 const initial=ok(await call(f.owner,path)),occurrenceId=randomUUID(),dinner=randomUUID(),lunch=randomUUID(),ingredient=randomUUID();
 const quantity=n=>({amount:{numerator:n,denominator:1},unit:'gram',originalLiteral:n+' g'});
 const meal={title:'Reviewed supper',day,kind:'dinner',portions:6,protected:false,planning:{sourceOccurrenceId:randomUUID(),...(deadline ? {deadline} : {}),
  groups:[{id:dinner,name:'Dinner group',servings:{numerator:4,denominator:1},protected:false},{id:lunch,name:'Protected lunch',servings:{numerator:2,denominator:1},protected:true}],
  ingredients:[{id:ingredient,name:'Beans',quantity:quantity(600),groupIds:[dinner,lunch],exclusions:['No sesame']}],
  bindings:[{id:randomUUID(),ingredientId:ingredient,groupId:dinner,quantity:quantity(400)},{id:randomUUID(),ingredientId:ingredient,groupId:lunch,quantity:quantity(200)}]}};
 const patch=(revision,mealEdit,extra={})=>({v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.patch',base:{shopRevision:revision,authorityEpoch:1},body:{quote:initial.quote,lines:initial.lines,mealEdit,...extra}});
 ok(await call(f.owner,f.base+'/commands','POST',patch(1,{occurrenceId,baseMealRevision:null,meal})));
 ok(await call(f.owner,path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:0,plannerId:planner.id}));
 const changed=structuredClone(meal);changed.portions=4;changed.planning.groups[0].servings.numerator=2;changed.planning.ingredients[0].quantity=quantity(400);changed.planning.bindings[0].quantity=quantity(200);
 const proposal={proposalId:randomUUID(),occurrenceId,baseMealRevision:2,shopRevision:2,authorityEpoch:1,grantRevision:1,meal:changed,reason:'Guests changed; keep the two protected lunches.'};
 return {...f,path,changePath,planner,initial,meal,changed,proposal,patch};
}

test('cross-device proposal keeps basket private and applies exact reviewed meal, packs and quote once',async()=>{
 const f=await mealFixture(),before=ok(await call(f.owner,f.path));
 const view=ok(await call(f.planner,f.changePath));assert.equal(view.shopper,false);assert.equal(view.quote,undefined);assert.equal(view.lines,undefined);
 assert.equal((await call(f.planner,f.path)).status,404);
 const saved=ok(await call(f.planner,f.changePath,'POST',f.proposal));assert.deepEqual(ok(await call(f.planner,f.changePath,'POST',f.proposal)),saved);
 assert.equal((await call(f.planner,f.changePath,'POST',{...f.proposal,reason:'Different'})).data.error.code,'key_reused');
 assert.deepEqual(ok(await call(f.owner,f.path)),before);
 const shared=ok(await call(f.owner,f.changePath));assert.deepEqual(shared.proposals[0].original,f.meal);assert.deepEqual(shared.proposals[0].request,f.proposal);
 const edit={occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal:f.changed,changeProposalId:f.proposal.proposalId};
 assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(2,{...edit,meal:{...f.changed,title:'Silent rewrite'}}))).data.error.code,'stale_proposal');
 const command=f.patch(2,edit,{lines:f.initial.lines.map(line=>({...line,packs:2})),quote:{...f.initial.quote,taxesMinor:55}});
 const responses=await Promise.all([call(f.owner,f.base+'/commands','POST',command),call(f.owner,f.base+'/commands','POST',command)]);
 const receipt=ok(responses[0]);assert.deepEqual(ok(responses[1]),receipt);assert.equal(receipt.shopRevision,3);
 const after=ok(await call(f.owner,f.path));assert.equal(after.lines[0].packs,2);assert.equal(after.quote.taxesMinor,55);assert.deepEqual(after.meals[0].meal,f.changed);
 assert.equal(ok(await call(f.planner,f.changePath)).proposals[0].state,'applied');assert.deepEqual(ok(await call(f.planner,f.changePath,'POST',f.proposal)),saved);
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.shared_meal_revision WHERE household_id=$1',[f.h])).rows[0].n,2);
});

test('protecting a whole meal also preserves its named groups and their exact ingredient quantities',async()=>{
 const f=await mealFixture(), occurrenceId=f.proposal.occurrenceId;
 const protectedMeal={...f.meal,protected:true};
 ok(await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId,baseMealRevision:2,meal:protectedMeal})));
 const propose=meal=>call(f.planner,f.changePath,'POST',{...f.proposal,proposalId:randomUUID(),
   baseMealRevision:3,shopRevision:3,meal});
 const apply=meal=>call(f.owner,f.base+'/commands','POST',f.patch(3,{occurrenceId,baseMealRevision:3,meal}));
 for(const change of [
   m=>{m.planning.groups[0].name='Different recipient';},
   m=>{m.planning.groups[0].servings.numerator=3;},
   m=>{m.planning.bindings[0].quantity=f.changed.planning.bindings[0].quantity;
       m.planning.bindings[1].quantity=f.meal.planning.bindings[0].quantity;},
 ]){
   const meal=structuredClone(protectedMeal);change(meal);
   assert.equal((await propose(meal)).data.error?.code,'protected_meal');
   assert.equal((await apply(meal)).data.error?.code,'protected_meal');
 }
 const renamed={...protectedMeal,title:'Reviewed dinner title'};
 ok(await propose(renamed));ok(await apply(renamed));
 assert.deepEqual(ok(await call(f.owner,f.path)).meals[0].meal,renamed);
});

test('an ordinary group binding cannot establish the amount available to an unquantified protected group',async()=>{
 const f=await mealFixture(), occurrenceId=randomUUID();
 const original=structuredClone(f.meal), ingredient=original.planning.ingredients[0];
 original.planning.bindings=original.planning.bindings.slice(0,1);
 original.planning.bindings[0].quantity=ingredient.quantity;
 const save=(revision,prior,meal)=>call(f.owner,f.base+'/commands','POST',f.patch(revision,{occurrenceId,baseMealRevision:prior,meal}));
 ok(await save(2,null,original));
 const reduced=structuredClone(original);
 reduced.planning.ingredients[0].quantity=f.changed.planning.ingredients[0].quantity;
 reduced.planning.bindings[0].quantity=reduced.planning.ingredients[0].quantity;
 const rejected=await save(3,3,reduced);
 assert.equal(rejected.status,409);assert.equal(rejected.data.error.code,'protected_meal');
 const relabeled={...original,title:'Same reserved beans'};
 ok(await save(3,3,relabeled));
});

test('protected group identities, servings, ingredients, exclusions and fixed allocations cannot be reduced through proposal or direct patch',async()=>{
 const f=await mealFixture();
 const mutations=[m=>m.planning.groups.pop(),m=>m.planning.groups[1].servings.numerator=1,m=>m.planning.groups[1].protected=false,
  m=>m.planning.ingredients[0].exclusions=[],m=>m.planning.bindings[1].quantity.amount.numerator=100,
  m=>m.planning.ingredients=[],m=>m.planning.groups[1].name='Repurposed'];
 for(const mutate of mutations){const meal=structuredClone(f.changed);mutate(meal);const response=await call(f.planner,f.changePath,'POST',{...f.proposal,proposalId:randomUUID(),meal});assert.ok([409,422].includes(response.status),JSON.stringify(response));
  const direct=await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal}));assert.ok([409,422].includes(direct.status));}
 ok(await call(f.planner,f.changePath,'POST',f.proposal));
 assert.equal(ok(await call(f.owner,f.path)).shopRevision,2);
});

test('stale source, changed calendar day, changed unit and invented group identity fail closed',async()=>{
 const f=await mealFixture();
 for(const meal of [{...f.changed,day:'2026-11-06'},{...f.changed,planning:{...f.changed.planning,groups:[f.changed.planning.groups[0],f.changed.planning.groups[0]]}}])
  assert.ok([409,422].includes((await call(f.planner,f.changePath,'POST',{...f.proposal,meal})).status));
 const mixed=structuredClone(f.changed);mixed.planning.bindings[0].quantity.unit='milliliter';assert.equal((await call(f.planner,f.changePath,'POST',{...f.proposal,meal:mixed})).status,422);
 ok(await call(f.planner,f.changePath,'POST',f.proposal));ok(await call(f.owner,f.base+'/commands','POST',f.patch(2,undefined)));
 const edit={occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal:f.changed,changeProposalId:f.proposal.proposalId};
 assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(3,edit))).data.error.code,'stale_proposal');
 assert.equal((await call(f.planner,f.changePath,'POST',{...f.proposal,proposalId:randomUUID()})).status,409);
});

test('frozen/placed order retains an amendment proposal without any automatic retailer or basket edit',async()=>{
 const f=await mealFixture();ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.freeze',base:{shopRevision:2,authorityEpoch:1},body:{}}));
 const proposal={...f.proposal,shopRevision:3};ok(await call(f.planner,f.changePath,'POST',proposal));
 assert.ok(ok(await call(f.planner,f.base+'/bootstrap')).capabilities.includes('meal_proposals'));
 const command=f.patch(3,{occurrenceId:proposal.occurrenceId,baseMealRevision:2,meal:proposal.meal,changeProposalId:proposal.proposalId});
 assert.equal((await call(f.owner,f.base+'/commands','POST',command)).data.error.code,'checkout_locked');
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.reportPlaced',base:{shopRevision:3,authorityEpoch:1},body:{occurredAt:new Date().toISOString()}}));
 const placed=ok(await call(f.planner,f.changePath));assert.equal(placed.phase,'placed');assert.equal(placed.proposals[0].state,'pending');
 assert.deepEqual(ok(await call(f.owner,f.path)).lines,f.initial.lines);
});

test('planner revocation and authority transfer block old submissions and shopper applications, including successful retries',async()=>{
 const f=await mealFixture();ok(await call(f.planner,f.changePath,'POST',f.proposal));
 ok(await call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:1,plannerId:null}));
 assert.equal((await call(f.planner,f.changePath,'POST',f.proposal)).status,404);
 const edit={occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal:f.changed,changeProposalId:f.proposal.proposalId};
 assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(2,edit))).status,409);
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.transferAuthority',base:{shopRevision:2,authorityEpoch:1},body:{newShopperId:f.planner.id}}));
 assert.equal((await call(f.owner,f.changePath)).status,404);assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(2,edit))).status,404);
 assert.deepEqual(ok(await call(f.planner,f.changePath)).proposals,[]);
});

test('named planning seat lapse blocks proposal reads and retries; Free shopper review remains available',async()=>{
 const f=await mealFixture();ok(await call(f.planner,f.changePath,'POST',f.proposal));
 await admin.query('DELETE FROM ritc.billing_seat WHERE household_id=$1 AND member_id=$2',[f.h,f.planner.id]);
 assert.equal((await call(f.planner,f.changePath)).data.error.code,'membership_inactive');
 assert.equal((await call(f.planner,f.changePath,'POST',f.proposal)).data.error.code,'membership_inactive');
 assert.equal(ok(await call(f.owner,f.changePath)).proposals.length,1);
 const foreign=await mealFixture();assert.equal((await call(foreign.owner,f.changePath)).status,404);
});

test('account erasure removes accepted proposal copies and exact retry evidence without restoring old meal labels',async()=>{
 const f=await mealFixture();ok(await call(f.planner,f.changePath,'POST',f.proposal));
 ok(await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal:f.changed,changeProposalId:f.proposal.proposalId})));
 const send=(kind,body,revision)=>({v:1,kind,shopId:f.shopId,replayWindow:f.owner.window,clientKey:randomUUID(),
  body,base:{shopRevision:revision,authorityEpoch:1}});
 const save=cmd=>call(f.owner,f.base+'/commands','POST',cmd);
 const evidence=async()=>ok(await call(f.owner,f.path+'/delivery-evidence'));
 ok(await save(send('shop.reportPlaced',{occurredAt:new Date().toISOString()},3)));
 const sourceId=ok(await save(send('delivery.register',{supplyRevision:0,placedRevision:3,lineId:f.initial.lines[0].lineId,
  segmentKey:randomUUID(),foodName:'Beans',exclusionTags:[]},4))).sourceId;
 const matched=send('delivery.match',{sourceId,supplyRevision:1,occurrenceId:f.proposal.occurrenceId,
  mealRevision:3,ingredientId:f.changed.planning.ingredients[0].id,matched:true},4);
 ok(await save(matched));assert.equal((await evidence()).sources[0].matches.length,1);
 const quantity={amount:{numerator:1,denominator:1},unit:'gram',originalLiteral:'1 g'};
 const arrival=randomUUID();
 ok(await save(send('delivery.arrival',{sourceId,supplyRevision:2,observationId:arrival,predecessorId:null,
   arrivedAt:new Date(Date.now()-1000).toISOString(),received:quantity},4)));
 ok(await save(send('delivery.usable',{sourceId,supplyRevision:3,observationId:randomUUID(),predecessorId:null,
   arrivalObservationId:arrival,confirmedAt:new Date().toISOString(),usable:quantity},4)));
 const reserved=send('delivery.reserve',{sourceId,supplyRevision:4,occurrenceId:f.proposal.occurrenceId,
   mealRevision:3,ingredientId:f.changed.planning.ingredients[0].id,groupId:f.changed.planning.groups[1].id,
   predecessorId:null,quantity},4);
 ok(await save(reserved));
 const occurrenceId=f.proposal.occurrenceId;
 const cook=send('cookCopy.save',{placedRevision:3,supplyRevision:5,occurrenceId,mealRevision:3,language:'es',text:'Instrucciones privadas del plan.'},4);
 const dated=ok(await save(cook));
 const mark=send('cookCopy.markSent',{copyId:dated.copyId,recipient:'Cocinera',previousSendId:null},4);
 ok(await save(mark));
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 assert.deepEqual(ok(await call(f.owner,f.path+'/cook-copies?occurrenceId='+occurrenceId)),{copies:[],nextCursor:null});
 assert.deepEqual(ok(await call(f.owner,f.path+'/cook-copies/baseline','POST',{occurrenceId,recipient:'Cocinera'})),{baseline:null});
 assert.equal((await save(cook)).status,409);assert.equal((await save(mark)).status,409);
 const after=await evidence();
 assert.deepEqual(after.meals,[]);assert.deepEqual(after.sources[0].matches,[]);assert.equal(after.supplyRevision,6);
 assert.deepEqual(after.sources[0].reservations,[]);assert.equal((await save(reserved)).status,409);
 assert.equal(after.sources[0].sourceId,sourceId);assert.equal((await save(matched)).status,409);
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.shared_meal_change WHERE household_id=$1',[f.h])).rows[0].n,0);
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.shared_meal_revision WHERE household_id=$1',[f.h])).rows[0].n,0);
 assert.deepEqual(ok(await call(f.owner,f.path)).meals,[]);
});

if(process.env.RITC_TEST_NATIVE_WIRE==='1') test('actual Swift planner proposal and separate shopper review travel over pinned loopback HTTPS and PostgreSQL',async()=>{
 const {exerciseSharedMealClient}=await import('./shared-meal-native-wire.mjs');
 const zone='America/New_York', originalDeadline={at:'2099-10-31T22:30:00Z',zone};
 const f=await mealFixture({day:'2099-10-31',deadline:originalDeadline});
 const occurrenceId=f.proposal.occurrenceId, movedDay='2099-11-01';
 const move={proposalId:randomUUID(),occurrenceId,day:movedDay,shopRevision:2,authorityEpoch:1,grantRevision:1};
 ok(await call(f.planner,f.path+'/meal-plan/proposals','POST',move));
 const edit={occurrenceId,baseMealRevision:2,proposalId:move.proposalId,meal:{...f.meal,day:movedDay,planning:{...f.meal.planning}}};
 const submit=edit=>call(f.owner,f.base+'/commands','POST',f.patch(2,edit));
 // Carrying yesterday's instant is invalid. Extending it to the new day is valid
 // as a local date/time, but the planner's date-only proposal never agreed to it.
 assert.equal((await submit(edit)).status,422);
 edit.meal.planning.deadline={at:'2099-11-01T23:30:00Z',zone};
 assert.equal((await submit(edit)).data.error.code,'stale_proposal');
 assert.deepEqual(ok(await call(f.owner,f.path)).meals[0].meal.planning.deadline,originalDeadline);
 delete edit.meal.planning.deadline;
 ok(await submit(edit));
 const moved=ok(await call(f.owner,f.path)).meals[0].meal;
 assert.equal(moved.day,movedDay);assert.equal(moved.planning.deadline,undefined);
 await exerciseSharedMealClient({service:server,owner:f.planner,householdId:f.h,shopId:f.shopId,shopper:false});
 assert.equal(ok(await call(f.owner,f.path)).shopRevision,3);
 await exerciseSharedMealClient({service:server,owner:f.owner,householdId:f.h,shopId:f.shopId,shopper:true});
 const current=ok(await call(f.owner,f.path));assert.equal(current.shopRevision,9);assert.equal(current.placedRevision,5);assert.equal(current.phase,'closed');
 assert.equal(current.meals[0].meal.title,'Reviewed native guest plan');
 const saved=ok(await call(f.owner,f.path+'/delivery-evidence'));
 const deadline={at:'2099-11-01T06:30:00Z',zone};
 assert.deepEqual(saved.meals[0].meal.planning.deadline,deadline);
 const history=(await admin.query('SELECT revision,meal FROM ritc.shared_meal_revision WHERE household_id=$1 AND shop_id=$2 AND occurrence_id=$3 ORDER BY revision',[f.h,f.shopId,occurrenceId])).rows;
 assert.deepEqual(history.map(({revision,meal})=>[revision,meal.day,meal.planning.deadline??null]),[
   [2,'2099-10-31',originalDeadline],[3,movedDay,null],[4,movedDay,null],[5,movedDay,deadline]]);
 const recovered=ok(await call(f.owner,f.path+'/meal-recovery')).meals[0];
 assert.equal(recovered.due,deadline.at);assert.equal(recovered.zone,zone);
 assert(recovered.needs.length>0 && recovered.needs.every(n=>n.due===deadline.at));
 assert.equal(saved.sources.length,2);
 const physicalSource=saved.sources.find(s=>s.foodName==='Cannellini beans');
 assert.equal(physicalSource.confirmed.quantity.amount.numerator,7);
 const addedSource=saved.sources.find(s=>s.foodName==='Independently confirmed replacement');
 assert.equal(addedSource.arrival.received.amount.numerator,2);assert.equal(addedSource.confirmed.quantity.amount.numerator,1);
 assert.equal(addedSource.confirmed.arrivalId,addedSource.arrival.observationId);assert.equal(addedSource.confirmed.usableId,addedSource.usable.observationId);
 // Twelve delivery changes, three effective-meal revisions, one amendment-line registration and three closed corrections.
 assert.equal(saved.supplyRevision,19);
 const closedFinancial=ok(await call(f.owner,f.path+'/financial-evidence'));
 assert.deepEqual(closedFinancial.entries.map(e=>[e.kind,e.amountMinor]),[['postedCharge',3720],['pendingCredit',240]]);
 const confirmedOrder=ok(await call(f.owner,f.path+'/confirmed-order'));
 assert.equal(confirmedOrder.amendments.length,2);assert.deepEqual(confirmedOrder.current.lines,[]);
 assert.deepEqual(confirmedOrder.original.lines,current.lines);
 assert(saved.lines.every(line=>line.currentOrderedPacks===0));
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.shared_meal_change WHERE household_id=$1',[f.h])).rows[0].n,1);
 const at=new Date(Date.now()+45*60_000).toISOString();
 const placed=await reservationFixture({day:at.slice(0,10),deadline:{at,zone:'UTC'}});
 await exerciseSharedMealClient({service:server,owner:placed.owner,householdId:placed.h,shopId:placed.shopId,shopper:true,
   beforeFallbackReplay:async()=>{
     const {rows:[{subscription}]}=await admin.query('SELECT subscription FROM ritc.billing_state WHERE household_id=$1',[placed.h]);
     const original=subscriptions.get(subscription.originalTransactionID);
     subscriptions.set(subscription.originalTransactionID,{...original,status:'expired',expiresAt:Date.now()-1000,signedAt:Date.now()});
   }});
});


test('concurrent planning grant revocation and shopper apply serialize without a partially consumed proposal',async()=>{
 const f=await mealFixture();ok(await call(f.planner,f.changePath,'POST',f.proposal));
 const edit={occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal:f.changed,changeProposalId:f.proposal.proposalId};
 const [revocation,application]=await Promise.all([
  call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:1,plannerId:null}),
  call(f.owner,f.base+'/commands','POST',f.patch(2,edit))]);
 ok(revocation);assert.ok([200,409].includes(application.status),JSON.stringify(application));
 const applied=application.status===200,shop=ok(await call(f.owner,f.path));
 assert.equal(shop.shopRevision,applied?3:2);assert.deepEqual(shop.meals[0].meal,applied?f.changed:f.meal);
 const state=(await admin.query('SELECT state FROM ritc.shared_meal_change WHERE household_id=$1 AND proposal_id=$2',[f.h,f.proposal.proposalId])).rows[0].state;
 assert.equal(state,applied?'applied':'pending');assert.equal((await call(f.planner,f.changePath,'POST',f.proposal)).status,404);
});

test('placed delivery corrections, split arrivals, replay and shopper changes preserve the sealed shop', async () => {
  const f=await fixture(), path=f.base+'/shops/'+f.shopId, evidence=path+'/delivery-evidence', commands=f.base+'/commands';
  const shop=ok(await call(f.owner,path)), lineId=shop.lines[0].lineId;
  const command=(kind,body,revision=2,epoch=1)=>({v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,
    kind,base:{shopRevision:revision,authorityEpoch:epoch},body});
  const save=body=>call(f.owner,commands,'POST',body);
  const read=async()=>ok(await call(f.owner,evidence));
  const q=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:String(n)});
  const segment={supplyRevision:0,placedRevision:1,lineId,segmentKey:randomUUID(),foodName:'Eight wraps',exclusionTags:['sesame']};
  assert.equal((await save(command('delivery.register',segment,1))).status,409);
  ok(await save(command('shop.reportPlaced',{occurredAt:new Date().toISOString()},1)));
  const sealed=ok(await call(f.owner,path));
  assert.ok(ok(await call(f.owner,f.base+'/bootstrap')).capabilities.includes('delivery_evidence'));
  assert.deepEqual((await read()).lines,[{lineId,name:shop.lines[0].originalItem,packs:shop.lines[0].packs}]);
  assert.deepEqual((await read()).sources,[]);
  assert.equal((await save(command('delivery.register',{...segment,lineId:randomUUID()}))).status,404);
  const create=command('delivery.register',segment), created=ok(await save(create)), id=created.sourceId;
  assert.deepEqual(ok(await save(create)),created);
  assert.equal((await save({...create,body:{...segment,foodName:'different'}})).data.error.code,'key_reused');
  assert.equal((await save(command('delivery.register',{...segment,supplyRevision:1}))).status,409);
  const arrive=(revision,previous=null)=>({sourceId:id,observationId:randomUUID(),predecessorId:previous,supplyRevision:revision,
    arrivedAt:new Date(Date.now()-60000).toISOString(),received:q(8)});
  const a=arrive(1);
  ok(await save(command('delivery.arrival',a)));
  assert.equal((await read()).sources[0].confirmed,null);
  const review=(revision,arrival,previous,n)=>({sourceId:id,observationId:randomUUID(),predecessorId:previous,supplyRevision:revision,
    arrivalObservationId:arrival,confirmedAt:new Date().toISOString(),usable:q(n)});
  const u=review(2,a.observationId,null,6);
  assert.equal((await save(command('delivery.usable',{...u,usable:q(9)}))).status,422);
  assert.equal((await save(command('delivery.usable',{...u,usable:{...q(1),unit:'gram'}}))).status,422);
  ok(await save(command('delivery.usable',u)));
  assert.equal((await read()).sources[0].confirmed.quantity.amount.numerator,6);
  const seven=review(3,a.observationId,u.observationId,7);
  const contenders=[command('delivery.usable',seven),command('delivery.usable',{...seven,observationId:randomUUID()})];
  const results=await Promise.all(contenders.map(save));
  assert.deepEqual(results.map(r=>r.status).sort(),[200,409]);
  assert.equal((await read()).sources[0].confirmed.quantity.amount.numerator,7);
  const correction=arrive(4,a.observationId);
  ok(await save(command('delivery.arrival',correction)));
  let current=(await read()).sources[0];
  assert.equal(current.confirmed,null);
  assert.equal((await save(command('delivery.usable',review(5,a.observationId,current.usable.observationId,7)))).status,409);
  const update=review(5,correction.observationId,current.usable.observationId,7);
  ok(await save(command('delivery.usable',update)));
  const split=ok(await save(command('delivery.register',{...segment,supplyRevision:6,segmentKey:randomUUID()})));
  const future={...arrive(7),sourceId:split.sourceId,arrivedAt:new Date(Date.now()+86400000).toISOString(),received:q(2)};
  ok(await save(command('delivery.arrival',future)));
  const premature={...review(8,future.observationId,null,2),sourceId:split.sourceId};
  assert.equal((await save(command('delivery.usable',premature))).status,422);
  assert.equal((await save(command('delivery.usable',{...premature,confirmedAt:future.arrivedAt}))).status,422);
  ok(await save(command('delivery.usable',{...premature,usable:null})));
  const projection=await read();
  assert.equal(projection.supplyRevision,9);
  assert.equal(projection.sources.find(s=>s.sourceId===split.sourceId).confirmed,null);
  assert.equal(projection.sources.find(s=>s.sourceId===id).confirmed.quantity.amount.numerator,7);
  const actual={...arrive(9,future.observationId),sourceId:split.sourceId,received:q(2)};
  ok(await save(command('delivery.arrival',actual)));
  const splitCount={...review(10,actual.observationId,premature.observationId,2),sourceId:split.sourceId};
  ok(await save(command('delivery.usable',splitCount)));
  assert.deepEqual((await read()).sources.map(s=>s.confirmed.quantity.amount.numerator).sort(),[2,7]);
  assert.deepEqual(ok(await call(f.owner,path)),sealed);
  const other=await fixture();
  assert.equal((await call(other.owner,evidence)).status,404);
  const adult=await actor(), invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
  adult.id=ok(await call(adult,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'New shopper'})).memberId;
  await enroll(adult,f.h);
  assert.equal((await call(adult,evidence)).status,404);
  assert.ok(!ok(await call(adult,f.base+'/bootstrap')).capabilities.includes('delivery_evidence'));
  ok(await save(command('shop.transferAuthority',{newShopperId:adult.id})));
  assert.equal((await save(create)).status,404);
  assert.equal((await call(f.owner,evidence)).status,404);
  assert.equal(ok(await call(adult,evidence)).sources.length,2);
  const db=await runtime.connect();
  try {
    await db.query('BEGIN');
    await db.query("SELECT set_config('app.household_id',$1,true)",[other.h]);
    assert.equal((await db.query('SELECT * FROM ritc.delivery_observation WHERE household_id=$1',[f.h])).rowCount,0);
    assert.equal((await db.query('SELECT * FROM ritc.delivery_source WHERE household_id=$1',[f.h])).rowCount,0);
    await assert.rejects(()=>db.query('DELETE FROM ritc.delivery_observation'),error=>error.code==='42501');
  } finally { await db.query('ROLLBACK'); db.release(); }
  const currentShop=ok(await call(adult,path));
  const ownSegment={...segment,supplyRevision:11,segmentKey:randomUUID(),foodName:'Separately reviewed food'};
  const ownCommand={...command('delivery.register',ownSegment,currentShop.shopRevision,currentShop.authorityEpoch),replayWindow:adult.window};
  const ownReceipt=ok(await call(adult,commands,'POST',ownCommand));
  await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.owner.id]);
  assert.deepEqual(ok(await call(adult,evidence)).sources.map(s=>s.sourceId),[ownReceipt.sourceId]);
  assert.equal(ok(await call(adult,evidence)).supplyRevision,13);
  assert.equal((await admin.query('SELECT * FROM ritc.delivery_observation WHERE household_id=$1',[f.h])).rowCount,0);
});

test('delivery ingredient matches use the sealed occurrence, explicit shopper review and supply revision',async()=>{
 const f=await mealFixture(), endpoint=f.path+'/delivery-evidence';
 const command=(kind,body,shopRevision=4)=>({kind,v:1,replayWindow:f.owner.window,clientKey:randomUUID(),
   shopId:f.shopId,base:{shopRevision,authorityEpoch:1},body});
 const send=input=>call(f.owner,f.base+'/commands','POST',input);
 const secondOccurrence=randomUUID();
 ok(await send(f.patch(2,{occurrenceId:secondOccurrence,baseMealRevision:null,meal:{...f.meal,title:'Another lunch'}})));
 ok(await send(command('shop.reportPlaced',{occurredAt:new Date().toISOString()},3)));
 const read=async()=>ok(await call(f.owner,endpoint));
 const initial=await read();
 assert.equal(initial.meals.length,2);
 assert.deepEqual(initial.meals.find(m=>m.occurrenceId===f.proposal.occurrenceId),{occurrenceId:f.proposal.occurrenceId,revision:2,meal:f.meal});
 const sourceId=ok(await send(command('delivery.register',{supplyRevision:0,placedRevision:3,lineId:initial.lines[0].lineId,
   segmentKey:randomUUID(),foodName:'Beans',exclusionTags:[]}))).sourceId;
 const target={occurrenceId:f.proposal.occurrenceId,mealRevision:2,ingredientId:f.meal.planning.ingredients[0].id};
 const body={sourceId,supplyRevision:1,...target,matched:true};
 assert.deepEqual((await read()).sources[0].matches,[]);
 for(const bad of [{mealRevision:1},{occurrenceId:randomUUID()},{ingredientId:randomUUID()},{sourceId:randomUUID()}]){
   assert.equal((await send(command('delivery.match',{...body,...bad}))).status,404);
 }
 const save=command('delivery.match',body);
 const plannerResult=await call(f.planner,f.base+'/commands','POST',{...save,replayWindow:f.planner.window});
 assert.equal(plannerResult.status,404);
 const race=await Promise.all([send(save),send(command('delivery.match',body))]);
 assert.deepEqual(race.map(r=>r.status).sort(),[200,409]);
 const matched=await read();
 assert.deepEqual(matched.sources[0].matches,[target]);
 assert.equal(matched.sources[0].confirmed,null);assert.equal(matched.supplyRevision,2);
 assert.equal((await send(command('delivery.match',{...body,supplyRevision:2}))).status,409);
 const remove=command('delivery.match',{...body,matched:false,supplyRevision:2});
 const receipt=ok(await send(remove));assert.deepEqual(ok(await send(remove)),receipt);
 assert.deepEqual((await read()).sources[0].matches,[]);
 const restore=command('delivery.match',{...body,supplyRevision:3});
 ok(await send(restore));
 const secondTarget={...target,occurrenceId:secondOccurrence,mealRevision:3};
 ok(await send(command('delivery.match',{sourceId,...secondTarget,supplyRevision:4,matched:true})));
 const both=await read();
 assert.deepEqual(both.meals,initial.meals);
 assert.deepEqual(both.sources[0].matches.sort((a,b)=>a.occurrenceId.localeCompare(b.occurrenceId)),
   [target,secondTarget].sort((a,b)=>a.occurrenceId.localeCompare(b.occurrenceId)));
 ok(await send(command('delivery.match',{...body,supplyRevision:5,matched:false})));
 assert.deepEqual((await read()).sources[0].matches,[secondTarget]);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.owner.id]);
 assert.deepEqual((await read()).meals,[]);
 assert.deepEqual((await read()).sources,[]);
 assert.equal((await send(restore)).status,409);
});

test('shopper reads protected meal coverage from current confirmed deliveries; a correction changes the result',async()=>{
 const f=await mealFixture(),endpoint=f.path+'/delivery-evidence/coverage';
 const send=(kind,body,revision=3)=>call(f.owner,f.base+'/commands','POST',{kind,body,v:1,replayWindow:f.owner.window,
   clientKey:randomUUID(),shopId:f.shopId,base:{shopRevision:revision,authorityEpoch:1}});
 const read=async()=>ok(await call(f.owner,endpoint));
 const quantity=n=>({amount:{numerator:n,denominator:1},unit:'gram',originalLiteral:n+' g'});
 assert.equal((await call(f.owner,endpoint)).status,409);
 ok(await send('shop.reportPlaced',{occurredAt:new Date().toISOString()},2));
 assert.equal((await call(f.planner,endpoint)).status,404);
 const sourceId=ok(await send('delivery.register',{supplyRevision:0,placedRevision:2,lineId:f.initial.lines[0].lineId,
   segmentKey:randomUUID(),foodName:'Cannellini beans',exclusionTags:[]})).sourceId;
 ok(await send('delivery.match',{supplyRevision:1,sourceId,occurrenceId:f.proposal.occurrenceId,mealRevision:2,
   ingredientId:f.meal.planning.ingredients[0].id,matched:true}));
 const arrival=randomUUID(),usable=randomUUID();
 ok(await send('delivery.arrival',{sourceId,supplyRevision:2,observationId:arrival,predecessorId:null,
   arrivedAt:new Date(Date.now()-10000).toISOString(),received:quantity(600)}));
 assert.ok((await read()).needs.every(n=>n.covered.numerator==='0' && n.issues.includes('unconfirmed')));
 const review={sourceId,supplyRevision:3,observationId:usable,predecessorId:null,arrivalObservationId:arrival,
   confirmedAt:new Date().toISOString(),usable:quantity(500)};
 ok(await send('delivery.usable',review));
 const first=await read();
 assert.deepEqual(first.needs.map(n=>[n.protected,n.covered.numerator,n.missing.numerator]),[[false,'300','100'],[true,'200','0']]);
 ok(await send('delivery.usable',{...review,supplyRevision:4,observationId:randomUUID(),predecessorId:usable,usable:quantity(150)}));
 const corrected=await read();assert.equal(corrected.shopRevision,first.shopRevision);assert.equal(corrected.supplyRevision,5);
 assert.deepEqual(corrected.needs.map(n=>[n.covered.numerator,n.missing.numerator]),[['0','400'],['150','50']]);
 assert.equal(corrected.needs[1].allocations[0].sourceId,sourceId);
});

test('a shopper can record completed prep and zero lead time without removing a protected group’s meal-wide restrictions',async()=>{
 const f=await mealFixture(),occurrenceId=f.proposal.occurrenceId;
 const meal=structuredClone(f.meal);
 Object.assign(meal.planning,{exclusions:['No nuts','sin sésamo'],leadTimeMinutes:0,completedSteps:['Beans soaked','Tortillas counted']});
 ok(await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId,baseMealRevision:2,meal})));
 const reduced=structuredClone(meal);reduced.planning.exclusions.pop();
 const proposal={...f.proposal,meal:reduced,baseMealRevision:3,shopRevision:3};
 const direct=f.patch(3,{occurrenceId,baseMealRevision:3,meal:reduced});
 assert.equal((await call(f.planner,f.changePath,'POST',proposal)).data.error.code,'protected_meal');
 assert.equal((await call(f.owner,f.base+'/commands','POST',direct)).data.error.code,'protected_meal');
 const protectedMeal=ok(await call(f.owner,f.path)).meals[0].meal;
 assert.deepEqual(protectedMeal,meal);
});

async function reservationFixture({legacyExcluded=false,split=true,rival=false,day,rivalDay,deadline,planExclusions=[],seasonings=false}={}) {
 const f=await mealFixture(),commands=f.base+'/commands',path=f.path+'/delivery-evidence';
 const quantity=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:String(n)});
 const meal=structuredClone(f.meal),[plates,lunch]=meal.planning.groups,ingredient=meal.planning.ingredients[0];
 if(day!==undefined) meal.day=day;
 if(deadline) meal.planning.deadline=deadline;
 ingredient.quantity=quantity(6);
 meal.planning.exclusions=planExclusions;
 if(split) meal.planning.bindings.forEach((b,i)=>b.quantity=quantity(i===0?4:2));
 else delete meal.planning.bindings;
 if(seasonings) for(const name of ['Salt','Olive oil']) {
   meal.planning.ingredients.push({id:randomUUID(),name,quantity:null,groupIds:[plates.id],exclusions:[]});
 }
 const occurrenceId=randomUUID();
 ok(await call(f.owner,commands,'POST',f.patch(2,{occurrenceId,baseMealRevision:null,meal})));
 const snapshot={shopRevision:3,authorityEpoch:1};
 const rivalOccurrence=randomUUID();
 if(rival){
   const other=structuredClone(meal);
   if(rivalDay!==undefined) other.day=rivalDay;
   other.title='Another supper';other.planning.groups=[plates];other.planning.ingredients[0].groupIds=[plates.id];
   other.planning.ingredients[0].quantity=quantity(4);delete other.planning.bindings;
   ok(await call(f.owner,commands,'POST',f.patch(3,{occurrenceId:rivalOccurrence,baseMealRevision:null,meal:other})));
   snapshot.shopRevision++;
 }
 function command(kind,body,actor=f.owner) {
   return {v:1,replayWindow:actor.window,clientKey:randomUUID(),shopId:f.shopId,kind,body,base:{...snapshot}};
 }
 const send=(cmd,actor=f.owner)=>call(actor,commands,'POST',cmd);
 const write=(kind,body,actor=f.owner)=>send(command(kind,body,actor),actor);
 const target={occurrenceId,mealRevision:3,ingredientId:ingredient.id};
 const invalidSet={supplyRevision:0,sourceId:randomUUID(),...target,groupId:lunch.id,quantity:quantity(1),predecessorId:null};
 ok(await write('shop.freeze',{}));snapshot.shopRevision++;
 assert.equal((await write('delivery.reserve',invalidSet)).data.error.code,'placed_order_required');
 ok(await write('shop.reportPlaced',{occurredAt:new Date().toISOString()}));snapshot.shopRevision++;
 const delivery=async()=>ok(await call(f.owner,path));
 const coverage=async()=>{
   const page=ok(await call(f.owner,path+'/coverage'));
   return {...page,needs:page.needs.filter(n=>n.occurrenceId===occurrenceId)};
 };
 const sourceId=ok(await write('delivery.register',{supplyRevision:0,placedRevision:snapshot.shopRevision-1,lineId:f.initial.lines[0].lineId,
   segmentKey:randomUUID(),foodName:'Wraps',exclusionTags:[]})).sourceId;
 const match={sourceId,...target,matched:true};
 ok(await write('delivery.match',{...match,supplyRevision:1}));
 // Seed pre-fix legacy corruption only through the isolated fixture owner.
 if(legacyExcluded) await admin.query('UPDATE ritc.delivery_source SET exclusion_tags=$3 WHERE household_id=$1 AND source_id=$2',[f.h,sourceId,['sesame']]);
 const reservation={sourceId,...target,groupId:lunch.id,quantity:quantity(2),predecessorId:null};
 assert.equal((await write('delivery.reserve',{...reservation,supplyRevision:2})).data.error.code,'reservation_review_required');
 const arrival=randomUUID();
 ok(await write('delivery.arrival',{sourceId,supplyRevision:2,observationId:arrival,predecessorId:null,
   arrivedAt:new Date(Date.now()-1000).toISOString(),received:quantity(6)}));
 const usable={sourceId,supplyRevision:3,observationId:randomUUID(),predecessorId:null,arrivalObservationId:arrival,
   confirmedAt:new Date().toISOString(),usable:quantity(5)};
 ok(await write('delivery.usable',usable));
 return {...f,command,write,send,delivery,coverage,sourceId,reservation,quantity,match,usable,plates,lunch,snapshot,rivalOccurrence};
}

test('durable named reservations bind exact group, predecessor and authority through corrections and release',async()=>{
 const f=await reservationFixture(),r={...f.reservation,supplyRevision:4};
 assert.equal((await f.delivery()).reservationsAvailable,true);
 const set=f.command('delivery.reserve',r);
 assert.equal((await f.write('delivery.reserve',r,f.planner)).status,404);
 for(const bad of [{groupId:randomUUID()},{occurrenceId:randomUUID()},{ingredientId:randomUUID()},
   {quantity:{...r.quantity,unit:'gram'}},{quantity:f.quantity(3)}]){
   assert.equal((await f.write('delivery.reserve',{...r,...bad})).status,409);
 }
 assert.equal((await f.write('delivery.reserve',{...r,quantity:f.quantity(0)})).status,422);
 // An ordinary set-aside cannot consume the two portions that the protected lunch can use.
 assert.equal((await f.write('delivery.reserve',{...r,groupId:f.plates.id,quantity:f.quantity(4)})).status,409);
 const race=await Promise.all([f.send(set),f.send(set)]);
 const saved=ok(race[0]);assert.deepEqual(ok(race[1]),saved);
 assert.equal((await f.delivery()).supplyRevision,5);
 const pinId=saved.operationId,source=(await f.delivery()).sources[0];
 assert.deepEqual(source.reservations,[{groupId:r.groupId,ingredientId:r.ingredientId,mealRevision:r.mealRevision,
   occurrenceId:r.occurrenceId,reservationId:pinId,quantity:r.quantity}]);
 const readRows=async()=> (await f.coverage()).needs;
 const [plates,lunch]=await readRows();
 assert.equal(plates.covered.numerator,'3');assert.equal(plates.missing.numerator,'1');
 assert.deepEqual(lunch.reservations,[{sourceId:r.sourceId,reservationId:pinId,
   requested:{numerator:'2',denominator:'1'},backed:{numerator:'2',denominator:'1'}}]);
 assert.equal((await f.write('delivery.match',{...f.match,matched:false,supplyRevision:5})).data.error.code,'reservation_review_required');
 assert.equal((await f.send({...set,body:{...r,quantity:f.quantity(1)}})).data.error.code,'key_reused');
 assert.equal((await f.write('delivery.reserve',{...r,supplyRevision:5,quantity:f.quantity(1)})).data.error.code,'stale_supply');
 const ordinary={...r,supplyRevision:5,groupId:f.plates.id,quantity:f.quantity(3)};
 const contender=await Promise.all([f.write('delivery.reserve',ordinary),f.write('delivery.reserve',ordinary)]);
 assert.deepEqual(contender.map(v=>v.status).sort(),[200,409]);
 const ordinaryId=ok(contender.find(v=>v.status===200)).operationId;
 ok(await f.write('delivery.usable',{...f.usable,supplyRevision:6,predecessorId:f.usable.observationId,
   observationId:randomUUID(),usable:f.quantity(1)}));
 const [shortPlates,shortLunch]=await readRows();
 assert.equal(shortPlates.reservations[0].backed.numerator,'0');
 assert.equal(shortLunch.reservations[0].backed.numerator,'1');
 assert.ok(shortPlates.issues.includes('reservationShortfall') && shortLunch.issues.includes('reservationShortfall'));
 const release=(pin,groupId,supplyRevision)=>f.write('delivery.reserve',{...r,groupId,predecessorId:pin,supplyRevision,quantity:null});
 const fewer=ok(await f.write('delivery.reserve',{...ordinary,supplyRevision:7,predecessorId:ordinaryId,quantity:f.quantity(2)}));
 const [stillShort]=await readRows();
 assert.equal(stillShort.reservations[0].requested.numerator,'2');assert.equal(stillShort.reservations[0].backed.numerator,'0');
 assert.equal((await f.write('delivery.reserve',{...ordinary,supplyRevision:8,predecessorId:fewer.operationId})).status,409);
 const earlier=(await f.delivery()).sources[0].usable;
 const unknown=ok(await f.write('delivery.usable',{...earlier,supplyRevision:8,predecessorId:earlier.observationId,observationId:randomUUID(),usable:null}));
 assert.equal(unknown.supplyRevision,9);
 const update=ok(await f.write('delivery.reserve',{...r,supplyRevision:9,predecessorId:pinId,quantity:f.quantity(1)}));
 ok(await release(fewer.operationId,f.plates.id,10));
 const released=ok(await release(update.operationId,f.lunch.id,11));
 ok(await f.write('delivery.match',{...f.match,matched:false,supplyRevision:12}));
 assert.deepEqual((await readRows()).map(n=>n.reservations),[[],[]]);
 assert.equal((await f.delivery()).sources[0].reservations.find(p=>p.groupId===f.lunch.id).reservationId,released.operationId);
 assert.equal((await f.write('delivery.reserve',{...r,supplyRevision:13,predecessorId:released.operationId})).status,409);
 ok(await f.write('delivery.match',{...f.match,supplyRevision:13}));
 const unconfirmed=(await f.delivery()).sources[0].usable;
 ok(await f.write('delivery.usable',{...unconfirmed,supplyRevision:14,predecessorId:unconfirmed.observationId,observationId:randomUUID(),usable:f.quantity(1)}));
 ok(await f.write('delivery.reserve',{...r,supplyRevision:15,predecessorId:released.operationId,quantity:f.quantity(1)}));
 await admin.query("UPDATE ritc.shop SET phase='closed' WHERE household_id=$1 AND shop_id=$2",[f.h,f.shopId]);
 assert.equal((await f.coverage()).needs[1].reservations[0].backed.numerator,'1');
 assert.equal((await f.write('delivery.reserve',{...r,supplyRevision:13})).data.error.code,'stale_supply');
 const closedHead=(await f.delivery()).sources[0].reservations.find(p=>p.groupId===f.lunch.id);
 ok(await f.write('delivery.reserve',{...r,supplyRevision:16,predecessorId:closedHead.reservationId,quantity:null}));
 assert.deepEqual((await f.coverage()).needs[1].reservations,[]);
 assert.equal(ok(await call(f.owner,f.path)).phase,'closed');
});

test('durable named reservations reject excluded food and ambiguous group splits',async()=>{
 for(const settings of [{legacyExcluded:true},{split:false}]) {
   const f=await reservationFixture(settings);
   const result=await f.write('delivery.reserve',{...f.reservation,supplyRevision:4});
   assert.equal(result.data.error.code,'reservation_review_required');
   assert.deepEqual((await f.delivery()).sources[0].reservations,[]);assert.equal((await f.delivery()).supplyRevision,4);
 }
});

test('durable named reservations on two lots respect competing sealed meals and protected priority after a correction',async()=>{
 const f=await reservationFixture({rival:true}),key={occurrenceId:f.rivalOccurrence,mealRevision:4,ingredientId:f.match.ingredientId};
 const src=ok(await f.write('delivery.register',{supplyRevision:4,placedRevision:5,lineId:f.initial.lines[0].lineId,
   segmentKey:randomUUID(),foodName:'Additional wraps',exclusionTags:[]})).sourceId;
 ok(await f.write('delivery.match',{...f.match,sourceId:src,supplyRevision:5}));
 ok(await f.write('delivery.match',{...f.match,...key,supplyRevision:6}));
 const arrival=randomUUID(),usable=randomUUID();
 ok(await f.write('delivery.arrival',{sourceId:src,supplyRevision:7,observationId:arrival,predecessorId:null,
   arrivedAt:new Date(Date.now()-1000).toISOString(),received:f.quantity(2)}));
 ok(await f.write('delivery.usable',{sourceId:src,supplyRevision:8,observationId:usable,predecessorId:null,
   arrivalObservationId:arrival,confirmedAt:new Date().toISOString(),usable:f.quantity(2)}));
 const rival={...f.reservation,...key,groupId:f.plates.id,supplyRevision:9,quantity:f.quantity(4)};
 ok(await f.write('delivery.reserve',rival));
 assert.equal((await f.write('delivery.reserve',{...f.reservation,supplyRevision:10})).status,409);
 ok(await f.write('delivery.reserve',{...f.reservation,sourceId:src,supplyRevision:10}));
 const read=async()=>ok(await call(f.owner,f.path+'/delivery-evidence/coverage')).needs;
 const current=await read();
 assert.equal(current.find(n=>n.occurrenceId===key.occurrenceId).reservations[0].backed.numerator,'4');
 assert.equal(current.find(n=>n.occurrenceId===f.match.occurrenceId && n.protected).reservations[0].backed.numerator,'2');
 ok(await f.write('delivery.usable',{sourceId:src,supplyRevision:11,observationId:randomUUID(),predecessorId:usable,
   arrivalObservationId:arrival,confirmedAt:new Date().toISOString(),usable:f.quantity(0)}));
 const corrected=await read(),lunch=corrected.find(n=>n.occurrenceId===f.match.occurrenceId && n.protected);
 assert.equal(lunch.covered.numerator,'2');assert.equal(lunch.reservations[0].backed.numerator,'0');
 const other=corrected.find(n=>n.occurrenceId===key.occurrenceId);
 assert.equal(other.covered.numerator,'3');assert.equal(other.reservations[0].backed.numerator,'3');
 assert.ok(other.issues.includes('reservationShortfall') && lunch.issues.includes('reservationShortfall'));
 assert.equal(corrected.flatMap(n=>n.allocations).reduce((total,a)=>total+BigInt(a.amount.numerator),0n),5n);
});

test('reservation erasure removes all revisions involving a former shopper without reviving an older claim',async()=>{
 const f=await reservationFixture(),body={...f.reservation,supplyRevision:4};
 const saved=f.command('delivery.reserve',body),first=ok(await f.send(saved));
 ok(await f.write('shop.transferAuthority',{newShopperId:f.planner.id}));f.snapshot.authorityEpoch++;
 assert.equal((await f.send(saved)).status,404);
 const client=await runtime.connect();
 try {
   await client.query('BEGIN');
   await client.query("SELECT set_config('app.household_id',$1,true)",[randomUUID()]);
   assert.equal((await client.query('SELECT * FROM ritc.delivery_reservation WHERE household_id=$1',[f.h])).rowCount,0);
   await assert.rejects(()=>client.query('DELETE FROM ritc.delivery_reservation'),e=>e.code==='42501');
 } finally {await client.query('ROLLBACK');client.release();}
 const correction={...body,supplyRevision:5,quantity:f.quantity(1),predecessorId:first.operationId};
 ok(await f.write('delivery.reserve',correction,f.planner));
 ok(await f.write('shop.transferAuthority',{newShopperId:f.owner.id}));f.snapshot.authorityEpoch++;
 assert.equal((await f.delivery()).sources[0].reservations[0].quantity.amount.numerator,1);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 const page=await f.delivery();
 assert.equal(page.supplyRevision,7);assert.deepEqual(page.sources[0].reservations,[]);
 assert.equal(page.sources[0].sourceId,f.sourceId);assert.equal(page.sources[0].matches.length,1);
 assert.deepEqual((await f.coverage()).needs.map(n=>n.reservations),[[],[]]);
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.delivery_reservation WHERE household_id=$1',[f.h])).rows[0].n,0);
 assert.equal((await f.send(saved)).status,409);
});

test('reviewed cook sections require the current source, explicit recipient baseline and live named seat',async()=>{
 const f=await mealFixture(), occurrenceId=f.proposal.occurrenceId;
 const command=(kind,body,base={shopRevision:3,authorityEpoch:1})=>({
   v:1,kind,body,base,clientKey:randomUUID(),shopId:f.shopId,replayWindow:f.owner.window});
 const write=c=>call(f.owner,f.base+'/commands','POST',c);
 ok(await write(command('shop.reportPlaced',{occurredAt:new Date().toISOString()},{shopRevision:2,authorityEpoch:1})));
 const ingredient='need.'+randomUUID(), label='Ana 🥣';
 const save=(amount,generated=true)=>{
   const rows=[['meal','Cena\n\ncon frijoles',false],[ingredient,amount,true],['scope','Entregas confirmadas',false],['stamp','Revisión 2',false]];
   const factIndex={version:1,source:'delivery',sections:rows.map(([key,text,unresolved])=>({key,bytes:Buffer.byteLength(text),unresolved}))};
   return command('cookCopy.save',{placedRevision:2,supplyRevision:0,occurrenceId,mealRevision:2,language:'es',
     text:rows.slice(0,-1).map(r=>r[1]).join('\n\n')+'\n'+rows.at(-1)[1],...(generated?{factIndex}:{})});
 };
 const first=save('Faltan 2 porciones'); const firstId=ok(await write(first)).copyId;
 const sent=ok(await write(command('cookCopy.markSent',{copyId:firstId,recipient:label,previousSendId:null}))).operationId;
 const second=save('Falta 1 porción'); const secondId=ok(await write(second)).copyId;
 const review={occurrenceId,copyId:secondId,previousCopyId:firstId,previousSendId:sent,recipient:label,destinationConfirmed:true};
 const check=(fields={},actor=f.owner)=>call(actor,f.path+'/cook-copies/correction','POST',{...review,...fields});
 const facts=ok(await check());assert.deepEqual(facts.currentFacts,second.body.factIndex);assert.deepEqual(facts.previousFacts,first.body.factIndex);
 assert.equal(facts.previousSendId,sent);
 assert.equal((await check({recipient:'Ana'})).status,409);
 assert.equal((await check({destinationConfirmed:false})).status,422);
 assert.equal((await check({previousSendId:randomUUID()})).status,409);
 assert.equal((await check({copyId:firstId})).status,409);
 assert.equal((await check({},f.planner)).status,404);
 const invalid=save('Invalid index');invalid.body.factIndex.sections[0].bytes--;
 assert.equal((await write(invalid)).status,422);
 const manual=ok(await write(save('Mi texto privado',false))).copyId;
 assert.equal(ok(await check({copyId:manual})).currentFacts,null);
 assert.equal((await check()).status,409);
 const manualSend=ok(await write(command('cookCopy.markSent',{copyId:manual,recipient:label,previousSendId:sent}))).operationId;
 const newer=ok(await write(save('Otra versión'))).copyId;
 assert.equal(ok(await check({copyId:newer,previousCopyId:manual,previousSendId:manualSend})).previousFacts,null);
 const latest={copyId:newer,previousCopyId:manual,previousSendId:manualSend};
 await admin.query("UPDATE ritc.billing_seat SET display_name='Different name' WHERE household_id=$1 AND member_id=$2",[f.h,f.owner.id]);
 assert.equal(ok(await check(latest)).copyId,newer);
 const state=(await admin.query('SELECT subscription FROM ritc.billing_state WHERE household_id=$1',[f.h])).rows[0].subscription;
 await admin.query('UPDATE ritc.billing_state SET subscription=$2 WHERE household_id=$1',[f.h,{...state,expiresAt:Date.now()-1000}]);
 assert.equal((await check(latest)).data.error.code,'membership_inactive');
 await admin.query('UPDATE ritc.billing_state SET subscription=$2 WHERE household_id=$1',[f.h,state]);
 ok(await write(command('delivery.register',{supplyRevision:0,placedRevision:2,lineId:f.initial.lines[0].lineId,segmentKey:randomUUID(),foodName:'Beans',exclusionTags:[]})));
 assert.equal((await check(latest)).data.error.code,'stale_base');
 await admin.query('DELETE FROM ritc.billing_seat WHERE household_id=$1 AND member_id=$2',[f.h,f.owner.id]);
 assert.equal((await check({copyId:newer,previousCopyId:manual,previousSendId:manualSend})).data.error.code,'membership_inactive');
 const history=ok(await call(f.owner,f.path+'/cook-copies?occurrenceId='+occurrenceId));
 assert.equal(history.copies.find(c=>c.copyId===firstId).text,first.body.text);
 assert.equal(history.copies.some(c=>'factIndex' in c),false);
 assert.equal(ok(await call(f.owner,f.path+'/cook-copies/baseline','POST',{recipient:label,occurrenceId})).baseline.send.sendId,manualSend);
});

test('dated cook copies keep exact sealed text; only an explicit recipient send advances its baseline',async()=>{
 const f=await mealFixture(), occurrenceId=f.proposal.occurrenceId;
 const command=(kind,body,base={shopRevision:3,authorityEpoch:1})=>({v:1,kind,body,base,clientKey:randomUUID(),shopId:f.shopId,replayWindow:f.owner.window});
 const write=(c,actor=f.owner)=>call(actor,f.base+'/commands','POST',c);
 const history=(actor=f.owner,cursor=null)=>call(actor,f.path+'/cook-copies?occurrenceId='+occurrenceId+(cursor?'&cursor='+cursor:''));
 const baseline=(recipient,actor=f.owner)=>call(actor,f.path+'/cook-copies/baseline','POST',{occurrenceId,recipient});
 const make=(text,language='en',supplyRevision=0)=>command('cookCopy.save',{placedRevision:2,supplyRevision,occurrenceId,mealRevision:2,language,text});
 const mark=(copyId,recipient,previousSendId)=>command('cookCopy.markSent',{copyId,recipient,previousSendId});
 const copy=make('  Wraps — ½ cup\nSave two.  ');
 assert.equal((await history()).status,409);
 ok(await write(command('shop.reportPlaced',{occurredAt:new Date().toISOString()},{shopRevision:2,authorityEpoch:1})));
 assert.ok(ok(await call(f.owner,f.base+'/bootstrap')).capabilities.includes('cook_copies'));
 const saved=ok(await write(copy));
 assert.equal(saved.copyId,saved.operationId);
 assert.equal(saved.disposition,'recorded');
 assert.deepEqual(ok(await write(copy)),saved);
 assert.equal((await write({...copy,body:{...copy.body,text:copy.body.text.trim()}})).data.error.code,'key_reused');
 assert.equal((await write({...make('edited'),body:{...copy.body,mealRevision:1}})).status,404);
 assert.equal((await write({...make('edited'),body:{...copy.body,occurrenceId:randomUUID()}})).status,404);
 const old=ok(await history()).copies[0];
 assert.deepEqual(old,{copyId:saved.copyId,shopId:f.shopId,occurrenceId,mealRevision:2,version:1,language:'en',text:copy.body.text,
   placedRevision:2,shopRevision:3,authorityEpoch:1,supplyRevision:0,createdAt:old.createdAt});
 assert.ok(Number.isFinite(Date.parse(old.createdAt)));assert.deepEqual(ok(await baseline('Ana')),{baseline:null});
 assert.equal((await history(f.planner)).status,404);assert.equal((await baseline('Ana',f.planner)).status,404);
 assert.equal((await write({...copy,replayWindow:f.planner.window},f.planner)).status,404);
 ok(await write(command('delivery.register',{supplyRevision:0,placedRevision:2,lineId:f.initial.lines[0].lineId,segmentKey:randomUUID(),foodName:'Wraps',exclusionTags:[]})));
 assert.equal((await write(make('Stale correction'))).data.error.code,'stale_supply');
 const updated=ok(await write(make('Guardar dos porciones.','es',1)));
 assert.deepEqual(ok(await baseline('Ana')),{baseline:null});
 const first=mark(old.copyId,' Ana ',null), sent=ok(await write(first));
 assert.deepEqual(ok(await write(first)),sent);
 assert.equal(sent.copyId,old.copyId);assert.notEqual(sent.operationId,sent.copyId);
 let last=ok(await baseline('Ana')).baseline;
 assert.deepEqual(last.copy,old);assert.deepEqual(last.send,{sendId:sent.operationId,copyId:old.copyId,recipient:'Ana',sentAt:last.send.sentAt});
 assert.ok(Number.isFinite(Date.parse(last.send.sentAt)));assert.deepEqual(ok(await baseline('Ben')),{baseline:null});
 assert.equal((await write(mark(updated.copyId,'Ana',null))).data.error.code,'stale_base');
 const contenders=[mark(updated.copyId,'Ana',sent.operationId),mark(updated.copyId,'Ana',sent.operationId)];
 const competing=await Promise.all(contenders.map(c=>write(c)));
 assert.deepEqual(competing.map(r=>r.status).sort(),[200,409]);
 last=ok(await baseline('Ana')).baseline;
 assert.equal(last.copy.version,2);assert.equal(last.copy.language,'es');assert.equal(last.copy.text,'Guardar dos porciones.');
 assert.equal(last.send.sendId,competing.find(r=>r.status===200).data.operationId);
 assert.deepEqual(ok(await write(first)),sent);assert.equal(ok(await baseline('Ana')).baseline.copy.copyId,updated.copyId);
 ok(await write(mark(old.copyId,'Ben',null)));assert.equal(ok(await baseline('Ben')).baseline.copy.copyId,old.copyId);
 assert.deepEqual(ok(await history()).copies.map(c=>c.copyId),[updated.copyId,old.copyId]);
 // Household membership and service receipt retention do not own a historical copy.
 await admin.query('DELETE FROM ritc.billing_seat WHERE household_id=$1',[f.h]);
 await admin.query('DELETE FROM ritc.operation_response WHERE household_id=$1 AND operation_id=$2',[f.h,saved.operationId]);
 assert.equal((await write(copy)).status,409);
 assert.deepEqual(ok(await baseline('Ben')).baseline.copy,old);
 for(let version=3;version<=22;version++) ok(await write(make('Reviewed version '+version,'en',1)));
 const page=ok(await history());assert.equal(page.copies.length,20);
 assert.equal(page.nextCursor,page.copies[19].copyId);
 const tail=ok(await history(f.owner,page.nextCursor));assert.deepEqual(tail.copies.map(c=>c.version),[2,1]);assert.equal(tail.nextCursor,null);
 assert.equal((await history(f.owner,randomUUID())).status,404);
 assert.equal((await write(make('   ','en',1))).status,422);
 // Shopper authority is rechecked for reads, new sends and exact retries.
 ok(await write(command('shop.transferAuthority',{newShopperId:f.planner.id})));
 assert.equal((await history()).status,404);assert.equal((await write(first)).status,404);
 assert.equal(ok(await baseline('Ben',f.planner)).baseline.copy.copyId,old.copyId);
 const wrongEpoch={...mark(old.copyId,'Fran',null),replayWindow:f.planner.window};
 assert.equal((await write(wrongEpoch,f.planner)).status,409);
 const newHead={...mark(updated.copyId,'Ben',ok(await baseline('Ben',f.planner)).baseline.send.sendId),
   replayWindow:f.planner.window,base:{shopRevision:3,authorityEpoch:2}};
 ok(await write(newHead,f.planner));assert.equal(ok(await baseline('Ben',f.planner)).baseline.copy.copyId,updated.copyId);
 const formerCopy={...make('Later private wording','en',1),replayWindow:f.planner.window,base:{shopRevision:3,authorityEpoch:2}};
 ok(await write(formerCopy,f.planner));assert.equal(ok(await history(f.planner)).copies[0].version,23);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 assert.equal(ok(await baseline('Ben',f.planner)).baseline,null); // No resurrection of the earlier head.
 assert.equal(ok(await baseline('Ana',f.planner)).baseline.copy.copyId,updated.copyId);
 assert.equal((await write(newHead,f.planner)).status,409);
 assert.equal((await write(formerCopy,f.planner)).status,409);
 assert.equal(ok(await history(f.planner)).copies[0].version,22);
 ok(await write(command('shop.transferAuthority',{newShopperId:f.owner.id},{shopRevision:3,authorityEpoch:2})));
 ok(await write({...make('Next reviewed copy','es',1),base:{shopRevision:3,authorityEpoch:3}}));
 assert.deepEqual(ok(await history()).copies.slice(0,2).map(c=>c.version),[24,22]);
});

function pantryHarness(f,shopId=f.shopId,base=f.snapshot) {
 const path=f.base+'/shops/'+shopId+'/pantry-lots',time=new Date(Date.now()-1000).toISOString();
 const stock=async()=>ok(await call(f.owner,path));
 const joint=async()=>ok(await call(f.owner,path+'/coverage'));
 const scope=async()=>{const {pantryRevision,supplyRevision}=await stock();return {pantryRevision,supplyRevision};};
 const envelope=(kind,body)=>({...f.command(kind,body),shopId,base:{...base}});
 const send=cmd=>f.send(cmd);
 const edit=async(kind,body)=>ok(await send(envelope(kind,{...await scope(),...body})));
 const preview=async(lotId,quantity)=>{
   const page=await stock(),lot=page.lots.find(l=>l.lotId===lotId);
   const row={pantryRevision:page.pantryRevision,supplyRevision:page.supplyRevision,lotId,quantity,confirmedAt:time,predecessorId:lot.observation?.observationId??null};
   const result=ok(await call(f.owner,path+'/observation-preview','POST',row));
   return {result,cmd:envelope('pantry.observe',{...row,previewDigest:result.previewDigest})};
 };
 const create=(name,tags=[])=>edit('pantry.create',{location:'freezer',storedAt:null,useFirstAt:time,foodName:name,exclusionTags:tags});
 const match={occurrenceId:f.match.occurrenceId,mealRevision:f.match.mealRevision,ingredientId:f.match.ingredientId};
 return {stock,joint,scope,envelope,send,edit,preview,create,match,time,path};
}

test('shared pantry allocates one freezer count and delivery together, previews correction and preserves explicit cook seal',async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),q=f.quantity;
 ok(await f.write('delivery.match',{...f.match,supplyRevision:4,matched:false}));
 const {lotId}=await p.create('Freezer wraps');
 assert.deepEqual((await p.stock()).lots[0],{lotId,origin:'manual',location:'freezer',storedAt:null,useFirstAt:p.time,foodName:'Freezer wraps',
   exclusionTags:[],selected:false,observation:null,matches:[],reservations:[]});
 await p.edit('pantry.select',{lotId,selected:true});
 await p.edit('pantry.match',{lotId,...p.match,matched:true});
 const rows=async()=>(await p.joint()).needs.filter(n=>n.occurrenceId===p.match.occurrenceId);
 assert((await rows()).every(n=>n.issues.includes('unconfirmed')));
 const first=await p.preview(lotId,q(5));assert.equal(first.result.needs.length,2);
 assert.equal((await p.stock()).lots[0].observation,null);
 const poisoned=structuredClone(first.cmd);poisoned.body.quantity=q(6);
 assert.equal((await p.send(poisoned)).data.error.code,'stale_supply');
 const confirmed=ok(await p.send(first.cmd));assert.deepEqual(ok(await p.send(first.cmd)),confirmed);
 const reserved=await p.edit('pantry.reserve',{lotId,...p.match,groupId:f.lunch.id,predecessorId:null,quantity:q(2)});
 const [dinner,lunch]=await rows(),num=v=>v.numerator;
 assert.deepEqual([dinner.freezer,lunch.freezer,dinner.missing,lunch.missing].map(num),['3','2','1','0']);
 assert.equal(lunch.reservations[0].reservationId,reserved.operationId);
 assert.deepEqual((await f.coverage()).needs.map(n=>n.covered.numerator),['0','0']);
 assert.equal((await p.stock()).lots[0].observation.observationId,confirmed.operationId);
 const old=await p.scope();
 ok(await f.write('delivery.usable',{...f.usable,supplyRevision:5,observationId:randomUUID(),predecessorId:f.usable.observationId,usable:q(1)}));
 ok(await f.write('delivery.match',{...f.match,supplyRevision:6}));
 const both=await rows();assert.deepEqual(both.map(n=>n.missing.numerator),['0','0']);
 assert.equal(both[0].delivered.numerator,'1');assert.equal(both[0].freezer.numerator,'3');
 assert.deepEqual(both[0].allocations.map(a=>a.kind).sort(),['delivery','freezer']);
 assert.equal((await f.coverage()).needs.find(n=>n.protected).covered.numerator,'1');
 const copy={placedRevision:(await f.delivery()).placedRevision,supplyRevision:7,pantryRevision:old.pantryRevision,
   occurrenceId:p.match.occurrenceId,mealRevision:p.match.mealRevision,language:'en',text:'Keep two lunches.'};
 assert.equal((await f.write('cookCopy.save',copy)).data.error.code,'stale_supply');
 const fresh=await p.scope();ok(await f.write('cookCopy.save',{...copy,...fresh}));
 const hist=ok(await call(f.owner,f.path+'/cook-copies?occurrenceId='+p.match.occurrenceId));
 assert.equal(hist.copies[0].pantryRevision,fresh.pantryRevision);
 for(const quantity of [q(0),null]){
   const next=await p.preview(lotId,quantity);assert.equal(next.result.needs.length,2);
   ok(await p.send(next.cmd));const current=await rows();assert.equal(current[1].reservations[0].backed.numerator,'0');
   assert(current[1].issues.includes('reservationShortfall'));assert.equal(current[1].issues.includes('unconfirmed'),quantity===null);
 }
 const shrink=await p.edit('pantry.reserve',{lotId,...p.match,groupId:f.lunch.id,predecessorId:reserved.operationId,quantity:q(1)});
 await p.edit('pantry.reserve',{lotId,...p.match,groupId:f.lunch.id,predecessorId:shrink.operationId,quantity:null});
 const wrong=await call(f.planner,p.path);assert.equal(wrong.status,404);
 assert.equal((await call(f.planner,p.path+'/coverage')).status,404);
 ok(await f.write('shop.transferAuthority',{newShopperId:f.planner.id}));assert.equal((await p.send(first.cmd)).status,404);
});

test('stored delivery retains one physical count across two shops and protects other commitments during carryover',async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),q=f.quantity;
 const alias=await p.edit('pantry.storeDelivery',{sourceId:f.sourceId,location:'freezer',storedAt:p.time,useFirstAt:null});
 assert.equal(alias.lotId,f.sourceId);assert.equal((await p.stock()).lots[0].observation.quantity.amount.numerator,5);
 await p.edit('pantry.select',{lotId:alias.lotId,selected:true});
 const duplicate=p.envelope('pantry.match',{...await p.scope(),lotId:alias.lotId,...p.match,matched:true});
 assert.equal((await p.send(duplicate)).data.error.code,'reservation_review_required');
 // Create a second, independent sealed shop; reuse the same client occurrence/ingredient UUIDs deliberately.
 const otherShop=await f.shop(),otherBase={shopRevision:1,authorityEpoch:1},other=pantryHarness(f,otherShop,otherBase);
 const initial=ok(await call(f.owner,f.base+'/shops/'+otherShop)),meal=structuredClone(f.meal);
 meal.planning.groups=[f.plates];meal.planning.ingredients[0].groupIds=[f.plates.id];meal.planning.ingredients[0].quantity=q(4);delete meal.planning.bindings;
 ok(await f.send(other.envelope('shop.patch',{quote:initial.quote,lines:initial.lines,mealEdit:{occurrenceId:p.match.occurrenceId,baseMealRevision:null,meal}})));
 otherBase.shopRevision++;
 ok(await f.send(other.envelope('shop.reportPlaced',{occurredAt:p.time})));otherBase.shopRevision++;
 const m={...p.match,mealRevision:2};
 assert.equal((await other.stock()).lots[0].selected,false);assert.deepEqual((await other.stock()).lots[0].matches,[]);
 await other.edit('pantry.select',{lotId:f.sourceId,selected:true});await other.edit('pantry.match',{lotId:f.sourceId,...m,matched:true});
 assert.equal((await other.joint()).needs[0].covered.numerator,'0');
 assert.equal((await other.send(other.envelope('pantry.reserve',{...await other.scope(),lotId:f.sourceId,...m,groupId:f.plates.id,quantity:q(1),predecessorId:null}))).data.error.code,'reservation_review_required');
 // Give one unit of physical surplus by correcting origin usable to six and raising received to seven.
 const arrival=randomUUID();
 ok(await f.write('delivery.arrival',{sourceId:f.sourceId,supplyRevision:4,observationId:arrival,predecessorId:f.usable.arrivalObservationId,arrivedAt:p.time,received:q(7)}));
 assert.equal((await other.stock()).lots[0].observation.quantity,null);
 ok(await f.write('delivery.usable',{...f.usable,supplyRevision:5,observationId:randomUUID(),predecessorId:f.usable.observationId,arrivalObservationId:arrival,usable:q(7)}));
 const one=(await other.joint()).needs[0];assert.deepEqual([one.covered.numerator,one.freezer.numerator,one.missing.numerator],['1','1','3']);
 assert.equal((await other.stock()).lots[0].observation.quantity.amount.numerator,7);
 assert((await p.joint()).needs.filter(n=>n.occurrenceId===p.match.occurrenceId).every(n=>n.missing.numerator==='0'));
 const pin=await other.edit('pantry.reserve',{lotId:f.sourceId,...m,groupId:f.plates.id,quantity:q(1),predecessorId:null});
 assert.equal((await other.joint()).needs[0].reservations[0].reservationId,pin.operationId);
 assert.equal((await p.stock()).lots[0].reservations.length,0);
 const manual=(await p.create('Shared wraps')).lotId;
 await other.edit('pantry.select',{lotId:manual,selected:true});await other.edit('pantry.match',{lotId:manual,...m,matched:true});
 const correction=await p.preview(manual,q(2));
 assert.equal(correction.result.otherShopsAffected,true);assert.deepEqual(correction.result.needs,[]);
 assert(!JSON.stringify(correction.result).includes(otherShop));
 ok(await p.send(correction.cmd));assert.equal((await other.joint()).needs[0].missing.numerator,'1');
 const excluded=(await p.create('Legacy wraps')).lotId;
 await p.edit('pantry.select',{lotId:excluded,selected:true});await p.edit('pantry.match',{lotId:excluded,...p.match,matched:true});
 // Preserve read-side coverage of a pre-fix bad edge without accepting a new one.
 await admin.query('UPDATE ritc.pantry_lot SET exclusion_tags=$3 WHERE household_id=$1 AND lot_id=$2',[f.h,excluded,['sesame']]);
 const e=await p.preview(excluded,q(30));ok(await p.send(e.cmd));
 const excludedNeeds=(await p.joint()).needs.filter(n=>n.occurrenceId===p.match.occurrenceId);
 assert(excludedNeeds.every(n=>n.issues.includes('exclusion') && !n.allocations.some(a=>a.sourceId===excluded)));
});

test('shared pantry corrections serialize competing reviews, reject stale predecessors and isolate household reads',async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),{lotId}=await p.create('Private count'),q=f.quantity;
 const [a,b]=await Promise.all([p.preview(lotId,q(4)),p.preview(lotId,q(6))]);
 const result=await Promise.all([p.send(a.cmd),p.send(b.cmd)]);
 assert.deepEqual(result.map(r=>r.status).sort(),[200,409]);
 const i=result.findIndex(r=>r.status===200),winner=i===0?a:b,loser=i===0?b:a;
 assert.equal(result[1-i].data.error.code,'stale_supply');
 assert.deepEqual(ok(await p.send(winner.cmd)),ok(result[i]));
 const page=await p.stock();assert.equal(page.lots[0].observation.observationId,result[i].data.operationId);
 assert.equal(page.pantryRevision,winner.cmd.body.pantryRevision+1);
 const {previewDigest,...stale}=loser.cmd.body;
 assert.equal((await call(f.owner,p.path+'/observation-preview','POST',{...stale,...await p.scope()})).data.error.code,'stale_supply');
 assert.equal((await call(f.planner,p.path+'/observation-preview','POST',stale)).status,404);
 const db=await runtime.connect();
 try{
   await db.query('BEGIN');await db.query("SELECT set_config('app.household_id',$1,true)",[randomUUID()]);
   for(const table of ['pantry_lot','pantry_event']) assert.equal((await db.query('SELECT 1 FROM ritc.'+table+' WHERE household_id=$1',[f.h])).rowCount,0);
   await assert.rejects(db.query('DELETE FROM ritc.pantry_event'),e=>e.code==='42501');
 }finally{await db.query('ROLLBACK');db.release();}
});

const emptyRecoveryPublication=()=>({recoveryRevision:0,contextRevision:0,meals:[],usedNeedIds:[],usedRevisionIds:[]});
async function realRecoveryRead(f,shopId=f.shopId,publications=new Map(),actor=f.owner) {
 const {loadSharedRecoveryBasis,readSharedRecoveryContext,readSharedRecoveryCoverage}=await import('../dist/shared-recovery-basis.js');
 const {projectRecovery}=await import('../dist/recovery-domain.js');
 return repo.transaction(f.h,async(db,now)=>{
   const member=await repo.member(db,f.h,{issuer,subject:actor.subject}),ctx={db,now,householdId:f.h,member,selectedShopId:shopId};
   const shop=await repo.shop(ctx,shopId),load=async(_,id)=>publications.get(id)??emptyRecoveryPublication();
   const basis=await loadSharedRecoveryBasis(ctx,shop,load);
   return {basis,projection:projectRecovery(basis,now.toISOString()),context:await readSharedRecoveryContext(ctx,shop,load),coverage:await readSharedRecoveryCoverage(ctx,shop,load)};
 });
}

test('trusted recovery basis reads real freezer history, preserves Tuesday and protects two lunch portions on Wednesday',async()=>{
 const f=await reservationFixture({rival:true,rivalDay:'2026-11-03',day:'2026-11-04'}),p=pantryHarness(f),q=f.quantity;
 ok(await f.write('delivery.match',{...f.match,supplyRevision:4,matched:false}));
 const {lotId}=await p.create('Frozen wraps');
 const unused=(await p.create('Unselected private batch')).lotId;
 await p.edit('pantry.select',{lotId,selected:true});
 await p.edit('pantry.match',{lotId,...p.match,matched:true});
 const first=await p.preview(lotId,q(5));ok(await p.send(first.cmd));
 const reservation=await p.edit('pantry.reserve',{lotId,...p.match,groupId:f.lunch.id,predecessorId:null,quantity:q(2)});
 const before=await realRecoveryRead(f),wed=before.basis.meals.find(m=>m.occurrenceId===p.match.occurrenceId),
   tue=before.basis.meals.find(m=>m.occurrenceId===f.rivalOccurrence);
 assert.equal(wed.day,'2026-11-04');assert.equal(tue.day,'2026-11-03');assert.equal(wed.due,null);assert.equal(wed.zone,null);
 assert.equal(before.basis.arrivals.filter(a=>a.sourceId===lotId).length,0);
 assert.equal(before.basis.pantryObservations.length,1);assert.equal(before.basis.pantryObservations[0].id,(await p.stock()).lots.find(l=>l.lotId===lotId).observation.observationId);
 assert(!before.context.sourceOptions.some(o=>o.sourceId===unused));
 assert.equal(before.context.sourceOptions.find(o=>o.sourceId===lotId).kind,'freezer');
 const [ordinary,protectedLunch]=wed.needs;
 assert.equal(protectedLunch.priority,'protected');assert.deepEqual(before.basis.reservations,[{id:reservation.operationId,sourceId:lotId,needId:protectedLunch.id,quantity:q(2)}]);
 const demands=m=>before.projection.demands.filter(d=>m.needs.some(n=>n.id===d.needId));
 assert.deepEqual(demands(wed).map(d=>[d.allocated.numerator,d.shortfall.numerator]),[['3','1'],['2','0']]);
 const {previewRecovery,recoveryDigest}=await import('../dist/recovery-domain.js');
 const next={...wed,title:'Repaired Wednesday',revisionId:randomUUID(),needs:[{...ordinary,id:randomUUID(),quantity:q(3)},protectedLunch]};
 const intent={occurrenceId:wed.occurrenceId,targetDigest:recoveryDigest(wed),replacement:next,reviewedAt:before.context.asOf,repeatOfOccurrenceId:null,
   agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true};
 const preview=await repo.transaction(f.h,async(db,now)=>{
   const member=await repo.member(db,f.h,{issuer,subject:f.owner.subject}),ctx={db,now,householdId:f.h,member};
   const shop=await repo.shop(ctx,f.shopId),{loadSharedRecoveryDecisionBasis}=await import('../dist/shared-recovery-basis.js');
   const {basis,verifyReplacementCoverage}=await loadSharedRecoveryDecisionBasis(ctx,shop,async()=>emptyRecoveryPublication());
   return verifyReplacementCoverage(previewRecovery(basis,{v:1,base:basis.base,intent},now.toISOString()));
 });
 assert.equal(preview.timingConfirmed,false);assert.equal(preview.consentSatisfied,true);
 assert.deepEqual(preview.after.meals.find(m=>m.occurrenceId===tue.occurrenceId),tue);
 assert.deepEqual(preview.after.demands.filter(d=>tue.needs.some(n=>n.id===d.needId)),demands(tue));
 const published=new Map([[f.shopId,{...emptyRecoveryPublication(),recoveryRevision:1,meals:[next],usedNeedIds:[ordinary.id],usedRevisionIds:[wed.revisionId]}]]);
 const current=await realRecoveryRead(f,f.shopId,published);
 assert.equal(current.context.meals.find(m=>m.occurrenceId===wed.occurrenceId).title,next.title);
 assert.equal(current.context.mealSources.find(m=>m.occurrenceId===wed.occurrenceId).sealedRevisionId,wed.revisionId);
 assert.deepEqual(current.coverage.needs.filter(n=>n.occurrenceId===wed.occurrenceId).map(n=>n.missing.numerator),['0','0']);
 assert.equal((await f.delivery()).meals.find(m=>m.occurrenceId===wed.occurrenceId).meal.title,f.meal.title);
 const edit=await p.preview(lotId,q(1));ok(await p.send(edit.cmd));
 const reduced=await realRecoveryRead(f,f.shopId,published);
 assert.deepEqual(reduced.basis.pantryObservations.map(h=>h.predecessorId),[null,current.basis.pantryObservations[0].id]);
 assert.equal(reduced.coverage.needs.find(n=>n.needId===protectedLunch.id).reservations[0].backed.numerator,'1');
 await assert.rejects(realRecoveryRead(f,f.shopId,published,f.planner),e=>e.status===404);
 const erased=new Map([[f.shopId,{...emptyRecoveryPublication(),recoveryRevision:2,removedOccurrences:[wed.occurrenceId]}]]);
 assert(!(await realRecoveryRead(f,f.shopId,erased)).context.meals.some(m=>m.occurrenceId===wed.occurrenceId));
});

test('trusted recovery basis carries a genuine foreign delivery once and publishes only scoped current needs and stock',async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),q=f.quantity;
 await p.edit('pantry.storeDelivery',{sourceId:f.sourceId,location:'freezer',storedAt:null,useFirstAt:null});
 const otherId=await f.shop(),otherBase={shopRevision:1,authorityEpoch:1},other=pantryHarness(f,otherId,otherBase);
 const initial=ok(await call(f.owner,f.base+'/shops/'+otherId)),meal=structuredClone(f.meal);
 meal.title='Later household dinner';meal.planning.groups=[f.plates];meal.planning.ingredients[0].groupIds=[f.plates.id];
 meal.planning.ingredients[0].quantity=q(4);delete meal.planning.bindings;
 ok(await f.send(other.envelope('shop.patch',{quote:initial.quote,lines:initial.lines,mealEdit:{occurrenceId:p.match.occurrenceId,baseMealRevision:null,meal}})));
 otherBase.shopRevision++;ok(await f.send(other.envelope('shop.reportPlaced',{occurredAt:p.time})));otherBase.shopRevision++;
 assert.deepEqual((await realRecoveryRead(f,otherId)).context.sourceOptions,[]);
 await other.edit('pantry.select',{lotId:f.sourceId,selected:true});
 await other.edit('pantry.match',{lotId:f.sourceId,...p.match,mealRevision:2,matched:true});
 const before=await realRecoveryRead(f,otherId);
 assert.equal(before.basis.sources[0].shopId,f.shopId);assert.equal(before.basis.sources[0].origin.kind,'delivery');
 assert.equal(before.basis.arrivals[0].shopId,f.shopId);assert.equal(before.basis.usable[0].arrivalObservationId,f.usable.arrivalObservationId);
 assert.deepEqual(before.basis.selectedCarrySourceIds,[f.sourceId]);assert.deepEqual(before.basis.carrySupplyRevisions,[{shopId:f.shopId,supplyRevision:4}]);
 assert.deepEqual(before.basis.foreignHolds,[{sourceId:f.sourceId,quantity:{unit:'count',amount:{numerator:'5',denominator:'1'}}}]);
 assert.equal(before.projection.demands[0].shortfall.numerator,'4');
 for(const response of [before.context,before.coverage,before.projection]){
   assert(!JSON.stringify(response).includes(f.shopId));assert(!JSON.stringify(response).includes(f.usable.observationId));
 }
 const old=(await realRecoveryRead(f)).context.meals.find(m=>m.occurrenceId===p.match.occurrenceId);
 const accepted={...old,revisionId:randomUUID(),needs:old.needs.map(n=>n.priority==='protected'?n:{...n,id:randomUUID(),matchedSourceIds:[]})};
 const loaded=new Map([[f.shopId,{...emptyRecoveryPublication(),recoveryRevision:1,meals:[accepted]}]]);
 const after=await realRecoveryRead(f,otherId,loaded);
 assert.equal(after.basis.foreignHolds[0].quantity.amount.numerator,'2');
 assert.equal(after.projection.demands[0].allocated.numerator,'3');
 assert.equal(after.coverage.needs[0].freezer.numerator,'3');
 // Restoring the earlier shop's source match would take all three already
 // allocated wraps from the later dinner. The single-shop domain preview is
 // deliberately unresolved and can be agreed to; the actual household plan vetoes it.
 await repo.transaction(f.h,async(db,now)=>{
   const member=await repo.member(db,f.h,{issuer,subject:f.owner.subject}),ctx={db,now,householdId:f.h,member};
   const shop=await repo.shop(ctx,f.shopId),{loadSharedRecoveryDecisionBasis}=await import('../dist/shared-recovery-basis.js');
   const {previewRecovery,recoveryDigest}=await import('../dist/recovery-domain.js');
   const {basis,verifyReplacementCoverage}=await loadSharedRecoveryDecisionBasis(ctx,shop,async(_,id)=>loaded.get(id)??emptyRecoveryPublication());
   const previous=basis.meals.find(m=>m.occurrenceId===old.occurrenceId),replacement={...previous,revisionId:randomUUID(),
     needs:previous.needs.map(n=>n.priority==='protected'?n:{...n,id:randomUUID(),matchedSourceIds:[f.sourceId]})};
   const intent={occurrenceId:previous.occurrenceId,targetDigest:recoveryDigest(previous),replacement,reviewedAt:now.toISOString(),
     repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true};
   const preview=previewRecovery(basis,{v:1,base:basis.base,intent},now.toISOString());
   assert.equal(preview.consentSatisfied,true);assert.equal(preview.foodConfirmed,false);
   assert.throws(()=>verifyReplacementCoverage(preview),e=>e.code==='steals_food');
 });
 // Different shops can issue identical client observation UUIDs for independent
 // physical lots. Each usable count must still bind to its actual shop/source.
 const local=ok(await f.send(other.envelope('delivery.register',{supplyRevision:0,placedRevision:2,lineId:initial.lines[0].lineId,
   segmentKey:randomUUID(),foodName:'Separate local wraps',exclusionTags:[]}))).sourceId;
 ok(await f.send(other.envelope('delivery.arrival',{sourceId:local,supplyRevision:1,observationId:f.usable.arrivalObservationId,predecessorId:null,
   arrivedAt:p.time,received:q(1)})));
 ok(await f.send(other.envelope('delivery.usable',{sourceId:local,supplyRevision:2,observationId:f.usable.observationId,predecessorId:null,
   confirmedAt:p.time,arrivalObservationId:f.usable.arrivalObservationId,usable:q(1)})));
 const colliding=await realRecoveryRead(f,otherId,loaded);
 assert.equal(colliding.basis.usable.filter(r=>r.id===f.usable.observationId).length,2);
 assert.equal(colliding.projection.demands[0].allocated.numerator,'3');
 // A deliberately removed selection cannot leak its previous food ID through
 // a retained replacement. The meal stays readable with its shortage open.
 await other.edit('pantry.match',{lotId:f.sourceId,...p.match,mealRevision:2,matched:false});
 await other.edit('pantry.select',{lotId:f.sourceId,selected:false});
 const later=before.context.meals[0],saved={...later,revisionId:randomUUID(),needs:later.needs.map(n=>({...n,id:randomUUID(),foodId:f.sourceId,matchedSourceIds:[f.sourceId]}))};
 loaded.set(otherId,{...emptyRecoveryPublication(),recoveryRevision:1,meals:[saved]});
 const removed=await realRecoveryRead(f,otherId,loaded);
 assert.equal(removed.basis.meals[0].needs[0].foodId,null);assert.deepEqual(removed.basis.meals[0].needs[0].matchedSourceIds,[]);
 assert.equal(removed.projection.demands[0].shortfall.numerator,'4');
});

test('trusted recovery basis guards retired legacy targets and previews the current recipe before recording a correction',async()=>{
 const {recordCurrentDelivery,recordCurrentPantry,previewCurrentPantryObservation,readSharedRecoveryCoverage}=await import('../dist/shared-recovery-basis.js');
 const f=await reservationFixture(),p=pantryHarness(f),q=f.quantity;
 const {lotId}=await p.create('Separate freezer batch');await p.edit('pantry.select',{lotId,selected:true});
 const physical=await p.preview(lotId,q(3));ok(await p.send(physical.cmd));
 const pin=ok(await f.write('delivery.reserve',{...f.reservation,supplyRevision:4}));
 const released=ok(await f.write('delivery.reserve',{...f.reservation,supplyRevision:5,quantity:null,predecessorId:pin.operationId}));
 const original=(await realRecoveryRead(f)).context.meals.find(m=>m.occurrenceId===f.match.occurrenceId),
   changedIngredient=randomUUID(),replacement={...original,revisionId:randomUUID(),needs:original.needs.map(n=>n.priority==='protected'?n:
     {...n,id:randomUUID(),ingredientId:changedIngredient,matchedSourceIds:[lotId],quantity:q(3)})};
 const load=async()=>({...emptyRecoveryPublication(),recoveryRevision:1,meals:[replacement]});
 const next=await p.preview(lotId,q(1)),{previewDigest,...observation}=next.cmd.body;
 const run=fn=>repo.transaction(f.h,async(db,now)=>{
   const member=await repo.member(db,f.h,{issuer,subject:f.owner.subject}),ctx={db,now,householdId:f.h,member,selectedShopId:f.shopId};
   const shop=await repo.shop(ctx,f.shopId);
   // Exercise the command handler and both projections on actual transaction rows.
   // The enclosing repository normally writes a receipt after this hook returns.
   await db.query('SAVEPOINT review_change');
   try{return await fn(ctx,shop);}finally{await db.query('ROLLBACK TO SAVEPOINT review_change');}
 });
 const result=await run((ctx,shop)=>previewCurrentPantryObservation(ctx,shop,observation,load));
 assert.equal(result.needs.length,1);assert.equal(result.needs[0].ingredientId,changedIngredient);
 assert.deepEqual([result.needs[0].beforeMissing.numerator,result.needs[0].afterMissing.numerator],['0','2']);
 assert.notEqual(result.previewDigest,previewDigest);
 await assert.rejects(run((ctx,shop)=>recordCurrentPantry(ctx,shop,'pantry.observe',next.cmd.body,randomUUID(),load)),e=>e.code==='stale_supply');
 await run(async(ctx,shop)=>{
   await recordCurrentPantry(ctx,shop,'pantry.observe',{...observation,previewDigest:result.previewDigest},randomUUID(),load);
   const report=await readSharedRecoveryCoverage(ctx,shop,load),current=report.needs.find(n=>n.ingredientId===changedIngredient);
   assert.deepEqual(current.missing,result.needs[0].afterMissing);
 });
 await assert.rejects(run((ctx,shop)=>recordCurrentDelivery(ctx,shop,'delivery.reserve',{...f.reservation,
   quantity:q(1),supplyRevision:6,groupId:f.plates.id},randomUUID(),load)),e=>e.code==='stale_supply');
 await run(async(ctx,shop)=>{
   const id=randomUUID();
   await recordCurrentDelivery(ctx,shop,'delivery.reserve',{...f.reservation,supplyRevision:6,predecessorId:released.operationId},id,load);
   const report=await readSharedRecoveryCoverage(ctx,shop,load);
   assert.equal(report.needs.find(n=>n.needId===original.needs.find(n=>n.priority==='protected').id).reservations[0].reservationId,id);
 });
});

test('shopper previews and publishes one actual meal replacement after pickup while checkout and other needs stay intact',async()=>{
 const f=await reservationFixture({rival:true}),path=f.path+'/meal-recovery';
 const immutable=async()=> (await admin.query(`SELECT revision,digest,snapshot FROM ritc.shop_snapshot
   WHERE household_id=$1 AND shop_id=$2 ORDER BY revision`,[f.h,f.shopId])).rows;
 const sealed=await immutable(),financialBefore=ok(await call(f.owner,f.path+'/financial-evidence'));
 const desk=ok(await call(f.owner,path)),target=desk.meals.find(m=>m.occurrenceId===f.rivalOccurrence);
 assert(target);assert.equal(target.zone,null);assert.equal(target.due,null);
 const pantryRevision=desk.base.pantryRevision;
 const replacement={...target,title:'Reviewed bean dinner',revisionId:randomUUID(),needs:target.needs.map(n=>({
   ...n,id:randomUUID(),ingredientId:randomUUID(),name:'Cooked beans',quantity:f.quantity(4),foodId:null,matchedSourceIds:[]
 }))};
 const input={v:1,base:desk.base,intent:{occurrenceId:target.occurrenceId,targetDigest:desk.targetDigests.find(d=>d.occurrenceId===target.occurrenceId).digest,
   replacement,reviewedAt:desk.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:true,agreesToExtraTrip:false,acceptsUnresolved:true}};
 const donor=desk.meals.find(m=>m.occurrenceId!==target.occurrenceId);
 const fakeRepeat=structuredClone(input);fakeRepeat.intent.repeatOfOccurrenceId=donor.occurrenceId;fakeRepeat.intent.agreesToRepeat=true;
 assert.equal((await call(f.owner,path+'/preview','POST',fakeRepeat)).data.error.code,'repeat_changed');
 const sameTitle=structuredClone(input);sameTitle.intent.replacement.title='  '+donor.title.toUpperCase()+'  ';
 sameTitle.intent.proposesExtraTrip=false;
 const repeated=ok(await call(f.owner,path+'/preview','POST',sameTitle));
 assert.equal(repeated.repeatRequired,true);assert.equal(repeated.consentSatisfied,false);
 const denied=ok(await call(f.owner,path+'/preview','POST',input));assert.equal(denied.consentSatisfied,false);
 const apply=(review,input)=>f.command('mealRecovery.apply',{...input,previewId:review.previewId,previewDigest:review.previewDigest});
 assert.equal((await f.send(apply(denied,input))).data.error.code,'meal_agreement_required');
 assert.deepEqual((await immutable()),sealed);
 input.intent.agreesToExtraTrip=true;
 const preview=ok(await call(f.owner,path+'/preview','POST',input));assert.equal(preview.consentSatisfied,true);
 assert.equal(preview.feasible,false);assert.equal(preview.timingConfirmed,false);
 assert.equal(preview.after.meals.find(m=>m.occurrenceId===target.occurrenceId).title,replacement.title);
 const unaffected=desk.meals.filter(m=>m.occurrenceId!==target.occurrenceId).flatMap(m=>m.needs.map(n=>n.id));
 for(const id of unaffected) assert.deepEqual(preview.after.demands.find(n=>n.needId===id),preview.before.demands.find(n=>n.needId===id));
 assert.deepEqual(preview.after.demands.find(n=>n.needId===replacement.needs[0].id).shortfall,{numerator:'4',denominator:'1'});
 assert.deepEqual(ok(await call(f.owner,path)).meals,desk.meals); // Preview does not apply the meal.
 assert.equal((await call(f.planner,path)).status,404);
 const otherDevice={...f.owner};await enroll(otherDevice,f.h);
 const original=apply(preview,input);
 assert.equal((await f.send({...original,replayWindow:otherDevice.window},otherDevice)).data.error.code,'refresh_required');
 const changed=structuredClone(original);changed.body.intent.replacement.title='Unreviewed';assert.equal((await f.send(changed)).status,409);
 const another=ok(await call(f.owner,path+'/preview','POST',input));
 const competing=apply(another,input);
 const [a,b]=await Promise.all([f.send(original),f.send(competing)]);
 const success=[a,b].find(r=>r.status===200),conflict=[a,b].find(r=>r.status===409);assert(success&&conflict);
 const winner=a.status===200?original:competing;
 // Re-submit the original accepted intent exactly. The losing client must refresh.
 assert.deepEqual(ok(await f.send(winner)),success.data);
 assert.equal(success.data.occurrenceId,target.occurrenceId);assert.equal(success.data.revisionId,replacement.revisionId);
 assert.equal(success.data.recoveryRevision,1);assert.equal(success.data.shopRevision,desk.base.shopRevision);
 const current=ok(await call(f.owner,path));assert.equal(current.base.recoveryRevision,1);
 assert.equal(current.base.pantryRevision,pantryRevision+1);
 assert.deepEqual(current.meals.find(m=>m.occurrenceId===target.occurrenceId),replacement);
 for(const m of desk.meals.filter(x=>x.occurrenceId!==target.occurrenceId)) assert.deepEqual(current.meals.find(x=>x.occurrenceId===m.occurrenceId),m);
 const effective=ok(await call(f.owner,path+'/coverage'));
 assert.deepEqual(effective.needs.find(n=>n.needId===replacement.needs[0].id).missing,{numerator:'4',denominator:'1'});
 const oldSave={occurrenceId:target.occurrenceId,mealRevision:target.sourceMealRevision,placedRevision:desk.placedRevision,
   supplyRevision:current.base.supplyRevision,pantryRevision:current.base.pantryRevision,language:'es',text:'Se necesitan cuatro porciones.'};
 assert.equal((await f.write('cookCopy.save',oldSave)).data.error.code,'stale_meal');
 assert.equal((await f.write('cookCopy.save',{...oldSave,revisionId:randomUUID(),recoveryRevision:1})).data.error.code,'stale_meal');
 const copy=ok(await f.write('cookCopy.save',{...oldSave,revisionId:replacement.revisionId,recoveryRevision:1}));
 const saved=ok(await call(f.owner,f.path+'/cook-copies?occurrenceId='+target.occurrenceId)).copies[0];
 assert.equal(saved.copyId,copy.copyId);assert.equal(saved.revisionId,replacement.revisionId);assert.equal(saved.recoveryRevision,1);
 assert.equal(saved.text,oldSave.text);
 assert.deepEqual(await immutable(),sealed);
 assert.deepEqual(ok(await call(f.owner,f.path+'/financial-evidence')).sourceVersion,financialBefore.sourceVersion);
 assert.equal((await f.delivery()).meals.find(m=>m.occurrenceId===target.occurrenceId).meal.title,target.title);
 const weekPath=f.path+'/meal-plan?view=week';
 const week=ok(await call(f.planner,weekPath));
 assert.equal(week.phase,'placed');
 const accepted=week.meals.find(m=>m.occurrenceId===target.occurrenceId);
 assert.deepEqual(accepted.meal,{title:replacement.title,day:replacement.day,portions:replacement.portions,
   kind:'dinner',protected:(await f.delivery()).meals.find(m=>m.occurrenceId===target.occurrenceId).meal.protected});
 assert.deepEqual(week.proposals,[]);
 assert.equal((await call(f.planner,path)).status,404);
 const forbiddenMove={proposalId:randomUUID(),occurrenceId:accepted.occurrenceId,day:'2026-12-12',shopRevision:week.shopRevision,
   authorityEpoch:week.authorityEpoch,grantRevision:week.grantRevision};
 assert.equal((await call(f.planner,f.path+'/meal-plan/proposals','POST',forbiddenMove)).status,404);
 ok(await call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:week.authorityEpoch,grantRevision:week.grantRevision,plannerId:null}));
 assert.equal((await call(f.planner,weekPath)).status,404);
});

test('reported placement swaps the chosen dinner and compensates its exact history without rewriting checkout',async()=>{
 const f=await reservationFixture({rival:true}),path=f.path+'/meal-recovery';
 const immutable=async()=> (await admin.query(`SELECT revision,digest,snapshot FROM ritc.shop_snapshot
   WHERE household_id=$1 AND shop_id=$2 ORDER BY revision`,[f.h,f.shopId])).rows;
 const sealed=await immutable(),financial=ok(await call(f.owner,f.path+'/financial-evidence'));
 const desk=ok(await call(f.owner,path)),target=desk.meals.find(m=>m.occurrenceId===f.rivalOccurrence);
 const replacement={...target,title:'Another recipe',revisionId:randomUUID(),needs:target.needs.map(n=>({
   ...n,id:randomUUID(),ingredientId:randomUUID(),name:'Beans',foodId:null,matchedSourceIds:[],quantity:f.quantity(2)
 }))};
 const intent=(page,meal,flags)=>({v:1,base:page.base,intent:{occurrenceId:target.occurrenceId,
   targetDigest:page.targetDigests.find(d=>d.occurrenceId===target.occurrenceId).digest,replacement:meal,
   reviewedAt:page.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true,...flags}});
 const command=async body=>{
   const preview=ok(await call(f.owner,path+'/preview','POST',body));
   return f.command('mealRecovery.apply',{...body,previewId:preview.previewId,previewDigest:preview.previewDigest});
 };
 const swap=await command(intent(desk,replacement,{dinnerSwap:true}));
 const accepted=ok(await f.send(swap));assert.deepEqual(ok(await f.send(swap)),accepted);
 const swapped=ok(await call(f.owner,path));
 const other=swapped.meals.find(m=>m.occurrenceId!==target.occurrenceId);
 const later={...other,title:'Updated Thursday supper',revisionId:randomUUID(),needs:other.needs.map(n=>
   n.priority==='protected'?n:{...n,id:randomUUID(),ingredientId:randomUUID()})};
 const otherEdit=intent(swapped,later,{});
 otherEdit.intent.occurrenceId=other.occurrenceId;
 otherEdit.intent.targetDigest=swapped.targetDigests.find(d=>d.occurrenceId===other.occurrenceId).digest;
 ok(await f.send(await command(otherEdit)));
 const after=ok(await call(f.owner,path)),offer=after.undoOffers.find(o=>o.occurrenceId===target.occurrenceId);
 assert.deepEqual(offer.previous,target);assert.equal(offer.operationId,accepted.operationId);
 const restore={...target,revisionId:randomUUID()},flags={undoesSwap:offer.operationId};
 assert.equal((await call(f.owner,path+'/preview','POST',intent(after,{...restore,title:'Forged'},flags))).status,409);
 assert.equal((await call(f.owner,path+'/preview','POST',intent(after,restore,{}))).status,409);
 const inverse=await command(intent(after,restore,flags));
 const undone=ok(await f.send(inverse));assert.deepEqual(ok(await f.send(inverse)),undone);
 const final=ok(await call(f.owner,path));assert.equal(final.base.recoveryRevision,3);assert.deepEqual(final.undoOffers,[]);
 assert.deepEqual(final.meals.find(m=>m.occurrenceId===target.occurrenceId),restore);
 assert.deepEqual(final.meals.filter(m=>m.occurrenceId!==target.occurrenceId),after.meals.filter(m=>m.occurrenceId!==target.occurrenceId));
 assert.deepEqual(final.meals.find(m=>m.occurrenceId===other.occurrenceId),later);
 assert.deepEqual(await immutable(),sealed);
 assert.deepEqual(ok(await call(f.owner,f.path+'/financial-evidence')).sourceVersion,financial.sourceVersion);
 assert.equal((await call(f.owner,path+'/preview','POST',intent(final,{...restore,revisionId:randomUUID()},flags))).status,409);
});

test('free household can repair a placed dinner and erasure removes revised text without reviving an old meal',async()=>{
 const f=await fixture(),path=f.base+'/shops/'+f.shopId,commands=f.base+'/commands';
 const control={shopRevision:1,authorityEpoch:1},q={amount:{numerator:2,denominator:1},originalLiteral:'2',unit:'count'};
 const group=randomUUID(),ingredient=randomUUID(),occurrenceId=randomUUID();
 const meal={title:'Wednesday before pickup',portions:2,day:'2026-11-11',kind:'dinner',protected:false,
   planning:{groups:[{id:group,name:'Dinner',servings:q.amount,protected:false}],
     ingredients:[{id:ingredient,name:'Two wraps',quantity:q,groupIds:[group],exclusions:[]}]}};
 const submit=(actor,kind,body)=>call(actor,commands,'POST',{v:1,replayWindow:actor.window,clientKey:randomUUID(),shopId:f.shopId,kind,base:{...control},body});
 const initial=ok(await call(f.owner,path));
 ok(await submit(f.owner,'shop.patch',{quote:initial.quote,lines:initial.lines,mealEdit:{occurrenceId,baseMealRevision:null,meal}}));control.shopRevision++;
 ok(await submit(f.owner,'shop.reportPlaced',{occurredAt:new Date().toISOString()}));control.shopRevision++;
 const guest=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 guest.id=ok(await call(guest,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'Other adult'})).memberId;
 await enroll(guest,f.h);
 ok(await submit(f.owner,'shop.transferAuthority',{newShopperId:guest.id}));control.authorityEpoch++;
 const recovery=path+'/meal-recovery',desk=ok(await call(guest,recovery)),before=desk.meals[0];
 const replacement={...before,title:'Private revised dinner',revisionId:randomUUID(),needs:before.needs.map(n=>({...n,id:randomUUID(),ingredientId:randomUUID(),name:'Rice'}))};
 const request={v:1,base:desk.base,intent:{dinnerSwap:true,occurrenceId,targetDigest:desk.targetDigests[0].digest,replacement,reviewedAt:desk.asOf,repeatOfOccurrenceId:null,
   agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true}};
 const preview=ok(await call(guest,recovery+'/preview','POST',request));
 const cmd={v:1,shopId:f.shopId,base:{...control},kind:'mealRecovery.apply',clientKey:randomUUID(),replayWindow:guest.window,
   body:{...request,previewId:preview.previewId,previewDigest:preview.previewDigest}};
 const receipt=ok(await call(guest,commands,'POST',cmd));assert.equal(receipt.recoveryRevision,1);
 const current=ok(await call(guest,recovery));
 assert.deepEqual(current.undoOffers[0].previous,before);
 ok(await submit(guest,'cookCopy.save',{placedRevision:desk.placedRevision,mealRevision:before.sourceMealRevision,occurrenceId,supplyRevision:current.base.supplyRevision,
   pantryRevision:current.base.pantryRevision,recoveryRevision:1,revisionId:replacement.revisionId,language:'en',text:replacement.title}));
 const afterCopy=ok(await call(guest,recovery));assert.deepEqual(afterCopy.undoOffers,[]);
 const inverse={v:1,base:afterCopy.base,intent:{...request.intent,dinnerSwap:undefined,undoesSwap:receipt.operationId,
   targetDigest:afterCopy.targetDigests[0].digest,replacement:{...before,revisionId:randomUUID()}}};
 assert.equal((await call(guest,recovery+'/preview','POST',inverse)).status,409);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,guest.id]);
 const erasedProof=(await admin.query('SELECT current_meal,swap_before,swap_dependencies FROM ritc.meal_recovery_revision WHERE household_id=$1 AND operation_id=$2',[f.h,receipt.operationId])).rows[0];
 assert.deepEqual(erasedProof,{current_meal:null,swap_before:null,swap_dependencies:null});
 // The original placed fact is still owned by the other adult, while the live
 // recovery has been erased. No query or retry should revive its wording.
 const erased=ok(await call(guest,recovery));assert.deepEqual(erased.meals,[]);assert(erased.base.recoveryRevision>1);
 assert.equal((await call(guest,commands,'POST',cmd)).data.error.code,'refresh_required');
 assert.deepEqual(ok(await call(guest,path+'/cook-copies?occurrenceId='+occurrenceId)).copies,[]);
 assert.equal(ok(await call(guest,path+'/delivery-evidence')).meals[0].meal.title,meal.title);
 const stored=(await admin.query('SELECT current_meal,intent,decision_digest FROM ritc.meal_recovery_revision WHERE operation_id=$1',[receipt.operationId])).rows[0];
 assert.deepEqual(stored,{current_meal:null,intent:null,decision_digest:null});
});

test('accepted fallback registry tracks the exact source version and erases published copies derived from another shopper',async()=>{
 const f=await reservationFixture(),sourceShop=await f.shop(),origin=f.base+'/shops/'+sourceShop,registry=origin+'/accepted-fallbacks',recovery=f.path+'/meal-recovery';
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,clientKey:randomUUID(),shopId:sourceShop,replayWindow:f.owner.window,kind:'shop.transferAuthority',
   base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:f.planner.id}}));
 const scope=ok(await call(f.planner,registry));
 const recipe={title:'Separate recipe disclosure',portions:6,notes:'Keep the exact recipe.',sourceURL:null,exclusions:[],elapsedMinutes:null,requiredLeadMinutes:null,
   ingredients:[{id:randomUUID(),name:'Rice',notes:'Wash twice',quantity:null,exclusions:[]}]};
 const candidateId=randomUUID(),accept={v:1,clientKey:randomUUID(),shopRevision:scope.shopRevision,authorityEpoch:scope.authorityEpoch,registryRevision:0,
   action:'accept',reviewed:true,candidateId,baseRevision:null,source:{kind:'disclosed'},recipe,usual:false};
 ok(await call(f.planner,registry,'POST',accept));
 const desk=ok(await call(f.owner,recovery)),old=desk.meals.find(m=>m.occurrenceId===f.match.occurrenceId);
 const source={kind:'meal',occurrenceId:old.occurrenceId,mealRevision:old.sourceMealRevision,revisionId:old.revisionId};
 const current=ok(await call(f.owner,f.path+'/accepted-fallbacks/source','POST',{source})).recipe;
 assert.equal(current.groups.find(g=>g.protected).servings.numerator,2);assert.equal(current.ingredients.find(i=>i.groupIds[0]===f.lunch.id).quantity.amount.numerator,2);
 const next={...old,revisionId:randomUUID(),title:recipe.title,notes:recipe.notes,needs:old.needs.map(n=>n.priority==='protected'?n:{...n,id:randomUUID(),
   ingredientId:recipe.ingredients[0].id,name:'Rice',notes:'Wash twice',quantity:null,matchedSourceIds:[]})};
 const input={v:1,base:desk.base,intent:{occurrenceId:old.occurrenceId,targetDigest:desk.targetDigests.find(t=>t.occurrenceId===old.occurrenceId).digest,
   replacement:next,reviewedAt:desk.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true}};
 const preview=ok(await call(f.owner,recovery+'/preview','POST',input)),command=f.command('mealRecovery.apply',{...input,previewId:preview.previewId,previewDigest:preview.previewDigest});
 const receipt=ok(await f.send(command));
 const {loadAcceptedFallbacks,linkAcceptedFallback}=await import('../dist/shared-fallback-registry.js');
 const list=ids=>repo.transaction(f.h,db=>loadAcceptedFallbacks({db,householdId:f.h,member:{member_id:f.owner.id,kind:'adult'}},ids));
 assert.deepEqual(await list([]),[]);assert.deepEqual(await list([randomUUID()]),[]);
 assert.deepEqual((await list([candidateId])).map(x=>x.candidateId),[candidateId]);
 // The paid planner calls this helper in the same household transaction as publication.
 const link=revision=>repo.transaction(f.h,db=>linkAcceptedFallback({db,householdId:f.h,member:{member_id:f.owner.id,kind:'adult'}},receipt.operationId,candidateId,revision));
 await assert.rejects(()=>link(2),e=>e.code==='stale_fallback');await link(1);
 assert.equal((await admin.query('SELECT 1 FROM ritc.meal_recovery_source_member WHERE operation_id=$1 AND member_id=$2',[receipt.operationId,f.planner.id])).rowCount,1);
 const foreign=await fixture();
 await repo.transaction(foreign.h,async db=>{
   for(const table of ['accepted_fallback_revision','meal_recovery_fallback']){
     assert.equal((await db.query('SELECT 1 FROM ritc.'+table+' WHERE household_id=$1',[f.h])).rowCount,0);
     assert.equal((await db.query("SELECT has_table_privilege(current_user,$1,'UPDATE,DELETE') AS edits",['ritc.'+table])).rows[0].edits,false);
   }
 });
 const after=ok(await call(f.owner,recovery));const copy=ok(await f.write('cookCopy.save',{language:'en',text:recipe.notes,occurrenceId:old.occurrenceId,
   mealRevision:old.sourceMealRevision,revisionId:next.revisionId,recoveryRevision:1,placedRevision:after.placedRevision,supplyRevision:after.base.supplyRevision,pantryRevision:after.base.pantryRevision}));
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 assert.deepEqual(ok(await call(f.owner,f.path+'/accepted-fallbacks')).candidates,[]);
 assert(!ok(await call(f.owner,recovery)).meals.some(m=>m.occurrenceId===old.occurrenceId));
 assert.equal((await admin.query('SELECT 1 FROM ritc.dated_cook_copy WHERE copy_id=$1',[copy.copyId])).rowCount,0);
 assert.notEqual((await f.send(command)).status,200);
});

test('paid fallback ranking uses the accepted household library, current physical food, deadline and explicit independent agreements',async()=>{
 const at=new Date(Date.now()+45*60_000).toISOString(),f=await reservationFixture({day:at.slice(0,10),deadline:{at,zone:'UTC'}});
 const path=f.path+'/meal-recovery',library=f.path+'/accepted-fallbacks',desk=ok(await call(f.owner,path));
 const target=desk.meals.find(m=>m.occurrenceId===f.match.occurrenceId);
 assert.equal(target.due,at);
 const targetDigest=desk.targetDigests.find(d=>d.occurrenceId===target.occurrenceId).digest;
 const base={v:1,base:desk.base,occurrenceId:target.occurrenceId,targetDigest,trip:null};
 const rank=(reviews,trip=null,actor=f.owner)=>call(actor,path+'/options','POST',{...base,reviews,trip});
 const empty=ok(await rank([]));assert.deepEqual(empty.options,[]);assert.deepEqual(empty.target,target);
 assert.deepEqual(ok(await call(f.owner,library)).candidates,[]); // Choosing the two shop dishes did not approve either.
 assert.equal((await rank([],null,f.planner)).status,404);
 const otherShop=await f.shop(),outside=f.base+'/shops/'+otherShop+'/accepted-fallbacks';
 async function approve(title,quantity,elapsedMinutes,usual=false,requiredLeadMinutes=null,extra=[]) {
   const recipe={title,portions:4,notes:'Keep the entered method',sourceURL:null,exclusions:['No sesame','No peanuts'],elapsedMinutes,requiredLeadMinutes,
     ingredients:[{id:randomUUID(),name:'Wraps',quantity:f.quantity(quantity),exclusions:[],notes:'Warm before serving'},...extra]};
   const {shopRevision,authorityEpoch,registryRevision}=ok(await call(f.owner,outside));
   const candidateId=randomUUID(),receipt=ok(await call(f.owner,outside,'POST',{v:1,clientKey:randomUUID(),shopRevision,authorityEpoch,
     registryRevision,candidateId,baseRevision:null,reviewed:true,action:'accept',source:{kind:'disclosed'},recipe,usual}));
   return {candidateId,revision:receipt.revision,remainingElapsedMinutes:null,advanceStepsCompleted:false,
     ingredients:recipe.ingredients.map(i=>({ingredientId:i.id,sourceIds:[f.sourceId],offer:null}))};
 }
 const easy=await approve('Three warm wraps',3,10,true);
 const large=await approve(target.title,6,8);
 const slow=await approve('Marinated wraps',3,10,false,120);
 const unknown=await approve('Unknown cook time',3,null);
 const trip={minutes:8,budgetMinor:500,chargesMinor:50,currency:'USD'};
 const offer={label:'Reviewed two-wrap pouch',exclusionTags:[],usablePerPack:f.quantity(2),priceMinor:200,availablePacks:2};
 large.ingredients[0].offer=offer;
 const sharedPack=await approve('Two servings from the same pack',1,5,false,null,[
   {id:randomUUID(),name:'More wraps',quantity:f.quantity(1),exclusions:[],notes:''}]);
 const packId=randomUUID();
 sharedPack.ingredients.forEach(r=>{r.sourceIds=[];r.offer={...offer,packId,availablePacks:1};});
 const pooled=ok(await rank([sharedPack],trip)).options[0];
 assert.equal(pooled.packCount,1);assert.equal(pooled.extraCashMinor,250);assert.equal(pooled.buys.length,1);
 const inconsistent=structuredClone(sharedPack);inconsistent.ingredients[1].offer.priceMinor++;
 assert.deepEqual(ok(await rank([inconsistent],trip)).options,[]);
 const single=ok(await rank([large,unknown,slow,easy]));assert.deepEqual(single.options.map(o=>o.candidateId),[easy.candidateId]);
 assert.deepEqual(single.conditional.map(c=>c.reason),['topUpUnreviewed','timingUnknown','leadStepUnconfirmed']);
 const clearedTime=ok(await rank([{...easy,remainingTimeUnknown:true}],trip));
 assert.deepEqual(clearedTime.options,[]);assert.equal(clearedTime.usualMinutes,null);
 assert.deepEqual(clearedTime.conditional,[{candidateId:easy.candidateId,revision:1,reason:'timingUnknown'}]);
 assert.deepEqual(clearedTime.target,target);
 assert.equal((await rank([{...easy,remainingElapsedMinutes:10,remainingTimeUnknown:true}],trip)).status,422);
 const enough=ok(await rank([slow,large,easy],trip));
 assert.equal(enough.usualMinutes,10);assert.deepEqual(enough.options.map(o=>o.candidateId),[easy.candidateId,large.candidateId]);
 const [onHand,topUp]=enough.options;
 assert.equal(onHand.kind,'onHand');assert.equal(onHand.packCount,0);
 assert.deepEqual(onHand.intent.replacement.exclusions,['No sesame']);
 assert(onHand.intent.replacement.needs.find(n=>n.priority==='required').exclusions.includes('No peanuts'));
 assert.equal(onHand.intent.replacement.needs.find(n=>n.priority==='required').notes,'Warm before serving');
 assert.deepEqual(onHand.intent.replacement.needs.filter(n=>n.priority==='protected'),target.needs.filter(n=>n.priority==='protected'));
 assert.equal(topUp.kind,'topUp');assert.equal(topUp.minutes,16);assert.equal(topUp.repeatRequired,true);
 assert.deepEqual(topUp.buys,[{ingredientId:large.ingredients[0].ingredientId,label:offer.label,packs:2,subtotalMinor:400}]);
 assert.equal(topUp.extraCashMinor,450);
 const over=ok(await rank([large],{...trip,budgetMinor:449}));assert.deepEqual(over.options,[]);
 assert.deepEqual(over.conditional,[{candidateId:large.candidateId,revision:large.revision,reason:'overBudget',extraCashMinor:450,budgetMinor:449,currency:'USD'}]);
 const sold=structuredClone(large);sold.ingredients[0].offer.availablePacks=1;
 assert.equal(ok(await rank([sold],trip)).conditional[0].requiredPacks,2);
 assert.deepEqual(ok(await rank([large],{...trip,minutes:50})).options,[]);
 const unsafe=structuredClone(large);unsafe.ingredients[0].offer.exclusionTags=['sesame'];
 const noFit=ok(await rank([unsafe,unknown,slow],trip));assert.deepEqual(noFit.options,[]);assert.deepEqual(noFit.target,target);assert.equal(noFit.conditional[0].reason,'exclusionConflict');
 assert.equal(ok(await rank([{...slow,advanceStepsCompleted:true}])).options.length,1);
 const preview=intent=>call(f.owner,path+'/preview','POST',{v:1,base:desk.base,intent});
 const apply=(intent,seen)=>f.command('mealRecovery.apply',{v:1,base:desk.base,intent,previewId:seen.previewId,previewDigest:seen.previewDigest});
 const source={kind:'meal',occurrenceId:target.occurrenceId,mealRevision:target.sourceMealRevision,revisionId:target.revisionId};
 const scoped=ok(await call(f.owner,library+'/source','POST',{source})),candidateId=randomUUID();
 ok(await call(f.owner,library,'POST',{v:1,clientKey:randomUUID(),candidateId,baseRevision:null,action:'accept',usual:false,reviewed:true,
   registryRevision:scoped.registryRevision,shopRevision:scoped.shopRevision,authorityEpoch:scoped.authorityEpoch,recipe:scoped.recipe,source}));
 const fromPlan={candidateId,revision:1,remainingElapsedMinutes:8,advanceStepsCompleted:false,
   ingredients:scoped.recipe.ingredients.map(i=>({ingredientId:i.id,sourceIds:[f.sourceId],offer}))};
 const named=ok(await rank([fromPlan],trip)).options[0];
 assert.equal(named.packCount,1);assert.equal(named.repeatRequired,true);
 assert.deepEqual(named.intent.replacement.needs.filter(n=>n.priority==='protected'),target.needs.filter(n=>n.priority==='protected'));
 const hiddenGroup=structuredClone(fromPlan);
 hiddenGroup.ingredients.find(i=>i.ingredientId===target.needs.find(n=>n.priority==='protected').id).sourceIds=[];
 assert.deepEqual(ok(await rank([hiddenGroup],trip)).options,[]);
 const original=topUp.intent;assert.equal(original.agreesToRepeat,false);assert.equal(original.agreesToExtraTrip,false);
 for(const flags of [{agreesToRepeat:true},{agreesToExtraTrip:true},{agreesToRepeat:true,agreesToExtraTrip:true}]) {
   const i={...original,...flags},p=ok(await preview(i));assert.equal(p.consentSatisfied,false);assert.equal(p.feasible,false);
   assert.equal((await f.send(apply(i,p))).data.error.code,'meal_agreement_required');
 }
 const forged=structuredClone(original);forged.replacement.title='Invented approved dish';
 assert.equal((await preview(forged)).status,409);
 const none=ok(await call(f.owner,path));assert.deepEqual(none.meals,desk.meals);
 const current=ok(await call(f.owner,outside));
 const approved=ok(await preview(onHand.intent));
 ok(await call(f.owner,outside,'POST',{v:1,action:'revoke',reviewed:true,clientKey:randomUUID(),shopRevision:current.shopRevision,
   authorityEpoch:current.authorityEpoch,registryRevision:current.registryRevision,candidateId:easy.candidateId,baseRevision:easy.revision}));
 assert.equal((await f.send(apply(onHand.intent,approved))).status,409);
 assert.equal((await rank([easy])).status,409);
 const i={...original,agreesToRepeat:true,agreesToExtraTrip:true,acceptsUnresolved:true},seen=ok(await preview(i));
 assert.equal(seen.consentSatisfied,true);assert.equal(seen.foodConfirmed,false);
 const state=(await admin.query('select subscription from ritc.billing_state where household_id=$1',[f.h])).rows[0].subscription;
 const subscription=subscriptions.get(state.originalTransactionID);
 subscriptions.set(state.originalTransactionID,{...subscription,status:'expired',expiresAt:Date.now()-1000,signedAt:Date.now()});
 assert.equal((await rank([large],trip)).data.error.code,'membership_inactive');
 assert.equal((await f.send(apply(i,seen))).data.error.code,'membership_inactive');
 assert.deepEqual(ok(await call(f.owner,path)).meals,desk.meals);
 subscriptions.set(state.originalTransactionID,{...subscription,signedAt:Date.now()+1000});
 const command=apply(i,seen),receipt=ok(await f.send(command));assert.deepEqual(ok(await f.send(command)),receipt);
 const saved=ok(await call(f.owner,path));assert.equal(saved.meals.find(m=>m.occurrenceId===target.occurrenceId).revisionId,i.replacement.revisionId);
 assert.equal((await rank([large],trip)).status,409); // Stock/recovery seals changed on the published replacement.
 assert.equal((await admin.query('select 1 from ritc.meal_recovery_fallback where household_id=$1 and candidate_id=$2 and operation_id=$3',
   [f.h,large.candidateId,receipt.operationId])).rowCount,1);
 assert.equal(ok(await call(f.owner,path+'/coverage')).needs.find(n=>n.needId===i.replacement.needs.find(n=>n.priority==='required').id).missing.numerator,'3');
 subscriptions.set(state.originalTransactionID,{...subscription,status:'expired',expiresAt:Date.now()-1000,signedAt:Date.now()+2000});
 assert.deepEqual(ok(await f.send(command)),receipt); // Read back the committed receipt after the seat lapses.
 assert.deepEqual(ok(await call(f.owner,path)).meals,saved.meals);
});


test('closed pickup accepts late amended-line arrivals and earlier corrections without reopening orders or changing money',async()=>{
 const f=await reservationFixture();
 const pin=ok(await f.write('delivery.reserve',{...f.reservation,supplyRevision:4}));
 const beforeCoverage=await f.coverage();assert.equal(beforeCoverage.needs[0].missing.numerator,'1');
 const charge=randomUUID(),credit=randomUUID();
 await f.financial({id:randomUUID(),evidenceKey:charge,kind:'postedCharge',amountMinor:3720,currency:'USD',occurredAt:new Date().toISOString(),creditId:null,chargeEvidenceKey:null,holdEvidenceKey:null,sourceText:'Original checkout'});
 await f.financial({id:randomUUID(),evidenceKey:randomUUID(),kind:'pendingCredit',amountMinor:240,currency:'USD',occurredAt:new Date().toISOString(),creditId:credit,chargeEvidenceKey:charge,holdEvidenceKey:null,sourceText:'Still pending'});
 const closed=ok(await call(f.owner,f.path+'/financial-reviews','POST',{clientKey:randomUUID(),sourceVersion:await f.version(),allEvidenceEntered:false,closeShop:true}));
 assert.equal(closed.appShopClosed,true);f.snapshot.shopRevision=closed.sourceVersion.shopRevision;
 const sealed=(await admin.query('SELECT revision,snapshot,digest FROM ritc.shop_snapshot WHERE household_id=$1 ORDER BY revision',[f.h])).rows;
 const original=ok(await call(f.owner,f.path+'/confirmed-order'));
 const replacement={lineId:randomUUID(),originalItem:'Retailer replacement wraps',packs:1,unitPriceMinor:399,feeEligible:true};
 const amended=ok(await f.write('amendment.recordResponse',{placedRevision:original.placedRevision,predecessorId:null,
  retailerReference:'Retailer confirmed later replacement',confirmedAt:new Date().toISOString(),lines:[replacement]}));
 f.snapshot.shopRevision=amended.shopRevision;
 const order=ok(await call(f.owner,f.path+'/confirmed-order')),shop=ok(await call(f.owner,f.path));
 const financial=ok(await call(f.owner,f.path+'/financial-evidence'));
 const registeredCommand=f.command('delivery.register',{placedRevision:original.placedRevision,supplyRevision:5,lineId:replacement.lineId,
  segmentKey:randomUUID(),foodName:'Replacement wraps',exclusionTags:[]});
 const results=await Promise.all([f.send(registeredCommand),f.send(registeredCommand)]),registered=ok(results[0]);assert.deepEqual(ok(results[1]),registered);
 const late=registered.sourceId,arrivalId=randomUUID();
 const arrival=f.command('delivery.arrival',{sourceId:late,supplyRevision:6,observationId:arrivalId,predecessorId:null,
  arrivedAt:new Date(Date.now()-1000).toISOString(),received:f.quantity(2)});
 const arrivalReceipt=ok(await f.send(arrival));assert.deepEqual(ok(await f.send(arrival)),arrivalReceipt);
 assert.equal((await f.delivery()).sources.find(s=>s.sourceId===late).confirmed,null);
 ok(await f.write('delivery.usable',{sourceId:late,supplyRevision:7,observationId:randomUUID(),predecessorId:null,
  arrivalObservationId:arrivalId,confirmedAt:new Date().toISOString(),usable:f.quantity(2)}));
 ok(await f.write('delivery.match',{...f.match,sourceId:late,supplyRevision:8}));
 let coverage=await f.coverage();assert.equal(coverage.needs[0].missing.numerator,'0');assert.equal(coverage.needs[1].missing.numerator,'0');
 const correctedArrival=randomUUID();
 const correction=f.command('delivery.arrival',{sourceId:f.sourceId,supplyRevision:9,observationId:correctedArrival,
  predecessorId:f.usable.arrivalObservationId,arrivedAt:new Date(Date.now()-2000).toISOString(),received:f.quantity(3)});
 ok(await f.send(correction));assert.equal((await f.delivery()).sources.find(s=>s.sourceId===f.sourceId).confirmed,null);
 assert.equal((await f.write('delivery.usable',{...f.usable,supplyRevision:10,predecessorId:f.usable.observationId,observationId:randomUUID()})).data.error.code,'stale_supply');
 const usableCorrection={...f.usable,supplyRevision:10,predecessorId:f.usable.observationId,observationId:randomUUID(),
  arrivalObservationId:correctedArrival,confirmedAt:new Date().toISOString(),usable:f.quantity(2)};
 ok(await f.write('delivery.usable',usableCorrection));
 coverage=await f.coverage();assert.equal(coverage.needs[0].missing.numerator,'2');assert.equal(coverage.needs[1].missing.numerator,'0');
 assert.equal(coverage.needs[1].reservations[0].reservationId,pin.operationId);assert.equal(coverage.needs[1].reservations[0].backed.numerator,'2');
 const release=f.command('delivery.reserve',{...f.reservation,supplyRevision:11,predecessorId:pin.operationId,quantity:null});
 const released=ok(await f.send(release));assert.deepEqual(ok(await f.send(release)),released);
 assert.deepEqual((await f.coverage()).needs[1].reservations,[]);
 assert.equal((await f.write('delivery.reserve',{...f.reservation,supplyRevision:12,predecessorId:released.operationId,quantity:f.quantity(3)})).data.error.code,'reservation_review_required');
 ok(await f.write('delivery.reserve',{...f.reservation,supplyRevision:12,predecessorId:released.operationId,quantity:f.quantity(1)}));
 const correctedPin=(await f.coverage()).needs[1].reservations[0];assert.equal(correctedPin.requested.numerator,'1');assert.equal(correctedPin.backed.numerator,'1');
 const final=await f.delivery();assert.equal(final.sources.length,2);assert.equal(final.supplyRevision,13);
 assert.deepEqual(ok(await f.send(arrival)),arrivalReceipt);assert.equal((await f.delivery()).supplyRevision,13);
 assert.equal((await f.send({...correction,clientKey:randomUUID()})).data.error.code,'stale_supply');
 assert.equal((await f.send({...correction,clientKey:randomUUID(),base:{...f.snapshot,authorityEpoch:2}})).data.error.code,'authority_changed');
 assert.equal((await f.send({...correction,replayWindow:f.planner.window},f.planner)).status,404);
 assert.deepEqual(ok(await call(f.owner,f.path)),shop);assert.equal(shop.phase,'closed');
 const orderAfter=ok(await call(f.owner,f.path+'/confirmed-order'));delete order.asOf;delete orderAfter.asOf;assert.deepEqual(orderAfter,order);
 assert.deepEqual(ok(await call(f.owner,f.path+'/financial-evidence')),financial);
 assert.deepEqual((await admin.query('SELECT revision,snapshot,digest FROM ritc.shop_snapshot WHERE household_id=$1 ORDER BY revision',[f.h])).rows,sealed);
 const newShop=await f.shop();assert.notEqual(newShop,f.shopId);assert.equal(ok(await call(f.owner,f.base+'/shops/'+newShop)).phase,'draft');
 assert.equal(ok(await call(f.owner,f.path)).phase,'closed');assert.equal((await f.delivery()).supplyRevision,13);
});

// Authoritative match rejection must leave no accepted edge, revision or durable receipt.
async function matchWriteState(f) {
 const scope=[f.h,f.shopId];
 const revision=(await admin.query(`SELECT s.revision,s.supply_revision,h.pantry_revision FROM ritc.shop s
   JOIN ritc.household h USING(household_id) WHERE s.household_id=$1 AND s.shop_id=$2`,scope)).rows;
 const counts={};
 for(const table of ['delivery_ingredient_review','pantry_event','operation','operation_response','event'])
   counts[table]=(await admin.query('SELECT count(*)::int AS n FROM ritc.'+table+' WHERE household_id=$1',[f.h])).rows[0].n;
 return {revision,counts};
}
async function candidateMatch(f,p,kind,foodName,exclusionTags) {
 if(kind==='delivery') {
   const page=await f.delivery();
   const sourceId=ok(await f.write('delivery.register',{supplyRevision:page.supplyRevision,placedRevision:page.placedRevision,
     lineId:f.initial.lines[0].lineId,segmentKey:randomUUID(),foodName,exclusionTags})).sourceId;
   return f.command('delivery.match',{...f.match,sourceId,supplyRevision:page.supplyRevision+1});
 }
 const {lotId}=await p.create(foodName,exclusionTags);await p.edit('pantry.select',{lotId,selected:true});
 return p.envelope('pantry.match',{...await p.scope(),lotId,...p.match,matched:true});
}
async function rejectMatchWithoutMutation(f,command) {
 const before=await matchWriteState(f);
 for(let attempt=0;attempt<2;attempt++) {
   const result=await f.send(command);
   assert.equal(result.status,409,JSON.stringify(result.data));assert.equal(result.data.error.code,'match_exclusion_conflict');
   assert.deepEqual(await matchWriteState(f),before);
 }
}
for(const kind of ['delivery','pantry']) test(`new ${kind} ingredient match rejects excluded stock atomically`,async()=>{
 const f=await reservationFixture({planExclusions:['sin sésamo']}),p=pantryHarness(f);
 // Ingredient restriction + explicit tag; normalized source name; meal-wide restriction.
 for(const [name,tags] of [['Wraps',['sesame']],['SESAME wraps',[]],['Wraps',['sesamo']]])
   await rejectMatchWithoutMutation(f,await candidateMatch(f,p,kind,name,tags));
 const compatible=await candidateMatch(f,p,kind,'Plain wraps',[]),before=await matchWriteState(f);
 const receipt=ok(await f.send(compatible));assert.deepEqual(ok(await f.send(compatible)),receipt);
 assert.equal((await matchWriteState(f)).counts.operation,before.counts.operation+1);
 const changed={...compatible,body:{...compatible.body,matched:false}};
 assert.equal((await f.send(changed)).data.error.code,'key_reused');
 assert.equal((await f.write(kind+'.match',compatible.body,f.planner)).status,404);
 ok(await f.write('shop.transferAuthority',{newShopperId:f.planner.id}));
 assert.equal((await f.send(compatible)).status,404);
});

for(const kind of ['delivery','pantry']) test(`legacy excluded ${kind} match remains uncovered and removable`,async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),command=await candidateMatch(f,p,kind,'Legacy wraps',[]);
 const accepted=ok(await f.send(command)),id=command.body.sourceId??command.body.lotId;
 if(kind==='delivery') {
   await admin.query('UPDATE ritc.delivery_source SET exclusion_tags=$3 WHERE household_id=$1 AND source_id=$2',[f.h,id,['sesame']]);
 }else{
   const observed=await p.preview(id,f.quantity(30));ok(await p.send(observed.cmd));
   await admin.query('UPDATE ritc.pantry_lot SET exclusion_tags=$3 WHERE household_id=$1 AND lot_id=$2',[f.h,id,['sesame']]);
 }
 const needs=(await p.joint()).needs.filter(n=>n.occurrenceId===f.match.occurrenceId);
 assert(needs.length>0);assert(needs.every(n=>n.issues.includes('exclusion')&&!n.allocations.some(a=>a.sourceId===id)));
 // Durable replay is historical evidence, not a new positive match.
 assert.deepEqual(ok(await f.send(command)),accepted);
 const body={...command.body,...await p.scope(),matched:false};if(kind==='delivery') delete body.pantryRevision;
 const remove=f.command(kind+'.match',body);ok(await f.send(remove));
 const page=kind==='delivery'?await f.delivery():await p.stock();
 assert.deepEqual((kind==='delivery'?page.sources.find(s=>s.sourceId===id):page.lots.find(l=>l.lotId===id)).matches,[]);
 const retry={...command,clientKey:randomUUID(),body:{...body,matched:true,...await p.scope()}};
 if(kind==='delivery') delete retry.body.pantryRevision;
 await rejectMatchWithoutMutation(f,retry);
});

for(const kind of ['delivery','pantry']) test(`new ${kind} match enforces retained needs after HTTP recovery publication`,async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),path=f.path+'/meal-recovery';
 const desk=ok(await call(f.owner,path)),target=desk.meals.find(m=>m.occurrenceId===f.match.occurrenceId);
 const replacement={...target,revisionId:randomUUID(),title:'Reviewed rice dinner',needs:target.needs.map(n=>n.priority==='protected'?n:
   {...n,id:randomUUID(),ingredientId:randomUUID(),name:'Rice',matchedSourceIds:[]})};
 const input={v:1,base:desk.base,intent:{occurrenceId:target.occurrenceId,targetDigest:desk.targetDigests.find(d=>d.occurrenceId===target.occurrenceId).digest,
   replacement,reviewedAt:desk.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true}};
 const preview=ok(await call(f.owner,path+'/preview','POST',input));
 ok(await f.send(f.command('mealRecovery.apply',{...input,previewId:preview.previewId,previewDigest:preview.previewDigest})));
 await rejectMatchWithoutMutation(f,await candidateMatch(f,p,kind,'Wraps',['sesame']));
 const compatible=await candidateMatch(f,p,kind,'Plain wraps',[]),receipt=ok(await f.send(compatible));
 assert.deepEqual(ok(await f.send(compatible)),receipt);
 const current=ok(await call(f.owner,path)),retained=current.meals.find(m=>m.occurrenceId===target.occurrenceId).needs.find(n=>n.priority==='protected');
 assert(retained.matchedSourceIds.includes(compatible.body.sourceId??compatible.body.lotId));
});

// Exercise the publication loader boundary with different retained restrictions.
// This proves legacy handlers consult the supplied effective need, not sealed text.
test('effective match guards use every retained group restriction from the trusted recovery basis',async()=>{
 const {recordCurrentDelivery,recordCurrentPantry}=await import('../dist/shared-recovery-basis.js');
 const f=await reservationFixture(),p=pantryHarness(f);
 const commands=[];for(const kind of ['delivery','pantry']) commands.push(await candidateMatch(f,p,kind,'Wraps',['peanuts']));
 const original=(await realRecoveryRead(f)).context.meals.find(m=>m.occurrenceId===f.match.occurrenceId);
 const replacement={...original,revisionId:randomUUID(),needs:original.needs.map((n,i)=>i===1?{...n,exclusions:[...n.exclusions,'No peanuts']}:n)};
 const load=async()=>({...emptyRecoveryPublication(),recoveryRevision:1,meals:[replacement]});
 for(const command of commands) {
   const before=await matchWriteState(f),body={...command.body,...await p.scope()};
   await assert.rejects(repo.transaction(f.h,async(db,now)=>{
     const member=await repo.member(db,f.h,{issuer,subject:f.owner.subject}),ctx={db,now,householdId:f.h,member,selectedShopId:f.shopId};
     const shop=await repo.shop(ctx,f.shopId);
     return command.kind==='delivery.match'?recordCurrentDelivery(ctx,shop,command.kind,body,randomUUID(),load):
       recordCurrentPantry(ctx,shop,command.kind,body,randomUUID(),load);
   }),e=>e.code==='match_exclusion_conflict');
   assert.deepEqual(await matchWriteState(f),before);
 }
});

for(const mode of ['distinct','equal','unknown']) for(const laterFirst of [true,false]) test(`same-day recovery honors deadline before occurrence order (${mode}; ${laterFirst?'later':'earlier'} occurrence first)`,async()=>{
 const f=await fixture(),path=f.base+'/shops/'+f.shopId,initial=ok(await call(f.owner,path)),base={shopRevision:1,authorityEpoch:1};
 const id=n=>`00000000-0000-4000-8000-${String(n).padStart(12,'0')}`,q=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:String(n)});
 const day=new Date(Date.now()+86_400_000).toISOString().slice(0,10),group=id(10),ingredient=id(11);
 const late=id(laterFirst?20:21),early=id(laterFirst?21:20);
 const command=(kind,body)=>({v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind,body,base:{...base}});
 const send=cmd=>call(f.owner,f.base+'/commands','POST',cmd),write=(kind,body)=>send(command(kind,body));
 for(const [occurrenceId,hour] of [[late,19],[early,18]]){
   const meal={title:occurrenceId===late?'Later dinner':'Earlier dinner',day,kind:'dinner',portions:4,protected:false,
     planning:{...(mode==='unknown'?{}:{deadline:{at:`${day}T${mode==='equal'?18:hour}:00:00.000Z`,zone:'UTC'}}),groups:[{id:group,name:'Dinner',servings:{numerator:4,denominator:1},protected:false}],
       ingredients:[{id:ingredient,name:'Wraps',quantity:q(4),groupIds:[group],exclusions:[]}]}};
   ok(await write('shop.patch',{quote:initial.quote,lines:initial.lines,mealEdit:{occurrenceId,baseMealRevision:null,meal}}));base.shopRevision++;
 }
 ok(await write('shop.reportPlaced',{occurredAt:new Date().toISOString()}));base.shopRevision++;
 let supplyRevision=0;
 const supply=async(kind,body)=>{const result=ok(await write(kind,{...body,supplyRevision}));supplyRevision=result.supplyRevision;return result;};
 const addSource=async(name,quantity,targets)=>{
   const {sourceId}=await supply('delivery.register',{placedRevision:3,lineId:initial.lines[0].lineId,segmentKey:randomUUID(),foodName:name,exclusionTags:[]});
   for(const [occurrenceId,mealRevision] of targets) await supply('delivery.match',{sourceId,occurrenceId,mealRevision,ingredientId:ingredient,matched:true});
   const observationId=randomUUID();await supply('delivery.arrival',{sourceId,observationId,predecessorId:null,arrivedAt:new Date(Date.now()-1000).toISOString(),received:q(quantity)});
   await supply('delivery.usable',{sourceId,observationId:randomUUID(),predecessorId:null,arrivalObservationId:observationId,confirmedAt:new Date().toISOString(),usable:q(quantity)});
   return sourceId;
 };
 await addSource('Shared wraps',6,[[late,2],[early,3]]);
 const fallback=await addSource('Confirmed fallback',5,[]),recovery=path+'/meal-recovery',desk=ok(await call(f.owner,recovery));
 const target=desk.meals.find(m=>m.occurrenceId===late),other=desk.meals.find(m=>m.occurrenceId===early);
 const replacement={...target,revisionId:randomUUID(),title:'Separate fallback dinner',remainingElapsedMinutes:20,
   needs:target.needs.map(n=>({...n,id:randomUUID(),ingredientId:randomUUID(),matchedSourceIds:[fallback]}))};
 const input={v:1,base:desk.base,intent:{occurrenceId:late,targetDigest:desk.targetDigests.find(d=>d.occurrenceId===late).digest,
   replacement,reviewedAt:desk.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:mode==='unknown'}};
 const preview=ok(await call(f.owner,recovery+'/preview','POST',input));
 assert.equal(preview.foodConfirmed,true);assert.equal(preview.timingConfirmed,mode!=='unknown');
 assert.equal(preview.feasible,mode!=='unknown');assert.equal(preview.consentSatisfied,true);
 const expectedLate=mode==='distinct'?'2':target.needs[0].id<other.needs[0].id?'4':'2';
 const expectedEarly=expectedLate==='2'?'4':'2';
 const allocated=(projection,id)=>projection.demands.find(n=>n.needId===id).allocated.numerator;
 assert.equal(allocated(preview.before,target.needs[0].id),expectedLate);assert.equal(allocated(preview.before,other.needs[0].id),expectedEarly);
 assert.equal(allocated(preview.after,replacement.needs[0].id),'4');assert.equal(allocated(preview.after,other.needs[0].id),'4');
 for(const endpoint of ['/delivery-evidence/coverage','/pantry-lots/coverage','/meal-recovery/coverage']){
   const coverage=ok(await call(f.owner,path+endpoint));
   assert.equal(coverage.needs.find(n=>n.occurrenceId===late).covered.numerator,expectedLate);
   assert.equal(coverage.needs.find(n=>n.occurrenceId===early).covered.numerator,expectedEarly);
 }
 const apply=command('mealRecovery.apply',{...input,previewId:preview.previewId,previewDigest:preview.previewDigest});
 const receipt=ok(await send(apply));assert.deepEqual(ok(await send(apply)),receipt);
 const current=ok(await call(f.owner,recovery+'/coverage'));assert(current.needs.every(n=>n.covered.numerator==='4'));
});

test('connected-shop allocation preserves PostgreSQL microsecond creation order and exact timestamp UUID ties',async()=>{
 const {jointDeliveryInputs}=await import('../dist/delivery-evidence.js');
 const f=await reservationFixture(),other=await f.shop(),initial=ok(await call(f.owner,f.base+'/shops/'+other));
 const meal=structuredClone(f.meal),occurrenceId=randomUUID();
 ok(await f.send({...f.command('shop.patch',{quote:initial.quote,lines:initial.lines,mealEdit:{occurrenceId,baseMealRevision:null,meal}}),
   shopId:other,base:{shopRevision:1,authorityEpoch:1}}));
 ok(await f.send({...f.command('shop.reportPlaced',{occurredAt:new Date().toISOString()}),shopId:other,base:{shopRevision:2,authorityEpoch:1}}));
 const [low,high]=[f.shopId,other].sort();
 const ordered=()=>repo.transaction(f.h,async(db,now)=>{
   const member=await repo.member(db,f.h,{issuer,subject:f.owner.subject}),ctx={db,now,householdId:f.h,member};
   const inputs=await jointDeliveryInputs(ctx,[low,high],[]);
   const scopes=new Map(inputs.meals.map(m=>[m.shopId,m.allocationScope]));
   return {ids:[...scopes.keys()],scopes};
 });
 // Date.toISOString() would truncate these to the same millisecond and then
 // incorrectly put the lower UUID ahead of the genuinely older shop.
 await admin.query("UPDATE ritc.shop SET created_at=CASE WHEN shop_id=$2 THEN '2026-11-01T00:00:00.000001Z'::timestamptz ELSE '2026-11-01T00:00:00.000002Z'::timestamptz END WHERE household_id=$1 AND shop_id=ANY($3::uuid[])",[f.h,high,[low,high]]);
 const distinct=await ordered();assert.deepEqual(distinct.ids,[high,low]);assert(distinct.scopes.get(high)<distinct.scopes.get(low));
 await admin.query("UPDATE ritc.shop SET created_at='2026-11-01T00:00:00.000001Z' WHERE household_id=$1 AND shop_id=ANY($2::uuid[])",[f.h,[low,high]]);
 const tied=await ordered();assert.deepEqual(tied.ids,[low,high]);assert(tied.scopes.get(low)<tied.scopes.get(high));
});

test('undated shared selection reloads and later schedules the same occurrence and protected needs exactly once',async()=>{
 const f=await mealFixture({day:null}),occurrenceId=f.proposal.occurrenceId;
 const before=ok(await call(f.owner,f.path));
 assert.equal(before.meals[0].meal.day,null);
 const secondDevice={...f.owner};await enroll(secondDevice,f.h);
 assert.deepEqual(ok(await call(secondDevice,f.path)).meals,before.meals);
 assert.equal(ok(await call(f.planner,f.path+'/meal-plan')).meals[0].meal.day,null);
 const snapshot=async()=> (await admin.query(`SELECT
   (SELECT count(*)::int FROM ritc.operation WHERE household_id=$1) operations,
   (SELECT count(*)::int FROM ritc.shared_meal_revision WHERE household_id=$1) meals`,[f.h])).rows[0];
 const persisted=await snapshot();
 const deadline={at:'2099-11-01T18:00:00Z',zone:'UTC'};
 const invalid={...f.meal,planning:{...f.meal.planning,deadline}};
 assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId,baseMealRevision:2,meal:invalid}))).status,422);
 const missing=structuredClone(f.meal);delete missing.day;
 assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId,baseMealRevision:2,meal:missing}))).status,422);
 assert.deepEqual(await snapshot(),persisted);
 assert.deepEqual(ok(await call(f.owner,f.path)),before);
 const move={proposalId:randomUUID(),occurrenceId,day:'2099-11-01',shopRevision:2,authorityEpoch:1,grantRevision:1};
 ok(await call(f.planner,f.path+'/meal-plan/proposals','POST',move));
 assert.equal(ok(await call(f.owner,f.path)).meals[0].meal.day,null,'Proposal alone must not schedule the occurrence');
 const meal={...f.meal,day:move.day},command=f.patch(2,{occurrenceId,baseMealRevision:2,proposalId:move.proposalId,meal});
 const receipt=ok(await call(f.owner,f.base+'/commands','POST',command));
 assert.deepEqual(ok(await call(f.owner,f.base+'/commands','POST',command)),receipt);
 const after=ok(await call(secondDevice,f.path));
 assert.equal(after.meals.length,1);assert.equal(after.meals[0].occurrenceId,occurrenceId);
 assert.deepEqual(after.meals[0].meal,meal);assert.deepEqual(after.lines,before.lines);
 assert.deepEqual(after.meals[0].meal.planning,before.meals[0].meal.planning);
 const history=(await admin.query('SELECT revision,meal FROM ritc.shared_meal_revision WHERE household_id=$1 AND occurrence_id=$2 ORDER BY revision',[f.h,occurrenceId])).rows;
 assert.deepEqual(history.map(row=>[row.revision,row.meal.day]),[[2,null],[3,move.day]]);
});

test('undated placed meals keep unknown timing through coverage recovery publication and cook handoff',async()=>{
 const f=await reservationFixture({day:null}),occurrenceId=f.reservation.occurrenceId,path=f.path+'/meal-recovery';
 const desk=ok(await call(f.owner,path)),target=desk.meals.find(m=>m.occurrenceId===occurrenceId);
 assert(target);assert.equal(target.day,null);assert.equal(target.zone,null);assert.equal(target.due,null);
 assert(target.needs.every(n=>n.due===null));
 assert.equal((await f.delivery()).meals.find(m=>m.occurrenceId===occurrenceId).meal.day,null);
 const immutable=(await admin.query('SELECT snapshot FROM ritc.shop_snapshot WHERE household_id=$1 AND shop_id=$2 ORDER BY revision',[f.h,f.shopId])).rows;
 const replacement={...target,title:'Unscheduled reviewed supper',revisionId:randomUUID(),remainingElapsedMinutes:0,
   needs:target.needs.map(n=>n.priority==='protected'?n:{...n,id:randomUUID(),quantity:f.quantity(3)})};
 const input={v:1,base:desk.base,intent:{occurrenceId,targetDigest:desk.targetDigests.find(d=>d.occurrenceId===occurrenceId).digest,
   replacement,reviewedAt:desk.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,agreesToExtraTrip:false,acceptsUnresolved:true}};
 const review=ok(await call(f.owner,path+'/preview','POST',input));
 assert.equal(review.timingConfirmed,false);assert.equal(review.feasible,false);
 assert(review.after.demands.filter(n=>replacement.needs.some(t=>t.id===n.needId)).every(n=>n.deadlineStatus==='unknown'));
 const forged=structuredClone(input);forged.intent.replacement.due='2099-11-01T18:00:00Z';
 assert.equal((await call(f.owner,path+'/preview','POST',forged)).status,422);
 const apply=f.command('mealRecovery.apply',{...input,previewId:review.previewId,previewDigest:review.previewDigest});
 const receipt=ok(await f.send(apply));assert.deepEqual(ok(await f.send(apply)),receipt);
 const current=ok(await call(f.owner,path)),saved=current.meals.find(m=>m.occurrenceId===occurrenceId);
 assert.equal(saved.day,null);assert.equal(saved.due,null);assert.deepEqual(saved.needs,replacement.needs);
 const copies=ok(await f.write('cookCopy.save',{placedRevision:desk.placedRevision,supplyRevision:current.base.supplyRevision,pantryRevision:current.base.pantryRevision,
   occurrenceId,mealRevision:target.sourceMealRevision,revisionId:saved.revisionId,recoveryRevision:current.base.recoveryRevision,
   language:'en',text:'Preparation reviewed today. Meal night and deadline remain unknown.'}));
 assert(copies.copyId);
 const handoff=ok(await call(f.owner,f.path+'/cook-copies?occurrenceId='+occurrenceId));
 assert.equal(handoff.copies[0].text,'Preparation reviewed today. Meal night and deadline remain unknown.');
 assert.deepEqual((await admin.query('SELECT snapshot FROM ritc.shop_snapshot WHERE household_id=$1 AND shop_id=$2 ORDER BY revision',[f.h,f.shopId])).rows,immutable);
});

if(process.env.RITC_TEST_NATIVE_WIRE==='1') test('actual Swift undated selection survives process restart and schedules once over PostgreSQL',async()=>{
 const {exerciseSharedMealClient}=await import('./shared-meal-native-wire.mjs');
 const f=await fixture(),path=f.base+'/shops/'+f.shopId;
 const ids=Object.fromEntries(['occurrence','dinner','lunch','ingredient','dinnerAllocation','lunchAllocation'].map(key=>[key,randomUUID()]));
 const initial=ok(await call(f.owner,path));assert.equal(initial.shopRevision,1);assert.deepEqual(initial.meals,[]);
 const quantity=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:`${n} wraps`});
 const planning={groups:[{id:ids.dinner,name:'Dinner',servings:{numerator:4,denominator:1},protected:false},
   {id:ids.lunch,name:'Lunch',servings:{numerator:2,denominator:1},protected:true}],
   ingredients:[{id:ids.ingredient,name:'Wraps',quantity:quantity(6),groupIds:[ids.dinner,ids.lunch],exclusions:['no peanuts']}],
   bindings:[{id:ids.dinnerAllocation,groupId:ids.dinner,ingredientId:ids.ingredient,quantity:quantity(4)},
     {id:ids.lunchAllocation,groupId:ids.lunch,ingredientId:ids.ingredient,quantity:quantity(2)}]};
 const meal={title:'Undated native supper',day:null,kind:'dinner',portions:6,protected:false,planning};
 const history=async()=> (await admin.query('SELECT occurrence_id,revision,meal FROM ritc.shared_meal_revision WHERE household_id=$1 AND shop_id=$2 ORDER BY revision',[f.h,f.shopId])).rows;
 const operations=async()=> (await admin.query('SELECT kind,count(*)::int n FROM ritc.operation WHERE household_id=$1 AND shop_id=$2 GROUP BY kind ORDER BY kind',[f.h,f.shopId])).rows;
 const snapshots=async()=> (await admin.query('SELECT revision,snapshot FROM ritc.shop_snapshot WHERE household_id=$1 AND shop_id=$2 ORDER BY revision',[f.h,f.shopId])).rows;
 const originalSnapshots=await snapshots();assert.equal(originalSnapshots.length,1);
 // Each awaited invocation launches, checks, and terminates a distinct Swift XCTest process.
 await exerciseSharedMealClient({service:server,owner:f.owner,householdId:f.h,shopId:f.shopId,shopper:true,undated:{phase:'select',ids}});
 const selected=ok(await call(f.owner,path));assert.equal(selected.shopRevision,2);
 assert.deepEqual(selected.meals,[{occurrenceId:ids.occurrence,revision:2,meal}]);
 assert.deepEqual(selected.lines,initial.lines);assert.deepEqual(selected.quote,initial.quote);
 assert.deepEqual(await history(),[{occurrence_id:ids.occurrence,revision:2,meal}]);
 assert.deepEqual(await operations(),[{kind:'shop.create',n:1},{kind:'shop.patch',n:1}]);
 const selectedSnapshots=await snapshots();assert.equal(selectedSnapshots.length,2);assert.deepEqual(selectedSnapshots.slice(0,1),originalSnapshots);
 await exerciseSharedMealClient({service:server,owner:f.owner,householdId:f.h,shopId:f.shopId,shopper:true,undated:{phase:'schedule',ids}});
 const scheduled={...meal,day:'2099-11-01'},after=ok(await call(f.owner,path));
 assert.equal(after.shopRevision,3);assert.deepEqual(after.meals,[{occurrenceId:ids.occurrence,revision:3,meal:scheduled}]);
 assert.deepEqual(after.lines,initial.lines);assert.deepEqual(after.quote,initial.quote);
 assert.deepEqual(await history(),[{occurrence_id:ids.occurrence,revision:2,meal},{occurrence_id:ids.occurrence,revision:3,meal:scheduled}]);
 assert.deepEqual(await operations(),[{kind:'shop.create',n:1},{kind:'shop.patch',n:2}]);
 const finalSnapshots=await snapshots();assert.equal(finalSnapshots.length,3);assert.deepEqual(finalSnapshots.slice(0,2),selectedSnapshots);
});

if(process.env.RITC_TEST_NATIVE_WIRE==='1') test('actual Swift source removal preserves other meals and manual lines across authorized clients',async()=>{
 const {exerciseSharedMealClient}=await import('./shared-meal-native-wire.mjs');
 const f=await fixture(),path=f.base+'/shops/'+f.shopId,changePath=path+'/meal-plan/changes';
 const initial=ok(await call(f.owner,path));
 // The shared basket contract has packs, not a typed manual usable-quantity edge.
 // These are twelve manual basket packs; never label them twelve wraps.
 const lines=[{lineId:randomUUID(),originalItem:'Manual wraps',packs:12,unitPriceMinor:100,feeEligible:false},
   {lineId:randomUUID(),originalItem:'Shared meal wraps',packs:2,unitPriceMinor:250,feeEligible:false}].sort((a,b)=>a.lineId.localeCompare(b.lineId));
 const quantity=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:`${n} wraps`});
 function meal(title,n,day,protectedMeal){
   const occurrenceId=randomUUID(),group=randomUUID(),ingredient=randomUUID(),binding=randomUUID();
   return {occurrenceId,meal:{title,day,kind:protectedMeal?'lunch':'dinner',portions:n,protected:protectedMeal,
     planning:{sourceOccurrenceId:randomUUID(),groups:[{id:group,name:protectedMeal?'Protected lunch':'Dinner',servings:{numerator:n,denominator:1},protected:protectedMeal}],
       ingredients:[{id:ingredient,name:'Wraps',quantity:quantity(n),groupIds:[group],exclusions:['no peanuts']}],
       bindings:[{id:binding,ingredientId:ingredient,groupId:group,quantity:quantity(n)}]}}};
 }
 const entries=[meal('Tacos to remove',6,null,false),meal('Quesadillas to keep',4,'2099-11-01',false),meal('Lunch to protect',2,'2099-11-01',true)];
 const command=(revision,edit)=>({v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.patch',
   base:{shopRevision:revision,authorityEpoch:1},body:{quote:initial.quote,lines,mealEdit:edit}});
 for(const [index,entry] of entries.entries()) {
   ok(await call(f.owner,f.base+'/commands','POST',command(index+1,{...entry,baseMealRevision:null})));
   entry.revision=index+2;
 }
 const expectedMeals=entries.map(({occurrenceId,revision,meal})=>({occurrenceId,revision,meal}));
 const before=ok(await call(f.owner,path));assert.equal(before.shopRevision,4);
 assert.deepEqual(new Map(before.meals.map(m=>[m.occurrenceId,m])),new Map(expectedMeals.map(m=>[m.occurrenceId,m])));
 assert.deepEqual(before.lines,lines);assert.deepEqual(before.quote,initial.quote);
 const history=async()=> (await admin.query('SELECT occurrence_id,revision,meal FROM ritc.shared_meal_revision WHERE household_id=$1 AND shop_id=$2 ORDER BY revision',[f.h,f.shopId])).rows;
 const operations=async()=> (await admin.query('SELECT kind,count(*)::int n FROM ritc.operation WHERE household_id=$1 AND shop_id=$2 GROUP BY kind ORDER BY kind',[f.h,f.shopId])).rows;
 const snapshots=async()=> (await admin.query('SELECT revision,snapshot FROM ritc.shop_snapshot WHERE household_id=$1 AND shop_id=$2 ORDER BY revision',[f.h,f.shopId])).rows;
 const oldHistory=await history(),oldSnapshots=await snapshots(),oldOperations=await operations();
 assert.deepEqual(oldHistory,expectedMeals.map(m=>({occurrence_id:m.occurrenceId,revision:m.revision,meal:m.meal})));
 assert.equal(oldSnapshots.length,4);assert.deepEqual(oldOperations,[{kind:'shop.create',n:1},{kind:'shop.patch',n:3}]);
 // Negative contract: the distinct protected lunch cannot itself be removed.
 const rejected=await call(f.owner,f.base+'/commands','POST',command(4,{occurrenceId:entries[2].occurrenceId,baseMealRevision:4,meal:null}));
 assert.equal(rejected.status,409);assert.equal(rejected.data.error.code,'protected_meal');
 assert.deepEqual(await history(),oldHistory);assert.deepEqual(await snapshots(),oldSnapshots);assert.deepEqual(await operations(),oldOperations);
 const planner=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 planner.id=ok(await call(planner,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'Separate reader'})).memberId;
 await enroll(planner,f.h);await f.paid();const seats=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:seats.revision,userIDs:[f.owner.id,planner.id]}));
 ok(await call(f.owner,path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:0,plannerId:planner.id}));
 const expected={target:entries[0].occurrenceId,revision:4,meals:expectedMeals,lines,quote:initial.quote};
 const run=(phase,owner=f.owner)=>exerciseSharedMealClient({service:server,owner,householdId:f.h,shopId:f.shopId,shopper:owner===f.owner,removal:{phase,expected}});
 assert.deepEqual(await run('cancel'),{commandAttempts:0});
 assert.deepEqual(ok(await call(f.owner,path)),before);
 assert.deepEqual(await history(),oldHistory);assert.deepEqual(await snapshots(),oldSnapshots);assert.deepEqual(await operations(),oldOperations);
 assert.deepEqual(await run('remove'),{commandAttempts:2});
 const after=ok(await call(f.owner,path));assert.equal(after.shopRevision,5);
 const survivors=expectedMeals.slice(1);
 assert.deepEqual(new Map(after.meals.map(m=>[m.occurrenceId,m])),new Map(survivors.map(m=>[m.occurrenceId,m])));
 assert.deepEqual(after.lines,lines);assert.deepEqual(after.quote,initial.quote);
 const finalHistory=[...oldHistory,{occurrence_id:entries[0].occurrenceId,revision:5,meal:null}];
 assert.deepEqual(await history(),finalHistory);
 const finalOperations=[{kind:'shop.create',n:1},{kind:'shop.patch',n:4}];assert.deepEqual(await operations(),finalOperations);
 const finalSnapshots=await snapshots();assert.equal(finalSnapshots.length,5);assert.deepEqual(finalSnapshots.slice(0,4),oldSnapshots);
 assert.deepEqual(await run('read',planner),{commandAttempts:0});
 const reader=ok(await call(planner,changePath));assert.equal(reader.shopper,false);assert.equal(reader.shopRevision,5);
 assert.deepEqual(new Map(reader.meals.map(m=>[m.occurrenceId,m])),new Map(survivors.map(m=>[m.occurrenceId,m])));
 assert.equal(reader.lines,undefined);assert.equal(reader.quote,undefined);assert.equal((await call(planner,path)).status,404);
 assert.deepEqual(await history(),finalHistory);assert.deepEqual(await snapshots(),finalSnapshots);assert.deepEqual(await operations(),finalOperations);
});

test('standalone pantry freezer enters the legacy shared allocator once while fridge stays outside the old wire',async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),q=f.quantity;
 ok(await f.write('delivery.match',{...f.match,supplyRevision:4,matched:false}));
 async function add(location,quantity) {
   const current=ok(await call(f.owner,f.base+'/pantry'));
   const c={v:1,kind:'pantry.addLot',replayWindow:f.owner.window,clientKey:randomUUID(),grantEpoch:current.grantEpoch,pantryRevision:current.pantryRevision,
     body:{foodName:'Frozen wraps',location,storedAt:p.time,useFirstAt:null,exclusionTags:[],confirmedAt:p.time,quantity}};
   const receipt=ok(await call(f.owner,f.base+'/pantry/commands','POST',c));
   return {c,receipt};
 }
 const fridge=await add('fridge',q(0)),freezer=await add('freezer',q(5)),lotId=freezer.receipt.lotId;
 assert.deepEqual((await p.stock()).lots.map(l=>l.lotId),[lotId]);
 assert.equal((await p.send(p.envelope('pantry.select',{...await p.scope(),lotId:fridge.receipt.lotId,selected:true}))).status,404);
 const old=p.envelope('pantry.select',{...await p.scope(),lotId,selected:true});
 const collision=await p.send({...old,clientKey:freezer.c.clientKey});assert.equal(collision.data.error.code,'key_reused');
 ok(await p.send(old));
 const reverseCollision=await call(f.owner,f.base+'/pantry/commands','POST',{...freezer.c,clientKey:old.clientKey});
 assert.equal(reverseCollision.data.error.code,'key_reused');
 await p.edit('pantry.match',{lotId,...p.match,matched:true});
 const pin=await p.edit('pantry.reserve',{lotId,...p.match,groupId:f.lunch.id,predecessorId:null,quantity:q(2)});
 const held=(await p.joint()).needs.filter(n=>n.occurrenceId===p.match.occurrenceId);
 assert.deepEqual(held.map(n=>n.freezer.numerator),['3','2']);
 assert.equal(held[1].reservations[0].reservationId,pin.operationId);
 const basis=await realRecoveryRead(f);
 assert.equal(basis.basis.sources.find(s=>s.id===lotId).shopId,null);
 const fromHouse=ok(await call(f.owner,f.base+'/pantry')).lots.find(l=>l.lotId===lotId);
 assert.deepEqual(fromHouse.observation.quantity,q(5));assert(!('reservations' in fromHouse));
 const householdPage=ok(await call(f.owner,f.base+'/pantry'));
 const correction={...freezer.c,kind:'pantry.correctCount',clientKey:randomUUID(),pantryRevision:householdPage.pantryRevision,
   body:{lotId,predecessorId:fromHouse.observation.observationId,confirmedAt:p.time,quantity:q(1)}};
 const corrected=ok(await call(f.owner,f.base+'/pantry/commands','POST',correction));
 assert.equal(corrected.lotId,lotId);
 assert.deepEqual(ok(await call(f.owner,f.base+'/pantry/commands','POST',correction)),corrected);
 assert.deepEqual(ok(await call(f.owner,f.base+'/pantry')).lots.find(l=>l.lotId===lotId).observation.quantity,q(1));
 assert.equal((await p.joint()).needs.flatMap(n=>n.reservations).find(r=>r.reservationId===pin.operationId).backed.numerator,'1');
 // A separate shop shares an ordinary lot but never selected the standalone
 // count. Its shopper can keep using the joint allocator without a pantry grant.
 const common=(await p.create('Legacy pantry source')).lotId;
 await p.edit('pantry.select',{lotId:common,selected:true});
 const secondShop=await f.shop(),secondBase={shopRevision:1,authorityEpoch:1},other=pantryHarness(f,secondShop,secondBase);
 ok(await other.send(other.envelope('shop.reportPlaced',{occurredAt:p.time})));secondBase.shopRevision++;
 await other.edit('pantry.select',{lotId:common,selected:true});
 ok(await other.send(other.envelope('shop.transferAuthority',{newShopperId:f.planner.id})));
 const separateCoverage=ok(await call(f.planner,other.path+'/coverage'));
 assert(!JSON.stringify(separateCoverage).includes(lotId));
 ok(await f.write('shop.transferAuthority',{newShopperId:f.planner.id}));
 assert.deepEqual(ok(await call(f.owner,f.base+'/pantry/commands','POST',freezer.c)),freezer.receipt);
 const ungranted=ok(await call(f.planner,p.path));assert.equal(ungranted.lots.some(l=>l.lotId===lotId),false);
 assert.equal((await call(f.planner,p.path+'/coverage')).status,404);
 const grant=async(enabled,expectedGrantEpoch)=>ok(await call(f.owner,f.base+'/pantry/grants','POST',{v:1,memberId:f.planner.id,enabled,expectedGrantEpoch}));
 await grant(true,0);
 const page=ok(await call(f.planner,p.path));
 const row={pantryRevision:page.pantryRevision,supplyRevision:page.supplyRevision,lotId,
   predecessorId:page.lots.find(l=>l.lotId===lotId).observation.observationId,confirmedAt:p.time,quantity:q(1)};
 const {previewDigest}=ok(await call(f.planner,p.path+'/observation-preview','POST',row));
 const cmd={v:1,replayWindow:f.planner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'pantry.observe',
   base:{shopRevision:page.shopRevision,authorityEpoch:page.authorityEpoch},body:{...row,previewDigest}};
 const observe=()=>call(f.planner,f.base+'/commands','POST',cmd);
 const accepted=ok(await observe()); assert.deepEqual(ok(await observe()),accepted);
 await grant(false,1);assert.equal((await observe()).status,409);
 await grant(true,2);assert.equal((await observe()).data.error.code,'refresh_required');
 const coverage=ok(await call(f.planner,p.path+'/coverage'));
 assert.equal(coverage.needs.flatMap(n=>n.reservations).find(r=>r.reservationId===pin.operationId).backed.numerator,'1');
});

test('ingredient substitutions enforce the reviewed profile at planner proposal and shopper commit',async()=>{
  const f=await mealFixture(),path=f.base+'/meal-preferences';
  const settings={exclusions:['peanut'],availableAppliances:['stove'],dislikes:[],preferredBrands:['Casa'],strictDislikes:false,strictBrands:true,strictEffort:false};
  const command={v:1,clientKey:randomUUID(),replayWindow:f.owner.window,grantEpoch:0,expectedRevision:null,settings};
  const profile=ok(await call(f.owner,path,'POST',command));
  assert.equal(ok(await call(f.planner,f.changePath)).preferenceRevision,profile.revision);
  const ingredient={id:randomUUID(),name:'Rice',quantity:null,groupIds:[],exclusions:[]};
  const meal=structuredClone(f.changed);
  meal.planning.ingredients.push(ingredient);
  const propose=(preferenceReview)=>call(f.planner,f.changePath,'POST',{...f.proposal,meal,preferenceReview});
  const evidence={reviewedIngredientDetails:[],requiredAppliances:['stove'],brands:['Casa']},review={revision:profile.revision,evidence};
  assert.equal((await propose(undefined)).status,409);
  assert.equal((await propose({revision:profile.revision})).status,409);
  assert.equal((await propose({...review,evidence:{...evidence,brands:[]}})).status,409);
  assert.equal((await propose({...review,evidence:{...evidence,reviewedIngredientDetails:['peanut oil']}})).status,409);
  ok(await propose(review));
  ok(await call(f.owner,path,'POST',{...command,clientKey:randomUUID(),expectedRevision:profile.revision,settings:{...settings,exclusions:['rice']}}));
  const page=ok(await call(f.planner,f.changePath));
  assert.equal(page.proposals[0].requiresPreferenceReview,true);
  const apply=(extra)=>call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId:f.proposal.occurrenceId,baseMealRevision:2,meal,...extra}));
  assert.equal((await apply({changeProposalId:f.proposal.proposalId})).status,409);
  assert.equal((await apply({preferenceReview:review})).status,409);
  assert.equal((await apply({})).status,409);
  assert.deepEqual(ok(await call(f.owner,f.path)).meals[0].meal,f.meal);
  ok(await call(f.planner,f.changePath,'POST',{...f.proposal,proposalId:randomUUID()}));
});

test('household staples require reviewed comparable deliveries, live grants and current demand',async()=>{
 const f=await reservationFixture(),scope=f.base+'/pantry/staples',p=pantryHarness(f);
 const zone='America/New_York',date=n=>new Date(Date.now()-n*86_400_000).toISOString().slice(0,10);
 const read=async(actor=f.owner)=>ok(await call(actor,scope+'?zone='+zone));
 const post=(c,actor=f.owner)=>call(actor,scope,'POST',c);
 function intent(state,action,actor=f.owner){return {v:1,zone,pantryRevision:state.pantryRevision,grantEpoch:state.grantEpoch,
   expectedRevision:state.revision,clientKey:randomUUID(),replayWindow:actor.window,action};}
 const write=async action=>ok(await post(intent(await read(),action)));
 assert.equal((await call(f.planner,scope)).status,404);
 assert.equal((await read()).enabled,false);
 const enabled=await write({kind:'enable',enabled:true});assert.deepEqual(enabled.groups,[]);
 const recalled=await write({kind:'remember',name:'Oats'});
 assert.deepEqual(recalled.groups.map(g=>[g.name,g.purchases,g.prompt]),[['Oats',[],null]]);
 const forgot=await write({kind:'forget',groupId:recalled.groups[0].id});assert.deepEqual(forgot.groups,[]);
 const added=await p.edit('pantry.storeDelivery',{sourceId:f.sourceId,location:'freezer',storedAt:p.time,useFirstAt:null});
 assert.equal(added.lotId,f.sourceId);
 const firstAction={kind:'purchase',groupId:null,name:'Wraps',lotId:f.sourceId,observationId:f.usable.observationId,purchaseDay:date(50)};
 const envelope=intent(await read(),firstAction),first=ok(await post(envelope));
 assert.deepEqual(ok(await post(envelope)),first);
 const [group]=first.groups;assert.equal(group.prompt,null);assert.equal(group.purchases.length,1);
 const repeated=await write({...firstAction,groupId:group.id,name:null});
 assert.equal(repeated.groups[0].purchases.length,1);
 assert.equal((await post(intent(await read(),{...firstAction,name:'Another household staple'}))).status,409);
 assert.equal((await post(intent(await read(),{...firstAction,groupId:group.id,name:null,observationId:randomUUID()}))).status,409);
 const manual=await p.create('Wraps');
 assert.equal((await post(intent(await read(),{...firstAction,groupId:group.id,name:null,lotId:manual.lotId}))).status,404);
 async function another(day){
   const shop=await f.shop(),base={shopRevision:1,authorityEpoch:1},h=pantryHarness(f,shop,base);
   const initial=ok(await call(f.owner,f.base+'/shops/'+shop));
   ok(await h.send(h.envelope('shop.reportPlaced',{occurredAt:p.time})));base.shopRevision++;
   const delivery=async()=>ok(await call(f.owner,f.base+'/shops/'+shop+'/delivery-evidence'));
   const snapshot=await delivery(),source=ok(await h.send(h.envelope('delivery.register',{supplyRevision:snapshot.supplyRevision,
     placedRevision:snapshot.placedRevision,lineId:initial.lines[0].lineId,segmentKey:randomUUID(),foodName:'Tortillas',exclusionTags:[]}))).sourceId;
   const arrival=randomUUID(),usable=randomUUID();
   ok(await h.send(h.envelope('delivery.arrival',{supplyRevision:(await delivery()).supplyRevision,sourceId:source,
     observationId:arrival,predecessorId:null,arrivedAt:p.time,received:f.quantity(6)})));
   ok(await h.send(h.envelope('delivery.usable',{supplyRevision:(await delivery()).supplyRevision,sourceId:source,
     observationId:usable,predecessorId:null,arrivalObservationId:arrival,confirmedAt:p.time,usable:f.quantity(5)})));
   await h.edit('pantry.storeDelivery',{sourceId:source,location:'freezer',storedAt:p.time,useFirstAt:null});
   return write({...firstAction,groupId:group.id,name:null,lotId:source,observationId:usable,purchaseDay:date(day)});
 }
 assert.equal((await another(43)).groups[0].prompt,null);
 const current=await another(36),originalQuestion=current.groups[0].prompt;
 assert.equal(originalQuestion.intervalDays,7);assert.equal(originalQuestion.purchaseDays,3);
 assert.deepEqual(ok(await post(envelope)),current);
 assert.equal((await post({...envelope,action:{...firstAction,name:'Other'}})).data.error.code,'key_reused');
 const newObservation=randomUUID();
 ok(await f.write('delivery.usable',{...f.usable,supplyRevision:(await f.delivery()).supplyRevision,observationId:newObservation,
   predecessorId:f.usable.observationId,confirmedAt:new Date().toISOString()}));
 const requiringReview=await read();assert.equal(requiringReview.groups[0].prompt,null);
 const currentFirstAction={...firstAction,observationId:newObservation};
 const reread=await write({...currentFirstAction,groupId:group.id,name:null}),question=reread.groups[0].prompt;
 assert.equal(reread.groups[0].purchases.length,3);assert.notEqual(question.basis,originalQuestion.basis);
 const noShopInfo=JSON.stringify(current);assert(!noShopInfo.includes(f.shopId));assert(!noShopInfo.includes(f.planner.id));
 const breadRequest=ok(await f.send(f.command('request.send',{clientRequestId:randomUUID(),originalItem:'Bread',
   ownQuantity:null,authoredAt:p.time,route:'next'}))).request;
 assert.equal((await read()).groups[0].prompt,null,'Unclassified demand keeps the question on hold');
 const bread=(await p.create('Bread')).lotId;
 ok(await p.send((await p.preview(bread,f.quantity(2))).cmd));
 const afterBread=await read();
 assert.equal(afterBread.groups.length,1,'Bread was recorded in the pantry, never enrolled as a staple');
 assert.deepEqual(afterBread.groups[0].prompt,question,'A separate reviewed pantry food does not hide a due staple');
 assert(!JSON.stringify(afterBread).includes('Bread'),'The reminder response must omit other foods and request wording');
 await p.create('Bread',['sesame-free']);
 assert.equal((await read()).groups[0].prompt,null,'The bare request cannot distinguish pantry lots with different exclusions');
 const removeBread=f.command('request.withdraw',{requestId:breadRequest.requestId});
 removeBread.base.requestRevision=breadRequest.revision;ok(await f.send(removeBread));
 const open=f.command('request.send',{clientRequestId:randomUUID(),originalItem:'Wraps',ownQuantity:null,authoredAt:p.time,route:'next'});
 const requested=await f.send(open);assert.equal(requested.status,200,JSON.stringify(requested.data));
 assert.equal((await read()).groups[0].prompt,null);
 assert.equal((await post(intent(await read(),{kind:'answer',groupId:group.id,basis:question.basis,choice:'dismiss'}))).status,409);
 const request=requested.data.request,withdraw=f.command('request.withdraw',{requestId:request.requestId});
 withdraw.base.requestRevision=request.revision;ok(await f.send(withdraw));
 const returned=(await read()).groups[0].prompt;assert.equal(returned.basis,question.basis);
 const snoozed=await write({kind:'answer',groupId:group.id,basis:returned.basis,choice:'snooze'});assert.equal(snoozed.groups[0].prompt,null);
 assert.deepEqual(await read(),snoozed);
 const grant=async(enabled,expectedGrantEpoch)=>ok(await call(f.owner,f.base+'/pantry/grants','POST',
   {v:1,memberId:f.planner.id,enabled,expectedGrantEpoch}));
 await grant(true,0);
 const other=await read(f.planner);assert.equal(other.enabled,false);assert.deepEqual(other.groups,[]);
 const allow=intent(other,{kind:'enable',enabled:true},f.planner);assert.equal(ok(await post(allow,f.planner)).enabled,true);
 await grant(false,1);assert.equal((await post(allow,f.planner)).status,404);
 await grant(true,2);assert.equal((await post(allow,f.planner)).status,409);assert.equal((await read(f.planner)).enabled,false);
 const removed=await write({kind:'removePurchase',groupId:group.id,lotId:f.sourceId});
 assert.equal(removed.groups[0].purchases.length,2);assert.equal(removed.groups[0].prompt,null);
 const off=await write({kind:'enable',enabled:false});assert.deepEqual(off.groups,[]);assert.equal((await read()).enabled,false);
 const regranted=await read(f.planner);
 const allowed=ok(await post(intent(regranted,{kind:'enable',enabled:true},f.planner),f.planner));
 const plannerPurchase=intent(allowed,currentFirstAction,f.planner);
 assert.equal(ok(await post(plannerPurchase,f.planner)).groups.length,1);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.owner.id]);
 const retained=await read(f.planner);assert.equal(retained.enabled,true);assert.deepEqual(retained.groups,[]);
 assert.deepEqual(ok(await post(plannerPurchase,f.planner)),retained);
});

async function reviewedCookingFixture(settings={}){
 const f=await reservationFixture(settings),p=pantryHarness(f);
 await p.edit('pantry.storeDelivery',{sourceId:f.sourceId,location:'pantry',storedAt:p.time,useFirstAt:null});
 const manual=(await p.create('Second package')).lotId;
 await p.edit('pantry.select',{lotId:manual,selected:true});
 await p.edit('pantry.match',{lotId:manual,...p.match,matched:true});
 ok(await p.send((await p.preview(manual,f.quantity(5))).cmd));
 const path=f.path+'/cook-completion?occurrenceId='+p.match.occurrenceId;
 const review=async()=>ok(await call(f.owner,path));
 const stock=async()=>ok(await call(f.owner,f.base+'/pantry'));
 const body=async()=>{
   const draft=await review(),{shopRevision,authorityEpoch,...base}=draft.base;
   return {draft,base};
 };
 const need=(draft,id,n)=>draft.needs.find(need=>need.id===id)?.lots.find(l=>l.lotId===n);
 const known=(needID,lot,q)=>({kind:'known',rowId:randomUUID(),needId:needID,lotId:lot.lotId,headId:lot.headId,quantity:f.quantity(q)});
 return {...f,p,manual,path,review,stock,body,need,known};
}

test('active shared cooking blocks dinner swap while an undone completion remains historical',async()=>{
 const f=await reviewedCookingFixture(),prepared=await f.body();
 const complete=ok(await f.send(f.command('cook.complete',{...prepared.base,servings:2,
   uses:prepared.draft.needs.map(n=>({rowId:randomUUID(),needId:n.id,kind:'notUsed'})),outputs:[]})));
 const path=f.base+'/shops/'+f.shopId+'/meal-recovery';
 async function swap(){
   const page=ok(await call(f.owner,path)),old=page.meals.find(m=>m.occurrenceId===prepared.draft.base.occurrenceId);
   const replacement={...old,title:'Freshly reviewed supper',revisionId:randomUUID(),needs:old.needs.map(n=>
     n.priority==='protected'?n:{...n,id:randomUUID(),ingredientId:randomUUID()})};
   return call(f.owner,path+'/preview','POST',{v:1,base:page.base,intent:{dinnerSwap:true,
     occurrenceId:old.occurrenceId,targetDigest:page.targetDigests.find(d=>d.occurrenceId===old.occurrenceId).digest,
     replacement,reviewedAt:page.asOf,repeatOfOccurrenceId:null,agreesToRepeat:false,proposesExtraTrip:false,
     agreesToExtraTrip:false,acceptsUnresolved:true}});
 }
 assert.equal((await swap()).status,409);
 const undo=f.command('cook.undo',{...(await f.body()).base,cookId:complete.cookId});
 ok(await f.send(undo));
 const stock=await f.stock();
 ok(await swap());
 assert.deepEqual((await f.stock()).lots,stock.lots,'Swap review does not consume or restore food');
 const history=(await admin.query('SELECT undone_by FROM ritc.shared_cook WHERE household_id=$1 AND operation_id=$2',[f.h,complete.cookId])).rows;
 assert.equal(history.length,1);assert(history[0].undone_by,'Undo keeps the original cooking audit record');
});

test('optional shared meal feedback binds consent, source, adult and replay window and clears on cooking Undo',async()=>{
 const f=await reviewedCookingFixture();
 const {draft,base}=await f.body();
 const path=f.path.replace(/\/cook-completion\?.*/, '/cook-feedback/'+draft.base.occurrenceId);
 assert.equal((await call(f.owner,path)).status,404);
 const cook=f.command('cook.complete',{...base,servings:2,uses:draft.needs.map(n=>({rowId:randomUUID(),needId:n.id,kind:'notUsed'})),outputs:[]});
 const receipt=ok(await f.send(cook));
 const read=async()=>ok(await call(f.owner,path));
 const initial=await read(),stock=await f.stock();
 assert.deepEqual(initial.shared,[]);assert.deepEqual(initial.own,[]);assert.equal(initial.revision,null);
 const command={v:1,cookId:receipt.cookId,grantEpoch:initial.grantEpoch,authorityEpoch:initial.authorityEpoch,
   expectedRevision:null,clientKey:randomUUID(),replayWindow:f.owner.window,reactions:['childrenLikedIt','tooManyLeftovers']};
 const save=async body=>call(f.owner,path,'PUT',body);
 const accepted=ok(await save(command));assert.deepEqual(ok(await save(command)),accepted);
 assert.deepEqual((await read()).shared,command.reactions);
 assert.equal((await save({...command,reactions:['tooMuchEffort']})).status,409);
 assert.equal((await save({...command,clientKey:randomUUID(),grantEpoch:command.grantEpoch+1})).status,409);
 assert.equal((await call(f.planner,path)).status,404);
 const removed=ok(await save({...command,clientKey:randomUUID(),expectedRevision:accepted.revision,reactions:[]}));
 assert.notEqual(removed.revision,accepted.revision);assert.deepEqual((await read()).shared,[]);
 assert.equal((await save({...command,clientKey:randomUUID()})).status,409);
 const after=await f.stock();assert.deepEqual(after.lots,stock.lots);assert.equal(after.pantryRevision,stock.pantryRevision);
 const undo=f.command('cook.undo',{...(await f.body()).base,cookId:receipt.cookId});
 ok(await f.send(undo));
 assert.equal((await call(f.owner,path)).status,404);assert.equal((await save(command)).status,404);
 const retained=await admin.query('SELECT count(*)::int AS n FROM ritc.meal_feedback_receipt WHERE cook_id=$1',[receipt.cookId]);
 assert.equal(retained.rows[0].n,0);
});

test('household feedback survives authorized shopper handoff and is withdrawn on grant revocation or author erasure',async()=>{
 const f=await reviewedCookingFixture();
 const {draft,base}=await f.body();
 const cook=ok(await f.send(f.command('cook.complete',{...base,servings:2,
   uses:draft.needs.map(n=>({rowId:randomUUID(),needId:n.id,kind:'notUsed'})),outputs:[]})));
 const path=f.path.replace(/\/cook-completion\?.*/, '/cook-feedback/'+draft.base.occurrenceId);
 const read=async actor=>ok(await call(actor,path));
 const consent=(actor,page,reactions)=>({v:1,cookId:cook.cookId,grantEpoch:page.grantEpoch,authorityEpoch:page.authorityEpoch,
   expectedRevision:page.revision,clientKey:randomUUID(),replayWindow:actor.window,reactions});
 const ownerEdit=consent(f.owner,await read(f.owner),['makeAgain']);
 ok(await call(f.owner,path,'PUT',ownerEdit));
 ok(await f.write('shop.transferAuthority',{newShopperId:f.planner.id}));f.snapshot.authorityEpoch++;
 const grant=(enabled,expectedGrantEpoch)=>call(f.owner,f.base+'/pantry/grants','POST',{v:1,memberId:f.planner.id,enabled,expectedGrantEpoch});
 assert.equal((await call(f.planner,path)).status,404);ok(await grant(true,0));
 const plannerPage=await read(f.planner);
 assert.deepEqual(plannerPage.own,[]);assert.deepEqual(plannerPage.shared,['makeAgain']);
 assert(!JSON.stringify(plannerPage).includes(f.owner.id));
 assert.equal((await call(f.owner,path,'PUT',ownerEdit)).status,404);
 const second=consent(f.planner,plannerPage,['childrenLikedIt']);
 ok(await call(f.planner,path,'PUT',second));
 assert.deepEqual((await read(f.planner)).shared,['makeAgain','childrenLikedIt']);
 ok(await grant(false,1));assert.equal((await call(f.planner,path,'PUT',second)).status,404);
 ok(await grant(true,2));assert.equal((await call(f.planner,path,'PUT',second)).status,409);
 const again=await read(f.planner);assert.deepEqual(again.own,[]);assert.deepEqual(again.shared,['makeAgain']);
 const third=consent(f.planner,again,['tooMuchEffort']);ok(await call(f.planner,path,'PUT',third));
 const withdrawal=f.base+'/pantry/my-feedback-withdrawal';
 const own=ok(await call(f.owner,withdrawal));assert.equal(own.count,1);
 assert.deepEqual(Object.keys(own).sort(),['basis','count','grantEpoch','v']);
 const withdraw={v:1,grantEpoch:own.grantEpoch,basis:own.basis};
 assert.equal(ok(await call(f.owner,withdrawal,'POST',withdraw)).count,0);
 assert.equal(ok(await call(f.owner,withdrawal,'POST',withdraw)).count,0);
 assert.deepEqual((await read(f.planner)).shared,['tooMuchEffort']);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 const records=await admin.query('SELECT member_id FROM ritc.household_meal_feedback WHERE household_id=$1',[f.h]);
 assert.deepEqual(records.rows.map(row=>row.member_id),[f.owner.id]);
 const receipts=await admin.query('SELECT count(*)::int AS n FROM ritc.meal_feedback_receipt WHERE household_id=$1 AND member_id=$2',[f.h,f.planner.id]);
 assert.equal(receipts.rows[0].n,0);
});

test('shared cooking batches lot splits, fulfills only actual holds, recovers its receipt and compensates unrelated changes',async()=>{
 const f=await reviewedCookingFixture();
 ok(await f.write('delivery.reserve',{...f.reservation,supplyRevision:4}));
 const {draft,base}=await f.body(),[dinner,lunch]=draft.needs;
 assert.notDeepEqual(dinner.groupNames,lunch.groupNames);
 assert.equal(f.need(draft,lunch.id,f.sourceId).location,'pantry');
 const output={lotId:randomUUID(),name:'Cooked wraps',portions:2,location:'freezer'};
 const uses=[f.known(dinner.id,f.need(draft,dinner.id,f.manual),2),f.known(lunch.id,f.need(draft,lunch.id,f.sourceId),2)];
 const command=f.command('cook.complete',{...base,servings:3,uses,outputs:[output]});
 const over=structuredClone(command);over.body.uses[0].quantity=f.quantity(900);
 assert.equal((await f.send(over)).data.error.code,'reservation_review_required');
 assert.equal((await f.review()).completion,null);
 const receipt=ok(await f.send(command));
 assert.deepEqual(ok(await f.send(command)),receipt);
 assert.equal((await f.review()).completion.servings,3);
 const stock=(await f.stock()).lots;
 assert.deepEqual([f.sourceId,f.manual,output.lotId].map(id=>stock.find(l=>l.lotId===id).observation.quantity.amount.numerator),[3,3,2]);
 // A cook balance must not replace the evidence reviewed for a staple purchase.
 const physical=stock.find(l=>l.lotId===f.sourceId);
 assert.equal(physical.observation.quantity.amount.numerator,3);
 assert.notEqual(physical.observation.observationId,f.usable.observationId);
 assert.equal(physical.purchaseObservation.observationId,f.usable.observationId);
 assert.equal(physical.purchaseObservation.quantity.amount.numerator,5);
 assert.equal(stock.find(l=>l.lotId===f.manual).purchaseObservation,null);
 const staplePath=f.base+'/pantry/staples',zone='America/New_York';
 const stapleRead=async()=>ok(await call(f.owner,staplePath+'?zone='+zone));
 const stapleCommand=async action=>{const state=await stapleRead();return {v:1,zone,
   pantryRevision:state.pantryRevision,grantEpoch:state.grantEpoch,expectedRevision:state.revision,
   clientKey:randomUUID(),replayWindow:f.owner.window,action};};
 ok(await call(f.owner,staplePath,'POST',await stapleCommand({kind:'enable',enabled:true})));
 const purchase={kind:'purchase',groupId:null,name:'Wraps',lotId:f.sourceId,
   observationId:physical.purchaseObservation.observationId,purchaseDay:'2026-11-01'};
 assert.equal((await call(f.owner,staplePath,'POST',await stapleCommand({...purchase,observationId:physical.observation.observationId}))).status,409);
 const purchaseCommand=await stapleCommand(purchase);
 const purchased=ok(await call(f.owner,staplePath,'POST',purchaseCommand));
 assert.equal(purchased.groups[0].purchases[0].lotId,f.sourceId);
 assert.equal((await admin.query('SELECT usable_id FROM ritc.staple_purchase WHERE household_id=$1 AND lot_id=$2',[f.h,f.sourceId])).rows[0].usable_id,f.usable.observationId);
 assert.deepEqual((await f.stock()).lots,stock,'Reviewing a purchase never changes physical food');
 const history=ok(await call(f.owner,f.base+'/shops/'+f.shopId+'/records/history/v1')).record.stockHistory;
 const savedBatch=history.events.filter(e=>e.pantryRevision===receipt.pantryRevision);
 assert.equal(savedBatch.length,3);assert.equal(new Set(savedBatch.map(e=>e.eventId)).size,3);
 assert.equal(savedBatch.find(e=>e.lotId===f.sourceId).deliveryUsableId,f.usable.observationId);
 const facts=(await admin.query('SELECT count(*)::int n,count(DISTINCT pantry_revision)::int revisions,count(DISTINCT event_id)::int ids FROM ritc.pantry_event WHERE household_id=$1 AND operation_id=$2',[f.h,receipt.operationId])).rows[0];
 assert.deepEqual(facts,{n:3,revisions:1,ids:3});
 assert.equal((await f.delivery()).sources.find(s=>s.sourceId===f.sourceId).reservations[0].quantity,null);
 assert.equal((await f.delivery()).sources.find(s=>s.sourceId===f.sourceId).confirmed.quantity.amount.numerator,3);
 assert.equal((await f.delivery()).sources.find(s=>s.sourceId===f.sourceId).usable.usable.amount.numerator,5);
 assert.equal((await call(f.planner,f.path)).status,404);
 const unrelated=(await f.p.create('Other food')).lotId;
 const undo=f.command('cook.undo',{...(await f.body()).base,cookId:receipt.cookId});
 const undone=ok(await f.send(undo));assert.deepEqual(ok(await f.send(undo)),undone);
 const after=(await f.stock()).lots;assert(after.some(l=>l.lotId===unrelated));
 assert.deepEqual([f.sourceId,f.manual].map(id=>after.find(l=>l.lotId===id).observation.quantity.amount.numerator),[5,5]);
 assert.equal((await f.review()).completion,null);
 assert.deepEqual(after.find(l=>l.lotId===f.sourceId).purchaseObservation,physical.purchaseObservation);
 assert.deepEqual((await stapleRead()).groups,purchased.groups);
 assert.deepEqual(ok(await call(f.owner,staplePath,'POST',purchaseCommand)).groups,purchased.groups);
 assert.equal((await f.delivery()).sources.find(s=>s.sourceId===f.sourceId).reservations[0].quantity.amount.numerator,2);
 // An exhausted batch is still a real purchase, while its current usable amount is zero.
 const full=await f.body(),[nextDinner,nextLunch]=full.draft.needs;
 ok(await f.send(f.command('cook.complete',{...full.base,servings:3,outputs:[],uses:[
   f.known(nextDinner.id,f.need(full.draft,nextDinner.id,f.sourceId),3),
   f.known(nextLunch.id,f.need(full.draft,nextLunch.id,f.sourceId),2)]})));
 const exhausted=(await f.stock()).lots.find(l=>l.lotId===f.sourceId);
 assert.equal(exhausted.observation.quantity.amount.numerator,0);
 assert.deepEqual(exhausted.purchaseObservation,physical.purchaseObservation);
 assert.deepEqual((await stapleRead()).groups,purchased.groups);
});

test('unknown shared cooking use retains history, allows counted leftovers and guards later output promises',async()=>{
 const f=await reviewedCookingFixture(),{draft,base}=await f.body(),[dinner,lunch]=draft.needs;
 const source=f.need(draft,dinner.id,f.manual);
 const unknown={kind:'unknown',rowId:randomUUID(),needId:dinner.id,lotId:f.manual,headId:source.headId};
 const other={kind:'unknown',rowId:randomUUID(),needId:lunch.id,lotId:null,headId:null};
 const output={lotId:randomUUID(),name:'Lunch portions',portions:2,location:'freezer'};
 const submitted=f.command('cook.complete',{...base,servings:4,uses:[unknown,other],outputs:[output]});
 const receipt=ok(await f.send(submitted));
 assert.equal((await f.stock()).lots.find(l=>l.lotId===f.manual).observation.quantity,null);
 assert.equal((await f.review()).completion.unresolved.length,2);
 const newer=(await f.body()),headId=newer.draft.needs[0].lots.find(l=>l.lotId===f.manual).headId;
 const resolution=f.command('cook.resolve',{...newer.base,cookId:receipt.cookId,rowId:unknown.rowId,lotId:f.manual,headId,quantity:f.quantity(2),includedInCount:false});
 const resolved=ok(await f.send(resolution));assert.deepEqual(ok(await f.send(resolution)),resolved);
 assert.equal((await f.stock()).lots.find(l=>l.lotId===f.manual).observation.quantity.amount.numerator,3);
 assert.equal((await f.review()).completion.unresolved.length,1);
 await f.p.edit('pantry.select',{lotId:output.lotId,selected:true});
 const undo=f.command('cook.undo',{...(await f.body()).base,cookId:receipt.cookId});
 assert.equal((await f.send(undo)).data.error.code,'stale_supply');
 assert.equal((await f.stock()).lots.find(l=>l.lotId===output.lotId).observation.quantity.amount.numerator,2);
});

test('shared cooking reconciles a newer delivery recount once, and rejects prior grants and foreign receipts',async()=>{
 const f=await reviewedCookingFixture(),grant=(enabled,expectedGrantEpoch)=>call(f.owner,f.base+'/pantry/grants','POST',{v:1,memberId:f.planner.id,enabled,expectedGrantEpoch});
 ok(await f.write('shop.transferAuthority',{newShopperId:f.planner.id}));f.snapshot.authorityEpoch++;
 assert.equal((await call(f.planner,f.path)).status,404);
 ok(await grant(true,0));
 const path=f.path;
 const current=async()=>ok(await call(f.planner,path));
 const edit=(kind,fields,actor=f.planner)=>f.send(f.command(kind,fields,actor),actor);
 const fields=page=>{const {shopRevision,authorityEpoch,...values}=page.base;return values;};
 const review=await current(),[a,b]=review.needs,lot=a.lots.find(s=>s.lotId===f.sourceId);
 const unknown={rowId:randomUUID(),needId:a.id,kind:'unknown',lotId:lot.lotId,headId:lot.headId};
 const command=f.command('cook.complete',{...fields(review),uses:[unknown,{rowId:randomUUID(),needId:b.id,kind:'notUsed'}],servings:2,outputs:[]},f.planner);
 const receipt=ok(await f.send(command,f.planner));
 const changed=structuredClone(command);changed.body.servings=3;
 assert.equal((await f.send(changed,f.planner)).data.error.code,'key_reused');
 const nextId=randomUUID();
 ok(await edit('delivery.usable',{...f.usable,supplyRevision:4,observationId:nextId,predecessorId:f.usable.observationId,usable:f.quantity(3)}));
 const later=await current();
 const decision={...fields(later),cookId:receipt.cookId,rowId:unknown.rowId,lotId:lot.lotId,headId:nextId,quantity:f.quantity(2),includedInCount:false};
 assert.equal((await edit('cook.resolve',decision)).data.error.code,'stale_supply');
 const resolve=f.command('cook.resolve',{...decision,includedInCount:true},f.planner);
 assert.deepEqual(ok(await f.send(resolve,f.planner)),ok(await f.send(resolve,f.planner)));
 assert.equal((await current()).needs[0].lots.find(l=>l.lotId===lot.lotId).quantity.amount.numerator,3);
 assert.equal((await edit('cook.undo',{...fields(await current()),cookId:receipt.cookId})).data.error.code,'stale_supply');
 ok(await grant(false,1));assert.notEqual((await f.send(command,f.planner)).status,200);
 assert.equal((await call(f.planner,path)).status,404);
 ok(await grant(true,2));assert.notEqual((await f.send(command,f.planner)).status,200);
 assert.notEqual((await f.send(resolve,f.planner)).status,200);
 ok(await f.write('shop.transferAuthority',{newShopperId:f.owner.id}));f.snapshot.authorityEpoch++;
 assert.equal((await call(f.planner,path)).status,404);
 const before=await f.stock();assert.equal(before.lots.find(l=>l.lotId===lot.lotId).observation.quantity.amount.numerator,3);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 assert.equal((await admin.query('SELECT count(*)::int AS count FROM ritc.shared_cook WHERE household_id=$1',[f.h])).rows[0].count,0);
 assert.equal((await f.stock()).lots.some(l=>l.lotId===lot.lotId),false);
});

test('shared cooking records a mixed tortilla, salt and oil meal with refrigerated lunch portions reserved only once',async()=>{
 const f=await reviewedCookingFixture({seasonings:true,rival:true}),q=f.quantity;
 const starting=await f.review(),salt=starting.needs.find(n=>n.name==='Salt'),oil=starting.needs.find(n=>n.name==='Olive oil');
 const oilLot=(await f.p.create('Olive oil')).lotId;
 const sealed=(await f.delivery()).meals.find(m=>m.occurrenceId===f.p.match.occurrenceId);
 const ingredientId=sealed.meal.planning.ingredients.find(i=>i.name==='Olive oil').id;
 await f.p.edit('pantry.select',{lotId:oilLot,selected:true});
 await f.p.edit('pantry.match',{lotId:oilLot,...f.p.match,ingredientId,matched:true});
 ok(await f.p.send((await f.p.preview(oilLot,{...q(6),unit:'milliliter'})).cmd));
 const {base,draft}=await f.body(),uses=draft.needs.map(n=>{
   if(n.id===salt.id) return {kind:'unknown',rowId:randomUUID(),needId:n.id,lotId:null,headId:null};
   if(n.id===oil.id) return {kind:'unknown',rowId:randomUUID(),needId:n.id,lotId:oilLot,headId:n.lots.find(l=>l.lotId===oilLot).headId};
   if(n===draft.needs[0]) return f.known(n.id,n.lots.find(l=>l.lotId===f.sourceId),2);
   return {kind:'notUsed',rowId:randomUUID(),needId:n.id};
 });
 const output={lotId:randomUUID(),name:'Cooked lunch',portions:2,location:'fridge'};
 const command=f.command('cook.complete',{...base,servings:3,uses,outputs:[output]});
 const receipt=ok(await f.send(command));assert.deepEqual(ok(await f.send(command)),receipt);
 assert.equal((await f.review()).completion.unresolved.length,2);
 const stock=(await f.stock()).lots;
 assert.equal(stock.find(l=>l.lotId===f.sourceId).observation.quantity.amount.numerator,3);
 assert.equal(stock.find(l=>l.lotId===oilLot).observation.quantity,null);
 assert.equal(stock.find(l=>l.lotId===output.lotId).observation.quantity.amount.numerator,2);
 const meal={occurrenceId:f.rivalOccurrence,mealRevision:4,ingredientId:f.match.ingredientId};
 await f.p.edit('pantry.select',{lotId:output.lotId,selected:true});
 await f.p.edit('pantry.match',{...meal,lotId:output.lotId,matched:true});
 await f.p.edit('pantry.reserve',{...meal,groupId:f.plates.id,lotId:output.lotId,quantity:q(1),predecessorId:null});
 const residual=(await f.p.joint()).needs.find(n=>n.occurrenceId===f.rivalOccurrence && n.ingredientId===meal.ingredientId);
 assert.equal(residual.reservations[0].backed.numerator,'1');assert.equal(residual.fridge.numerator,'2');
 const undo=f.command('cook.undo',{...(await f.body()).base,cookId:receipt.cookId});assert.equal((await f.send(undo)).data.error.code,'stale_supply');
});

test('reviewed household receipt can link an arrived delivery without adding its quantities or exposing its price to a shop',async()=>{
 const f=await reviewedCookingFixture(),before=await f.stock();
 const physical=before.lots.find(l=>l.lotId===f.sourceId);
 const line={ordinal:0,original:'Printed tortillas',foodName:'Tortillas',received:f.quantity(5),usable:f.quantity(5),
   paidUSDMinor:499,location:physical.location,delivery:{lotId:f.sourceId,observationId:physical.purchaseObservation.observationId}};
 const receipt={v:1,kind:'pantry.acquireReceipt',grantEpoch:before.grantEpoch,pantryRevision:before.pantryRevision,
   clientKey:randomUUID(),replayWindow:f.owner.window,body:{receiptId:randomUUID(),merchant:'Market',purchaseDay:'2026-01-05',zone:'UTC',lines:[line]}};
 const send=c=>call(f.owner,f.base+'/pantry/commands','POST',c);
 const stale=structuredClone(receipt);stale.body.lines[0].delivery.observationId=randomUUID();
 assert.equal((await send(stale)).data.error.code,'refresh_required');
 const saved=ok(await send(receipt));assert.equal(saved.receiptLines[0].lotId,f.sourceId);
 const after=await f.stock();const linked=after.lots.find(l=>l.lotId===f.sourceId);
 assert.deepEqual(linked.observation,physical.observation);assert.deepEqual(linked.purchaseObservation,physical.purchaseObservation);
 assert.equal((await f.p.stock()).lots.some(l=>l.receiptEvidence!==undefined),false);
 assert.equal(linked.receiptEvidence.line.paidUSDMinor,499);assert.equal(after.lots.length,before.lots.length);
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.pantry_event WHERE household_id=$1 AND operation_id=$2',[f.h,saved.operationId])).rows[0].n,0);
 assert.deepEqual(ok(await send(receipt)),saved);
 const duplicate={...receipt,clientKey:randomUUID(),pantryRevision:after.pantryRevision,body:{...receipt.body,receiptId:randomUUID()}};
 assert.equal((await send(duplicate)).data.error.code,'receipt_conflict');
});

test('household Tonight browses without a shop and chooses exactly one occurrence after rechecking stock and rights',async()=>{
 const f=await fixture(false),path=f.base+'/pantry/tonight';
 const browse=async()=>ok(await call(f.owner,path));
 const counts=async()=>Object.fromEntries(await Promise.all(['shop','shared_meal_revision','pantry_event','basket_line','tonight_choice'].map(async t=>[t,(await admin.query('SELECT count(*)::int n FROM ritc.'+t+' WHERE household_id=$1',[f.h])).rows[0].n])));
 const boot=ok(await call(f.owner,f.base+'/bootstrap'));assert.equal(boot.shopId,null);assert(boot.capabilities.includes('household_tonight'));
 const start=await counts(),empty=await browse();assert.deepEqual(empty.recipes,[]);assert.deepEqual(await counts(),start);
 const q=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:String(n)});
 const add=async(name,n)=>{const p=ok(await call(f.owner,f.base+'/pantry')),time=new Date(Date.now()-1000).toISOString();
   return ok(await call(f.owner,f.base+'/pantry/commands','POST',{v:1,kind:'pantry.addLot',clientKey:randomUUID(),replayWindow:f.owner.window,grantEpoch:p.grantEpoch,pantryRevision:p.pantryRevision,
     body:{foodName:name,location:'fridge',storedAt:time,useFirstAt:time,confirmedAt:time,exclusionTags:[],quantity:n===null?null:q(n)}}));};
 const lot=await add('Lentils',3),unknown=await add('Broth',null);
 const draft={v:1,clientKey:randomUUID(),replayWindow:f.owner.window,grantEpoch:empty.grantEpoch,recipeId:randomUUID(),baseRevision:null,reviewed:true,
   recipe:{title:'Lentil supper',portions:2,minutes:12,ingredients:[
    {id:randomUUID(),name:'Lentils',quantity:q(2),reviewedLotIds:[lot.lotId]},
    {id:randomUUID(),name:'Extra lentils',quantity:q(2),reviewedLotIds:[lot.lotId]},
    {id:randomUUID(),name:'Broth',quantity:q(1),reviewedLotIds:[unknown.lotId]},
    {id:randomUUID(),name:'Lentils',quantity:q(1)}],
   preferenceEvidence:{reviewedIngredientDetails:[],requiredAppliances:[]}}};
 const save=body=>call(f.owner,path+'/recipes','POST',body);
 assert.equal(ok(await save(draft)).recipeRevision,1);assert.deepEqual(ok(await save(draft)),{recipeId:draft.recipeId,recipeRevision:1});
 const first=(await browse()).recipes[0];
 assert.deepEqual(first.ingredients.map(i=>i.status),['covered','missing','unknown','missing']);
 assert.equal(first.reviewToken,null);
 assert.equal(first.ingredients[1].missing.amount.numerator,1);assert(first.ingredients[0].useSoon);assert(first.ingredients[0].evidenceAt);assert.equal(first.checkoutEstimate,'incomplete');
 const before=await counts();assert.equal(before.shop,0);assert.deepEqual((await browse()).recipes,[first]);assert.deepEqual(await counts(),before);
 const outsider=await fixture(false);assert.equal((await call(outsider.owner,path)).status,404);
 const usable={...draft,recipeId:randomUUID(),clientKey:randomUUID(),recipe:{...draft.recipe,title:'Reviewed dinner',ingredients:draft.recipe.ingredients.slice(0,2)}};
 ok(await save(usable));
 const checked=async()=>(await browse()).recipes.find(row=>row.recipeId===usable.recipeId);
 const initialToken=(await checked()).reviewToken;assert.match(initialToken,/^[a-f0-9]{64}$/);
 const shopId=await f.shop(),command={v:1,kind:'meal.chooseTonight',clientKey:randomUUID(),replayWindow:f.owner.window,shopId,base:{shopRevision:1,authorityEpoch:1},
    body:{v:1,grantEpoch:empty.grantEpoch,recipeId:usable.recipeId,recipeRevision:1,reviewToken:initialToken,day:null,occurrenceId:randomUUID()}};
 const send=c=>call(f.owner,f.base+'/commands','POST',c);
 await add('Unrelated food',2);assert.equal((await send(command)).status,409);
 command.body.reviewToken=(await checked()).reviewToken;
 const destination=ok(await call(f.owner,f.base+'/shops/'+shopId));
 ok(await send({...command,kind:'shop.patch',clientKey:randomUUID(),body:{quote:{...destination.quote,taxesMinor:275},lines:destination.lines}}));
 command.base.shopRevision++;
 assert.equal((await send(command)).status,409);
 command.body.reviewToken=(await checked()).reviewToken;
 const basketBefore=(await admin.query('SELECT to_jsonb(b) b FROM ritc.basket_line b WHERE household_id=$1',[f.h])).rows;
 const receipt=ok(await send(command));assert.equal(receipt.disposition,'meal_chosen');assert.equal(receipt.occurrenceId,command.body.occurrenceId);assert.equal(receipt.shopRevision,3);
 assert.deepEqual(ok(await send(command)),receipt);assert.deepEqual((await admin.query('SELECT to_jsonb(b) b FROM ritc.basket_line b WHERE household_id=$1',[f.h])).rows,basketBefore);
 const final=await counts();assert.equal(final.tonight_choice,1);assert.equal(final.shared_meal_revision,1);assert.equal(final.pantry_event,before.pantry_event+1);
 const settings={v:1,clientKey:randomUUID(),replayWindow:f.owner.window,grantEpoch:0,expectedRevision:null,settings:{exclusions:['lentils'],availableAppliances:[],dislikes:[],preferredBrands:[],strictDislikes:false,strictBrands:false,strictEffort:false}};
 ok(await call(f.owner,f.base+'/meal-preferences','POST',settings));assert.deepEqual((await browse()).recipes,[]);assert.equal((await browse()).excludedCount,2);
 assert.equal((await browse()).excludedReviewedRecipes.find(row=>row.recipeId===usable.recipeId).reviewedRecipe.title,'Reviewed dinner');
 await assert.rejects(admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.owner.id]),{code:'P0001'});
 assert.equal((await admin.query('SELECT count(*)::int n FROM ritc.tonight_recipe WHERE household_id=$1 AND recipe IS NOT NULL',[f.h])).rows[0].n,2);
});

test('household Tonight serializes competing recipe reviews and isolates independent food facts and adult grants',async()=>{
 const f=await fixture(false),path=f.base+'/pantry/tonight',h=ok(await call(f.owner,f.base+'/pantry'));
 const second={...f.owner};await enroll(second,f.h);
 const q=n=>({amount:{numerator:n,denominator:1},unit:'count',originalLiteral:String(n)});
 const add=async(name,n)=>{const p=ok(await call(f.owner,f.base+'/pantry')),time=new Date(Date.now()-5000).toISOString();
   return ok(await call(f.owner,f.base+'/pantry/commands','POST',{v:1,kind:'pantry.addLot',clientKey:randomUUID(),replayWindow:f.owner.window,
     grantEpoch:p.grantEpoch,pantryRevision:p.pantryRevision,body:{foodName:name,location:'pantry',storedAt:time,useFirstAt:null,
     confirmedAt:time,exclusionTags:[],quantity:q(n)}})).lotId;};
 const lentils=await add('Lentils',2),zero=await add('Rice',0);
 const command={v:1,clientKey:randomUUID(),replayWindow:f.owner.window,grantEpoch:h.grantEpoch,recipeId:randomUUID(),baseRevision:null,reviewed:true,
   recipe:{title:'Dinner',portions:1,minutes:null,ingredients:[{id:randomUUID(),name:'Rice',quantity:q(1),reviewedLotIds:[zero]}],
   preferenceEvidence:{reviewedIngredientDetails:['Lentils'],brands:['One brand']}}};
 const save=(a,c)=>call(a,path+'/recipes','POST',c),browse=async(a=f.owner)=>ok(await call(a,path));
 ok(await save(f.owner,command));const empty=(await browse()).recipes[0];assert.equal(empty.ingredients[0].status,'missing');assert.equal(empty.reviewToken,null);
 const edit=actor=>({...command,baseRevision:1,clientKey:randomUUID(),replayWindow:actor.window,recipe:{...command.recipe,ingredients:[{id:randomUUID(),name:'Lentils',quantity:q(1),reviewedLotIds:[lentils]}]}});
 const actors=[f.owner,second],commands=actors.map(edit);
 const replies=await Promise.all(actors.map((a,i)=>save(a,commands[i])));assert.deepEqual(replies.map(r=>r.status).sort(),[200,409]);
 const winner=replies.findIndex(r=>r.status===200);
 assert.deepEqual(ok(await save(actors[winner],commands[winner])),{recipeId:command.recipeId,recipeRevision:2});
 assert.equal((await save(f.owner,command)).status,409);
 assert.equal((await save(actors[1-winner],{...commands[winner],replayWindow:actors[1-winner].window})).status,409);
 const clear=(await browse()).recipes[0];assert.equal(clear.checkoutEstimate,'noPurchaseNeeded');
 const reader=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 reader.id=ok(await call(reader,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'Second adult'})).memberId;
 await enroll(reader,f.h);
 assert.equal((await call(reader,path)).status,404);assert(!ok(await call(reader,f.base+'/bootstrap')).capabilities.includes('household_tonight'));
 ok(await call(f.owner,f.base+'/pantry/grants','POST',{v:1,memberId:reader.id,expectedGrantEpoch:0,enabled:true}));
 const read=await browse(reader);assert.equal(read.recipes[0].reviewedRecipe,undefined);assert.equal(read.excludedReviewedRecipes,undefined);
 assert.equal((await save(reader,{...command,replayWindow:reader.window,grantEpoch:read.grantEpoch})).status,404);
 const rules={exclusions:['Milk'],dislikes:[],preferredBrands:[],strictDislikes:false,strictBrands:false,strictEffort:false};
 const prefs=(settings,expectedRevision)=>call(f.owner,f.base+'/meal-preferences','POST',{v:1,replayWindow:f.owner.window,
  clientKey:randomUUID(),grantEpoch:0,expectedRevision,timeLimitReviewed:true,settings});
 let revision=ok(await prefs(rules,null)).revision;
 const checkUnknown=async()=>{const item=(await browse()).recipes[0];assert.equal(item.status,'unresolved');assert.equal(item.reviewToken,null);assert.equal(item.checkoutEstimate,'incomplete');return item;};
 assert.equal((await checkUnknown()).ingredients[0].status,'unknown');
 revision=ok(await prefs({...rules,exclusions:[],preferredBrands:['One brand'],strictBrands:true},revision)).revision;
 assert.equal((await checkUnknown()).ingredients[0].status,'unknown');
 revision=ok(await prefs({...rules,exclusions:[],timeLimit:{maximumMinutes:20,strict:true}},revision)).revision;
 assert.equal((await checkUnknown()).ingredients[0].status,'covered');
 revision=ok(await prefs({...rules,exclusions:['Lentils']},revision)).revision;
 const denied=await browse(reader);assert.deepEqual(denied.recipes,[]);assert.equal(denied.excludedCount,1);assert.equal(denied.excludedReviewedRecipes,undefined);
 assert.equal((await browse()).excludedReviewedRecipes[0].recipeRevision,2);
 // Recipe facts never clear the independent label review. Even the same physical
 // lot needs an intentional review before a different recipe may rely on it.
 ok(await prefs({...rules,preferredBrands:['One brand'],strictBrands:true},revision));
 const current=ok(await call(f.owner,f.base+'/pantry'));
 const oldObservation=current.lots.find(lot=>lot.lotId===lentils).observation.observationId;
 const product={lotId:lentils,observationId:oldObservation,reviewedIngredientDetails:['Lentils'],brands:['One brand']};
 const source=(await browse()).recipes[0].reviewedRecipe;
 const update=(baseRevision,products)=>({...command,baseRevision,clientKey:randomUUID(),
   recipe:{...source,productReviews:products}});
 assert.equal((await save(f.owner,update(2,[{lotId:lentils,observationId:oldObservation}]))).status,422);
 assert.equal((await save(f.owner,update(2,[product,product]))).status,422);
 assert.equal((await save(f.owner,update(2,[{...product,lotId:zero}]))).status,422);
 assert.equal((await save(f.owner,update(2,[{...product,observationId:randomUUID()}]))).status,409);
 const good=update(2,[product]);assert.equal(ok(await save(f.owner,good)).recipeRevision,3);
 const qualifying=(await browse()).recipes[0];assert.equal(qualifying.checkoutEstimate,'noPurchaseNeeded');assert(qualifying.reviewToken);
 const scoped=await browse(reader);assert.equal(scoped.recipes[0].reviewedRecipe,undefined);
 assert(!JSON.stringify(scoped).includes('One brand'));
 const otherRecipe={...update(null,[]),recipeId:randomUUID()};ok(await save(f.owner,otherRecipe));
 const other=(await browse()).recipes.find(r=>r.recipeId===otherRecipe.recipeId);assert.equal(other.reviewToken,null);
 const shopId=await f.shop(),choice={v:1,shopId,base:{shopRevision:1,authorityEpoch:1},clientKey:randomUUID(),replayWindow:f.owner.window,
   kind:'meal.chooseTonight',body:{v:1,grantEpoch:h.grantEpoch,recipeId:command.recipeId,recipeRevision:3,
   reviewToken:qualifying.reviewToken,day:null,occurrenceId:randomUUID()}};
 const correction=ok(await call(f.owner,f.base+'/pantry/commands','POST',{v:1,kind:'pantry.correctCount',clientKey:randomUUID(),
   replayWindow:f.owner.window,grantEpoch:current.grantEpoch,pantryRevision:current.pantryRevision,
   body:{lotId:lentils,predecessorId:oldObservation,confirmedAt:new Date().toISOString(),quantity:q(2)}}));
 const stale=(await browse()).recipes.find(r=>r.recipeId===command.recipeId);
 assert.equal(stale.reviewToken,null);assert.equal(stale.ingredients[0].status,'unknown');
 assert.equal(stale.reviewedRecipe.productReviews[0].observationId,oldObservation);
 assert.equal((await call(f.owner,f.base+'/commands','POST',choice)).status,409);
 assert.equal((await save(f.owner,update(3,[product]))).status,409);
 const fresh={...product,observationId:correction.operationId};
 ok(await save(f.owner,update(3,[{...fresh,reviewedIngredientDetails:['Milk']}])));
 const filtered=await browse();assert(!filtered.recipes.some(r=>r.recipeId===command.recipeId));assert.equal(filtered.excludedReviewedRecipes[0].recipeRevision,4);
 ok(await save(f.owner,update(4,[fresh])));
 const accepted=(await browse()).recipes.find(r=>r.recipeId===command.recipeId);
 const receipt=ok(await call(f.owner,f.base+'/commands','POST',{...choice,body:{...choice.body,recipeRevision:5,reviewToken:accepted.reviewToken}}));
 assert.equal(receipt.occurrenceId,choice.body.occurrenceId);

});

test('household Tonight subtracts protected existing meal allocations before matching a stored delivery',async()=>{
 const f=await reservationFixture(),p=pantryHarness(f),path=f.base+'/pantry/tonight';
 ok(await f.write('delivery.reserve',{...f.reservation,supplyRevision:4}));
 const {lotId}=await p.edit('pantry.storeDelivery',{sourceId:f.sourceId,location:'freezer',storedAt:p.time,useFirstAt:null});
 const current=ok(await call(f.owner,path)),recipeId=randomUUID();
 ok(await call(f.owner,path+'/recipes','POST',{v:1,recipeId,grantEpoch:current.grantEpoch,baseRevision:null,replayWindow:f.owner.window,
   clientKey:randomUUID(),reviewed:true,recipe:{title:'Second supper',portions:1,minutes:15,ingredients:[{id:randomUUID(),name:'Wrap',quantity:f.quantity(1),reviewedLotIds:[lotId]}]}}));
 const row=ok(await call(f.owner,path)).recipes[0];assert.equal(row.ingredients[0].status,'missing');
 assert.equal(row.ingredients[0].missing.amount.numerator,1);assert.equal(row.status,'unresolved');assert.equal(row.reviewToken,null);
});

test('household Tonight ranks usable expiring food ahead of feedback and respects source revision and exclusions',async()=>{
 const f=await fixture(false),path=f.base+'/pantry/tonight',read=async(actor=f.owner)=>ok(await call(actor,path));
 const quantity={amount:{numerator:1,denominator:1},unit:'count',originalLiteral:'1'};
 const storedAt=new Date(Date.now()-3600000).toISOString();
 async function add(name,useFirstAt){
   const page=ok(await call(f.owner,f.base+'/pantry'));
   return ok(await call(f.owner,f.base+'/pantry/commands','POST',{v:1,kind:'pantry.addLot',clientKey:randomUUID(),
    replayWindow:f.owner.window,grantEpoch:page.grantEpoch,pantryRevision:page.pantryRevision,
    body:{foodName:name,location:'fridge',storedAt,useFirstAt,confirmedAt:storedAt,exclusionTags:[],quantity}})).lotId;
 }
 const beans=await add('Beans',null),peas=await add('Peas',storedAt),rank=(await read()).grantEpoch;
 const ids=Array.from({length:3},()=>randomUUID()).sort();
 const put=(id,title,name,lot)=>call(f.owner,path+'/recipes','POST',{v:1,recipeId:id,grantEpoch:rank,reviewed:true,baseRevision:null,
  replayWindow:f.owner.window,clientKey:randomUUID(),recipe:{title,portions:1,minutes:20,
    ingredients:[{id:randomUUID(),name,quantity,reviewedLotIds:[lot]}]}});
 ok(await put(ids[0],'Earlier','Beans',beans));ok(await put(ids[1],'Later favorite','Beans',beans));ok(await put(ids[2],'Use peas first','Peas',peas));
 const order=async(actor=f.owner)=>(await read(actor)).recipes.map(r=>r.recipeId);
 assert.deepEqual(await order(),[ids[2],ids[0],ids[1]]);
 async function cookedRecipe(recipeId) {
   const shopId=await f.shop(),occurrenceId=randomUUID();
   const chosen=(await read()).recipes.find(r=>r.recipeId===recipeId);
   let shopRevision=1;
   const command=async(kind,body)=>ok(await call(f.owner,f.base+'/commands','POST',{v:1,shopId,kind,clientKey:randomUUID(),
     replayWindow:f.owner.window,base:{shopRevision,authorityEpoch:1},body}));
   shopRevision=(await command('meal.chooseTonight',{v:1,grantEpoch:rank,recipeId,
     recipeRevision:1,reviewToken:chosen.reviewToken,occurrenceId,day:null})).shopRevision;
   shopRevision=(await command('shop.freeze',{})).shopRevision;
   shopRevision=(await command('shop.reportPlaced',{occurredAt:new Date().toISOString()})).shopRevision;
   const basePath=f.base+'/shops/'+shopId,cookPage=ok(await call(f.owner,basePath+'/cook-completion?occurrenceId='+occurrenceId));
   const {shopRevision:sr,authorityEpoch:ae,...base}=cookPage.base;shopRevision=sr;
   const cook=await command('cook.complete',{...base,servings:1,uses:cookPage.needs.map(n=>({rowId:randomUUID(),needId:n.id,kind:'notUsed'})),outputs:[]});
   const feedback=basePath+'/cook-feedback/'+occurrenceId;
   return {chosen,async react(reactions) {
     const review=ok(await call(f.owner,feedback));
     ok(await call(f.owner,feedback,'PUT',{v:1,cookId:cook.cookId,grantEpoch:review.grantEpoch,authorityEpoch:review.authorityEpoch,
       expectedRevision:review.revision,replayWindow:f.owner.window,clientKey:randomUUID(),reactions}));
   },async age(days) {
     // Only the service writes feedback timestamps. Move this fixture's clocked row to exercise historical reads.
     const result=await admin.query(`UPDATE ritc.household_meal_feedback SET updated_at=clock_timestamp()-$4*interval '24 hours'
       WHERE household_id=$1 AND member_id=$2 AND cook_id=$3`,[f.h,f.owner.id,cook.cookId,days]);
     assert.equal(result.rowCount,1);
   }};
 }
 const {chosen,react,age}=await cookedRecipe(ids[1]);
 await react(['childrenLikedIt']);
 assert.deepEqual(await order(),[ids[2],ids[1],ids[0]],'A child-liked reaction only breaks the equivalent bean recipe tie');
 const reader=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 reader.id=ok(await call(reader,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'Second adult'})).memberId;
 await enroll(reader,f.h);
 ok(await call(f.owner,f.base+'/pantry/grants','POST',{v:1,memberId:reader.id,expectedGrantEpoch:0,enabled:true}));
 assert.deepEqual(await order(reader),[ids[2],ids[0],ids[1]],'Another authorized reader keeps their own ranking');
 await react(['makeAgain','childrenLikedIt','tooMuchEffort']);
 assert.deepEqual(await order(),[ids[2],ids[0],ids[1]],'The two positive reactions represent one impression and effort offsets it');
 await react(['childrenLikedIt']);
 assert.deepEqual(await order(),[ids[2],ids[1],ids[0]]);
 await react([]);
 assert.deepEqual(await order(),[ids[2],ids[0],ids[1]],'Withdrawing reactions restores the neutral ordering');
 await react(['makeAgain']);
 assert.deepEqual(await order(),[ids[2],ids[1],ids[0]]);
 const earlier=await cookedRecipe(ids[0]);
 await earlier.react(['makeAgain']);
 await earlier.age(89);await age(1);
 assert.deepEqual(await order(),[ids[2],ids[1],ids[0]],'A recent positive reaction outweighs an 89-day-old positive');
 const latest=await cookedRecipe(ids[1]);
 await latest.react(['tooManyLeftovers']);
 assert.deepEqual(await order(),[ids[2],ids[0],ids[1]],'Latest portion-only feedback replaces the earlier ranking impression');
 await latest.react([]);
 assert.deepEqual(await order(),[ids[2],ids[1],ids[0]],'Removing that occurrence leaves the earlier explicit impression applicable');
 await earlier.react([]);
 await age(89);
 assert.deepEqual(await order(),[ids[2],ids[1],ids[0]],'Feedback just inside the window contributes');
 await age(90);
 assert.deepEqual(await order(),[ids[2],ids[0],ids[1]],'Feedback expires at 90 days');
 await age(-1);
 assert.deepEqual(await order(),[ids[2],ids[0],ids[1]],'Future feedback is ignored');
 await age(1);
 const updated=ok(await call(f.owner,path+'/recipes','POST',{v:1,recipeId:ids[1],baseRevision:1,grantEpoch:rank,reviewed:true,
   replayWindow:f.owner.window,clientKey:randomUUID(),recipe:{...chosen.reviewedRecipe,title:'Updated source'}}));
 assert.equal(updated.recipeRevision,2);assert.deepEqual(await order(),[ids[2],ids[0],ids[1]]);
 ok(await call(f.owner,f.base+'/meal-preferences','POST',{v:1,clientKey:randomUUID(),replayWindow:f.owner.window,grantEpoch:0,
   expectedRevision:null,settings:{exclusions:['Beans'],dislikes:[],preferredBrands:[],strictDislikes:false,strictBrands:false,strictEffort:false}}));
 assert.deepEqual(await order(),[ids[2]]);
});

test('cooked batches protect the actual yield and reserve measured portions for another group atomically',async()=>{
 const f=await reviewedCookingFixture({rival:true,rivalDay:'2026-11-27'});
 const {base}=await f.body();
 const withPortions=async()=>ok(await call(f.owner,f.path+'&portions=1'));
 const draft=await withPortions();
 const target=draft.portionTargets.find(t=>t.occurrenceId===f.rivalOccurrence);
 assert.equal(target.group,'Dinner group');
 assert.equal(target.day,'2026-11-27');
 assert.equal(target.limit,4);
 const uses=draft.needs.map(n=>({rowId:randomUUID(),needId:n.id,kind:'notUsed'}));
 const freezer={name:'Cooked beans',lotId:randomUUID(),portions:2,location:'freezer',useFirstAt:new Date().toISOString()};
 const fridge={...freezer,lotId:randomUUID(),location:'fridge',portions:4,allocations:[{needId:target.needId,portions:3}]};
 const save=(servings,outputs)=>f.command('cook.complete',{...base,servings,uses,outputs});
 const before=(await f.stock()).lots;
 assert.equal((await f.send(save(5,[freezer,fridge]))).status,422);
 assert.equal((await f.send(save(6,[{...freezer,allocations:[{needId:target.needId,portions:2}]},fridge]))).status,409);
 assert.deepEqual((await f.stock()).lots,before);
 const command=save(6,[fridge,freezer]);
 const receipt=ok(await f.send(command));
 assert.deepEqual(ok(await f.send(command)),receipt);
 assert.equal((await f.stock()).lots.find(l=>l.lotId===fridge.lotId).observation.quantity.amount.numerator,4);
 const after=ok(await call(f.owner,f.p.path+'?refrigerated=1')).lots.find(l=>l.lotId===fridge.lotId);
 assert.equal(after.useFirstAt,fridge.useFirstAt);
 assert.equal(after.reservations.length,1);
 assert.equal(after.reservations[0].groupId,target.groupId);
 assert.equal(after.reservations[0].quantity.amount.numerator,3);
 const other=await f.p.create('Independent food');
 const undo=f.command('cook.undo',{...(await f.body()).base,cookId:receipt.cookId});
 ok(await f.send(undo));
 const undone=(await f.stock()).lots;
 assert(!undone.some(l=>l.lotId===fridge.lotId || l.lotId===freezer.lotId));
 assert(undone.some(l=>l.lotId===other.lotId));
 assert.deepEqual((await f.review()).completion,null);
 assert.equal((await withPortions()).portionTargets.find(t=>t.needId===target.needId).limit,4);
});

test('two use-soon dinners share one balance, check seats and save both dates in one replayable revision',async()=>{
 const f=await fixture(),path=f.base+'/pantry/tonight',pairPath=path+'/two-nights';
 assert.equal((await call(f.owner,pairPath)).status,403);
 await f.paid();
 const pantry=ok(await call(f.owner,f.base+'/pantry')),when=new Date(Date.now()-1000).toISOString();
 const quantity=n=>({amount:{numerator:n,denominator:1},unit:'gram',originalLiteral:String(n)});
 const lot=ok(await call(f.owner,f.base+'/pantry/commands','POST',{v:1,kind:'pantry.addLot',clientKey:randomUUID(),
  replayWindow:f.owner.window,grantEpoch:pantry.grantEpoch,pantryRevision:pantry.pantryRevision,
  body:{foodName:'Spinach',location:'fridge',storedAt:when,useFirstAt:when,confirmedAt:when,exclusionTags:[],quantity:quantity(300)}})).lotId;
 const recipeIds=[];
 async function add(title,n){
  const recipeId=randomUUID();recipeIds.push(recipeId);
  ok(await call(f.owner,path+'/recipes','POST',{v:1,recipeId,grantEpoch:pantry.grantEpoch,reviewed:true,baseRevision:null,
   replayWindow:f.owner.window,clientKey:randomUUID(),recipe:{title,portions:2,minutes:10,ingredients:[
    {id:randomUUID(),name:'Spinach',quantity:quantity(n),reviewedLotIds:[lot]}]}}));
 }
 await add('Green rice',200);await add('Spinach pasta',200);
 assert.deepEqual(ok(await call(f.owner,pairPath)).recipeIds,[]);
 await add('Bean soup with spinach',80);
 const plan=ok(await call(f.owner,pairPath+'?lotId='+lot));
 assert.equal(plan.recipeIds.length,2);assert(plan.recipeIds.includes(recipeIds[2]));
 assert.deepEqual(plan.remainders,[{lotId:lot,name:'Spinach',unit:'gram',amount:'20'}]);
 const meal=await call(f.owner,path),page=ok(meal);
 function row(index,day){const recipe=page.recipes.find(r=>r.recipeId===plan.recipeIds[index]);
  return {recipeId:recipe.recipeId,recipeRevision:recipe.recipeRevision,reviewToken:recipe.reviewToken,occurrenceId:randomUUID(),day};}
 const body={v:1,grantEpoch:page.grantEpoch,...row(0,'2026-11-27'),second:row(1,'2026-11-28'),selectedLotIds:[lot]};
 const cmd={v:1,clientKey:randomUUID(),shopId:f.shopId,replayWindow:f.owner.window,kind:'meal.chooseTonight',base:{shopRevision:1,authorityEpoch:1},body};
 const send=c=>call(f.owner,f.base+'/commands','POST',c);
 const bad=structuredClone(cmd);bad.body.second.reviewToken='0'.repeat(64);
 assert.equal((await send(bad)).status,409);
 const count=async()=>(await admin.query('SELECT count(*)::int n FROM ritc.tonight_choice WHERE household_id=$1',[f.h])).rows[0].n;
 assert.equal(await count(),0);
 const competing={...cmd,clientKey:randomUUID()};
 const concurrent=await Promise.all([send(cmd),send(competing)]);
 assert.deepEqual(concurrent.map(r=>r.status).sort(),[200,409]);
 const receipt=concurrent.find(r=>r.status===200).data;
 assert.equal(receipt.secondOccurrenceId,body.second.occurrenceId);
 assert.equal(receipt.shopRevision,2);assert.equal(await count(),2);
 const saved=await admin.query('SELECT meal->>\'day\' AS meal_day FROM ritc.shared_meal_revision WHERE household_id=$1 AND shop_id=$2 ORDER BY meal_day',[f.h,f.shopId]);
 assert.deepEqual(saved.rows.map(r=>r.meal_day),[body.day,body.second.day]);
 assert.deepEqual(ok(await send(concurrent[0].status===200?cmd:competing)),receipt);
 assert.equal(ok(await call(f.owner,f.base+'/pantry')).lots.find(x=>x.lotId===lot).observation.quantity.amount.numerator,300);
});

test('a dinner invitation resolves its original meal only for the current named planner after joining',async()=>{
 const f=await mealFixture(), target={shopId:f.shopId,occurrenceId:f.proposal.occurrenceId};
 const otherOccurrence=randomUUID(),nextDinner={...structuredClone(f.meal),day:'2026-11-13'};
 ok(await call(f.owner,f.base+'/commands','POST',f.patch(2,{occurrenceId:otherOccurrence,baseMealRevision:null,meal:nextDinner})));
 const invitation=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor',dinner:target}));
 const reader=await actor();
 const review=ok(await call(reader,'/v1/invites/preview','POST',{token:invitation.token,adultAttestation:true}));
 assert.deepEqual(review,{householdLabel:'History fixture',role:'adult_contributor'});
 const path=f.base+'/invites/'+invitation.inviteId+'/dinner';
 assert.equal((await call(f.planner,path)).status,404);
 const join=ok(await call(reader,'/v1/invites/redeem','POST',{token:invitation.token,intent:'join',adultAttestation:true,reviewedOffer:review}));
 assert.equal(join.dinnerInviteId,invitation.inviteId);
 assert.equal(join.occurrence,undefined);
 reader.id=join.memberId;
 await enroll(reader,f.h);
 assert.equal((await call(reader,path)).status,404);
 assert.equal((await call(f.planner,'/v1/invites/redeem','POST',{token:invitation.token,intent:'join',adultAttestation:true})).status,404);
 const seats=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:seats.revision,userIDs:[f.owner.id,reader.id]}));
 assert.equal((await call(reader,path)).status,404);
 ok(await call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:1,plannerId:reader.id}));
 const dinner=ok(await call(reader,path));
 assert.equal(dinner.occurrence.occurrenceId,target.occurrenceId);
 assert.equal(dinner.occurrence.meal.title,f.meal.title);
 assert.deepEqual(Object.keys(dinner).sort(),['expiresAt','inviteId','occurrence','shopId']);
 assert.equal((await call(reader,path,'GET',undefined,{'X-Shop-Id':randomUUID()})).status,403);
 assert.equal((await call(f.owner,path)).status,404);
 const otherShop=await f.shop();
 assert.notEqual((await call(reader,path,'GET',undefined,{'X-Shop-ID':otherShop})).status,200);
 const routed=ok(await call(reader,path));
 assert.equal(routed.shopId,target.shopId);
 assert.deepEqual(ok(await call(reader,path,'GET',undefined,{'X-Shop-ID':routed.shopId})),routed);
 const before=ok(await call(f.owner,f.path));
 const proposed={...f.proposal,shopRevision:3,grantRevision:2,invitationId:invitation.inviteId};
 assert.equal((await call(reader,f.changePath,'POST',{...proposed,occurrenceId:otherOccurrence,baseMealRevision:3,
   meal:{...structuredClone(f.changed),day:nextDinner.day}})).status,404);
 const receipt=ok(await call(reader,f.changePath,'POST',proposed));
 assert.deepEqual(ok(await call(reader,f.changePath,'POST',proposed)),receipt);
 assert.deepEqual(ok(await call(f.owner,f.path)),before);
 const decisionReview=ok(await call(f.owner,f.changePath)).proposals.find(p=>p.proposalId===proposed.proposalId);
 assert.equal(decisionReview.request.occurrenceId,target.occurrenceId);
 ok(await call(f.owner,f.base+'/commands','POST',f.patch(3,{occurrenceId:target.occurrenceId,baseMealRevision:2,
   meal:decisionReview.request.meal,changeProposalId:decisionReview.proposalId})));
 const decisions=ok(await call(reader,f.changePath)), settled=decisions.proposals.find(p=>p.proposalId===proposed.proposalId);
 assert.equal(settled.state,'applied');
 assert.equal(settled.original.day,dinner.occurrence.meal.day);
 assert.equal(settled.request.meal.portions,f.changed.portions);
 assert(decisions.shopperLabel);
 assert.deepEqual(decisions.meals.find(m=>m.occurrenceId===otherOccurrence).meal,nextDinner);
 const paid=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:paid.revision,userIDs:[f.owner.id]}));
 const lost=await call(reader,path);
 assert.notEqual(lost.status,200);
 assert.equal(lost.data.occurrence,undefined);
 const active=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:active.revision,userIDs:[f.owner.id,reader.id]}));
 await admin.query("UPDATE ritc.invite SET expires_at=clock_timestamp()-interval '1 second' WHERE household_id=$1 AND invite_id=$2",[f.h,invitation.inviteId]);
 assert.equal((await call(reader,path)).status,404);
 assert.equal((await call(reader,f.changePath,'POST',{...proposed,proposalId:randomUUID()})).status,404);
});

test('two planners stage a repeat week, resume separate shopping reviews and compensate unfinished work',async()=>{
 const f=await mealFixture(), commandPath=f.base+'/commands', route=f.path+'/meal-plan/repeat-week';
 const secondMeal={...structuredClone(f.meal),title:'Other dinner',day:'2026-11-06'};
 ok(await call(f.owner,commandPath,'POST',f.patch(2,{occurrenceId:randomUUID(),baseMealRevision:null,meal:secondMeal})));
 const plan=ok(await call(f.planner,f.path+'/meal-plan'));
 const original=plan.meals.find(row=>row.meal.title===f.meal.title);
 const second=plan.meals.find(row=>row.meal.title===secondMeal.title);
 const start={planId:randomUUID(),weekStart:'2026-11-09',shopRevision:plan.shopRevision,authorityEpoch:plan.authorityEpoch,grantRevision:plan.grantRevision,
  selections:[{sourceId:original.occurrenceId,sourceRevision:original.revision,day:'2026-11-14'},
              {sourceId:second.occurrenceId,sourceRevision:second.revision,day:'2026-11-13'}]};
 const [primary,retry]=await Promise.all([call(f.planner,route,'POST',start),call(f.planner,route,'POST',start)]);
 const saved=ok(primary).series;
 assert.deepEqual(ok(retry).series,saved);
 assert.deepEqual(ok(await call(f.planner,route,'POST',start)).series,saved);
 const read=async a=>ok(await call(a,route+'?week=2026-11-09')).series;
 assert.deepEqual(await read(f.owner),saved);
 assert.equal((await call(f.owner,route,'POST',{...start,planId:randomUUID()})).status,409);
 const edit=(row,source)=>{
   const meal=structuredClone(source.meal);meal.day=row.day;
   delete meal.planning.deadline;delete meal.planning.completedSteps;
   return {occurrenceId:row.targetId,baseMealRevision:null,meal,repeatPlanId:saved.planId};
 };
 const firstEdit=edit(saved.steps[0],original);
 const altered=structuredClone(firstEdit);altered.meal.portions+=1;
 assert.equal((await call(f.owner,commandPath,'POST',f.patch(plan.shopRevision,altered))).status,409);
 assert.deepEqual((await read(f.owner)).receipts,{});
 const apply=f.patch(plan.shopRevision,firstEdit);
 const receipt=ok(await call(f.owner,commandPath,'POST',apply));
 assert.deepEqual(ok(await call(f.owner,commandPath,'POST',apply)),receipt);
 assert.deepEqual((await read(f.planner)).receipts,{[saved.steps[0].targetId]:receipt.operationId});
 const secondEdit=edit(saved.steps[1],second),remaining=f.patch(receipt.shopRevision,secondEdit);
 const seats=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:seats.revision,userIDs:[f.owner.id]}));
 assert.equal((await call(f.owner,commandPath,'POST',remaining)).status,403);
 // The already-saved dinner still exists, but retrying its command must recheck both seats.
 assert.equal((await call(f.owner,commandPath,'POST',apply)).status,403);
 const plannerOnly=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:plannerOnly.revision,userIDs:[f.planner.id]}));
 assert.equal((await call(f.owner,commandPath,'POST',remaining)).status,403);
 assert.equal((await call(f.owner,commandPath,'POST',apply)).status,403);
 const refreshed=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:refreshed.revision,userIDs:[f.owner.id,f.planner.id]}));
 const stopped=ok(await call(f.planner,route+'/stop','POST',{planId:saved.planId,weekStart:start.weekStart,grantRevision:plan.grantRevision,authorityEpoch:plan.authorityEpoch})).series;
 assert.equal(stopped.stopped,true);assert.deepEqual(stopped.receipts,(await read(f.owner)).receipts);
 assert.deepEqual(ok(await call(f.owner,commandPath,'POST',apply)),receipt);
 assert.equal((await call(f.owner,commandPath,'POST',f.patch(receipt.shopRevision,secondEdit))).status,409);
 const final=ok(await call(f.owner,f.path));
 assert.deepEqual(final.meals.find(m=>m.occurrenceId===firstEdit.occurrenceId).meal,firstEdit.meal);
 assert.equal(final.meals.some(m=>m.occurrenceId===secondEdit.occurrenceId),false);
 assert.deepEqual(final.meals.find(m=>m.occurrenceId===original.occurrenceId),original);
 assert.deepEqual(final.lines,f.initial.lines);
 const follow={...start,shopRevision:receipt.shopRevision,planId:randomUUID(),selections:[start.selections[1]]};
 const fresh=ok(await call(f.planner,route,'POST',follow)).series;
 ok(await call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:1,plannerId:null}));
 assert.equal((await call(f.owner,commandPath,'POST',f.patch(receipt.shopRevision,{...secondEdit,repeatPlanId:fresh.planId}))).status,409);
 assert.equal((await call(f.owner,commandPath,'POST',apply)).status,409);
 ok(await call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:2,plannerId:f.planner.id}));
 const renewed={...follow,planId:randomUUID(),grantRevision:3};
 const finalReview=ok(await call(f.planner,route,'POST',renewed)).series;
 const finish=f.patch(receipt.shopRevision,{...secondEdit,repeatPlanId:finalReview.planId});
 const done=ok(await call(f.owner,commandPath,'POST',finish));
 assert.equal((await read(f.planner)).receipts[secondEdit.occurrenceId],done.operationId);
 const completed=ok(await call(f.owner,f.path)).meals;
 assert.equal(completed.filter(m=>m.occurrenceId===secondEdit.occurrenceId).length,1);
 assert.equal(completed.filter(m=>m.occurrenceId===firstEdit.occurrenceId).length,1);
 await admin.query('SELECT ritc.privacy_erase_extension($1,$2)',[f.h,f.planner.id]);
 const left=await admin.query('SELECT count(*)::int n FROM ritc.shared_repeat_week WHERE household_id=$1',[f.h]);
 assert.equal(left.rows[0].n,0);
 assert.equal((await call(f.owner,commandPath,'POST',finish)).status,409);
});

test('shared week costs pin the accepted basket and recheck finance access without sharing private lines',async()=>{
 const f=await mealFixture(), route=f.path+'/meal-plan/repeat-week', prices=f.path+'/store-quotes';
 const menu=ok(await call(f.owner,f.path+'/meal-plan?week=2026-11-09'));
 const original=menu.meals.find(row=>row.meal.title===f.meal.title), planId=randomUUID();
 const start={planId,weekStart:'2026-11-09',shopRevision:menu.shopRevision,authorityEpoch:menu.authorityEpoch,grantRevision:menu.grantRevision,
  selections:[{sourceId:original.occurrenceId,sourceRevision:original.revision,day:'2026-11-14'}]};
 const saved=ok(await call(f.planner,route,'POST',start)).series;
 const read=a=>call(a,route+'/costs?planId='+planId);
 const initial=ok(await read(f.owner));
 assert.equal(initial.original.knownItemSubtotalMinor,f.initial.lines[0].unitPriceMinor*f.initial.lines[0].packs);
 assert.equal(initial.original.pricedLines,1);assert.equal(initial.reportedNetMinor,null);
 assert.equal((await read(f.planner)).status,404);
 const grant=(enabled,targetRevision,shopRevision)=>call(f.owner,prices+'/grants','POST',{operationId:randomUUID(),shopRevision,authorityEpoch:1,grantRevision:0,
   adultId:f.planner.id,enabled,targetRevision});
 ok(await grant(true,0,menu.shopRevision));
 const limited=ok(await read(f.planner));assert.equal(limited.original,null);
 assert.ok(!JSON.stringify(limited).includes('Private basket source'));
 const step=saved.steps[0], meal=structuredClone(original.meal);meal.day=step.day;delete meal.planning.deadline;delete meal.planning.completedSteps;
 const extra={lines:f.initial.lines.map(row=>({...row,packs:2,unitPriceMinor:123})),quote:f.initial.quote};
 const edit={occurrenceId:step.targetId,baseMealRevision:null,meal,repeatPlanId:planId};
 const receipt=ok(await call(f.owner,f.base+'/commands','POST',f.patch(menu.shopRevision,edit,extra)));
 const updated=ok(await read(f.owner));assert.deepEqual(updated.original,initial.original);
 assert.deepEqual(updated.revisions.map(row=>[row.revision,row.pricedLines,row.knownItemSubtotalMinor]),[[receipt.shopRevision,1,246]]);
 assert.deepEqual(ok(await read(f.planner)).revisions,[]);
 ok(await grant(false,1,receipt.shopRevision));assert.equal((await read(f.planner)).status,404);
 const financial=f.path+'/financial-evidence';
 const version=async()=>ok(await call(f.owner,financial)).sourceVersion;
 const charge={id:randomUUID(),evidenceKey:randomUUID(),kind:'postedCharge',amountMinor:700,currency:'USD',occurredAt:new Date().toISOString(),
   creditId:null,chargeEvidenceKey:null,holdEvidenceKey:null,sourceText:'Private evidence wording'};
 const append=async entry=>ok(await call(f.owner,financial,'POST',{clientKey:randomUUID(),sourceVersion:await version(),entry}));
 await append(charge);
 await append({...charge,id:randomUUID(),evidenceKey:randomUUID(),kind:'postedCredit',creditId:randomUUID(),chargeEvidenceKey:charge.evidenceKey,amountMinor:125});
 const actual=ok(await read(f.owner));assert.equal(actual.reportedNetMinor,575);assert.deepEqual(actual.original,initial.original);
 assert.ok(!JSON.stringify(actual).includes('Private evidence wording'));
 await admin.query('UPDATE ritc.shared_repeat_week SET basket_revision=null,store_revision=null WHERE household_id=$1 AND shop_id=$2 AND plan_id=$3',[f.h,f.shopId,planId]);
 assert.deepEqual(ok(await read(f.owner)),{original:null,revisions:[],reportedNetMinor:null,currency:'USD'});
 ok(await call(f.owner,f.path+'/history-retire','POST',{clientKey:randomUUID(),sourceVersion:await version(),confirm:true}));
 assert.equal((await read(f.owner)).status,404);
});

test('shared week costs resolve an adopted proposal only while its original budget permission survives',async()=>{
 const f=await mealFixture(), prices=f.path+'/store-quotes', route=f.path+'/meal-plan/repeat-week';
 const input=(shopRevision,grantRevision,fields)=>({operationId:randomUUID(),authorityEpoch:1,shopRevision,grantRevision,...fields});
 const grant=(enabled,targetRevision,rev)=>call(f.owner,prices+'/grants','POST',input(rev,0,{adultId:f.planner.id,enabled,targetRevision}));
 ok(await grant(true,0,2));
 const first={label:'Observed market',store:'Market',branch:'North',mode:'pickup',slot:new Date(Date.now()+3600000).toISOString(),observedAt:new Date(Date.now()-60000).toISOString(),
  source:'Private quote note',currency:'USD',terms:'',itemsMinor:4100,checkoutMinor:4225,allChargesIncluded:true,available:true,quantitiesMatched:true,singleStore:true,
  tripAlreadyPlanned:true,tripMinor:0,extraMinutes:0,orderMinimum:{kind:'noneRequired'},eligibilityConfirmed:true};
 const pair=input(2,1,{options:{first,second:{...first,label:'Alternate',store:'Store B',branch:'West'}}});
 ok(await call(f.planner,prices+'/pairs','POST',pair));
 const proposal=input(2,1,{pairId:pair.operationId,choice:'first'});
 ok(await call(f.planner,prices+'/proposals','POST',proposal));
 const adopt=ok(await call(f.owner,prices+'/adoptions','POST',input(2,0,{pairId:pair.operationId,choice:'first',proposalId:proposal.operationId})));
 const menu=ok(await call(f.owner,f.path+'/meal-plan')), source=menu.meals[0], planId=randomUUID();
 ok(await call(f.planner,route,'POST',{planId,weekStart:'2026-11-09',shopRevision:adopt.shopRevision,authorityEpoch:1,grantRevision:menu.grantRevision,
  selections:[{sourceId:source.occurrenceId,sourceRevision:source.revision,day:'2026-11-14'}]}));
 const read=who=>call(who,route+'/costs?planId='+planId);
 for(const person of [f.owner,f.planner]){
  const review=ok(await read(person));
  assert.equal(review.original.adoptedQuote.checkoutMinor,4225);
  assert.equal(review.original.adoptedQuote.itemsMinor,4100);
  assert.equal(review.original.adoptedQuote.id,pair.operationId);
  assert.equal(review.original.pricedLines,0);assert.equal(review.original.knownItemSubtotalMinor,null);
  assert.ok(!JSON.stringify(review).includes('Private quote note'));
 }
 ok(await grant(false,1,adopt.shopRevision));
 assert.equal(ok(await read(f.owner)).original.adoptedQuote,null);
 assert.equal((await read(f.planner)).status,404);
 ok(await grant(true,2,adopt.shopRevision));
 assert.equal(ok(await read(f.planner)).original,null);
 assert.equal(ok(await read(f.owner)).original.adoptedQuote,null);
});

test('saved-week confirmation preserves manual packs and holds, resumes exact per-night receipts and fences a changed grant',async()=>{
 const f=await mealFixture(),route=f.path+'/meal-plan/saved-week',commands=f.base+'/commands';
 const nights=[randomUUID(),randomUUID()];
 const manual={lineId:randomUUID(),originalItem:'Private coffee packs',packs:1,feeEligible:true,unitPriceMinor:607};
 for(let i=0;i<2;i++){
   const meal={title:'Rice night '+i,day:'2026-11-0'+(4+i),kind:'dinner',portions:2,protected:false};
   ok(await call(f.owner,commands,'POST',f.patch(2+i,{occurrenceId:nights[i],baseMealRevision:null,meal},{lines:[manual]})));
 }
 const menu=ok(await call(f.owner,f.path+'/meal-plan'));
 const selected={week:'2026-11-01',ids:nights,shopRevision:menu.shopRevision,authorityEpoch:menu.authorityEpoch,grantRevision:menu.grantRevision};
 const limited=ok(await call(f.planner,route+'/preview','POST',selected));
 assert.deepEqual(limited.basket,[]);assert.equal(limited.shopper,false);assert.equal(JSON.stringify(limited).includes(manual.originalItem),false);
 const planId=randomUUID(),review=ok(await call(f.owner,route+'/preview','POST',selected)),confirmation={...selected,planId,digest:review.digest};
 assert.equal(review.basket.length,1);assert.equal(review.basket[0].after,1);assert.equal(review.basket[0].unlinked,true);
 assert.equal(JSON.stringify(review).includes('unitPriceMinor'),false);
 assert.equal((await call(f.planner,route+'/confirm','POST',{...confirmation,digest:limited.digest})).status,404);
 const started=ok(await call(f.owner,route+'/confirm','POST',confirmation)).series;
 const first={planId,id:started.steps[0].id}, second={planId,id:started.steps[1].id};
 for(const result of await Promise.all([call(f.owner,route+'/step','POST',first),call(f.owner,route+'/step','POST',first)])){
   assert.equal(ok(result).series.completed,1);
 }
 assert.equal(ok(await call(f.owner,route+'?week='+selected.week)).series.completed,1);
 assert.equal(ok(await call(f.owner,route+'/confirm','POST',confirmation)).series.completed,1);
 const membership=(await admin.query('SELECT subscription FROM ritc.billing_state WHERE household_id=$1',[f.h])).rows[0].subscription;
 await admin.query('UPDATE ritc.billing_state SET subscription=$2 WHERE household_id=$1',[f.h,{...membership,expiresAt:Date.now()-1000}]);
 assert.equal((await call(f.owner,route+'/step','POST',first)).data.error.code,'membership_inactive');
 assert.equal((await call(f.owner,route+'/step','POST',second)).data.error.code,'membership_inactive');
 await admin.query('UPDATE ritc.billing_state SET subscription=$2 WHERE household_id=$1',[f.h,membership]);
 assert.equal(ok(await call(f.owner,route+'/step','POST',second)).series.completed,2);
 const after=ok(await call(f.owner,f.path));
 assert.deepEqual(after.lines,[manual]);assert.equal(after.meals.length,1);assert.deepEqual(after.meals[0].meal,f.meal);
 ok(await call(f.owner,f.path+'/meal-plan/planner','PUT',{authorityEpoch:1,grantRevision:1,plannerId:null}));
 assert.equal((await call(f.planner,route+'?week='+selected.week)).status,404);
 assert.equal((await call(f.owner,route+'/step','POST',first)).status,404);
});

test('saved-week progress halts after an independent edit without writing the remaining occurrence',async()=>{
 const f=await mealFixture(),route=f.path+'/meal-plan/saved-week',commands=f.base+'/commands',ids=[randomUUID(),randomUUID()];
 for(let i=0;i<2;i++){
   ok(await call(f.owner,commands,'POST',f.patch(2+i,{occurrenceId:ids[i],baseMealRevision:null,
     meal:{title:'Dinner '+i,day:'2026-11-0'+(4+i),kind:'dinner',portions:2,protected:false}})));
 }
 const plan=ok(await call(f.owner,f.path+'/meal-plan')),input={week:'2026-11-01',ids,shopRevision:plan.shopRevision,
   authorityEpoch:plan.authorityEpoch,grantRevision:plan.grantRevision};
 const review=ok(await call(f.owner,route+'/preview','POST',input)),planId=randomUUID();
 ok(await call(f.owner,route+'/confirm','POST',{...input,planId,digest:review.digest}));
 ok(await call(f.owner,route+'/step','POST',{planId,id:ids[0]}));
 const other=ok(await call(f.owner,f.path)),later={...other.meals.find(x=>x.occurrenceId===ids[1]).meal,title:'Changed independently'};
 ok(await call(f.owner,commands,'POST',f.patch(other.shopRevision,{occurrenceId:ids[1],baseMealRevision:4,meal:later})));
 assert.equal((await call(f.owner,route+'/step','POST',{planId,id:ids[1]})).status,409);
 const progress=ok(await call(f.owner,route+'?week='+input.week)).series;assert.equal(progress.completed,1);assert.equal(progress.conflicted,true);
 assert.equal(ok(await call(f.owner,route+'/stop','POST',{planId,id:ids[1]})).series.stopped,true);
 assert.deepEqual(ok(await call(f.owner,f.path)).meals.find(x=>x.occurrenceId===ids[1]).meal,later);
});

test('saved-week tracked basket recomputes whole packs from stable dinner sources and keeps the held lunch and manual amount',async()=>{
 const f=await fixture(),path=f.base+'/shops/'+f.shopId,route=path+'/meal-plan/saved-week',ids=[randomUUID(),randomUUID(),randomUUID()];
 await f.paid();
 const seats=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:seats.revision,userIDs:[f.owner.id]}));
 const initial=ok(await call(f.owner,path)),rice={lineId:randomUUID(),originalItem:'Rice',packs:2,unitPriceMinor:75,feeEligible:true};
 const patch=(n,body)=>call(f.owner,f.base+'/commands','POST',{v:1,kind:'shop.patch',shopId:f.shopId,replayWindow:f.owner.window,
   clientKey:randomUUID(),base:{shopRevision:n,authorityEpoch:1},body});
 for(const [i,occurrenceId] of ids.entries()){
   const n=i===2?100:300,protectedLunch=i===2;
   const meal={title:protectedLunch?'Held lunch':'Rice night '+i,day:'2026-11-0'+(4+i),kind:protectedLunch?'lunch':'dinner',
     portions:2,protected:protectedLunch,planning:{groups:[],ingredients:[{id:randomUUID(),name:'Rice',groupIds:[],exclusions:[],
       quantity:{amount:{numerator:n,denominator:1},unit:'gram',originalLiteral:n+' g'}}]}};
   ok(await patch(i+1,{lines:[rice],quote:initial.quote,mealEdit:{occurrenceId,baseMealRevision:null,meal}}));
 }
 const facts=ok(await call(f.owner,path+'/demand')).legacySources.sources;
 const q=n=>({amount:{numerator:String(n),denominator:'1'},unit:'gram',originalLiteral:n+' g',confirmedConversion:null});
 const common={lineId:rice.lineId,productKey:'rice',productName:'Rice',exclusions:[],contains:[],removedAt:null};
 const manualId=randomUUID(),change={lines:[{id:rice.lineId,name:'Rice',unit:'gram',originalOrder:0,trashedAt:null}],
   contributions:[{...common,id:manualId,source:{kind:'manual'},originalText:'My rice',quantity:q(100)},
     ...facts.map(fact=>({...common,id:fact.id,source:fact.source,originalText:fact.originalText,quantity:fact.quantity,sourceExclusions:fact.sourceExclusions}))],
   edges:[],removeSourceIds:[],removeEdgeIds:[]};
 const body={quote:initial.quote,lines:[rice]}, adoption=ok(await call(f.owner,path+'/demand/previews','POST',{mode:'adopt',
   base:{shopRevision:4,graphRevision:0,authorityEpoch:1},change,action:{kind:'shop.patch',body},
   packs:[{lineId:rice.lineId,usablePerPack:q(500),acceptUnresolved:false}]}));
 ok(await patch(4,{...body,demandReview:{previewId:adoption.previewId,previewDigest:adoption.previewDigest}}));
 const input={week:'2026-11-01',ids:ids.slice(0,2),shopRevision:5,authorityEpoch:1,grantRevision:0},planId=randomUUID();
 const review=ok(await call(f.owner,route+'/preview','POST',input));
 assert.equal(review.basket[0].before,2);assert.equal(review.basket[0].after,1);
 assert.equal(review.basket[0].manual,true);assert.equal(review.basket[0].held,true);
 ok(await call(f.owner,route+'/confirm','POST',{...input,planId,digest:review.digest}));
 for(const id of input.ids)ok(await call(f.owner,route+'/step','POST',{id,planId}));
 const saved=ok(await call(f.owner,path)),graph=ok(await call(f.owner,path+'/demand')).graph;
 assert.equal(saved.lines[0].packs,1);assert.deepEqual(saved.meals.map(row=>row.occurrenceId),[ids[2]]);
 assert.equal(graph.contributions.find(c=>c.id===manualId).removedAt,null);
 assert.equal(graph.contributions.find(c=>c.source.kind==='reservation').removedAt,null);
});

async function removeReportedPublication(receipt) {
  const operator=await admin.connect();
  try {
    await operator.query('BEGIN');
    await operator.query('SET LOCAL ROLE ritc_moderator');
    await operator.query("SELECT ritc.moderation_resolve($1,'remove')",[receipt.receiptId]);
    await operator.query('COMMIT');
  } catch(error){await operator.query('ROLLBACK');throw error;} finally{operator.release();}
}

test('a shopper can report a planner’s standalone meal-change reason and block its actual sender',async()=>{
  const f=await mealFixture(),headers={'X-Shared-Content-Safety':'1','X-Shop-ID':f.shopId};
  const proposals=async(who=f.owner,h=headers)=>ok(await call(who,f.changePath,'GET',undefined,h)).proposals;
  const post=(body,who=f.owner,h=headers)=>call(who,f.base+'/moderation/actions','POST',body,h);
  const send=async reason=>{const p={...f.proposal,proposalId:randomUUID(),reason};ok(await call(f.planner,f.changePath,'POST',p));return p;};
  const first=await send('Keep a second portion for Thursday');
  const [shown]=await proposals(),source={kind:'mealChange',field:'reason',id:shown.moderationSourceId,revision:shown.moderationRevision};
  assert.equal(shown.canReportContent,true);assert.equal(source.revision,1);assert.notEqual(source.id,first.proposalId);
  assert.equal((await proposals(f.planner))[0].canReportContent,undefined);
  assert.equal((await proposals(f.owner,{}))[0].moderationSourceId,undefined);
  const report={clientKey:randomUUID(),action:'report',source,reason:'other'};
  assert.equal((await post(report,f.planner)).status,404);
  assert.equal((await post(report,f.owner,{...headers,'X-Shop-ID':await f.shop()})).status,404);
  assert.equal((await post({...report,source:{...source,id:first.proposalId}})).status,404);
  assert.equal((await post({...report,source:{...source,revision:2}})).status,409);
  assert.equal((await post({...report,text:first.meal.title})).status,409);
  const a=ok(await post(report));assert.deepEqual(ok(await post(report)),a);
  const b=ok(await post({...report,clientKey:randomUUID(),text:first.reason}));
  const {rows}=await admin.query('SELECT case_id,author_id,excerpt FROM ritc.moderation_case WHERE household_id=$1',[f.h]);
  assert.equal(rows.find(r=>r.case_id===a.receiptId).excerpt,null);
  assert.equal(rows.find(r=>r.case_id===b.receiptId).excerpt,first.reason);
  assert(rows.every(r=>r.author_id===f.planner.id));
  await removeReportedPublication(b);
  assert.deepEqual(await proposals(),[]);
  const edit={occurrenceId:first.occurrenceId,baseMealRevision:first.baseMealRevision,meal:first.meal,changeProposalId:first.proposalId};
  assert.equal((await call(f.owner,f.base+'/commands','POST',f.patch(2,edit))).status,409);
  const second=await send('The others are eating earlier');
  const [latest]=await proposals();
  const block={clientKey:randomUUID(),action:'block',source:{...source,id:latest.moderationSourceId}};
  assert.equal(ok(await post(block)).status,'blocked');
  await send('Use the earlier dinner slot');
  assert.deepEqual(await proposals(),[]);assert.equal((await proposals(f.planner)).length,3);
  assert.equal((await call(f.owner,f.changePath+'/dismissals','POST',{proposalId:second.proposalId,shopRevision:2,authorityEpoch:1,grantRevision:1})).status,409);
});

test('accepted fallback revisions keep consented notes private, suppress blocked heads and refuse stale ranked suggestions',async()=>{
  const f=await reservationFixture(),other=await f.shop(),sourcePath=f.base+'/shops/'+other+'/accepted-fallbacks';
  ok(await call(f.owner,f.base+'/commands','POST',{v:1,clientKey:randomUUID(),shopId:other,replayWindow:f.owner.window,
    kind:'shop.transferAuthority',base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:f.planner.id}}));
  const safety={'X-Shared-Content-Safety':'1','X-Shop-ID':f.shopId},path=f.path+'/accepted-fallbacks';
  const read=async()=>ok(await call(f.owner,path,'GET',undefined,safety)).candidates;
  const recipe={title:'Household rice supper',portions:2,notes:'Warm the skillet first.',sourceURL:null,exclusions:[],elapsedMinutes:10,requiredLeadMinutes:null,
    ingredients:[{id:randomUUID(),name:'Rice',notes:'Rinse the rice.',quantity:null,exclusions:[]}]};
  const accept=async(draft=recipe,candidateId=randomUUID(),baseRevision=null)=>{
    const {shopRevision,authorityEpoch,registryRevision}=ok(await call(f.planner,sourcePath));
    return call(f.planner,sourcePath,'POST',{v:1,clientKey:randomUUID(),shopRevision,authorityEpoch,registryRevision,
      action:'accept',reviewed:true,candidateId,baseRevision,source:{kind:'disclosed'},recipe:draft,usual:false});
  };
  assert.equal((await accept({...recipe,notes:'Go die'})).data.error.code,'content_review_required');
  assert.equal((await accept({...recipe,ingredients:[{...recipe.ingredients[0],notes:'Eres un idiota'}]})).data.error.code,'content_review_required');
  const first=ok(await accept());const [v1]=await read();
  const report=(row,field='title')=>({clientKey:randomUUID(),action:'report',reason:'unsafe',
    source:{kind:'fallbackRecipe',id:row.moderationSourceId,revision:row.moderationRevision,field}});
  const post=(body,h=safety,who=f.owner)=>call(who,f.base+'/moderation/actions','POST',body,h);
  assert.notEqual(v1.moderationSourceId,first.candidateId);assert.equal(v1.canReportContent,true);
  assert.equal((await post(report(v1),{'X-Shared-Content-Safety':'1'})).status,404);
  assert.equal((await post(report(v1),{...safety,'X-Shop-ID':other})).status,404);
  assert.equal((await post(report(v1),{...safety,'X-Shop-ID':other},f.planner)).status,404);
  assert.equal(ok(await call(f.owner,path)).candidates[0].canReportContent,undefined);
  ok(await accept({...recipe,notes:'Warm slowly.'},first.candidateId,1));
  const [v2]=await read();assert.notEqual(v2.moderationSourceId,v1.moderationSourceId);assert.equal(v2.moderationRevision,2);
  assert.equal((await post(report(v1))).status,404);
  assert.equal((await post({...report(v2,'notes'),text:recipe.ingredients[0].notes})).status,409);
  const a=ok(await post(report(v2)));
  const chosen={...report(v2,'notes'),text:v2.recipe.notes};
  const b=ok(await post(chosen));assert.deepEqual(ok(await post(chosen)),b);
  const {rows}=await admin.query('SELECT case_id,excerpt,author_id FROM ritc.moderation_case WHERE household_id=$1',[f.h]);
  assert.equal(rows.find(r=>r.case_id===a.receiptId).excerpt,null);assert.equal(rows.find(r=>r.case_id===b.receiptId).excerpt,v2.recipe.notes);
  assert(rows.every(r=>r.author_id===f.planner.id));
  await removeReportedPublication(b);
  assert.deepEqual(await read(),[]);assert.equal((await accept(recipe,first.candidateId,2)).status,409);
  const next=ok(await accept());const [shown]=await read();
  const desk=ok(await call(f.owner,f.path+'/meal-recovery'));
  const target=desk.meals.find(item=>item.occurrenceId===f.match.occurrenceId);
  const review={candidateId:next.candidateId,revision:1,remainingElapsedMinutes:null,advanceStepsCompleted:false,
    ingredients:recipe.ingredients.map(i=>({ingredientId:i.id,sourceIds:[],offer:null}))};
  const rank=()=>call(f.owner,f.path+'/meal-recovery/options','POST',{v:1,base:desk.base,occurrenceId:target.occurrenceId,
    targetDigest:desk.targetDigests.find(x=>x.occurrenceId===target.occurrenceId).digest,reviews:[review],trip:null});
  ok(await rank());
  const block={action:'block',clientKey:randomUUID(),source:report(shown).source};
  assert.equal(ok(await post(block)).status,'blocked');ok(await accept());
  assert.deepEqual(await read(),[]);assert.equal((await rank()).status,409);
  assert.equal((await admin.query('SELECT 1 FROM ritc.moderation_case WHERE household_id=$1',[f.h])).rowCount,2);
});

test('only a household-wide removal releases a pending meal-change slot in the current grant',async()=>{
  const f=await mealFixture(),headers={'X-Shared-Content-Safety':'1','X-Shop-ID':f.shopId};
  const publish=()=>call(f.planner,f.changePath,'POST',{...f.proposal,proposalId:randomUUID()});
  for(let n=0;n<100;n++)ok(await publish());
  assert.equal((await publish()).data.error.code,'proposal_limit');
  const [first,old]=ok(await call(f.owner,f.changePath,'GET',undefined,headers)).proposals;
  // A historical proposal stored before wording screening frees one slot, and does not mask older eligible rows in the 100-item view.
  await admin.query("UPDATE ritc.shared_meal_change SET body=jsonb_set(body,'{reason}',to_jsonb('go die'::text)) WHERE moderation_id=$1",[old.moderationSourceId]);
  ok(await publish());
  const eligible=ok(await call(f.owner,f.changePath)).proposals;
  assert.equal(eligible.length,100);assert(!eligible.some(p=>p.proposalId===old.proposalId));
  assert.equal((await publish()).data.error.code,'proposal_limit');
  const source={kind:'mealChange',field:'reason',id:first.moderationSourceId,revision:first.moderationRevision};
  const moderate=input=>call(f.owner,f.base+'/moderation/actions','POST',{clientKey:randomUUID(),source,...input},headers);
  const receipt=ok(await moderate({action:'report',reason:'other'}));
  ok(await moderate({action:'block'}));
  assert.deepEqual(ok(await call(f.owner,f.changePath)).proposals,[]);
  assert.equal((await publish()).data.error.code,'proposal_limit');
  await removeReportedPublication(receipt);
  ok(await publish());
  assert.equal((await publish()).data.error.code,'proposal_limit');
});

test('moderator removal releases the shared usual and capacity slots while a personal recipe block preserves both',async()=>{
  const f=await mealFixture(),second=await f.shop();
  ok(await call(f.owner,f.base+'/commands','POST',{v:1,clientKey:randomUUID(),shopId:second,replayWindow:f.owner.window,
    kind:'shop.transferAuthority',base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:f.planner.id}}));
  const registry=shop=>f.base+'/shops/'+shop+'/accepted-fallbacks';
  const headers={'X-Shared-Content-Safety':'1','X-Shop-ID':f.shopId};
  const recipe={title:'Reviewed supper',notes:'',sourceURL:null,portions:2,exclusions:[],elapsedMinutes:null,requiredLeadMinutes:null,
    ingredients:[{id:randomUUID(),name:'Rice',notes:'',quantity:null,exclusions:[]}]};
  const stamps=new Map([[f.shopId,ok(await call(f.owner,registry(f.shopId)))],[second,ok(await call(f.planner,registry(second)))]]);
  let registryRevision=0;
  const accept=async(who,shop,usual=false)=>{
    const {shopRevision,authorityEpoch}=stamps.get(shop);
    const response=await call(who,registry(shop),'POST',{v:1,clientKey:randomUUID(),shopRevision,authorityEpoch,registryRevision,
      action:'accept',reviewed:true,candidateId:randomUUID(),baseRevision:null,source:{kind:'disclosed'},recipe,usual});
    if(response.status===200)registryRevision=response.data.registryRevision;
    return response;
  };
  ok(await accept(f.planner,second,true));ok(await accept(f.planner,second));
  const rows=ok(await call(f.owner,registry(f.shopId),'GET',undefined,headers)).candidates;
  const moderate=(row,input)=>call(f.owner,f.base+'/moderation/actions','POST',{clientKey:randomUUID(),
    source:{kind:'fallbackRecipe',field:'title',id:row.moderationSourceId,revision:row.moderationRevision},...input},headers);
  const usual=rows.find(x=>x.usual),another=rows.find(x=>!x.usual);
  const usualCase=ok(await moderate(usual,{action:'report',reason:'other'})),anotherCase=ok(await moderate(another,{action:'report',reason:'other'}));
  ok(await moderate(usual,{action:'block'}));
  assert.deepEqual(ok(await call(f.owner,registry(f.shopId))).candidates,[]);
  assert.equal((await accept(f.owner,f.shopId,true)).data.error.code,'usual_fallback_exists');
  await removeReportedPublication(usualCase);
  const oldUsual=ok(await accept(f.owner,f.shopId,true));
  await admin.query("UPDATE ritc.accepted_fallback_revision SET recipe=jsonb_set(recipe,'{notes}',to_jsonb('eres un idiota'::text)) WHERE household_id=$1 AND candidate_id=$2",[f.h,oldUsual.candidateId]);
  assert.deepEqual(ok(await call(f.owner,registry(f.shopId))).candidates,[]);
  ok(await accept(f.owner,f.shopId,true));
  assert.equal((await accept(f.owner,f.shopId,true)).data.error.code,'usual_fallback_exists');
  for(let n=0;n<98;n++)ok(await accept(f.planner,second));
  assert.equal((await accept(f.owner,f.shopId)).data.error.code,'fallback_limit');
  await removeReportedPublication(anotherCase);
  ok(await accept(f.owner,f.shopId));
  assert.equal((await accept(f.owner,f.shopId)).data.error.code,'fallback_limit');
  assert.equal((await admin.query("SELECT 1 FROM ritc.moderation_removal WHERE household_id=$1 AND source_kind='fallbackRecipe'",[f.h])).rowCount,2);
});
