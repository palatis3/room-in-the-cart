import {fakeSignedTransactionInfo} from './billing-fixture.mjs';
import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import pg from 'pg';
import {randomUUID} from 'node:crypto';
import {generateKeyPair,exportJWK,createLocalJWKSet,SignJWT} from 'jose';
import {HouseholdRepository} from '../dist/repository.js';
import {JWTIdentityVerifier,SupabaseSessionVerifier} from '../dist/auth.js';
import {BillingService} from '../dist/billing/service.js';
import {createHTTPServer} from '../dist/http.js';
const admin=new pg.Pool({connectionString:process.env.TEST_ADMIN_DATABASE_URL}),runtime=new pg.Pool({connectionString:process.env.TEST_DATABASE_URL}),subscriptions=new Map();let verifiedCalls=0;
const gateway={verifyTransaction:async value=>{const current=subscriptions.get(value);if(!current)throw Error('fixture signature');return current;},current:async id=>{verifiedCalls++;const value=subscriptions.get(id);if(!value)throw Error('fixture unavailable');return value;},verifyNotification:async()=>{throw Error('unused');}};
const issuer='https://history.fixture.invalid',audience='authenticated';const {publicKey,privateKey}=await generateKeyPair('ES256'),jwk=await exportJWK(publicKey);jwk.kid='history';
const verifier=new JWTIdentityVerifier({issuer,audience,jwksUrl:issuer+'/keys'},createLocalJWKSet({keys:[jwk]})),repo=new HouseholdRepository(runtime,{allowChildNetwork:false,noticeVersion:'fixture',sessionStatus:new SupabaseSessionVerifier(issuer)}),billing=new BillingService(gateway),server=createHTTPServer({repository:repo,verifier,billing,maxRequestsPerMinute:20000});let origin;
before(async()=>{await new Promise(r=>server.listen(0,'127.0.0.1',r));origin='http://127.0.0.1:'+server.address().port;});after(async()=>{await new Promise(r=>server.close(r));await Promise.all([admin.end(),runtime.end()]);});
async function actor(){const subject=randomUUID(),session=randomUUID();await admin.query('INSERT INTO auth.sessions(id,user_id) VALUES($1,$2)',[session,subject]);const token=await new SignJWT({session_id:session}).setProtectedHeader({alg:'ES256',kid:jwk.kid}).setIssuer(issuer).setSubject(subject).setAudience(audience).setIssuedAt().setExpirationTime('1h').sign(privateKey);return{subject,session,token};}
async function call(a,path,method='GET',body,headers={}){const r=await fetch(origin+path,{method,headers:{Authorization:'Bearer '+a.token,...(a.device?{'X-Device-Token':a.device}:{}),...(body===undefined?{}:{'Content-Type':'application/json'}),...headers},...(body===undefined?{}:{body:JSON.stringify(body)})});return{status:r.status,data:await r.json()};}
function ok(r,status=200){assert.equal(r.status,status,JSON.stringify(r.data));return r.data;}
async function enroll(a,h){a.device=ok(await call(a,`/v1/households/${h}/devices`,'POST',{}),201).deviceToken;a.window=ok(await call(a,`/v1/households/${h}/replay-windows`,'POST',{})).id;}
async function fixture(){const owner=await actor(),created=ok(await call(owner,'/v1/households','POST',{clientKey:randomUUID(),label:'History fixture',alias:'Adult',adultAttestation:true}),201),h=created.householdId,base=`/v1/households/${h}`;owner.id=created.memberId;await enroll(owner,h);
 const shop=async(price=10000,currency='USD',headers={})=>{const id=randomUUID(),quote={currency,scope:'wholeCheckout',complete:true,capMinor:100000,capScope:'wholeCheckout',fee:{kind:'fixed',amountMinor:0},taxesMinor:0,depositsMinor:0,discountsMinor:0,observedAt:new Date(Date.now()-60000).toISOString(),expiresAt:new Date(Date.now()+3600000).toISOString()};ok(await call(owner,base+'/commands','POST',{v:1,replayWindow:owner.window,clientKey:randomUUID(),shopId:id,kind:'shop.create',base:{shopRevision:0,authorityEpoch:0},body:{quote,lines:[{lineId:randomUUID(),originalItem:'Private basket source',packs:1,unitPriceMinor:price,feeEligible:true}]}},headers));return id;};
 const shopId=await shop();async function paid(){const token=ok(await call(owner,base+'/billing/purchase-context','POST',{})).appAccountToken,original=fakeSignedTransactionInfo(),now=Date.now();subscriptions.set(original,{environment:'Sandbox',originalTransactionID:original,transactionID:original,appAccountToken:token,productID:'fixture.household.yearly',purchasedAt:now,signedAt:now,expiresAt:now+3600000,graceExpiresAt:null,status:'active'});ok(await call(owner,'/v1/billing/verify','POST',{householdId:h,signedTransactionInfo:original}));return original;}
 const version=async(id=shopId)=>ok(await call(owner,base+`/shops/${id}/financial-evidence`)).sourceVersion;
 const financial=async(entry,id=shopId)=>{const input={clientKey:randomUUID(),sourceVersion:await version(id),entry};return{input,result:ok(await call(owner,base+`/shops/${id}/financial-evidence`,'POST',input))};};
 return{owner,h,base,shopId,shop,paid,version,financial};}
