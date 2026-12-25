// English, French and Arabic for the whole website. The pages are written in English; the translations
// are in assets/lang/fr.js and ar.js (left = the English text exactly as in the page, right = translation).
// A text that is not in the list stays in English. When you change an English text, change it there too.
(function () {
  const NAMES = { en: 'English', fr: 'Français', ar: 'العربية' };
  const KEY = 'smileyobu-language';
  const INLINE = new Set(['A', 'B', 'STRONG', 'EM', 'I', 'BR', 'SPAN', 'SMALL']);
  const ATTRS = ['placeholder', 'aria-label', 'alt'];
  const root = document.documentElement;
  const norm = s => s.replace(/\s+/g, ' ').trim();
  let texts = {}, code = 'en', ready = false;

  function wanted() {
    const asked = new URLSearchParams(location.search).get('lang');
    if (NAMES[asked]) { save(asked); return asked; }
    try { const s = localStorage.getItem(KEY); if (NAMES[s]) return s; } catch (_) { /* not allowed: phone language */ }
    for (const l of navigator.languages || [navigator.language || 'en']) {
      const c = String(l).slice(0, 2).toLowerCase();
      if (NAMES[c]) return c;
    }
    return 'en';
  }
  function save(c) { try { localStorage.setItem(KEY, c); } catch (_) { /* works until the page is closed */ } }

  /** A text of a script: t('Call {}', name). */
  window.t = function (en, ...values) {
    let i = 0;
    return (texts[en] || en).replace(/\{\}/g, () => values[i++] ?? '');
  };

  // Remembers the English of every changed element, to go back or change to another language.
  const english = new Map();
  function each(node, change) {
    if (node.nodeType === 3) {
      if (/[A-Za-z]{2}/.test(english.get(node) || node.data)) change(node);
      return;
    }
    if (node.nodeType !== 1 || ['SCRIPT', 'STYLE', 'NOSCRIPT'].includes(node.tagName) || node.hasAttribute('data-no-lang')) return;
    for (const a of ATTRS) if (node.hasAttribute(a)) change(node, a);
    // A sentence with only bold words and links in it is translated as one piece.
    const kids = [...node.querySelectorAll('*')];
    if (kids.length && node.childNodes.length > 1 && kids.every(k => INLINE.has(k.tagName) && !k.id && !k.className)
        && [...node.childNodes].some(n => n.nodeType === 3 && n.data.trim())) { change(node); return; }
    node.childNodes.forEach(n => each(n, change));
  }
  function key(node, attr) {
    let own = english.get(node);
    if (attr) { own = own || {}; if (!(attr in own)) { own[attr] = node.getAttribute(attr); english.set(node, own); } return own[attr]; }
    if (own === undefined) { own = node.nodeType === 3 ? node.data : node.innerHTML; english.set(node, own); }
    return own;
  }
  function apply() {
    root.lang = code; root.dir = code === 'ar' ? 'rtl' : 'ltr';
    each(document.body, (node, attr) => {
      const en = key(node, attr), to = texts[norm(en)];
      if (attr) node.setAttribute(attr, to || en);
      else if (node.nodeType === 3) node.data = to ? en.replace(en.trim(), () => to) : en;
      else node.innerHTML = to || en;
    });
    const title = document.querySelector('title');
    title.dataset.en = title.dataset.en || title.textContent;
    document.title = texts[norm(title.dataset.en)] || title.dataset.en;
    document.querySelectorAll('select.lang').forEach(s => { s.value = code; });
    document.querySelectorAll('[data-lang]').forEach(b => b.classList.toggle('on', b.dataset.lang === code));
    document.querySelectorAll('[data-other-lang]').forEach(b => { b.hidden = code === 'en'; });
    root.style.visibility = '';
    ready = true;
    document.dispatchEvent(new Event('sy-language'));
  }
  function use(c) {
    code = c;
    const list = window.SY_LANG = window.SY_LANG || {};
    if (c === 'en') { texts = {}; return apply(); }
    if (list[c]) { texts = list[c]; return apply(); }
    const s = document.createElement('script');
    s.src = '/assets/lang/' + c + '.js';
    s.onload = () => { if (code !== c) return; texts = window.SY_LANG[c] || {}; apply(); };
    s.onerror = () => { if (code !== c) return; code = 'en'; texts = {}; apply(); };   // no connection: English
    document.head.append(s);
  }

  function start() {
    // The choice at the top of every page.
    const bar = document.querySelector('header .wrap') || document.querySelector('header');
    if (bar) {
      const s = document.createElement('select');
      s.className = 'lang'; s.setAttribute('data-no-lang', ''); s.setAttribute('aria-label', 'Language · Langue · اللغة');
      for (const [c, n] of Object.entries(NAMES)) s.add(new Option(n, c));
      s.addEventListener('change', () => { save(s.value); use(s.value); });
      bar.append(s);
    }
    document.querySelectorAll('[data-lang]').forEach(b => b.addEventListener('click', () => { save(b.dataset.lang); use(b.dataset.lang); }));
    use(first);
  }
  const first = wanted();
  if (first !== 'en') {
    root.style.visibility = 'hidden';                                       // no flash of English
    setTimeout(() => { if (!ready) root.style.visibility = ''; }, 1500);
  }
  document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', start) : start();
})();
