import { randomBytes } from 'node:crypto';
import type { ServerResponse } from 'node:http';

// A standalone same-origin page, isolated from the signed-in application.
// Never put the capability, groceries or the response in HTML or browser storage.
function guestPage() {
  let guest = location.hash.slice(1);
  history.replaceState(null, '', location.pathname);
  const main = document.querySelector('main')!;
  const language = document.querySelector('button')!;
  let es = navigator.language.toLowerCase().startsWith('es');
  const t = (en: string, spanish: string) => es ? spanish : en;
  const units: Record<string,[string,string]> = {
    count:['items','pzas.'], gram:['g','g'], kilogram:['kg','kg'], ounce:['oz','oz'],
    pound:['lb','lb'], milliliter:['ml','ml'], liter:['L','L'], fluidOunce:['fl oz','oz líq.'],
    cup:['US cups','tazas EE. UU.'], carton:['cartons','cartones'], bag:['bags','bolsas'],
    bottle:['bottles','botellas'], can:['cans','latas'], box:['boxes','cajas'], pack:['packs','paquetes']
  };
  type Item = { name:string, amount?: { n:number, d:number, unit:string } };
  let items: Item[] = [], expires = 0, sending = false, finished = false, timer = 0;
  let generation = 0, paused = false, uncertainReply = false;
  const answers: string[] = [];
  function element(tag: string, text: string) {
    const node = document.createElement(tag);
    node.textContent = text;
    return node;
  }
  function close(sent = false) {
    finished = true;
    guest = '';
    items = [];
    answers.length = 0;
    window.clearTimeout(timer);
    language.hidden = true;
    main.replaceChildren(element('h1', sent ? t('Reply sent','Respuesta enviada') : t('Errand unavailable','Encargo no disponible')),
      element('p',sent ? t('The shopper will review your reply. You can close this page.',
        'Quien te hizo el encargo revisará la respuesta. Puedes cerrar esta página.')
        : t('This link may have expired, been withdrawn or already received a reply. Check with the sender.',
          'Es posible que el enlace haya vencido, se haya cancelado o ya tenga respuesta. Consulta con quien te lo envió.')));
  }
  function pause() {
    if (finished) return;
    if (expires && Date.now() >= expires) return close();
    generation++;
    paused = true;
    uncertainReply ||= sending;
    sending = false;
    items = [];
    window.clearTimeout(timer);
    if (expires) timer = window.setTimeout(() => close(), expires - Date.now());
    language.disabled = false;
    const retry = document.createElement('button');
    retry.textContent = t('Check link again', 'Volver a comprobar el enlace');
    retry.onclick = () => {
      retry.disabled = true;
      void refresh();
    };
    main.replaceChildren(element('h1',t('Connection interrupted', 'Se interrumpió la conexión')),
      element('p', uncertainReply ?
        t('Your reply may have arrived. Check the link again before sending anything else.',
          'Es posible que ya se haya enviado tu respuesta. Comprueba el enlace antes de volver a enviarla.') :
        t('Groceries are hidden until we can check the link. Reconnect and try again.',
          'Los productos están ocultos hasta que podamos comprobar el enlace. Vuelve a conectarte e inténtalo de nuevo.')),
      retry);
  }
  async function post(path: string) {
    const response = await fetch('/v1/errand/' + path, { method:'POST', credentials:'omit', cache:'no-store',
      redirect:'error', referrerPolicy:'no-referrer', signal:AbortSignal.timeout(10000),
      headers:{ 'Content-Type':'application/json' }, body:JSON.stringify(path === 'open' ? {guest} : {guest,answers}) });
    if (response.status === 410) return null;
    if (!response.ok) throw Error();
    return response.json();
  }
  function render() {
    const end = new Date(expires).toLocaleTimeString(es ? 'es-MX' : 'en-US',{hour:'numeric',minute:'2-digit'});
    main.replaceChildren(element('h1', t('What did you find?', '¿Qué encontraste?')),
      element('p', t('One reply by ', 'Envía una sola respuesta antes de las ') + end + '. ' +
        t('Choose Found only for the full amount. Anyone with the link can reply. Please keep it private.',
          'Elige Todo solo si encontraste la cantidad completa. Cualquiera con el enlace puede responder. No lo compartas.')));
    const form = document.createElement('form');
    const submit = document.createElement('button');
    submit.type = 'submit';
    submit.textContent = t('Send reply','Enviar respuesta');
    const update = () => { submit.disabled = !items.every((_,i) => answers[i]); };
    items.forEach(({name,amount},i) => {
      const field = document.createElement('fieldset');
      const quantity = amount ? ' · ' + amount.n + (amount.d === 1 ? '' : '/' + amount.d) + ' ' + units[amount.unit]![es ? 1 : 0] : '';
      field.append(element('legend',name + quantity));
      for (const [value,label] of [['found',t('Found','Todo')],['short',t('Short','Faltó')],['skipped',t('Skipped','Omití')]] as const) {
        const choice = document.createElement('label');
        const radio = document.createElement('input');
        radio.type = 'radio';
        radio.required = true;
        radio.name = 'item' + i;
        radio.checked = answers[i] === value;
        radio.onchange = () => { answers[i] = value; update(); };
        choice.append(radio,label);
        field.append(choice);
      }
      form.append(field);
    });
    update();
    form.append(submit);
    form.onsubmit = async event => {
      event.preventDefault();
      if (sending || finished || paused || document.hidden) return;
      if (Date.now() >= expires) return close();
      const attempt = ++generation;
      sending = true;
      window.clearTimeout(timer);
      timer = window.setTimeout(() => close(), expires - Date.now());
      submit.disabled = language.disabled = true;
      main.replaceChildren(element('p', t('Sending…','Enviando…')));
      try { const result = await post('reply'); if (!finished && attempt === generation) close(result?.closed === true); }
      catch { if (attempt === generation) pause(); }
    };
    main.append(form);
  }
  async function refresh() {
    if (finished || sending || document.hidden) return;
    if (expires && Date.now() >= expires) return close();
    if (expires) {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => close(), Math.max(0, expires - Date.now()));
    }
    const attempt = ++generation;
    try {
      const result = await post('open');
      if (finished || document.hidden || attempt !== generation) return;
      if (!result) return close();
      const initial = !items.length;
      expires = result.expires * 1000;
      if (!Number.isFinite(expires) || expires <= Date.now()) return close();
      paused = uncertainReply = false;
      items = result.items;
      if (initial) render();
      window.clearTimeout(timer);
      timer = window.setTimeout(() => Date.now() >= expires ? close() : refresh(), Math.min(30000,expires-Date.now()));
    } catch { if (attempt === generation) pause(); }
  }
  language.onclick = () => {
    es = !es;
    updateLanguage();
    if (paused) pause(); else if (items.length) render();
  };
  function updateLanguage() {
    document.documentElement.lang = es ? 'es' : 'en';
    language.textContent = es ? 'English' : 'Español';
  }
  updateLanguage();
  // Mobile browsers may suspend timers while the shopper switches apps.
  // Remove the groceries now. Only a fresh read may reveal them on return.
  document.addEventListener('visibilitychange', () => {
    if (finished) return;
    if (document.hidden) {
      pause();
      if (!finished) main.replaceChildren();
    } else {
      main.replaceChildren(element('p', t('Checking link…','Comprobando el enlace…')));
      void refresh();
    }
  });
  window.addEventListener('offline', pause);
  window.addEventListener('pagehide', () => close());
  if (/^[a-f0-9]{64}$/.test(guest)) void refresh(); else close();
}