const entry=(kind,amountMinor,extra={})=>({id:randomUUID(),evidenceKey:randomUUID(),kind,amountMinor,currency:'USD',occurredAt:new Date().toISOString(),creditId:null,chargeEvidenceKey:null,holdEvidenceKey:null,sourceText:'Fictional entered evidence',...extra});
const observation=shopId=>({id:randomUUID(),shopId,itemName:'Cereal original',packLabel:'3 × 12 oz',usablePack:{amount:{numerator:36,denominator:1},unit:'ounce',originalLiteral:'36 oz'},price:{kind:'bounded',lowerMinor:500,upperMinor:700,reason:'Member offer not confirmed'},currency:'USD',store:'Store original',branch:'Branch original',channel:'warehouse',mode:'inStore',eligibility:'Membership not confirmed',observedAt:new Date().toISOString(),sourceText:'Original source text',sourceLocale:'es-US'});
const period=(ids)=>({id:randomUUID(),title:'Private pay-period title',startsAt:new Date(Date.now()-86400000).toISOString(),endsAt:new Date(Date.now()+86400000).toISOString(),timeZoneId:'America/Los_Angeles',currency:'USD',shopBudgetMinor:50000,alreadyExcludedReserveMinor:99999,shopIds:ids,reservations:[{id:randomUUID(),originalText:'Future plan secret',amountMinor:5000,plannedAt:new Date().toISOString(),state:{kind:'reserved'}}],reviewedCompleteAt:null});
async function joinAdult(f,alias='Budget reader'){
 const adult=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 adult.id=ok(await call(adult,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias})).memberId;
 await enroll(adult,f.h);return adult;
}
async function budgetGrant(f,shopper,member,{shopId=f.shopId,enabled=true,targetRevision=0,shopRevision=1,authorityEpoch=1}={}){
 return ok(await call(shopper,f.base+`/shops/${shopId}/store-quotes/grants`,'POST',{
  operationId:randomUUID(),shopRevision,authorityEpoch,grantRevision:0,adultId:member.id,enabled,targetRevision}));
}

test('explicit current budget grants allow history reads without allowing financial or price mutations',async()=>{
 const f=await fixture();await f.paid();const reader=await joinAdult(f),state=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:state.revision,userIDs:[f.owner.id,reader.id]}));
 const charge=entry('postedCharge',4000);await f.financial(charge);const o=observation(f.shopId);
 ok(await call(f.owner,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:o}));
 const financial=f.base+`/shops/${f.shopId}/financial-evidence`;
 assert.equal((await call(reader,financial)).status,404);
 assert.equal((await call(reader,f.base+'/price-observations/'+o.id)).status,404);
 await budgetGrant(f,f.owner,reader);
 assert.deepEqual(ok(await call(reader,f.base+'/history-readable-shops')),{shopIds:[f.shopId],nextCursor:null});
 assert.deepEqual(ok(await call(reader,f.base+'/shops?scope=owned')).shops,[]);
 assert.equal(ok(await call(reader,financial)).entries[0].id,charge.id);
 assert.deepEqual(ok(await call(reader,f.base+'/price-observations/'+o.id)).observation,o);
 assert.deepEqual(ok(await call(reader,f.base+'/price-observations')).observations,[o]);
 assert.deepEqual(ok(await call(reader,f.base+'/budget-history','POST',{shopIds:[f.shopId,randomUUID()]})).permitted.shops.map(s=>s.shopId),[f.shopId]);
 const sourceVersion=ok(await call(reader,financial)).sourceVersion;
 assert.equal((await call(reader,financial,'POST',{clientKey:randomUUID(),sourceVersion,entry:entry('postedTopUp',100)})).status,404);
 assert.equal((await call(reader,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:observation(f.shopId)})).status,404);
 assert.equal((await call(reader,f.base+`/shops/${f.shopId}/financial-reviews`,'POST',{clientKey:randomUUID(),sourceVersion,allEvidenceEntered:false,closeShop:true})).status,404);
 assert.equal((await call(reader,f.base+`/shops/${f.shopId}/history-retire`,'POST',{clientKey:randomUUID(),sourceVersion,confirm:true})).status,404);
 assert.equal((await call(reader,f.base+'/budget-periods','POST',{clientKey:randomUUID(),baseRevision:0,period:period([f.shopId])})).status,404);
 const other=await f.shop(90000),headers={'X-Shop-ID':other};
 assert.equal((await call(reader,financial,'GET',undefined,headers)).status,404);
 assert.deepEqual(ok(await call(reader,f.base+'/budget-history','POST',{shopIds:[f.shopId]},headers)).permitted.shops,[]);
 await budgetGrant(f,f.owner,reader,{enabled:false,targetRevision:1});
 assert.deepEqual(ok(await call(reader,f.base+'/history-readable-shops')),{shopIds:[],nextCursor:null});
 assert.equal((await call(reader,f.base+'/history-readable-shops?cursor='+f.shopId)).status,404);
 assert.equal((await call(reader,financial)).status,404);
 assert.equal((await call(reader,f.base+'/price-observations/'+o.id)).status,404);
 assert.deepEqual(ok(await call(reader,f.base+'/price-observations')).observations,[]);
 assert.equal((await call(reader,f.base+'/price-observations?cursor='+o.id)).status,404);
 await budgetGrant(f,f.owner,reader,{targetRevision:2});
 const replacement=await joinAdult(f,'Replacement shopper');
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.transferAuthority',base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:replacement.id}}));
 assert.equal((await call(reader,financial)).status,404);
 assert.deepEqual(ok(await call(reader,f.base+'/price-observations')).observations,[]);
});

test('Free readable-shop discovery pages only current permitted sources and preserves selected-shop scope',async()=>{
 const f=await fixture(),ids=[f.shopId];
 for(let n=0;n<51;n++)ids.push(await f.shop());
 const first=ok(await call(f.owner,f.base+'/history-readable-shops'));
 assert.equal(first.shopIds.length,50);assert.equal(first.nextCursor,first.shopIds.at(-1));
 const second=ok(await call(f.owner,f.base+'/history-readable-shops?cursor='+first.nextCursor));
 assert.equal(second.shopIds.length,2);assert.equal(second.nextCursor,null);
 assert.deepEqual([...first.shopIds,...second.shopIds].sort(),ids.sort());
 assert.equal((await call(f.owner,f.base+'/history-readable-shops?cursor='+randomUUID())).status,404);
 const selected=ok(await call(f.owner,f.base+'/history-readable-shops','GET',undefined,{'X-Shop-ID':f.shopId}));
 assert.deepEqual(selected,{shopIds:[f.shopId],nextCursor:null});
 const otherCursor=ids.find(id=>id!==f.shopId);
 assert.equal((await call(f.owner,f.base+'/history-readable-shops?cursor='+otherCursor,'GET',undefined,{'X-Shop-ID':f.shopId})).status,404);
 ok(await call(f.owner,f.base+`/shops/${f.shopId}/history-retire`,'POST',{clientKey:randomUUID(),sourceVersion:await f.version(),confirm:true}));
 assert.deepEqual(ok(await call(f.owner,f.base+'/history-readable-shops','GET',undefined,{'X-Shop-ID':f.shopId})),{shopIds:[],nextCursor:null});
 const foreign=await fixture();assert.notEqual((await call(foreign.owner,f.base+'/history-readable-shops')).status,200);
});

