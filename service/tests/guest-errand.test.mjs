import test from 'node:test';
import assert from 'node:assert/strict';
import { runInNewContext } from 'node:vm';
import { randomBytes } from 'node:crypto';
import { serveErrandPage } from '../dist/guest-errand-page.js';
import { guestErrand } from '../dist/guest-errand.js';

test('errands accept every English and Spanish starter name without widening free text', async () => {
  const names = ['Milk','Leche','Eggs','Huevos','Tortillas','Bread','Pan','Cheese','Queso','Apples','Manzanas',
    'Bananas','Plátanos','Spinach','Espinaca','Espinacas','Potatoes','Papas','Dry rice','Arroz crudo',
    'Cooked rice','Arroz cocido','Dry beans','Frijoles secos','Cooked beans','Frijoles cocidos'];
  const store = {query:async () => ({rows:[{allowed:true,result:{expires:1}}]})};
  const create = name => guestErrand(store,'fixture','127.0.0.1','create',
    {owner:randomBytes(32).toString('hex'),reviewed:true,items:[{name}]});
  for (const name of names) await create(name);
  await assert.rejects(create('Espinacas · 123 Main St'));
});

// Execute the actual inline script with deterministic network failures, without
// external assets, storage, a network listener or a real access credential.
function openPage(locale = 'en') {
  let html;
  serveErrandPage({setHeader(){},end(body){html=body;}});
  class Element {
    constructor(tag) { this.tag=tag; this.children=[]; this.textContent=''; }
    append(...children) { this.children.push(...children); }
    replaceChildren(...children) { this.children=children; }
    get text() { return this.textContent + this.children.map(node => node.text ?? node).join(''); }
    find(tag) {
      if(this.tag===tag) return this;
      for(const node of this.children) { const found=node.find?.(tag); if(found) return found; }
    }
  }
  const main = new Element('main'), button = new Element('button'), events={}, pending=[], paths=[];
  const script=html.match(/<script nonce="[^"]+">([\s\S]*?)<\/script>/)[1];
  const document={querySelector:name=>name==='main'?main:button,documentElement:{},createElement:tag=>new Element(tag),
    hidden:false,addEventListener(name,fn){events[name]=fn;}};
  runInNewContext(script,{
    location:{hash:'#'+'a'.repeat(64),pathname:'/v1/errand'}, history:{replaceState(){}},
    navigator:{language:locale}, AbortSignal,
    document,
    window:{clearTimeout(){},setTimeout(){},addEventListener(name,fn){events[name]=fn;}},
    fetch(path,init) {
      assert.equal(init.credentials,'omit');
      paths.push(path);
      return new Promise((resolve,reject) => pending.push({resolve,reject}));
    }
  });
  return {main,events,paths,document,async respond(status) {
    const request=pending.shift();
    if(status==='timeout') request.reject(new Error('timeout'));
    else request.resolve({status,ok:status===200,json:async()=>({expires:Date.now()/1000+3600,items:[{name:'Espinacas'}]})});
    await new Promise(resolve => setImmediate(resolve));
  }};
}

test('resuming a suspended tab never shows groceries before rechecking the link', async () => {
  const {main,events,document,respond,paths}=openPage();
  await respond(200);
  assert.match(main.text,/Espinacas/);
  for (const response of [200,410]) {
    document.hidden=true;
    events.visibilitychange();
    assert.equal(main.text,'');
    document.hidden=false;
    events.visibilitychange();
    assert.doesNotMatch(main.text,/Espinacas/);
    await respond(response);
    if (response===200) assert.match(main.text,/Espinacas/);
  }
  assert.match(main.text,/Errand unavailable/);
  assert.deepEqual(paths.map(path=>path.split('/').at(-1)),['open','open','open']);
});

test('a superseded response cannot render after hiding and restoring a guest tab', async () => {
  const {main,events,document,respond}=openPage('es-MX');
  document.hidden=true;
  events.visibilitychange();
  document.hidden=false;
  events.visibilitychange();
  await respond(200);
  assert.doesNotMatch(main.text,/Espinacas/);
  await respond(410);
  assert.match(main.text,/Encargo no disponible/);
});

test('timeouts hide groceries, revalidate on explicit retry and never resend an uncertain reply', async () => {
  const {main,events,paths,respond}=openPage();
  await respond(200);
  main.find('input').onchange();
  events.offline();
  assert.doesNotMatch(main.text,/Espinacas/);
  assert.match(main.text,/Connection interrupted/);
  main.find('button').onclick();
  await respond('timeout');
  assert.doesNotMatch(main.text,/Espinacas/);
  main.find('button').onclick();
  await respond(200);
  assert.equal(main.find('input').checked,true);
  const sending=main.find('form').onsubmit({preventDefault(){}});
  await respond('timeout');
  await sending;
  assert.match(main.text,/reply may have arrived/);
  assert.doesNotMatch(main.text,/Espinacas/);
  main.find('button').onclick();
  await respond(410);
  assert.match(main.text,/Errand unavailable/);
  assert.equal(main.find('button'),undefined);
  assert.deepEqual(paths.map(path=>path.split('/').at(-1)),['open','open','open','reply','open']);
});

test('a late browser read cannot reveal the selection while offline', async () => {
  const {main,events,respond}=openPage('es-MX');
  events.offline();
  await respond(200);
  assert.match(main.text,/Se interrumpió la conexión/);
  assert.doesNotMatch(main.text,/Espinacas/);
  main.find('button').onclick();
  await respond(410);
  assert.match(main.text,/Encargo no disponible/);
});
