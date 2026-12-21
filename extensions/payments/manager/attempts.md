---
title: Payments
auth: manager
search: false
---

<!-- SM1158 S7: THE PAYMENTS EXTENSION'S OWN MANAGER PAGE, shipped in its payload
     (extensions/payments/manager), declared in hooks.panels, served at
     /manager/payments-attempts to a manager holding manage_payments, and linked
     from the Payments card on the extension-config page. It asks the control API
     for two read-only actions, payments-list and payments-calls; what they answer
     holds no secret, no order token and no event body. -->
<!-- SM1480: the one form that mutates is "Make a pay link" (payments-link, POST): the link comes back once in
     the answer and is in no log, call record or audit line. SM1587: and "Copy the pay page to this site"
     (payments-pay-page-copy, POST), which writes the extension's page to the site's own content. -->

<div class="mg-toolbar">
  <a class="mg-btn mg-btn-sm" href="/manager/extension-config">Extensions - configure</a>
</div>

<div id="status" class="mg-status"></div>

<div class="mg-note mg-note-info">Each card payment is an attempt. A paid attempt on an Odoo order is handed to Odoo; one Odoo has not been told of for more than a day is late, and the bell says so once. A hand-off that failed is tried again on its own; one that is held needs a person, and its reason says what to change.</div>

<h2>Make a pay link</h2>
<div class="mg-note mg-note-info">For a customer who phones: name the quotation and send them the link below. It opens this site's pay page for that order. It is shown once, here, and kept nowhere; make it again for a new copy. Needs payments_link_binding.</div>
<div class="mg-toolbar">
  <label>Quotation <input type="text" id="pay-l-order" size="14" placeholder="S00042"></label>
  <label>Website id <input type="text" id="pay-l-website" size="4"></label>
  <button class="mg-btn mg-btn-sm" id="pay-l-make">Make link</button>
</div>
<div class="mg-card-body" id="pay-link"></div>

<h2>The pay page</h2>
<div class="mg-note mg-note-info">The extension serves the pay page at the path payments_pay_page names while it is on. To word it your own way, copy it to this site: the copy is a page of the site's own, which wins, is never updated, and stays when the extension is turned off. Nothing is done when the site already has a page there.</div>
<div class="mg-toolbar">
  <button class="mg-btn mg-btn-sm" id="pay-p-copy">Copy the pay page to this site</button>
</div>
<div class="mg-card-body" id="pay-page"></div>

<h2>Attempts by state</h2>
<div class="mg-card-body" id="pay-counts">Loading&hellip;</div>

<h2>Last webhook seen</h2>
<div class="mg-card-body" id="pay-webhook">Loading&hellip;</div>

<h2>Hand-off failures</h2>
<div class="mg-card-body" id="pay-failures">Loading&hellip;</div>

<h2>Flags</h2>
<div class="mg-card-body" id="pay-flags">Loading&hellip;</div>

<h2>Attempts</h2>
<div class="mg-toolbar">
  <label>State
    <select id="pay-f-state">
      <option value="">any</option>
      <option>started</option><option>open</option><option>paid</option><option>processing</option>
      <option>failed</option><option>expired</option><option>refused</option>
    </select>
  </label>
  <label>Hand-off
    <select id="pay-f-handoff">
      <option value="">any</option>
      <option>pending</option><option>done</option><option>failed</option><option>flagged</option>
      <option>none</option><option>late</option>
    </select>
  </label>
  <label>Flag <input type="text" id="pay-f-flag" size="16" placeholder="amount-mismatch"></label>
  <label>Order <input type="text" id="pay-f-order" size="12"></label>
  <button class="mg-btn mg-btn-sm" id="pay-f-apply">Show</button>
</div>
<div class="mg-card-body" id="pay-attempts">Loading&hellip;</div>
<div class="mg-toolbar">
  <button class="mg-btn mg-btn-sm" id="pay-prev">Newer</button>
  <button class="mg-btn mg-btn-sm" id="pay-next">Older</button>
</div>