test('history picker pages current writable shops and narrows rows and cursors to the selected pickup',async()=>{
 const f=await fixture(),path=f.base+'/shops?scope=history-owned',ids=[f.shopId];
 for(let n=0;n<51;n++)ids.push(await f.shop());
 const closed=ids[1];
 ok(await call(f.owner,f.base+`/shops/${closed}/financial-reviews`,'POST',{
  clientKey:randomUUID(),sourceVersion:await f.version(closed),allEvidenceEntered:false,closeShop:true
 }));
 const retired=ids[2];
 ok(await call(f.owner,f.base+`/shops/${retired}/history-retire`,'POST',{
  clientKey:randomUUID(),sourceVersion:await f.version(retired),confirm:true
 }));
 const first=ok(await call(f.owner,path));
 assert.equal(first.shops.length,50);
 assert.equal(first.nextCursor,first.shops.at(-1).shopId);
 const next=ok(await call(f.owner,path+'&cursor='+first.nextCursor));
 assert.equal(next.nextCursor,null);
 const rows=[...first.shops,...next.shops];
 assert.deepEqual(rows.map(s=>s.shopId).sort(),ids.filter(id=>id!==retired).sort());
 assert.equal(rows.find(s=>s.shopId===closed).phase,'closed');
 const selected={'X-Shop-ID':f.shopId};
 assert.deepEqual(ok(await call(f.owner,path,'GET',undefined,selected)).shops.map(s=>s.shopId),[f.shopId]);
 assert.equal((await call(f.owner,path+'&cursor='+closed,'GET',undefined,selected)).status,404);
 assert.equal((await call(f.owner,path+'&cursor='+retired)).status,404);
 assert.deepEqual(ok(await call(f.owner,path,'GET',undefined,{'X-Shop-ID':retired})),{shops:[],nextCursor:null});
 // Ordinary shop switching keeps its original scope, including a retired shop's non-history work.
 for(const scope of ['owned','active']){
  const picker=f.base+'/shops?scope='+scope;
  const head=ok(await call(f.owner,picker,'GET',undefined,selected));
  const tail=ok(await call(f.owner,picker+'&cursor='+head.nextCursor,'GET',undefined,selected));
  const expected=scope==='active'?ids.filter(id=>id!==closed):ids;
  assert.deepEqual([...head.shops,...tail.shops].map(s=>s.shopId).sort(),[...expected].sort());
 }
 const reader=await joinAdult(f);await budgetGrant(f,f.owner,reader);
 assert.deepEqual(ok(await call(reader,path)),{shops:[],nextCursor:null});
});
test('a saved period regains full read scope through an explicit grant and loses all envelope signals on revocation',async()=>{
 const f=await fixture();await f.paid();const second=await f.shop(20000),p=period([f.shopId,second]);
 const input={clientKey:randomUUID(),baseRevision:0,period:p};ok(await call(f.owner,f.base+'/budget-periods','POST',input));
 const shopper=await joinAdult(f,'Second shop shopper');
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:second,kind:'shop.transferAuthority',base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:shopper.id}}));
 const path=f.base+'/budget-periods/'+p.id,partial=ok(await call(f.owner,path));
 const heading=async(headers)=>ok(await call(f.owner,f.base+'/budget-periods','GET',undefined,headers)).periods[0].heading;
 assert.equal(await heading(),undefined);
 assert.deepEqual(Object.keys(partial),['permitted']);
 await budgetGrant(f,shopper,f.owner,{shopId:second,shopRevision:1,authorityEpoch:2});
 assert.deepEqual(await heading(),{title:p.title,startsAt:p.startsAt,endsAt:p.endsAt,timeZoneId:p.timeZoneId});
 assert.equal(await heading({'X-Shop-ID':f.shopId}),undefined);
 const full=ok(await call(f.owner,path));assert.equal(full.period.id,p.id);assert.equal(full.remaining.maximumMinor,15000);
 assert.deepEqual(ok(await call(f.owner,path+'/record')).period,p);
 assert.equal((await call(f.owner,f.base+'/budget-periods','POST',input)).status,404,'a read grant must not replay a former shopper write');
 const omitGrantedShop={clientKey:randomUUID(),baseRevision:1,period:{...p,shopIds:[f.shopId]}};
 assert.equal((await call(f.owner,f.base+'/budget-periods','POST',omitGrantedShop)).status,404);
 assert.deepEqual(ok(await call(f.owner,path+'/record')).period,p);
 await budgetGrant(f,shopper,f.owner,{shopId:second,enabled:false,targetRevision:1,shopRevision:1,authorityEpoch:2});
 assert.equal(await heading(),undefined);
 assert.deepEqual(ok(await call(f.owner,path)),partial);
 assert.equal((await call(f.owner,path+'/record')).status,404);
 for(const secret of [second,p.title,'Future plan secret','50000','99999','remaining','reservations'])assert.equal(JSON.stringify(partial).includes(secret),false,secret);
 assert.deepEqual(ok(await call(f.owner,f.base+'/budget-history','POST',{shopIds:[f.shopId,second,randomUUID()]})),partial);
});

