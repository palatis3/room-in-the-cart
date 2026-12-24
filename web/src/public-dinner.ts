import { brandName } from './brand.js';
import { publicDishes } from './public-dishes.js';

type Language = 'en' | 'es';
type TextPair = Readonly<Record<Language, string>>;
type Ingredient = { name: TextPair; n: number; d: number; unit: 'cup' | 'ounce' | 'count' };
type Dish = {
  id: string; title: TextPair; minutes: number; serves: number;
  items: readonly Ingredient[]; steps: readonly TextPair[];
};
const catalog: readonly Dish[] = publicDishes;

// These original directions mention the exact yield. Use quantity-neutral
// equivalents when scaling. Never attempt to multiply temperatures or times.
const scalableSteps = new Map<string, TextPair>([
  ['Divide between two bowls.', { en: 'Serve in bowls.', es: 'Sirve en tazones.' }],
  ['Fold the peas and corn into the cooked beef. Heat through and divide between two plates.', {
    en: 'Fold the peas and corn into the cooked beef. Heat through and serve.',
    es: 'Incorpora los chícharos y el elote a la carne cocida. Calienta bien y sirve.'
  }],
  ['Use freshly cooked rice. Divide the hot rice between two bowls.', {
    en: 'Use freshly cooked rice. Serve it hot in bowls.', es: 'Usa arroz recién cocido. Sírvelo caliente en tazones.'
  }],
  ['Divide the eggs and cheese among four tortillas. Fold each in half and warm in the skillet until the cheese melts.', {
    en: 'Divide the eggs and cheese among the tortillas. Fold each in half and warm in the skillet until the cheese melts.',
    es: 'Reparte el huevo y el queso entre las tortillas. Dóblalas a la mitad y caliéntalas en el sartén hasta que se derrita el queso.'
  }],
  ['Wash and slice the tomato. Divide the slices and cheese between two slices of bread. Top with the remaining bread.', {
    en: 'Wash and slice the tomato. Spread the slices and cheese over half the bread. Top with the remaining bread.',
    es: 'Lava el jitomate y córtalo en rodajas. Reparte las rodajas y el queso sobre la mitad del pan. Cubre con el resto del pan.'
  }],
  ['Wash and dry the spinach. Spread it over four ready-to-eat tortillas.', {
    en: 'Wash and dry the spinach. Spread it over the ready-to-eat tortillas.',
    es: 'Lava y seca las espinacas. Repártelas sobre las tortillas listas para comer.'
  }],
  ['Use cooked beans that are ready to eat. Drain and divide between two bowls.', {
    en: 'Use cooked beans that are ready to eat. Drain and serve in bowls.',
    es: 'Usa frijoles cocidos listos para comer. Escúrrelos y sirve en tazones.'
  }],
  ['Flake the drained tuna, fold into the salad and divide between two bowls.', {
    en: 'Flake the drained tuna, fold into the salad and serve in bowls.',
    es: 'Desmenuza el atún escurrido, incorpóralo a la ensalada y sirve en tazones.'
  }],
  ['Add washed spinach and stir until wilted. Divide among four warm tortillas.', {
    en: 'Add washed spinach and stir until wilted. Divide among the warm tortillas.',
    es: 'Agrega las espinacas lavadas y revuelve hasta que se ablanden. Reparte entre las tortillas calientes.'
  }],
  ['Stir freshly cooked rice and flaked, drained tuna into the spinach. Heat through and serve in two bowls.', {
    en: 'Stir freshly cooked rice and flaked, drained tuna into the spinach. Heat through and serve in bowls.',
    es: 'Mezcla el arroz recién cocido y el atún escurrido y desmenuzado con las espinacas. Calienta bien y sirve en tazones.'
  }],
  ['Divide the cheese among four tortillas and fold each one in half.', {
    en: 'Divide the cheese among the tortillas and fold each one in half.',
    es: 'Reparte el queso entre las tortillas y dobla cada una por la mitad.'
  }],
  ['Swirl half the salsa into each bowl of beans.', {
    en: 'Divide the salsa evenly between the servings of beans and stir it in.',
    es: 'Reparte la salsa por igual entre las porciones de frijoles y mezcla.'
  }],
  ['Flake the drained canned tuna and spread it over two slices of bread.', {
    en: 'Flake the drained canned tuna and spread it over half the bread slices.',
    es: 'Desmenuza el atún enlatado escurrido y repártelo sobre la mitad de las rebanadas de pan.'
  }]
]);

function amount(item: Ingredient, serves: number, base: number, lang: Language): string {
  const n = item.n * serves, d = item.d * base;
  const whole = Math.floor(n / d), rest = n % d;
  function gcd(a: number, b: number): number { return b === 0 ? a : gcd(b, a % b); }
  const divisor = gcd(rest, d);
  const fraction = rest ? (rest / divisor) + '/' + (d / divisor) : '';
  const number = [whole || '', fraction].filter(Boolean).join(' ');
  if (item.unit === 'ounce') return number + ' oz';
  if (item.unit === 'cup') return number + (lang === 'en' ? ' cup' : ' taza') + (n > d ? 's' : '');
  if (item.name.en === 'Sliced bread') return number + (lang === 'en' ? ' slice' : ' rebanada') + (n > d ? 's' : '');
  return number;
}

/** Claim even unknown dinner paths before the invitation and session handlers.
 * Only the public code survives. Checks live in this page instance alone. */
