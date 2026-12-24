import assert from 'node:assert/strict';
import test from 'node:test';
import { chromium } from 'playwright-core';
import { preview } from 'vite';

test('a phone recipient can shop, cook and start another dinner without sending any checks', async t => {
  const server = await preview({preview: {port: 0, host: '127.0.0.1'}});
  t.after(() => server.close());
  const origin = 'http://127.0.0.1:' + server.httpServer.address().port;
  const browser = await chromium.launch({channel: 'chrome', executablePath: process.env.CHROME_BIN});
  t.after(() => browser.close());
  const context = await browser.newContext({
    viewport: {width: 360, height: 760}, isMobile: true, hasTouch: true, locale: 'es-MX'
  });
  const page = await context.newPage();
  const requests = [];
  await page.route('**/*', route => {
    const url = new URL(route.request().url());
    requests.push(url.pathname);
    return url.origin === origin && !url.pathname.startsWith('/v1/') ? route.continue() : route.abort();
  });
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', {value: {writeText: async text => { window.copiedList = text; }}});
  });
  await page.goto(origin + '/dinner/d05#token=fictional');
  await page.getByRole('heading', {name: 'Tacos de carne molida y elote'}).waitFor();
  assert.equal(page.url(), origin + '/dinner/d05');
  const servings = await page.getByRole('combobox').boundingBox();
  assert.ok(servings && servings.height >= 44 && servings.width >= 44);
  await page.getByRole('combobox').selectOption('3');
  await page.getByRole('checkbox', {name: /Granos de maíz/}).check();
  await page.getByRole('button', {name: /Copiar lo que falta/}).click();
  await page.getByText('Lista copiada.').waitFor();
  assert.equal(await page.evaluate(() => window.copiedList), 'Carne molida de res cruda · 12 oz\nTortillas · 6');
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0);
  await page.locator('summary').click();
  await page.locator('a[href="/dinner/d16"]').click();
  await page.locator('h1').waitFor();
  assert.equal(page.url(), origin + '/dinner/d16');
  assert.equal(await page.getByRole('combobox').inputValue(), '2');
  assert.equal(await page.locator('input:checked').count(), 0);
  await page.getByRole('button', {name: 'English'}).click();
  assert.equal(await page.locator('h1').innerText(), 'Spinach and egg wraps');
  assert.ok(requests.every(p => /^\/(dinner\/d(05|16)|assets\/[^/]+|brand-cart\.svg|icon\.png|apple-touch-icon\.png)$/.test(p)), requests.join(', '));
});
