import {waitForIdle} from './fixtures/wait-for-idle.mjs';
import assert from 'node:assert/strict';
import test from 'node:test';
import {JSDOM} from 'jsdom';
import {IDBFactory} from 'fake-indexeddb';
import {API,ApiError,consumeInvitation,prepareProposal} from '../dist/api.js';
import {Outbox,scopeFor} from '../dist/outbox.js';
import {WebApp} from '../dist/app.js';

const session = () => ({authenticated:true,role:'contributor',household:{id:'household-a',label:'Family A'},memberId:'member-a',shopId:'shop-a',replayWindow:{id:'window-a',expiresAt:'2099-01-01T00:00:00Z'},csrf:'csrf-test',enrolled:true,queueConsent:false});
const own = () => ({requestId:'request-a',shopId:'shop-original',revision:1,originalItem:'No-salt frijoles',ownQuantity:'two 15 oz cans',authoredAt:'2026-01-01T12:00:00Z',receivedAt:'2026-01-01T12:00:01Z',route:'current',status:'pending',ownActionAllowed:true,clarification:null,followupTo:null});
const command = () => ({v:1,replayWindow:'window-a',clientKey:'stable-key',shopId:'shop-a',kind:'request.send',base:{shopRevision:0,authorityEpoch:0},body:{clientRequestId:'request-client',originalItem:'Beans',ownQuantity:null,authoredAt:'2026-01-01T12:00:00Z',route:'current'}});
const setup = async (api,language='en',outbox=new Outbox(new IDBFactory())) => {
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/invite'});
 Object.defineProperty(dom.window.navigator,'language',{value:language});
 const root=dom.window.document.getElementById('app');
 const app=new WebApp(root,api,outbox);await app.start();return {dom,root,app};
};
const click=(root,label)=>{const b=[...root.querySelectorAll('button')].find(b=>b.textContent===label);assert.ok(b,`button ${label}`);b.click();};
const type=(dom,id,value)=>{const input=dom.window.document.getElementById(id);assert.ok(input,id);input.value=value;input.dispatchEvent(new dom.window.Event('input',{bubbles:true}));};
const submit=(root,dom)=>root.querySelector('form').dispatchEvent(new dom.window.Event('submit',{cancelable:true,bubbles:true}));
const fakeAPI=(overrides={})=>({previewInvite:async()=>({householdLabel:'Inviting household',role:'adult_contributor'}),authState:async()=>({available:true,authenticated:true,csrf:'csrf-test'}),session:async()=>session(),requests:async()=>[],receivedProposals:async()=>({proposals:[],nextCursor:null}),command:async()=>{},logout:async()=>{},...overrides});

test('only a generation and its live expiry authorize storage in a decoded session',async()=>{
 const base={...session(),queueConsent:false,capabilities:['own_requests','request_queue_permission']};
 const grant=crypto.randomUUID(),until=new Date(Date.now()+3600000).toISOString();
 const parse=data=>new API(async()=>new Response(JSON.stringify(data),{status:200})).session();
 assert.equal((await parse({...base,queueConsent:true})).queueConsent,false); // Older or malformed flag alone.
 assert.equal((await parse({...base,requestQueueGrant:grant,requestQueueUntil:until})).queueConsent,true);
 assert.equal((await parse({...base,requestQueueGrant:grant,requestQueueUntil:'2000-01-01T00:00:00Z'})).queueConsent,false);
 await assert.rejects(parse({...base,requestQueueGrant:grant}));
 await assert.rejects(parse({...base,requestQueueGrant:'invalid',requestQueueUntil:until}));
 await assert.rejects(parse({...base,capabilities:[],requestQueueGrant:grant,requestQueueUntil:until}));
});

test('a protected pickup shows the next shop before sending and keeps the draft when the destination changes',async()=>{
 for(const initial of [true,false]){
  let nextOnly=initial;const sends=[];
  const api=fakeAPI({session:async()=>({...session(),nextShopOnly:nextOnly}),command:async(_,cmd)=>{sends.push(cmd);return {...own(),route:'next'};}});
  const {root,dom}=await setup(api);
  if(initial){assert.equal(root.querySelector('#route').value,'next');assert.ok(root.querySelector('#route').disabled);}
  type(dom,'item','Tortillas');submit(root,dom);nextOnly=true;
  if(!initial){
   submit(root,dom);await waitForIdle(root);
   assert.equal(sends.length,0);assert.match(root.querySelector('form').textContent,/Next shop/);
   assert.match(root.querySelector('form').textContent,/Tortillas/);
  }
  submit(root,dom);await waitForIdle(root);
  assert.equal(sends.length,1);assert.equal(sends[0].body.route,'next');
  assert.match(root.textContent,/Received by the household for the next shop/);dom.window.close();
 }
});

test('a contributor chooses the intended pickup when two are open and reviews the dated destination',async()=>{
 const choices=[{shopId:'first',createdAt:'2026-11-10T12:00:00Z',nextShopOnly:false},{shopId:'second',createdAt:'2026-11-12T16:00:00Z',nextShopOnly:true}];
 const sent=[];const {root,dom}=await setup(fakeAPI({session:async()=>({...session(),shopId:null,selectionRequired:true}),
  requestPickups:async()=>choices,command:async(_,cmd)=>{sent.push(cmd);return {...own(),shopId:cmd.shopId,route:cmd.body.route};}}));
 assert.doesNotMatch(root.textContent,/No pickup is accepting/);
 const picker=root.querySelector('#request-pickup');assert.ok(picker);assert.equal(picker.value,'');
 picker.value='second';picker.dispatchEvent(new dom.window.Event('change',{bubbles:true}));
 type(dom,'item','Tortillas');assert.equal(root.querySelector('#route').value,'next');
 submit(root,dom);assert.match(root.querySelector('form').textContent,/November 12/);
 submit(root,dom);await waitForIdle(root);
 assert.equal(sent.length,1);assert.equal(sent[0].shopId,'second');assert.equal(sent[0].body.route,'next');dom.window.close();
});

test('a queued request retains its original pickup and route when the contributor changes language and selects a different pickup', async t => {
 const pickups = ['first', 'second'].map((shopId, i) => ({shopId, createdAt: '2026-11-1' + i + 'T13:00:00Z', nextShopOnly: i === 1}));
 const attempts = [], received = [];
 const api = fakeAPI({
  session: async () => ({...session(), queueConsent:true, selectionRequired:true, shopId:null}),
  requestPickups: async () => pickups,
  requests: async () => received,
  command: async (_, cmd) => {
   attempts.push(cmd);
   if (attempts.length === 1) throw new ApiError('network', 0);
   const row = {...own(), originalItem:cmd.body.originalItem, shopId:cmd.shopId, route:cmd.body.route};
   received.push(row); return row;
  }
 });
 const {root, dom} = await setup(api); t.after(() => dom.window.close());
 const choose = (id, value) => {
  const input = root.querySelector('#' + id);
  input.value = value; input.dispatchEvent(new dom.window.Event('change', {bubbles:true}));
 };
 choose('request-pickup', 'second');
 root.querySelector('input[type=checkbox]').click();
 type(dom, 'item', 'Arroz'); submit(root,dom); submit(root,dom); await waitForIdle(root);
 choose('request-pickup', 'first'); choose('language', 'es');
 const pending = root.querySelector('section article');
 assert.match(pending.textContent, /Arroz/);
 assert.match(pending.textContent, /Solo para la próxima compra/);
 assert.match(pending.textContent, /Próxima compra/i);
 assert.doesNotMatch(pending.textContent, /Acepta solicitudes para este pedido|Recibida por el hogar/);
 click(pending, 'Reintentar'); await waitForIdle(root);
 assert.deepEqual(attempts[1], attempts[0]); assert.equal(attempts.length, 2);
 assert.equal(attempts[1].shopId, 'second');
 assert.match(root.querySelector('[role="status"]').textContent, /recibida por el hogar para la próxima compra/i);
 assert.match(root.textContent, /Pendiente de revisión por quien hace la compra/);
 assert.equal(root.querySelector('#request-pickup').value, 'first');
});

test('a scoped single-pickup review describes the shared destination without displaying its identifier', async () => {
 for (const [lang, expected] of [['en','The pickup shared with you'], ['es','El pedido compartido contigo']]) {
  const shopId = '66666666-1111-4111-8111-111111111111';
  const {root,dom} = await setup(fakeAPI({session:async()=>({...session(),shopId})}), lang);
  type(dom,'item','Apricots');submit(root,dom);
  assert.ok(root.querySelector('form').textContent.includes(expected));
  assert.doesNotMatch(root.textContent,/66666666/);
  dom.window.close();
 }
});

test('same-time pickups explain identical details and send only to the exact selected option', async () => {
 const choices=['11111111-1111-4111-8111-111111111111','11111111-2222-4222-8222-222222222222']
  .map(shopId=>({shopId,createdAt:'2026-11-10T12:00:00Z',nextShopOnly:false}));
 const sent=[];
 const {root,dom}=await setup(fakeAPI({session:async()=>({...session(),shopId:null,selectionRequired:true}),
  requestPickups:async()=>choices, command:async(_,cmd)=>{sent.push(cmd);return {...own(),shopId:cmd.shopId};}}));
 const picker=root.querySelector('#request-pickup');
 const labels=[...picker.options].slice(1).map(option=>option.textContent);
 assert.equal(new Set(labels).size,2);assert.doesNotMatch(labels.join(' '),/11111111/);
 assert.match(dom.window.document.getElementById(picker.getAttribute('aria-describedby')).textContent,/Some pickups have the same details/);
 picker.value=choices[1].shopId;picker.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Apricots');submit(root,dom);
 assert.match(root.querySelector('form').textContent,/Other pickups show these same details/);
 assert.doesNotMatch(root.querySelector('form').textContent,/Option [12]|11111111/);
 submit(root,dom);await waitForIdle(root);
 assert.deepEqual(sent.map(command=>command.shopId),[choices[1].shopId]);
 dom.window.close();
});

test('a pickup closing during review keeps the draft and requires explicit review of the remaining destination', async()=>{
 for(const action of ['send','refresh']){
  let active={...session(),shopId:null,selectionRequired:true};
  const sent=[];
  const pickups=['first','second'].map(shopId=>({shopId,nextShopOnly:false,createdAt:'2026-11-10T12:00:00Z'}));
  const {root,dom}=await setup(fakeAPI({session:async()=>active,requestPickups:async()=>pickups.filter(p=>active.selectionRequired || p.shopId===active.shopId),
   command:async(_,cmd)=>{sent.push(cmd);return {...own(),shopId:cmd.shopId};}}));
  const picker=root.querySelector('#request-pickup');
  picker.value='second';picker.dispatchEvent(new dom.window.Event('change'));
  type(dom,'item','Brown rice');submit(root,dom);
  active={...active,shopId:'first',selectionRequired:false};
  if(action==='send')submit(root,dom);else click(root,'Refresh');
  await waitForIdle(root);
  assert.equal(sent.length,0);
  assert.equal(root.querySelector('#item').value,'Brown rice');
  assert.match(root.textContent,/Available pickups changed/);
  submit(root,dom);assert.match(root.querySelector('form').textContent,/Accepting this pickup · Created.*November 10/);
  submit(root,dom);await waitForIdle(root);
  assert.deepEqual(sent.map(c=>c.shopId),['first']);dom.window.close();
 }
});

test('a second pickup opening during review preserves the draft and asks for a destination', async () => {
  for (const action of ['send', 'refresh']) {
    let active = {...session(), shopId: 'first', selectionRequired: false};
    const pickups = ['first', 'second'].map(shopId => ({shopId, nextShopOnly: false, createdAt: '2026-11-10T12:00:00Z'}));
    const sent = [];
    const {root, dom} = await setup(fakeAPI({
      session: async () => active,
      requestPickups: async () => pickups,
      command: async (_, cmd) => { sent.push(cmd); return {...own(), shopId: cmd.shopId}; }
    }));
    type(dom, 'item', 'Corn tortillas');
    type(dom, 'amount', 'one pack');
    submit(root, dom);
    active = {...active, shopId: null, selectionRequired: true};
    if (action === 'send') submit(root, dom);
    else click(root, 'Refresh');
    await waitForIdle(root);
    assert.equal(sent.length, 0);
    const picker = root.querySelector('#request-pickup');
    assert.ok(picker, 'same contributor should see the open pickups');
    assert.equal(picker.value, '');
    picker.value = 'second';
    picker.dispatchEvent(new dom.window.Event('change'));
    assert.equal(root.querySelector('#item').value, 'Corn tortillas');
    assert.equal(root.querySelector('#amount').value, 'one pack');
    submit(root, dom);
    assert.match(root.querySelector('form').textContent, /Accepting this pickup · Created/);
    submit(root, dom);
    await waitForIdle(root);
    assert.deepEqual(sent.map(command => command.shopId), ['second']);
    dom.window.close();
  }
});

test('refresh after a reviewed pickup disappears offers the remaining choices', async()=>{
 let shops=['first','second','third'];
 const {root,dom}=await setup(fakeAPI({session:async()=>({...session(),shopId:null,selectionRequired:true}),
  requestPickups:async()=>shops.map(shopId=>({shopId,nextShopOnly:false,createdAt:'2026-11-10T12:00:00Z'}))}));
 const choose=value=>{const picker=root.querySelector('#request-pickup');picker.value=value;picker.dispatchEvent(new dom.window.Event('change'));};
 choose('first');type(dom,'item','Carrots');submit(root,dom);
 shops=['second','third'];click(root,'Refresh');await waitForIdle(root);
 assert.equal(root.querySelector('#request-pickup').value,'');
 assert.equal(root.querySelector('form'),null);choose('third');
 assert.equal(root.querySelector('#item').value,'Carrots');dom.window.close();
});

test('queue opt-in and opt-out validate the raw scoped bootstrap acknowledgment', async()=>{
 const current=session(),grant=crypto.randomUUID(),until=new Date(Date.now()+3600000).toISOString();
 const base={household:current.household,memberId:current.memberId,capabilities:['request_queue_permission'],queueConsent:false};
 const active={...base,requestQueueGrant:grant,requestQueueUntil:until};
 const change=(enabled,data)=>new API(async(path,init)=>{
   assert.equal(path,'/v1/households/household-a/devices/current/request-queue');
   assert.equal(init.method,'PUT');assert.deepEqual(JSON.parse(init.body),{enabled});
   return Response.json(data);
 }).setRequestQueue(current,enabled);
 await change(true,active);await change(false,base);
 for(const bad of [base,{...base,queueConsent:true},{...active,memberId:'member-b'},{...active,household:{id:'other'}},
   {...active,requestQueueUntil:undefined},{...active,requestQueueUntil:'2000-01-01T00:00:00Z'},{...active,capabilities:[]}]){
   await assert.rejects(change(true,bad));
 }
 await assert.rejects(change(false,active));
});

test('Requests honors the public page language and keeps later selections on reload', async () => {
  for (const [query, expected] of [['?lang=es', 'es'], ['?lang=en', 'en'], ['?lang=other', 'en'], ['', 'en']]) {
    const dom = new JSDOM('<div id="app"></div>', {url: 'https://food.example/requests' + query});
    Object.defineProperty(dom.window.navigator, 'language', {value: 'en-US'});
    const root = dom.window.document.getElementById('app');
    const api = {session: async () => session(), ownRequests: async () => []};
    const start = () => new WebApp(root, api, new Outbox(new IDBFactory())).start();
    await start();
    const select = root.querySelector('#language');
    assert.equal(select.value, expected);
    const next = expected === 'es' ? 'en' : 'es';
    select.value = next;
    select.dispatchEvent(new dom.window.Event('change'));
    assert.equal(dom.window.location.search, '?lang=' + next);
    assert.equal(dom.window.document.activeElement.id, 'language');
    await start();
    assert.equal(dom.window.document.documentElement.lang, next);
    assert.equal(root.querySelector('#language').value, next);
    dom.window.close();
  }
});

test('invitation secrets leave URL before a request and never enter storage',()=>{
 const dom=new JSDOM('',{url:'https://food.example/invite?token=query-secret#token=fragment-secret'});
 assert.equal(consumeInvitation(dom.window.location,dom.window.history),'fragment-secret');
 assert.equal(dom.window.location.href,'https://food.example/invite');
 assert.equal(dom.window.localStorage.length,0);
});

test('shared code-entry links prompt enrolled adults before joining or changing views',async t=>{
 for(const path of ['/invite','/view/']){
  const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example'+path+'?enterCode=1&lang=es'});
  t.after(()=>dom.window.close());
  const root=dom.window.document.getElementById('app');
  const token=consumeInvitation(dom.window.location,dom.window.history);
  assert.equal(dom.window.location.search,'?lang=es');
  const api=fakeAPI({redeem:async()=>assert.fail('Opening the link cannot join a household')});
  await new WebApp(root,api,new Outbox(new IDBFactory()),token).start();
  assert.ok(root.querySelector('#invitation'));assert.ok(root.querySelector('#adult-attestation'));
  assert.equal(root.querySelector('#item'),null);
  assert.doesNotMatch(root.textContent,/Family A/);
 }
});

