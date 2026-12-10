/* The behaviour of LazysiteOdoo.basket in extensions/odoo/assets/lazysite-odoo.js, run under node with a
 * fake fetch that records every request and a small stand-in for the page (nodes, templates, fragments),
 * so that what is checked is what a person would see: the basket drawn in place, as text, from each
 * answer, with no reload. Loaded by t/unit/odoo/407; prints one JSON object of facts for the Perl test
 * to assert on. */
'use strict';
const fs = require('fs');
const vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');

// ---- a page, as small as the helper needs ---------------------------------------------------------
class N {
  constructor(tag, attrs) {
    this.tag = tag; this.attrs = Object.assign({}, attrs || {}); this.children = []; this.parent = null;
    this.textContent = ''; this.hidden = false; this.listeners = {}; this.content = null;
  }
  get firstChild() { return this.children[0] || null; }
  get nextSibling() { if (!this.parent) return null; const i = this.parent.children.indexOf(this); return this.parent.children[i + 1] || null; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; }
  hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k); }
  get attributes() { return Object.keys(this.attrs).map((name) => ({ name, value: this.attrs[name] })); }
  appendChild(c) { return this.insertBefore(c, null); }
  insertBefore(c, ref) {
    const add = c.tag === '#fragment' ? c.children.slice() : [c];
    if (c.tag === '#fragment') c.children = [];
    for (const k of add) {
      if (k.parent) k.parent.children.splice(k.parent.children.indexOf(k), 1);
      k.parent = this;
      const at = ref ? this.children.indexOf(ref) : -1;
      if (at < 0) this.children.push(k); else this.children.splice(at, 0, k);
    }
    return c;
  }
  removeChild(c) { this.children.splice(this.children.indexOf(c), 1); c.parent = null; return c; }
  cloneNode() {
    const n = new N(this.tag, this.attrs);
    n.textContent = this.textContent;
    for (const c of this.children) n.appendChild(c.cloneNode(true));
    if (this.content) n.content = this.content.cloneNode(true);
    return n;
  }
  matches(sel) {
    const m = /^([a-z]*)\[([a-z-]+)\]$/.exec(sel);
    return !!m && (!m[1] || m[1] === this.tag) && this.hasAttribute(m[2]);
  }
  closest(sel) { for (let n = this; n; n = n.parent) if (n.matches(sel)) return n; return null; }
  all(sel, out) { for (const c of this.children) { if (c.tag !== 'template' && c.matches(sel)) out.push(c); c.all(sel, out); } return out; }
  querySelectorAll(sel) { return this.all(sel, []); }
  querySelector(sel) {
    if (sel === 'template') return this.children.find((c) => c.tag === 'template') || null;
    return this.all(sel, [])[0] || null;
  }
  addEventListener(ev, fn) { (this.listeners[ev] = this.listeners[ev] || []).push(fn); }
  fire(ev, e) { for (const fn of this.listeners[ev] || []) fn(e || {}); }
  texts(sel) { return this.querySelectorAll(sel).map((x) => x.textContent); }
}
function frag() { return new N('#fragment'); }

function page() {
  const region = new N('div', { 'data-ls-odoo-basket': '' });
  const count = new N('span', { 'data-ls-odoo-basket-count': '' });
  const total = new N('span', { 'data-ls-odoo-basket-total': '' });
  const err = new N('p', { 'data-ls-odoo-basket-error': '' });
  const pay = new N('a', { 'data-ls-odoo-basket-pay': '' });
  const lines = new N('ul', { 'data-ls-odoo-basket-lines': '' });
  const tpl = new N('template'); tpl.content = frag();
  const li = new N('li', { 'data-ls-odoo-basket-line': '' });
  li.appendChild(new N('span', { 'data-ls-field': 'name' }));
  li.appendChild(new N('span', { 'data-ls-field': 'quantity' }));
  li.appendChild(new N('button', { 'data-ls-odoo-basket-remove': '' }));
  tpl.content.appendChild(li);
  lines.appendChild(tpl);
  const notices = new N('ul', { 'data-ls-odoo-basket-notices': '' });
  const ntpl = new N('template'); ntpl.content = frag();
  ntpl.content.appendChild(new N('li', { 'data-ls-field': 'text' }));
  notices.appendChild(ntpl);
  const add = new N('button', { 'data-ls-odoo-basket-add': '12', 'data-ls-odoo-basket-quantity': '2' });
  [count, total, err, pay, lines, notices, add].forEach((c) => region.appendChild(c));
  const form = new N('form', { 'data-ls-odoo-basket-form': '' });
  form.fields = { op: 'contact', name: 'A. Customer', email: 'a@example.org', street: '1 High St', city: 'Leeds', zip: 'LS1 1AA', country: 'GB', sneaky: 'x' };
  const d = new N('#document');
  d.readyState = 'complete';
  d.createDocumentFragment = frag;
  d.appendChild(region); d.appendChild(form);
  return { d, region, count, total, err, pay, lines, notices, add, form };
}

