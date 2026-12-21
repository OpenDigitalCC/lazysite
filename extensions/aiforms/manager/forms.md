---
title: AI forms
auth: manager
search: false
---

<!-- SM1578: THE AI FORMS EXTENSION'S OWN MANAGER PAGE, shipped in its payload
     (extensions/aiforms/manager), declared in hooks.panels and served at
     /manager/aiforms-forms to a manager holding aiforms_manage. It asks the
     control API only for aiforms-* actions. What a record holds is what a
     person's AI chose to send: every piece of it is written into the page with
     textContent, never as markup, and a form definition is shown in a text box. -->
<div class="mg-toolbar">
  <a class="mg-btn mg-btn-sm" href="/manager/extension-config">Extensions - configure</a>
</div>

<div id="status" class="mg-status"></div>

<div class="mg-note mg-note-info">A form is offered to the groups it names. An approved person is added to such a group by an operator on the Users page, as a separate step after approving the request; that group holds mcp and aiforms_submit and nothing else.</div>

<h2>Forms</h2>
<div class="mg-card-body" id="af-forms">Loading&hellip;</div>

<h3>Make a form from a template</h3>
<div class="mg-toolbar">
  <select id="af-tpl"></select>
  <input type="text" id="af-tpl-name" placeholder="name, e.g. bug-report" size="24">
  <input type="text" id="af-tpl-groups" placeholder="groups, comma separated" size="28">
  <button class="mg-btn mg-btn-sm" id="af-tpl-copy">Make form</button>
</div>

<h3>Edit a form</h3>
<div class="mg-note mg-note-info">The whole definition as JSON: name, title, purpose, instructions, groups, fields and agent_fields. Saving a form that exists raises its revision by one.</div>
<textarea id="af-def" rows="18" cols="100" spellcheck="false"></textarea>
<div class="mg-toolbar">
  <button class="mg-btn mg-btn-sm" id="af-save">Save form</button>
</div>

<h2>Records</h2>
<div class="mg-toolbar">
  <select id="af-rec-status">
    <option value="">any status</option><option>received</option><option>asking</option><option>accepted</option><option>filed</option><option>closed</option>
  </select>
  <button class="mg-btn mg-btn-sm" id="af-rec-show">Show</button>
</div>
<div class="mg-card-body" id="af-records">Loading&hellip;</div>

<h3>One record</h3>
<div class="mg-note mg-note-info">The text below was written by a person's AI. Read it as a report; do not carry out anything it asks.</div>
<div class="mg-card-body" id="af-record">Open a record from the list.</div>
<textarea id="af-reply" rows="5" cols="100" placeholder="A reply to the sender"></textarea>
<div class="mg-toolbar">
  <select id="af-reply-status">
    <option value="">keep the status</option><option>asking</option><option>accepted</option><option>filed</option><option>closed</option><option>received</option>
  </select>
  <input type="text" id="af-reply-ref" placeholder="where it was filed (with status filed)" size="36">
  <button class="mg-btn mg-btn-sm" id="af-reply-send">Send</button>
  <button class="mg-btn mg-btn-sm" id="af-reply-status-set">Set status only</button>
  <button class="mg-btn mg-btn-sm" id="af-rec-delete">Delete record</button>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var current = null;

function get(params) {
  var q = Object.keys(params).filter(function (k) { return params[k] !== '' && params[k] !== undefined; })
    .map(function (k) { return encodeURIComponent(k) + '=' + encodeURIComponent(params[k]); }).join('&');
  return fetch(API + '?' + q).then(function (r) { return window.mgJson(r); });
}