test('companion links accept the trailing slashes served by the host',async(t)=>{
 for(const path of ['/requests/','/invite/','/view/']){
  const dom=new JSDOM('<div id="app"></div>',{url:`https://food.example${path}`});
  t.after(()=>dom.window.close());
  const root=dom.window.document.getElementById('app');
  let reads=0;
  const api=fakeAPI({session:async()=>{reads++;return session();}});
  await new WebApp(root,api,new Outbox(new IDBFactory())).start();
  assert.equal(reads,1,path);
  assert.match(root.querySelector('h1').textContent,/Ask the shopper/,path);
 }
});

test('API is same-origin, no-store, CSRF protected; own projection discards private keys',async()=>{
 const calls=[];const api=new API(async(path,options)=>{calls.push({path,options});return new Response(JSON.stringify(path.endsWith('/mine')?{requests:[{...own(),budgetMinor:3800,otherAuthors:['private']}],nextCursor:null}:{operationId:'op-a',kind:'request.send',request:{...own(),shopId:'shop-a'}}),{status:200});});
 const rows=await api.requests(session());assert.equal('budgetMinor' in rows[0],false);assert.equal('otherAuthors' in rows[0],false);
 await api.command(session(),command());const c=calls[1];assert.equal(c.options.credentials,'same-origin');assert.equal(c.options.cache,'no-store');assert.equal(c.options.headers['X-CSRF-Token'],'csrf-test');assert.equal(c.options.headers.Authorization,undefined);
});

test('server errors never become successful receipts',async()=>{
 const api=new API(async()=>new Response(JSON.stringify({error:{code:'access_ended'}}),{status:403}));
 await assert.rejects(api.command(session(),command()),e=>e instanceof ApiError&&e.status===403);
});

test('outbox requires enrollment, server permission, and explicit local consent',async()=>{
 const outbox=new Outbox(new IDBFactory());const s=session();const p={id:'stable-key',scope:scopeFor(s),command:command(),createdAt:'2026-01-01'};
 await assert.rejects(outbox.put(p,s,true));s.queueConsent=true;
 await assert.rejects(outbox.put(p,s,false));await outbox.put(p,s,true);
 assert.equal((await outbox.list(scopeFor(s))).length,1);assert.equal((await outbox.list('other/person')).length,0);
 await outbox.clear();assert.equal((await outbox.list(scopeFor(s))).length,0);
});

test('Spanish request review preserves original food names and unknown quantity',async()=>{
 const sent=[];const {root,dom}=await setup(fakeAPI({command:async(s,c)=>sent.push(c)}),'es-US');
 assert.match(root.textContent,/Pedir a quien hace la compra/);type(dom,'item','No-salt frijoles');submit(root,dom);
 assert.match(root.textContent,/No-salt frijoles/);assert.match(root.textContent,/Cantidad sin confirmar/);
 submit(root,dom);await waitForIdle(root);assert.equal(sent.length,1);assert.equal(sent[0].body.originalItem,'No-salt frijoles');assert.equal(sent[0].body.ownQuantity,null);assert.match(root.textContent,/Recibida por el hogar/);
});

test('offline unconsented send is not saved and retry preserves operation key',async()=>{
 const sent=[];const {root,dom}=await setup(fakeAPI({command:async(s,c)=>{sent.push(c);throw new ApiError('network',0);}}));
 type(dom,'item','Milk');submit(root,dom);submit(root,dom);await waitForIdle(root);assert.match(root.textContent,/Not saved/);assert.match(root.textContent,/Milk/);
 submit(root,dom);await waitForIdle(root);assert.equal(sent.length,2);assert.equal(sent[0].clientKey,sent[1].clientKey);assert.doesNotMatch(root.textContent,/Received by the household/);
});

test('a pickup choice change keeps an unconfirmed request bound to its reviewed pickup', async t => {
  for (const queued of [false, true]) {
    for (const refresh of [false, true]) {
      const first = 'original', other = 'new-shop';
      const pickups = [first, other].map(shopId => ({shopId, nextShopOnly: false, createdAt: '2026-11-10T12:00:00Z'}));
      let active = {...session(), shopId: null, selectionRequired: true, queueConsent: queued};
      const attempts = [];
      const {root, dom} = await setup(fakeAPI({
        session: async () => active,
        requestPickups: async () => pickups.filter(p=>active.selectionRequired || p.shopId===active.shopId),
        command: async (_, cmd) => {
          attempts.push(structuredClone(cmd));
          if (attempts.length === 1) throw new ApiError('network', 0);
          return {...own(), shopId: cmd.shopId};
        }
      }));
      t.after(() => dom.window.close());
      const picker = root.querySelector('#request-pickup');
      picker.value = first;
      picker.dispatchEvent(new dom.window.Event('change'));
      if (queued) root.querySelector('input[type=checkbox]').click();
      type(dom, 'item', 'Cereal');
      submit(root, dom); submit(root, dom); await waitForIdle(root);
      assert.equal(attempts.length, 1);
      active = {...active, selectionRequired: false, shopId: other};
      if (refresh) { click(root, 'Refresh'); await waitForIdle(root); }
      if (queued) click(root, 'Retry');
      else {
        if (refresh) assert.match(root.querySelector('form').textContent, /Specific pickup details are unavailable here/);
        submit(root, dom);
      }
      await waitForIdle(root);
      assert.deepEqual(attempts.map(c => c.shopId), [first, first]);
      assert.deepEqual(attempts[1], attempts[0]);
      assert.match(root.textContent, /Received by the household/);
    }
  }
});

test('changed pickup choices never carry an unconfirmed request to a different contributor', async t => {
  for (const queued of [false, true]) {
    let active = {...session(), queueConsent: queued};
    let attempts = 0;
    const {root,dom} = await setup(fakeAPI({
      session: async () => active,
      command: async () => { attempts++; throw new ApiError('network', 0); }
    }));
    t.after(() => dom.window.close());
    if (queued) root.querySelector('input[type=checkbox]').click();
    type(dom, 'item', 'Private shopping request');
    submit(root, dom); submit(root, dom); await waitForIdle(root);
    active = {...active, memberId:'another-member', selectionRequired:true, shopId:null};
    if (queued) click(root, 'Retry');
    else submit(root, dom);
    await waitForIdle(root);
    assert.equal(attempts, 1);
    assert.doesNotMatch(root.textContent, /Private shopping request/);
    assert.match(root.textContent, /Access has ended/);
  }
});

test('explicitly consented disconnected request is durably queued, never labeled received',async()=>{
 const s={...session(),queueConsent:true};const {app,root,dom}=await setup(fakeAPI({session:async()=>s,command:async()=>{throw new ApiError('network',0);}}));
 const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Rice');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Saved on this browser. Receipt unconfirmed./);assert.doesNotMatch(root.textContent,/Received by the household/);
 const copy = [...root.querySelectorAll('form button')].find(button => button.textContent === 'Copy your text');
 assert.ok(copy.closest('[hidden]'));
 app.suspendForHistory();
 assert.doesNotMatch(root.textContent,/Saved on this browser. Receipt unconfirmed.|Rice|Family A/);
 app.resumeFromHistory();await waitForIdle(root);
 assert.match(root.textContent,/Saved on this browser. Receipt unconfirmed./);
 assert.match(root.textContent,/Rice/);
});

test('a request reviewed after disconnect survives reload and retries only after fresh authorization',async()=>{
 const s={...session(),queueConsent:true},outbox=new Outbox(new IDBFactory()),sent=[];
 let connected=true;
 const api=fakeAPI({session:async()=>{
  if(!connected)throw new ApiError('network',0);
  return s;
 },command:async(_session,body)=>{assert.equal(connected,true);sent.push(body);}});
 const {root,dom}=await setup(api,'en',outbox);
 connected=false;
 const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Rice');submit(root,dom);submit(root,dom);await waitForIdle(root);
 const [pending]=await outbox.list(scopeFor(s));
 assert.equal(pending?.command.body.originalItem,'Rice');
 assert.match(root.textContent,/Saved on this browser. Receipt unconfirmed./);
 assert.doesNotMatch(root.textContent,/Received by the household/);
 assert.equal(sent.length,0);

 const reloaded=await setup(api,'en',outbox);
 assert.doesNotMatch(reloaded.root.textContent,/Rice/);
 connected=true;await reloaded.app.start();
 assert.match(reloaded.root.textContent,/Rice/);
 assert.equal(sent.length,0);
 click(reloaded.root,'Retry');await waitForIdle(reloaded.root);
 assert.deepEqual(sent,[pending.command]);
 assert.deepEqual(await outbox.list(scopeFor(s)),[]);
 assert.match(reloaded.root.textContent,/Received by the household/);
});

test('offline queueing still requires consent and an unexpired replay window',async()=>{
 for(const {consented,expiresAt} of [
  {consented:false,expiresAt:'2099-01-01T00:00:00Z'},
  {consented:true,expiresAt:'2000-01-01T00:00:00Z'},
 ]){
  const s={...session(),queueConsent:true,replayWindow:{id:'window-a',expiresAt}};
  const outbox=new Outbox(new IDBFactory());
  let connected=true;
  const {root,dom}=await setup(fakeAPI({session:async()=>{
   if(!connected)throw new ApiError('network',0);
   return s;
  },command:async()=>assert.fail('No offline request should be sent')}),'en',outbox);
  connected=false;
  const consent=root.querySelector('input[type=checkbox]');consent.checked=consented;consent.dispatchEvent(new dom.window.Event('change'));
  type(dom,'item','Rice');submit(root,dom);submit(root,dom);await waitForIdle(root);
  assert.deepEqual(await outbox.list(scopeFor(s)),[]);
  assert.match(root.textContent,/Rice/);
  assert.doesNotMatch(root.textContent,/Saved on this browser. Receipt unconfirmed.|Received by the household/);
 }
});

test('refresh hides the previous member as soon as the server reports a different or ended session',async()=>{
 for(const next of [null,{...session(),memberId:'member-b'}]){
  let current=session(),observed;
  const outbox=new Outbox(new IDBFactory());
  const {root,app}=await setup(fakeAPI({
   session:async()=>current,
   requests:async()=>current?.memberId==='member-a'?[own()]:[],
   authState:async()=>{observed=root.textContent;return {authenticated:false,available:true};}
  }),'en',outbox);
  assert.match(root.textContent,/No-salt frijoles/);
  outbox.retainScope=async()=>{observed=root.textContent;};
  current=next;await app.start();
  assert.equal(typeof observed,'string');
  assert.doesNotMatch(observed,/No-salt frijoles/);
  assert.doesNotMatch(root.textContent,/No-salt frijoles/);
 }
});

test('a command refusal hides private content even if the saved outbox cannot be removed',async()=>{
 for(const status of [401,403]){
  const outbox=new Outbox(new IDBFactory());
  const s={...session(),queueConsent:true};
  let duringRecovery,puts=0;
  const put=outbox.put.bind(outbox);
  outbox.put=async(...args)=>{await put(...args);puts++;};
  outbox.remove=async()=>{throw new DOMException('Storage denied','SecurityError');};
  const api=fakeAPI({
   session:async()=>s,
   command:async()=>{throw new ApiError(status===403?'access_ended':'session_needed',status);},
   authState:async()=>{duringRecovery=root.textContent;return {authenticated:false,available:true};}
  });
  const {root,dom}=await setup(api,'en',outbox);
  outbox.clearScope=async()=>{duringRecovery=root.textContent;throw new DOMException('Storage denied','SecurityError');};
  root.querySelector('input[type=checkbox]').click();
  type(dom,'item','Private test wording');submit(root,dom);submit(root,dom);await waitForIdle(root);
  assert.equal(puts,1);
  assert.doesNotMatch(root.textContent,/Private test wording|Ask the shopper/);
  assert.equal(typeof duringRecovery,'string');
  assert.doesNotMatch(duringRecovery,/Private test wording|Ask the shopper/);
  assert.match(root.textContent,status===403?/Access has ended.*Clear site data/:/Sign in again/);
 }
});

test('an explicit access refusal cannot queue against the earlier session',async()=>{
 const s={...session(),queueConsent:true},outbox=new Outbox(new IDBFactory());
 let revoked=false;
 const {root,dom}=await setup(fakeAPI({session:async()=>{
  if(revoked)throw new ApiError('access_ended',403);
  return s;
 },command:async()=>assert.fail('A revoked request must never be sent')}),'en',outbox);
 const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Private draft');submit(root,dom);revoked=true;submit(root,dom);await waitForIdle(root);
 assert.deepEqual(await outbox.list(scopeFor(s)),[]);
 assert.doesNotMatch(root.textContent,/Private draft|Saved on this browser. Receipt unconfirmed./);
 assert.match(root.textContent,/Access has ended/);
});

test('authorized Refresh clears an old mutation access denial without discarding storage warnings',async t=>{
 for(const storageClearFails of [false,true]){
  const original={...session(),queueConsent:true},outbox=new Outbox(new IDBFactory());
  let current=original,connected=true,commands=0;
  const {root,dom}=await setup(fakeAPI({
   session:async()=>{if(!connected)throw new ApiError('network',0);return current;},
   command:async()=>{commands++;assert.fail('A previous actor request must never be delivered');},
   authState:async()=>({available:false,authenticated:false})
  }),'en',outbox);
  t.after(()=>dom.window.close());
  root.querySelector('input[type=checkbox]').click();
  type(dom,'item','Previous actor private request');submit(root,dom);
  connected=false;submit(root,dom);await waitForIdle(root);
  assert.equal((await outbox.list(scopeFor(original))).length,1);
  current={...original,memberId:'member-b'};connected=true;
  const otherTab={id:'stable-key',scope:scopeFor(current),command:command(),createdAt:'2026-01-01T12:00:00Z'};
  await outbox.put(otherTab,current,true);
  if(storageClearFails)outbox.clearScope=async()=>{throw new DOMException('Storage denied','SecurityError');};
  click(root,'Retry');await waitForIdle(root);
  assert.match(root.textContent,/Access has ended/);
  assert.doesNotMatch(root.textContent,/Previous actor private request|Ask the shopper/);
  if(!storageClearFails)assert.deepEqual(await outbox.list(scopeFor(original)),[]);
  assert.deepEqual(await outbox.list(scopeFor(current)),[otherTab]);

  current=null;click(root,'Refresh');await waitForIdle(root);
  assert.match(root.textContent,/Access has ended/,'Anonymous refresh must not dismiss the denial');
  assert.equal(root.querySelector('#item'),null);
  current={...original,memberId:'member-b'};click(root,'Refresh');await waitForIdle(root);
  assert.ok(root.querySelector('#item'),'The newly authorized contributor can draft their own request');
  assert.doesNotMatch(root.textContent,/Previous actor private request/);
  if(storageClearFails)assert.match(root.textContent,/Access has ended.*Clear site data/);
  else assert.doesNotMatch(root.textContent,/Access has ended/,'Successful authenticated refresh must remove the stale denial');
  assert.equal(commands,0);
 }
});

test('an unsent request explains its lifetime and copies only explicitly in edit and review', async t => {
 for (const [language, copy, hint] of [
  ['en', 'Copy your text', 'A new or reloaded page starts blank.'],
  ['es', 'Copiar tu texto', 'Si la recargas o abres otra, el formulario estará vacío.']
 ]) {
  const writes = [], sends = [];
  const api = fakeAPI({command: async (_, command) => { sends.push(command); }});
  const outbox = new Outbox(new IDBFactory());
  const {root, dom} = await setup(api, language, outbox);
  t.after(() => dom.window.close());
  Object.defineProperty(dom.window.navigator, 'clipboard', {value: {writeText: async text => { writes.push(text); }}});
  const copyOptions = () => [...root.querySelectorAll('form button')].find(button => button.textContent === copy).parentElement;
  assert.ok(copyOptions().hidden);
  type(dom, 'item', 'Rolled oats');
  assert.equal(copyOptions().hidden, false);
  assert.ok(copyOptions().textContent.includes(hint));
  type(dom, 'amount', '400 g');
  assert.deepEqual(writes, []);
  click(root, copy); await waitForIdle(root);
  assert.deepEqual(writes, ['Rolled oats\n400 g']);
  type(dom, 'amount', '500 g');
  submit(root, dom);
  assert.equal(copyOptions().hidden, false);
  assert.ok(copyOptions().textContent.includes(hint));
  assert.equal(writes.length, 1);
  click(root, copy); await waitForIdle(root);
  assert.deepEqual(writes, ['Rolled oats\n400 g', 'Rolled oats\n500 g']);
  dom.window.navigator.clipboard.writeText = async () => { throw new Error('Clipboard unavailable'); };
  click(root, copy); await waitForIdle(root);
  assert.match(root.querySelector('[role=status]').textContent, language === 'en' ? /copy them manually/ : /cópialos manualmente/);
  assert.deepEqual(sends, []);
  assert.deepEqual(await outbox.list(scopeFor(session())), []);
  const fresh = await setup(api, language, outbox);
  t.after(() => fresh.dom.window.close());
  assert.equal(fresh.root.querySelector('#item').value, '');
  assert.equal(fresh.root.querySelector('#amount').value, '');
 }
});