test('Free manual evidence and saved observations remain accessible while paid history is gated',async()=>{
 const f=await fixture(),charge=entry('postedCharge',4000),recorded=await f.financial(charge);assert.equal(recorded.result.evidenceSource,'shopper_reported');assert.deepEqual(ok(await call(f.owner,f.base+`/shops/${f.shopId}/financial-evidence`,'POST',recorded.input)),recorded.result);
 const o=observation(f.shopId),input={clientKey:randomUUID(),observation:o};ok(await call(f.owner,f.base+'/price-observations','POST',input));assert.deepEqual(ok(await call(f.owner,f.base+'/price-observations/'+o.id)).observation,o);
 assert.equal((await call(f.owner,f.base+'/price-observations')).data.error.code,'membership_inactive');assert.equal((await call(f.owner,f.base+'/budget-history','POST',{shopIds:[f.shopId]})).data.error.code,'membership_inactive');
 assert.equal((await call(f.owner,f.base+`/shops/${f.shopId}`)).status,200);
 const closed=ok(await call(f.owner,f.base+`/shops/${f.shopId}/financial-reviews`,'POST',{clientKey:randomUUID(),sourceVersion:await f.version(),allEvidenceEntered:false,closeShop:true}));assert.equal(closed.appShopClosed,true);assert.equal(closed.reconciledEntered,false);assert.equal((await call(f.owner,f.base+'/price-observations','POST',{...input,observation:{...o,sourceText:'Changed'}})).data.error.code,'key_reused');
});
test('fresh paid history keeps inclusive estimates, posted cash, pending/included credits and holds distinct',async()=>{
 const f=await fixture();await f.paid();const charge=entry('postedCharge',4000);await f.financial(charge);const credit=randomUUID();await f.financial(entry('pendingCredit',500,{creditId:credit,chargeEvidenceKey:charge.evidenceKey}));const hold=entry('paymentHold',6000);await f.financial(hold);
 const before=verifiedCalls,history=ok(await call(f.owner,f.base+'/budget-history','POST',{shopIds:[f.shopId]})).permitted;assert.ok(verifiedCalls>before);assert.equal(history.postedNetMinor,4000);assert.equal(history.pendingCreditsMinor,500);assert.equal(history.paymentHoldsMinor,6000);assert.deepEqual(history.projectedCommitment,{lowerMinor:10000,upperMinor:10000});assert.deepEqual(history.expectedUnpaid,{lowerMinor:6000,upperMinor:6000});assert.equal(JSON.stringify(history).includes('Fictional entered evidence'),false);
 await f.financial(entry('includedCredit',500,{creditId:credit,chargeEvidenceKey:charge.evidenceKey}));await f.financial(entry('holdRelease',6000,{holdEvidenceKey:hold.evidenceKey}));
 let review={clientKey:randomUUID(),sourceVersion:await f.version(),allEvidenceEntered:true,closeShop:false};assert.equal(ok(await call(f.owner,f.base+`/shops/${f.shopId}/financial-reviews`,'POST',review)).reconciledEntered,false);
 review={clientKey:randomUUID(),sourceVersion:await f.version(),allEvidenceEntered:false,closeShop:true};const closed=ok(await call(f.owner,f.base+`/shops/${f.shopId}/financial-reviews`,'POST',review));assert.equal(closed.appShopClosed,true);assert.equal(closed.reconciledEntered,false);
 review={clientKey:randomUUID(),sourceVersion:await f.version(),allEvidenceEntered:true,closeShop:false};const reconciled=ok(await call(f.owner,f.base+`/shops/${f.shopId}/financial-reviews`,'POST',review));assert.equal(reconciled.reconciledEntered,true);
 assert.equal(ok(await call(f.owner,f.base+'/budget-history','POST',{shopIds:[f.shopId]})).permitted.projectedCommitment.lowerMinor,4000);
 await f.financial(entry('postedTopUp',100));const changed=ok(await call(f.owner,f.base+'/budget-history','POST',{shopIds:[f.shopId]})).permitted;assert.equal(changed.shops[0].reconciledEntered,false);assert.equal(changed.postedNetMinor,4100);assert.equal(changed.projectedCommitment.lowerMinor,10000);
 assert.equal((await call(f.owner,f.base+`/shops/${f.shopId}/financial-reviews`,'POST',{...review,clientKey:randomUUID()})).data.error.code,'stale_source');
});
test('period totals include linked later credits and count an applied reservation exactly once',async()=>{
 const f=await fixture();await f.paid();const p=period([f.shopId]);p.startsAt=new Date(Date.now()-4*86400000).toISOString();p.endsAt=new Date(Date.now()-3*86400000).toISOString();p.reservations.push({id:randomUUID(),originalText:'Applied planned amount',amountMinor:3000,plannedAt:new Date().toISOString(),state:{kind:'applied',shopId:f.shopId}});const input={clientKey:randomUUID(),baseRevision:0,period:p};const receipt=ok(await call(f.owner,f.base+'/budget-periods','POST',input));assert.equal(receipt.revision,1);assert.deepEqual(ok(await call(f.owner,f.base+'/budget-periods')).periods.map(x=>x.periodId),[p.id]);assert.deepEqual(ok(await call(f.owner,f.base+'/budget-periods','POST',input)),receipt);
 let summary=ok(await call(f.owner,f.base+'/budget-periods/'+p.id));assert.equal(summary.futureReservedMinor,5000);assert.deepEqual(summary.remaining,{minimumMinor:35000,maximumMinor:35000});assert.equal(summary.period.alreadyExcludedReserveMinor,99999);
 const charge=entry('postedCharge',12000,{occurredAt:new Date(Date.now()-3.5*86400000).toISOString()});await f.financial(charge);await f.financial(entry('postedCredit',1000,{creditId:randomUUID(),chargeEvidenceKey:charge.evidenceKey,occurredAt:new Date().toISOString()}));summary=ok(await call(f.owner,f.base+'/budget-periods/'+p.id));assert.equal(summary.permitted.postedNetMinor,11000);assert.equal(summary.remaining.maximumMinor,34000);
 const changed={...p,reservations:p.reservations.map(r=>({...r,state:{kind:'reserved'}}))};assert.equal((await call(f.owner,f.base+'/budget-periods','POST',{clientKey:randomUUID(),baseRevision:1,period:changed})).data.error.code,'reservation_final');
});
test('assigned shopper can remove an owned source and replay the saved change',async()=>{
 const f=await fixture();await f.paid();
 const second=await f.shop(),p=period([f.shopId,second]),path=f.base+'/budget-periods';
 ok(await call(f.owner,path,'POST',{clientKey:randomUUID(),baseRevision:0,period:p}));
 const repeated={...p,shopIds:[f.shopId,f.shopId.toUpperCase()]};
 assert.equal((await call(f.owner,path,'POST',{clientKey:randomUUID(),baseRevision:1,period:repeated})).status,422);
 const change={clientKey:randomUUID(),baseRevision:1,period:{...p,shopIds:[f.shopId.toUpperCase()]}};
 const receipt=ok(await call(f.owner,path,'POST',change));
 assert.equal(receipt.revision,2);
 assert.deepEqual(ok(await call(f.owner,path,'POST',change)),receipt);
 assert.deepEqual(ok(await call(f.owner,path+'/'+p.id+'/record')).period,change.period);
});
test('lost shop authority yields only independently permitted subtotal with no hidden funding or counts',async()=>{
 const f=await fixture();await f.paid();const second=await f.shop(20000),p=period([f.shopId,second]),input={clientKey:randomUUID(),baseRevision:0,period:p};ok(await call(f.owner,f.base+'/budget-periods','POST',input));assert.equal(ok(await call(f.owner,f.base+'/budget-periods/'+p.id)).remaining.maximumMinor,15000);
 const other=await actor(),link=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));other.id=ok(await call(other,'/v1/invites/redeem','POST',{token:link.token,intent:'join',adultAttestation:true,alias:'Other adult'})).memberId;await enroll(other,f.h);
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:second,kind:'shop.transferAuthority',base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:other.id}}));
 const partial=ok(await call(f.owner,f.base+'/budget-periods/'+p.id));assert.deepEqual(Object.keys(partial),['permitted']);assert.deepEqual(partial.permitted.shops.map(s=>s.shopId),[f.shopId]);assert.equal(partial.permitted.projectedCommitment.lowerMinor,10000);
 for(const secret of [second,p.title,'Future plan secret','50000','99999','hidden','remaining','reservations'])assert.equal(JSON.stringify(partial).includes(secret),false,secret);
 assert.deepEqual(ok(await call(f.owner,f.base+'/budget-history','POST',{shopIds:[f.shopId,second,randomUUID()]})),partial);
 assert.equal((await call(f.owner,f.base+'/budget-periods/'+p.id+'/record')).status,404);assert.equal((await call(f.owner,f.base+'/budget-periods','POST',input)).status,404);
 const replacement={clientKey:randomUUID(),baseRevision:1,period:{...p,shopIds:[f.shopId]}};
 assert.equal((await call(f.owner,f.base+'/budget-periods','POST',replacement)).status,404);
 assert.deepEqual(ok(await call(f.owner,f.base+'/budget-periods/'+p.id)),partial);
 const retire={clientKey:randomUUID(),sourceVersion:await f.version(),confirm:true};ok(await call(f.owner,f.base+`/shops/${f.shopId}/history-retire`,'POST',retire));assert.deepEqual(ok(await call(f.owner,f.base+'/budget-periods/'+p.id)).permitted.shops,[]);
});
test('price observations preserve pack/channel context and paid lapse never erases saved raw records',async()=>{
 const f=await fixture(),original=await f.paid(),o=observation(f.shopId);ok(await call(f.owner,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:o}));const web={...observation(f.shopId),channel:'retailerWebsite',mode:'delivery',price:{kind:'unknown',reason:'No reviewed price'}};ok(await call(f.owner,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:web}));const rows=ok(await call(f.owner,f.base+'/price-observations')).observations;assert.equal(rows.length,2);assert.deepEqual(rows.find(x=>x.id===o.id),o);assert.deepEqual(rows.find(x=>x.id===web.id),web);
 subscriptions.set(original,{...subscriptions.get(original),status:'expired',signedAt:Date.now()+1});assert.equal((await call(f.owner,f.base+'/price-observations')).data.error.code,'membership_inactive');assert.deepEqual(ok(await call(f.owner,f.base+'/price-observations/'+o.id)).observation,o);
 assert.equal((await call(f.owner,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:{...observation(f.shopId),authority:'imported owner'}})).status,422);
 await admin.query('DELETE FROM auth.sessions WHERE id=$1',[f.owner.session]);assert.equal((await call(f.owner,f.base+'/price-observations/'+o.id)).status,401);
});

