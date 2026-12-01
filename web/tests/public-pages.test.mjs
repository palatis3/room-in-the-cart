import assert from 'node:assert/strict';
import test from 'node:test';
import { JSDOM } from 'jsdom';
import { readFileSync } from 'node:fs';
import { mountPublicPage, operatorSupportURL, operatorDisplayName, publicPageKey } from '../dist/public-pages.js';
import { publicPages } from '../dist/public-pages-content.js';
import { publicSiteConfiguration } from '../dist/public-site-configuration.js';

const setup = (path, language = 'en-US', configuration) => {
  const dom = new JSDOM('<div id="app"></div>', { url: 'https://review.grocery-app.com' + path });
  Object.defineProperty(dom.window.navigator, 'language', { value: language });
  const root = dom.window.document.getElementById('app');
  return { dom, root, mounted: mountPublicPage(root, configuration) };
};

test('public routes are exact and do not claim invited or private routes', () => {
  for (const route of ['about', 'help', 'privacy', 'terms', 'support']) {
    assert.equal(publicPageKey('/' + route), route);
    assert.equal(publicPageKey('/' + route + '/'), route);
  }
  for (const path of ['/', '/requests', '/invite', '/view', '/v1/help', '/about/private', '/help/private', '/HELP']) {
    const { root, mounted } = setup(path);
    assert.equal(mounted, false); assert.equal(root.children.length, 0);
  }
});

test('every public page renders both languages, one main, named navigation and accessible sections', () => {
  for (const key of Object.keys(publicPages)) for (const language of ['en', 'es']) {
    const { dom, root, mounted } = setup('/' + key + '?lang=' + language);
    assert.equal(mounted, true);
    assert.equal(dom.window.document.documentElement.lang, language);
    assert.equal(root.querySelector('.public-footer a').getAttribute('href'), '/requests?lang=' + language);
    assert.equal(root.querySelectorAll('main').length, 1);
    assert.equal(root.querySelectorAll('h1').length, 1);
    assert.equal(root.querySelector('h1').textContent, publicPages[key].title[language]);
    assert.equal(root.querySelector('nav a[aria-current="page"]').pathname, '/' + key);
    assert.equal(root.querySelectorAll('.public-article').length, publicPages[key].sections.length);
    for (const section of root.querySelectorAll('.public-article')) assert.ok(dom.window.document.getElementById(section.getAttribute('aria-labelledby')));
    assert.ok(root.querySelector('label[for="public-language"]'));
    assert.equal(root.querySelector('.public-skip').hash, '#public-main');
    if (key === 'help') assert.equal(root.querySelector('[role=note]'), null);
    assert.equal(root.querySelector('.public-contents') !== null, publicPages[key].sections.length > 0);
    const page = publicPages[key];
    for (const copy of [page.title, page.lead, ...page.sections.flatMap(section => [section.title, ...section.paragraphs]), ...(page.notice ? [page.notice] : [])]) {
      assert.deepEqual(Object.keys(copy).sort(), ['en', 'es']);
      assert.ok(copy.en.trim()); assert.ok(copy.es.trim());
    }
  }
});

for (const route of ['help', 'about', 'privacy', 'terms', 'support']) test('public ' + route + ' never calls account APIs, reads credentials or opens browser storage', t => {
  const dom = new JSDOM('<div id="app"></div>', { url: 'https://review.grocery-app.com/' + route + '?token=query-secret#token=fragment-secret' });
  dom.window.fetch = () => { throw new Error('Public pages must not fetch'); };
  const previousFetch = globalThis.fetch;
  globalThis.fetch = () => { throw new Error('Public pages must not fetch'); };
  t.after(() => { globalThis.fetch = previousFetch; });
  for (const name of ['localStorage', 'sessionStorage', 'indexedDB']) Object.defineProperty(dom.window, name, { get() { throw new Error('Public pages must not access storage'); } });
  Object.defineProperty(dom.window.document, 'cookie', { get() { throw new Error('Public pages must not read cookies'); } });
  const root = dom.window.document.getElementById('app');
  assert.equal(mountPublicPage(root), true);
  assert.equal(dom.window.location.href, 'https://review.grocery-app.com/' + route + '?lang=en');
  assert.doesNotMatch(root.textContent, /query-secret|fragment-secret/);
  assert.equal(root.querySelectorAll('script,iframe,form,textarea').length, 0);
  const fields = Array.from(root.querySelectorAll('input'));
  if (route === 'help') {
    assert.equal(fields.length, 1);
    assert.equal(fields[0].type, 'search');
    fields[0].value = 'sample help search';
    fields[0].dispatchEvent(new dom.window.Event('input'));
    assert.equal(dom.window.location.search, '?lang=en');
  } else {
    assert.equal(fields.length, 0);
  }
  assert.equal(root.querySelectorAll('a[href*="token"]').length, 0);
});