test('request review focuses its heading and returns the keyboard to the saved draft', async t => {
 const {root,dom} = await setup(fakeAPI());
 t.after(() => dom.window.close());
 type(dom,'item','Rolled oats');
 type(dom,'amount','1 bag');
 submit(root,dom);
 assert.equal(root.ownerDocument.activeElement,root.querySelector('form h2'));
 click(root,'Back to edit');
 const item = root.querySelector('#item');
 assert.equal(root.ownerDocument.activeElement,item);
 assert.equal(item.value,'Rolled oats');
 assert.equal(root.querySelector('#amount').value,'1 bag');
});

test('pending edit carries request revision; withdrawal requires confirmation',async()=>{
 let rows=[own()];const sent=[];const {root,dom}=await setup(fakeAPI({requests:async()=>rows,command:async(s,c)=>{sent.push(c);}}));
 click(root,'Edit');type(dom,'amount','three cans');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.equal(sent[0].kind,'request.edit');assert.equal(sent[0].base.requestRevision,1);assert.equal(sent[0].shopId,'shop-original');assert.equal(sent[0].body.ownQuantity,'three cans');
 click(root,'Withdraw');assert.equal(sent.length,1);click(root,'Confirm withdrawal');await waitForIdle(root);assert.equal(sent[1].kind,'request.withdraw');
});

test('withdrawal confirmation names the grocery and returns keyboard focus to its own row', async t => {
 const first = own(), second = {...first, requestId: 'second-request', originalItem: 'Oats'};
 let rows = [first, second], sent = 0;
 const {root, dom} = await setup(fakeAPI({
  requests: async () => rows,
  command: async () => {
   sent++;
   const received = {...second, ownActionAllowed: false, status: 'withdrawn', revision: 2};
   rows = [first, received]; return received;
  }
 }));
 t.after(() => dom.window.close());
 const document = root.ownerDocument;
 const trigger = () => document.getElementById('withdraw-' + second.requestId);
 trigger().click();
 const group = root.querySelector('#withdraw-confirmation');
 assert.equal(document.activeElement, group);
 assert.equal(group.getAttribute('aria-labelledby').split(' ').map(id => document.getElementById(id).textContent).join(' '), 'Withdraw this pending request? Oats');
 group.dispatchEvent(new dom.window.KeyboardEvent('keydown', {key: 'Escape', bubbles: true}));
 assert.equal(document.activeElement, trigger());
 trigger().click(); click(root, 'Cancel');
 assert.equal(document.activeElement, trigger());
 assert.equal(sent, 0);
 trigger().click(); click(root, 'Confirm withdrawal'); await waitForIdle(root);
 assert.equal(document.activeElement.textContent, 'Oats · Withdrawn');
 assert.equal(sent, 1);
});

for (const action of ['Edit', 'Follow up']) {
 test(`opening ${action} lets the contributor keep their current draft before replacing it`, async t => {
  const row = action === 'Edit' ? own() : {...own(), status: 'deferred', ownActionAllowed: false, route: 'next'};
  const commands = [];
  const {root, dom} = await setup(fakeAPI({
   requests: async () => [row],
   command: async (_, command) => { commands.push(command); return row; }
  }));
  t.after(() => dom.window.close());
  type(dom, 'item', 'Oats');
  type(dom, 'amount', 'two packs');
  let replace = false;
  const prompt = t.mock.method(dom.window, 'confirm', () => replace);
  const openRequest = () => click(root.querySelector('article[data-request-id]'), action);
  openRequest();
  assert.equal(root.querySelector('#item').value, 'Oats');
  assert.equal(root.querySelector('#amount').value, 'two packs');
  submit(root, dom);
  openRequest();
  assert.match(root.querySelector('form').textContent, /Review before sending.*Oats.*two packs/);
  replace = true;
  openRequest();
  assert.equal(prompt.mock.calls.length, 3);
  assert.equal(root.querySelector('#item').value, row.originalItem);
  assert.equal(root.querySelector('#amount').value, row.ownQuantity);
  assert.equal(root.ownerDocument.activeElement.id, 'item');
  assert.equal(commands.length, 0);
  submit(root, dom);
  submit(root, dom);
  await waitForIdle(root);
  assert.equal(commands.length, 1);
  assert.equal(commands[0].kind, action === 'Edit' ? 'request.edit' : 'request.send');
  assert.equal(commands[0].body.requestId ?? commands[0].body.followupTo, row.requestId);
  assert.equal(commands[0].shopId, row.shopId);
 });
}

for (const action of ['send', 'edit', 'withdraw']) for (const [failure, status] of [['disconnected', 0], ['rate-limited', 429]]) {
 test(`a confirmed ${action} receipt survives a ${failure} refresh`, async t => {
  const original = own();
  let confirmed;
  let writes = 0;
  const {root, dom} = await setup(fakeAPI({
   requests: async () => {
    if (confirmed) throw new ApiError(failure, status);
    return action === 'send' ? [] : [original];
   },
   command: async (_, command) => {
    writes++;
    confirmed = {...original, shopId: command.shopId, revision: 2,
     originalItem: command.body.originalItem ?? original.originalItem,
     status: action === 'withdraw' ? 'withdrawn' : 'pending',
     ownActionAllowed: action !== 'withdraw'};
    return confirmed;
   }
  }));
  t.after(() => dom.window.close());
  if (action === 'withdraw') {
   click(root, 'Withdraw');
   click(root, 'Confirm withdrawal');
  } else {
   if (action === 'edit') click(root, 'Edit');
   type(dom, 'item', 'Two bags of rice');
   submit(root, dom);
   submit(root, dom);
  }
  await waitForIdle(root);
  assert.equal(writes, 1);
  assert.match(root.querySelector('[role="status"]').textContent, action === 'withdraw' ? /Withdrawn/ : /Received by the household/);
  const card = root.querySelector('article[data-request-id]');
  assert.equal(card?.querySelector('h3')?.textContent, confirmed.originalItem + (action === 'withdraw' ? ' · Withdrawn' : ''));
  if (action === 'withdraw') {
   assert.match(card.textContent, /Withdrawn/);
   assert.equal(card.querySelector('button'), null);
  }
 });
}

test('withdrawal confirmation belongs to the reviewed revision after a refresh',async()=>{
 let row=own();const commands=[];
 const {root}=await setup(fakeAPI({requests:async()=>[row],command:async(_,command)=>{commands.push(command);return row;}}));
 click(root,'Withdraw');
 row={...row,revision:2,ownQuantity:'four cans'};
 click(root,'Refresh');await waitForIdle(root);
 assert.doesNotMatch(root.textContent,/Confirm withdrawal/);
 assert.match(root.textContent,/four cans/);
 click(root,'Withdraw');click(root,'Confirm withdrawal');await waitForIdle(root);
 assert.deepEqual(commands.map(c=>c.base.requestRevision),[2]);
});

test('a shopper decision during withdrawal refreshes status and retires the rejected action',async()=>{
 let row=own();const commands=[];
 const {root}=await setup(fakeAPI({requests:async()=>[row],command:async(_,command)=>{
  commands.push(command);row={...row,revision:2,route:'next',status:'deferred',ownActionAllowed:false};
  throw new ApiError('followup_required',409);
 }}));
 click(root,'Withdraw');click(root,'Confirm withdrawal');await waitForIdle(root);
 assert.match(root.textContent,/Saved for next shop/);assert.match(root.textContent,/Follow up/);
 assert.doesNotMatch(root.textContent,/Confirm withdrawal/);assert.equal(commands.length,1);
});

test('a received follow-up names only a parent still present in the contributor’s current requests', async () => {
 for (const [language, prefix, fallback] of [
  ['en','Follow-up to · ','Follow-up to an earlier request'],
  ['es','Aclaración de · ','Aclaración de una solicitud anterior']
 ]) {
  const parent = {...own(), originalItem:'Original lunch fruit', requestId:'scope-only-parent-id'};
  const child = {...own(), originalItem:'Pear option', requestId:'child-id', followupTo:parent.requestId};
  let visible = [child,parent];
  const {root,dom} = await setup(fakeAPI({requests:async()=>visible}),language);
  const card = () => root.querySelector('[data-request-id="child-id"]');
  assert.ok(card().textContent.includes(prefix + parent.originalItem));
  assert.doesNotMatch(root.querySelector('[data-request-id="scope-only-parent-id"]').textContent,/Follow-up to|Aclaración de/);
  visible = [child];
  click(root,language==='es'?'Actualizar':'Refresh');await waitForIdle(root);
  assert.ok(card().textContent.includes(fallback));
  assert.ok(!root.textContent.includes(parent.originalItem));
  assert.ok(!root.textContent.includes(parent.requestId));
  dom.window.close();
 }
});

test('a rejected edit retains the authored text until the contributor confirms a linked follow-up',async()=>{
 let row=own();const commands=[];
 const {root,dom}=await setup(fakeAPI({requests:async()=>[row],command:async(_,command)=>{
  commands.push(command);
  if(command.kind==='request.edit'){
   row={...row,revision:2,route:'next',status:'deferred',ownActionAllowed:false};
   throw new ApiError('followup_required',409);
  }
  return {...own(),followupTo:row.requestId,route:'next'};
 }}));
 click(root,'Edit');type(dom,'amount','three cans');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.equal(commands.length,1);assert.equal(root.querySelector('#amount').value,'three cans');
 assert.match(root.textContent,/Saved for next shop/);assert.match(root.textContent,/Review your text as a follow-up/);
 submit(root,dom);assert.match(root.querySelector('form').textContent,/Send follow-up/);
 assert.equal(commands.length,1);submit(root,dom);await waitForIdle(root);
 const [edit,followup]=commands;
 assert.equal(followup.kind,'request.send');assert.notEqual(followup.clientKey,edit.clientKey);
 assert.equal(followup.body.followupTo,row.requestId);assert.equal(followup.body.ownQuantity,'three cans');
 assert.equal(followup.shopId,edit.shopId);assert.equal(followup.body.route,'next');
});

test('rejected queued edit survives reload for explicit review and stays linked to its original pickup',async()=>{
 const active={...session(),queueConsent:true,canSetRequestQueue:true};
 const outbox=new Outbox(new IDBFactory()),commands=[];
 const current={...own(),revision:2,route:'next',status:'deferred',ownActionAllowed:false};
 const old={...command(),kind:'request.edit',shopId:current.shopId,base:{shopRevision:0,authorityEpoch:0,requestRevision:1},
  body:{requestId:current.requestId,originalItem:'Black beans',ownQuantity:'three cans'}};
 await outbox.put({id:old.clientKey,scope:scopeFor(active),command:old,createdAt:new Date().toISOString()},active,true);
 const api=fakeAPI({session:async()=>active,requests:async()=>[current],command:async(_,c)=>{
  commands.push(c);if(c.kind==='request.edit')throw new ApiError('followup_required',409);
  return {...own(),followupTo:current.requestId};
 }});
 const first=await setup(api,'en',outbox);
 type(first.dom,'item','Rice');click(first.root,'Retry');await waitForIdle(first.root);
 assert.equal(first.root.querySelector('#item').value,'Rice');assert.match(first.root.textContent,/Move correction to draft/);
 assert.deepEqual(commands,[old]);first.dom.window.close();
 const {root,dom}=await setup(api,'en',outbox);
 assert.doesNotMatch(root.textContent,/Saved on this browser. Receipt unconfirmed./);
 click(root,'Move correction to draft');await waitForIdle(root);
 assert.deepEqual(await outbox.list(scopeFor(active)),[]);
 assert.equal(root.querySelector('#item').value,'Black beans');assert.equal(root.querySelector('#amount').value,'three cans');
 submit(root,dom);assert.match(root.querySelector('form').textContent,/Send follow-up/);assert.equal(commands.length,1);
 submit(root,dom);await waitForIdle(root);
 assert.equal(commands.length,2);assert.notEqual(commands[1].clientKey,old.clientKey);
 assert.equal(commands[1].body.followupTo,current.requestId);assert.equal(commands[1].shopId,current.shopId);
});

test('only the owning queue can recover a rejected correction and concurrent tabs can take it once',async()=>{
 const factory=new IDBFactory(),a=new Outbox(factory),b=new Outbox(factory);
 const active={...session(),queueConsent:true},scope=scopeFor(active);
 const edit={...command(),kind:'request.edit',base:{shopRevision:0,authorityEpoch:0,requestRevision:1},
  body:{requestId:'request-a',originalItem:'Beans',ownQuantity:'2 cans'}};
 const pending={id:edit.clientKey,scope,command:edit,createdAt:new Date().toISOString()};
 await a.put(pending,active,true);
 assert.equal(await b.reviewPending(pending.id,'other scope','mark'),null);
 assert.equal(await b.reviewPending(pending.id,scope,'take'),null);
 await a.reviewPending(pending.id,scope,'mark');
 assert.equal(await b.reviewPending(pending.id,'other scope','take'),null);
 const taken=await Promise.all([a.reviewPending(pending.id,scope,'take'),b.reviewPending(pending.id,scope,'take')]);
 assert.deepEqual(taken.filter(Boolean),[{...pending,needsReview:true}]);
 assert.equal(await b.reviewPending(pending.id,scope,'mark'),null);
 assert.deepEqual(await a.list(scope),[]);
});

test('received is retained if refresh fails after a committed send',async()=>{
 let reads=0;const {root,dom}=await setup(fakeAPI({requests:async()=>{if(++reads>1)throw new ApiError('network',0);return [];}}));
 type(dom,'item','Eggs');submit(root,dom);submit(root,dom);await waitForIdle(root);assert.match(root.textContent,/Received by the household/);assert.doesNotMatch(root.textContent,/Not saved/);
});

test('revocation purges household display and exposes no cached request',async()=>{
 let denied=false;const {root}=await setup(fakeAPI({requests:async()=>{if(denied)throw new ApiError('access_ended',403);return [own()];}}));
 assert.match(root.textContent,/No-salt frijoles/);denied=true;click(root,'Refresh');await waitForIdle(root);assert.doesNotMatch(root.textContent,/No-salt frijoles|Family A/);assert.match(root.textContent,/Access has ended/);
});

test('helper content is inert text, read-only grants cannot propose or show adult routes',async()=>{
 const api=fakeAPI({session:async()=>({...session(),role:'helper',grantId:'grant-a'}),view:async()=>({grantId:'grant-a',shopId:'shop-a',shopLabel:'Tuesday',revision:2,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:false,instructions:[{item:'<img src=x onerror=alert(1)>',amount:'4 wraps',action:'Reserve two for lunch'}]})});
 const {root}=await setup(api);
 assert.match(root.textContent,/Revision: 2/);assert.match(root.textContent,/As of: [^:]*2026/);
 const spanish=await setup(api,'es-US');
 assert.match(spanish.root.textContent,/Versión: 2/);assert.match(spanish.root.textContent,/Actualizado: [^:]*2026/);
 assert.equal(root.querySelector('img'),null);assert.match(root.textContent,/Reserve two for lunch/);assert.match(root.textContent,/read-only/);assert.doesNotMatch(root.textContent,/Ask the shopper|Send proposal/);
});

test('editor proposal is submitted against displayed revision and cannot apply a basket change',async()=>{
 const proposals=[];const {root,dom}=await setup(fakeAPI({session:async()=>({...session(),role:'editor',grantId:'grant-a'}),view:async()=>({grantId:'grant-a',shopId:'shop-a',shopLabel:'Tuesday',revision:7,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:true,instructions:[]}),sendProposal:async(...args)=>{proposals.push(args);return {proposalId:'proposal-a',grantId:'grant-a',baseRevision:7,status:'pending'};}}));
 type(dom,'correction','Keep two for lunch');submit(root,dom);await waitForIdle(root);assert.equal(proposals[0][1].baseRevision,7);assert.equal(proposals[0][1].correction,'Keep two for lunch');assert.match(root.textContent,/shopper must review/);
});

test('a 200 response without the durable author receipt is not accepted',async()=>{
 const api=new API(async()=>new Response(JSON.stringify({ok:true}),{status:200}));
 await assert.rejects(api.command(session(),command()),e=>e.code==='invalid_response');
});

test('a replay window change leaves the queued intent unsent for fresh review',async()=>{
 let attempts=0;let current={...session(),queueConsent:true};
 const {root,dom}=await setup(fakeAPI({session:async()=>current,command:async()=>{attempts++;throw new ApiError('network',0);}}));
 const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Beans');submit(root,dom);submit(root,dom);await waitForIdle(root);
 current={...current,replayWindow:{id:'new-window',expiresAt:'2099-01-01T00:00:00Z'}};
 click(root,'Retry');await waitForIdle(root);assert.equal(attempts,1);assert.match(root.textContent,/needs a new review/);
});