test('named paid status never grants another adult budget authority and currency/credit links stay exact',async()=>{
 const f=await fixture();await f.paid();const other=await actor(),link=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));other.id=ok(await call(other,'/v1/invites/redeem','POST',{token:link.token,intent:'join',adultAttestation:true,alias:'Paid colleague'})).memberId;await enroll(other,f.h);
 const state=ok(await call(f.owner,f.base+'/entitlements'));ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:state.revision,userIDs:[f.owner.id,other.id]}));
 const empty=ok(await call(other,f.base+'/budget-history','POST',{shopIds:[f.shopId,randomUUID()]}));assert.deepEqual(empty.permitted.shops,[]);assert.equal(empty.permitted.postedNetMinor,0);
 assert.equal((await call(other,f.base+`/shops/${f.shopId}/financial-evidence`)).status,404);
 const badCredit=entry('postedCredit',100,{creditId:randomUUID(),chargeEvidenceKey:randomUUID()});assert.equal((await call(f.owner,f.base+`/shops/${f.shopId}/financial-evidence`,'POST',{clientKey:randomUUID(),sourceVersion:await f.version(),entry:badCredit})).status,422);
 assert.equal((await call(f.owner,f.base+`/shops/${f.shopId}/financial-evidence`,'POST',{clientKey:randomUUID(),sourceVersion:await f.version(),entry:{...entry('postedCharge',100),currency:'EUR'}})).status,422);
 assert.equal((await call(f.owner,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:{...observation(f.shopId),itemName:'🥣'.repeat(200)}})).status,422);
 await admin.query('DELETE FROM ritc.billing_seat WHERE household_id=$1 AND member_id=$2',[f.h,other.id]);assert.equal((await call(other,f.base+'/budget-history','POST',{shopIds:[]})).data.error.code,'membership_inactive');
});