// a basket region that carries the guest-match region of ruling 372, as the guide draws it
function matchPage() {
  const region = new N('div', { 'data-ls-odoo-basket': '' });
  const err = new N('p', { 'data-ls-odoo-basket-error': '' });
  const box = new N('div', { 'data-ls-odoo-basket-match': '' });
  box.hidden = true;
  const send = new N('div', { 'data-ls-odoo-basket-match-send': '' });
  const ask = new N('button', { 'data-ls-odoo-basket-match-ask': '' });
  send.appendChild(ask);
  const code = new N('form', { 'data-ls-odoo-basket-form': '', 'data-ls-odoo-basket-match-code': '' });
  code.fields = { op: 'match', code: '123 456', sneaky: 'x' };
  const field = new N('input', { name: 'code' });
  field.value = '123456';
  const left = new N('span', { 'data-ls-odoo-basket-match-left': '' });
  code.appendChild(field); code.appendChild(left);
  const retry = new N('div', { 'data-ls-odoo-basket-match-retry': '' });
  const again = new N('button', { 'data-ls-odoo-basket-match-again': '' });
  retry.appendChild(again);
  const done = new N('p', { 'data-ls-odoo-basket-match-done': '' });
  const merr = new N('p', { 'data-ls-odoo-basket-match-error': '' });
  [send, code, retry, done, merr].forEach((c) => box.appendChild(c));
  region.appendChild(err); region.appendChild(box);
  const d = new N('#document');
  d.readyState = 'complete';
  d.createDocumentFragment = frag;
  d.appendChild(region);
  return { d, region, err, box, send, ask, code, field, left, retry, again, done, merr };
}
const shown = (p) => ({ box: !p.box.hidden, send: !p.send.hidden, code: !p.code.hidden, retry: !p.retry.hidden, done: !p.done.hidden });

function world(script, p, o) {
  o = o || {};
  const log = [];
  const win = { reloads: 0, location: { search: '', reload() { win.reloads++; }, assign() { win.reloads++; } }, FormData: class { constructor(f) { this.f = f; } forEach(fn) { Object.keys(this.f.fields).forEach((k) => fn(this.f.fields[k], k)); } } };
  if (!o.nofetch) {
    win.fetch = async (u, op) => {
      const req = { url: u, method: op.method, body: op.body === undefined ? undefined : JSON.parse(op.body) };
      log.push(req);
      const r = script(req, log);
      return { status: r.status, text: async () => JSON.stringify(r.body) };
    };
  }
  win.CustomEvent = class { constructor(t, i) { this.type = t; this.detail = i && i.detail; } };
  if (p) { p.d.dispatchEvent = (e) => p.d.fire(e.type, e); win.document = p.d; }
  vm.runInNewContext(src, { window: win, Promise, JSON, encodeURIComponent, Object, String, Number, Array }, {});
  return { api: win.LazysiteOdoo, log, win };
}

const BASKET = (n, extra) => Object.assign({ state: 'quotation', order: 'S00042', as: 'guest', currency: 'GBP', units: String(n),
  lines: n ? [{ variant: 12, name: '<b>Rice</b>', quantity: String(n), unit: '3.20' }] : [],
  totals: { total: n ? '7.68' : null, tax: '1.28', complete: 1 }, notices: [], can_pay: n ? 1 : 0, expires: null }, extra || {});
const settle = () => new Promise((r) => setImmediate(r));
const facts = {};