test('storage quota errors never turn an offline request into saved or received',async()=>{
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example'});const root=dom.window.document.getElementById('app');
 const denied={list:async()=>[],clear:async()=>{},put:async()=>{throw new Error('QuotaExceededError');}};
 const app=new WebApp(root,fakeAPI({session:async()=>({...session(),queueConsent:true}),command:async()=>{throw new ApiError('network',0);}}),denied);
 await app.start();const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Milk');submit(root,dom);submit(root,dom);await waitForIdle(root);assert.match(root.textContent,/Not saved/);assert.match(root.textContent,/Milk/);assert.doesNotMatch(root.textContent,/Saved on this browser. Receipt unconfirmed.|Received by the household/);
});

test('denying access to indexedDB itself still lets an invite open and a contributor send online',async(t)=>{
 const previous=Object.getOwnPropertyDescriptor(globalThis,'indexedDB');
 Object.defineProperty(globalThis,'indexedDB',{configurable:true,get(){throw new DOMException('Storage denied','SecurityError');}});
 t.after(()=>{if(previous)Object.defineProperty(globalThis,'indexedDB',previous);else delete globalThis.indexedDB;});
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/invite#token=invite-code'});
 t.after(()=>dom.window.close());
 const root=dom.window.document.getElementById('app');
 const joined={...session(),queueConsent:true};
 let current=null;const sent=[];
 const api=fakeAPI({session:async()=>current,redeem:async token=>{
  assert.equal(token,'invite-code');return {householdId:joined.household.id,memberId:joined.memberId,role:'contributor'};
 },activateSession:async()=>{current=joined;},command:async(_s,c)=>sent.push(c)});
 const token=consumeInvitation(dom.window.location,dom.window.history);
 const app=new WebApp(root,api,undefined,token);
 await app.start();assert.equal(dom.window.location.hash,'');
 root.querySelector('#adult-attestation').click();await waitForIdle(root);submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Ask the shopper/);assert.match(root.textContent,/pending requests could not be opened/);
 root.querySelector('input[type=checkbox]').click();
 type(dom,'item','Rolled oats');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.equal(sent.length,1);assert.equal(sent[0].body.originalItem,'Rolled oats');
 assert.match(root.textContent,/Received by the household/);
});

test('eviction during an open session replaces the waiting notice after refresh',async()=>{
 const s={...session(),queueConsent:true},factory=new IDBFactory(),outbox=new Outbox(factory);
 let attempts=0;
 const api=fakeAPI({session:async()=>s,command:async()=>{attempts++;throw new ApiError('network',0);}});
 const {dom,root,app}=await setup(api,'en',outbox);
 root.querySelector('input[type=checkbox]').click();
 type(dom,'item','Queued oats');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Saved on this browser. Receipt unconfirmed./);
 const [database]=await factory.databases();
 await new Promise((resolve,reject)=>{
  const deletion=factory.deleteDatabase(database.name);
  deletion.onsuccess=resolve;deletion.onerror=()=>reject(deletion.error);
 });
 await app.start();assert.match(root.textContent,/no longer stored on this browser/);
 assert.doesNotMatch(root.textContent,/Waiting to send|Queued oats|Received by the household/);
 const reloaded=await setup(api,'en',outbox);
 assert.doesNotMatch(reloaded.root.textContent,/Waiting to send|Queued oats|Received by the household/);
 assert.equal(attempts,1);
});

test('a cold reload under a different contributor cannot recover the previous queue',async()=>{
 const original={...session(),queueConsent:true},outbox=new Outbox(new IDBFactory());
 let current=original,attempts=0;
 const api=fakeAPI({session:async()=>current,command:async()=>{attempts++;throw new ApiError('network',0);}});
 const {root,dom}=await setup(api,'en',outbox);
 root.querySelector('input[type=checkbox]').click();
 type(dom,'item','Private oats');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.equal((await outbox.list(scopeFor(original))).length,1);
 current={...original,memberId:'second-member'};
 const reloaded=await setup(api,'en',outbox);
 assert.match(reloaded.root.textContent,/Ask the shopper/);
 assert.doesNotMatch(reloaded.root.textContent,/Private oats|Waiting to send|Pending requests/);
 assert.equal(reloaded.root.querySelector('input[type=checkbox]').checked,false);
 assert.deepEqual(await outbox.list(scopeFor(original)),[]);assert.equal(attempts,1);
});

test('a confirmed queued retry keeps its receipt if browser storage fails during cleanup',async()=>{
 const s={...session(),queueConsent:true},outbox=new Outbox(new IDBFactory());
 let attempts=0;
 const api=fakeAPI({session:async()=>s,command:async()=>{if(++attempts===1)throw new ApiError('network',0);}});
 const {dom,root}=await setup(api,'en',outbox);
 root.querySelector('input[type=checkbox]').click();
 type(dom,'item','Queued rice');submit(root,dom);submit(root,dom);await waitForIdle(root);
 outbox.remove=async()=>{throw new DOMException('Storage denied','SecurityError');};
 click(root,'Retry');await waitForIdle(root);
 assert.match(root.textContent,/Received by the household/);
 assert.match(root.textContent,/Received; local cleanup pending/);
 assert.doesNotMatch(root.textContent,/Not saved|Saved on this browser. Receipt unconfirmed./);
});

for(const scenario of ['live replay window','expired replay window','changed member']){
 test(`retrying local cleanup after a confirmed receipt: ${scenario}`,async()=>{
  const original={...session(),queueConsent:true},outbox=new Outbox(new IDBFactory());
  let current=original,posts=0,removals=0;
  const remove=outbox.remove.bind(outbox);
  outbox.remove=async (...args)=>{
   if(++removals===1)throw new DOMException('Storage denied','SecurityError');
   await remove(...args);
  };
  const api=fakeAPI({session:async()=>current,command:async()=>{posts++;}});
  const {dom,root}=await setup(api,'en',outbox);
  root.querySelector('input[type=checkbox]').click();
  type(dom,'item','Confirmed rice');submit(root,dom);submit(root,dom);await waitForIdle(root);
  assert.match(root.textContent,/Received; local cleanup pending/);
  if(scenario==='expired replay window')current={...original,replayWindow:{...original.replayWindow,expiresAt:'2020-01-01T00:00:00Z'}};
  if(scenario==='changed member')current={...original,memberId:'second-member'};
  click(root,'Retry');await waitForIdle(root);
  assert.equal(posts,1);
  if(scenario==='changed member'){
   assert.equal(removals,1);assert.match(root.textContent,/Access has ended/);
   assert.doesNotMatch(root.textContent,/Confirmed rice|Received by the household/);
  }else{
   assert.equal(removals,2);assert.match(root.textContent,/Received by the household/);
   assert.doesNotMatch(root.textContent,/Confirmed rice|needs a new review|local cleanup pending/);
  }
  assert.deepEqual(await outbox.list(scopeFor(original)),[]);
 });
}

test('expired helper content is removed without requiring a network response',async()=>{
 const view={grantId:'grant-a',shopId:'shop-a',shopLabel:'Private shop',revision:1,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:false,instructions:[{item:'Private ingredient',amount:'one',action:'Use today'}]};
 const {root,app}=await setup(fakeAPI({session:async()=>({...session(),role:'helper',grantId:'grant-a'}),view:async()=>view}));
 assert.match(root.textContent,/Private ingredient/);view.expiresAt='2020-01-01T00:00:00Z';app.checkExpiry();assert.doesNotMatch(root.textContent,/Private ingredient|Private shop/);assert.match(root.textContent,/Access has ended/);
});

test('new sends reauthenticate and cannot publish a private draft as another member',async()=>{
 let current=session(),sent=0;
 const {root,dom}=await setup(fakeAPI({session:async()=>current,command:async()=>{sent++;}}));
 type(dom,'item','Private draft');submit(root,dom);
 current={...session(),memberId:'different-member'};
 submit(root,dom);await waitForIdle(root);
 assert.equal(sent,0);assert.doesNotMatch(root.textContent,/Private draft|Family A/);assert.match(root.textContent,/Access has ended/);
});

test('uncertain memory retry cannot cross identities or silently make another operation',async()=>{
 let current=session(),sent=[];
 const {root,dom}=await setup(fakeAPI({session:async()=>current,requests:async()=>[own()],command:async(s,c)=>{sent.push(c);throw new ApiError('network',0);}}));
 type(dom,'item','Private original');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.doesNotMatch(root.querySelector('form').textContent, /This draft stays on this page/);
 click(root,'Edit');assert.match(root.textContent,/Private original/);assert.equal(root.querySelector('#item'),null);
 current={...session(),memberId:'other-member'};submit(root,dom);await waitForIdle(root);
 assert.equal(sent.length,1);assert.doesNotMatch(root.textContent,/Private original|No-salt frijoles/);
});

for (const change of ['expiry', 'refresh', 'turn off']) {
  test(`an online request keeps its receipt key after offline permission changes via ${change}`, async t => {
    const disabled = {...session(), canSetRequestQueue:true};
    const expires = Date.now() + 60000;
    let active = {...disabled, queueConsent:true, requestQueueGrant:'first-grant', requestQueueUntil:new Date(expires).toISOString()};
    const attempts = [];
    const receipts = new Map();
    const outbox = new Outbox(new IDBFactory());
    t.mock.method(outbox, 'put', async () => { throw new Error('Storage quota exceeded'); });
    const {dom, root, app} = await setup(fakeAPI({
      session: async () => active,
      setRequestQueue: async (_session, enabled) => { assert.equal(enabled, false); active = disabled; },
      command: async (_session, cmd, grant) => {
        assert.equal(grant, undefined);
        attempts.push(structuredClone(cmd));
        if (!receipts.has(cmd.clientKey)) receipts.set(cmd.clientKey, {...own(), requestId:cmd.body.clientRequestId});
        if (attempts.length === 1) throw new ApiError('network', 0);
        return receipts.get(cmd.clientKey);
      }
    }), 'en', outbox);
    t.after(() => dom.window.close());
    type(dom, 'item', 'Corn tortillas');
    submit(root, dom); submit(root, dom); await waitForIdle(root);
    assert.match(root.textContent, /Receipt is unconfirmed/);
    if (change === 'turn off') {
      click(root, 'Turn off and clear pending requests');
      await waitForIdle(root);
    } else {
      active = disabled;
      if (change === 'expiry') {
        t.mock.method(Date, 'now', () => expires + 1);
        app.checkExpiry();
      } else {
        await app.start();
      }
    }
    submit(root, dom); await waitForIdle(root);
    assert.equal(attempts.length, 2);
    assert.deepEqual(attempts[1], attempts[0]);
    assert.equal(receipts.size, 1);
    assert.match(root.textContent, /Received by the household/);
  });
}

test('the device switch restores only its exact grant and removes earlier pending text after rotation',async()=>{
 let current={...session(),canSetRequestQueue:true};
 const outbox=new Outbox(new IDBFactory()), sends=[];
 const api=fakeAPI({session:async()=>current,setRequestQueue:async(s,enabled)=>{
   assert.equal(s,current);
   current={...s,queueConsent:enabled,requestQueueGrant:'first-grant',requestQueueUntil:'2099-01-01T00:00:00Z'};
 },command:async(_s,command,grant)=>{sends.push({command,grant});throw new ApiError('network',0);}});
 const {root,dom,app}=await setup(api,'en',outbox);
 click(root,'Allow pending requests on this browser for up to 24 hours');await waitForIdle(root);
 type(dom,'item','Private beans');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.equal(sends[0].grant,'first-grant');
 assert.equal((await outbox.list(scopeFor(current))).length,1);
 const prior=current;
 current={...prior,requestQueueGrant:'replacement-grant'};
 await app.start();
 assert.equal((await outbox.list(scopeFor(prior))).length,0);
 assert.doesNotMatch(root.textContent,/Private beans|Waiting to send/);
 assert.equal(sends.length,1);
});

test('revoked queue permission prevents replay even for the same household and member',async()=>{
 let current={...session(),queueConsent:true},sent=0;
 const {root,dom}=await setup(fakeAPI({session:async()=>current,command:async()=>{sent++;throw new ApiError('network',0);}}));
 const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Beans');submit(root,dom);submit(root,dom);await waitForIdle(root);
 current={...current,queueConsent:false};click(root,'Retry');await waitForIdle(root);
 assert.equal(sent,1);assert.doesNotMatch(root.textContent,/Beans|Waiting to send/);
});

test('a retired queue grant leaves an authorized contributor able to send online', async () => {
 const active = {...session(), canSetRequestQueue:true, queueConsent:true, requestQueueGrant:'original-grant'};
 const disabled = {...session(), canSetRequestQueue:true};
 const outbox = new Outbox(new IDBFactory());
 let current = active;
 const attempts = [];
 const {root,dom} = await setup(fakeAPI({session:async()=>current, requests:async()=>[own()],
   command:async(_session,command,grant)=>{
     attempts.push({item:command.body.originalItem, grant});
     if (grant) throw new ApiError('network',0);
   }}),'en',outbox);
 type(dom,'item','Earlier private draft');submit(root,dom);submit(root,dom);await waitForIdle(root);
 current = disabled;
 click(root,'Retry');await waitForIdle(root);
 assert.equal(attempts.length,1);
 assert.deepEqual(await outbox.list(scopeFor(active)),[]);
 assert.doesNotMatch(root.textContent,/Earlier private draft|new invitation/);
 assert.match(root.textContent,/Offline permission changed/);
 assert.match(root.textContent,/No-salt frijoles/);
 type(dom,'item','New online request');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.deepEqual(attempts[1],{item:'New online request',grant:undefined});
});

for (const [denial, code, expected] of [[403,'access_ended',/Access has ended/],[401,'session_needed',/Sign in again to continue/]]) {
test(`a grant rejected during send checks household access and clears the draft on ${denial}`, async () => {
 const active = {...session(), canSetRequestQueue:true, queueConsent:true, requestQueueGrant:'original-grant'};
 const outbox = new Outbox(new IDBFactory());
 let ended = false;
 const {root,dom} = await setup(fakeAPI({session:async()=>{
   if (ended) throw new ApiError(code,denial);
   return active;
 },requests:async()=>[own()],command:async()=>{
   ended = true;
   throw new ApiError('queue_permission_ended',409);
 }}),'en',outbox);
 type(dom,'item','Revoked private draft');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.deepEqual(await outbox.list(scopeFor(active)),[]);
 assert.doesNotMatch(root.textContent,/Revoked private draft|No-salt frijoles|Family A/);
 assert.match(root.textContent,expected);
 assert.doesNotMatch(root.textContent,/Your text stays on this page/);
 assert.equal(root.querySelector('#item'),null);
});
}

test('queue cleanup while disconnected offers a fresh access check without replay', async () => {
 const active = {...session(), canSetRequestQueue:true, queueConsent:true, requestQueueGrant:'original-grant'};
 let disconnected=false, retired=false, attempts=0;
 const {root,dom} = await setup(fakeAPI({session:async()=>{
   if (disconnected) throw new ApiError('network',0);
   return retired ? {...session(),canSetRequestQueue:true} : active;
 },requests:async()=>[own()],command:async()=>{
   attempts++;retired=true;disconnected=true;throw new ApiError('queue_permission_ended',409);
 }}));
 type(dom,'item','Old request');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.doesNotMatch(root.textContent,/Old request|No-salt frijoles|Family A/);
 assert.match(root.textContent,/Reconnect and refresh/);
 disconnected=false;click(root,'Refresh');await waitForIdle(root);
 assert.match(root.textContent,/No-salt frijoles/);
 assert.doesNotMatch(root.textContent,/Old request|Reconnect and refresh/);
 assert.equal(attempts,1);
});

test('failed sign-out clears private content and background reload cannot restore it',async()=>{
 let logoutFails=true,sessionReads=0;
 const {root,app}=await setup(fakeAPI({session:async()=>{sessionReads++;return session();},requests:async()=>[own()],logout:async()=>{if(logoutFails)throw new ApiError('network',0);}}));
 click(root,'Sign out');await waitForIdle(root);assert.doesNotMatch(root.textContent,/No-salt frijoles|Family A/);assert.match(root.textContent,/Sign-out could not be confirmed/);
 const before=sessionReads;await app.start();assert.equal(sessionReads,before);
 logoutFails=false;click(root,'Retry sign-out');await waitForIdle(root);assert.match(root.textContent,/You are signed out/);
});