test('history pagination retains submillisecond boundaries and rejects foreign source cursors',async()=>{
 const f=await fixture();await f.paid();await admin.query(`INSERT INTO ritc.financial_entry(household_id,shop_id,entry_id,evidence_key,actor_id,kind,amount_minor,occurred_at,source_text,created_at) SELECT $1,$2,gen_random_uuid(),gen_random_uuid(),$3,'postedCharge',1,now(),'Pagination fixture','2026-01-01 00:00:00.123456+00' FROM generate_series(1,51)`,[f.h,f.shopId,f.owner.id]);
 const path=f.base+'/shops/'+f.shopId+'/financial-evidence',a=ok(await call(f.owner,path)),b=ok(await call(f.owner,path+'?cursor='+a.nextCursor));assert.equal(a.entries.length,50);assert.equal(b.entries.length,1);assert.equal(new Set([...a.entries,...b.entries].map(e=>e.id)).size,51);assert.equal(b.nextCursor,null);assert.equal((await call(f.owner,path+'?cursor='+randomUUID())).status,404);
 const o=observation(f.shopId);await admin.query(`INSERT INTO ritc.price_observation(household_id,observation_id,shop_id,actor_id,record,observed_at) SELECT $1,id,$2,$3,jsonb_set($4::jsonb,'{id}',to_jsonb(id::text)),'2026-01-01 00:00:00.123456+00' FROM (SELECT gen_random_uuid() AS id FROM generate_series(1,101)) fixture`,[f.h,f.shopId,f.owner.id,o]);
 const c=ok(await call(f.owner,f.base+'/price-observations')),d=ok(await call(f.owner,f.base+'/price-observations?cursor='+c.nextCursor));assert.equal(c.observations.length,100);assert.equal(d.observations.length,1);assert.equal(new Set([...c.observations,...d.observations].map(e=>e.id)).size,101);assert.equal(d.nextCursor,null);assert.equal((await call(f.owner,f.base+'/price-observations?cursor='+randomUUID())).status,404);
});

test('explicit planner access and an active adult seat allow proposing an exact move without basket or budget access',async()=>{
 const f=await fixture(), base=f.base+'/shops/'+f.shopId, plan=base+'/meal-plan';
 const alex=await actor(),invite=ok(await call(f.owner,f.base+'/invites','POST',{kind:'adult_contributor'}));
 alex.id=ok(await call(alex,'/v1/invites/redeem','POST',{token:invite.token,intent:'join',adultAttestation:true,alias:'Alex'})).memberId;
 await enroll(alex,f.h);
 const initial=ok(await call(f.owner,base)), occurrenceId=randomUUID();
 const patch=(revision,mealEdit)=>({v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,kind:'shop.patch',
  base:{shopRevision:revision,authorityEpoch:1},body:{quote:initial.quote,lines:initial.lines,mealEdit}});
 const meal={title:'Thursday soup',kind:'dinner',portions:4,day:'2026-11-05',protected:false};
 ok(await call(f.owner,f.base+'/commands','POST',patch(1,{occurrenceId,baseMealRevision:null,meal})));
 await f.paid();const seats=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:seats.revision,userIDs:[f.owner.id,alex.id]}));
 assert.equal((await call(alex,plan)).status,404);
 const grant={authorityEpoch:1,grantRevision:0,plannerId:alex.id};
 ok(await call(f.owner,plan+'/planner','PUT',grant));
 ok(await call(f.owner,plan+'/planner','PUT',grant));
 assert.ok(ok(await call(alex,f.base+'/bootstrap')).capabilities.includes('meal_proposals'));
 const read=ok(await call(alex,plan));
 assert.deepEqual(read.adults,[]);assert.equal(read.meals[0].meal.day,meal.day);
 assert.equal(read.quote,undefined);assert.equal(read.lines,undefined);assert.equal((await call(alex,base)).status,404);
 const move={proposalId:randomUUID(),occurrenceId,day:'2026-11-08',shopRevision:2,authorityEpoch:1,grantRevision:1};
 ok(await call(alex,plan+'/proposals','POST',move));ok(await call(alex,plan+'/proposals','POST',move));
 assert.equal((await call(alex,plan+'/proposals','POST',{...move,day:'2026-11-09'})).status,409);
 const alternate={...move,proposalId:randomUUID(),day:'2026-11-10'};
 ok(await call(alex,plan+'/proposals','POST',alternate));
 const dismissal={proposalId:alternate.proposalId,shopRevision:2,authorityEpoch:1,grantRevision:1};
 assert.equal((await call(alex,plan+'/dismissals','POST',dismissal)).status,404);
 ok(await call(f.owner,plan+'/dismissals','POST',dismissal));
 ok(await call(f.owner,plan+'/dismissals','POST',dismissal));
 assert.equal(ok(await call(f.owner,plan)).proposals.length,1);
 assert.equal(ok(await call(f.owner,base)).shopRevision,2);
 const accepted=patch(2,{occurrenceId,baseMealRevision:2,meal:{...meal,day:move.day},proposalId:move.proposalId});
 assert.equal((await call(f.owner,f.base+'/commands','POST',patch(2,{...accepted.body.mealEdit,meal:{...meal,day:'2026-11-12'}}))).status,409);
 const receipt=ok(await call(f.owner,f.base+'/commands','POST',accepted));
 assert.equal(receipt.shopRevision,3);assert.deepEqual(ok(await call(f.owner,f.base+'/commands','POST',accepted)),receipt);
 assert.equal(ok(await call(alex,plan)).meals[0].meal.day,move.day);
 const current=ok(await call(f.owner,f.base+'/entitlements'));
 ok(await call(f.owner,f.base+'/billing/seats','PUT',{revision:current.revision,userIDs:[f.owner.id]}));
 assert.equal((await call(alex,plan)).data.error.code,'membership_inactive');
 ok(await call(f.owner,plan+'/planner','PUT',{...grant,grantRevision:1,plannerId:null}));
 assert.equal((await call(alex,plan+'/proposals','POST',move)).status,404);
 assert.equal(ok(await call(alex,f.base+'/bootstrap')).capabilities.includes('meal_proposals'),false);
});

