import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { JSDOM, loadApplication } from './support/source-dom-loader.mjs';
import { publicDishes } from '../dist/public-dishes.js';
import { mountPublicDinner } from '../dist/public-dinner.js';

function recipient(path, lang = 'en-US', iphone = false) {
  const dom = new JSDOM('<div id="app"></div>', {url: 'https://api.roominthecart.com' + path});
  const { window } = dom;
  Object.defineProperty(window.navigator, 'language', {value: lang});
  if (iphone) Object.defineProperty(window.navigator, 'userAgent', {value: 'iPhone'});
  const denied = () => { throw new Error('Unexpected session or storage access'); };
  for (const key of ['localStorage', 'sessionStorage', 'indexedDB', 'fetch']) Object.defineProperty(window, key, { get: denied });
  Object.defineProperty(window.document, 'cookie', { get: denied, set: denied });
  const root = window.document.querySelector('#app');
  return { dom, root, window };
}

function scale(root, count) {
  const select = root.querySelector('select');
  select.value = String(count);
  select.dispatchEvent(new root.ownerDocument.defaultView.Event('change'));
}

test('deployment and real app entry reserve all dinner paths, even invalid links, before account entry', () => {
  const config = JSON.parse(readFileSync(new URL('../../vercel.json', import.meta.url)));
  assert.ok(config.rewrites.some(r => r.source === '/dinner/:path*' && r.destination === '/index.html'));
  for (const path of ['/dinner/d05/', '/dinner/d99', '/dinner/d01/private', '/dinner', '/dinner/toString', '/dinner/%6401']) {
    const {dom, root, window} = recipient(path + '?user=hidden#token=secret', 'es-MX', true);
    assert.equal(loadApplication(dom, {}).app, undefined);
    const valid = path === '/dinner/d05/';
    assert.equal(window.location.href, 'https://api.roominthecart.com/dinner' + (valid ? '/d05' : ''));
    assert.equal(root.querySelector('h1').textContent, valid ? 'Tacos de carne molida y elote' : 'Receta no disponible');
    assert.doesNotMatch(root.innerHTML, /secret|hidden#|private|token=|user=/);
    assert.equal(root.querySelector('a[href^="roominthecart:"]')?.href, valid ? 'roominthecart://dinner/d05' : undefined);
    window.close();
  }
  for (const path of ['/', '/view', '/invite', '/requests', '/dinners', '/help', '/v1/dinner']) {
    const {root, window} = recipient(path);
    assert.equal(mountPublicDinner(root), false);
    window.close();
  }
});

test('every original has both languages, public fields only, scalable directions and another dinner', () => {
  assert.deepEqual(publicDishes.map(d => d.id), Array.from({length: 28}, (_, i) => 'd' + String(i + 1).padStart(2, '0')));
  for (const dish of publicDishes) {
    assert.deepEqual(Object.keys(dish).sort(), ['id','items','minutes','serves','steps','title']);
    for (const item of dish.items) {
      assert.deepEqual(Object.keys(item).sort(), ['d','n','name','unit']);
      assert.ok(item.d > 0 && item.n > 0);
    }
    for (const label of [dish.title, ...dish.steps, ...dish.items.map(i => i.name)]) {
      assert.deepEqual(Object.keys(label).sort(), ['en', 'es']);
      assert.ok(label.en.trim() && label.es.trim());
    }
    for (const lang of ['en','es']) {
      const {root, window} = recipient('/dinner/' + dish.id, lang);
      assert.ok(mountPublicDinner(root));
      assert.equal(window.document.documentElement.lang, lang);
      assert.equal(root.querySelector('h1').textContent, dish.title[lang]);
      assert.equal(root.querySelectorAll('input').length, dish.items.length);
      assert.deepEqual([...root.querySelectorAll('li')].map(li => li.textContent), dish.steps.map(s => s[lang]));
      assert.equal(root.querySelectorAll('details a').length, publicDishes.length - 1);
      assert.equal(root.querySelector('a[href^="roominthecart:"]'), null);
      scale(root, 3);
      assert.doesNotMatch(root.querySelector('ol').textContent, /two (bowls|plates|slices)|four (warm |ready-to-eat )?tortillas|half the salsa|dos (tazones|platos|rebanadas)|cuatro tortillas|mitad de la salsa/i);
      window.close();
    }
  }
});

test('a shopper scales tacos, checks corn, switches language, copies only what is missing and rechecks after resizing', async () => {
  const {root, window} = recipient('/dinner/d05');
  mountPublicDinner(root);
  const copies = [];
  Object.defineProperty(window.navigator, 'clipboard', {value: {writeText: async value => copies.push(value)}});
  scale(root, 3);
  assert.deepEqual([...root.querySelectorAll('strong')].map(e => e.textContent), ['12 oz', '3/4 cup', '6']);
  assert.match(root.textContent, /160°F/);
  root.querySelectorAll('input')[1].click();
  root.querySelector('header button').click();
  assert.equal(root.querySelector('select').value, '3');
  assert.ok(root.querySelectorAll('input')[1].checked);
  assert.equal(window.location.pathname, '/dinner/d05');
  root.querySelector('.primary').click();
  await Promise.resolve();
  assert.deepEqual(copies, ['Carne molida de res cruda · 12 oz\nTortillas · 6']);
  assert.match(root.querySelector('[role=status]').textContent, /copiada/);
  for (const box of root.querySelectorAll('input:not(:checked)')) box.click();
  assert.ok(root.querySelector('.primary').disabled);
  scale(root, 5);
  assert.equal(root.querySelectorAll(':checked[type=checkbox]').length, 0);
  assert.match(root.textContent, /1 1\/4 tazas/);
  assert.match(root.querySelector('[role=status]').textContent, /Vuelve a marcar/);
  window.close();
});

test('denied clipboard has selectable fallback and changing the list clears stale output', async () => {
  const {root, window} = recipient('/dinner/d28');
  mountPublicDinner(root);
  scale(root, 1);
  root.querySelector('input').click();
  root.querySelector('.primary').click();
  await Promise.resolve();
  const manual = root.querySelector('textarea');
  assert.equal(manual.hidden, false);
  assert.equal(manual.value, 'Sliced bread · 2 slices');
  assert.equal(manual.selectionEnd, manual.value.length);
  root.querySelector('input').click();
  assert.ok(manual.hidden);
  assert.equal(manual.value, '');
  window.close();
});
