import test from 'node:test';
import assert from 'node:assert/strict';
import {JSDOM} from 'jsdom';
import {IDBFactory} from 'fake-indexeddb';
import {WebApp} from '../dist/app.js';
import {API} from '../dist/api.js';
import {Outbox} from '../dist/outbox.js';
import {waitForIdle} from './fixtures/wait-for-idle.mjs';

const first={shopId:'private-first-id',createdAt:'2026-11-12T16:00:00Z',nextShopOnly:false};
const second={shopId:'private-second-id',createdAt:'2026-11-12T16:00:30Z',nextShopOnly:true};
const copy={
  en:{current:'Accepting this pickup',next:'Next shop only',timing:'Intended trip · Next shop',pending:'Awaiting shopper review',
    edit:'Edit',back:'Back to edit',review:'Review request',send:'Send request',retry:'Retry send',withdraw:'Withdraw',
    cancel:'Cancel',confirm:'Confirm withdrawal',withdrawn:'Withdrawn',missing:'Specific pickup details are unavailable here.',
    ambiguous:'Other pickups show these same details.',hint:'Some pickups have the same details.'},
  es:{current:'Acepta solicitudes para este pedido',next:'Solo para la próxima compra',timing:'Compra prevista · Próxima compra',pending:'Pendiente de revisión por quien hace la compra',
    edit:'Editar',back:'Volver a editar',review:'Revisar solicitud',send:'Enviar solicitud',retry:'Reintentar envío',withdraw:'Retirar',
    cancel:'Cancelar',confirm:'Confirmar retirada',withdrawn:'Retirada',missing:'Aquí no están disponibles los detalles de este pedido.',
    ambiguous:'Hay otros pedidos con estos mismos datos.',hint:'Algunos pedidos tienen los mismos datos.'}
};

function fixture(){
  const state={pickups:[first,second],requests:[],writes:[],accepted:new Map(),
    offline:false,dropReply:false,actor:'contributor-a',recordVisible:true,requestsStatus:200};
  const api=new API(async(path,init)=>{
    if(state.offline)throw new Error('Disconnected before request');
    if(path==='/v1/session')return Response.json({
      authenticated:true,role:'contributor',memberId:state.actor,household:{id:'family',label:'Household'},
      shopId:state.pickups.length===1?state.pickups[0].shopId:null,selectionRequired:state.pickups.length>1,
      nextShopOnly:state.pickups.length===1&&state.pickups[0].nextShopOnly,enrolled:true,queueConsent:false,
      capabilities:['own_requests'],csrf:'test',replayWindow:{id:'window',expiresAt:'2099-01-01T00:00:00Z'}
    });
    if(path==='/v1/households/family/requests/mine'){
      if(state.requestsStatus!==200)return Response.json({error:{code:'unavailable'}},{status:state.requestsStatus});
      return Response.json({requests:state.recordVisible&&state.actor==='contributor-a'?state.requests:[],nextCursor:null});
    }
    if(path==='/v1/households/family/requests/pickups')return Response.json({
      shops:state.pickups.map(p=>({...p,store:'Confidential market',shopperAlias:'Private shopper'})),nextCursor:null
    });
    assert.equal(path,'/v1/households/family/commands');
    const c=JSON.parse(init.body);
    state.writes.push(c);
    let receipt=state.accepted.get(c.clientKey);
    if(!receipt){
      const request=c.kind==='request.send'?{
        requestId:'author-receipt',shopId:c.shopId,revision:1,originalItem:c.body.originalItem,ownQuantity:c.body.ownQuantity,
        route:c.body.route,authoredAt:c.body.authoredAt,receivedAt:'2026-11-12T17:00:00Z',status:'pending',ownActionAllowed:true
      }:{...state.requests[0],revision:2,status:'withdrawn',ownActionAllowed:false};
      state.requests=[request];
      receipt={kind:c.kind,operationId:'op-'+state.accepted.size,request};
      state.accepted.set(c.clientKey,receipt);
    }
    if(state.dropReply){state.dropReply=false;throw new Error('Response lost after commit');}
    return Response.json(receipt);
  });
  return {state,api};
}

async function openPage(t,api,lang){
  const dom=new JSDOM('<main id="app"></main>',{url:'https://fixture.test/requests?lang='+lang});
  t.after(()=>dom.window.close());
  const root=dom.window.document.getElementById('app');
  const app=new WebApp(root,api,new Outbox(new IDBFactory()));
  await app.start();
  return {app,root,dom,
    card:()=>root.querySelector('[data-request-id="author-receipt"]'),
    click:(text,within=root)=>{
      const button=[...within.querySelectorAll('button')].find(b=>b.textContent===text);
      assert.ok(button,text);button.click();
    },
    enter:(id,value,event='input')=>{
      const field=root.querySelector('#'+id);assert.ok(field,id);
      field.value=value;field.dispatchEvent(new dom.window.Event(event,{bubbles:true}));
    }
  };
}