test('language selection updates public links, text and address without losing focus or storing data', () => {
  const { dom, root } = setup('/privacy', 'es-US');
  assert.equal(dom.window.document.documentElement.lang, 'es');
  const select = root.querySelector('select'); select.value = 'en'; select.dispatchEvent(new dom.window.Event('change'));
  assert.equal(dom.window.location.search, '?lang=en');
  assert.equal(root.querySelector('h1').textContent, 'Privacy and data');
  assert.equal(dom.window.document.activeElement.id, 'public-language');
  for (const link of root.querySelectorAll('.public-navigation a')) assert.equal(link.search, '?lang=en');
  assert.equal(root.querySelector('.public-footer a').getAttribute('href'), '/requests?lang=en');
  assert.equal(dom.window.localStorage.length, 0);
});

test('policy bookmarks open the published policy or Apple license and retain a safe route back', () => {
  const config = JSON.parse(readFileSync(new URL('../../config/public-contact.json', import.meta.url), 'utf8'));
  for (const language of ['en', 'es']) for (const route of ['privacy', 'terms']) {
    const { root, dom } = setup('/' + route + '?token=private&lang=' + language + '#public-section-4');
    const resource = root.querySelector('main .public-resource');
    assert.equal(resource.href, route === 'privacy'
      ? config.releaseSupportPagesOrigin + '/privacy?lang=' + language
      : 'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/');
    assert.equal(resource.rel, 'noreferrer');
    assert.equal(resource.target, '');
    assert.equal(dom.window.location.search, '?lang=' + language);
    assert.equal(dom.window.location.hash, '');
    assert.ok(root.querySelector('main a[href="/support?lang=' + language + '"]'));
    if (route === 'terms') {
      const destination = root.querySelector('main a[href*="#public-section-3"]');
      const support = setup(destination.pathname + destination.search + destination.hash);
      const topic = support.dom.window.document.activeElement;
      assert.equal(topic.querySelector('h2').textContent, language === 'en' ? 'Membership help' : 'Ayuda con la membresía');
      for (const phrase of language === 'en'
        ? ['Restore Purchases', 'renews automatically', 'does not cancel your Apple subscription']
        : ['Restaurar compras', 'se renueva automáticamente', 'no cancela tu suscripción de Apple']) {
        assert.ok(topic.textContent.includes(phrase), phrase);
      }
    }
    assert.equal(root.querySelector('footer a').getAttribute('href'), '/requests?lang=' + language);
    assert.doesNotMatch(root.textContent, /still pending|staging hosting|siguen pendientes|alojamiento de pruebas/i);
    const select = root.querySelector('select');
    const other = language === 'en' ? 'es' : 'en';
    select.value = other; select.dispatchEvent(new dom.window.Event('change'));
    assert.equal(root.querySelector('main .public-resource').search, route === 'privacy' ? '?lang=' + other : '');
    assert.equal(dom.window.document.activeElement.id, 'public-language');
  }
});

test('support offers the configured address and the published bilingual support page', () => {
  const support = setup('/support').root;
  assert.equal(support.querySelector('.public-contact').href, 'mailto:hello@roominthecart.com');
  assert.equal(support.querySelector('.public-contact').textContent, 'Email support · hello@roominthecart.com');
  assert.equal(support.querySelector('[role=note]'), null);
  assert.doesNotMatch(support.textContent, /support destination has not been configured|guaranteed savings|successful purchase/);
  const unconfigured = setup('/support', 'en-US', { operatorSupportURL: null }).root;
  assert.match(unconfigured.querySelector('[role=note]').textContent, /visit the support website/);
  for (const language of ['en', 'es']) for (const configuration of [undefined, { operatorSupportURL: null }]) {
    const resource = setup('/support?lang=' + language, 'en-US', configuration).root.querySelector('.public-resource');
    assert.equal(resource.href, 'https://help.roominthecart.com/support?lang=' + language);
    assert.equal(resource.rel, 'noreferrer');
  }
  assert.equal(unconfigured.querySelector('.public-contact'), null);
});