export function mountPublicDinner(root: HTMLElement): boolean {
  const doc = root.ownerDocument, win = doc.defaultView;
  if (!win || !/^\/dinner(?:\/|$)/.test(win.location.pathname)) return false;
  const code = /^\/dinner\/(d[0-9]{2,3})\/?$/.exec(win.location.pathname)?.[1];
  const dish = catalog.find(candidate => candidate.id === code);
  win.history.replaceState(null, '', dish ? '/dinner/' + dish.id : '/dinner');
  root.className = 'public-dinner';
  let lang: Language = /^es(?:-|$)/i.test(win.navigator.language) ? 'es' : 'en';
  let serves = dish?.serves ?? 2;
  const have = new Set<number>();
  const t = (en: string, es: string) => lang === 'es' ? es : en;
  const el = <K extends keyof HTMLElementTagNameMap>(tag: K, text?: string, css?: string) => {
    const element = doc.createElement(tag);
    if (text) element.textContent = text;
    if (css) element.className = css;
    return element;
  };

  function render() {
    doc.documentElement.lang = lang;
    const header = el('header'), main = el('main');
    const language = el('button', t('Español', 'English'));
    language.lang = t('es', 'en');
    language.id = 'dinner-language';
    language.onclick = () => {
      lang = lang === 'es' ? 'en' : 'es';
      render();
      doc.getElementById('dinner-language')?.focus();
    };
    header.append(brandName(doc), language);
    root.replaceChildren(header, main);
    const title = dish?.title[lang] ?? t('Recipe unavailable', 'Receta no disponible');
    doc.title = title + ' · Room in the Cart';
    main.append(el('h1', title));
    if (dish) {
      const facts = el('div', undefined, 'dinner-facts');
      const portions = el('label', t('Servings', 'Porciones'));
      const select = el('select');
      for (let i = 1; i <= 12; i++) {
        const option = el('option', String(i));
        option.selected = i === serves;
        select.append(option);
      }
      select.onchange = () => {
        const recheck = have.size > 0;
        serves = Number(select.value);
        have.clear();
        render();
        root.querySelector('select')?.focus();
        if (recheck) root.querySelector('[role=status]')!.textContent =
          t('Amounts changed. Check what you have again.', 'Cambiaron las cantidades. Vuelve a marcar lo que tienes.');
      };
      const servingsControl = el('span', undefined, 'dinner-servings');
      servingsControl.append(select);
      portions.append(servingsControl);
      facts.append(el('span', dish.minutes + ' min'), portions);
      main.append(facts, ingredients(dish));

      const steps = el('ol');
      for (const original of dish.steps) {
        const step = serves === dish.serves ? original : scalableSteps.get(original.en) ?? original;
        steps.append(el('li', step[lang]));
      }
      main.append(el('h2', t('How to make it', 'Preparación')), steps);
      if (/iPhone|iPod/.test(win!.navigator.userAgent)) {
        const open = el('a', t('Open in the iPhone app if installed', 'Abrir en la app de iPhone si ya la tienes'));
        open.href = 'roominthecart://dinner/' + dish.id;
        main.append(open);
      }
    } else {
      main.append(el('p', t('Check your link or choose another dinner.', 'Revisa el enlace o elige otra cena.')));
    }

    const more = el('details');
    more.open = !dish;
    more.append(el('summary', t('Choose another dinner', 'Elige otra cena')));
    for (const next of catalog) {
      if (next === dish) continue;
      const link = el('a', next.title[lang]);
      link.href = '/dinner/' + next.id;
      more.append(link);
    }
    main.append(more);
  }

  function ingredients(recipe: Dish) {
    const section = el('section', undefined, 'card');
    section.append(el('h2', t('Check what you have', 'Marca lo que tienes')),
      el('p', t('Check only if you have enough. Your checks stay on this page.',
        'Marca solo si tienes suficiente. Las marcas se quedan en esta página.')));
    const lines = recipe.items.map((item, index) => {
      const quantity = amount(item, serves, recipe.serves, lang);
      const label = el('label', undefined, 'checkbox');
      const check = el('input');
      check.type = 'checkbox';
      check.autocomplete = 'off';
      check.checked = have.has(index);
      check.onchange = () => {
        if (check.checked) have.add(index); else have.delete(index);
        update();
      };
      label.append(check, el('span', item.name[lang]), el('strong', quantity));
      section.append(label);
      return item.name[lang] + ' · ' + quantity;
    });
    const copy = el('button', undefined, 'primary');
    const status = el('p');
    status.setAttribute('role', 'status');
    const manual = el('textarea');
    manual.readOnly = true;
    manual.setAttribute('aria-label', t('Groceries to copy', 'Lista para copiar'));
    const missing = () => lines.filter((_, index) => !have.has(index));
    let revision = 0;
    function update() {
      revision++;
      const count = missing().length;
      copy.textContent = t('Copy missing groceries', 'Copiar lo que falta') + ' (' + count + ')';
      copy.disabled = count === 0;
      manual.hidden = true;
      manual.value = '';
      status.textContent = count ? '' : t('You have everything for this dinner.', 'Tienes todo para esta cena.');
    }
    copy.onclick = async () => {
      const list = missing().join('\n'), current = ++revision;
      try {
        await win!.navigator.clipboard.writeText(list);
        if (current === revision) status.textContent = t('Grocery list copied.', 'Lista copiada.');
      } catch {
        if (current !== revision || !section.isConnected) return;
        status.textContent = t('Select the list and tap Copy.', 'Selecciona la lista y toca Copiar.');
        manual.value = list;
        manual.hidden = false;
        manual.focus();
        manual.select();
      }
    };
    update();
    section.append(copy, status, manual);
    return section;
  }

  render();
  return true;
}