for(const [lang,labels] of Object.entries(copy)){
  for(const failure of ['offline','lost reply']){
    test(lang+' contributor recognizes the original pickup after '+failure+', reopen and withdrawal',async t=>{
      const {api,state}=fixture();
      const page=await openPage(t,api,lang);
      const {root}=page;
      const options=[...root.querySelector('#request-pickup').options].slice(1);
      assert.ok(options[0].text.includes(labels.current));
      assert.ok(options[1].text.includes(labels.next));
      assert.equal(options[0].text.split(' · ')[1],options[1].text.split(' · ')[1]);
      assert.equal(root.querySelector('#pickup-choice-hint'),null);
      page.enter('request-pickup',second.shopId,'change');
      page.enter('item','Avena');page.enter('amount','1 bolsa');page.click(labels.review);
      page.click(labels.back);assert.equal(root.querySelector('#request-pickup').value,second.shopId);
      page.enter('amount','2 bolsas');page.click(labels.review);
      const form=()=>root.querySelector('form').textContent;
      assert.ok(form().includes(labels.next));assert.ok(form().includes(labels.timing));assert.ok(form().includes('2 bolsas'));
      state.offline=failure==='offline';state.dropReply=failure==='lost reply';
      page.click(labels.send);await waitForIdle(root);
      assert.ok(form().includes(labels.retry));assert.ok(form().includes(labels.next));assert.ok(form().includes('2 bolsas'));
      assert.equal(state.accepted.size,failure==='offline'?0:1);
      assert.equal([...root.querySelectorAll('button')].find(b=>b.textContent===labels.back).disabled,failure==='lost reply');

      state.offline=false;state.pickups.reverse();
      const during=await openPage(t,api,lang);
      assert.equal(Boolean(during.card()),failure==='lost reply');
      const before=state.writes.length;
      await page.app.start();assert.equal(state.writes.length,before);
      page.click(labels.retry);await waitForIdle(root);
      assert.equal(state.accepted.size,1);
      if(failure==='lost reply')assert.deepEqual(state.writes[1],state.writes[0]);
      const original=state.writes[0];
      assert.equal(original.shopId,second.shopId);assert.equal(original.body.route,'next');
      assert.equal(original.body.ownQuantity,'2 bolsas');
      for(const detail of ['Avena','2 bolsas',labels.next])assert.ok(root.querySelector('[role=status]').textContent.includes(detail),detail);
      const reopened=await openPage(t,api,lang);
      for(const detail of ['Avena','2 bolsas',labels.next,labels.timing,labels.pending])assert.ok(reopened.card().textContent.includes(detail),detail);
      assert.doesNotMatch(reopened.root.textContent,/Confidential market|Private shopper|private-second-id|private-first-id/);
      reopened.click(labels.edit,reopened.card());
      assert.ok(reopened.root.querySelector('form').textContent.includes(labels.next));
      reopened.click(labels.withdraw,reopened.card());
      const group=()=>reopened.root.querySelector('#withdraw-confirmation');
      for(const detail of ['2 bolsas',labels.next,labels.timing])assert.ok(group().textContent.includes(detail));
      assert.equal(reopened.dom.window.document.activeElement,group());
      reopened.click(labels.cancel,group());assert.equal(state.accepted.size,1);
      assert.ok(reopened.card().textContent.includes(labels.pending));

      state.pickups=[first];
      await reopened.app.start();
      assert.ok(reopened.card().textContent.includes(labels.missing));
      assert.ok(reopened.card().textContent.includes(labels.timing));
      assert.ok(!reopened.card().textContent.includes(labels.current));
      reopened.click(labels.withdraw,reopened.card());
      assert.ok(group().textContent.includes(labels.missing));
      reopened.click(labels.confirm,group());await waitForIdle(reopened.root);
      assert.equal(state.writes.at(-1).shopId,second.shopId);
      assert.equal(state.writes.at(-1).body.requestId,'author-receipt');
      assert.equal(state.requests[0].status,'withdrawn');
      assert.ok(reopened.card().textContent.includes(labels.withdrawn));
      assert.ok(reopened.card().textContent.includes(labels.missing));

      state.actor='other-member';
      await reopened.app.start();
      assert.equal(reopened.card(),null);assert.doesNotMatch(reopened.root.textContent,/Avena|2 bolsas/);
    });
  }

  test(lang+' discloses matching pickup descriptions and drops unavailable receipt and editor',async t=>{
    const {api,state}=fixture();
    state.pickups=[first,{...second,nextShopOnly:false}];
    state.requests=[{requestId:'author-receipt',shopId:second.shopId,revision:1,originalItem:'Private rice',ownQuantity:'2 bags',
      route:'next',authoredAt:first.createdAt,receivedAt:second.createdAt,status:'pending',ownActionAllowed:true}];
    const page=await openPage(t,api,lang);
    assert.ok(page.root.querySelector('#pickup-choice-hint').textContent.includes(labels.hint));
    assert.ok(page.card().textContent.includes(labels.ambiguous));
    assert.ok(!/Option [12]|Opción [12]/.test(page.card().textContent));
    page.click(labels.edit,page.card());page.click(labels.review);
    assert.ok(page.root.querySelector('form').textContent.includes(labels.ambiguous));
    state.requestsStatus=404;await page.app.start();
    assert.equal(page.card(),null);assert.doesNotMatch(page.root.textContent,/Private rice|2 bags/);
    state.requestsStatus=200;state.recordVisible=false;await page.app.start();
    assert.equal(page.card(),null);
  });
}

test('a single pickup losing current eligibility is reviewed again with current details', async t=>{
  const {state,api}=fixture();
  state.pickups=[first];
  const page=await openPage(t,api,'en');
  page.enter('item','Oats');page.click('Review request');
  assert.ok(page.root.querySelector('form').textContent.includes(copy.en.current));
  state.pickups=[{...first,nextShopOnly:true}];
  page.click('Send request');await waitForIdle(page.root);
  assert.equal(state.writes.length,0);
  assert.ok(page.root.querySelector('form').textContent.includes(copy.en.next));
  assert.ok(page.root.querySelector('form').textContent.includes(copy.en.timing));
  page.click('Send request');await waitForIdle(page.root);
  assert.deepEqual(state.writes.map(c=>[c.shopId,c.body.route]),[[first.shopId,'next']]);
  assert.ok(page.card().textContent.includes(copy.en.next));
});