test('offline native privacy retains translated explanations of reviewed household and online actions', () => {
  const catalog = JSON.parse(readFileSync(new URL('../../ios/Features/Help/Help.xcstrings', import.meta.url), 'utf8')).strings;
  const native = readFileSync(new URL('../../ios/Features/Help/HelpView.swift', import.meta.url), 'utf8');
  const privacy = native.slice(native.indexOf('struct HelpPrivacyView'), native.indexOf('struct HelpSupportView'));
  const scopes = ['If you report household content', 'If you request a private review', 'The household service saves a shopper', 'When you confirm a receipt', 'If the household receipt save', 'Saving a draft during line review', 'For optional online language help',
    'You can search the USDA FoodKeeper', 'When online assistance is available',
    'When you save a recipe in Household Tonight', 'When you share a reaction to a meal', 'Looking up a barcode in Open Food Facts',
    'If product references are available', 'If last calls are available', 'When you choose Read recipe',
    'The household service counts online', 'Deleting your account erases', 'If Apple requires an age range',
    'If Apple tells Room in the Cart', 'When Resend delivers'];
  for (const language of ['en', 'es']) {
    const translated = [];
    for (const scope of scopes) {
      const key = Object.keys(catalog).find(value => value.startsWith(scope));
      assert.ok(key && privacy.includes('helpText("' + key + '")'), scope);
      const unit = catalog[key].localizations[language].stringUnit;
      assert.equal(unit.state, 'translated');
      assert.ok(unit.value.trim(), language + ' ' + scope);
      translated.push(unit.value);
    }
    const text = translated.join(' ');
    assert.match(text, language === 'en'
      ? /visitor IP addresses and logs for three years/
      : /direcciones IP de los visitantes y los registros de visitas durante tres años/);
    assert.doesNotMatch(text, /Raw voice recordings are not retained or uploaded|no conserva ni sube las grabaciones/i);
  }
});

test('only a configured public HTTPS contact appears and unsafe configuration is never made clickable', () => {
  for (const raw of [null, '', 'http://support.grocery-app.com', 'javascript:alert(1)', 'https://person:secret@support.grocery-app.com', 'https://support.invalid', 'https://example.com', '$(SUPPORT_URL)', ' https://support.grocery-app.com']) {
    assert.equal(operatorSupportURL(raw), null);
    assert.equal(setup('/support', 'en-US', { operatorSupportURL: raw }).root.querySelector('.public-contact'), null);
  }
  const { root } = setup('/support?lang=es', 'en-US', { operatorSupportURL: 'https://support.grocery-app.com/contact' });
  assert.equal(root.querySelector('.public-contact').href, 'https://support.grocery-app.com/contact');
  assert.equal(root.querySelector('.public-contact').textContent, 'Contactar con soporte');
  assert.equal(root.querySelector('[role=note]'), null);
  assert.doesNotMatch(root.textContent, /No se ha configurado un destino/);
});

test('support mailto accepts only a bare address with no headers, query or encoded payload', () => {
  const url = operatorSupportURL('mailto:hello@roominthecart.com');
  assert.equal(url.href, 'mailto:hello@roominthecart.com');
  assert.equal(url.search, ''); assert.equal(url.hash, '');
  for (const raw of ['mailto:hello@roominthecart.com?', 'mailto:hello@roominthecart.com#', 'mailto:hello@roominthecart.com?subject=hello', 'mailto:hello@roominthecart.com?bcc=another@roominthecart.com', 'mailto:hello@roominthecart.com\r\nBcc:another@roominthecart.com', 'mailto:hello%0d%0a@roominthecart.com', 'mailto:hello@roominthecart.com#body', 'mailto:hello..another@roominthecart.com', 'mailto:hello@-roominthecart.com', 'mailto:hello@roominthecart..com', 'mailto:hello@roominthecart.com,another@roominthecart.com']) {
    assert.equal(operatorSupportURL(raw), null, raw);
    assert.equal(setup('/support', 'en-US', { operatorSupportURL: raw }).root.querySelector('.public-contact'), null);
  }
});

test('supplied operator identity appears on both policy pages in both languages and matches native public defaults', () => {
  const canonical = JSON.parse(readFileSync(new URL('../../config/public-contact.json', import.meta.url), 'utf8'));
  assert.equal(publicSiteConfiguration.operatorName, canonical.operatorName);
  assert.equal(publicSiteConfiguration.operatorSupportURL, 'mailto:' + canonical.supportEmail);
  assert.equal(operatorDisplayName('Venture House Group LLC'), 'Venture House Group LLC');
  for (const route of ['privacy', 'terms']) for (const language of ['en', 'es']) {
    const { root } = setup('/' + route + '?lang=' + language);
    assert.match(root.querySelector('.public-operator').textContent, /Venture House Group LLC/);
    assert.doesNotMatch(root.textContent, /operating legal identity.*pending|operator identity.*pending|identidad legal del operador.*pendiente/);
  }
  for (const raw of [null, '', ' Venture House Group LLC', 'Venture House Group LLC ', 'Venture\nHouse Group LLC', 'Venture\tHouse Group LLC', 'Venture\0House Group LLC', 'Venture\u202eHouse Group LLC', 'Venture\u2028House Group LLC', '$(OPERATOR_NAME)', 'a'.repeat(301)]) {
    assert.equal(operatorDisplayName(raw), null);
    assert.equal(setup('/privacy', 'en-US', { operatorSupportURL: null, operatorName: raw }).root.querySelector('.public-operator'), null);
  }
});