test('an interrupted sign-out stays private across a cold reload and retries with the current session',async()=>{
 let current=session(),offline=false,sessionReads=0;const logoutCSRF=[];
 const api=fakeAPI({session:async()=>{sessionReads++;return current;},requests:async()=>[own()],logout:async s=>{
  logoutCSRF.push(s.csrf);if(offline)throw new ApiError('network',0);current=null;return {providerRevoked:true};
 }});
 const {root,dom}=await setup(api);
 offline=true;click(root,'Sign out');await waitForIdle(root);
 const reloaded=new WebApp(root,api,new Outbox(new IDBFactory()));await reloaded.start();
 assert.doesNotMatch(root.textContent,/No-salt frijoles|Family A/);
 assert.match(root.textContent,/Finish signing out/);assert.equal(sessionReads,1);
 assert.equal(dom.window.localStorage.length,1);
 assert.equal(dom.window.localStorage.getItem(dom.window.localStorage.key(0)),'1');
 offline=false;current={...session(),csrf:'rotated-csrf'};
 click(root,'Retry sign-out');await waitForIdle(root);
 assert.deepEqual(logoutCSRF,['csrf-test','rotated-csrf']);
 assert.match(root.textContent,/You are signed out/);assert.equal(dom.window.localStorage.length,0);
});

test('a lost successful sign-out response can be confirmed after reload without posting a second logout',async()=>{
 let active=true,posts=0;
 const api=fakeAPI({session:async()=>{
  if(!active)throw new ApiError('session_needed',401);
  return session();
 },authState:async()=>({available:true,authenticated:false,csrf:'anonymous-challenge'}),logout:async()=>{
  posts++;active=false;throw new ApiError('network',0);
 }});
 const {root,dom}=await setup(api);
 click(root,'Sign out');await waitForIdle(root);
 const reloaded=new WebApp(root,api,new Outbox(new IDBFactory()));await reloaded.start();
 click(root,'Retry sign-out');await waitForIdle(root);
 assert.equal(posts,1);assert.match(root.textContent,/You are signed out/);
 assert.equal(dom.window.localStorage.length,0);
});

test('failed helper loading never falls back to the contributor form',async()=>{
 const {root}=await setup(fakeAPI({session:async()=>({...session(),role:'helper',grantId:'grant-a'}),view:async()=>{throw new ApiError('network',0);}}));
 assert.doesNotMatch(root.textContent,/Ask the shopper|Review request|Send proposal/);assert.match(root.textContent,/No instructions are available/);
});

test('narrow session validation rejects malformed identity and expiry',async()=>{
 for(const body of [{...session(),role:'unknown'},{...session(),memberId:{}},{...session(),replayWindow:{id:'w',expiresAt:'not a date'}}]) {
  const api=new API(async()=>new Response(JSON.stringify(body),{status:200}));
  await assert.rejects(api.session(),e=>e.code==='invalid_response');
 }
});

test('an incomplete helper session clears previously displayed instructions on refresh', async t => {
 const valid={...session(),role:'helper',grantId:'grant-a'};
 const instructions={grantId:'grant-a',shopId:'shop-a',shopLabel:'Tuesday',revision:2,language:'en',
   asOf:'2026-01-01T00:00:00Z',expiresAt:'2099-01-01T00:00:00Z',mode:'read',canPropose:false,
   items:[{label:'Private cook instructions',amount:null,unit:null,action:'Save two'}]};
 for(const change of [{shopId:null},{enrolled:false},{grantId:null},{role:'contributor'}]){
   let active=valid,reads=0;
   const api=new API(async path=>{
     if(path==='/v1/session')return Response.json(active);
     if(path==='/v1/views/grant-a/current'){reads++;return Response.json(instructions);}
     if(path==='/v1/views/grant-a/proposals')return Response.json({proposals:[],nextCursor:null});
     if(path==='/v1/auth/session')return Response.json({available:false,authenticated:false,csrf:null});
     throw Error('Unexpected request '+path);
   });
   const {dom,root,app}=await setup(api);
   t.after(()=>dom.window.close());
   assert.match(root.textContent,/Private cook instructions/);
   active={...valid,...change};
   await app.start();
   assert.equal(reads,1,JSON.stringify(change));
   assert.doesNotMatch(root.textContent,/Private cook instructions|Family A|Ask the shopper/);
   assert.match(root.textContent,/Access has ended/);
 }
});

test('own request pagination rejects cursor loops and malformed projected fields',async()=>{
 let calls=0;const looping=new API(async()=>{calls++;return new Response(JSON.stringify({requests:[],nextCursor:'same-cursor'}),{status:200});});
 await assert.rejects(looping.requests(session()),e=>e.code==='invalid_response');assert.equal(calls,2);
 const malformed=new API(async()=>new Response(JSON.stringify({requests:[{...own(),ownQuantity:{privateBudget:3800}}],nextCursor:null}),{status:200}));
 await assert.rejects(malformed.requests(session()),e=>e.code==='invalid_response');
});

test('receipt must match the actual shop and requested edit',async()=>{
 const api=new API(async()=>new Response(JSON.stringify({operationId:'op-a',kind:'request.edit',request:{...own(),requestId:'someone-else'}}),{status:200}));
 const edit={...command(),shopId:'shop-original',kind:'request.edit',base:{shopRevision:0,authorityEpoch:0,requestRevision:1},body:{requestId:'request-a',originalItem:'Beans',ownQuantity:null}};
 await assert.rejects(api.command(session(),edit),e=>e.code==='invalid_response');
 const wrongShop=new API(async()=>new Response(JSON.stringify({operationId:'op-a',kind:'request.send',request:own()}),{status:200}));
 await assert.rejects(wrongShop.command(session(),command()),e=>e.code==='invalid_response');
});

test('helper projection verifies its grant and never retains adult fields',async()=>{
 const s={...session(),role:'helper',grantId:'grant-a'};
 const view={grantId:'grant-a',shopId:'shop-a',shopLabel:'Tuesday',revision:2,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:true,mode:'edit',language:'en',budgetMinor:3800,items:[{label:'Wraps',amount:'six',unit:'wraps',action:'Use for dinner',privatePrice:100}]};
 const api=new API(async()=>new Response(JSON.stringify(view),{status:200}));
 const projection=await api.view(s);assert.equal(projection.canPropose,false);assert.equal('budgetMinor' in projection,false);assert.equal('privatePrice' in projection.instructions[0],false);
 for(const mismatch of [{grantId:'another-grant'}, {shopId:'another-shop'}]){
   const mismatched=new API(async()=>Response.json({...view,...mismatch}));
   await assert.rejects(mismatched.view(s),e=>e.code==='invalid_response');
 }
 view.expiresAt='2000-01-01T00:00:00Z';
 await assert.rejects(api.view(s),e=>e.code==='access_ended');
 let calls=0;const isolated=new API(async()=>{calls++;throw Error('must not call');});
 for(const incomplete of [{...s,enrolled:false},{...s,shopId:null}]){
   await assert.rejects(isolated.view(incomplete),e=>e.code==='access_ended');
 }
 await assert.rejects(isolated.command(s,command()),e=>e.status===403);assert.equal(calls,0);
});

test('proposal requires an identified pending receipt for the viewed grant and revision',async()=>{
 const s={...session(),role:'editor',grantId:'grant-a'};
 const view={grantId:'grant-a',shopId:'shop-a',shopLabel:'Tuesday',revision:7,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:true,instructions:[]};
 const invalid=new API(async()=>new Response(JSON.stringify({ok:true}),{status:200}));
 await assert.rejects(invalid.propose(s,view,'Save two wraps','proposal-key'),e=>e.code==='invalid_response');
 const valid=new API(async()=>new Response(JSON.stringify({proposalId:'proposal-a',grantId:'grant-a',baseRevision:7,status:'pending'}),{status:200}));
 await valid.propose(s,view,'Save two wraps','proposal-key');
});

test('outbox purges other identities and rejects non-request operations',async()=>{
 const outbox=new Outbox(new IDBFactory()),a={...session(),queueConsent:true},b={...session(),queueConsent:true,memberId:'member-b'};
 const pending=(s,key)=>({id:key,scope:scopeFor(s),command:{...command(),clientKey:key},createdAt:'2026-01-01T00:00:00Z'});
 await outbox.put(pending(a,'a'),a,true);await outbox.put(pending(b,'b'),b,true);
 await outbox.retainScope(scopeFor(b));assert.equal((await outbox.list(scopeFor(a))).length,0);assert.equal((await outbox.list(scopeFor(b))).length,1);
 const malicious=pending(b,'c');malicious.command.kind='shop.transferAuthority';
 await assert.rejects(outbox.put(malicious,b,true));
});

test('typed field limits match the service request contract',async()=>{
 const {root}=await setup(fakeAPI());assert.equal(root.querySelector('#item').maxLength,240);assert.equal(root.querySelector('#amount').maxLength,80);
});


test('unknown and adult routes do not fetch or display household data',async()=>{
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/admin'}),root=dom.window.document.getElementById('app');
 let calls=0;const app=new WebApp(root,fakeAPI({session:async()=>{calls++;return session();}}),new Outbox(new IDBFactory()));
 await app.start();assert.equal(calls,0);assert.match(root.textContent,/This page is not available/);assert.equal(root.querySelector('a').getAttribute('href'),'/requests?lang=en');
 const language = root.querySelector('#language');
 language.value = 'es'; language.dispatchEvent(new dom.window.Event('change'));
 assert.equal(root.querySelector('a').getAttribute('href'), '/requests?lang=es');
 assert.equal(calls, 0); dom.window.close();
});

test('invitation requires explicit adult review and validates the redemption receipt',async()=>{
 const reviewedOffer={householdLabel:'Inviting household',role:'adult_contributor'};
 const calls=[];const api=new API(async(path,options)=>{calls.push({path,options});return new Response(JSON.stringify({householdId:'household-b',memberId:'member-b',role:'contributor'}),{status:200});});
 await assert.rejects(api.redeem('invite-secret','csrf-test',{adultAttestation:false}),e=>e.status===422);assert.equal(calls.length,0);
 assert.deepEqual(await api.redeem('invite-secret','csrf-test',{reviewedOffer,adultAttestation:true,alias:'Mia',defaultAliasLanguage:'es'}),{householdId:'household-b',memberId:'member-b',role:'contributor'});
 assert.deepEqual(JSON.parse(calls[0].options.body),{reviewedOffer,token:'invite-secret',intent:'join',adultAttestation:true,alias:'Mia'});
 await api.redeem('invite-secret','csrf-test',{reviewedOffer,adultAttestation:true,alias:'  ',defaultAliasLanguage:'es'});
 assert.deepEqual(JSON.parse(calls[1].options.body),{reviewedOffer,token:'invite-secret',intent:'join',adultAttestation:true});
 assert.equal(calls[1].options.headers['Accept-Language'],'es');
 const invalid=new API(async()=>new Response(JSON.stringify({ok:true}),{status:200}));
 await assert.rejects(invalid.redeem('invite-secret',undefined,{reviewedOffer,adultAttestation:true}),e=>e.code==='invalid_response');
});

test('session activation requires an authenticated response for the redeemed household',async()=>{
 const calls=[];const api=new API(async(path,options)=>{calls.push({path,options});return new Response(JSON.stringify(session()),{status:200});});
 await api.activateSession('household-a','csrf-test');assert.equal(calls[0].path,'/v1/session');assert.equal(calls[0].options.method,'POST');assert.deepEqual(JSON.parse(calls[0].options.body),{householdId:'household-a',scope:'own_requests'});
 await assert.rejects(api.activateSession('household-b','csrf-test'),e=>e.code==='invalid_response');
 const broader=new API(async()=>Response.json({...session(),role:'shopper'}));
 await assert.rejects(broader.activateSession('household-a','csrf-test'),e=>e.code==='invalid_response');
});

test('joined invitation retries session activation without redeeming a single-use token twice',async()=>{
 let current=null,redeems=0,activations=0;
 const {root,dom}=await setup(fakeAPI({session:async()=>current,redeem:async()=>{redeems++;return {householdId:'household-a',memberId:'member-a',role:'contributor'};},activateSession:async()=>{activations++;if(activations===1)throw new ApiError('network',0);current=session();}}));
 type(dom,'invitation','single-use-secret');submit(root,dom);await waitForIdle(root);assert.equal(redeems,0);
 const adult=root.querySelector('#adult-attestation');adult.checked=true;adult.dispatchEvent(new dom.window.Event('change'));await waitForIdle(root);
 submit(root,dom);await waitForIdle(root);assert.equal(redeems,1);assert.equal(activations,1);assert.doesNotMatch(root.textContent,/Ask the shopper/);
 submit(root,dom);await waitForIdle(root);assert.equal(redeems,1);assert.equal(activations,2);assert.match(root.textContent,/Ask the shopper/);
});

test('child enrollment unavailable is an explicit failure in Spanish',async()=>{
 const {root,dom}=await setup(fakeAPI({session:async()=>null,redeem:async()=>{throw new ApiError('consent_unavailable',503);}}),'es-US');
 type(dom,'invitation','invite-code');const adult=root.querySelector('#adult-attestation');adult.checked=true;adult.dispatchEvent(new dom.window.Event('change'));await waitForIdle(root);
 submit(root,dom);await waitForIdle(root);assert.match(root.textContent,/registro de menores aún no está disponible/);assert.doesNotMatch(root.textContent,/Pedir a quien hace la compra/);
});

test('confirmed receipt remains received when deleting a queued copy fails',async()=>{
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/requests'}),root=dom.window.document.getElementById('app');
 let rows=[];const outbox={retainScope:async()=>{},list:async()=>rows,clear:async()=>{rows=[];},put:async p=>{rows=[p];},remove:async()=>{throw Error('storage denied');}};
 const app=new WebApp(root,fakeAPI({session:async()=>({...session(),queueConsent:true})}),outbox);await app.start();
 const consent=root.querySelector('input[type=checkbox]');consent.checked=true;consent.dispatchEvent(new dom.window.Event('change'));
 type(dom,'item','Rice');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Received by the household/);assert.match(root.textContent,/Received; local cleanup pending/);assert.doesNotMatch(root.textContent,/Not saved|Saved on this browser. Receipt unconfirmed./);
});

test('confirmed logout reports a local storage cleanup failure without exposing records',async()=>{
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/requests'}),root=dom.window.document.getElementById('app');
 const outbox={clear:async()=>{throw Error('storage denied');}};
 const app=new WebApp(root,fakeAPI({requests:async()=>[own()]}),outbox);await app.start();click(root,'Sign out');await waitForIdle(root);
 assert.doesNotMatch(root.textContent,/No-salt frijoles|Family A/);assert.match(root.textContent,/browser storage could not be cleared/);
});

test('redeeming a helper link never opens a different most-recent grant',async()=>{
 let current=null;
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/view'}),root=dom.window.document.getElementById('app');
 const app=new WebApp(root,fakeAPI({session:async()=>current,redeem:async()=>({householdId:'household-a',memberId:'member-a',role:'helper',grantId:'requested-grant'}),activateSession:async()=>{current={...session(),role:'helper',grantId:'wrong-grant'};},view:async()=>({grantId:'wrong-grant',shopId:'shop-a',shopLabel:'Different shop',revision:1,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:false,instructions:[{item:'Different private ingredient',amount:'one',action:'Do not display'}]})}),new Outbox(new IDBFactory()),'secret');
 await app.start();const adult=root.querySelector('#adult-attestation');adult.checked=true;adult.dispatchEvent(new dom.window.Event('change'));await waitForIdle(root);
 submit(root,dom);await waitForIdle(root);assert.doesNotMatch(root.textContent,/Different shop|Different private ingredient/);assert.match(root.textContent,/information changed/);
});

