/* n964: the `lazysite-odoo:signed-in` event of extensions/odoo/assets/lazysite-odoo.js,
 * driven under node with a stand-in DOM and a fake fetch. Loaded by
 * t/unit/odoo/268; prints one JSON object of facts for the Perl test to assert on:
 * when the event fires (once per successful sign-in, never on a failed or cancelled
 * one, after the page's regions are refreshed when the button did the sign-in), what
 * its detail holds, and that a password or code never reaches it. */
'use strict';
const fs = require('fs');
const vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');

function El(tag) {
  this.tagName = tag; this.attrs = {}; this.children = []; this.parentNode = null;
  this.value = ''; this.checked = false; this.disabled = false; this.textContent = ''; this.listeners = {};
  this.attributes = [];
}
El.prototype.appendChild = function (c) { c.parentNode = this; this.children.push(c); return c; };
El.prototype.removeChild = function (c) { this.children = this.children.filter(function (x) { return x !== c; }); c.parentNode = null; return c; };
El.prototype.setAttribute = function (k, v) { this.attrs[k] = v; };
El.prototype.getAttribute = function (k) { return this.attrs[k] === undefined ? null : this.attrs[k]; };
El.prototype.hasAttribute = function (k) { return this.attrs[k] !== undefined; };
El.prototype.querySelector = function () { return null; };
El.prototype.querySelectorAll = function () { return []; };
El.prototype.addEventListener = function (t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); };
El.prototype.focus = function () {};
El.prototype.fire = function (t) {
  const ev = { preventDefault: function () {} };
  (this.listeners[t] || []).forEach(function (f) { f(ev); });
};
El.prototype.find = function (pred) {
  let hit = null;
  (function walk(n) { n.children.forEach(function (k) { if (!hit && pred(k)) hit = k; if (!hit) walk(k); }); })(this);
  return hit;
};

function CustomEvent(type, init) { this.type = type; this.detail = init && init.detail; }

function world(script, opts) {
  opts = opts || {};
  const log = [];
  const events = [];
  const body = new El('body');
  const listeners = {};
  const signin = opts.button ? new El('button') : null;
  if (signin) signin.setAttribute('data-ls-odoo-signin', '');
  const region = opts.button ? new El('div') : null;
  if (region) region.setAttribute('data-ls-odoo', 'my-orders');
  const document = {
    readyState: 'complete', body: body,
    createElement: function (t) { return new El(t); },
    querySelectorAll: function (sel) {
      if (sel === '[data-ls-odoo-signin]' && signin) return [signin];
      if (sel === '[data-ls-odoo]' && region) return [region];
      return [];
    },
    addEventListener: function (t, f) { (listeners[t] = listeners[t] || []).push(f); },
    dispatchEvent: function (ev) {
      events.push({ type: ev.type, detail: ev.detail, requests: log.length, json: JSON.stringify(ev.detail) });
      (listeners[ev.type] || []).forEach(function (f) { f(ev); });
      return true;
    },
  };
  const win = {
    document: document, CustomEvent: CustomEvent,
    location: { search: '', assign: function () {} },
    fetch: async function (u, o) {
      const req = { url: u, method: o.method, body: o.body === undefined ? undefined : JSON.parse(o.body), raw: o.body };
      log.push(req);
      if (o.method === 'GET') return { status: 200, text: async () => JSON.stringify({ ok: true, visitor_token: 'VT' }) };
      const r = script(req, log);
      return { status: r.status, text: async () => JSON.stringify(r.body) };
    },
  };
  vm.runInNewContext(src, { window: win, Promise, JSON, encodeURIComponent, Object, String, setTimeout });
  return { document: document, api: win.LazysiteOdoo, log: log, body: body, events: events, signin: signin, region: region };
}

const tick = function () { return new Promise(function (r) { setTimeout(r, 10); }); };
const dialog = function (w) { return w.body.find(function (n) { return n.attrs['data-ls-odoo-prompt'] !== undefined; }); };
const input = function (root, name) { return root.find(function (n) { return n.tagName === 'input' && n.attrs.name === name; }); };
const button = function (root, text) { return root.find(function (n) { return n.tagName === 'button' && n.textContent === text; }); };
const forms = function (d) { return d.children.filter(function (n) { return n.tagName === 'form'; }); };
const submitPassword = function (w, pw) {
  const d = dialog(w);
  input(d, 'login').value = 'tove@example.com';
  input(d, 'password').value = pw || 'Sup3r-secret-pw';
  forms(d)[0].fire('submit');
};
const ok = function (name) { return { status: 200, body: { ok: true, signed_in: true, identity: { name: name, login: 'tove@example.com', uid: 7 } } }; };