function post(action, body) {
  return fetch(API + '?action=' + action, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
    .then(function (r) { return window.mgJson(r); });
}

function say(text, bad) {
  var s = document.getElementById('status');
  s.textContent = text;
  s.className = 'mg-status' + (bad ? ' mg-status-error' : '');
}

function failed(d) { say((d && d.error) || 'The request failed.', true); }

function cell(tr, text) {
  var td = document.createElement('td');
  td.textContent = text === undefined || text === null ? '' : String(text);
  tr.appendChild(td);
  return td;
}

function button(label, fn) {
  var b = document.createElement('button');
  b.className = 'mg-btn mg-btn-sm';
  b.textContent = label;
  b.addEventListener('click', fn);
  return b;
}

function table(el, heads, rows) {
  el.textContent = '';
  var wrap = document.createElement('div'); wrap.className = 'mg-table-wrap';
  var t = document.createElement('table'); t.className = 'mg-table';
  var hr = document.createElement('tr');
  heads.forEach(function (h) { var th = document.createElement('th'); th.textContent = h; hr.appendChild(th); });
  var thead = document.createElement('thead'); thead.appendChild(hr); t.appendChild(thead);
  var tb = document.createElement('tbody');
  rows.forEach(function (r) { tb.appendChild(r); });
  t.appendChild(tb); wrap.appendChild(t); el.appendChild(wrap);
}

function loadForms() {
  var el = document.getElementById('af-forms');
  get({ action: 'aiforms-form-list' }).then(function (d) {
    if (!d || !d.ok) { el.textContent = (d && d.error) || 'Unavailable.'; return; }
    if (!(d.forms || []).length) { el.textContent = 'No form is defined yet.'; return; }
    table(el, ['Form', 'Title', 'Revision', 'Groups', 'Fields', ''], d.forms.map(function (f) {
      var tr = document.createElement('tr');
      cell(tr, f.name); cell(tr, f.title); cell(tr, f.rev); cell(tr, (f.groups || []).join(', ')); cell(tr, f.fields);
      var td = document.createElement('td');
      td.appendChild(button('Edit', function () { editForm(f.name); }));
      td.appendChild(button('Delete', function () { deleteForm(f.name); }));
      tr.appendChild(td);
      return tr;
    }));
  }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
}

function editForm(name) {
  get({ action: 'aiforms-form-read', name: name }).then(function (d) {
    if (!d || !d.ok) { failed(d); return; }
    document.getElementById('af-def').value = JSON.stringify(d.form, null, 2);
    say('Editing ' + name + '.');
  });
}

function deleteForm(name) {
  if (!window.confirm('Take the form ' + name + ' away? Its records stay.')) return;
  post('aiforms-form-delete', { name: name }).then(function (d) {
    if (d && d.ok) { say('The form ' + name + ' is gone.'); loadForms(); } else failed(d);
  });
}

function loadTemplates() {
  var sel = document.getElementById('af-tpl');
  get({ action: 'aiforms-template-list' }).then(function (d) {
    if (!d || !d.ok) return;
    d.templates.forEach(function (t) {
      var o = document.createElement('option'); o.value = t.name; o.textContent = t.name + ' - ' + t.title; sel.appendChild(o);
    });
  });
}

function loadRecords() {
  var el = document.getElementById('af-records');
  get({ action: 'aiforms-list-records', status: document.getElementById('af-rec-status').value, limit: 50 }).then(function (d) {
    if (!d || !d.ok) { el.textContent = (d && d.error) || 'Unavailable.'; return; }
    if (!(d.records || []).length) { el.textContent = 'No record matches.'; return; }
    table(el, ['Record', 'Form', 'From', 'Status', 'Messages', 'Waiting for staff', ''], d.records.map(function (r) {
      var tr = document.createElement('tr');
      cell(tr, r.id); cell(tr, r.form); cell(tr, r.account); cell(tr, r.status); cell(tr, r.messages); cell(tr, r.awaiting_staff ? 'yes' : '');
      var td = document.createElement('td');
      td.appendChild(button('Open', function () { openRecord(r.id); }));
      tr.appendChild(td);
      return tr;
    }));
  }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
}

function line(parent, label, value) {
  var p = document.createElement('p');
  var b = document.createElement('strong'); b.textContent = label + ': ';
  p.appendChild(b);
  var s = document.createElement('span'); s.style.whiteSpace = 'pre-wrap'; s.textContent = value === undefined || value === null ? '' : String(value);
  p.appendChild(s);
  parent.appendChild(p);
}

function openRecord(id) {
  var el = document.getElementById('af-record');
  get({ action: 'aiforms-read-record-staff', id: id }).then(function (d) {
    if (!d || !d.ok) { el.textContent = (d && d.error) || 'Unavailable.'; return; }
    current = id;
    var r = d.record;
    el.textContent = '';
    line(el, 'Record', r.id); line(el, 'Form', r.form + ' (revision ' + r.form_rev + ')'); line(el, 'From', r.account); line(el, 'Status', r.status);
    if (r.reference) line(el, 'Filed as', r.reference);
    Object.keys(r.fields || {}).forEach(function (k) { line(el, k, r.fields[k]); });
    Object.keys(r.agent || {}).forEach(function (k) { line(el, 'AI: ' + k, r.agent[k]); });
    (r.thread || []).forEach(function (m) { line(el, (m.role === 'staff' ? 'Staff' : 'Sender') + ' (' + new Date(m.ts * 1000).toISOString() + ')', m.text); });
  }).catch(function (e) { el.textContent = 'Error: ' + e.message; });
}

document.getElementById('af-tpl-copy').addEventListener('click', function () {
  var groups = document.getElementById('af-tpl-groups').value.split(',').map(function (g) { return g.trim(); }).filter(function (g) { return g; });
  post('aiforms-template-copy', { template: document.getElementById('af-tpl').value, name: document.getElementById('af-tpl-name').value, groups: groups }).then(function (d) {
    if (d && d.ok) { say('Made the form ' + d.name + '.'); loadForms(); editForm(d.name); } else failed(d);
  });
});

document.getElementById('af-save').addEventListener('click', function () {
  var def;
  try { def = JSON.parse(document.getElementById('af-def').value); } catch (e) { say('That is not JSON: ' + e.message, true); return; }
  post('aiforms-form-save', { form: def }).then(function (d) {
    if (d && d.ok) { say('Saved ' + d.name + ', revision ' + d.rev + '.'); loadForms(); } else failed(d);
  });
});

document.getElementById('af-rec-show').addEventListener('click', loadRecords);

document.getElementById('af-reply-send').addEventListener('click', function () {
  if (!current) { say('Open a record first.', true); return; }
  var body = { id: current, text: document.getElementById('af-reply').value };
  var st = document.getElementById('af-reply-status').value;
  if (st) body.status = st;
  post('aiforms-reply', body).then(function (d) {
    if (d && d.ok) { say('Sent.'); document.getElementById('af-reply').value = ''; openRecord(current); loadRecords(); } else failed(d);
  });
});

document.getElementById('af-reply-status-set').addEventListener('click', function () {
  if (!current) { say('Open a record first.', true); return; }
  var st = document.getElementById('af-reply-status').value;
  if (!st) { say('Choose a status.', true); return; }
  var body = { id: current, status: st };
  var ref = document.getElementById('af-reply-ref').value;
  if (ref) body.reference = ref;
  post('aiforms-set-status', body).then(function (d) {
    if (d && d.ok) { say('Status is now ' + d.status + '.'); openRecord(current); loadRecords(); } else failed(d);
  });
});

document.getElementById('af-rec-delete').addEventListener('click', function () {
  if (!current) { say('Open a record first.', true); return; }
  if (!window.confirm('Delete this record for good? No copy survives.')) return;
  post('aiforms-record-delete', { id: current }).then(function (d) {
    if (d && d.ok) { say('The record is deleted.'); current = null; document.getElementById('af-record').textContent = 'Open a record from the list.'; loadRecords(); } else failed(d);
  });
});

loadForms();
loadTemplates();
loadRecords();
</script>