test('an enrolled adult accepting a cook invitation never reads another grant after activation',async t=>{
 const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/view?enterCode=1'});
 t.after(()=>dom.window.close());
 const root=dom.window.document.getElementById('app');
 let current=session(),reads=0,redeems=0,activations=0;
 const api=fakeAPI({
  session:async()=>current,
  redeem:async()=>{redeems++;return{householdId:'second',memberId:'member-b',role:'helper',grantId:'requested'};},
  activateSession:async(_,csrf)=>{assert.equal(csrf,current.csrf);activations++;current={...session(),household:{id:'second',label:'Second household'},memberId:'member-b',role:'helper',grantId:activations===1?'other':'requested',csrf:'rotated-'+activations};},
  view:async active=>{reads++;return{grantId:active.grantId,shopId:active.shopId,shopLabel:active.grantId,revision:1,asOf:'2026-11-01T00:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:false,instructions:[]};}
 });
 const token=consumeInvitation(dom.window.location,dom.window.history);
 await new WebApp(root,api,new Outbox(new IDBFactory()),token).start();
 type(dom,'invitation','fictional');root.querySelector('#adult-attestation').click();await waitForIdle(root);
 submit(root,dom);await waitForIdle(root);
 assert.equal(reads,0);assert.ok(root.querySelector('#adult-attestation'));assert.match(root.textContent,/information changed/);
 click(root,'Refresh');await waitForIdle(root);assert.equal(reads,0);assert.ok(root.querySelector('#adult-attestation'));
 submit(root,dom);await waitForIdle(root);
 assert.equal(redeems,1);assert.equal(activations,2);assert.equal(reads,1);
 assert.equal(root.querySelector('#adult-attestation'),null);assert.match(root.textContent,/requested/);
});

test('helper session activation sends and verifies the selected grant',async()=>{
 const calls=[];const helper={...session(),role:'helper',grantId:'selected-grant'};
 const api=new API(async(path,options)=>{calls.push({path,options});return new Response(JSON.stringify(helper),{status:200});});
 await api.activateSession('household-a','csrf-test','selected-grant');assert.deepEqual(JSON.parse(calls[0].options.body),{householdId:'household-a',grantId:'selected-grant'});
 await assert.rejects(api.activateSession('household-a','csrf-test','another-grant'),e=>e.code==='invalid_response');
});

test('successful Refresh preserves an actual failed-save notice and unsent draft',async()=>{
 const {root,dom}=await setup(fakeAPI({command:async()=>{throw new ApiError('network',0);}}));
 type(dom,'item','Unsent oats');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Not saved/);assert.match(root.textContent,/Unsent oats/);
 click(root,'Refresh');await waitForIdle(root);assert.match(root.textContent,/Not saved/);assert.match(root.textContent,/Unsent oats/);
});

test('a reviewed request cannot silently move to a newly selected shop',async()=>{
 let active=session(); const sent=[];
 const {root,dom}=await setup(fakeAPI({session:async()=>active,command:async(s,c)=>sent.push(c)}));
 type(dom,'item','Only for Tuesday');
 submit(root,dom);await waitForIdle(root);
 active={...active,shopId:'shop-b'};
 const send=[...root.querySelectorAll('button')].find(b=>b.textContent==='Send request');
 assert.ok(send,root.textContent);send.click();await waitForIdle(root);
 assert.deepEqual(sent,[]);assert.doesNotMatch(root.textContent,/Only for Tuesday/);
});

test('a helper correction draft is cleared when refresh opens a different grant',async()=>{
 let grantId='grant-a';
 const {root,dom}=await setup(fakeAPI({
  session:async()=>({...session(),role:'editor',grantId}),
  view:async()=>({grantId,shopId:'shop-a',shopLabel:grantId,revision:grantId==='grant-a'?1:4,asOf:'2026-01-01T00:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:true,instructions:[]})
 }));
 assert.match(root.textContent,/Revision: 1/);
 type(dom,'correction','A note for the first cook');
 grantId='grant-b';click(root,'Refresh');await waitForIdle(root);
 assert.match(root.textContent,/grant-b/);assert.match(root.textContent,/Revision: 4/);assert.doesNotMatch(root.textContent,/Revision: 1/);
 assert.equal(dom.window.document.getElementById('correction').value,'');
});

const editorSession=()=>({...session(),role:'editor',grantId:'grant-a'});
const cookView=(revision=7)=>({grantId:'grant-a',shopId:'shop-a',shopLabel:'Tuesday',revision,asOf:'2026-01-01T12:00:00Z',expiresAt:'2099-01-01T00:00:00Z',canPropose:true,instructions:[]});
const suggestionReceipt=(intent)=>({proposalId:'proposal-a',grantId:intent.grantId,baseRevision:intent.baseRevision,status:'pending'});

test('lost editor reply retries identical reviewed bytes after refresh advances instructions and recovers current status',async()=>{
 let revision=7,commits=0;const requests=[],accepted=new Map();
 const api=new API(async(path,options)=>{
  if(options.method==='POST'){
   requests.push(options.body);const body=JSON.parse(options.body),old=accepted.get(body.clientKey);
   if(old){assert.equal(options.body,old.body);return new Response(JSON.stringify(old.receipt));}
   assert.equal(body.baseRevision,revision);commits++;
   const receipt={proposalId:'proposal-a',grantId:'grant-a',baseRevision:body.baseRevision,status:'pending'};
   accepted.set(body.clientKey,{body:options.body,receipt});throw Error('response lost after commit');
  }
  assert.equal(path,'/v1/views/grant-a/proposals/proposal-a');
  return new Response(JSON.stringify({proposalId:'proposal-a',grantId:'grant-a',baseRevision:7,proposalRevision:2,
   correction:'No-salt frijoles / dos latas',status:'reviewed',createdAt:'2026-01-01T12:00:00Z',
   resolution:{mutationId:'resolution-a',decision:'replaced',revision:8,resolvedAt:'2026-01-01T13:00:00Z'},budgetMinor:99999}));
 });
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(revision),sendProposal:api.sendProposal.bind(api),ownProposal:api.ownProposal.bind(api)}));
 type(dom,'correction','No-salt frijoles / dos latas');submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/receipt is unconfirmed/);assert.doesNotMatch(root.textContent,/Not saved/);
 assert.equal(root.querySelector('#correction'),null);assert.match(root.textContent,/only kept on this page/);
 revision=8;click(root,'Refresh');await waitForIdle(root);
 assert.match(root.textContent,/Revision: 8/);assert.match(root.textContent,/Reviewed revision: 7/);click(root,'Retry original suggestion');await waitForIdle(root);
 assert.equal(commits,1);assert.equal(requests.length,2);assert.equal(requests[0],requests[1]);
 assert.match(root.textContent,/Suggestion received for shopper review/);
 assert.doesNotMatch(root.textContent,/This draft is only kept on this page/);
 click(root,'Check suggestion status');await waitForIdle(root);
 assert.match(root.textContent,/Suggestion reviewed/);assert.doesNotMatch(root.textContent,/99999/);
});

test('stale unaccepted suggestion requires explicit current review and then a different key',async()=>{
 let revision=7;const intents=[];
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(revision),sendProposal:async(_,intent)=>{
  intents.push(intent);if(intents.length===1)throw new ApiError('stale_base',409);return suggestionReceipt(intent);
 }}));
 type(dom,'correction','Keep original wording');submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/not accepted/);assert.equal(root.querySelector('#correction'),null);
 revision=8;click(root,'Review current instructions');await waitForIdle(root);
 assert.equal(root.querySelector('#correction').value,'Keep original wording');assert.equal(intents.length,1);
 submit(root,dom);await waitForIdle(root);
 assert.equal(intents[0].baseRevision,7);assert.equal(intents[1].baseRevision,8);assert.notEqual(intents[0].clientKey,intents[1].clientKey);
});

test('editor exact retry stops and clears private intent after grant, shop, actor or role changes',async()=>{
 for(const change of [{grantId:'grant-b'},{shopId:'shop-b'},{memberId:'member-b'},{role:'helper'}]){
  let active=editorSession(),attempts=0;
  const {root,dom}=await setup(fakeAPI({session:async()=>active,view:async()=>cookView(),sendProposal:async()=>{attempts++;throw new ApiError('network',0);}}));
  type(dom,'correction','Private original suggestion');submit(root,dom);await waitForIdle(root);
  active={...active,...change};click(root,'Retry original suggestion');await waitForIdle(root);
  assert.equal(attempts,1);assert.doesNotMatch(root.textContent,/Private original suggestion/);assert.match(root.textContent,/Access has ended/);
 }
});

test('late proposal receipt cannot restore private text after displayed grant expires',async()=>{
 let finish;const view=cookView();
 const {root,dom,app}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>view,
  sendProposal:async(_,intent)=>new Promise(resolve=>{finish=()=>resolve(suggestionReceipt(intent));})}));
 type(dom,'correction','Private late suggestion');submit(root,dom);
 while(!finish)await new Promise(resolve=>setTimeout(resolve,5));
 view.expiresAt='2020-01-01T00:00:00Z';app.checkExpiry();finish();await waitForIdle(root);
 assert.doesNotMatch(root.textContent,/Private late suggestion|Suggestion received|shopper must review/);assert.match(root.textContent,/Access has ended/);
});

test('own suggestion status rejects mismatched proposal body or resolution and prepared bodies cannot be tampered',async()=>{
 const s=editorSession(),intent=prepareProposal(s,cookView(),'Keep two','key-a'),receipt=suggestionReceipt(intent);
 assert.ok(Object.isFrozen(intent));let calls=0;
 const denied=new API(async()=>{calls++;throw Error('must not fetch');});
 await assert.rejects(denied.sendProposal(s,{...intent,body:intent.body.replace('Keep two','Keep three')}),e=>e.code==='invalid_response');
 await assert.rejects(denied.sendProposal({...s,memberId:'member-b'},intent),e=>e.status===403);assert.equal(calls,0);
 const valid={...receipt,proposalRevision:1,correction:'Keep two',createdAt:'2026-01-01T00:00:00Z',resolution:null};
 for(const patch of [{proposalId:'other'},{baseRevision:8},{correction:'Other private text'},{status:'reviewed'},{resolution:{mutationId:'mutation-a',decision:'dismissed',revision:8,resolvedAt:'2026-01-01T00:00:00Z'}}]){
  const api=new API(async()=>new Response(JSON.stringify({...valid,...patch})));
  await assert.rejects(api.ownProposal(s,intent,receipt),e=>e.code==='invalid_response');
 }
});

test('revoked editor status clears original text and Spanish lost reply stays honest',async()=>{
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),sendProposal:async()=>{throw new ApiError('network',0);}}),'es-US');
 type(dom,'correction','Texto privado');submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/No se ha confirmado/);assert.match(root.textContent,/solo se conserva en esta página/i);assert.doesNotMatch(root.textContent,/Not saved|Retry original suggestion/);
 const other=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),sendProposal:async(_,i)=>suggestionReceipt(i),ownProposal:async()=>{throw new ApiError('unavailable',404);}}));
 type(other.dom,'correction','Private revoked text');submit(other.root,other.dom);await waitForIdle(other.root);
 click(other.root,'Check suggestion status');await waitForIdle(other.root);
 assert.doesNotMatch(other.root.textContent,/Private revoked text/);assert.match(other.root.textContent,/Access has ended/);
});


test('status network failure never downgrades a confirmed suggestion to not saved',async()=>{
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),sendProposal:async(_,i)=>suggestionReceipt(i),ownProposal:async()=>{throw new ApiError('network',0);}}));
 type(dom,'correction','Confirmed original text');submit(root,dom);await waitForIdle(root);
 click(root,'Check suggestion status');await waitForIdle(root);
 assert.match(root.textContent,/earlier receipt is still confirmed/);assert.match(root.textContent,/Confirmed original text/);assert.doesNotMatch(root.textContent,/Not saved|Receipt unconfirmed/);
});

test('key-reused conflict cannot silently replace the original envelope or reopen an editable form',async()=>{
 const intents=[];
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(9),sendProposal:async(_,i)=>{intents.push(i);throw new ApiError('key_reused',409);}}));
 type(dom,'correction','Exact original text');submit(root,dom);await waitForIdle(root);
 click(root,'Refresh');await waitForIdle(root);click(root,'Retry original suggestion');await waitForIdle(root);
 assert.equal(intents.length,2);assert.equal(intents[0],intents[1]);assert.equal(root.querySelector('#correction'),null);
 assert.doesNotMatch(root.textContent,/original suggestion was not accepted/);assert.match(root.textContent,/may already have received/);
});


test('render-time grant expiry clears a pending suggestion before the timer can run',async()=>{
 const view=cookView();const {root,dom,app}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>view,sendProposal:async()=>{throw new ApiError('network',0);}}));
 type(dom,'correction','Expired private intent');submit(root,dom);await waitForIdle(root);
 view.expiresAt='2020-01-01T00:00:00Z';app.render();assert.doesNotMatch(root.textContent,/Expired private intent/);
 view.expiresAt='2099-01-01T00:00:00Z';await app.start();assert.equal(root.querySelector('#correction').value,'');assert.doesNotMatch(root.textContent,/Expired private intent/);
});


test('own status matches server whitespace normalization while retries retain exact original text bytes',async()=>{
 const s=editorSession(),intent=prepareProposal(s,cookView(),'  Keep two / frijoles  ','key-a'),receipt=suggestionReceipt(intent),bodies=[];
 const api=new API(async(_,options)=>{if(options.method==='POST'){bodies.push(options.body);return new Response(JSON.stringify(receipt));}
  return new Response(JSON.stringify({...receipt,proposalRevision:1,correction:'Keep two / frijoles',createdAt:'2026-01-01T00:00:00Z',resolution:null}));});
 await api.sendProposal(s,intent);await api.sendProposal(s,intent);assert.equal(bodies[0],bodies[1]);assert.equal(JSON.parse(bodies[0]).correction,'  Keep two / frijoles  ');
 const result=await api.ownProposal(s,intent,receipt);assert.equal(result.correction,'Keep two / frijoles');assert.equal(intent.correction,'  Keep two / frijoles  ');
});


const receivedSuggestion=(overrides={})=>({proposalId:'proposal-a',grantId:'grant-a',baseRevision:7,proposalRevision:1,correction:'Previously received private suggestion',status:'pending',createdAt:'2026-01-01T00:00:00Z',resolution:null,...overrides});

for (const [language,refresh,pending,reviewed,dismissed,checked,unavailable] of [
 ['en','Refresh','Proposal received. The shopper must review it before anything changes.','Suggestion reviewed','Suggestion dismissed','Received suggestions checked.','Received suggestions could not be checked. Retry recovery before sending another suggestion.'],
 ['es-US','Actualizar','Propuesta recibida. Quien hace la compra debe revisarla antes de que cambie algo.','Sugerencia revisada','Sugerencia descartada','Sugerencias recibidas consultadas.','No se pudieron consultar las sugerencias recibidas. Reintenta la recuperación antes de enviar otra sugerencia.'],
]) {
 for (const [decision,announcement] of [['reviewed',reviewed],['dismissed',dismissed]]) {
  test(`cook refresh announces a ${decision} proposal in ${language}`,async()=>{
   let received=null,failed=false,posts=0;
   const {root,dom}=await setup(fakeAPI({
    session:async()=>editorSession(),view:async()=>cookView(received?.status==='reviewed'?8:7),
    sendProposal:async(_,intent)=>{
     posts++;
     const receipt=suggestionReceipt(intent);
     received=receivedSuggestion({...receipt,correction:intent.correction});
     return receipt;
    },
    receivedProposals:async()=>{
     if(failed)throw new ApiError('network',0);
     return {proposals:received?[received]:[],nextCursor:null};
    },
   }),language);
   type(dom,'correction','Keep two');submit(root,dom);await waitForIdle(root);
   const expectRefresh=async(text)=>{
    click(root,refresh);await waitForIdle(root);
    assert.equal(root.querySelector('[role="status"]').textContent,text);
   };
   await expectRefresh(pending);
   received={...received,status:decision,proposalRevision:2,resolution:{mutationId:'mutation-a',
    decision:decision==='reviewed'?'replaced':'dismissed',revision:8,resolvedAt:'2026-01-02T00:00:00Z'}};
   await expectRefresh(announcement);
   failed=true;await expectRefresh(unavailable);
   failed=false;await expectRefresh(announcement);
   received={...received,proposalId:'other-proposal'};
   await expectRefresh(checked);
   assert.equal(posts,1);
  });
 }
}

test('full app recreation recovers received suggestions from the service without a local intent or submission',async()=>{
 let posts=0;const api=fakeAPI({session:async()=>editorSession(),view:async()=>cookView(8),receivedProposals:async()=>({proposals:[receivedSuggestion()],nextCursor:null}),sendProposal:async()=>{posts++;}});
 const first=await setup(api);assert.match(first.root.textContent,/Previously received private suggestion/);
 const second=await setup(api);assert.match(second.root.textContent,/Reviewed revision: 7/);assert.match(second.root.textContent,/do not need to be sent again/);
 assert.equal(second.root.querySelector('#correction').value,'');assert.equal(posts,0);assert.equal(second.dom.window.localStorage.length,0);
 click(second.root,'Check received suggestions');await waitForIdle(second.root);assert.equal(posts,0);assert.equal(second.root.querySelectorAll('[data-proposal-id]').length,1);
});

test('failed discovery blocks a new suggestion until explicit recovery succeeds and permits read-only own status',async()=>{
 let failed=true,posts=0;
 const {root}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),receivedProposals:async()=>{if(failed)throw new ApiError('network',0);return {proposals:[receivedSuggestion()],nextCursor:null};},sendProposal:async()=>{posts++;}}));
 assert.equal(root.querySelector('#correction'),null);assert.match(root.textContent,/Retry recovery before sending/);
 failed=false;click(root,'Check received suggestions');await waitForIdle(root);assert.ok(root.querySelector('#correction'));assert.equal(posts,0);assert.doesNotMatch(root.textContent,/Retry recovery before sending/);
 const readonly=await setup(fakeAPI({session:async()=>({...editorSession(),role:'helper'}),view:async()=>({...cookView(),canPropose:false}),receivedProposals:async()=>({proposals:[receivedSuggestion()],nextCursor:null})}));
 assert.match(readonly.root.textContent,/Previously received private suggestion/);assert.match(readonly.root.textContent,/read-only/);assert.equal(readonly.root.querySelector('#correction'),null);
});