export function serveErrandPage(res: ServerResponse) {
  const nonce = randomBytes(20).toString('base64');
  res.setHeader('Content-Type','text/html; charset=utf-8');
  res.setHeader('X-Robots-Tag','noindex, nofollow, noarchive');
  res.setHeader('Cross-Origin-Opener-Policy','same-origin');
  res.setHeader('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; connect-src 'self'; script-src 'nonce-" + nonce + "'; style-src 'nonce-" + nonce + "'");
  res.end(`<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Room in the Cart</title><style nonce="${nonce}">
body{max-width:32rem;margin:0 auto;padding:1.25rem;color:#173d33;background:#faf8ef;font:1.08rem/1.45 system-ui,sans-serif}
header{display:flex;align-items:center;justify-content:space-between;font-weight:750}
h1{font:700 2rem/1.15 Georgia,serif;margin:1.5rem 0 .5rem}
fieldset{display:flex;flex-wrap:wrap;gap:.5rem;border:1px solid #a9bfb0;background:#fff;border-radius:1rem;padding:1rem;margin:1rem 0;min-width:0}
legend{font-weight:700;padding:0 .3rem}label{flex:1;display:flex;align-items:center;justify-content:center;min-height:48px;gap:.3rem;border-radius:.6rem;background:#eff3eb}
input{accent-color:#145d49;width:1.1rem;height:1.1rem}label:has(:checked){background:#c2e4ce}
button{border:none;min-height:48px;font:inherit;font-weight:650;border-radius:.7rem;color:white;background:#145d49;width:100%;cursor:pointer}
header button{width:auto;background:transparent;color:#145d49;text-decoration:underline}
button:disabled{background:#d5dcd6;color:#4a594f}button,label{cursor:pointer}
</style><header>Room in the Cart<button type="button">Español</button></header>
<main aria-live="polite">…</main><script nonce="${nonce}">(${guestPage.toString()})();</script></html>`);
}