<h2>Calls</h2>
<div class="mg-note mg-note-info" id="pay-calls-note">The provider's notices, the calls a payment start made and the hand-offs to Odoo, newest first. Choose an attempt's Calls to see its own.</div>
<div class="mg-toolbar">
  <label>Kind
    <select id="pay-c-kind">
      <option value="">any</option>
      <option>handoff</option><option>webhook</option><option>start</option><option>create</option><option>expire</option>
    </select>
  </label>
  <label>Attempt <input type="text" id="pay-c-attempt" size="34"></label>
  <button class="mg-btn mg-btn-sm" id="pay-c-apply">Show</button>
</div>
<div class="mg-card-body" id="pay-calls">Loading&hellip;</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var PAGE = 25;
var offset = 0;

function esc(s) { return String(s === undefined || s === null ? '' : s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;').replace(/'/g,'&#39;'); }
function when(t) { return t ? new Date(t * 1000).toLocaleString() : 'never'; }
function money(a) { return a.amount === undefined ? '' : a.amount + ' ' + (a.currency || '') + ' (minor units)'; }
function val(id) { return (document.getElementById(id).value || '').replace(/^\s+|\s+$/g, ''); }
function get(params) {
  var q = Object.keys(params).filter(function (k) { return params[k] !== ''; })
    .map(function (k) { return encodeURIComponent(k) + '=' + encodeURIComponent(params[k]); }).join('&');
  return fetch(API + '?' + q).then(function (r) { return window.mgJson(r); });
}
function fail(el, d) { el.innerHTML = '<p class="mg-muted">' + esc((d && d.error) || 'Unavailable.') + '</p>'; }

function table(head, rows) {
  if (!rows.length) return '';
  return '<div class="mg-table-wrap"><table class="mg-table"><thead><tr>'
    + head.map(function (h) { return '<th>' + esc(h) + '</th>'; }).join('') + '</tr></thead><tbody>'
    + rows.join('') + '</tbody></table></div>';
}

// What a hand-off says, in words: its state, how often it was tried, and why it is held or waiting.
function handoffText(a) {
  var h = a.handoff;
  if (!h) return 'not an Odoo order';
  var s = h.state + (h.attempts ? ' (tried ' + h.attempts + ')' : '');
  var why = h.message || h.reason || h.last;
  if (why) s += ': ' + why;
  if (h.setting) s += ' [fix ' + h.setting + ']';
  if (h.state === 'failed' && h.next) s += ', next try ' + when(h.next);
  if (a.late) s += ' - LATE';
  return s;
}

function attemptRow(a) {
  return '<tr><td><code>' + esc(a.id) + '</code></td><td>' + esc(a.order_ref) + '</td><td>' + esc(a.state)
    + '</td><td>' + esc(money(a)) + '</td><td>' + esc(a.mode) + '</td><td>' + esc(handoffText(a))
    + '</td><td>' + esc((a.flags || []).join(', ') + (a.refund ? ' refund-' + a.refund : '')) + '</td><td>' + esc(when(a.created))
    + '</td><td><button class="mg-btn mg-btn-sm" data-calls="' + esc(a.id) + '">Calls</button></td></tr>';
}
var ATTEMPT_HEAD = ['Attempt', 'Order', 'State', 'Amount', 'Mode', 'Hand-off to Odoo', 'Flags', 'Started', ''];

function showCounts(d) {
  var c = d.counts || {};
  var keys = Object.keys(c.state || {}).sort();
  var h = '<p>' + esc(c.total || 0) + ' in all</p>';
  h += keys.length ? '<ul>' + keys.map(function (k) { return '<li>' + esc(k) + ': ' + esc(c.state[k]) + '</li>'; }).join('') + '</ul>' : '<p class="mg-muted">No payment has been started.</p>';
  if (d.unreadable) h += '<p class="mg-muted">' + esc(d.unreadable) + ' record(s) could not be read.</p>';
  document.getElementById('pay-counts').innerHTML = h;
  var w = d.last_webhook || {};
  document.getElementById('pay-webhook').innerHTML = '<ul><li>test: ' + esc(when(w.test)) + '</li><li>live: ' + esc(when(w.live)) + '</li></ul>';
  var f = c.flags || {};
  var fk = Object.keys(f).sort();
  document.getElementById('pay-flags').innerHTML = fk.length
    ? '<ul>' + fk.map(function (k) { return '<li><a href="#" data-flag="' + esc(k) + '">' + esc(k) + '</a>: ' + esc(f[k]) + '</li>'; }).join('') + '</ul>'
    : '<p class="mg-muted">No attempt carries a flag.</p>';
  var fl = d.failures || [];
  document.getElementById('pay-failures').innerHTML = fl.length
    ? '<p>' + esc(c.late || 0) + ' late (more than a day).</p>' + table(ATTEMPT_HEAD, fl.map(attemptRow))
    : '<p class="mg-muted">No hand-off has failed or is held.</p>';
}