const facts = {};

(async function () {
  // A: a page's own prompt(), signed in at once
  {
    const w = world(function () { return ok('Tove'); });
    let result = 'pending';
    w.api.prompt().then(function (v) { result = v; });
    submitPassword(w);
    await tick();
    facts.page_prompt = { result: result, events: w.events.length, type: w.events[0] && w.events[0].type,
      detail: w.events[0] && w.events[0].detail, json: w.events[0] && w.events[0].json };
  }

  // B: a wrong password then a cancel: nothing fires
  {
    const w = world(function () { return { status: 401, body: { ok: false, kind: 'signin-refused', error: 'No.' } }; });
    let result = 'pending';
    w.api.prompt().then(function (v) { result = v; });
    submitPassword(w);
    await tick();
    const refused = w.events.length;
    button(dialog(w), 'Cancel').fire('click');
    await tick();
    facts.refused = { before_cancel: refused, after_cancel: w.events.length, result: result };
  }

  // C: the two-factor path fires once, at the code, and never for the password step
  {
    const w = world(function (req) {
      if (req.body.signin) return { status: 200, body: { ok: true, signed_in: false, second_factor: 'totp', remember_offered: 0 } };
      return ok('Tove');
    });
    w.api.prompt();
    submitPassword(w);
    await tick();
    const afterPassword = w.events.length;
    const cf = forms(dialog(w))[0];
    input(cf, 'code').value = '123456';
    cf.fire('submit');
    await tick();
    facts.totp = { after_password: afterPassword, after_code: w.events.length, json: w.events[0] && w.events[0].json };
  }

  // D: a cancel at the code step fires nothing
  {
    const w = world(function (req) {
      if (req.body.signin) return { status: 200, body: { ok: true, signed_in: false, second_factor: 'totp', remember_offered: 0 } };
      return { status: 200, body: { ok: true, signed_in: false } };
    });
    w.api.prompt();
    submitPassword(w);
    await tick();
    button(forms(dialog(w))[0], 'Cancel').fire('click');
    await tick();
    facts.totp_cancel = { events: w.events.length };
  }

  // E: the sign-in button: the regions are read again first, then the event, once
  {
    const w = world(function () { return ok('Tove'); }, { button: true });
    await tick();
    const start = w.log.length;
    w.signin.fire('click');
    submitPassword(w);
    await tick();
    const regionReads = w.log.slice(start).filter(function (x) { return x.method === 'GET' && /binding=my-orders/.test(x.url); });
    facts.button = { events: w.events.length, detail: w.events[0] && w.events[0].detail,
      region_reads: regionReads.length, requests_at_event: w.events[0] && w.events[0].requests, requests_at_start: start,
      region_read_index: w.log.findIndex(function (x, i) { return i >= start && x.method === 'GET' && /binding=my-orders/.test(x.url); }) };
  }

  // F: the button, refused then cancelled: nothing fires and nothing is reloaded
  {
    const w = world(function () { return { status: 401, body: { ok: false, kind: 'signin-refused', error: 'No.' } }; }, { button: true });
    await tick();
    const start = w.log.length;
    w.signin.fire('click');
    submitPassword(w);
    await tick();
    button(dialog(w), 'Cancel').fire('click');
    await tick();
    facts.button_refused = { events: w.events.length,
      region_reads: w.log.slice(start).filter(function (x) { return /binding=my-orders/.test(x.url); }).length };
  }

  // G: two sign-ins fire two events, and a listener added with addEventListener hears each
  {
    const w = world(function () { return ok('Tove'); });
    const heard = [];
    w.document.addEventListener('lazysite-odoo:signed-in', function (ev) { heard.push(ev.detail.name); });
    w.api.prompt();
    submitPassword(w);
    await tick();
    w.api.prompt();
    submitPassword(w);
    await tick();
    facts.twice = { events: w.events.length, heard: heard };
  }

  // H: a listener that throws does not undo the sign-in
  {
    const w = world(function () { return ok('Tove'); });
    w.document.addEventListener('lazysite-odoo:signed-in', function () { throw new Error('the page failed'); });
    let result = 'pending';
    w.api.prompt().then(function (v) { result = v; });
    submitPassword(w);
    await tick();
    facts.thrown = { result: result };
  }

  console.log(JSON.stringify(facts));
})().catch(function (e) { console.log(JSON.stringify({ error: String(e && e.stack || e) })); });
