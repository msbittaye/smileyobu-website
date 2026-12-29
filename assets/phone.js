// The box for a phone number: flag and country code on the left (always Gambia first), the number on the right.
// The same rules as in the app (lib/phone_box.dart). Needs countries.js, names.js and lang.js.
(function () {
  const GAMBIA = COUNTRY_CODES.find(c => c[1] === 'GM');
  // Countries where the 0 at the start is only for calls inside the country (07… in the UK is +44 7…).
  const DROP_ZERO = new Set([20, 27, 31, 32, 33, 40, 41, 43, 44, 46, 49, 60, 61, 62, 63, 64, 66, 81, 82, 84, 90, 91, 92, 94, 98, 212, 213, 233, 234, 249,
    254, 255, 256, 260, 263, 353, 355, 358, 359, 380, 381, 385, 386, 387, 389, 421, 880, 961, 962, 963, 964, 966, 967, 970, 971, 972]);
  const flag = c => String.fromCodePoint(...[...c[1]].map(x => 0x1F1E6 + x.charCodeAt(0) - 65));
  let namesLang = '', names = null;
  function nameOf(c) {
    const lang = document.documentElement.lang || 'en';
    if (lang !== namesLang) {
      namesLang = lang;
      try { names = lang === 'en' ? null : new Intl.DisplayNames([lang], { type: 'region', fallback: 'none' }); } catch (_) { names = null; }
    }
    try { return (names && names.of(c[1])) || c[2]; } catch (_) { return c[2]; }
  }
  function parse(input, prefer) {
    let v = westernDigits(input).replace(/[^0-9+]/g, '');
    if (v.startsWith('00')) v = '+' + v.slice(2);
    const digits = v.replace(/\+/g, '');
    if (v.startsWith('+')) {
      for (let n = 1; n <= 3 && n <= digits.length; n++) {
        const code = +digits.slice(0, n);
        const hit = prefer && prefer[0] === code ? prefer : COUNTRY_CODES.find(c => c[0] === code);
        if (hit) return { country: hit, local: digits.slice(n), known: true };
      }
      return { country: prefer || GAMBIA, local: digits, known: false };
    }
    const withCode = digits.startsWith('220') && (digits.length === 10 || digits.length === 12);
    return { country: GAMBIA, local: withCode ? digits.slice(3) : digits, known: true };
  }

  // Gambian numbering plan since 4 September 2026 (PURA). Gamcel and Gamtel keep 7 digits for now.
  const keepsSeven = d => /^(9|4[2-9]|56)/.test(d);
  function movedTo(d) {
    if (d.length !== 7 || keepsSeven(d)) return null;
    if (/^(2|7|4[01])/.test(d)) return ['Africell', '87'];
    if (/^[35]/.test(d)) return ['QCell', '83'];
    if (/^(6|8[4-7])/.test(d)) return ['Comium', '86'];
    return null;
  }
  const gambian = d => d.length === 9 ? /^(83|86|87|89|44)/.test(d) : d.length === 7 && keepsSeven(d);

  /** Makes the box work; returns { value(): '' or '+220872874494', ok(), reset() }. */
  window.phoneBox = function (id) {
    const el = document.getElementById(id), group = el.closest('.phone-group'), btn = group.querySelector('.cc');
    const field = group.closest('.phone-field');
    const hint = document.createElement('p'); hint.className = 'small'; hint.setAttribute('data-no-lang', ''); hint.id = id + '-hint';
    const pop = document.createElement('div'); pop.className = 'cc-list'; pop.hidden = true; pop.setAttribute('data-no-lang', '');
    const search = document.createElement('input'); search.type = 'text'; search.autocomplete = 'off'; search.maxLength = 40;
    const list = document.createElement('ul');
    pop.append(search, list); const use = document.createElement('button'); use.type = 'button'; use.className = 'use-number'; use.hidden = true; use.setAttribute('data-no-lang', '');
    group.after(pop, hint, use); el.setAttribute('aria-describedby', hint.id);
    btn.setAttribute('aria-expanded', 'false');
    let country = GAMBIA;
    const local = () => el.value.replace(/\D/g, '');
    const ok = () => {
      const n = local().length;
      if (el.value.includes('+')) return false;
      return country === GAMBIA ? gambian(local()) : n >= 4 && String(country[0]).length + n <= 15;
    };
    function draw() {
      btn.querySelector('.flag').textContent = flag(country);
      btn.querySelector('b').textContent = '+' + country[0];
      btn.setAttribute('aria-label', `${t('Country code')}: ${nameOf(country)} +${country[0]}`);
      const wrong = !!el.value && document.activeElement !== el && !ok();   // red only after typing is finished
      group.classList.toggle('wrong', wrong); hint.classList.toggle('wrong', wrong);
      const moved = country === GAMBIA && !el.value.includes('+') ? movedTo(local()) : null;
      use.hidden = !moved;
      if (moved) use.textContent = t('Tap to change it to') + ' \u2066' + (moved[1] + local()).replace(/(\d{3})(?=\d)/g, '$1 ') + '\u2069';
      hint.textContent = moved ? moved[0] + ': ' + t('these numbers have 9 digits now.')
        : country === GAMBIA ? t('Africell, QCell and Comium numbers have 9 digits. Gamcel and Gamtel numbers have 7.')
        : wrong ? t('Please check this number.') : t('Type the number without the country code.');
    }
    function fill() {
      const q = westernDigits(search.value).trim().toLowerCase().replace(/^\+/, '');
      const all = [GAMBIA, ...COUNTRY_CODES.filter(c => c !== GAMBIA)]
        .filter(c => !q || String(c[0]).startsWith(q) || nameOf(c).toLowerCase().includes(q) || c[2].toLowerCase().includes(q));
      list.replaceChildren(...all.map(c => {
        const li = document.createElement('li'), b = document.createElement('button'); b.type = 'button';
        const f = document.createElement('span'), n = document.createElement('b'), w = document.createElement('span');
        f.className = 'flag'; f.textContent = flag(c); n.textContent = '+' + c[0]; n.dir = 'ltr'; w.textContent = nameOf(c);
        b.append(f, n, w); b.classList.toggle('on', c === country);
        b.addEventListener('click', () => { country = c; close(); draw(); el.focus(); });
        li.append(b); return li;
      }));
      if (!all.length) { const li = document.createElement('li'); li.className = 'none'; li.textContent = t('No country found.'); list.append(li); }
      list.scrollTop = 0;
    }
    function close() { pop.hidden = true; btn.setAttribute('aria-expanded', 'false'); }
    btn.addEventListener('click', () => {
      if (!pop.hidden) return close();
      search.value = ''; search.placeholder = t('Search a country or a code'); search.setAttribute('aria-label', search.placeholder);
      fill(); pop.hidden = false; btn.setAttribute('aria-expanded', 'true'); search.focus();
    });
    search.addEventListener('input', fill);
    pop.addEventListener('keydown', e => {
      if (e.key === 'Escape') { close(); btn.focus(); }
      if (e.key === 'Enter' && e.target === search) { e.preventDefault(); const b = list.querySelector('button'); if (b) b.click(); }
    });
    document.addEventListener('pointerdown', e => { if (!pop.hidden && !field.contains(e.target)) close(); });
    el.addEventListener('input', () => {
      let v = westernDigits(el.value).replace(/[^0-9+]/g, '');
      // Pasted or typed with a code: the flag changes by itself.
      if (/^(\+|00)/.test(v) || (country === GAMBIA && /^220(\d{7}|\d{9})$/.test(v))) {
        const p = parse(v, country);
        if (p.known) { country = p.country; v = p.local; }
      } else v = v.replace(/\+/g, '');
      if (el.value !== v) el.value = v;
      draw();
    });
    use.addEventListener('pointerdown', e => e.preventDefault());
    use.addEventListener('click', () => { const m = movedTo(local()); if (m) { el.value = m[1] + local(); draw(); } });
    el.addEventListener('focus', draw);
    el.addEventListener('blur', () => {
      // 0877677033: the 0 is only for calls inside the country.
      if (country === GAMBIA && /^0(\d{7}|\d{9})$/.test(el.value)) el.value = el.value.slice(1);
      draw();
    });
    document.addEventListener('sy-language', () => { close(); draw(); });
    draw();
    return {
      ok,
      value() {
        let d = local(); if (!d) return '';
        if (DROP_ZERO.has(country[0]) && d.startsWith('0')) d = d.slice(1);
        return '+' + country[0] + d;
      },
      reset() { el.value = ''; country = GAMBIA; close(); draw(); }
    };
  };

  // Windows has no flags: a small font for it (assets/flags-licence.txt).
  if (/Windows/.test(navigator.userAgent) && window.FontFace) {
    new FontFace('SY Flags', 'url(/assets/flags.woff2)').load().then(f => document.fonts.add(f)).catch(() => { /* letters instead of a flag */ });
  }
})();