(async () => {
  // reading: one GET, no token, drawn as text in place
  {
    const p = page();
    const w = world(() => ({ status: 200, body: { ok: true, rev: 3, visitor_token: 'T', basket: BASKET(2, { notices: [{ kind: 'held', variant: 14, text: 'This could not be added to your basket.' }] }) } }), p);
    await settle(); await settle();
    facts.read = { requests: w.log.map((r) => r.method + ' ' + r.url), count: p.count.textContent, total: p.total.textContent,
      state: p.region.getAttribute('data-ls-odoo-basket-state'), names: p.lines.texts('[data-ls-field]').slice(0, 2),
      variants: p.lines.querySelectorAll('[data-ls-odoo-basket-line]').map((x) => x.getAttribute('data-ls-odoo-basket-variant')),
      pay_hidden: p.pay.hidden, notices: p.notices.texts('[data-ls-field]'), reloads: w.win.reloads };
  }

  // an add: the token is fetched once, the change carries it and the last rev, the page changes in place
  {
    const p = page();
    let tok = 0;
    const w = world((req) => {
      if (req.url.indexOf('csrf=1') >= 0) return { status: 200, body: { ok: true, visitor_token: 'T' + (++tok) } };
      if (req.method === 'GET') return { status: 200, body: { ok: true, rev: 4, basket: BASKET(1) } };
      return { status: 200, body: { ok: true, rev: 5, basket: BASKET(3) } };
    }, p);
    await settle(); await settle();
    const r = await w.api.basket.add(12, '2');
    await w.api.basket.set(12, '5');
    const posts = w.log.filter((x) => x.method === 'POST');
    facts.add = { status: r.status, url: posts[0].url, body: posts[0].body, second_rev: posts[1].body.rev, second_op: posts[1].body.op,
      token_fetches: w.log.filter((x) => x.url.indexOf('csrf=1') >= 0).length, count: p.count.textContent, total: p.total.textContent,
      name_text: p.lines.texts('[data-ls-field]')[0], pay_hidden: p.pay.hidden, reloads: w.win.reloads, current_units: w.api.basket.current().units };
  }

  // a stale token is fetched again and the change sent ONCE more; twice stale is not tried a third time
  {
    const p = page();
    let tok = 0, posts = 0;
    const w = world((req) => {
      if (req.url.indexOf('csrf=1') >= 0) return { status: 200, body: { ok: true, visitor_token: 'T' + (++tok) } };
      if (req.method === 'GET') return { status: 200, body: { ok: true, rev: 1, basket: BASKET(0) } };
      posts++;
      return posts === 1 ? { status: 403, body: { ok: false, kind: 'csrf' } } : { status: 200, body: { ok: true, rev: 2, basket: BASKET(1) } };
    }, p);
    await settle(); await settle();
    const r = await w.api.basket.add(12, '1');
    facts.csrf_retry = { status: r.status, tokens: w.log.filter((x) => x.method === 'POST').map((x) => x.body.visitor_token) };
    const q = page();
    const w2 = world((req) => req.url.indexOf('csrf=1') >= 0 ? { status: 200, body: { ok: true, visitor_token: 'T' } }
      : req.method === 'GET' ? { status: 200, body: { ok: true, rev: 1, basket: BASKET(0) } } : { status: 403, body: { ok: false, kind: 'csrf' } }, q);
    await settle(); await settle();
    const r2 = await w2.api.basket.add(12, '1');
    facts.csrf_twice = { status: r2.status, posts: w2.log.filter((x) => x.method === 'POST').length };
  }

  // a stale rev: the answer carries the basket as it is, and it is drawn, with the words of the refusal
  {
    const p = page();
    const w = world((req) => {
      if (req.url.indexOf('csrf=1') >= 0) return { status: 200, body: { ok: true, visitor_token: 'T' } };
      if (req.method === 'GET') return { status: 200, body: { ok: true, rev: 1, basket: BASKET(1) } };
      return { status: 409, body: { ok: false, kind: 'basket-changed', error: 'The basket has changed since you last saw it.', rev: 9, basket: BASKET(4) } };
    }, p);
    await settle(); await settle();
    const r = await w.api.basket.set(12, '2');
    facts.changed = { status: r.status, kind: r.data.kind, count: p.count.textContent, error: p.err.textContent };
    // an answer with no basket changes nothing on the page but the words
    const w2 = world((req) => req.url.indexOf('csrf=1') >= 0 ? { status: 200, body: { ok: true, visitor_token: 'T' } }
      : req.method === 'GET' ? { status: 200, body: { ok: true, rev: 1, basket: BASKET(2) } } : { status: 503, body: { ok: false, kind: 'unavailable', error: 'That could not be changed just now.' } }, p);
    await settle(); await settle();
    await w2.api.basket.remove(12);
    facts.unavailable = { count: p.count.textContent, error: p.err.textContent };
  }

  // a contact sends the fields of the contact, as text, and nothing else of the form
  {
    const p = page();
    const w = world((req) => req.url.indexOf('csrf=1') >= 0 ? { status: 200, body: { ok: true, visitor_token: 'T' } }
      : req.method === 'GET' ? { status: 200, body: { ok: true, rev: 1, basket: BASKET(1) } } : { status: 200, body: { ok: true, rev: 2, basket: BASKET(1) } }, p);
    await settle(); await settle();
    p.form.fire('submit', { preventDefault() { facts.prevented = true; } });
    await settle(); await settle(); await settle();
    const post = w.log.filter((x) => x.method === 'POST')[0];
    facts.contact = { body: post && post.body, sneaky: post && Object.prototype.hasOwnProperty.call(post.body, 'sneaky') };
  }

  // the click on a line's remove button, and on an add button, are the calls
  {
    const p = page();
    const w = world((req) => req.url.indexOf('csrf=1') >= 0 ? { status: 200, body: { ok: true, visitor_token: 'T' } }
      : req.method === 'GET' ? { status: 200, body: { ok: true, rev: 1, basket: BASKET(2) } } : { status: 200, body: { ok: true, rev: 2, basket: BASKET(0) } }, p);
    await settle(); await settle();
    const row = p.lines.querySelectorAll('[data-ls-odoo-basket-line]')[0];
    const btn = row.querySelectorAll('[data-ls-odoo-basket-remove]')[0];
    p.region.fire('click', { target: btn, preventDefault() {} });
    await settle(); await settle(); await settle();
    p.region.fire('click', { target: p.add, preventDefault() {} });
    await settle(); await settle(); await settle();
    const posts = w.log.filter((x) => x.method === 'POST').map((x) => x.body);
    facts.clicks = { ops: posts.map((b) => b.op), variants: posts.map((b) => b.variant), quantities: posts.map((b) => b.quantity) };
  }

  // a sign-in re-reads the basket: the server moves the held lines to the account on that call
  {
    const p = page();
    const w = world((req) => req.method === 'GET' ? { status: 200, body: { ok: true, rev: 1, visitor_token: 'T', basket: BASKET(1) } } : { status: 200, body: { ok: true, basket: BASKET(1) } }, p);
    await settle(); await settle();
    const before = w.log.length;
    p.d.fire('lazysite-odoo:signed-in', {});
    await settle(); await settle();
    facts.signed_in = { reads_after: w.log.slice(before).map((r) => r.method + ' ' + r.url) };
  }

  // without fetch the form is left to the browser: no submit handler, and nothing is requested
  {
    const p = page();
    const w = world(() => ({ status: 500, body: {} }), p, { nofetch: true });
    await settle();
    facts.nofetch = { submit_handlers: (p.form.listeners.submit || []).length, requests: w.log.length };
  }

  // a page with no basket region asks for nothing
  {
    const d = new N('#document'); d.readyState = 'complete'; d.createDocumentFragment = frag;
    const w = world(() => ({ status: 200, body: { ok: true, visitor_token: 'T' } }), { d });
    await settle();
    facts.no_region = { requests: w.log.length };
  }

  // the guest match: a paid, ended read carries the step, and the page draws only that step
  {
    const ENDED = BASKET(0, { state: 'ended', order: null, as: null, units: '0', can_pay: 0, totals: {} });
    const tokenOr = (req, next) => req.url.indexOf('csrf=1') >= 0 ? { status: 200, body: { ok: true, visitor_token: 'T' } } : next();

    // a send step; the button asks for a code, and the answer moves the page to the code step
    let step = { step: 'send' };
    const p = matchPage();
    const w = world((req) => tokenOr(req, () => req.method === 'GET'
      ? { status: 200, body: { ok: true, rev: 7, basket: ENDED, match: step } }
      : { status: 200, body: { ok: true, rev: 8, basket: ENDED, match: step } }), p);
    await settle(); await settle();
    facts.match_send = { shown: shown(p), step: p.box.getAttribute('data-ls-odoo-basket-match-step') };
    step = { step: 'code', left: 3 };
    p.region.fire('click', { target: p.ask, preventDefault() {} });
    await settle(); await settle(); await settle();
    const post1 = w.log.filter((x) => x.method === 'POST')[0];
    facts.match_ask = { body: post1 && post1.body, url: post1 && post1.url, shown: shown(p), step: p.box.getAttribute('data-ls-odoo-basket-match-step'), left: p.left.textContent };

    // the code form: only op and code go, spaces taken out; a wrong code is one line, and the step stays
    const p2 = matchPage();
    const w2 = world((req) => tokenOr(req, () => req.method === 'GET'
      ? { status: 200, body: { ok: true, rev: 7, basket: ENDED, match: { step: 'code', left: 3 } } }
      : { status: 400, body: { ok: false, kind: 'invalid', error: 'That code is not right.', rev: 8, basket: ENDED, match: { step: 'code', left: 2 } } }), p2);
    await settle(); await settle();
    p2.code.fire('submit', { preventDefault() {} });
    await settle(); await settle(); await settle();
    const post2 = w2.log.filter((x) => x.method === 'POST')[0];
    facts.match_code = { body: post2 && post2.body, error: p2.merr.textContent, page_error: p2.err.textContent, left: p2.left.textContent, shown: shown(p2), field: p2.field.value };

    // refusals with no basket and no words of their own are one plain line each
    const lines = {};
    for (const kind of ['rate', 'unavailable', 'invalid']) {
      const p3 = matchPage();
      const w3 = world((req) => tokenOr(req, () => req.method === 'GET'
        ? { status: 200, body: { ok: true, rev: 7, basket: ENDED, match: { step: 'send' } } }
        : { status: 429, body: { ok: false, kind } }), p3);
      await settle(); await settle();
      await w3.api.basket.match();
      lines[kind] = p3.merr.textContent;
    }
    facts.match_refusals = lines;

    // retry: one line and a button that asks again, with no code; the answer is the fixed sentence, as text
    const p4 = matchPage();
    const w4 = world((req) => tokenOr(req, () => req.method === 'GET'
      ? { status: 200, body: { ok: true, rev: 7, basket: ENDED, match: { step: 'retry' } } }
      : { status: 200, body: { ok: true, rev: 9, basket: ENDED, match: { step: 'done', outcome: 'matched', message: '<b>Linked.</b>' } } }), p4);
    await settle(); await settle();
    facts.match_retry = { shown: shown(p4) };
    p4.region.fire('click', { target: p4.again, preventDefault() {} });
    await settle(); await settle(); await settle();
    const post4 = w4.log.filter((x) => x.method === 'POST')[0];
    facts.match_again = { body: post4 && post4.body };
    facts.match_done = { shown: shown(p4), text: p4.done.textContent, error: p4.merr.textContent, step: p4.box.getAttribute('data-ls-odoo-basket-match-step') };

    // a read with no match adds nothing: the region is hidden and carries no step
    const p5 = matchPage();
    world((req) => ({ status: 200, body: { ok: true, rev: 1, visitor_token: 'T', basket: BASKET(1) } }), p5);
    await settle(); await settle();
    facts.match_none = { shown: shown(p5), has_step_attr: p5.box.hasAttribute('data-ls-odoo-basket-match-step') };

    // with no match region on the page a match refusal goes to the page's own error line
    const q = page();
    const w6 = world((req) => tokenOr(req, () => req.method === 'GET'
      ? { status: 200, body: { ok: true, rev: 1, basket: BASKET(1) } }
      : { status: 400, body: { ok: false, kind: 'invalid', error: 'That code is not right.' } }), q);
    await settle(); await settle();
    await w6.api.basket.match('000000');
    facts.match_no_box = { error: q.err.textContent };
  }

  console.log(JSON.stringify(facts));
})().catch((e) => { console.log(JSON.stringify({ error: String(e && e.stack || e) })); process.exit(1); });
