---
title: AI forms
auth: manager
search: false
---

<!-- SM1578: THE AI FORMS EXTENSION'S OWN MANAGER PAGE, shipped in its payload
     (extensions/aiforms/manager), declared in hooks.panels and served at
     /manager/aiforms-forms to a manager holding aiforms_manage. It asks the
     control API only for aiforms-* actions. What a record holds is what a
     person's AI chose to send: it is written into the page with textContent,
     never as markup. -->
<div class="mg-toolbar">
  <a class="mg-btn mg-btn-sm" href="/manager/extension-config">Extensions - configure</a>
</div>

<div id="status" class="mg-status"></div>

<div class="mg-note mg-note-info">A form is offered to the groups it names. An approved person is added to such a group by an operator on the Users page, as a separate step after approving the request; that group holds mcp and aiforms_submit and nothing else.</div>

<h2>Forms</h2>
<div class="mg-card-body" id="af-forms">Loading&hellip;</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';

function get(params) {
  var q = Object.keys(params).filter(function (k) { return params[k] !== ''; })
    .map(function (k) { return encodeURIComponent(k) + '=' + encodeURIComponent(params[k]); }).join('&');
  return fetch(API + '?' + q).then(function (r) { return r.json(); });
}

function cell(tr, text) {
  var td = document.createElement('td');
  td.textContent = text === undefined || text === null ? '' : String(text);
  tr.appendChild(td);
  return td;
}

function showForms(el, d) {
  el.textContent = '';
  if (!d || !d.ok) { el.textContent = (d && d.error) || 'Unavailable.'; return; }
  if (!(d.forms || []).length) { el.textContent = 'No form is defined yet.'; return; }
  var wrap = document.createElement('div'); wrap.className = 'mg-table-wrap';
  var table = document.createElement('table'); table.className = 'mg-table';
  var head = document.createElement('tr');
  ['Form', 'Title', 'Revision', 'Groups', 'Fields'].forEach(function (h) {
    var th = document.createElement('th'); th.textContent = h; head.appendChild(th);
  });
  var thead = document.createElement('thead'); thead.appendChild(head); table.appendChild(thead);
  var tbody = document.createElement('tbody');
  d.forms.forEach(function (f) {
    var tr = document.createElement('tr');
    cell(tr, f.name); cell(tr, f.title); cell(tr, f.rev); cell(tr, (f.groups || []).join(', ')); cell(tr, f.fields);
    tbody.appendChild(tr);
  });
  table.appendChild(tbody); wrap.appendChild(table); el.appendChild(wrap);
}

(function () {
  var el = document.getElementById('af-forms');
  get({ action: 'aiforms-form-list' }).then(function (d) { showForms(el, d); })
    .catch(function (e) { el.textContent = 'Error: ' + e.message; });
})();
</script>