if (process.env.RITC_TEST_NATIVE_WIRE === '1') {
 for(const paid of [false,true]) {
  test(`Swift household client records meals and price history over HTTPS and PostgreSQL (paid=${paid})`,async()=>{
   const {exerciseNativeClient}=await import('./native-wire.mjs');
   const f=await fixture(), second=await f.shop(), record=observation(f.shopId);
   if(paid) await f.paid();
   ok(await call(f.owner,f.base+'/price-observations','POST',{clientKey:randomUUID(),observation:record}));
   await exerciseNativeClient({service:server,owner:f.owner,householdId:f.h,shopId:f.shopId,secondShopId:second,observationId:record.id,paid});
  });
 }
}

test('reviewed private prices publish immutable scoped revisions without posting charges', async()=>{
 const f=await fixture(), base=f.base+'/price-observations', sourceId=randomUUID();
 const source={sourceId,revision:1,shopRevision:1,authorityEpoch:1};
 const original={...observation(f.shopId),evidenceKind:'paidReceipt',sourceRevision:source,variant:'Unsalted',price:{kind:'exact',minor:550}};
 const post=(actor,value)=>call(actor,base,'POST',{clientKey:randomUUID(),observation:value});
 const reader=await joinAdult(f);
 assert.equal((await post(reader,original)).status,404);
 assert.equal((await post(f.owner,{...original,sourceRevision:{...source,shopRevision:2}})).status,409);
 ok(await post(f.owner,original));
 assert.equal(ok(await post(f.owner,original)).observationId,original.id);
 assert.equal((await post(f.owner,{...original,price:{kind:'exact',minor:450}})).status,409);
 assert.deepEqual(ok(await call(f.owner,base+'/'+original.id)).observation,original);
 const corrected={...original,id:randomUUID(),sourceRevision:{...source,revision:2},price:{kind:'exact',minor:510}};
 ok(await post(f.owner,corrected));
 assert.equal((await post(f.owner,original)).status,409);
 const shelf={...observation(f.shopId),evidenceKind:'shelf'};
 ok(await post(f.owner,shelf));
 assert.equal((await call(f.owner,base)).status,403);
 await f.paid();
 const history=ok(await call(f.owner,base)).observations;
 assert.deepEqual(new Set(history.map(x=>x.id)),new Set([corrected.id,shelf.id]));
 assert.deepEqual(ok(await call(f.owner,base+'/'+original.id)).observation,original);
 const financial=ok(await call(f.owner,f.base+'/shops/'+f.shopId+'/financial-evidence'));
 assert.equal(financial.entries.length,0);
 ok(await call(f.owner,f.base+'/commands','POST',{v:1,replayWindow:f.owner.window,clientKey:randomUUID(),shopId:f.shopId,
  kind:'shop.transferAuthority',base:{shopRevision:1,authorityEpoch:1},body:{newShopperId:reader.id}}));
 assert.equal((await post(f.owner,corrected)).status,404);
 assert.equal((await post(reader,{...corrected,id:randomUUID(),sourceRevision:{...source,revision:3}})).status,409);
});