test('late received-page response cannot expose old actor data after account switch or local expiry',async()=>{
 for(const expire of [false,true]){
  let active=editorSession(),release;const view=cookView();
  const api=fakeAPI({session:async()=>active,view:async()=>view,receivedProposals:async()=>({proposals:[],nextCursor:null})});
  const {root,app}=await setup(api);
  api.receivedProposals=async()=>new Promise(resolve=>{release=()=>resolve({proposals:[receivedSuggestion()],nextCursor:null});});
  click(root,'Check received suggestions');while(!release)await new Promise(r=>setTimeout(r,5));
  if(expire){view.expiresAt='2020-01-01T00:00:00Z';app.checkExpiry();}else active={...active,memberId:'other-member'};
  release();await waitForIdle(root);assert.doesNotMatch(root.textContent,/Previously received private suggestion/);assert.match(root.textContent,/Access has ended/);
 }
});

test('expiry during Refresh keeps its current denial after the received-page response finishes',async t=>{
 for(const role of ['helper','editor']){
  let release;const view={...cookView(),canPropose:role==='editor'};
  const api=fakeAPI({session:async()=>({...editorSession(),role}),view:async()=>view,receivedProposals:async()=>({proposals:[],nextCursor:null})});
  const {root,dom,app}=await setup(api);t.after(()=>dom.window.close());
  api.receivedProposals=async()=>new Promise(resolve=>{release=()=>resolve({proposals:[receivedSuggestion()],nextCursor:null});});
  click(root,'Refresh');
  const deadline=Date.now()+3000;
  while(!release){assert.ok(Date.now()<deadline,'Refresh must reach suggestion loading');await new Promise(r=>setTimeout(r,5));}
  view.expiresAt='2020-01-01T00:00:00Z';app.checkExpiry();release();await waitForIdle(root);
  assert.match(root.textContent,/Access has ended/);
  assert.doesNotMatch(root.textContent,/Previously received private suggestion|Family A|Current instructions/);
  assert.equal(root.querySelector('#correction'),null);
 }
});

test('received pages reject wrong grants, duplicate rows, wrong cursors and private projection fields are discarded',async()=>{
 const view=cookView(),s=editorSession();
 for(const page of [{proposals:[receivedSuggestion({grantId:'other'})],nextCursor:null},{proposals:[receivedSuggestion(),receivedSuggestion()],nextCursor:null},
   {proposals:[receivedSuggestion()],nextCursor:'other'},{proposals:Array.from({length:21},(_,i)=>receivedSuggestion({proposalId:'p'+i})),nextCursor:null}]){
  await assert.rejects(new API(async()=>new Response(JSON.stringify(page))).receivedProposals(s,view),e=>e.code==='invalid_response');
 }
 const calls=[],api=new API(async(path)=>{calls.push(path);return new Response(JSON.stringify({proposals:[{...receivedSuggestion(),budgetMinor:999,otherAuthors:['secret']}],nextCursor:null}));});
 const result=await api.receivedProposals({...s,role:'helper'},{...view,canPropose:false});assert.equal('budgetMinor' in result.proposals[0],false);assert.equal('otherAuthors' in result.proposals[0],false);
 await assert.rejects(api.receivedProposals(s,view,'proposal-a'),e=>e.code==='invalid_response');assert.equal(calls[1],'/v1/views/grant-a/proposals?cursor=proposal-a');
});

test('pagination appends only distinct own rows and receipt recovery avoids duplicate received cards',async()=>{
 const requests=[];const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),receivedProposals:async(_,__,cursor)=>{requests.push(cursor);return cursor?{proposals:[receivedSuggestion({proposalId:'proposal-b',correction:'Older suggestion'})],nextCursor:null}:{proposals:[receivedSuggestion()],nextCursor:'proposal-a'};},sendProposal:async(_,i)=>suggestionReceipt(i)}));
 click(root,'Show older suggestions');await waitForIdle(root);assert.equal(root.querySelectorAll('[data-proposal-id]').length,2);assert.deepEqual(requests,[null,'proposal-a']);
 type(dom,'correction','Previously received private suggestion');submit(root,dom);await waitForIdle(root);
 assert.equal(root.querySelector('[data-proposal-id="proposal-a"]'),null);assert.match(root.textContent,/Your reviewed suggestion/);assert.ok(root.querySelector('[data-proposal-id="proposal-b"]'));
});

test('only an added own request may carry an explicit purchase outcome',async()=>{
 const row={...own(),status:'added',ownActionAllowed:false};
 const read=async fields=>{
  const api=new API(async()=>Response.json({requests:[{...row,...fields}],nextCursor:null}));
  return (await api.requests(session()))[0];
 };
 for(const outcome of ['bought','notBought']){
  const parsed=await read({purchaseOutcome:outcome,linkedLineId:'shopper-only',priceMinor:399});
  assert.equal(parsed.purchaseOutcome,outcome);
  assert.equal('linkedLineId' in parsed,false);
  assert.equal('priceMinor' in parsed,false);
 }
 assert.equal('purchaseOutcome' in await read({}),false);
 for(const fields of [{purchaseOutcome:'unknown'},{purchaseOutcome:null},{purchaseOutcome:'bought',status:'deferred'}]){
  await assert.rejects(()=>read(fields),ApiError);
 }
});

for(const [language,refresh,unconfirmed,bought,notBought] of [
 ['en','Refresh','Purchase not confirmed','Shopper confirmed purchase','Shopper confirmed the item was not bought'],
 ['es','Actualizar','Compra sin confirmar','La persona que hizo la compra confirmó que compró el artículo','La persona que hizo la compra confirmó que no compró el artículo']
]){
 test('own receipt refresh follows the shopper purchase correction in '+language,async t=>{
  let row=own();
  const {root,dom}=await setup(fakeAPI({requests:async()=>[row]}),language);
  t.after(()=>dom.window.close());
  assert.ok(!root.textContent.includes(unconfirmed));
  row={...row,status:'added',ownActionAllowed:false};
  for(const [outcome,expected] of [[undefined,unconfirmed],['bought',bought],['notBought',notBought],[undefined,unconfirmed]]){
   row={...row,revision:row.revision+1,purchaseOutcome:outcome};
   click(root,refresh);await waitForIdle(root);
   const labels=[...root.querySelectorAll('p')].map(p=>p.textContent);
   assert.deepEqual(labels.filter(label=>[unconfirmed,bought,notBought].includes(label)),[expected]);
  }
 });
}

test('a carried request keeps its own source and later trip legible without disclosing a shop link',async t=>{
 const source={...own(),route:'next',status:'deferred',ownActionAllowed:false,carriedForward:true,sourceShopId:'private-source'};
 const next={...own(),requestId:'next-request',shopId:'next-shop',fromPreviousShop:true};
 const api=new API(async()=>Response.json({requests:[source,next],nextCursor:null}));
 const rows=await api.requests(session());
 assert.equal(rows[0].carriedForward,true);
 assert.equal('sourceShopId' in rows[0],false);
 assert.equal(rows[1].fromPreviousShop,true);
 const {dom,root}=await setup(fakeAPI({requests:async()=>rows}),'es');
 t.after(()=>dom.window.close());
 assert.match(root.textContent,/Se pasó a una compra posterior para su revisión/);
 assert.match(root.textContent,/De una compra anterior/);
 const malformed=new API(async()=>Response.json({requests:[{...source,ownActionAllowed:true}],nextCursor:null}));
 await assert.rejects(()=>malformed.requests(session()),ApiError);
});

test('request read times stay on their own pages, including older-server pages',async()=>{
 const first='2026-01-02T01:00:00Z',second='2026-02-03T03:00:00Z';
 const data=[first,second,undefined].map((asOf,i)=>({requests:[{...own(),requestId:'row-'+i}],asOf,nextCursor:i===2?null:'page-'+i}));
 const api=new API(async(path,options)=>{
   assert.equal(options.headers['X-CSRF-Token'],session().csrf);
   return Response.json(data.shift());
 });
 let firstPage;
 const rows=await api.requests(session(),value=>{firstPage=value;});
 assert.equal(firstPage,first);
 assert.deepEqual(rows.map(row=>row.serverReadAt),[first,second,undefined]);
 const invalid=new API(async()=>Response.json({requests:[],nextCursor:null,asOf:'yesterday'}));
 await assert.rejects(invalid.requests(session()),error=>error.code==='invalid_response');
});

test('a cached server read remains visible beside an unconfirmed correction in English and Spanish',async()=>{
 for(const [language,checked,local,edit,retry] of [
   ['en','Checked on server','Saved correction on this browser','Edit','Retry'],
   ['es','Consultada en el servidor','Corrección guardada en este navegador','Editar','Reintentar']
 ]){
   const current={...session(),queueConsent:true};
   let row={...own(),serverReadAt:'2026-01-03T12:00:00Z'};
   const commands=[];
   const api=fakeAPI({session:async()=>current,requests:async()=>[row],command:async(_,command)=>{
     commands.push(command);
     row={...row,originalItem:'Pinto beans',revision:2,serverReadAt:'2026-02-15T12:00:00Z'};
     if(commands.length===1)throw new ApiError('network',0);
     return row;
   }});
   const {root,dom}=await setup(api,language);
   const article=()=>root.querySelector('[data-request-id]');
   const checkedLine=()=>[...article().querySelectorAll('p')].find(p=>p.textContent.startsWith(checked))?.textContent;
   const before=checkedLine();
   assert.ok(before);
   click(root,edit);type(dom,'item','Pinto beans');
   root.querySelector('input[type=checkbox]').click();
   submit(root,dom);submit(root,dom);await waitForIdle(root);
   assert.ok(article().textContent.includes(checked));
   assert.equal(checkedLine(),before);
   assert.ok(article().textContent.includes(local));
   click(root,retry);await waitForIdle(root);
   assert.equal(commands.length,2);assert.deepEqual(commands[1],commands[0]);
   assert.ok(article().textContent.includes('Pinto beans'));assert.notEqual(checkedLine(),before);
   assert.ok(!article().textContent.includes(local));assert.ok(!article().textContent.includes('No-salt frijoles'));
   dom.window.close();
 }
});

test('late receipt cleanup for one scope preserves another scope’s queued command',async()=>{
 const outbox=new Outbox(new IDBFactory());
 const old={...session(),queueConsent:true},active={...old,memberId:'member-b'};
 const queued={id:'stable-key',scope:scopeFor(active),command:command(),createdAt:'2026-01-01T12:00:00Z'};
 await outbox.put(queued,active,true);
 await outbox.remove(queued.id,scopeFor(old));
 assert.deepEqual(await outbox.list(scopeFor(active)),[queued]);
 await outbox.remove(queued.id,scopeFor(active));
 assert.deepEqual(await outbox.list(scopeFor(active)),[]);
});

test('cook reviews actual portions, substitutions and unknown quantities before sending one proposal',async()=>{
 const intents=[];let revision=7;
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(revision),
   sendProposal:async(_,intent)=>{intents.push(intent);if(intents.length===1)throw new ApiError('network',0);return suggestionReceipt(intent);},
   command:async()=>assert.fail('A cook report cannot write shopper stock')}));
 type(dom,'correction','Existing instruction correction');
 click(root,'Report what you cooked');
 type(dom,'cook-servings','3');type(dom,'cook-ingredients','Corn wraps instead of flour; oil amount unknown.');
 type(dom,'cook-leftovers','2 portions in the fridge');submit(root,dom);
 assert.equal(intents.length,0);assert.match(root.textContent,/2 portions in the fridge/);
 revision++;click(root,'Refresh');await waitForIdle(root);
 assert.equal([...root.querySelectorAll('button')].some(b=>b.textContent==='Send report to shopper'),false);
 assert.match(root.querySelector('#cook-ingredients').value,/oil amount unknown/);
 submit(root,dom);click(root,'Send report to shopper');await waitForIdle(root);
 click(root,'Retry original suggestion');await waitForIdle(root);
 assert.equal(intents.length,2);assert.equal(intents[0].body,intents[1].body);
 assert.equal(intents[1].baseRevision,8);assert.equal(intents[1].grantId,'grant-a');
 assert.match(intents[1].correction,/Cooking report\s+Servings made\s+3/);
 assert.match(intents[1].correction,/oil amount unknown/);assert.match(intents[1].correction,/2 portions in the fridge/);
 click(root,'Write another suggestion');assert.equal(root.querySelector('#correction').value,'Existing instruction correction');
});

test('Spanish cooking report is scoped to the current editor and never shown to a read-only cook',async()=>{
 let current=editorSession();
 const {app,root,dom}=await setup(fakeAPI({session:async()=>current,view:async()=>({...cookView(),canPropose:current.role==='editor'})}),'es');
 click(root,'Informar lo que cocinaste');type(dom,'cook-ingredients','Usé frijoles');type(dom,'cook-leftovers','Ninguna');
 submit(root,dom);assert.match(root.textContent,/Informe de cocina/);
 current={...current,memberId:'different',role:'helper'};await app.start();
 assert.doesNotMatch(root.textContent,/Usé frijoles|Informar lo que cocinaste|Enviar informe/);
});

function safetyReason(root,dom,value='unsafe') {
 const menu=[...root.querySelectorAll('main select')].find(s=>[...s.options].some(o=>o.value==='harassment'));
 menu.value=value;menu.dispatchEvent(new dom.window.Event('change'));
}
test('a contributor can privately report a clarification without sharing their request wording', async t => {
 const question='Which size did you mean?';
 const row={...own(),requestId:crypto.randomUUID(),revision:3,clarification:question,status:'clarified',canReportClarification:true};
 const posted=[];
 const s={...session(),canModerate:true};
 const {root,dom}=await setup(fakeAPI({session:async()=>s,requests:async()=>[row],
  moderate:async (_session,action)=>{posted.push(structuredClone(action));if(posted.length===1)throw new ApiError('network',0);}}));
 t.after(()=>dom.window.close());
 click(root,'Report or block');
 assert.equal(root.querySelector('blockquote').textContent,question);
 assert.doesNotMatch(root.textContent,/No-salt frijoles|two 15 oz cans/);
 assert.equal(root.querySelector('input[type=checkbox]').checked,false);
 safetyReason(root,dom);click(root,'Send private report');await waitForIdle(root);
 assert.match(root.textContent,/Confirmation is pending/);
 click(root,'Retry same action');await waitForIdle(root);
 assert.deepEqual(posted[1],posted[0]);
 assert.deepEqual(posted[0],{action:'report',clientKey:posted[0].clientKey,reason:'unsafe',
  source:{kind:'clarification',id:row.requestId,revision:3,field:'question'}});
 assert.match(root.textContent,/Private report received/);
});

test('a cook can choose one exact instruction field; blocking sends no excerpt and drops the prior view', async t => {
 const s={...editorSession(),role:'helper',canModerate:true};
 const view={...cookView(),canPropose:false,canReportContent:true,instructions:[{item:'Wraps',amount:'2 packs',rawAmount:'2',unit:'packs',action:'Set two aside.'}]};
 const posted=[];let blocked=false;
 const {root,dom}=await setup(fakeAPI({session:async()=>s,view:async()=>{if(blocked)throw new ApiError('unavailable',404);return view;},
  moderate:async (_session,action)=>{posted.push(structuredClone(action));blocked=action.action==='block';}}));
 t.after(()=>dom.window.close());
 click(root.querySelector('article'),'Report or block');
 const menu=root.querySelector('main label select');menu.value='3';menu.dispatchEvent(new dom.window.Event('change'));
 assert.equal(root.querySelector('blockquote').textContent,'packs');
 root.querySelector('input[type=checkbox]').click();
 safetyReason(root,dom);click(root,'Send private report');await waitForIdle(root);
 assert.equal(posted[0].text,'packs');
 assert.deepEqual(posted[0].source,{kind:'instruction',id:view.grantId,revision:7,field:'unit',index:0});
 click(root.querySelector('article'),'Report or block');
 root.querySelector('input[type=checkbox]').click();
 click(root,'Review blocking this sender');assert.equal(posted.length,1);
 click(root,'Confirm block');await waitForIdle(root);
 assert.deepEqual(posted[1],{clientKey:posted[1].clientKey,action:'block',
  source:{kind:'instruction',id:view.grantId,revision:7,field:'action',index:0}});
 assert.match(root.textContent,/Sender blocked/);assert.doesNotMatch(root.textContent,/Set two aside|Wraps|Tuesday/);
});

test('a moderation review cannot send after the contributor session changes', async t => {
 let current={...session(),canModerate:true};
 const {root,dom}=await setup(fakeAPI({session:async()=>current,requests:async()=>[{...own(),clarification:'Original private question',canReportClarification:true}],
  moderate:async()=>assert.fail('wrong household')}));
 t.after(()=>dom.window.close());
 click(root,'Report or block');current={...current,memberId:'another-member'};
 safetyReason(root,dom);click(root,'Send private report');await waitForIdle(root);
 assert.doesNotMatch(root.textContent,/Original private question/);
 assert.match(root.textContent,/Access has ended/);
});