test('the overview uses the chosen language for its real app screen, guide and public links', () => {
  const { dom, root } = setup('/about/?lang=en&token=private#invitation');
  for (const [language, locale] of [['en','en-US'], ['es','es-MX']]) {
    const select = root.querySelector('#public-language');
    select.value = language;
    select.dispatchEvent(new dom.window.Event('change'));
    assert.equal(dom.window.location.pathname + dom.window.location.search, '/about?lang=' + language);
    assert.equal(dom.window.location.hash, '');
    assert.equal(dom.window.document.activeElement.id, 'public-language');
    assert.equal(root.querySelectorAll('h1').length, 1);
    const requests = root.querySelector('header a[href^="/requests"]');
    assert.equal(requests.getAttribute('href'), '/requests?lang=' + language);
    assert.equal(requests.textContent, language === 'en' ? 'Open household requests' : 'Abrir solicitudes del hogar');
    const photo = root.querySelector('figure img');
    assert.equal(photo.getAttribute('src'), '/overview/compare-packs-' + locale + '.jpg');
    assert.match(photo.alt, /\$6\.40.*\$5\.40/);
    assert.ok(readFileSync(new URL('../public' + photo.getAttribute('src'), import.meta.url)).length > 0);
    const guide = root.querySelector('main a');
    assert.equal(guide.getAttribute('href'), '/help?lang=' + language + '#public-section-1');
    const help = setup(guide.pathname + guide.search + guide.hash);
    assert.equal(help.root.querySelector(guide.hash + ' h2').textContent, language === 'en' ? 'Compare two packs' : 'Comparar dos paquetes');
    const footer = root.querySelector('.overview-footer');
    assert.match(footer.textContent, /Venture House Group LLC/);
    assert.deepEqual([...footer.querySelectorAll('nav a')].map(a=>a.getAttribute('href')),
      ['help','support','privacy','terms'].map(path => '/' + path + '?lang=' + language));
    assert.match(root.querySelector('h1').textContent, language === 'en' ? /tomorrow’s lunch/ : /almuerzo de mañana/);
    assert.equal(root.querySelector('.public-skip').hash, '#' + root.querySelector('main').id);
    assert.equal(root.querySelectorAll('form,iframe,a[href*="apps.apple.com"],a[href*="token"]').length, 0);
  }
});

test('a family or existing help bookmark keeps the translated article in focus', () => {
  for (const anchor of ['#child-permission', '#public-section-1']) {
    const { dom, root } = setup('/help?lang=en&secret=private' + anchor);
    const select = root.querySelector('select');
    select.value = 'es';
    select.dispatchEvent(new dom.window.Event('change'));
    assert.equal(dom.window.location.search + dom.window.location.hash, '?lang=es' + anchor);
    assert.equal(dom.window.document.activeElement.id, anchor.slice(1));
    assert.match(dom.window.document.activeElement.querySelector('h2').textContent,
      anchor === '#child-permission' ? /permiso del tutor/ : /Comparar dos paquetes/);
  }
  const guide = setup('/about?lang=es').root.querySelector('.overview-family-guide');
  assert.equal(guide.getAttribute('href'), '/help?lang=es#child-permission');
});

test('an obsolete article offers the current topics without retaining its fragment', () => {
  const { dom, root } = setup('/help?lang=en#public-section-999');
  assert.equal(dom.window.location.hash, '');
  assert.match(root.querySelector('.public-introduction').textContent, /Choose a topic/);
  assert.ok(root.querySelector('.public-contents a[href="#child-permission"]'));
});