test('mixed-currency households keep price evidence, quotes and budget totals in the selected shop currency',async()=>{
 const f=await fixture(),headers={'X-Grocery-Currencies':'USD,MXN'};
 await f.paid();
 const usd=f.shopId,mxn=await f.shop(28_500,'MXN',headers);
 const get=(path,scoped=headers)=>call(f.owner,f.base+path,'GET',undefined,scoped);
 const post=(path,body,scoped=headers)=>call(f.owner,f.base+path,'POST',body,scoped);
 const shopPath='/shops/'+mxn,shop=ok(await get(shopPath));
 const patch=(currency,id=mxn)=>({
  v:1,kind:'shop.patch',shopId:id,replayWindow:f.owner.window,clientKey:randomUUID(),
  base:{shopRevision:1,authorityEpoch:1},body:{quote:{...shop.quote,currency},lines:shop.lines}
 });
 assert.equal(shop.quote.currency,'MXN');
 assert.equal((await get(shopPath,{})).data.error.code,'currency_unsupported');
 assert.equal((await post('/commands',patch('USD'))).data.error.code,'currency_mismatch');
 assert.equal((await post('/commands',patch('MXN',usd))).data.error.code,'currency_mismatch');
 const create={...patch('MXN'),kind:'shop.create',shopId:randomUUID(),base:{shopRevision:0,authorityEpoch:0}};
 assert.equal((await post('/commands',create,{})).data.error.code,'currency_unsupported');
 await assert.rejects(admin.query("UPDATE ritc.shop SET currency='USD',quote=jsonb_set(quote,'{currency}','\"USD\"') WHERE shop_id=$1",[mxn]),{code:'23514'});
 const other=await joinAdult(f);
 assert.equal((await call(other,f.base+shopPath,'GET',undefined,headers)).status,404);
 const request=ok(await call(other,f.base+'/commands','POST',{
  v:1,kind:'request.send',shopId:mxn,replayWindow:other.window,clientKey:randomUUID(),
  base:{shopRevision:0,authorityEpoch:0},body:{clientRequestId:randomUUID(),originalItem:'Tortillas',
   ownQuantity:'one pack',authoredAt:new Date().toISOString()}
 })).request;
 assert.equal(request.originalItem,'Tortillas');
 assert.equal('unitPriceMinor' in request,false);

 const observed={...observation(mxn),currency:'MXN'};
 assert.equal((await post('/price-observations',{clientKey:randomUUID(),observation:{...observed,currency:'USD'}})).data.error.code,'currency_mismatch');
 ok(await post('/price-observations',{clientKey:randomUUID(),observation:observed}));
 assert.deepEqual(ok(await get('/price-observations')).observations,[observed]);
 assert.deepEqual(ok(await get('/price-observations',{})).observations,[]);
 assert.equal((await get('/price-observations?cursor='+observed.id,{})).status,404);

 const path=shopPath+'/financial-evidence',sourceVersion=ok(await get(path)).sourceVersion;
 const charge=entry('postedCharge',12_345,{currency:'MXN'});
 const makeAppend=(entry,version=sourceVersion)=>({clientKey:randomUUID(),sourceVersion:version,entry});
 const wrong=await post(path,makeAppend({...charge,currency:'USD'}));
 assert.equal(wrong.data.error.code,'currency_mismatch');
 const input=makeAppend(charge),receipt=ok(await post(path,input));
 assert.deepEqual(ok(await post(path,input)),receipt);
 const credit=entry('postedCredit',345,{currency:'MXN',creditId:randomUUID(),chargeEvidenceKey:charge.evidenceKey});
 ok(await post(path,makeAppend(credit,receipt.sourceVersion)));
 await f.financial(entry('postedCharge',500),usd);
 const page=ok(await get(path));
 assert.equal(page.currency,'MXN');
 assert.deepEqual(page.entries.map(e=>[e.amountMinor,e.currency]),[[12_345,'MXN'],[345,'MXN']]);
 assert.equal(ok(await get(shopPath+'/records/history/v1')).record.financialEntries[0].currency,'MXN');
 assert.equal((await get(path,{})).data.error.code,'currency_unsupported');
 assert.equal((await call(other,f.base+path,'GET',undefined,headers)).status,404);
 ok(await post(shopPath+'/store-quotes/grants',{
  operationId:randomUUID(),shopRevision:1,authorityEpoch:1,grantRevision:0,adultId:other.id,enabled:true,targetRevision:0
 }));
 assert.equal(ok(await call(other,f.base+path,'GET',undefined,headers)).currency,'MXN');
 assert.equal((await call(other,f.base+path,'POST',makeAppend(charge),headers)).status,404);

 const option={label:'Market',store:'Store',branch:'Branch',mode:'pickup',source:'Entered by shopper',
  currency:'MXN',terms:'',slot:shop.quote.expiresAt,observedAt:shop.quote.observedAt,itemsMinor:28_500,
  checkoutMinor:28_500,allChargesIncluded:true,available:true,quantitiesMatched:true,singleStore:true,
  tripAlreadyPlanned:true,tripMinor:0,extraMinutes:0,eligibilityConfirmed:true,orderMinimum:{kind:'noneRequired'}};
 const pair=(second)=>({operationId:randomUUID(),shopRevision:1,authorityEpoch:1,grantRevision:0,options:{first:option,second}});
 const quotes=shopPath+'/store-quotes';
 assert.equal((await post(quotes+'/pairs',pair({...option,currency:'USD'}))).data.error.code,'currency_mismatch');
 ok(await post(quotes+'/pairs',pair({...option,checkoutMinor:29_000})));
 const quotePage=ok(await call(other,f.base+quotes,'GET',undefined,headers));
 assert.equal(quotePage.currency,'MXN');
 const ownQuotes=ok(await get(quotes));
 assert.equal(ownQuotes.pairs[0].comparison.cashDelta,500);
 assert.equal((await get(quotes,{})).data.error.code,'currency_unsupported');

 const query={shopIds:[usd,mxn]},usdSubtotal=ok(await post('/budget-history',query,{})).permitted;
 assert.equal(usdSubtotal.currency,'USD');
 assert.equal(usdSubtotal.postedNetMinor,500);
 assert.deepEqual(usdSubtotal.shops.map(s=>s.shopId),[usd]);
 const mxnSubtotal=ok(await post('/budget-history',{...query,currency:'MXN'})).permitted;
 assert.equal(mxnSubtotal.currency,'MXN');
 assert.equal(mxnSubtotal.postedNetMinor,12_000);
 assert.deepEqual(mxnSubtotal.projectedCommitment,{lowerMinor:28_500,upperMinor:28_500});
 assert.deepEqual(mxnSubtotal.shops.map(s=>s.shopId),[mxn]);
 assert.deepEqual(ok(await get('/shops?scope=history-owned')).shops.map(s=>s.currency).sort(),['MXN','USD']);
 assert.deepEqual(ok(await get('/shops?scope=history-owned',{})).shops.map(s=>s.shopId),[usd]);

 const mxnPeriod={...period([mxn]),currency:'MXN'};
 const save=(plan,baseRevision=0)=>({clientKey:randomUUID(),baseRevision,period:plan});
 assert.equal((await post('/budget-periods',save({...mxnPeriod,shopIds:[usd,mxn]}))).data.error.code,'currency_mismatch');
 ok(await post('/budget-periods',save(mxnPeriod)));
 const plan=ok(await get('/budget-periods/'+mxnPeriod.id));
 assert.equal(plan.period.currency,'MXN');
 assert.equal(plan.permitted.projectedCommitment.lowerMinor,28_500);
 assert.equal(plan.remaining.minimumMinor,16_500);
 assert.equal((await post('/budget-periods',save({...mxnPeriod,currency:'USD',shopIds:[]},1))).data.error.code,'currency_mismatch');
 assert.deepEqual(ok(await get('/budget-periods',{})).periods,[]);
});