test('shared wording rejected in a request or cook suggestion returns to the original editable draft', async t => {
 const rejected=()=>{throw new ApiError('content_review_required',422);};
 const a=await setup(fakeAPI({command:rejected}));t.after(()=>a.dom.window.close());
 type(a.dom,'item','Original request');submit(a.root,a.dom);submit(a.root,a.dom);await waitForIdle(a.root);
 assert.equal(a.root.querySelector('#item').value,'Original request');assert.match(a.root.textContent,/Edit the wording/);
 const b=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),sendProposal:rejected}));t.after(()=>b.dom.window.close());
 type(b.dom,'correction','Original correction');submit(b.root,b.dom);await waitForIdle(b.root);
 assert.equal(b.root.querySelector('#correction').value,'Original correction');
 assert.match(b.root.textContent,/Edit the wording/);assert.doesNotMatch(b.root.textContent,/Receipt unconfirmed/);
});

test('moderation negotiates capability, posts a scoped CSRF request and verifies the receipt', async()=>{
 const posted=[];const receiptId=crypto.randomUUID();
 const api=new API(async(path,init)=>{
  if(path==='/v1/session'){
   assert.equal(init.headers['X-Shared-Content-Safety'],'1');return Response.json({...session(),capabilities:['own_requests','shared_content_safety']});
  }
  posted.push({path,init});return Response.json({receiptId,status:'received'});
 });
 const s=await api.session();assert.equal(s.canModerate,true);
 const action={action:'report',clientKey:crypto.randomUUID(),source:{kind:'clarification',id:crypto.randomUUID(),revision:2,field:'question'},reason:'other'};
 await api.moderate(s,action);
 assert.equal(posted[0].path,'/v1/households/household-a/moderation/actions');
 assert.equal(posted[0].init.headers['X-CSRF-Token'],s.csrf);
 assert.equal(posted[0].init.cache,'no-store');assert.deepEqual(JSON.parse(posted[0].init.body),action);
 await assert.rejects(api.moderate({...s,canModerate:false},action));assert.equal(posted.length,1);
 await assert.rejects(new API(async()=>Response.json({receiptId,status:'blocked'})).moderate(s,action));
});

test('a filtered offline request keeps its original wording and returns to an editable draft after reload',async t=>{
 const active={...session(),queueConsent:true,canSetRequestQueue:true};
 const outbox=new Outbox(new IDBFactory()), queued=command();
 const pending={id:queued.clientKey,scope:scopeFor(active),command:queued,createdAt:new Date().toISOString()};
 await outbox.put(pending,active,true);
 let sends=0;
 const api=fakeAPI({session:async()=>active,command:async()=>{sends++;throw new ApiError('content_review_required',422);}});
 const before=await setup(api,'en',outbox);t.after(()=>before.dom.window.close());
 click(before.root,'Retry');await waitForIdle(before.root);assert.equal(sends,1);
 assert.equal((await outbox.list(pending.scope))[0].needsReview,'wording');
 const after=await setup(api,'en',outbox);t.after(()=>after.dom.window.close());
 click(after.root,'Edit this request');await waitForIdle(after.root);
 assert.equal(after.root.querySelector('#item').value,queued.body.originalItem);
 assert.equal((await outbox.list(pending.scope)).length,0);assert.equal(sends,1);
});

test('report controls require a server-identified incoming field as well as a safety-enabled session', async t=>{
 const row={...own(),clarification:'A question already visible in this request'};
 for(const config of [{canModerate:false,canReportClarification:true},{canModerate:true,canReportClarification:false}]){
  const fixture=await setup(fakeAPI({session:async()=>({...session(),canModerate:config.canModerate}),
   requests:async()=>[{...row,canReportClarification:config.canReportClarification}]}));
  t.after(()=>fixture.dom.window.close());assert.doesNotMatch(fixture.root.textContent,/Report or block/);
 }
 const fixture=await setup(fakeAPI({session:async()=>({...editorSession(),canModerate:true}),
  view:async()=>cookView(),receivedProposals:async()=>({proposals:[],nextCursor:null})}));
 t.after(()=>fixture.dom.window.close());assert.doesNotMatch(fixture.root.textContent,/Report or block/);
});

test('posting suspension retains contributor drafts, queued requests, and current household access',async t=>{
 const active={...session(),canSetRequestQueue:true,queueConsent:true},outbox=new Outbox(new IDBFactory());
 const queued=command(),pending={id:queued.clientKey,scope:scopeFor(active),command:queued,createdAt:new Date().toISOString()};
 await outbox.put(pending,active,true);
 let denial='shared_posting_unavailable';
 const {root,dom}=await setup(fakeAPI({session:async()=>active,requests:async()=>[own()],
  command:async()=>{throw new ApiError(denial,403);}}),'en',outbox);t.after(()=>dom.window.close());
 type(dom,'item','Keep this request');submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.match(root.querySelector('[role="status"]').textContent,/Shared posting is unavailable/);
 assert.equal(root.querySelector('#item').value,'Keep this request');
 assert.match(root.textContent,/No-salt frijoles/);
 assert.deepEqual((await outbox.list(pending.scope)).map(r=>r.id),[pending.id]);
 click(root,'Retry');await waitForIdle(root);
 assert.equal(root.querySelector('#item').value,'Keep this request');
 assert.deepEqual((await outbox.list(pending.scope)).map(r=>r.id),[pending.id]);
 denial='access_ended';submit(root,dom);submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Access has ended/);assert.doesNotMatch(root.textContent,/No-salt frijoles|Keep this request/);
 assert.deepEqual(await outbox.list(pending.scope),[]);
});

test('posting suspension keeps cook instructions and reopens an editable suggestion',async t=>{
 const {root,dom}=await setup(fakeAPI({session:async()=>editorSession(),view:async()=>cookView(),
  sendProposal:async()=>{throw new ApiError('shared_posting_unavailable',403);}}));t.after(()=>dom.window.close());
 type(dom,'correction','Keep one portion');submit(root,dom);await waitForIdle(root);
 assert.match(root.textContent,/Current instructions/);assert.match(root.textContent,/Shared posting is unavailable/);
 assert.equal(root.querySelector('#correction').value,'Keep one portion');
 assert.doesNotMatch(root.textContent,/Receipt unconfirmed|Access has ended/);
});

for (const [language, edit, retry, refresh, unavailable] of [
 ['en','Edit','Retry','Refresh','This edit is unavailable. Select Refresh to check Your requests before retrying.'],
 ['es','Editar','Reintentar','Actualizar','No se puede editar esta solicitud ahora. Selecciona Actualizar para revisar Tus solicitudes antes de volver a intentarlo.']
]) {
 for (const mode of ['immediate', 'immediate with storage', 'queued retry']) {
  test(`an unavailable request edit preserves the original retry in ${language} (${mode})`,async t=>{
   const active={...session(),queueConsent:mode!=='immediate',canSetRequestQueue:true};
   const outbox=new Outbox(new IDBFactory()), commands=[];
   let row=own(), connected=true, accepted=false, reads=0;
   const api=fakeAPI({
    session:async()=>{if(!connected)throw new ApiError('network',0);return active;},
    requests:async()=>{reads++;return [row];},
    command:async(_,c)=>{
     commands.push(structuredClone(c));
     if(!accepted)throw new ApiError('unavailable',404);
     row={...row,revision:2,originalItem:c.body.originalItem,ownQuantity:c.body.ownQuantity};
     return row;
    }
   });
   const {root,dom}=await setup(api,language,outbox);t.after(()=>dom.window.close());
   click(root,edit);type(dom,'item','Rolled oats at Harbor Market');type(dom,'amount','400 g');
   connected=mode!=='queued retry';submit(root,dom);submit(root,dom);await waitForIdle(root);
   if(mode==='queued retry'){
    assert.deepEqual(commands,[]);
    connected=true;click(root,retry);await waitForIdle(root);
   }
   assert.equal(root.querySelector('[role=status]').textContent,unavailable);
   assert.equal(root.querySelector('[data-request-id] h3').textContent,own().originalItem);
   assert.equal(commands.length,1);assert.equal(commands[0].kind,'request.edit');
   const original=commands[0], before=reads;
   click(root,refresh);await waitForIdle(root);
   assert.ok(reads>before);assert.deepEqual(commands,[original]);
   assert.equal(root.querySelector('[role=status]').textContent,'');
   accepted=true;
   if(mode==='immediate'){
    assert.match(root.querySelector('form').textContent,/Rolled oats at Harbor Market/);
    assert.match(root.querySelector('form').textContent,/400 g/);
    submit(root,dom);
   }else{
    const [saved]=await outbox.list(scopeFor(active));assert.deepEqual(saved.command,original);
    const reopened=await setup(api,language,outbox);t.after(()=>reopened.dom.window.close());
    click(reopened.root,retry);await waitForIdle(reopened.root);
    assert.equal(reopened.root.querySelector('[data-request-id] h3').textContent,'Rolled oats at Harbor Market');
    assert.deepEqual(await outbox.list(scopeFor(active)),[]);
   }
   await waitForIdle(root);
   assert.deepEqual(commands,[original,original]);
   assert.equal(row.requestId,own().requestId);assert.equal(row.ownQuantity,'400 g');
  });
 }
}

test('a mismatched invitation receipt cannot open a different role or a stray grant',async()=>{
 const reviewedOffer={householdLabel:'Picnic house',role:'helper_read'};
 for(const receipt of [
   {role:'contributor'}, {role:'editor',grantId:'grant'}, {role:'helper'}
 ]){
   const api=new API(async()=>Response.json({householdId:'home',memberId:'member',...receipt}));
   await assert.rejects(api.redeem('invite','csrf',{adultAttestation:true,reviewedOffer}),e=>e.code==='invalid_response');
 }
 const api=new API(async()=>Response.json({householdId:'home',memberId:'member',role:'contributor',grantId:'unreviewed'}));
 await assert.rejects(api.redeem('invite','csrf',{adultAttestation:true,reviewedOffer:{...reviewedOffer,role:'adult_contributor'}}),e=>e.code==='invalid_response');
});

for(const language of ['en','es']){
 test(`an ordinary invitation retries its original household when the join receipt names a different one (${language})`,async t=>{
  const destination='a73adb10-b84d-402b-9619-06560281846b';
  const otherHouse='b54acd22-b84d-402b-9619-06560281846b';
  const dinnerInviteId='9b83e041-60dd-4205-ab09-b540b13cfd3d';
  const offer={householdLabel:'Casa Rosa',role:'adult_contributor'};
  const token=destination+'.'+'k'.repeat(43);
  const dom=new JSDOM('<div id="app"></div>',{url:'https://food.example/invite?lang='+language+(language==='en'?'#token='+token:'&enterCode=1')});
  t.after(()=>dom.window.close());
  const root=dom.window.document.getElementById('app'),calls=[],attempts=[];
  const joined={...session(),household:{id:destination,label:offer.householdLabel}};
  let active=false;
  const api=new API(async(path,options)=>{
   calls.push([options.method,path]);
   if(path==='/v1/invites/preview')return Response.json(offer);
   if(path==='/v1/invites/redeem'){
    attempts.push(JSON.parse(options.body));
    return Response.json({householdId:attempts.length===1?otherHouse:destination.toUpperCase(),memberId:joined.memberId,role:'contributor',dinnerInviteId});
   }
   if(path==='/v1/session'){
    if(options.method==='POST'){
     assert.deepEqual(JSON.parse(options.body),{householdId:destination,scope:'own_requests'});
     active=true;
    }
    return Response.json(active?joined:{authenticated:false});
   }
   if(path==='/v1/auth/session')return Response.json({authenticated:true,available:true,csrf:'identity'});
   assert.equal(path,'/v1/households/'+destination+'/requests/mine');
   return Response.json({requests:[],nextCursor:null});
  });
  const app=new WebApp(root,api,new Outbox(new IDBFactory()),consumeInvitation(dom.window.location,dom.window.history));
  await app.start();
  if(language==='es')type(dom,'invitation',token);
  root.querySelector('#adult-attestation').click();await waitForIdle(root);
  assert.equal(root.querySelector('#invitation-household').textContent,offer.householdLabel);
  type(dom,'invite-alias','Mar');
  const handoff='a[href^="roominthecart://"]';
  assert.equal(root.querySelector(handoff),null);
  const beforeJoin=calls.length;
  submit(root,dom);await waitForIdle(root);
  assert.deepEqual(calls.slice(beforeJoin),[['POST','/v1/invites/redeem']]);
  assert.match(root.querySelector('[role=status]').textContent,language==='en'?/join could not be confirmed/:/No se pudo confirmar si te uniste/);
  click(root,language==='en'?'Retry joining':'Volver a intentar unirme');await waitForIdle(root);
  assert.deepEqual(attempts[0],{token,intent:'join',adultAttestation:true,reviewedOffer:offer,alias:'Mar'});
  assert.deepEqual(attempts[1],attempts[0]);
  assert.equal(root.querySelector(handoff)?.getAttribute('href'),'roominthecart://invitation-dinner/'+dinnerInviteId);
  assert.doesNotMatch(root.querySelector(handoff).getAttribute('href'),new RegExp(token));
  assert.deepEqual(calls.slice(beforeJoin+1),[['POST','/v1/invites/redeem'],['POST','/v1/session'],['GET','/v1/session'],['GET','/v1/auth/session'],['GET','/v1/households/'+destination+'/requests/mine']]);
  assert.match(root.querySelector('[role=status]').textContent,language==='en'?/You joined Casa Rosa/:/Te uniste a Casa Rosa/);
 });
}

for (const [language, label, explanation] of [
  ['en', 'Remove from this browser', /does not withdraw/],
  ['es', 'Eliminar de este navegador', /no retira/]
]) {
  test(`reviewing local retry removal identifies the quantity and preserves the other request (${language})`, async t => {
    const active = {...session(), queueConsent:true};
    const outbox = new Outbox(new IDBFactory());
    const rows = ['2 cans', '5 cans'].map((quantity, i) => {
      const queued = command();
      queued.clientKey += i;
      queued.body.ownQuantity = quantity;
      return {id:queued.clientKey, scope:scopeFor(active), command:queued, createdAt:new Date().toISOString()};
    });
    for (const row of rows) await outbox.put(row, active, true);
    let sends = 0;
    const {root, dom} = await setup(fakeAPI({session:async()=>active, command:async()=>{sends++;}}), language, outbox);
    t.after(() => dom.window.close());
    const firstRemove = root.querySelector('#remove-local-' + rows[0].id);
    assert.equal(dom.window.document.getElementById(firstRemove.getAttribute('aria-describedby')).textContent, 'Beans · 2 cans');
    let accepted = false;
    dom.window.confirm = warning => {
      assert.match(warning, /Beans · 2 cans/);
      assert.match(warning, explanation);
      return accepted;
    };
    click(root, label);
    assert.equal(dom.window.document.activeElement.id, 'remove-local-' + rows[0].id);
    assert.deepEqual(await outbox.list(scopeFor(active)), rows);
    accepted = true;
    click(root, label);
    await waitForIdle(root);
    assert.deepEqual(await outbox.list(scopeFor(active)), [rows[1]]);
    assert.equal(dom.window.document.activeElement.id, 'remove-local-' + rows[1].id);
    assert.equal(sends, 0);
  });
}

test('a change in another tab protects the exact retry under review', async () => {
  const active = {...session(), queueConsent:true}, outbox = new Outbox(new IDBFactory());
  const cmd = command();
  const saved = {id:cmd.clientKey, scope:scopeFor(active), command:cmd, createdAt:new Date().toISOString()};
  await outbox.put(saved, active, true);
  const changed = await outbox.reviewPending(saved.id, saved.scope, 'wording');
  assert.equal(await outbox.removeReviewed(saved, () => true), false);
  assert.equal(await outbox.removeReviewed(changed, () => false), false);
  assert.deepEqual(await outbox.list(saved.scope), [changed]);
});

test('turning off this browser’s queue asks about the current account’s pending copies', async t => {
  let active = {...session(), queueConsent:true, canSetRequestQueue:true};
  const outbox = new Outbox(new IDBFactory());
  const cmd = command(), row = {id:cmd.clientKey, scope:scopeFor(active), command:cmd, createdAt:new Date().toISOString()};
  await outbox.put(row, active, true);
  let writes = 0;
  const {root, dom} = await setup(fakeAPI({session:async()=>active, setRequestQueue:async(_s,on)=>{
    writes++;active={...active,queueConsent:on};
  }}), 'en', outbox);
  t.after(()=>dom.window.close());
  let accepted = false;
  dom.window.confirm = message => { assert.match(message, /Pending copies for this account: 1/); return accepted; };
  click(root, 'Turn off and clear pending requests');await waitForIdle(root);
  assert.equal(writes,0);assert.deepEqual(await outbox.list(row.scope), [row]);
  accepted=true;
  click(root, 'Turn off and clear pending requests');await waitForIdle(root);
  assert.equal(writes,1);assert.deepEqual(await outbox.list(row.scope), []);
});