test('Help finds translated topics without putting a private phrase in the URL, and recovers from no matches', () => {
  for (const [language, query, expected] of [
    ['en', 'guardian permission', 'Children and guardian permission'],
    ['es', 'tutor  que paso', 'Menores y permiso del tutor']
  ]) {
    const { dom, root } = setup('/help?lang=' + language);
    const document = dom.window.document;
    const input = root.querySelector('input[type=search]');
    const list = document.getElementById(input.getAttribute('aria-controls'));
    const visible = () => Array.from(list.querySelectorAll('li')).filter(row => !row.hidden);
    const all = visible().length;
    const url = dom.window.location.href;
    const filter = text => {
      input.value = text;
      input.dispatchEvent(new dom.window.Event('input', { bubbles: true }));
    };
    filter(query);
    assert.ok(visible().some(row => row.textContent === expected));
    assert.ok(visible().length < all);
    const section = visible()[0].querySelector('a').hash.slice(1);
    assert.equal(document.getElementById(section).hidden, false);
    assert.equal(root.querySelectorAll('.public-article:not([hidden])').length, visible().length);
    if (language === 'es') {
      filter('ticket de compra');
      assert.ok(visible().some(row => row.textContent === 'Llevar la cuenta de los alimentos en la despensa'));
    }
    filter('private-search-phrase-no-match');
    assert.equal(visible().length, 0);
    assert.equal(root.querySelectorAll('.public-article:not([hidden])').length, 0);
    assert.match(root.querySelector('[role=status]').textContent, /No matching topics|No hay temas/);
    assert.equal(dom.window.location.href, url);
    root.querySelector('.public-clear-search').click();
    assert.equal(visible().length, all);
    assert.equal(root.querySelectorAll('.public-article:not([hidden])').length, all);
    assert.equal(input.value, '');
    assert.equal(document.activeElement, input);
  }
});

test('returning to a filtered-out Help article restores that article and its reading position', () => {
  const { dom, root } = setup('/help?lang=en#history');
  const input = root.querySelector('#help-topic-search');
  input.value = 'appearance language';
  input.dispatchEvent(new dom.window.Event('input'));
  const historyArticle = root.querySelector('#history');
  assert.equal(historyArticle.hidden, true);
  dom.window.dispatchEvent(new dom.window.HashChangeEvent('hashchange'));
  assert.equal(input.value, '');
  assert.equal(historyArticle.hidden, false);
  assert.equal(root.ownerDocument.activeElement, historyArticle);
});

test('invitation recovery keeps a bilingual search when switching language without retaining it in the URL', () => {
  for (const [language, other, phrase] of [['en', 'es', 'expired invite'], ['es', 'en', 'invitación vencida']]) {
    const {dom, root} = setup('/help?lang=' + language);
    const search = root.querySelector('#help-topic-search');
    search.value = phrase;
    search.dispatchEvent(new dom.window.Event('input'));
    assert.equal(root.querySelector('#invitation-help').hidden, false);
    const select = root.querySelector('#public-language');
    select.value = other;
    select.dispatchEvent(new dom.window.Event('change'));
    assert.equal(root.querySelector('#help-topic-search').value, phrase);
    assert.equal(root.querySelector('#invitation-help').hidden, false);
    assert.equal(dom.window.location.search, '?lang=' + other);
    assert.equal(root.ownerDocument.activeElement, root.querySelector('#public-language'));
    assert.equal(root.querySelector('#child-permission').hidden, true);
    dom.window.close();
  }
});

test('receipt support and pack currency guidance survive a language change without carrying private URL data', () => {
  for (const [language, other] of [['en', 'es'], ['es', 'en']]) {
    const support = setup('/support?lang=' + language + '&token=example-private');
    const link = support.root.querySelector('a[href$="#receipt-draft"]');
    assert.equal(link.getAttribute('href'), '/help?lang=' + language + '#receipt-draft');
    const {dom, root} = setup(link.getAttribute('href'));
    const article = root.querySelector('#receipt-draft');
    assert.equal(root.ownerDocument.activeElement, article);
    assert.match(article.textContent, language === 'en' ? /Receipts and drafts/ : /Recibos y borradores/);
    assert.match(root.querySelector('#public-section-1').textContent, /USD.*MXN/);
    assert.equal(root.querySelector('#history a').getAttribute('href'), '#receipt-draft');
    const select = root.querySelector('#public-language');
    select.value = other;
    select.dispatchEvent(new dom.window.Event('change'));
    assert.equal(dom.window.location.hash, '#receipt-draft');
    assert.equal(root.ownerDocument.activeElement, root.querySelector('#receipt-draft'));
    const guide = root.querySelector('#receipt-draft a');
    assert.equal(guide.href, 'https://roominthecart.com' + (other === 'en' ? '/guides/receipt-to-pantry/' : '/es/guias/del-ticket-a-la-despensa/'));
    assert.equal(guide.rel, 'noreferrer');
    support.dom.window.close(); dom.window.close();
  }
});
