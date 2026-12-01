/* SM1535: THE FORM'S SCRIPT, driven under node with a stand-in document. Loaded by
 * t/unit/forms/158 with starter/assets/lazysite-chrome.js; prints one JSON object of
 * facts for the Perl test.
 *
 * One form is bound and submitted; its fetch is held until the case says the reply
 * comes, so what the visitor sees WHILE the check runs can be read: the status text and
 * whether the button is disabled. Nothing here knows the script's internals. */
'use strict';
const fs = require('fs');
const vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');

function world(opts) {
  const btn = { disabled: false };
  const status = { textContent: '' };
  const handlers = {};
  const form = {
    action: '/cgi-bin/form-handler.pl',
    innerHTML: '<input name="email" value="a@example.org">',
    hasAttribute: function (n) { return n === 'data-email-check' && !!opts.check; },
    querySelector: function (sel) {
      if (sel === 'button[type=submit]') return btn;
      if (sel === '.form-status') return status;
      return null;
    },
    addEventListener: function (ev, fn) { handlers[ev] = fn; },
  };
  const document = {
    readyState: 'complete',
    cookie: '',
    getElementById: function () { return null; },
    querySelector: function () { return null; },
    querySelectorAll: function (sel) { return sel === '.lazysite-form' ? [form] : []; },
    addEventListener: function () {},
  };
  const win = {};
  win.top = win;
  let release;
  const fetchFn = function () {
    return new Promise(function (resolve) { release = resolve; });
  };
  function FormData() {}
  vm.runInNewContext(src, { window: win, document: document, fetch: fetchFn, FormData: FormData, Promise: Promise, Array: Array, Error: Error });
  return {
    submit: function () { handlers.submit({ preventDefault: function () {} }); },
    reply: function (body) {
      release({ ok: true, status: 200, json: function () { return Promise.resolve(body); } });
    },
    seen: function () { return { status: status.textContent, disabled: btn.disabled, html: form.innerHTML }; },
  };
}

const tick = function () { return new Promise(function (r) { setTimeout(r, 10); }); };

(async function () {
  const out = {};
  for (const name of ['checking', 'plain']) {
    const w = world({ check: name === 'checking' });
    w.submit();
    const during = w.seen();
    w.reply({ ok: 0, error: 'That email address cannot receive mail. Please check it.' });
    await tick();
    const refused = w.seen();
    out[name] = { during: during, refused: refused };
  }
  const w = world({ check: true });
  w.submit();
  w.reply({ ok: 1, message: 'Thank you - your message has been sent.' });
  await tick();
  out.accepted = w.seen();
  console.log(JSON.stringify(out));
})();