function loadList() {
  var el = document.getElementById('pay-attempts');
  var p = { state: val('pay-f-state'), handoff: val('pay-f-handoff'), flag: val('pay-f-flag'), order: val('pay-f-order'), limit: PAGE, offset: offset };
  get(Object.assign({ action: 'payments-list' }, p)).then(function (d) {
    if (!d || !d.ok) { fail(el, d); return; }
    showCounts(d);
    el.innerHTML = (d.attempts || []).length
      ? '<p>' + esc(d.matched) + ' match.</p>' + table(ATTEMPT_HEAD, d.attempts.map(attemptRow))
      : '<p class="mg-muted">No attempt matches.</p>';
    document.getElementById('pay-prev').disabled = offset <= 0;
    document.getElementById('pay-next').disabled = offset + PAGE >= d.matched;
  }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
}

function loadCalls() {
  var el = document.getElementById('pay-calls');
  get({ action: 'payments-calls', kind: val('pay-c-kind'), attempt: val('pay-c-attempt'), limit: 100 }).then(function (d) {
    if (!d || !d.ok) { fail(el, d); return; }
    el.innerHTML = (d.calls || []).length
      ? table(['When', 'Kind', 'Phase', 'Outcome', 'Event', 'Attempt', 'Mode', 'ms'], d.calls.map(function (r) {
        return '<tr><td>' + esc(when(r.at)) + '</td><td>' + esc(r.kind) + '</td><td>' + esc(r.phase) + '</td><td>' + esc(r.outcome)
          + '</td><td>' + esc(r.event_type) + '</td><td><code>' + esc(r.attempt) + '</code></td><td>' + esc(r.mode) + '</td><td>' + esc(r.ms) + '</td></tr>';
      }))
      : '<p class="mg-muted">No call matches.</p>';
  }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
}

document.getElementById('pay-l-make').addEventListener('click', function () {
  var el = document.getElementById('pay-link');
  var body = { order: val('pay-l-order') };
  if (val('pay-l-website')) body.website = val('pay-l-website');
  el.textContent = 'Asking Odoo...';
  fetch(API + '?action=payments-link', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
    .then(function (r) { return window.mgJson(r); })
    .then(function (d) {
      if (d && d.ok) el.innerHTML = '<p>The link for ' + esc(d.order) + ':</p><p><input type="text" readonly size="80" value="' + esc(d.url) + '"></p>';
      else fail(el, d);
    }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
});

document.getElementById('pay-p-copy').addEventListener('click', function () {
  var el = document.getElementById('pay-page');
  el.textContent = 'Copying...';
  fetch(API + '?action=payments-pay-page-copy', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' })
    .then(function (r) { return window.mgJson(r); })
    .then(function (d) {
      if (d && d.ok) el.innerHTML = '<p>' + esc(d.message) + '</p>';
      else fail(el, d);
    }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
});

document.getElementById('pay-f-apply').addEventListener('click', function () { offset = 0; loadList(); });
document.getElementById('pay-prev').addEventListener('click', function () { offset = Math.max(0, offset - PAGE); loadList(); });
document.getElementById('pay-next').addEventListener('click', function () { offset += PAGE; loadList(); });
document.getElementById('pay-c-apply').addEventListener('click', loadCalls);
document.addEventListener('click', function (ev) {
  var t = ev.target;
  if (t && t.getAttribute && t.getAttribute('data-calls')) {
    document.getElementById('pay-c-attempt').value = t.getAttribute('data-calls');
    document.getElementById('pay-c-kind').value = '';
    loadCalls();
  }
  if (t && t.getAttribute && t.getAttribute('data-flag')) {
    ev.preventDefault();
    document.getElementById('pay-f-flag').value = t.getAttribute('data-flag');
    offset = 0;
    loadList();
  }
});

loadList();
loadCalls();
</script>
